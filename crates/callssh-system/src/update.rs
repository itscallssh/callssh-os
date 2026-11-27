//! `callssh update`: a pacman upgrade that can always be taken back.
//!
//! ```text
//! lock ─ checks ─ copy /boot ─ pre snapshot ─ pacman -Syu ─ copy /boot ─ post snapshot
//!                                                                        │
//!                       nothing changed ◄── unchanged? ──────────────────┤
//!                                                                        ▼
//!                       pacman failed or health check failed?  ── no ──► prune old snapshots, done
//!                                     │ yes
//!                                     ▼
//!   snapper undochange pre..post, changed packages' files from pre, kernel files back into /boot
//! ```

use crate::{Error, Exec, Machine, boot, layout, snapper};

/// What the user asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Options {
    /// Show what would be upgraded; change nothing.
    pub dry_run: bool,
    /// Answer pacman's questions with their defaults (`--noconfirm`).
    pub yes: bool,
    /// `update.snapshot_before_update` from system.toml.
    pub snapshot: bool,
    /// `update.keep_snapshots` from system.toml.
    pub keep_snapshots: u32,
}

/// How an update ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Dry run: the packages that would be upgraded (`name old -> new`).
    Pending(Vec<String>),
    /// Nothing to upgrade.
    UpToDate,
    /// pacman ran and changed nothing (declined, or failed before changing
    /// anything); `pacman_code` is its exit code.
    Unchanged {
        pre: u32,
        post: u32,
        pacman_code: i32,
    },
    /// Upgraded and healthy. `reboot` is set when the running kernel's
    /// modules are gone, so a reboot is needed to load modules again.
    Updated {
        pre: u32,
        post: u32,
        reboot: bool,
        warnings: Vec<String>,
    },
    /// Upgraded without snapshots (the user turned them off).
    UpdatedUnprotected { reboot: bool, problems: Vec<String> },
    /// The upgrade failed or broke the system and was undone in place.
    Undone {
        pre: u32,
        post: u32,
        reasons: Vec<String>,
    },
}

const DESCRIPTION: &str = "callssh update";
const LOCK: &str = "/run/lock/callssh-update.lock";
pub(crate) const PACMAN_LOCK: &str = "/var/lib/pacman/db.lck";

/// Run an update.
///
/// # Errors
///
/// Fails before changing anything when the user is not root, another update
/// or pacman is running, or the layout is wrong. Fails after pacman only
/// when the automatic undo fails too; the message then names the snapshot
/// to roll back to.
pub fn run<E: Exec>(m: &Machine<E>, opts: Options) -> Result<Outcome, Error> {
    if opts.dry_run {
        if opts.snapshot {
            layout::check(m)?;
        }
        return pending(m);
    }
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let _lock = lock(m)?;
    if m.path(PACMAN_LOCK).exists() {
        return Err(Error::Busy(format!(
            "pacman is running, or crashed and left {PACMAN_LOCK} behind; remove it only if no pacman is running"
        )));
    }

    let mut pacman_args = vec!["-Syu"];
    if opts.yes {
        pacman_args.push("--noconfirm");
    }

    if !opts.snapshot {
        let code = m.exec.live("pacman", &pacman_args)?;
        if code != 0 {
            return Err(Error::Failed {
                program: "pacman".into(),
                code: Some(code),
                stderr: "update failed; snapshots are off in system.toml, so nothing was undone"
                    .into(),
            });
        }
        let _ = boot::backup(m);
        return Ok(Outcome::UpdatedUnprotected {
            reboot: reboot_needed(m),
            problems: health(m),
        });
    }

    layout::check(m)?;
    boot::backup(m)?;
    let pre = snapper::create_pre(&m.exec, DESCRIPTION)?;
    // snap-pac would take its own pre/post pair inside ours; this pair
    // already covers the whole transaction, so skip it (snap-pac reads
    // SNAP_PAC_SKIP).
    let mut skip_snap_pac = vec!["SNAP_PAC_SKIP=y", "pacman"];
    skip_snap_pac.extend(&pacman_args);
    let code = m.exec.live("env", &skip_snap_pac)?;
    // The pacman hook copies /boot after every transaction; do it here too
    // so the post snapshot is consistent even without the hook.
    let boot_copy = if code == 0 {
        boot::backup(m).err()
    } else {
        None
    };
    let post = snapper::create_post(&m.exec, pre, DESCRIPTION)?;

    if !snapper::changed(&m.exec, pre, post)? {
        return Ok(Outcome::Unchanged {
            pre,
            post,
            pacman_code: code,
        });
    }

    let mut reasons = Vec::new();
    if code != 0 {
        reasons.push(format!("pacman exited with code {code}"));
    }
    if let Some(e) = boot_copy {
        reasons.push(format!("could not copy the new kernel files: {e}"));
    }
    if reasons.is_empty() {
        reasons = health(m);
    }
    if reasons.is_empty() {
        let mut warnings = Vec::new();
        if let Err(e) = snapper::prune(&m.exec, opts.keep_snapshots) {
            warnings.push(format!("old snapshots were not pruned: {e}"));
        }
        return Ok(Outcome::Updated {
            pre,
            post,
            reboot: reboot_needed(m),
            warnings,
        });
    }

    undo(m, pre, post).map_err(|e| {
        Error::Invalid(format!(
            "the update failed ({}) and undoing it failed too ({e}). Your system before the update is snapshot {pre}: run `sudo callssh rollback {pre}`, then reboot",
            reasons.join("; ")
        ))
    })?;
    Ok(Outcome::Undone { pre, post, reasons })
}

/// Put the root back as it was at `pre`, then the kernel files of that time.
fn undo<E: Exec>(m: &Machine<E>, pre: u32, post: u32) -> Result<(), Error> {
    snapper::undochange(&m.exec, pre, post)?;
    // snapper misses content changes that kept their mtime; package files
    // are put back from the pre snapshot as a whole (see pkgfiles).
    crate::pkgfiles::restore(m, pre, post)?;
    // undochange restored the copy in /var/lib/callssh/boot to its pre state.
    boot::restore_from(m, &m.path(boot::BACKUP_DIR))?;
    let left = health(m);
    if left.is_empty() {
        Ok(())
    } else {
        Err(Error::Invalid(format!(
            "still unhealthy after undo: {}",
            left.join("; ")
        )))
    }
}

/// Hold the update lock for as long as the returned file lives.
pub(crate) fn lock<E: Exec>(m: &Machine<E>) -> Result<std::fs::File, Error> {
    let path = m.path(LOCK);
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(crate::io_err(dir))?;
    }
    let f = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(crate::io_err(&path))?;
    match f.try_lock() {
        Ok(()) => Ok(f),
        Err(std::fs::TryLockError::WouldBlock) => {
            Err(Error::Busy("another `callssh update` is running".into()))
        }
        Err(std::fs::TryLockError::Error(e)) => Err(crate::io_err(&path)(e)),
    }
}

/// Packages with an upgrade, from `checkupdates` (pacman-contrib), which
/// syncs into a temporary database and never touches the system's.
fn pending<E: Exec>(m: &Machine<E>) -> Result<Outcome, Error> {
    match m.exec.output("checkupdates", &["--nocolor"]) {
        Ok(out) => {
            let list: Vec<String> = out
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .map(str::to_owned)
                .collect();
            Ok(if list.is_empty() {
                Outcome::UpToDate
            } else {
                Outcome::Pending(list)
            })
        }
        // checkupdates(8): exit 2 means no updates are available.
        Err(Error::Failed { code: Some(2), .. }) => Ok(Outcome::UpToDate),
        Err(e) => Err(e),
    }
}

/// Programs whose failure to start means the desktop is broken. Each is
/// run with `--version` when installed: a missing or mismatched library
/// makes it fail at once.
const MUST_START: [(&str, &str); 5] = [
    ("/usr/bin/pacman", "pacman"),
    ("/usr/bin/snapper", "snapper"),
    ("/usr/bin/Hyprland", "Hyprland"),
    ("/usr/bin/qs", "qs"),
    ("/usr/local/bin/callssh", "callssh"),
];

/// Problems that make the updated system unsafe to boot or use. Empty
/// means healthy.
pub fn health<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let mut problems = Vec::new();
    if let Err(e) = m.exec.output("pacman", &["-Dk"]) {
        problems.push(format!("pacman database check failed: {e}"));
    }
    problems.extend(kernel_problems(m));
    for (path, name) in MUST_START {
        if m.path(path).exists()
            && let Err(e) = m.exec.output(path, &["--version"])
        {
            problems.push(format!("{name} does not start: {e}"));
        }
    }
    problems
}

/// Every installed kernel (a `/usr/lib/modules/*/pkgbase`) must have its
/// kernel and initramfs in `/boot`, or its boot entry cannot start.
fn kernel_problems<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let modules = m.path("/usr/lib/modules");
    let mut bases: Vec<String> = std::fs::read_dir(&modules)
        .map(|d| {
            d.filter_map(Result::ok)
                .filter_map(|e| std::fs::read_to_string(e.path().join("pkgbase")).ok())
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty())
                .collect()
        })
        .unwrap_or_default();
    bases.sort();
    bases.dedup();
    if bases.is_empty() {
        return vec!["no kernel is installed (/usr/lib/modules/*/pkgbase)".into()];
    }
    let boot = m.path(boot::BOOT_DIR);
    bases
        .iter()
        .flat_map(|b| {
            [format!("vmlinuz-{b}"), format!("initramfs-{b}.img")]
                .into_iter()
                .filter(|f| !boot.join(f).is_file())
                .map(|f| format!("/boot/{f} is missing for the installed kernel {b}"))
                .collect::<Vec<_>>()
        })
        .collect()
}

/// The running kernel's modules are gone (it was upgraded): new modules
/// cannot load until a reboot.
fn reboot_needed<E: Exec>(m: &Machine<E>) -> bool {
    std::fs::read_to_string(m.path("/proc/sys/kernel/osrelease"))
        .is_ok_and(|r| !m.path("/usr/lib/modules").join(r.trim()).is_dir())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::boot::tests::write_boot;
    use crate::fake::{Reply, Script};
    use crate::layout::tests::good_root;
    use std::path::{Path, PathBuf};

    const PRE: &str = "snapper --no-dbus -c root create --type pre --print-number --cleanup-algorithm number --userdata important=yes --description callssh update";
    fn post(pre: u32) -> String {
        format!(
            "snapper --no-dbus -c root create --type post --pre-number {pre} --print-number --cleanup-algorithm number --userdata important=yes --description callssh update"
        )
    }

    /// A machine with the callssh layout, root, kernel 6.17 installed and
    /// running, and no optional programs.
    fn setup() -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        good_root(r);
        write_boot(r, "k6.17");
        let w = |p: &str, s: &str| {
            let p = r.join(p);
            std::fs::create_dir_all(p.parent()?).ok()?;
            std::fs::write(p, s).ok()
        };
        w("proc/self/status", "Uid:\t0\t0\t0\t0\n")?;
        w("proc/sys/kernel/osrelease", "6.17.0-arch1-1\n")?;
        w("usr/lib/modules/6.17.0-arch1-1/pkgbase", "linux\n")?;
        Some(t)
    }

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
        }
    }

    /// pacman databases in snapshots `pre` and `post`: the update took the
    /// canary from 2-1 to 3-1. Returns the `cp` call undo makes.
    fn snap_dbs(r: &Path, pre: u32, post: u32) -> String {
        let pre_root = r.join(format!(".snapshots/{pre}/snapshot"));
        let post_root = r.join(format!(".snapshots/{post}/snapshot"));
        crate::pkgfiles::tests::add_pkg(
            &pre_root,
            "canary",
            "2-1",
            &["usr/", "usr/bin/", "usr/bin/qs"],
        );
        crate::pkgfiles::tests::add_pkg(
            &post_root,
            "canary",
            "3-1",
            &["usr/", "usr/bin/", "usr/bin/qs"],
        );
        let _ = std::fs::create_dir_all(pre_root.join("usr/bin"));
        let _ = std::fs::write(pre_root.join("usr/bin/qs"), "good");
        format!(
            "env -C {} cp -a --reflink=auto --remove-destination --parents -t {} -- usr/bin/qs",
            pre_root.display(),
            r.display()
        )
    }

    fn opts() -> Options {
        Options {
            dry_run: false,
            yes: true,
            snapshot: true,
            keep_snapshots: 10,
        }
    }

    /// What pacman does to the fake root on a kernel upgrade.
    fn upgrade_kernel(r: PathBuf) -> impl Fn() {
        move || {
            let _ = std::fs::remove_dir_all(r.join("usr/lib/modules/6.17.0-arch1-1"));
            let d = r.join("usr/lib/modules/6.18.0-arch1-1");
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("pkgbase"), "linux\n");
            for f in ["vmlinuz-linux", "initramfs-linux.img"] {
                let _ = std::fs::write(r.join("boot").join(f), "k6.18");
            }
        }
    }

    #[test]
    fn healthy_upgrade_keeps_changes_and_prunes() {
        let Some(t) = setup() else { return };
        let r = t.path();
        let s = Script::default()
            .out(PRE, "10\n")
            .effect(
                "env SNAP_PAC_SKIP=y pacman -Syu --noconfirm",
                upgrade_kernel(r.to_owned()),
                Reply::Code(0),
            )
            .out(&post(10), "11\n")
            .out(
                "snapper --no-dbus -c root status 10..11",
                "c..... /usr/lib/modules\n",
            )
            .out("pacman -Dk", "")
            .out(
                "snapper --no-dbus -c root set-config NUMBER_LIMIT=10 NUMBER_LIMIT_IMPORTANT=10",
                "",
            )
            .out("snapper --no-dbus -c root cleanup number", "");
        let m = machine(r, s);
        let got = run(&m, opts());
        assert_eq!(
            got.ok(),
            Some(Outcome::Updated {
                pre: 10,
                post: 11,
                reboot: true,
                warnings: vec![]
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        // The post-update copy of /boot holds the new kernel.
        assert_eq!(
            std::fs::read_to_string(r.join("var/lib/callssh/boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.18")
        );
    }

    #[test]
    fn failed_pacman_is_undone_with_the_old_kernel() {
        let Some(t) = setup() else { return };
        let r = t.path().to_owned();
        let r2 = r.clone();
        let cp = snap_dbs(&r, 20, 21);
        let s = Script::default()
            .out(PRE, "20\n")
            .effect(
                "env SNAP_PAC_SKIP=y pacman -Syu --noconfirm",
                upgrade_kernel(r.clone()),
                Reply::Code(1),
            )
            .out(&post(20), "21\n")
            .out("snapper --no-dbus -c root status 20..21", "c..... /usr\n")
            // undochange puts the modules (and the copy of /boot, untouched
            // here because pacman failed) back as they were.
            .effect(
                "snapper --no-dbus -c root undochange 20..21",
                move || {
                    let _ = std::fs::remove_dir_all(r2.join("usr/lib/modules/6.18.0-arch1-1"));
                    let d = r2.join("usr/lib/modules/6.17.0-arch1-1");
                    let _ = std::fs::create_dir_all(&d);
                    let _ = std::fs::write(d.join("pkgbase"), "linux\n");
                },
                Reply::Out(String::new()),
            )
            .out(&cp, "")
            .out("pacman -Dk", "");
        let m = machine(&r, s);
        let got = run(&m, opts());
        assert_eq!(
            got.ok(),
            Some(Outcome::Undone {
                pre: 20,
                post: 21,
                reasons: vec!["pacman exited with code 1".into()]
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(
            std::fs::read_to_string(r.join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
    }

    #[test]
    fn unhealthy_upgrade_is_undone() {
        let Some(t) = setup() else { return };
        let r = t.path();
        let bin = r.join("usr/bin");
        assert!(std::fs::create_dir_all(&bin).is_ok());
        assert!(std::fs::write(bin.join("Hyprland"), "").is_ok());
        let cp = snap_dbs(r, 30, 31);
        let s = Script::default()
            .out(PRE, "30\n")
            .code("env SNAP_PAC_SKIP=y pacman -Syu --noconfirm", 0)
            .out(&post(30), "31\n")
            .out(
                "snapper --no-dbus -c root status 30..31",
                "c..... /usr/lib/libfoo.so\n",
            )
            .out("pacman -Dk", "")
            .fail(
                "/usr/bin/Hyprland --version",
                "libfoo.so.3: cannot open shared object file",
            )
            .out("snapper --no-dbus -c root undochange 30..31", "")
            .out(&cp, "")
            .out("pacman -Dk", "")
            .out("/usr/bin/Hyprland --version", "Hyprland 0.57.2");
        let m = machine(r, s);
        let got = run(&m, opts());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 30, reasons, .. }) if reasons[0].contains("Hyprland does not start")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn failed_undo_names_the_snapshot_to_roll_back_to() {
        let Some(t) = setup() else { return };
        let s = Script::default()
            .out(PRE, "40\n")
            .code("env SNAP_PAC_SKIP=y pacman -Syu --noconfirm", 1)
            .out(&post(40), "41\n")
            .out("snapper --no-dbus -c root status 40..41", "c..... /usr\n")
            .fail("snapper --no-dbus -c root undochange 40..41", "boom");
        let m = machine(t.path(), s);
        let got = run(&m, opts());
        assert!(
            matches!(&got, Err(Error::Invalid(msg)) if msg.contains("sudo callssh rollback 40")),
            "{got:?}"
        );
    }

    #[test]
    fn declined_upgrade_changes_nothing() {
        let Some(t) = setup() else { return };
        let s = Script::default()
            .out(PRE, "50\n")
            .code("env SNAP_PAC_SKIP=y pacman -Syu", 1)
            .out(&post(50), "51\n")
            .out("snapper --no-dbus -c root status 50..51", "");
        let m = machine(t.path(), s);
        let o = Options {
            yes: false,
            ..opts()
        };
        assert_eq!(
            run(&m, o).ok(),
            Some(Outcome::Unchanged {
                pre: 50,
                post: 51,
                pacman_code: 1
            })
        );
    }

    #[test]
    fn refuses_without_root_with_pacman_running_or_a_bad_layout() {
        let Some(t) = setup() else { return };
        let r = t.path();
        assert!(
            std::fs::write(r.join("proc/self/status"), "Uid:\t1000\t1000\t1000\t1000\n").is_ok()
        );
        assert!(matches!(
            run(&machine(r, Script::default()), opts()),
            Err(Error::NotRoot)
        ));
        assert!(std::fs::write(r.join("proc/self/status"), "Uid:\t0\t0\t0\t0\n").is_ok());

        assert!(std::fs::create_dir_all(r.join("var/lib/pacman")).is_ok());
        assert!(std::fs::write(r.join("var/lib/pacman/db.lck"), "").is_ok());
        assert!(matches!(
            run(&machine(r, Script::default()), opts()),
            Err(Error::Busy(_))
        ));
        assert!(std::fs::remove_file(r.join("var/lib/pacman/db.lck")).is_ok());

        assert!(std::fs::remove_file(r.join("etc/snapper/configs/root")).is_ok());
        let m = machine(r, Script::default());
        assert!(matches!(run(&m, opts()), Err(Error::Layout(_))));
        assert!(
            m.exec.seen().is_empty(),
            "nothing may run before the checks pass"
        );
    }

    #[test]
    fn a_second_update_waits_for_the_first() {
        let Some(t) = setup() else { return };
        let m = machine(t.path(), Script::default());
        let held = lock(&m);
        assert!(held.is_ok());
        assert!(matches!(run(&m, opts()), Err(Error::Busy(_))));
    }

    #[test]
    fn dry_run_lists_without_root() {
        let Some(t) = setup() else { return };
        let r = t.path();
        assert!(
            std::fs::write(r.join("proc/self/status"), "Uid:\t1000\t1000\t1000\t1000\n").is_ok()
        );
        let script = Script::default()
            .out(
                "checkupdates --nocolor",
                "linux 6.17.0 -> 6.18.0\nmesa 25.2 -> 25.3\n",
            )
            .code("checkupdates --nocolor", 2);
        let m = machine(r, script);
        let dry = Options {
            dry_run: true,
            ..opts()
        };
        assert_eq!(
            run(&m, dry).ok(),
            Some(Outcome::Pending(vec![
                "linux 6.17.0 -> 6.18.0".into(),
                "mesa 25.2 -> 25.3".into()
            ]))
        );
        assert_eq!(run(&m, dry).ok(), Some(Outcome::UpToDate));
    }

    #[test]
    fn missing_initramfs_is_a_health_problem() {
        let Some(t) = setup() else { return };
        assert!(std::fs::remove_file(t.path().join("boot/initramfs-linux.img")).is_ok());
        let m = machine(t.path(), Script::default().out("pacman -Dk", ""));
        let p = health(&m);
        assert_eq!(p.len(), 1);
        assert!(p[0].contains("initramfs-linux.img"));
    }
}
