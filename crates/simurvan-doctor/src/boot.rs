//! The boot loader (ADR 0021): Limine's config, its fallback slots, its EFI
//! binaries and the Boot Loader Interface default, as `simurvan update` and
//! the next boot rely on them. A machine still on systemd-boot (ADR 0010)
//! is reported as such.

#[cfg(test)]
use crate::Status;
use crate::{CheckResult, Host};
use sha2::{Digest, Sha256};
use simurvan_system::limine;

const NAME: &str = "boot";

fn digest(p: &std::path::Path) -> Option<Vec<u8>> {
    std::fs::read(p).ok().map(|b| Sha256::digest(&b).to_vec())
}

pub fn check(host: &Host) -> CheckResult {
    let m = simurvan_system::Machine {
        root: host.root.clone(),
        exec: simurvan_system::System,
    };
    let esp = host.path(limine::ESP);
    if !limine::active(&m) {
        if esp.join("loader/entries").is_dir() {
            return crate::pass(NAME, "systemd-boot with the update fallback of ADR 0010");
        }
        return crate::warn(
            NAME,
            format!("no Limine config at {}/{}", limine::ESP, limine::CONFIG),
            "install Simurvan from its ISO (it installs Limine)",
        );
    }
    let mut problems = Vec::new();
    let config = match limine::read_config(&m) {
        Ok(c) => {
            problems.extend(c.problems(&esp));
            for t in [
                limine::ENTRY_CURRENT,
                limine::ENTRY_PREVIOUS_A,
                limine::ENTRY_PREVIOUS_B,
                limine::ENTRY_TRIAL,
            ] {
                if c.entry(t).is_none() {
                    problems.push(format!("the config has no `{t}` entry"));
                }
            }
            Some(c)
        }
        Err(e) => {
            problems.push(e.to_string());
            None
        }
    };
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        if let Err(e) = limine::slot_ok(&esp, slot) {
            problems.push(e);
        }
    }
    let shipped = digest(&host.path("/usr/share/limine/BOOTX64.EFI"));
    for bin in ["EFI/simurvan/BOOTX64.EFI", "EFI/BOOT/BOOTX64.EFI"] {
        match digest(&esp.join(bin)) {
            None => problems.push(format!("{}/{bin} is missing", limine::ESP)),
            Some(d)
                if shipped.as_ref().is_some_and(|s| *s != d) && bin.starts_with("EFI/simurvan") =>
            {
                problems.push(format!(
                    "{}/{bin} differs from the installed limine package's",
                    limine::ESP
                ));
            }
            Some(_) => {}
        }
    }
    let vars = limine::EfiVars {
        dir: host.path(limine::EFIVARS),
    };
    if let (Some(d), Some(c)) = (vars.get("LoaderEntryDefault"), &config)
        && c.entry(&d).is_none()
    {
        problems.push(format!(
            "LoaderEntryDefault names `{d}`, which the config does not have"
        ));
    }
    if esp.join(limine::TRIAL_FAILED).exists() {
        let why = std::fs::read_to_string(esp.join(limine::TRIAL_FAILED)).unwrap_or_default();
        return crate::fail(
            NAME,
            format!(
                "the last new kernel did not boot ({}); the previous kernel is the default",
                why.trim()
            ),
            "undo the update that brought it: sudo simurvan rollback --list",
        );
    }
    if problems.is_empty() {
        let state = if esp.join(limine::LIMINE_PENDING).exists() {
            "a new Limine waits for a boot through it before /EFI/BOOT gets it"
        } else if esp.join(limine::TRIAL).exists() {
            "a new kernel waits for its trial boot"
        } else if esp.join(limine::ARMED).exists() {
            "an update has the previous kernel armed"
        } else {
            "the current kernel is the default"
        };
        crate::pass(
            NAME,
            format!("Limine: config, both fallback slots and EFI binaries in order; {state}"),
        )
    } else {
        crate::fail(
            NAME,
            problems.join("; "),
            "do not update until this is fixed (the previous kernel may have nothing to fall back to); ask for help with this output",
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn host(t: &Path) -> Host {
        Host {
            root: t.to_owned(),
            path_dirs: vec![],
            config_path: None,
        }
    }
    fn w(t: &Path, p: &str, b: &[u8]) {
        let p = t.join(p);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
        assert!(std::fs::write(p, b).is_ok());
    }
    fn limine_host(t: &Path) {
        for (n, b) in [("vmlinuz-linux", "K"), ("initramfs-linux.img", "I")] {
            w(t, &format!("boot/{n}"), b.as_bytes());
        }
        let esp = t.join("boot");
        let files = limine::KernelFiles {
            kernel: "vmlinuz-linux".into(),
            ucode: None,
            initramfs: "initramfs-linux.img".into(),
            fallback_initramfs: None,
        };
        for s in [limine::SLOT_A, limine::SLOT_B] {
            assert!(limine::fill_slot(&esp, s, &esp, &files).is_ok());
        }
        let m = simurvan_system::Machine {
            root: t.to_owned(),
            exec: simurvan_system::System,
        };
        assert!(limine::write_config(&m, &limine::standard(&files, "root=UUID=x rw")).is_ok());
        for b in [
            "usr/share/limine/BOOTX64.EFI",
            "boot/EFI/simurvan/BOOTX64.EFI",
            "boot/EFI/BOOT/BOOTX64.EFI",
        ] {
            w(t, b, b"limine");
        }
        assert!(std::fs::create_dir_all(t.join("sys/firmware/efi/efivars")).is_ok());
    }

    #[test]
    fn a_whole_limine_setup_is_ok() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{}", r.summary);
    }

    #[test]
    fn each_broken_part_is_named() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        w(
            t.path(),
            "boot/simurvan/slot-b/initramfs-linux.img",
            b"changed",
        );
        w(t.path(), "boot/EFI/simurvan/BOOTX64.EFI", b"old limine");
        assert!(std::fs::remove_file(t.path().join("boot/EFI/BOOT/BOOTX64.EFI")).is_ok());
        let mut v = vec![7u8, 0, 0, 0];
        v.extend("nope".encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntryDefault-{}",
                limine::LOADER_GUID
            ),
            &v,
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        for want in [
            "slot-b",
            "differs from the installed limine",
            "EFI/BOOT/BOOTX64.EFI is missing",
            "`nope`",
        ] {
            assert!(r.summary.contains(want), "{want}: {}", r.summary);
        }
    }

    #[test]
    fn a_failed_trial_is_a_failure_with_the_way_back() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        w(
            t.path(),
            &format!("boot/{}", limine::TRIAL_FAILED),
            b"booted simurvan-previous-a instead of simurvan-trial\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.hint.contains("rollback"));
    }

    #[test]
    fn systemd_boot_and_nothing() {
        let Ok(t) = tempfile::tempdir() else { return };
        assert_eq!(check(&host(t.path())).status, Status::Warn);
        assert!(std::fs::create_dir_all(t.path().join("boot/loader/entries")).is_ok());
        assert_eq!(check(&host(t.path())).status, Status::Pass);
    }
}
