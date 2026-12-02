//! The machine's system state as facts (ADR 0029): what the installer set
//! once, made true again on every `simurvan update`, so a fix reaches
//! machines installed before it.
//!
//! A fact compares what takes effect (each Limine entry's command line, the
//! unit's link in `/etc`), never a note that something was done. Running
//! [`converge`] twice changes nothing the second time. What the admin
//! changed is kept: a kernel parameter whose key the entry already has with
//! another value, a masked unit.
//!
//! [`converge`] runs only inside `simurvan update` (between pacman and the
//! post snapshot). The Limine config is on the EFI partition, which no
//! snapshot sees, so the config from before is kept in [`CONFIG_BEFORE`]
//! (in the update's own directory, which snapper leaves alone) and written
//! back by the update's undo ([`restore_config`]).

use crate::{Error, Exec, Machine, io_err, limine};

/// Kernel parameters every Simurvan boot entry carries, added to the
/// entries of machines installed before them. The installer writes them
/// too (`simurvan-install-core`'s command line holds each). Flags every
/// install has had (`quiet`, `splash`) are not listed: taking one out is
/// the admin's choice and cannot be told apart from never having had it.
///
/// * `fbcon=nodefer` (2026-12-02): the console is bound as the DRM driver
///   loads, so the console setup runs once, early; Arch's deferred
///   take-over met tty1 as the login screen took it (EIO).
/// * `initramfs_async=0` (2026-12-02, ADR 0034): the kernel finishes
///   unpacking the initramfs before it runs init, so Plymouth starts on a
///   whole file system and holds the passphrase prompt. Costs well under a
///   second with Simurvan's autodetected image.
pub const CMDLINE_PARAMS: &[&str] = &["fbcon=nodefer", "initramfs_async=0"];

/// The unit trimming SSDs weekly (`util-linux`).
pub const FSTRIM_TIMER: &str = "fstrim.timer";
const FSTRIM_UNIT: &str = "/usr/lib/systemd/system/fstrim.timer";
const FSTRIM_WANTS: &str = "/etc/systemd/system/timers.target.wants/fstrim.timer";
const FSTRIM_ADMIN: &str = "/etc/systemd/system/fstrim.timer";

/// The Limine config from before [`converge`] changed it, for the undo.
/// Inside the update's directory: snapper's filter keeps it out of the
/// snapshots, so an undo of the root does not take it away.
pub const CONFIG_BEFORE: &str = "/var/lib/simurvan/update/limine.conf.before";

/// Where one fact stands.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Status {
    /// The machine has it.
    Holds,
    /// The next `simurvan update` changes this.
    Differs(String),
    /// Changed by the admin; never written.
    Kept(String),
    /// On disk, not in the running system until the next boot.
    Reboot(String),
}

/// One fact and where it stands.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Report {
    pub name: &'static str,
    pub status: Status,
}

/// Every fact, in the order [`converge`] applies them.
pub fn check<E: Exec>(m: &Machine<E>) -> Vec<Report> {
    vec![
        Report {
            name: "cmdline",
            status: cmdline_status(m),
        },
        Report {
            name: "fstrim",
            status: fstrim_status(m),
        },
    ]
}

/// The parameters of [`CMDLINE_PARAMS`] `cmdline` lacks, leaving out those
/// whose key it has with another value (the admin's).
fn missing<'a>(cmdline: &str) -> Vec<&'a str> {
    let words: Vec<&str> = cmdline.split_whitespace().collect();
    CMDLINE_PARAMS
        .iter()
        .copied()
        .filter(|p| {
            let key = p.split_once('=').map_or(*p, |(k, _)| k);
            !words
                .iter()
                .any(|w| *w == key || w.split_once('=').is_some_and(|(k, _)| k == key))
        })
        .collect()
}

/// Parameters whose key an entry has with another value than ours.
fn overridden(cmdline: &str) -> Vec<String> {
    let words: Vec<&str> = cmdline.split_whitespace().collect();
    CMDLINE_PARAMS
        .iter()
        .filter_map(|p| {
            let (key, _) = p.split_once('=')?;
            words
                .iter()
                .find(|w| w.split_once('=').is_some_and(|(k, _)| k == key) && *w != p)
                .map(|w| (*w).to_owned())
        })
        .collect()
}

fn cmdline_status<E: Exec>(m: &Machine<E>) -> Status {
    if !limine::configured(m) {
        return Status::Kept("not booted by Limine".into());
    }
    let config = match limine::read_config(m) {
        Ok(c) => c,
        Err(e) => return Status::Differs(format!("the Limine config cannot be read: {e}")),
    };
    let lacking: Vec<String> = config
        .entries
        .iter()
        .filter(|e| !missing(&e.cmdline).is_empty())
        .map(|e| format!("{} lacks {}", e.title, missing(&e.cmdline).join(" ")))
        .collect();
    if !lacking.is_empty() {
        return Status::Differs(lacking.join("; "));
    }
    let kept: Vec<String> = config
        .entries
        .iter()
        .flat_map(|e| overridden(&e.cmdline))
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect();
    let running = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    let not_running = missing(&running);
    if !not_running.is_empty() {
        return Status::Reboot(format!("{} after the next boot", not_running.join(" ")));
    }
    if kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("set by the admin: {}", kept.join(" ")))
    }
}

fn fstrim_status<E: Exec>(m: &Machine<E>) -> Status {
    if !m.path(FSTRIM_UNIT).is_file() {
        return Status::Kept(format!("{FSTRIM_TIMER} is not installed"));
    }
    // An admin's unit of the same name (masked: a link to /dev/null).
    if std::fs::symlink_metadata(m.path(FSTRIM_ADMIN)).is_ok() {
        return Status::Kept(format!("{FSTRIM_ADMIN} is the admin's"));
    }
    if std::fs::symlink_metadata(m.path(FSTRIM_WANTS)).is_ok() {
        Status::Holds
    } else {
        Status::Differs(format!("{FSTRIM_TIMER} is not enabled"))
    }
}

/// Make every fact that differs true. Returns what was changed, one line
/// each. The first failure stops it; the caller undoes the whole update.
///
/// # Errors
///
/// Fails when the Limine config cannot be read, kept or written, or when
/// `systemctl enable` fails.
pub fn converge<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let mut done = Vec::new();
    for r in check(m) {
        let Status::Differs(why) = r.status else {
            continue;
        };
        crate::fail_point(&format!("state:{}", r.name))?;
        match r.name {
            "cmdline" => converge_cmdline(m)?,
            "fstrim" => {
                m.exec
                    .output("systemctl", &["enable", "--quiet", FSTRIM_TIMER])?;
            }
            _ => continue,
        }
        done.push(format!("{}: {why}, now set", r.name));
    }
    let left: Vec<String> = check(m)
        .into_iter()
        .filter_map(|r| match r.status {
            Status::Differs(why) => Some(format!("{}: {why}", r.name)),
            _ => None,
        })
        .collect();
    if left.is_empty() {
        Ok(done)
    } else {
        Err(Error::Invalid(format!(
            "the machine's state did not converge: {}",
            left.join("; ")
        )))
    }
}

fn converge_cmdline<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let now = limine::read_config(m)?;
    let mut next = now.clone();
    for e in &mut next.entries {
        for p in missing(&e.cmdline) {
            e.cmdline.push(' ');
            e.cmdline.push_str(p);
        }
    }
    if next == now {
        return Ok(());
    }
    // The config from before, kept first: the undo needs it. An older copy
    // (from an update that already ended) is replaced.
    let before = m.path(CONFIG_BEFORE);
    if let Some(dir) = before.parent() {
        std::fs::create_dir_all(dir).map_err(io_err(dir))?;
    }
    let live = m.path(limine::ESP).join(limine::CONFIG);
    let text = std::fs::read(&live).map_err(io_err(&live))?;
    crate::write_atomic(&before, &text)?;
    limine::write_config(m, &next)
}

/// The update is being undone: put back the Limine config [`converge`]
/// replaced. Nothing to do when it changed none.
///
/// # Errors
///
/// Fails when the kept config cannot be written back; it stays, so a later
/// recovery tries again.
pub fn restore_config<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let before = m.path(CONFIG_BEFORE);
    let Ok(text) = std::fs::read(&before) else {
        return Ok(false);
    };
    let live = m.path(limine::ESP).join(limine::CONFIG);
    crate::write_atomic(&live, &text)?;
    let back = std::fs::read(&live).map_err(io_err(&live))?;
    if back != text {
        return Err(Error::Invalid(format!(
            "{} reads back different from the config it was put back to",
            live.display()
        )));
    }
    forget(m);
    Ok(true)
}

/// The update is kept (or never changed the config): the copy from before
/// is not needed. Best effort: a copy left behind is replaced by the next
/// [`converge`] that changes the config, and removed by the next update
/// before anything else.
pub fn forget<E: Exec>(m: &Machine<E>) {
    let _ = std::fs::remove_file(m.path(CONFIG_BEFORE));
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;
    use std::path::Path;

    const CMD: &str = "root=UUID=r rw rootflags=subvol=@ quiet splash";

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
        }
    }

    /// An ESP with the standard config at `cmdline`, `/proc/cmdline` as
    /// `running`, and fstrim.timer installed, enabled or not.
    fn setup(cmdline: &str, running: &str, enabled: bool) -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        crate::boot::tests::write_boot(t.path(), "k6.17");
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        let esp = t.path().join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            crate::limine::fill_slot(&esp, slot, &esp, &files).ok()?;
        }
        let m = machine(t.path(), Script::default());
        crate::limine::write_config(&m, &crate::limine::standard(&files, cmdline)).ok()?;
        std::fs::create_dir_all(t.path().join("proc")).ok()?;
        std::fs::write(t.path().join("proc/cmdline"), format!("{running}\n")).ok()?;
        let unit = t.path().join(FSTRIM_UNIT.trim_start_matches('/'));
        std::fs::create_dir_all(unit.parent()?).ok()?;
        std::fs::write(&unit, "[Timer]\n").ok()?;
        if enabled {
            enable(t.path());
        }
        Some(t)
    }

    fn enable(root: &Path) {
        let wants = root.join(FSTRIM_WANTS.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(wants.parent().unwrap_or(root));
        let _ = std::os::unix::fs::symlink(FSTRIM_UNIT, wants);
    }

    fn status<E: Exec>(m: &Machine<E>, name: &str) -> Option<Status> {
        check(m)
            .into_iter()
            .find(|r| r.name == name)
            .map(|r| r.status)
    }

    fn all_entries_have(m: &Machine<Script>, p: &str) -> bool {
        crate::limine::read_config(m).is_ok_and(|c| {
            c.entries
                .iter()
                .all(|e| e.cmdline.split_whitespace().any(|w| w == p))
        })
    }

    #[test]
    fn a_machine_installed_with_everything_holds() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(status(&m, "cmdline"), Some(Status::Holds));
        assert_eq!(status(&m, "fstrim"), Some(Status::Holds));
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        assert!(!m.path(CONFIG_BEFORE).exists());
    }

    #[test]
    fn an_older_machine_gets_the_parameter_in_every_entry_and_the_timer() {
        let t = setup(CMD, CMD, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(
            t.path(),
            Script::default().effect(
                "systemctl enable --quiet fstrim.timer",
                {
                    let r = t.path().to_owned();
                    move || enable(&r)
                },
                crate::fake::Reply::Out(String::new()),
            ),
        );
        let before = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert!(matches!(status(&m, "cmdline"), Some(Status::Differs(_))));
        assert!(matches!(status(&m, "fstrim"), Some(Status::Differs(_))));
        let done = converge(&m).ok();
        assert_eq!(done.as_ref().map(Vec::len), Some(2));
        for p in CMDLINE_PARAMS {
            assert!(all_entries_have(&m, p), "{p}");
        }
        // The trial entry keeps its own arguments, before ours.
        assert!(crate::limine::read_config(&m).is_ok_and(|c| {
            c.entry(crate::limine::ENTRY_TRIAL)
                .is_some_and(|e| e.cmdline.contains(crate::limine::TRIAL_ARGS))
        }));
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        // On disk, not running yet.
        assert!(matches!(status(&m, "cmdline"), Some(Status::Reboot(_))));
        assert_eq!(status(&m, "fstrim"), Some(Status::Holds));
        assert!(m.exec.done());
    }

    #[test]
    fn converging_twice_changes_nothing_the_second_time() {
        let t = setup(CMD, CMD, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(converge(&m).ok().map(|d| d.len()), Some(1));
        let once = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        let twice = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert_eq!(once, twice);
    }

    #[test]
    fn the_admins_value_for_the_same_key_is_kept() {
        let mine = format!("{CMD} fbcon=map:1 initramfs_async=0");
        let t = setup(&mine, &mine, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(
            status(&m, "cmdline"),
            Some(Status::Kept("set by the admin: fbcon=map:1".into()))
        );
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        assert!(!all_entries_have(&m, "fbcon=nodefer"));
    }

    #[test]
    fn a_masked_timer_is_the_admins() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let admin = t.path().join(FSTRIM_ADMIN.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(admin.parent().unwrap_or(t.path())).is_ok());
        assert!(std::os::unix::fs::symlink("/dev/null", &admin).is_ok());
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "fstrim"), Some(Status::Kept(_))));
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
    }

    #[test]
    fn a_failing_enable_fails_the_convergence() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(
            t.path(),
            Script::default().fail("systemctl enable --quiet fstrim.timer", "no"),
        );
        assert!(converge(&m).is_err());
    }

    #[test]
    fn the_undo_puts_the_config_back_and_forgets_it() {
        let t = setup(CMD, CMD, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        let conf = t.path().join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        assert!(converge(&m).is_ok());
        assert_ne!(std::fs::read_to_string(&conf).ok(), before);
        assert_eq!(restore_config(&m).ok(), Some(true));
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
        assert!(!m.path(CONFIG_BEFORE).exists());
        assert_eq!(restore_config(&m).ok(), Some(false));
    }

    #[test]
    fn a_machine_without_limine_is_left_to_its_loader() {
        let t = tempfile::tempdir().ok();
        assert!(t.is_some(), "temp dir");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "cmdline"), Some(Status::Kept(_))));
        assert!(matches!(status(&m, "fstrim"), Some(Status::Kept(_))));
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
    }

    #[test]
    fn missing_reads_keys_not_substrings() {
        let late = "initramfs_async=0";
        assert_eq!(
            missing(&format!("quiet fbcon=nodefer {late}")),
            Vec::<&str>::new()
        );
        assert_eq!(
            missing(&format!("quiet xfbcon=nodefer {late}")),
            vec!["fbcon=nodefer"]
        );
        assert_eq!(missing("fbcon=map:0 initramfs_async=1"), Vec::<&str>::new());
        assert_eq!(missing("quiet"), CMDLINE_PARAMS.to_vec());
        assert_eq!(
            overridden("fbcon=map:0 quiet"),
            vec!["fbcon=map:0".to_owned()]
        );
        assert_eq!(overridden("fbcon=nodefer"), Vec::<String>::new());
    }
}
