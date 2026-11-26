//! `callssh`: the command-line entry point of callssh OS.
//!
//! Exit codes are part of the public interface (see docs/CLI.md):
//! 0 success, 1 a check or validation failed, 2 usage error, 3 I/O error.

use callssh_config::{ConfigError, Severity};
use callssh_doctor::{Host, Status};
use clap::{Parser, Subcommand};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const EXIT_FAILED: u8 = 1;
const EXIT_IO: u8 = 3;

#[derive(Debug, Parser)]
#[command(
    name = "callssh",
    version,
    about = "callssh OS — the system that remembers your work"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Read-only health checks for this machine. Safe to run anytime.
    Doctor,
    /// Work with system.toml.
    #[command(subcommand)]
    Config(ConfigCmd),
}

#[derive(Debug, Subcommand)]
enum ConfigCmd {
    /// Print the config path in use.
    Path {
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Validate the config without changing anything.
    Check {
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Write the example config. Never overwrites unless --force, and then
    /// keeps the old file as system.toml.bak.
    Init {
        #[arg(long)]
        file: Option<PathBuf>,
        #[arg(long)]
        force: bool,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match cli.command {
        Command::Doctor => doctor(),
        Command::Config(c) => match c {
            ConfigCmd::Path { file } => with_path(file, |p| {
                println!("{}", p.display());
                ExitCode::SUCCESS
            }),
            ConfigCmd::Check { file } => with_path(file, |p| config_check(&p)),
            ConfigCmd::Init { file, force } => with_path(file, |p| config_init(&p, force)),
        },
    }
}

fn with_path(file: Option<PathBuf>, f: impl FnOnce(PathBuf) -> ExitCode) -> ExitCode {
    if let Some(p) = file.or_else(callssh_config::default_path) {
        f(p)
    } else {
        eprintln!("error: cannot find a config location; set $HOME or pass --file");
        ExitCode::from(EXIT_IO)
    }
}

fn doctor() -> ExitCode {
    let results = callssh_doctor::run_all(&Host::system());
    for r in &results {
        println!("{r}");
    }
    match callssh_doctor::overall(&results) {
        Status::Fail => {
            println!("\nSome checks failed.");
            ExitCode::from(EXIT_FAILED)
        }
        Status::Warn => {
            println!("\nUsable, with warnings.");
            ExitCode::SUCCESS
        }
        Status::Pass => {
            println!("\nAll checks passed.");
            ExitCode::SUCCESS
        }
    }
}

fn config_check(path: &Path) -> ExitCode {
    match callssh_config::load(path) {
        Ok(loaded) => {
            for w in &loaded.warnings {
                println!("{w}");
            }
            println!("{}: ok", path.display());
            ExitCode::SUCCESS
        }
        Err(ConfigError::Invalid { diagnostics, .. }) => {
            for d in &diagnostics {
                println!("{d}");
            }
            let n = diagnostics
                .iter()
                .filter(|d| d.severity == Severity::Error)
                .count();
            eprintln!("{}: {n} error(s)", path.display());
            ExitCode::from(EXIT_FAILED)
        }
        Err(e @ ConfigError::Parse { .. }) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
        Err(e @ ConfigError::Io { .. }) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_IO)
        }
    }
}

fn config_init(path: &Path, force: bool) -> ExitCode {
    if path.exists() && !force {
        eprintln!(
            "error: {} already exists; nothing changed (use --force to replace it, a backup is kept)",
            path.display()
        );
        return ExitCode::from(EXIT_FAILED);
    }
    match write_atomic_with_backup(path, callssh_config::EXAMPLE.as_bytes()) {
        Ok(backup) => {
            if let Some(b) = backup {
                println!("previous config saved to {}", b.display());
            }
            println!("wrote {}", path.display());
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: could not write {}: {e}", path.display());
            ExitCode::from(EXIT_IO)
        }
    }
}

/// Write `bytes` to `path` so that a crash at any point leaves either the old
/// file or the new one, never a partial file: write to a temp file in the same
/// directory, fsync it, then rename over the target. An existing target is
/// first copied to `<name>.bak`.
fn write_atomic_with_backup(path: &Path, bytes: &[u8]) -> std::io::Result<Option<PathBuf>> {
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;

    let backup = if path.exists() {
        let mut name = path.file_name().unwrap_or_default().to_os_string();
        name.push(".bak");
        let b = dir.join(name);
        std::fs::copy(path, &b)?;
        Some(b)
    } else {
        None
    };

    let mut tmp_name = std::ffi::OsString::from(".");
    tmp_name.push(path.file_name().unwrap_or_default());
    tmp_name.push(format!(".tmp-{}", std::process::id()));
    let tmp = dir.join(tmp_name);
    let result = (|| {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        std::fs::rename(&tmp, path)?;
        // Persist the rename itself.
        std::fs::File::open(dir)?.sync_all()
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result.map(|()| backup)
}
