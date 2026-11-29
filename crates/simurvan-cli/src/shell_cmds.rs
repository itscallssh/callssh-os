//! Commands the simurvan shell calls: status, Wi-Fi, brightness, power
//! profile, do not disturb, night light, and the project list.
//!
//! Output for the shell is JSON (one object per line for `--watch`). Errors
//! go to stderr as one line, with the usual exit codes.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use clap::Subcommand;
use serde::Serialize;
use simurvan_status::{Error, Host, System};
use std::io::{Read, Write};
use std::process::ExitCode;
use std::time::Duration;

#[derive(Debug, Subcommand)]
pub enum WifiCmd {
    /// Networks in range, as JSON.
    List {
        /// Ask the card for a fresh scan first (slower).
        #[arg(long)]
        rescan: bool,
    },
    /// Connect to a network. A password, when needed, is read from stdin
    /// with --password-stdin; it never goes on a command line.
    Connect {
        ssid: String,
        #[arg(long)]
        password_stdin: bool,
    },
    /// Disconnect from the current network.
    Disconnect,
    /// Remove a saved network.
    Forget { ssid: String },
    /// Turn the Wi-Fi radio on.
    On,
    /// Turn the Wi-Fi radio off.
    Off,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum OnOff {
    On,
    Off,
}

impl OnOff {
    fn on(self) -> bool {
        self == Self::On
    }
}

fn host() -> Result<Host<System>, ExitCode> {
    Host::system().map_err(|e| {
        eprintln!("error: {e}");
        ExitCode::from(EXIT_IO)
    })
}

fn fail(e: &Error) -> ExitCode {
    eprintln!("error: {e}");
    match e {
        Error::Invalid(_) | Error::Unsupported(_) => ExitCode::from(EXIT_USAGE),
        Error::Io { .. } | Error::Spawn { .. } => ExitCode::from(EXIT_IO),
        Error::Timeout { .. } | Error::Failed { .. } => ExitCode::from(EXIT_FAILED),
    }
}

fn done(r: Result<(), Error>) -> ExitCode {
    match r {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => fail(&e),
    }
}

fn print_json<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(s) => {
            println!("{s}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan status [--watch]`.
///
/// With `--watch`, the file-backed parts (battery, brightness, night light)
/// are read every `interval` seconds; they cost a few file reads and start
/// no processes. The helper-backed parts (Wi-Fi, power profile, do not
/// disturb) start processes, so they are refreshed only every
/// `helper_interval` seconds. The shell gets those live from D-Bus anyway
/// and runs `simurvan status` once after each change it makes; here they are
/// a fallback.
pub fn status(watch: bool, interval: u64, helper_interval: u64) -> ExitCode {
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    if !watch {
        return print_json(&simurvan_status::read(&h));
    }
    let interval = Duration::from_secs(interval.clamp(1, 60));
    let helper_every = Duration::from_secs(helper_interval.clamp(5, 3600));
    let mut helpers = simurvan_status::read_helpers(&h);
    let mut helpers_at = std::time::Instant::now();
    let mut last = String::new();
    let stdout = std::io::stdout();
    loop {
        if helpers_at.elapsed() >= helper_every {
            helpers = simurvan_status::read_helpers(&h);
            helpers_at = std::time::Instant::now();
        }
        let Ok(line) = serde_json::to_string(&simurvan_status::read_with(&h, &helpers)) else {
            return ExitCode::from(EXIT_FAILED);
        };
        if line != last {
            let mut out = stdout.lock();
            // The reader went away (the shell restarted): stop quietly.
            if writeln!(out, "{line}").and_then(|()| out.flush()).is_err() {
                return ExitCode::SUCCESS;
            }
            last = line;
        }
        std::thread::sleep(interval);
    }
}

pub fn wifi(cmd: WifiCmd) -> ExitCode {
    use simurvan_status::wifi;
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    match cmd {
        WifiCmd::List { rescan } => match wifi::list(&h, rescan) {
            Ok(nets) => print_json(&nets),
            Err(e) => fail(&e),
        },
        WifiCmd::Connect {
            ssid,
            password_stdin,
        } => {
            let password = if password_stdin {
                let mut s = String::new();
                if let Err(e) = std::io::stdin().take(256).read_to_string(&mut s) {
                    eprintln!("error: could not read the password: {e}");
                    return ExitCode::from(EXIT_IO);
                }
                // One trailing newline from `echo` or a pipe is not part of it.
                if s.ends_with('\n') {
                    s.pop();
                }
                Some(s)
            } else {
                None
            };
            done(wifi::connect(&h, &ssid, password.as_deref()))
        }
        WifiCmd::Disconnect => done(wifi::disconnect(&h)),
        WifiCmd::Forget { ssid } => done(wifi::forget(&h, &ssid)),
        WifiCmd::On => done(wifi::set_radio(&h, true)),
        WifiCmd::Off => done(wifi::set_radio(&h, false)),
    }
}

/// What `simurvan brightness` was asked to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BrightnessOp {
    Set(u8),
    Step(i16),
}

fn parse_brightness(v: &str) -> Result<BrightnessOp, Error> {
    let v = v.trim().trim_end_matches('%');
    let bad = || Error::Invalid(format!("brightness must be 0..=100, +N or -N, got {v:?}"));
    if let Some(rest) = v.strip_prefix('+') {
        let n: u8 = rest.parse().map_err(|_| bad())?;
        return Ok(BrightnessOp::Step(i16::from(n.min(100))));
    }
    if let Some(rest) = v.strip_prefix('-') {
        let n: u8 = rest.parse().map_err(|_| bad())?;
        return Ok(BrightnessOp::Step(-i16::from(n.min(100))));
    }
    v.parse::<u8>().map(BrightnessOp::Set).map_err(|_| bad())
}

pub fn brightness(value: Option<&str>, dim: Option<u8>, restore: bool) -> ExitCode {
    use simurvan_status::backlight;
    // Validate before touching the machine, so usage errors are exit 2
    // even where there is no backlight.
    let op = match value.map(parse_brightness).transpose() {
        Ok(op) => op,
        Err(e) => return fail(&e),
    };
    if let Some(BrightnessOp::Set(p)) = op
        && p > 100
    {
        return fail(&Error::Invalid(format!(
            "brightness must be 0..=100, got {p}"
        )));
    }
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    let r = match (op, dim, restore) {
        (Some(BrightnessOp::Set(p)), _, _) => backlight::set(&h, p).map(Some),
        (Some(BrightnessOp::Step(d)), _, _) => backlight::step(&h, d).map(Some),
        (None, Some(p), _) => backlight::dim(&h, p).map(Some),
        (None, None, true) => backlight::restore(&h),
        (None, None, false) => Err(Error::Invalid("nothing to do".into())),
    };
    match r {
        Ok(Some(p)) => {
            println!("{p}");
            ExitCode::SUCCESS
        }
        Ok(None) => ExitCode::SUCCESS,
        Err(e) => fail(&e),
    }
}

pub fn power_profile(profile: &str) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_power_profile(&h, profile)),
        Err(c) => c,
    }
}

pub fn dnd(v: OnOff) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_dnd(&h, v.on())),
        Err(c) => c,
    }
}

pub fn night_light(v: OnOff) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_night_light(&h, v.on())),
        Err(c) => c,
    }
}

#[derive(Debug, Serialize)]
struct ProjectOut {
    name: String,
    path: String,
    icon: Option<String>,
}

/// Projects from system.toml, as JSON. A missing config is an empty list,
/// not an error, so a fresh machine still gets a working rail.
pub fn project_list(path: Option<std::path::PathBuf>) -> ExitCode {
    let Some(path) = path.or_else(simurvan_config::default_path) else {
        return print_json(&Vec::<ProjectOut>::new());
    };
    if !path.exists() {
        return print_json(&Vec::<ProjectOut>::new());
    }
    match simurvan_config::load(&path) {
        Ok(l) => {
            let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
            print_json(
                &l.config
                    .projects
                    .into_iter()
                    .map(|p| ProjectOut {
                        name: p.name,
                        // `~/` is expanded here: the shell hands this path to
                        // git and the terminal, and neither expands `~`.
                        path: simurvan_config::expand_home(&p.path, home.as_deref())
                            .to_string_lossy()
                            .into_owned(),
                        icon: p.icon,
                    })
                    .collect::<Vec<_>>(),
            )
        }
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{BrightnessOp, parse_brightness};

    #[test]
    fn brightness_values() {
        assert_eq!(parse_brightness("40").ok(), Some(BrightnessOp::Set(40)));
        assert_eq!(parse_brightness("40%").ok(), Some(BrightnessOp::Set(40)));
        assert_eq!(parse_brightness("+5").ok(), Some(BrightnessOp::Step(5)));
        assert_eq!(parse_brightness("-5%").ok(), Some(BrightnessOp::Step(-5)));
        assert_eq!(parse_brightness("+250").ok(), Some(BrightnessOp::Step(100)));
        assert!(parse_brightness("+300").is_err());
        assert!(parse_brightness("abc").is_err());
        assert!(parse_brightness("").is_err());
    }
}
