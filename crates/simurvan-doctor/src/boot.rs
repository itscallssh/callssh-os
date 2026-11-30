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

/// The four parts of Limine's state (installed and pinned, configured,
/// registered, running), each judged on its own evidence. Returns what to
/// say about this boot's loader when it is Limine.
fn loader_checks<E: simurvan_system::Exec>(
    m: &simurvan_system::Machine<E>,
    problems: &mut Vec<String>,
    notes: &mut Vec<String>,
) -> String {
    let st = limine::state(m);
    match (&st.installed, limine::pinned_limine(m)) {
        (None, _) => problems.push("the limine package is not installed".to_owned()),
        (Some(i), Some(p)) if *i != p => problems.push(format!(
            "limine {i} is installed, but the snapshot pins {p} (the version its boot tests proved)"
        )),
        _ => {}
    }
    match st.registered {
        Some(true) => {}
        Some(false) => notes.push(format!(
            "no firmware boot entry in BootOrder starts /{}; the firmware falls back to /{}",
            limine::LIMINE_PRIMARY,
            limine::LIMINE_REMOVABLE
        )),
        None => notes.push("the firmware's boot entries cannot be read".to_owned()),
    }
    match &st.running {
        limine::Loader::Limine(v) => format!("this boot came through Limine {v}"),
        limine::Loader::Other(o) => {
            problems.push(format!(
                "this boot came through {o}, not Limine: the update's fallback kernels and trial boots only work through Limine"
            ));
            String::new()
        }
        limine::Loader::NotUefi => {
            problems.push(
                "this boot did not come through UEFI firmware; Simurvan's Limine setup is UEFI only".to_owned(),
            );
            String::new()
        }
        limine::Loader::Unknown => {
            notes.push(
                "which loader started this boot is unknown (no LoaderInfo variable)".to_owned(),
            );
            String::new()
        }
    }
}

/// The result from what the checks found.
fn verdict(
    esp: &std::path::Path,
    problems: &[String],
    notes: &[String],
    running: &str,
) -> CheckResult {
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
    if problems.is_empty() && !notes.is_empty() {
        return crate::warn(
            NAME,
            format!("Limine is in order, but {}", notes.join("; ")),
            "updates still work; this is what doctor could not confirm, or what the firmware lacks",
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
            format!(
                "Limine: config, both fallback slots, EFI binaries and firmware entry in order; {state}; {running}"
            ),
        )
    } else {
        crate::fail(
            NAME,
            problems.join("; "),
            "do not update until this is fixed (the previous kernel may have nothing to fall back to); ask for help with this output",
        )
    }
}

pub fn check(host: &Host) -> CheckResult {
    let m = simurvan_system::Machine {
        root: host.root.clone(),
        exec: simurvan_system::System,
    };
    let esp = host.path(limine::ESP);
    if !limine::configured(&m) {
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
    let mut notes = Vec::new();
    let running = loader_checks(&m, &mut problems, &mut notes);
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
    verdict(&esp, &problems, &notes, &running)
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
        w(
            t,
            "var/lib/pacman/local/limine-12.11.1-1/desc",
            b"%NAME%\nlimine\n\n%VERSION%\n12.11.1-1\n",
        );
        w(t, "usr/lib/simurvan-snapshot/pins", b"limine 12.11.1-1\n");
        loader_info(t, "Limine 12.11.1");
        w(
            t,
            &format!("sys/firmware/efi/efivars/Boot0001-{}", limine::GLOBAL_GUID),
            &limine::load_option_bytes("Simurvan", [1; 16], "\\EFI\\simurvan\\BOOTX64.EFI"),
        );
        w(
            t,
            &format!("sys/firmware/efi/efivars/BootOrder-{}", limine::GLOBAL_GUID),
            &[7, 0, 0, 0, 1, 0],
        );
    }
    fn loader_info(t: &Path, v: &str) {
        let mut b = vec![7u8, 0, 0, 0];
        b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        w(
            t,
            &format!(
                "sys/firmware/efi/efivars/LoaderInfo-{}",
                limine::LOADER_GUID
            ),
            &b,
        );
    }
    fn efivar(t: &Path, name: &str, guid: &str) -> std::path::PathBuf {
        t.join(format!("sys/firmware/efi/efivars/{name}-{guid}"))
    }

    #[test]
    fn a_whole_limine_setup_is_ok() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{}", r.summary);
        assert!(
            r.summary.contains("this boot came through Limine 12.11.1"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn a_stale_config_on_a_machine_booted_by_another_loader_fails() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        loader_info(t.path(), "systemd-boot 258.2-1-arch");
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("came through systemd-boot"),
            "{}",
            r.summary
        );
        // No UEFI at all.
        assert!(std::fs::remove_dir_all(t.path().join("sys/firmware/efi")).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("did not come through UEFI"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn an_unknown_loader_or_a_missing_firmware_entry_is_a_warning_not_a_pass() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        assert!(std::fs::remove_file(efivar(t.path(), "LoaderInfo", limine::LOADER_GUID)).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("unknown"), "{}", r.summary);
        loader_info(t.path(), "Limine 12.11.1");
        assert!(std::fs::remove_file(efivar(t.path(), "BootOrder", limine::GLOBAL_GUID)).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(
            r.summary.contains("no firmware boot entry"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn limine_other_than_the_snapshot_pin_or_missing_fails() {
        let Ok(t) = tempfile::tempdir() else { return };
        limine_host(t.path());
        w(
            t.path(),
            "usr/lib/simurvan-snapshot/pins",
            b"limine 12.12.0-1\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("snapshot pins 12.12.0-1"),
            "{}",
            r.summary
        );
        assert!(
            std::fs::remove_dir_all(t.path().join("var/lib/pacman/local/limine-12.11.1-1")).is_ok()
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("not installed"), "{}", r.summary);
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
