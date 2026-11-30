//! The install plan: everything that will happen, in words, and the one way
//! to a plan the install steps accept.

use crate::Error;
use crate::answers::Answers;
use crate::disks::{Disk, human};

/// The EFI system partition's size (ADR 0021: room for the kernel, two
/// slots and the fallback initramfs).
pub const ESP_SIZE: u64 = 1 << 30;
/// Btrfs subvolumes and where they are mounted: today's layout
/// (`simurvan-system::layout`), `@snapshots` outside `@` so a rollback that
/// replaces `@` keeps them.
pub const SUBVOLUMES: [(&str, &str); 5] = [
    ("@", "/"),
    ("@home", "/home"),
    ("@snapshots", "/.snapshots"),
    ("@log", "/var/log"),
    ("@pkg", "/var/cache/pacman/pkg"),
];

/// What the user chose, with the disk it applies to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub disk: Disk,
    pub answers: Answers,
}

/// A plan the user confirmed by typing the disk's path back. The install
/// steps take only this, so nothing can erase a disk without it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Confirmed(Plan);

impl Confirmed {
    pub fn plan(&self) -> &Plan {
        &self.0
    }
}

impl Plan {
    /// A plan for `answers` on one of `disks`.
    ///
    /// # Errors
    ///
    /// Fails when the chosen disk is unknown or may not be erased.
    pub fn new(disks: &[Disk], answers: Answers) -> Result<Self, Error> {
        let disk = disks
            .iter()
            .find(|d| d.path == answers.disk)
            .ok_or_else(|| {
                Error::Disk(format!("{} is not a disk on this machine", answers.disk))
            })?;
        if let Some(why) = &disk.refused {
            return Err(Error::Disk(format!(
                "{} cannot be installed to: {why}",
                disk.path
            )));
        }
        Ok(Self {
            disk: disk.clone(),
            answers,
        })
    }

    /// What will be erased: the disk, and each partition on it.
    pub fn erased(&self) -> Vec<String> {
        let d = &self.disk;
        let mut out = vec![format!(
            "{}  {}  {}{}",
            d.path,
            human(d.size),
            d.model.as_deref().unwrap_or("(no model name)"),
            d.serial
                .as_deref()
                .map(|s| format!("  serial {s}"))
                .unwrap_or_default()
        )];
        if d.parts.is_empty() {
            out.push("no partitions on it".into());
        }
        for p in &d.parts {
            let mut what = vec![human(p.size)];
            what.extend(p.fstype.clone());
            what.extend(p.label.as_ref().map(|l| format!("\"{l}\"")));
            out.push(format!("{}  {}", p.path, what.join("  ")));
        }
        out
    }

    /// What will be written, in order.
    pub fn actions(&self) -> Vec<String> {
        let a = &self.answers;
        let subvols: Vec<&str> = SUBVOLUMES.iter().map(|(s, _)| *s).collect();
        vec![
            format!(
                "Erase all of {} and write a new GPT partition table",
                self.disk.path
            ),
            format!(
                "Partition 1: EFI system partition, {}, FAT32, mounted at /boot",
                human(ESP_SIZE)
            ),
            format!(
                "Partition 2: the rest, {}, btrfs with {}",
                human(self.disk.size.saturating_sub(ESP_SIZE + (2 << 20))),
                subvols.join(" ")
            ),
            "Install Arch Linux as of Simurvan's snapshot day, then Simurvan".into(),
            "Install the Limine boot loader with a fallback to the previous kernel".into(),
            format!("Create the user {} (administrator, with sudo)", a.username),
            format!(
                "Computer name {}, time zone {}, keyboard {}",
                a.hostname, a.timezone, a.keymap
            ),
        ]
    }

    /// Confirm with what the user typed: it must be the disk's path, exactly.
    ///
    /// # Errors
    ///
    /// Fails, changing nothing, when it is anything else.
    pub fn confirm(self, typed: &str) -> Result<Confirmed, Error> {
        if typed == self.disk.path {
            Ok(Confirmed(self))
        } else {
            Err(Error::Answer(format!(
                "you typed `{typed}`, not {}: nothing was changed",
                self.disk.path
            )))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::disks::Part;

    pub(crate) fn disk() -> Disk {
        Disk {
            path: "/dev/vda".into(),
            size: 40 << 30,
            model: Some("QEMU HARDDISK".into()),
            serial: Some("S1".into()),
            transport: None,
            removable: false,
            read_only: false,
            parts: vec![Part {
                path: "/dev/vda1".into(),
                size: 40 << 30,
                fstype: Some("ext4".into()),
                label: Some("data".into()),
                mountpoints: vec![],
            }],
            refused: None,
        }
    }
    fn answers() -> Answers {
        Answers {
            disk: "/dev/vda".into(),
            username: "saman".into(),
            password: "x".into(),
            erase: "/dev/vda".into(),
            ..Answers::default()
        }
    }

    #[test]
    fn says_what_is_erased_and_what_is_written() {
        let Ok(p) = Plan::new(&[disk()], answers()) else {
            return;
        };
        let e = p.erased();
        assert!(e[0].starts_with("/dev/vda  40.0 GiB  QEMU HARDDISK  serial S1"));
        assert!(e[1].contains("/dev/vda1") && e[1].contains("ext4") && e[1].contains("\"data\""));
        let a = p.actions();
        assert!(a[0].contains("Erase all of /dev/vda"));
        assert!(a.iter().any(|x| x.contains("@snapshots")));
        assert!(a.iter().any(|x| x.contains("Limine")));
    }

    #[test]
    fn only_the_exact_disk_path_confirms() {
        let Ok(p) = Plan::new(&[disk()], answers()) else {
            return;
        };
        for typed in ["", "vda", "/dev/vda ", "/dev/VDA", "yes"] {
            assert!(p.clone().confirm(typed).is_err(), "{typed:?}");
        }
        assert!(p.confirm("/dev/vda").is_ok());
    }

    #[test]
    fn a_refused_or_unknown_disk_cannot_be_planned() {
        let mut d = disk();
        d.refused = Some("the Simurvan ISO runs from this disk".into());
        assert!(
            matches!(Plan::new(&[d], answers()), Err(Error::Disk(e)) if e.contains("ISO runs"))
        );
        assert!(Plan::new(&[], answers()).is_err());
    }
}
