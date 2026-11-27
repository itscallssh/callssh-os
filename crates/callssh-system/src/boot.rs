//! Kernel files in `/boot`, kept in step with the root snapshots.
//!
//! `/boot` is the FAT EFI partition: no snapshot sees it. A root restored
//! from a snapshot holds the kernel modules of its time, so it must also get
//! the kernel and initramfs of its time back, or the next boot fails to load
//! its modules. So the kernel files are copied into [`BACKUP_DIR`] (inside
//! `@`, so every snapshot carries them) after every pacman transaction, by a
//! pacman hook that runs after mkinitcpio, and before every update.

use crate::{Error, Exec, Machine, io_err};
use std::path::{Path, PathBuf};

/// Where the copy lives, inside the root subvolume.
pub const BACKUP_DIR: &str = "/var/lib/callssh/boot";
/// The EFI partition.
pub const BOOT_DIR: &str = "/boot";

/// The files of `/boot` that belong to a kernel: the kernel itself, its
/// initramfs images and CPU microcode. Boot loader files are not included:
/// they do not change with a rollback. Names are matched exactly: these are
/// the names Arch's kernel packages and mkinitcpio write.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "Arch writes these exact lowercase names"
)]
pub fn is_kernel_file(name: &str) -> bool {
    (name.starts_with("vmlinuz-") && !name.ends_with(".tmp"))
        || (name.starts_with("initramfs-") && name.ends_with(".img"))
        || name.ends_with("-ucode.img")
}

fn kernel_files(dir: &Path) -> Result<Vec<String>, Error> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .map_err(io_err(dir))?
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| e.file_name().to_str().map(str::to_owned))
        .filter(|n| is_kernel_file(n))
        .collect();
    names.sort();
    Ok(names)
}

/// Copy `from` to `to` durably: write a temp file next to `to`, fsync,
/// rename over `to`. A failure never leaves `to` half written.
fn copy_durable(from: &Path, to: &Path) -> Result<(), Error> {
    let dir = to
        .parent()
        .ok_or_else(|| Error::Invalid(format!("{} has no parent", to.display())))?;
    let name = to
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let tmp = dir.join(format!(".{name}.callssh.tmp"));
    let result = (|| {
        std::fs::copy(from, &tmp)?;
        std::fs::File::open(&tmp)?.sync_all()?;
        std::fs::rename(&tmp, to)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result.map_err(io_err(to))
}

fn sync_dir(dir: &Path) -> Result<(), Error> {
    std::fs::File::open(dir)
        .and_then(|d| d.sync_all())
        .map_err(io_err(dir))
}

/// Copy the kernel files of `/boot` into [`BACKUP_DIR`], replacing the
/// previous copy as a whole: the new copy is built beside it and swapped in,
/// so an interrupted backup leaves the old one intact. Returns the names
/// copied.
///
/// # Errors
///
/// Fails when `/boot` has no kernel (it is probably not mounted) or a copy fails.
pub fn backup<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let boot = m.path(BOOT_DIR);
    let names = kernel_files(&boot)?;
    if !names.iter().any(|n| n.starts_with("vmlinuz-")) {
        return Err(Error::Layout(format!(
            "{} has no kernel (vmlinuz-*): is the EFI partition mounted?",
            boot.display()
        )));
    }
    let dest = m.path(BACKUP_DIR);
    let parent = dest
        .parent()
        .ok_or_else(|| Error::Invalid("backup dir has no parent".into()))?
        .to_owned();
    let fresh = parent.join(".boot.new");
    let old = parent.join(".boot.old");
    for d in [&fresh, &old] {
        if d.exists() {
            std::fs::remove_dir_all(d).map_err(io_err(d))?;
        }
    }
    std::fs::create_dir_all(&fresh).map_err(io_err(&fresh))?;
    let built = (|| {
        for n in &names {
            copy_durable(&boot.join(n), &fresh.join(n))?;
        }
        sync_dir(&fresh)
    })();
    if let Err(e) = built {
        let _ = std::fs::remove_dir_all(&fresh);
        return Err(e);
    }
    if dest.exists() {
        std::fs::rename(&dest, &old).map_err(io_err(&dest))?;
    }
    std::fs::rename(&fresh, &dest).map_err(io_err(&dest))?;
    sync_dir(&parent)?;
    if old.exists() {
        let _ = std::fs::remove_dir_all(&old);
    }
    Ok(names)
}

/// Put the kernel files from `source` (a [`BACKUP_DIR`], inside a snapshot or
/// a restored root) back into `/boot`. Each file is replaced atomically.
/// Returns the names restored.
///
/// # Errors
///
/// Fails when `source` holds no kernel or a copy fails.
pub fn restore_from<E: Exec>(m: &Machine<E>, source: &Path) -> Result<Vec<String>, Error> {
    let names = kernel_files(source)?;
    if !names.iter().any(|n| n.starts_with("vmlinuz-")) {
        return Err(Error::Layout(format!(
            "{} holds no kernel to restore",
            source.display()
        )));
    }
    let boot = m.path(BOOT_DIR);
    for n in &names {
        copy_durable(&source.join(n), &boot.join(n))?;
    }
    sync_dir(&boot)?;
    Ok(names)
}

/// Whether `dir` holds a kernel (`vmlinuz-*`).
pub fn has_kernel(dir: &Path) -> bool {
    std::fs::read_dir(dir).is_ok_and(|d| {
        d.filter_map(Result::ok)
            .any(|e| e.file_name().to_string_lossy().starts_with("vmlinuz-"))
    })
}

/// [`BACKUP_DIR`] under another root (a mounted snapshot or subvolume).
pub fn backup_dir_in(root: &Path) -> PathBuf {
    root.join(BACKUP_DIR.trim_start_matches('/'))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::fake::Script;

    pub fn write_boot(t: &Path, kernel: &str) {
        let b = t.join("boot");
        assert!(std::fs::create_dir_all(b.join("loader/entries")).is_ok());
        for (n, s) in [
            ("vmlinuz-linux", kernel),
            ("initramfs-linux.img", kernel),
            ("initramfs-linux-fallback.img", kernel),
            ("amd-ucode.img", "ucode"),
            ("loader/entries/arch.conf", "entry"),
        ] {
            assert!(std::fs::write(b.join(n), s).is_ok());
        }
    }

    fn m(t: &Path) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: Script::default(),
        }
    }

    #[test]
    fn picks_kernel_files_only() {
        assert!(is_kernel_file("vmlinuz-linux-lts"));
        assert!(is_kernel_file("initramfs-linux-fallback.img"));
        assert!(is_kernel_file("intel-ucode.img"));
        assert!(!is_kernel_file("loader.conf"));
        assert!(!is_kernel_file("EFI"));
    }

    #[test]
    fn backup_then_restore_round_trips() {
        let Ok(t) = tempfile::tempdir() else { return };
        write_boot(t.path(), "k6.17");
        let got = backup(&m(t.path())).unwrap_or_default();
        assert_eq!(
            got,
            [
                "amd-ucode.img",
                "initramfs-linux-fallback.img",
                "initramfs-linux.img",
                "vmlinuz-linux"
            ]
        );
        // An update replaces the kernel; the backup is taken again later.
        write_boot(t.path(), "k6.18");
        let src = backup_dir_in(t.path());
        assert_eq!(
            std::fs::read_to_string(src.join("vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
        assert!(restore_from(&m(t.path()), &src).is_ok());
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot/loader/entries/arch.conf"))
                .ok()
                .as_deref(),
            Some("entry")
        );
        // Backing up again replaces the whole copy and leaves no temp dirs.
        assert!(backup(&m(t.path())).is_ok());
        let left: Vec<_> = std::fs::read_dir(t.path().join("var/lib/callssh"))
            .map(|d| d.filter_map(Result::ok).map(|e| e.file_name()).collect())
            .unwrap_or_default();
        assert_eq!(left, vec![std::ffi::OsString::from("boot")]);
    }

    #[test]
    fn refuses_an_empty_boot() {
        let Ok(t) = tempfile::tempdir() else { return };
        assert!(std::fs::create_dir_all(t.path().join("boot")).is_ok());
        assert!(matches!(backup(&m(t.path())), Err(Error::Layout(_))));
        assert!(matches!(
            restore_from(&m(t.path()), &t.path().join("boot")),
            Err(Error::Layout(_))
        ));
    }
}
