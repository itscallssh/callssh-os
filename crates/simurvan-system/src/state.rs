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

use crate::{Error, Exec, Machine, gpu, io_err, limine};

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
/// * `vt.default_red=10 vt.default_grn=16 vt.default_blu=39` (2026-12-04,
///   ADR 0040): the console's colour 0 ("black") is the boot screen's
///   night, rgb(10, 16, 39). greetd puts tty1 back in text mode before the
///   login screen, and the kernel then shows the console whatever holds the
///   display; with this the console between the boot screen and the login
///   screen is the boot screen's night, not black. Only colour 0 changes.
pub const CMDLINE_PARAMS: &[&str] = &[
    "fbcon=nodefer",
    "initramfs_async=0",
    "vt.default_red=10",
    "vt.default_grn=16",
    "vt.default_blu=39",
];

/// The install's record of the hardware plan (ADR 0042 H2a).
pub const HARDWARE_RECORD: &str = "/var/lib/simurvan/hardware-plan.json";

/// The kernel arguments of the hardware plan's rows the install left for
/// the first boot with a network (ADR 0045: `later` and `pending` in
/// [`HARDWARE_RECORD`]) whose packages are all installed now, sorted, each
/// once. `simurvan-hardware-later` installs those packages through
/// `simurvan update --add`, and this fact then writes the row's arguments
/// in the same update (its snapshot pair, health check and undo): the row
/// applied whole. A row whose packages are not all there gives none, so no
/// driver's argument is ever written for a driver that is not installed.
pub fn hardware_params<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let Ok(text) = std::fs::read_to_string(m.path(HARDWARE_RECORD)) else {
        return Vec::new();
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) else {
        return Vec::new();
    };
    let installed = installed_names(m);
    let strs = |x: &serde_json::Value| -> Vec<String> {
        x.as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|s| s.as_str().map(str::to_owned))
                    .collect()
            })
            .unwrap_or_default()
    };
    let mut out = std::collections::BTreeSet::new();
    for row in v["rows"].as_array().into_iter().flatten() {
        if row["later"] != true || row["status"] != "pending" {
            continue;
        }
        let pkgs: Vec<String> = strs(&row["packages"])
            .into_iter()
            .chain(strs(&row["nonfree"]))
            .collect();
        if pkgs.is_empty() || !pkgs.iter().all(|p| installed.contains(p)) {
            continue;
        }
        for a in strs(&row["cmdline"]) {
            if !a.is_empty() && !a.contains(char::is_whitespace) {
                out.insert(a);
            }
        }
    }
    out.into_iter().collect()
}

/// The names in pacman's local database (`%NAME%` of each `desc`).
fn installed_names<E: Exec>(m: &Machine<E>) -> std::collections::BTreeSet<String> {
    let Ok(dirs) = std::fs::read_dir(m.path("/var/lib/pacman/local")) else {
        return std::collections::BTreeSet::new();
    };
    dirs.flatten()
        .filter_map(|e| std::fs::read_to_string(e.path().join("desc")).ok())
        .filter_map(|d| {
            let mut l = d.lines();
            while let Some(x) = l.next() {
                if x == "%NAME%" {
                    return l.next().map(|n| n.trim().to_owned());
                }
            }
            None
        })
        .collect()
}

/// Every parameter the entries must carry: [`CMDLINE_PARAMS`] and
/// [`hardware_params`].
fn wanted<E: Exec>(m: &Machine<E>) -> Vec<String> {
    CMDLINE_PARAMS
        .iter()
        .map(|p| (*p).to_owned())
        .chain(hardware_params(m))
        .collect()
}

/// The unit trimming SSDs weekly (`util-linux`).
pub const FSTRIM_TIMER: &str = "fstrim.timer";
const FSTRIM_UNIT: &str = "/usr/lib/systemd/system/fstrim.timer";
const FSTRIM_WANTS: &str = "/etc/systemd/system/timers.target.wants/fstrim.timer";
const FSTRIM_ADMIN: &str = "/etc/systemd/system/fstrim.timer";

/// The Limine config from before [`converge`] changed it, for the undo.
/// Inside the update's directory: snapper's filter keeps it out of the
/// snapshots, so an undo of the root does not take it away.
pub const CONFIG_BEFORE: &str = "/var/lib/simurvan/update/limine.conf.before";

/// mkinitcpio's preset for Arch's `linux` package.
pub const PRESET: &str = "/etc/mkinitcpio.d/linux.preset";
/// The template mkinitcpio writes [`PRESET`] from when the kernel is
/// installed (`%PKGBASE%` is the package's name).
const PRESET_TEMPLATE: &str = "/usr/share/mkinitcpio/hook.preset";
/// The fallback image, at the top of the EFI partition.
pub const FALLBACK_IMAGE: &str = "initramfs-linux-fallback.img";
/// The first line of Simurvan's [`PRESET`]: a preset without it that is not
/// mkinitcpio's own is the admin's (ADR 0029 decision 4).
const PRESET_MARK: &str = "# simurvan-state: fallback (ADR 0035)";

/// Simurvan's preset (ADR 0035): the default image, autodetected, and a
/// fallback that reaches the disk and types on any machine (every storage
/// and input driver) with only this machine's GPU drivers and firmware
/// (the `simurvan-kms` hook in `/etc/initcpio/install`), instead of every
/// GPU's. mkinitcpio 42's own preset builds no fallback at all.
pub const FALLBACK_PRESET: &str = "\
# simurvan-state: fallback (ADR 0035)
# Written by simurvan; a preset without the line above is the admin's.
# The default image is autodetected. The fallback has every storage and
# input driver, for this machine or another, but only this machine's GPU
# drivers and their firmware (simurvan-kms) instead of every GPU's.

ALL_kver=\"/boot/vmlinuz-linux\"

PRESETS=('default' 'fallback')

default_image=\"/boot/initramfs-linux.img\"

fallback_image=\"/boot/initramfs-linux-fallback.img\"
fallback_options=(-S autodetect,kms -A simurvan-kms)
";

/// What a fallback image may take on the EFI partition (ADR 0035): the size
/// the install E2E holds it to, and the room the `fallback` fact wants free
/// before it builds one. Measured at 69,035,660 bytes (65.8 MiB, QEMU with
/// bochs, run 47002518049); the rest is room for the modules and firmware
/// later kernels add, as the live image's budget has.
pub const FALLBACK_BUDGET: u64 = 80 << 20;

/// How [`converge`] builds the fallback image alone, with the options of
/// [`FALLBACK_PRESET`]'s `fallback` entry. Not `mkinitcpio -p linux`: that
/// writes the default image again too, and an update must leave the image
/// its packages wrote (a kernel upgrade's, or one its health check would
/// find broken) as they left it.
pub const FALLBACK_BUILD: [&str; 8] = [
    "-k",
    "/boot/vmlinuz-linux",
    "-g",
    "/boot/initramfs-linux-fallback.img",
    "-S",
    "autodetect,kms",
    "-A",
    "simurvan-kms",
];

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
    /// Cannot be made true on this machine now (no room for it); the
    /// update leaves it and says what would free the way.
    Blocked(String),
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
        Report {
            name: "fallback",
            status: fallback_status(m),
        },
    ]
}

/// The parameters of [`CMDLINE_PARAMS`] `cmdline` lacks, leaving out those
/// whose key it has with another value (the admin's).
#[cfg(test)]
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

/// The parameters of `wanted` that `cmdline` lacks, leaving out those whose
/// key it has with another value (the admin's).
fn missing_of(cmdline: &str, wanted: &[String]) -> Vec<String> {
    let words: Vec<&str> = cmdline.split_whitespace().collect();
    wanted
        .iter()
        .filter(|p| {
            let key = p.split_once('=').map_or(p.as_str(), |(k, _)| k);
            !words
                .iter()
                .any(|w| *w == key || w.split_once('=').is_some_and(|(k, _)| k == key))
        })
        .cloned()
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
    let want = wanted(m);
    let lacking: Vec<String> = config
        .entries
        .iter()
        .filter(|e| !missing_of(&e.cmdline, &want).is_empty())
        .map(|e| {
            format!(
                "{} lacks {}",
                e.title,
                missing_of(&e.cmdline, &want).join(" ")
            )
        })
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
    let not_running = missing_of(&running, &want);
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

/// Where [`PRESET`] stands: Simurvan's current text, mkinitcpio's own
/// (the template for `linux`, untouched), an older Simurvan text, or the
/// admin's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Preset {
    Current,
    Stock,
    Older,
    Admins,
}

fn preset_of<E: Exec>(m: &Machine<E>, text: &str) -> Preset {
    if text == FALLBACK_PRESET {
        return Preset::Current;
    }
    if text.lines().next() == Some(PRESET_MARK) {
        return Preset::Older;
    }
    let stock = std::fs::read_to_string(m.path(PRESET_TEMPLATE))
        .map(|t| t.replace("%PKGBASE%", "linux"))
        .ok();
    if stock.as_deref() == Some(text) {
        Preset::Stock
    } else {
        Preset::Admins
    }
}

/// Whether the EFI partition has room to build a fallback image of up to
/// [`FALLBACK_BUDGET`], with the headroom an update keeps.
fn room_for_fallback<E: Exec>(m: &Machine<E>) -> Result<(), String> {
    match limine::esp_check(m, FALLBACK_BUDGET + limine::ARM_HEADROOM) {
        Ok(_) => Ok(()),
        Err(Error::NoSpace(_)) => Err(format!(
            "no room on the EFI partition for a fallback image: it needs {} MiB free (sudo simurvan doctor shows what is there)",
            (FALLBACK_BUDGET + limine::ARM_HEADROOM) >> 20
        )),
        Err(e) => Err(e.to_string()),
    }
}

fn fallback_status<E: Exec>(m: &Machine<E>) -> Status {
    if !limine::configured(m) {
        return Status::Kept("not booted by Limine".into());
    }
    let Ok(text) = std::fs::read_to_string(m.path(PRESET)) else {
        return Status::Kept(format!("no mkinitcpio preset at {PRESET}"));
    };
    let image = m.path(limine::ESP).join(FALLBACK_IMAGE);
    let why = match preset_of(m, &text) {
        Preset::Admins => return Status::Kept(format!("{PRESET} is the admin's")),
        Preset::Stock => "mkinitcpio's preset builds no fallback image".to_owned(),
        Preset::Older => "the preset is an older Simurvan one".to_owned(),
        Preset::Current if !image.is_file() => "there is no fallback image".to_owned(),
        Preset::Current => match fallback_image_status(m, &image) {
            Ok(()) => return fallback_entry_status(m),
            Err(why) => why,
        },
    };
    // Building it may need room the EFI partition does not have: then the
    // update leaves it rather than failing every time.
    if !image.is_file()
        && let Err(blocked) = room_for_fallback(m)
    {
        return Status::Blocked(blocked);
    }
    Status::Differs(why)
}

/// The built image, as the next boot of the fallback entry reads it: no
/// driver (and so no firmware) for a GPU this machine does not have.
fn fallback_image_status<E: Exec>(m: &Machine<E>, image: &std::path::Path) -> Result<(), String> {
    let listing = m
        .exec
        .output("lsinitcpio", &["-l", &image.to_string_lossy()])
        .map_err(|e| format!("the fallback image cannot be read: {e}"))?;
    let foreign = gpu::foreign_drivers(&listing, &gpu::display_modules(&m.root));
    if foreign.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "the fallback image carries drivers and firmware for GPUs this machine does not have: {}",
            foreign.join(", ")
        ))
    }
}

fn fallback_entry_status<E: Exec>(m: &Machine<E>) -> Status {
    match limine::read_config(m) {
        Ok(c)
            if c.entry(limine::ENTRY_FALLBACK)
                .is_some_and(|e| e.modules.last().map(String::as_str) == Some(FALLBACK_IMAGE)) =>
        {
            Status::Holds
        }
        Ok(_) => Status::Differs("the Limine config has no fallback entry".into()),
        Err(e) => Status::Differs(format!("the Limine config cannot be read: {e}")),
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
            "fallback" => converge_fallback(m)?,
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
    let want = wanted(m);
    for e in &mut next.entries {
        for p in missing_of(&e.cmdline, &want) {
            e.cmdline.push(' ');
            e.cmdline.push_str(&p);
        }
    }
    if next == now {
        return Ok(());
    }
    keep_config_before(m)?;
    limine::write_config(m, &next)
}

/// The config from before this update's facts changed it, kept first: the
/// undo needs it. Kept once: a second fact changing the config in the same
/// update must not replace it with the first one's result. A copy from an
/// update that already ended was removed when this one started.
fn keep_config_before<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let before = m.path(CONFIG_BEFORE);
    if before.exists() {
        return Ok(());
    }
    if let Some(dir) = before.parent() {
        std::fs::create_dir_all(dir).map_err(io_err(dir))?;
    }
    let live = m.path(limine::ESP).join(limine::CONFIG);
    let text = std::fs::read(&live).map_err(io_err(&live))?;
    crate::write_atomic(&before, &text)
}

/// Simurvan's preset (later kernel upgrades build both images from it),
/// the fallback image built alone ([`FALLBACK_BUILD`]), then the fallback
/// entry, made from the current entry with the fallback image in place of
/// its initramfs.
fn converge_fallback<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let preset = m.path(PRESET);
    if std::fs::read_to_string(&preset).ok().as_deref() != Some(FALLBACK_PRESET) {
        crate::write_atomic(&preset, FALLBACK_PRESET.as_bytes())?;
    }
    m.exec.output("mkinitcpio", &FALLBACK_BUILD)?;
    let now = limine::read_config(m)?;
    if now.entry(limine::ENTRY_FALLBACK).is_some() {
        let mut next = now.clone();
        for e in &mut next.entries {
            if e.title == limine::ENTRY_FALLBACK
                && let Some(last) = e.modules.last_mut()
            {
                FALLBACK_IMAGE.clone_into(last);
            }
        }
        if next == now {
            return Ok(());
        }
        keep_config_before(m)?;
        return limine::write_config(m, &next);
    }
    let current = now.entry(limine::ENTRY_CURRENT).ok_or_else(|| {
        Error::Invalid(format!(
            "{} has no `{}` entry",
            limine::CONFIG,
            limine::ENTRY_CURRENT
        ))
    })?;
    let mut modules = current.modules.clone();
    match modules.last_mut() {
        Some(last) => FALLBACK_IMAGE.clone_into(last),
        None => modules.push(FALLBACK_IMAGE.to_owned()),
    }
    let entry = limine::Entry {
        title: limine::ENTRY_FALLBACK.to_owned(),
        kernel: current.kernel.clone(),
        modules,
        cmdline: current.cmdline.clone(),
    };
    let mut next = now.clone();
    next.entries.push(entry);
    keep_config_before(m)?;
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

    /// The install's record with one row left for the first boot (ADR
    /// 0045), NVIDIA's, and one applied; `installed` in pacman's database.
    fn hardware_record(root: &Path, installed: &[&str]) {
        let rec = root.join(HARDWARE_RECORD.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(rec.parent().unwrap_or(root));
        let _ = std::fs::write(
            &rec,
            r#"{"format":4,"rows":[
              {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[],"cmdline":["i915.x=1"]},
              {"row":"nvidia-turing-and-newer","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"],"nonfree":[],"cmdline":["nvidia_drm.fbdev=1","nvidia_drm.modeset=1"]},
              {"row":"own","status":"pending","later":false,"packages":["x"],"nonfree":[],"cmdline":["own.y=1"]}]}"#,
        );
        for n in installed {
            let d = root.join(format!("var/lib/pacman/local/{n}-1-1"));
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("desc"), format!("%NAME%\n{n}\n\n%VERSION%\n1-1\n"));
        }
    }

    #[test]
    fn a_row_left_for_the_first_boot_gets_its_arguments_once_its_driver_is_installed() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        // Waiting: its driver is not installed, so no argument for it.
        hardware_record(t.path(), &["nvidia-open"]);
        assert_eq!(hardware_params(&m), Vec::<String>::new());
        assert_eq!(status(&m, "cmdline"), Some(Status::Holds));
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        // simurvan-hardware-later installed it: the same update writes the
        // row's arguments, in every entry, and nothing of the other rows.
        hardware_record(t.path(), &["nvidia-open", "nvidia-utils"]);
        assert_eq!(
            hardware_params(&m),
            ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"]
        );
        assert!(matches!(status(&m, "cmdline"), Some(Status::Differs(_))));
        assert_eq!(converge(&m).ok().map(|d| d.len()), Some(1));
        for p in ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"] {
            assert!(all_entries_have(&m, p), "{p}");
        }
        assert!(!all_entries_have(&m, "i915.x=1") && !all_entries_have(&m, "own.y=1"));
        assert!(matches!(status(&m, "cmdline"), Some(Status::Reboot(_))));
        assert_eq!(converge(&m).ok(), Some(Vec::new()), "once");
        // No record, or one that is not JSON: nothing beyond Simurvan's own.
        let _ = std::fs::write(m.path(HARDWARE_RECORD), "not json");
        assert_eq!(hardware_params(&m), Vec::<String>::new());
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
        let ours = CMDLINE_PARAMS
            .join(" ")
            .replace("fbcon=nodefer", "fbcon=map:1");
        let mine = format!("{CMD} {ours}");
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

    const FINDMNT: &str = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
    const DF: &str = "df -B1 --output=avail /boot";
    /// mkinitcpio 42's template, as `linux` gets it.
    const TEMPLATE: &str = "# mkinitcpio preset file for the '%PKGBASE%' package\n\nALL_kver=\"/boot/vmlinuz-%PKGBASE%\"\n\nPRESETS=('default')\n\ndefault_image=\"/boot/initramfs-%PKGBASE%.img\"\n";
    const BOCHS: &str = "usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst\n";

    /// A machine installed before the fallback came back: every other fact
    /// holds, the Limine config has no fallback entry and the ESP no
    /// fallback image, the preset is `preset` (mkinitcpio's own when
    /// `None`), and its only GPU is QEMU's standard VGA (bochs).
    fn setup_fallback(cmdline: &str, preset: Option<&str>) -> Option<tempfile::TempDir> {
        let t = setup(cmdline, cmdline, true)?;
        let r = t.path();
        let mut files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        files.fallback_initramfs = None;
        let m = machine(r, Script::default());
        crate::limine::write_config(&m, &crate::limine::standard(&files, cmdline)).ok()?;
        std::fs::remove_file(r.join("boot").join(FALLBACK_IMAGE)).ok()?;
        let template = r.join(PRESET_TEMPLATE.trim_start_matches('/'));
        std::fs::create_dir_all(template.parent()?).ok()?;
        std::fs::write(&template, TEMPLATE).ok()?;
        let stock = TEMPLATE.replace("%PKGBASE%", "linux");
        let at = r.join(PRESET.trim_start_matches('/'));
        std::fs::create_dir_all(at.parent()?).ok()?;
        std::fs::write(&at, preset.unwrap_or(&stock)).ok()?;
        let dev = r.join("sys/devices/pci0000:00/0000:00:01.0");
        std::fs::create_dir_all(&dev).ok()?;
        std::fs::write(dev.join("class"), "0x030000\n").ok()?;
        let drv = r.join("sys/bus/pci/drivers/bochs-drm");
        std::fs::create_dir_all(&drv).ok()?;
        std::fs::create_dir_all(r.join("sys/module/bochs")).ok()?;
        std::os::unix::fs::symlink(r.join("sys/module/bochs"), drv.join("module")).ok()?;
        std::os::unix::fs::symlink(&drv, dev.join("driver")).ok()?;
        std::fs::create_dir_all(r.join("sys/bus/pci/devices")).ok()?;
        std::os::unix::fs::symlink(&dev, r.join("sys/bus/pci/devices/0000:00:01.0")).ok()?;
        Some(t)
    }

    fn full_cmdline() -> String {
        format!("{CMD} {}", CMDLINE_PARAMS.join(" "))
    }

    fn lsinitcpio(root: &Path) -> String {
        format!(
            "lsinitcpio -l {}",
            root.join("boot").join(FALLBACK_IMAGE).display()
        )
    }

    /// The fallback image built alone, as a side effect: it appears, and
    /// nothing else in `/boot` changes.
    fn builds(s: Script, root: &Path) -> Script {
        let image = root.join("boot").join(FALLBACK_IMAGE);
        s.effect(
            &format!("mkinitcpio {}", FALLBACK_BUILD.join(" ")),
            move || {
                let _ = std::fs::write(&image, "fallback");
            },
            crate::fake::Reply::Out(String::new()),
        )
    }

    #[test]
    fn an_older_machine_gets_the_preset_the_image_and_the_entry() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        let before = std::fs::read_to_string(r.join("boot/limine/limine.conf")).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio(r), BOCHS)
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        let done = converge(&m);
        assert_eq!(done.as_ref().map(Vec::len).ok(), Some(1), "{done:?}");
        assert_eq!(
            std::fs::read_to_string(m.path(PRESET)).ok().as_deref(),
            Some(FALLBACK_PRESET)
        );
        let config = crate::limine::read_config(&m).ok();
        let current = config
            .as_ref()
            .and_then(|c| c.entry(crate::limine::ENTRY_CURRENT).cloned());
        let fallback = config
            .as_ref()
            .and_then(|c| c.entry(crate::limine::ENTRY_FALLBACK).cloned());
        assert_eq!(
            fallback.as_ref().map(|e| e.modules.clone()),
            Some(vec!["amd-ucode.img".to_owned(), FALLBACK_IMAGE.to_owned()])
        );
        assert_eq!(
            fallback.as_ref().map(|e| (&e.kernel, &e.cmdline)),
            current.as_ref().map(|e| (&e.kernel, &e.cmdline))
        );
        // The undo's copy is the config from before.
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        assert_eq!(status(&m, "fallback"), Some(Status::Holds));
        // The default image is the one the packages left.
        assert_eq!(
            std::fs::read_to_string(r.join("boot/initramfs-linux.img")).ok(),
            Some("k6.17".to_owned())
        );
        assert!(m.exec.done());
    }

    #[test]
    fn the_undo_leaves_no_fallback_image_the_update_built() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        // The kernel files as the pre snapshot keeps them: no fallback.
        let pre = r.join("pre-snapshot-boot");
        assert!(std::fs::create_dir_all(&pre).is_ok());
        for name in ["vmlinuz-linux", "initramfs-linux.img", "amd-ucode.img"] {
            assert!(
                std::fs::copy(r.join("boot").join(name), pre.join(name)).is_ok(),
                "{name}"
            );
        }
        let conf = r.join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        assert_eq!(converge(&m).as_ref().map(Vec::len).ok(), Some(1));
        assert!(r.join("boot").join(FALLBACK_IMAGE).is_file());
        // The undo's order (update::undo): the config first, then the
        // kernel files of the pre snapshot's time.
        assert_eq!(restore_config(&m).ok(), Some(true));
        let restored = crate::boot::restore_from(&m, &pre);
        assert!(restored.is_ok(), "{restored:?}");
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
        assert!(
            !r.join("boot").join(FALLBACK_IMAGE).exists(),
            "a fallback image no entry names was left on the EFI partition"
        );
        assert!(r.join("boot/initramfs-linux.img").is_file());
    }

    #[test]
    fn the_admins_preset_is_kept() {
        let t = setup_fallback(&full_cmdline(), Some("PRESETS=('default')\n# mine\n"));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "fallback"), Some(Status::Kept(w)) if w.contains("admin")));
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        assert!(!m.path("/boot").join(FALLBACK_IMAGE).exists());
    }

    #[test]
    fn no_room_blocks_the_fallback_without_failing_the_update() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let full = || {
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n50000000\n")
        };
        let m = machine(
            t.path(),
            full()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n50000000\n"),
        );
        assert_eq!(converge(&m).ok(), Some(Vec::new()));
        assert!(m.exec.done());
        let m = machine(t.path(), full());
        assert!(
            matches!(status(&m, "fallback"), Some(Status::Blocked(w)) if w.contains("no room")),
            "blocked"
        );
        assert!(std::fs::read_to_string(m.path(PRESET)).is_ok_and(|p| p != FALLBACK_PRESET));
    }

    #[test]
    fn an_image_with_other_gpus_drivers_is_built_again() {
        let t = setup_fallback(&full_cmdline(), Some(FALLBACK_PRESET));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        assert!(std::fs::write(r.join("boot").join(FALLBACK_IMAGE), "unfiltered").is_ok());
        let every_gpu = format!(
            "{BOCHS}usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.zst\n"
        );
        let m = machine(
            r,
            builds(Script::default().out(&lsinitcpio(r), &every_gpu), r).out(&lsinitcpio(r), BOCHS),
        );
        let done = converge(&m);
        assert!(
            done.as_ref()
                .is_ok_and(|d| d.len() == 1 && d.iter().any(|l| l.contains("amdgpu"))),
            "{done:?}"
        );
        assert!(m.exec.done());
    }

    #[test]
    fn two_facts_changing_the_config_keep_the_one_from_before_both() {
        let t = setup_fallback(CMD, None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        let conf = r.join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        let done = converge(&m);
        assert_eq!(done.as_ref().map(Vec::len).ok(), Some(2), "{done:?}");
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        assert_eq!(restore_config(&m).ok(), Some(true));
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
    }

    #[test]
    fn missing_reads_keys_not_substrings() {
        let late = "initramfs_async=0 vt.default_red=10 vt.default_grn=16 vt.default_blu=39";
        assert_eq!(
            missing(&format!("quiet fbcon=nodefer {late}")),
            Vec::<&str>::new()
        );
        assert_eq!(
            missing(&format!("quiet xfbcon=nodefer {late}")),
            vec!["fbcon=nodefer"]
        );
        assert_eq!(
            missing(
                "fbcon=map:0 initramfs_async=1 vt.default_red=0 vt.default_grn=0 vt.default_blu=0"
            ),
            Vec::<&str>::new()
        );
        assert_eq!(
            missing(&format!("fbcon=nodefer {late}").replace("vt.default_grn=16 ", "")),
            vec!["vt.default_grn=16"]
        );
        assert_eq!(missing("quiet"), CMDLINE_PARAMS.to_vec());
        assert_eq!(
            overridden("fbcon=map:0 quiet"),
            vec!["fbcon=map:0".to_owned()]
        );
        assert_eq!(overridden("fbcon=nodefer"), Vec::<String>::new());
    }
}
