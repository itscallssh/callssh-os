//! `simurvan-installer`: install Simurvan from the live ISO (ADR 0022).
//!
//! ```text
//! simurvan-installer                 the guided install (terminal interface)
//! simurvan-installer --no-reboot     the same, back to the shell when done
//! simurvan-installer --answers FILE  unattended, from KEY=VALUE lines
//! simurvan-installer --plan FILE     show what the answers would do, change nothing
//! ```

mod tui;

use simurvan_install_core::answers::Answers;
use simurvan_install_core::plan::Plan;
use simurvan_install_core::steps::{self, Env, Event};
use simurvan_install_core::{disks, preflight};
use simurvan_system::Machine;
use std::path::Path;
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let r = match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        [] => tui::run(true),
        ["--no-reboot"] => tui::run(false),
        ["--answers", f] => unattended(f, true),
        ["--plan", f] => unattended(f, false),
        ["--render", dir] => tui::render_all(std::path::Path::new(dir)),
        ["-h" | "--help"] => {
            println!(
                "simurvan-installer [--no-reboot | --answers FILE | --plan FILE | --render DIR]"
            );
            Ok(())
        }
        _ => Err(
            "usage: simurvan-installer [--no-reboot | --answers FILE | --plan FILE | --render DIR]"
                .to_owned(),
        ),
    };
    match r {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

#[allow(
    clippy::many_single_char_names,
    reason = "m for the machine, a for the answers, as in the core"
)]
fn unattended(file: &str, install: bool) -> Result<(), String> {
    let m = Machine::system();
    let failed: Vec<_> = preflight::checks(&m)
        .into_iter()
        .filter(|c| !c.ok)
        .collect();
    if install && !failed.is_empty() {
        return Err(failed
            .iter()
            .map(|c| format!("{}: {}", c.name, c.detail))
            .collect::<Vec<_>>()
            .join("; "));
    }
    let text = std::fs::read_to_string(file).map_err(|e| format!("{file}: {e}"))?;
    let a = Answers::parse(&text).map_err(|e| format!("{file}: {e}"))?;
    a.check(Path::new("/usr/share/zoneinfo"))
        .map_err(|e| format!("{file}: {e}"))?;
    if install {
        steps::release_previous(&m, &Env::default());
    }
    let boot = disks::boot_disk(&m);
    let found = disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())?;
    let erase = a.erase.clone();
    let plan = Plan::new(&found, a).map_err(|e| e.to_string())?;
    println!("==> Simurvan installer, unattended from {file}");
    println!("    {}:", plan.disk_heading());
    for l in plan.erased() {
        println!("      {l}");
    }
    println!("    Then:");
    for l in plan.actions() {
        println!("      {l}");
    }
    if !install {
        return Ok(());
    }
    // ERASE repeats the disk: the typed confirmation of the guided install
    // (for a free-space install too: the disk is written to).
    let c = plan
        .confirm(&erase)
        .map_err(|e| format!("{file}: ERASE: {e}"))?;
    let n = steps::STEPS.len();
    steps::install(&m, &Env::default(), &c, &mut |e| match e {
        Event::Start(i, name) => println!("==> [{}/{n}] {name}", i + 1),
        Event::Done(i) => println!(" ok [{}/{n}] {}", i + 1, steps::STEPS[i]),
        Event::Note(s) => println!("    {s}"),
    })
    .map_err(|e| e.to_string())?;
    finish(&m)?;
    println!(
        " ok Simurvan is installed. Remove the USB stick (in the VM: eject the ISO) and reboot."
    );
    Ok(())
}

/// Unmount the new system, after a last sync.
pub(crate) fn finish(m: &Machine<simurvan_system::System>) -> Result<(), String> {
    use simurvan_system::Exec;
    m.exec.output("sync", &[]).map_err(|e| e.to_string())?;
    m.exec
        .output("umount", &["-R", "/mnt"])
        .map_err(|e| e.to_string())?;
    // The encrypted root (ADR 0024) is closed, so the reboot finds it clean.
    let mapper = format!("/dev/mapper/{}", steps::MAPPER);
    if std::path::Path::new(&mapper).exists() {
        m.exec
            .output("cryptsetup", &["close", steps::MAPPER])
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}
