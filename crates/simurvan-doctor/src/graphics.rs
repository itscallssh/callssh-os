//! `graphics`: how the desktop draws on this machine (ADR 0036).
//!
//! - the machine layer's client environment (`/etc/simurvan/client.env`):
//!   apps drawing in software on a GPU that needs it (`VMware`'s vmwgfx);
//! - the login screen's watchdog (`/var/lib/simurvan/greeter`): a start
//!   that drew nothing, and software rendering kept for a GPU;
//! - the shell's watchdog (`~/.local/state/simurvan/shell-drew-nothing`):
//!   a session whose rail and island did not show.
//!
//! What a watchdog found is a warning: the machine works, but not the way
//! it should with its GPU.

use crate::{CheckResult, Host, pass, warn};
use std::path::{Path, PathBuf};

const ID: &str = "graphics";
const CLIENT_ENV: &str = "/etc/simurvan/client.env";
const GREETER_LIB: &str = "/var/lib/simurvan/greeter";

/// The person's shell watchdog file, next to their config:
/// `~/.config/simurvan/system.toml` gives `~/.local/state/simurvan/...`.
fn shell_state(config: Option<&Path>) -> Option<PathBuf> {
    let cfg = config?.parent()?.parent()?;
    if cfg.file_name()? != ".config" {
        return None;
    }
    Some(
        cfg.parent()?
            .join(".local/state/simurvan/shell-drew-nothing"),
    )
}

/// A `key\tvalue` line of the shell watchdog's file.
fn field<'a>(text: &'a str, key: &str) -> &'a str {
    text.lines()
        .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('\t')))
        .unwrap_or("?")
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let mut found: Vec<String> = Vec::new();
    let mut hints: Vec<String> = Vec::new();
    let mut notes: Vec<String> = Vec::new();

    let client = host.read(CLIENT_ENV).unwrap_or_default();
    if client
        .lines()
        .any(|l| l.trim() == "LIBGL_ALWAYS_SOFTWARE=1")
    {
        notes.push(format!("apps draw in software ({CLIENT_ENV})"));
    }

    let greeter = |f: &str| {
        host.read(&format!("{GREETER_LIB}/{f}"))
            .map(|t| t.trim().to_owned())
            .filter(|t| !t.is_empty())
    };
    if let Some(gpu) = greeter("drew-nothing") {
        found.push(format!(
            "the login screen drew nothing at its last start (GPU: {gpu})"
        ));
        hints.push(
            "its next start tries software rendering; journalctl -b -1 -t simurvan-greeter says more"
                .into(),
        );
    }
    if let Some(gpu) = greeter("software") {
        found.push(format!(
            "the login screen draws in software: with the GPU it drew nothing (GPU: {gpu})"
        ));
        hints.push(format!(
            "kept until the GPU changes; sudo rm {GREETER_LIB}/software tries the GPU again"
        ));
    }

    if let Some(path) = shell_state(host.config_path.as_deref())
        && let Ok(text) = std::fs::read_to_string(&path)
    {
        let (gpu, when) = (field(&text, "gpu"), field(&text, "when"));
        match field(&text, "result") {
            "software" => {
                found.push(format!(
                    "the desktop shell draws in software: with the GPU it drew nothing (GPU: {gpu}; {when})"
                ));
                hints.push(format!(
                    "rm {} tries the GPU again at the next login",
                    path.display()
                ));
            }
            "nothing" => {
                found.push(format!(
                    "the desktop shell drew nothing, in software too (GPU: {gpu}; {when})"
                ));
                hints.push(
                    "journalctl -t simurvan-shell-watch -t simurvan-session says more".into(),
                );
            }
            _ => {
                found.push(format!(
                    "the desktop shell drew nothing and was started again in software (GPU: {gpu}; {when})"
                ));
                hints.push("journalctl -t simurvan-shell-watch says how it went".into());
            }
        }
    }

    if found.is_empty() {
        let summary = if notes.is_empty() {
            "drawn with the GPU".to_owned()
        } else {
            notes.join("; ")
        };
        return pass(ID, summary);
    }
    found.extend(notes);
    warn(ID, found.join("; "), hints.join("; "))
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
    fn a_gpu_that_draws() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "etc/simurvan/client.env",
            "# Written by `simurvan machine detect`\n# Nothing needed.\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(r.summary, "drawn with the GPU");
    }

    #[test]
    fn vmware_apps_in_software_is_no_warning() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "etc/simurvan/client.env",
            "# Written\nLIBGL_ALWAYS_SOFTWARE=1\nQT_QUICK_BACKEND=software\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("apps draw in software"), "{r}");
    }

    #[test]
    fn the_login_screens_watchdog_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "var/lib/simurvan/greeter/drew-nothing",
            "virtio-pci 0x1af4:0x1050\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(
            r.summary.contains(
                "login screen drew nothing at its last start (GPU: virtio-pci 0x1af4:0x1050)"
            ),
            "{r}"
        );
        std::fs::remove_file(t.path().join("var/lib/simurvan/greeter/drew-nothing")).expect("rm");
        write(
            t.path(),
            "var/lib/simurvan/greeter/software",
            "virtio-pci 0x1af4:0x1050\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("login screen draws in software"), "{r}");
        assert!(r.hint.contains("until the GPU changes"), "{r}");
    }

    #[test]
    fn the_shells_watchdog_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        let f = "home/u/.local/state/simurvan/shell-drew-nothing";
        for (result, want) in [
            ("software", "desktop shell draws in software"),
            ("nothing", "drew nothing, in software too"),
            ("restarted", "started again in software"),
        ] {
            write(
                t.path(),
                f,
                &format!(
                    "gpu\tvmwgfx 0x15ad:0x0405\nwhen\t2026-12-03T10:00:00+00:00\nresult\t{result}\n"
                ),
            );
            let r = check(&host(t.path()));
            assert_eq!(r.status, Status::Warn, "{r}");
            assert!(r.summary.contains(want), "{result}: {r}");
            assert!(r.summary.contains("GPU: vmwgfx 0x15ad:0x0405"), "{r}");
        }
    }

    #[test]
    fn the_state_file_is_found_next_to_the_config() {
        assert_eq!(
            shell_state(Some(Path::new("/home/u/.config/simurvan/system.toml"))),
            Some(PathBuf::from(
                "/home/u/.local/state/simurvan/shell-drew-nothing"
            ))
        );
        assert_eq!(
            shell_state(Some(Path::new("/x/conf/simurvan/system.toml"))),
            None
        );
        assert_eq!(shell_state(None), None);
    }
}
