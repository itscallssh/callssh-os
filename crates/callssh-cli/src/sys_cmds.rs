//! `callssh update`, `callssh rollback` and `callssh boot backup`.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use callssh_system::{Error, Machine, boot, rollback as rb, snapper, update as up};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

fn fail(e: &Error) -> ExitCode {
    eprintln!("error: {e}");
    match e {
        Error::Invalid(_)
        | Error::NotRoot
        | Error::Busy(_)
        | Error::Layout(_)
        | Error::NoSpace(_) => ExitCode::from(EXIT_USAGE),
        Error::Io { .. } | Error::Spawn { .. } => ExitCode::from(EXIT_IO),
        Error::Failed { .. } => ExitCode::from(EXIT_FAILED),
    }
}

/// The home directory of `user` from an `/etc/passwd`-format text.
fn home_of(passwd: &str, user: &str) -> Option<PathBuf> {
    passwd.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        (f.len() >= 7 && f[0] == user && f[5].starts_with('/')).then(|| PathBuf::from(f[5]))
    })
}

/// The system.toml an update should obey. Under sudo this is the invoking
/// user's file, not root's.
fn config_path(file: Option<PathBuf>) -> Option<PathBuf> {
    if file.is_some() {
        return file;
    }
    if let Ok(user) = std::env::var("SUDO_USER")
        && user != "root"
        && let Some(home) = std::fs::read_to_string("/etc/passwd")
            .ok()
            .and_then(|p| home_of(&p, &user))
    {
        return Some(home.join(".config/callssh/system.toml"));
    }
    callssh_config::default_path()
}

/// Update settings from system.toml, or the defaults when there is none.
fn settings(file: Option<PathBuf>) -> Result<callssh_config::Update, ExitCode> {
    let Some(path) = config_path(file) else {
        return Ok(callssh_config::Update::default());
    };
    if !path.exists() {
        return Ok(callssh_config::Update::default());
    }
    match callssh_config::load(&path) {
        Ok(l) => Ok(l.config.update),
        Err(e) => {
            eprintln!("error: {e}");
            eprintln!("       fix it (`callssh config check`) before updating");
            Err(ExitCode::from(EXIT_USAGE))
        }
    }
}

pub fn update(dry_run: bool, yes: bool, file: Option<PathBuf>) -> ExitCode {
    let cfg = match settings(file) {
        Ok(c) => c,
        Err(c) => return c,
    };
    let opts = up::Options {
        dry_run,
        yes,
        snapshot: cfg.snapshot_before_update,
        keep_snapshots: cfg.keep_snapshots,
    };
    let m = Machine::system();
    match up::run(&m, opts) {
        Ok(up::Outcome::Pending(list)) => {
            println!("{} package(s) would be upgraded:", list.len());
            for l in list {
                println!("  {l}");
            }
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::UpToDate) => {
            println!("Everything is up to date.");
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::Unchanged { pacman_code, .. }) => {
            if pacman_code == 0 {
                println!("Nothing was changed.");
                ExitCode::SUCCESS
            } else {
                eprintln!("pacman stopped (exit {pacman_code}) before changing anything.");
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Updated {
            pre,
            post,
            reboot,
            warnings,
        }) => {
            println!("Updated. Snapshots {pre} (before) and {post} (after).");
            for w in warnings {
                eprintln!("warning: {w}");
            }
            if reboot {
                println!("The kernel was updated: reboot when convenient.");
            }
            println!("Changed your mind? `sudo callssh rollback {pre}` and reboot.");
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::UpdatedUnprotected { reboot, problems }) => {
            println!("Updated without snapshots (update.snapshot_before_update is off).");
            for p in &problems {
                eprintln!("problem: {p}");
            }
            if reboot {
                println!("The kernel was updated: reboot when convenient.");
            }
            if problems.is_empty() {
                ExitCode::SUCCESS
            } else {
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Undone { pre, reasons, .. }) => {
            eprintln!("The update was undone; your system is as it was (snapshot {pre}).");
            for r in reasons {
                eprintln!("  because: {r}");
            }
            ExitCode::from(EXIT_FAILED)
        }
        Err(e) => fail(&e),
    }
}

pub fn recover(reboot_if_needed: bool) -> ExitCode {
    let m = Machine::system();
    match up::recover(&m) {
        Ok(up::Recovered::Nothing) => {
            println!("No unfinished update.");
            ExitCode::SUCCESS
        }
        Ok(up::Recovered::Closed { phase }) => {
            println!("An update stopped before changing anything ({phase}); closed it.");
            ExitCode::SUCCESS
        }
        Ok(up::Recovered::Kept { pre, post }) => {
            println!(
                "The last update had finished and was healthy (snapshots {pre}..{post}); kept it."
            );
            ExitCode::SUCCESS
        }
        Ok(up::Recovered::Undone { pre, reboot }) => {
            println!(
                "An interrupted update was undone; your system is as it was (snapshot {pre})."
            );
            if reboot {
                if reboot_if_needed {
                    println!(
                        "The running kernel was the interrupted update's: rebooting into the restored one."
                    );
                    return match std::process::Command::new("systemctl")
                        .arg("reboot")
                        .status()
                    {
                        Ok(s) if s.success() => ExitCode::SUCCESS,
                        _ => {
                            eprintln!("error: could not reboot; reboot by hand");
                            ExitCode::from(EXIT_FAILED)
                        }
                    };
                }
                println!("Reboot now: the running kernel's modules were undone with the update.");
            }
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn rollback(number: Option<u32>, list: bool) -> ExitCode {
    let m = Machine::system();
    if list {
        return match snapper::list(&m.exec) {
            Ok(snaps) => {
                print_list(&snaps);
                ExitCode::SUCCESS
            }
            Err(e) => fail(&e),
        };
    }
    let Some(n) = number else {
        eprintln!("error: give a snapshot number, or --list");
        return ExitCode::from(EXIT_USAGE);
    };
    match rb::run(&m, n, callssh_system::now_unix()) {
        Ok(done) => {
            println!(
                "Snapshot {} will be your system from the next boot.",
                done.number
            );
            println!(
                "The current system is kept as the subvolume {}.",
                done.kept_as
            );
            println!("Reboot now: `systemctl reboot`.");
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

fn print_list(snaps: &[snapper::Snapshot]) {
    if snaps.is_empty() {
        println!("No snapshots yet.");
        return;
    }
    println!("{:>5}  {:<19}  {:<6}  description", "#", "date", "type");
    for s in snaps {
        let kind = match (s.kind.as_str(), s.pre_number) {
            ("post", Some(p)) => format!("after {p}"),
            ("pre", _) => "before".to_owned(),
            (k, _) => k.to_owned(),
        };
        println!(
            "{:>5}  {:<19}  {:<6}  {}",
            s.number, s.date, kind, s.description
        );
    }
    println!(
        "Roll back with `sudo callssh rollback <#>`; a \"before\" snapshot is the system before an update."
    );
}

pub fn boot_backup() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match boot::backup(&m) {
        Ok(names) => {
            println!(
                "Copied {} kernel file(s) to {}.",
                names.len(),
                Path::new(boot::BACKUP_DIR).display()
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

#[cfg(test)]
mod tests {
    use super::home_of;
    use std::path::PathBuf;

    #[test]
    fn finds_a_users_home() {
        let p = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000:Saman:/home/saman:/bin/bash\nbad:line\n";
        assert_eq!(home_of(p, "saman"), Some(PathBuf::from("/home/saman")));
        assert_eq!(home_of(p, "nobody"), None);
        assert_eq!(home_of(p, "bad"), None);
    }
}
