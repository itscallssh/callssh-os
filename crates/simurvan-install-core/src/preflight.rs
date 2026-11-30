//! Whether this machine can be installed to, before any question is asked.

use simurvan_system::{Exec, Machine};

/// One check and its outcome, as the interface lists them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Check {
    pub name: &'static str,
    pub ok: bool,
    pub detail: String,
}

/// Memory below which the install does not start.
pub const MIN_MEMORY: u64 = 2 << 30;

/// The checks that need no network: root, the live ISO, UEFI, `x86_64`,
/// memory. The network is checked by the ISO's netcheck, which the
/// interface runs and shows separately.
pub fn checks<E: Exec>(m: &Machine<E>) -> Vec<Check> {
    let mut out = Vec::new();
    let root = m.is_root();
    out.push(Check {
        name: "root",
        ok: root,
        detail: if root {
            "running as root".into()
        } else {
            "run the installer as root (the live ISO logs you in as root)".into()
        },
    });
    let live = m.path("/run/archiso").is_dir();
    out.push(Check {
        name: "live ISO",
        ok: live,
        detail: if live {
            "started from the Simurvan ISO".into()
        } else {
            "the installer only runs from the Simurvan ISO".into()
        },
    });
    let uefi = m.path("/sys/firmware/efi").is_dir();
    out.push(Check {
        name: "UEFI",
        ok: uefi,
        detail: if uefi {
            "UEFI firmware".into()
        } else {
            "start the ISO in UEFI mode (legacy BIOS is not supported)".into()
        },
    });
    let arch = std::env::consts::ARCH;
    out.push(Check {
        name: "x86_64",
        ok: arch == "x86_64",
        detail: format!("this machine is {arch}"),
    });
    let mem = std::fs::read_to_string(m.path("/proc/meminfo"))
        .ok()
        .and_then(|s| {
            s.lines()
                .find_map(|l| l.strip_prefix("MemTotal:"))
                .and_then(|v| {
                    v.split_whitespace()
                        .next()
                        .and_then(|k| k.parse::<u64>().ok())
                })
                .map(|k| k * 1024)
        });
    // TLS to the download servers fails on a wrong clock, and file times
    // in the new system come from it.
    let sync = m
        .exec
        .output("timedatectl", &["show", "-p", "NTPSynchronized", "--value"])
        .map(|s| s.trim() == "yes");
    out.push(Check {
        name: "clock",
        ok: true,
        detail: match sync {
            Ok(true) => "set from the network (NTP)".into(),
            Ok(false) => "not synchronised yet: if downloads fail with TLS errors, check the date (timedatectl)".into(),
            Err(_) => "cannot ask timedatectl".into(),
        },
    });
    out.push(Check {
        name: "memory",
        ok: mem.is_some_and(|b| b >= MIN_MEMORY),
        detail: mem.map_or_else(
            || "cannot read /proc/meminfo".into(),
            |b| format!("{} MiB (2048 MiB needed)", b >> 20),
        ),
    });
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    #[test]
    fn names_each_missing_requirement() {
        let Ok(t) = tempfile::tempdir() else { return };
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
        };
        let c = checks(&m);
        let get = |n: &str| c.iter().find(|x| x.name == n).cloned();
        assert!(get("root").is_some_and(|x| !x.ok));
        assert!(get("live ISO").is_some_and(|x| !x.ok));
        assert!(get("UEFI").is_some_and(|x| !x.ok && x.detail.contains("UEFI mode")));
        assert!(get("memory").is_some_and(|x| !x.ok));
        for d in ["run/archiso", "sys/firmware/efi", "proc/self"] {
            assert!(std::fs::create_dir_all(t.path().join(d)).is_ok());
        }
        assert!(std::fs::write(t.path().join("proc/self/status"), "Uid:\t0\t0\t0\t0\n").is_ok());
        assert!(
            std::fs::write(
                t.path().join("proc/meminfo"),
                "MemTotal:        4028000 kB\n"
            )
            .is_ok()
        );
        let c = checks(&m);
        for n in ["root", "live ISO", "UEFI", "memory"] {
            assert!(c.iter().any(|x| x.name == n && x.ok), "{n}: {c:?}");
        }
    }
}
