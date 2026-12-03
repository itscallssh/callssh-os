//! `layers`: the three layers every desktop section is read from
//! (ADR 0028 decision 2), each with its state:
//!
//! - system  `/usr/share/simurvan`: the package's, sealed (`system-files`
//!   verifies every file);
//! - machine `/etc/simurvan`: written by the installer and
//!   `simurvan machine detect`, or the admin's own;
//! - user    `~/.config/simurvan`: one file per section, the user's.
//!
//! It warns when the machine layer was never written on a system whose
//! package writes it at every boot, and when something outside the package
//! still names the old home of Simurvan's programs (`/usr/lib/simurvan`).

use crate::{CheckResult, Host, pass, warn};
use std::path::Path;

const ID: &str = "layers";
/// The sections of the desktop, in load order, then the shell's.
pub(crate) const SECTIONS: [&str; 8] = [
    "monitors",
    "env",
    "input",
    "look",
    "apps",
    "autostart",
    "rules",
    "keys",
];
const SHELL_SECTIONS: [&str; 2] = ["bar", "panels"];
/// The first line of a file `simurvan machine detect` wrote.
const MARKERS: [&str; 2] = [
    "-- Written by `simurvan machine detect`",
    "# Written by `simurvan machine detect`",
];
/// Written at every boot by the package's service: missing means it never ran.
const DETECTED: [&str; 3] = ["monitors.lua", "env.lua", "machine.txt"];
const MACHINE_SERVICE: &str = "/usr/lib/systemd/system/simurvan-machine.service";
/// Places outside the package that could still start an old path.
const OLD_PATH_PLACES: [&str; 3] = ["/etc/systemd/system", "/etc/greetd", "/etc/pacman.d/hooks"];

fn names(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .map(|r| {
            r.filter_map(Result::ok)
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// Files under `dir` (two levels: drop-in directories) that name
/// `/usr/lib/simurvan/`.
fn old_path_users(dir: &Path, out: &mut Vec<String>, depth: u8) {
    for n in names(dir) {
        let p = dir.join(&n);
        if p.is_dir() && depth > 0 {
            old_path_users(&p, out, depth - 1);
        } else if std::fs::read_to_string(&p).is_ok_and(|t| t.contains("/usr/lib/simurvan/")) {
            out.push(p.display().to_string());
        }
    }
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let mut warnings: Vec<String> = Vec::new();
    let mut hints: Vec<String> = Vec::new();

    // System.
    let system = if host.path("/usr/share/simurvan/MANIFEST.sha256").is_file() {
        "system sealed".to_owned()
    } else if host.path("/usr/share/simurvan").is_dir() {
        "system not sealed".to_owned()
    } else {
        "system missing".to_owned()
    };

    // Machine.
    let etc = host.path("/etc/simurvan");
    let mut machine: Vec<String> = Vec::new();
    for n in names(&etc) {
        let Some(stem) = n
            .strip_suffix(".lua")
            .or_else(|| n.strip_suffix(".json"))
            .or_else(|| {
                (n == "machine.txt" || n == "repo.conf" || n == "client.env").then_some(n.as_str())
            })
        else {
            continue;
        };
        let text = std::fs::read_to_string(etc.join(&n)).unwrap_or_default();
        let who = if MARKERS.iter().any(|m| text.starts_with(m)) {
            "detected"
        } else if n == "keyboard.lua" {
            "installer"
        } else {
            "admin"
        };
        machine.push(format!("{stem} ({who})"));
    }
    let missing: Vec<&str> = DETECTED
        .iter()
        .copied()
        .filter(|f| !etc.join(f).is_file())
        .collect();
    if !missing.is_empty() && host.path(MACHINE_SERVICE).is_file() {
        warnings.push(format!("machine layer lacks {}", missing.join(", ")));
        hints.push("write it now: sudo simurvan machine detect".into());
    }
    let machine = if machine.is_empty() {
        "machine empty".to_owned()
    } else {
        format!("machine: {}", machine.join(", "))
    };

    // User.
    let user = match host.config_path.as_deref().and_then(Path::parent) {
        Some(dir) => {
            let have: Vec<&str> = SECTIONS
                .iter()
                .map(|s| (*s, "lua"))
                .chain(SHELL_SECTIONS.iter().map(|s| (*s, "json")))
                .filter(|(s, ext)| dir.join(format!("{s}.{ext}")).is_file())
                .map(|(s, _)| s)
                .collect();
            if have.is_empty() {
                "user: no section files (defaults)".to_owned()
            } else {
                format!(
                    "user: {} of {} sections",
                    have.len(),
                    SECTIONS.len() + SHELL_SECTIONS.len()
                )
            }
        }
        None => "user: no home".to_owned(),
    };

    // The old home of Simurvan's programs, still named outside the package.
    let mut old = Vec::new();
    for place in OLD_PATH_PLACES {
        old_path_users(&host.path(place), &mut old, 1);
    }
    if !old.is_empty() {
        let root = host.root.display().to_string();
        let shown: Vec<String> = old
            .iter()
            .map(|p| {
                let p = p.strip_prefix(root.trim_end_matches('/')).unwrap_or(p);
                if p.starts_with('/') {
                    p.to_owned()
                } else {
                    format!("/{p}")
                }
            })
            .collect();
        warnings.push(format!(
            "{} still names /usr/lib/simurvan",
            shown.join(", ")
        ));
        hints
            .push("use /usr/share/simurvan/bin/ there; the old links go in a later release".into());
    }

    let summary = format!("{system} · {machine} · {user}");
    if warnings.is_empty() {
        pass(ID, summary)
    } else {
        warn(
            ID,
            format!("{summary}; {}", warnings.join("; ")),
            hints.join("; "),
        )
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use crate::Status;

    fn write(root: &Path, rel: &str, text: &str) {
        let p = root.join(rel);
        std::fs::create_dir_all(p.parent().expect("parent")).expect("mkdir");
        std::fs::write(p, text).expect("write");
    }

    fn host(root: &Path) -> Host {
        Host {
            root: root.to_owned(),
            path_dirs: vec![],
            config_path: Some(root.join("home/u/.config/simurvan/system.toml")),
        }
    }

    #[test]
    fn every_layer_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(r, "usr/share/simurvan/MANIFEST.sha256", "");
        write(r, "usr/lib/systemd/system/simurvan-machine.service", "");
        write(r, "etc/simurvan/keyboard.lua", "hl.config({})\n");
        write(
            r,
            "etc/simurvan/monitors.lua",
            "-- Written by `simurvan machine detect` x\n",
        );
        write(r, "etc/simurvan/env.lua", "-- mine\n");
        write(
            r,
            "etc/simurvan/machine.txt",
            "# Written by `simurvan machine detect` x\n",
        );
        write(r, "home/u/.config/simurvan/keys.lua", "");
        write(r, "home/u/.config/simurvan/bar.json", "{}");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Pass, "{c}");
        assert!(c.summary.contains("system sealed"), "{c}");
        assert!(
            c.summary.contains(
                "env (admin), keyboard (installer), machine.txt (detected), monitors (detected)"
            ),
            "{c}"
        );
        assert!(c.summary.contains("user: 2 of 10 sections"), "{c}");
    }

    #[test]
    fn a_machine_layer_never_written_is_a_warning() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(r, "usr/share/simurvan/MANIFEST.sha256", "");
        write(r, "usr/lib/systemd/system/simurvan-machine.service", "");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(
            c.summary
                .contains("machine layer lacks monitors.lua, env.lua, machine.txt"),
            "{c}"
        );
        assert!(c.hint.contains("sudo simurvan machine detect"));
        // Before the package that writes it, nothing to say.
        std::fs::remove_file(r.join("usr/lib/systemd/system/simurvan-machine.service"))
            .expect("rm");
        assert_eq!(check(&host(r)).status, Status::Pass);
    }

    #[test]
    fn the_old_home_named_outside_the_package_is_a_warning() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(
            r,
            "etc/systemd/system/greetd.service.d/override.conf",
            "[Service]\nExecStart=/usr/lib/simurvan/greeter\n",
        );
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(
            c.summary.contains(
                "/etc/systemd/system/greetd.service.d/override.conf still names /usr/lib/simurvan"
            ),
            "{c}"
        );
    }
}
