//! A boot entry that still starts if an update dies half way through `/boot`.
//!
//! The update journal ([`crate::journal`]) is read by a service, so it can
//! only help a machine that boots. A power cut while pacman is replacing the
//! kernel or the initramfs can leave `/boot` without a working pair, and
//! then nothing runs at all. So before pacman starts, the kernel files the
//! machine boots now are copied to [`DIR`] on the EFI partition, a
//! systemd-boot entry [`ENTRY`] is written that boots them with the same
//! options as the normal entry, and it is made the default for as long as
//! the update runs (`bootctl set-default`, the `LoaderEntryDefault` EFI
//! variable). An update that ends, verified or undone, sets the default back.
//!
//! Cut off in the middle, the next boot starts the kernel from before the
//! update. Its modules are exactly the ones the undo puts back, so the
//! recovery service runs on a consistent system, undoes the update and
//! takes the fallback off again ([`disarm`]); the next boot is normal.
//!
//! Machines without systemd-boot entries (a test VM booted with `-kernel`)
//! have nothing to fall back to: [`arm`] then does nothing.

use crate::{Error, Exec, Machine, boot};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// The copy of the kernel files, on the EFI partition.
pub const DIR: &str = "/boot/callssh-fallback";
/// The entry's file name, as `bootctl` names entries.
pub const ENTRY_ID: &str = "callssh-fallback.conf";
/// The entry, among systemd-boot's.
pub const ENTRY: &str = "/boot/loader/entries/callssh-fallback.conf";
/// Present while the fallback is the default entry.
const ARMED: &str = "/boot/callssh-fallback/armed";

/// The normal entry the fallback copies.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub file: String,
    /// `linux` then each `initrd`, relative to the EFI partition.
    pub images: Vec<String>,
    /// Every `options` line, verbatim.
    pub options: Vec<String>,
}

fn parse_entry(file: &str, text: &str) -> Option<Entry> {
    let mut linux = None;
    let mut initrds = Vec::new();
    let mut options = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        let (key, value) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let value = value.trim();
        match key {
            "linux" => linux = Some(value.trim_start_matches('/').to_owned()),
            "initrd" => initrds.push(value.trim_start_matches('/').to_owned()),
            "options" => options.push(value.to_owned()),
            _ => {}
        }
    }
    let mut images = vec![linux?];
    images.extend(initrds);
    Some(Entry {
        file: file.to_owned(),
        images,
        options,
    })
}

/// The entry the machine normally boots: `loader.conf`'s `default` when it
/// names an entry file exactly, otherwise the first entry (by name) that
/// boots a kernel and is neither ours nor a fallback-initramfs entry.
pub fn normal_entry<E: Exec>(m: &Machine<E>) -> Option<Entry> {
    let dir = m.path("/boot/loader/entries");
    let mut names: Vec<String> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| Path::new(n).extension().is_some_and(|x| x == "conf") && n != ENTRY_ID)
        .collect();
    names.sort();
    let read = |n: &str| {
        std::fs::read_to_string(dir.join(n))
            .ok()
            .and_then(|t| parse_entry(n, &t))
    };
    let default = std::fs::read_to_string(m.path("/boot/loader/loader.conf"))
        .ok()
        .and_then(|t| {
            t.lines().find_map(|l| {
                let mut f = l.split_whitespace();
                (f.next() == Some("default"))
                    .then(|| f.next().map(str::to_owned))
                    .flatten()
            })
        });
    if let Some(d) = default
        && names.contains(&d)
        && let Some(e) = read(&d)
    {
        return Some(e);
    }
    names
        .iter()
        .filter_map(|n| read(n))
        .find(|e| !e.images.iter().any(|i| i.contains("fallback")))
}

fn image_name(rel: &str) -> String {
    Path::new(rel)
        .file_name()
        .map_or_else(|| rel.to_owned(), |n| n.to_string_lossy().into_owned())
}

/// Whether the fallback is the default entry now.
pub fn is_armed<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ARMED).exists()
}

/// Copy the kernel files the normal entry boots, write the fallback entry
/// and make it the default. Returns `false` when the machine has no
/// systemd-boot entry to copy (nothing to do).
///
/// # Errors
///
/// Fails when a copy, the entry or `bootctl` fails; the update must then
/// not start (the default entry is still the normal one, or is set back).
pub fn arm<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let Some(normal) = normal_entry(m) else {
        return Ok(false);
    };
    let boot = m.path(boot::BOOT_DIR);
    let dir = m.path(DIR);
    std::fs::create_dir_all(&dir).map_err(crate::io_err(&dir))?;
    let mut images = Vec::with_capacity(normal.images.len());
    for rel in &normal.images {
        let name = image_name(rel);
        boot::copy_if_changed(&boot.join(rel), &dir.join(&name))?;
        images.push(format!("/callssh-fallback/{name}"));
    }
    let mut text = format!(
        "# Written by callssh update: the kernel from before the update in\n# progress (copied from {}). Default only while an update runs.\ntitle   callssh OS (before the update)\nlinux   {}\n",
        normal.file, images[0]
    );
    for i in &images[1..] {
        let _ = writeln!(text, "initrd  {i}");
    }
    for o in &normal.options {
        let _ = writeln!(text, "options {o}");
    }
    crate::write_atomic(&m.path(ENTRY), text.as_bytes())?;
    crate::write_atomic(&m.path(ARMED), b"")?;
    if let Err(e) = m.exec.output("bootctl", &["set-default", ENTRY_ID]) {
        let _ = std::fs::remove_file(m.path(ARMED));
        return Err(e);
    }
    Ok(true)
}

/// Make the normal entry the default again. The copy and the entry stay
/// (they are the kernel of the last update's start, still bootable by
/// hand from the menu). Does nothing when not armed.
///
/// # Errors
///
/// Fails when `bootctl` fails; the fallback then stays the default, which
/// still boots (the kernel from before the update).
pub fn disarm<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if !is_armed(m) {
        return Ok(());
    }
    m.exec.output("bootctl", &["set-default", ""])?;
    let p: PathBuf = m.path(ARMED);
    std::fs::remove_file(&p).map_err(crate::io_err(&p))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    const ARCH: &str = "# Created by: archinstall\ntitle   Arch Linux (linux)\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd  /initramfs-linux.img\noptions root=PARTUUID=abc zswap.enabled=0 rootflags=subvol=@ rw rootfstype=btrfs\n";
    const FALLBACK: &str = "title   Arch Linux (linux-fallback)\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd  /initramfs-linux-fallback.img\noptions root=PARTUUID=abc rw\n";

    fn esp(entries: &[(&str, &str)]) -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        crate::boot::tests::write_boot(t.path(), "k6.17");
        let e = t.path().join("boot/loader/entries");
        let _ = std::fs::remove_file(e.join("arch.conf"));
        for (n, s) in entries {
            std::fs::write(e.join(n), s).ok()?;
        }
        Some(t)
    }

    fn m(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
        }
    }

    #[test]
    fn picks_the_normal_entry_not_the_fallback_initramfs_one() {
        let Some(t) = esp(&[("a_linux-fallback.conf", FALLBACK), ("b_linux.conf", ARCH)]) else {
            return;
        };
        let e = normal_entry(&m(t.path(), Script::default()));
        assert_eq!(
            e.map(|e| (e.file, e.images)),
            Some((
                "b_linux.conf".to_owned(),
                vec![
                    "vmlinuz-linux".to_owned(),
                    "amd-ucode.img".to_owned(),
                    "initramfs-linux.img".to_owned()
                ]
            ))
        );
        // loader.conf's default wins when it names an entry.
        assert!(
            std::fs::write(
                t.path().join("boot/loader/loader.conf"),
                "timeout 3\ndefault a_linux-fallback.conf\n"
            )
            .is_ok()
        );
        let e = normal_entry(&m(t.path(), Script::default()));
        assert_eq!(e.map(|e| e.file).as_deref(), Some("a_linux-fallback.conf"));
    }

    #[test]
    fn arm_copies_the_kernel_writes_the_entry_and_makes_it_default() {
        let Some(t) = esp(&[("b_linux.conf", ARCH)]) else {
            return;
        };
        let r = t.path();
        let s = Script::default()
            .out("bootctl set-default callssh-fallback.conf", "")
            .out("bootctl set-default ", "");
        let mach = m(r, s);
        assert_eq!(arm(&mach).ok(), Some(true));
        assert!(is_armed(&mach));
        let fb = r.join("boot/callssh-fallback");
        for f in ["vmlinuz-linux", "initramfs-linux.img"] {
            assert_eq!(
                std::fs::read_to_string(fb.join(f)).ok().as_deref(),
                Some("k6.17")
            );
        }
        let entry = std::fs::read_to_string(mach.path(ENTRY)).unwrap_or_default();
        assert!(
            entry.contains("linux   /callssh-fallback/vmlinuz-linux\n"),
            "{entry}"
        );
        assert!(entry.contains("initrd  /callssh-fallback/amd-ucode.img\ninitrd  /callssh-fallback/initramfs-linux.img\n"), "{entry}");
        assert!(
            entry.contains(
                "options root=PARTUUID=abc zswap.enabled=0 rootflags=subvol=@ rw rootfstype=btrfs\n"
            ),
            "{entry}"
        );
        // The entry it wrote is never taken for the normal one.
        assert_eq!(
            normal_entry(&mach).map(|e| e.file).as_deref(),
            Some("b_linux.conf")
        );
        assert!(disarm(&mach).is_ok());
        assert!(!is_armed(&mach));
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        // Disarming again does nothing.
        assert!(disarm(&mach).is_ok());
    }

    #[test]
    fn no_entries_means_nothing_to_arm() {
        let Some(t) = esp(&[]) else { return };
        let mach = m(t.path(), Script::default());
        assert_eq!(arm(&mach).ok(), Some(false));
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
    }

    #[test]
    fn a_failed_bootctl_leaves_the_fallback_unarmed() {
        let Some(t) = esp(&[("b_linux.conf", ARCH)]) else {
            return;
        };
        let mach = m(
            t.path(),
            Script::default().fail("bootctl set-default callssh-fallback.conf", "no EFI"),
        );
        assert!(arm(&mach).is_err());
        assert!(!is_armed(&mach));
    }

    #[test]
    fn a_missing_kernel_file_fails_before_bootctl() {
        let Some(t) = esp(&[("b_linux.conf", ARCH)]) else {
            return;
        };
        assert!(std::fs::remove_file(t.path().join("boot/initramfs-linux.img")).is_ok());
        let mach = m(t.path(), Script::default());
        assert!(arm(&mach).is_err());
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
    }
}
