#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use std::process::{Command, Output};

fn callssh(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_callssh"))
        .args(args)
        .output()
        .expect("run callssh")
}

fn code(o: &Output) -> i32 {
    o.status.code().expect("exit code")
}

#[test]
fn init_then_check_succeeds() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("nested/dir/system.toml");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&callssh(&["config", "init", "--file", fs])), 0);
    assert_eq!(code(&callssh(&["config", "check", "--file", fs])), 0);
}

#[test]
fn init_never_overwrites_without_force() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "mine").expect("write");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&callssh(&["config", "init", "--file", fs])), 1);
    assert_eq!(std::fs::read_to_string(&f).expect("read"), "mine");
}

#[test]
fn init_force_keeps_a_backup() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "mine").expect("write");
    let fs = f.to_str().expect("utf8");
    assert_eq!(
        code(&callssh(&["config", "init", "--file", fs, "--force"])),
        0
    );
    let bak = t.path().join("system.toml.bak");
    assert_eq!(std::fs::read_to_string(bak).expect("bak"), "mine");
    // No temp files are left behind.
    let leftovers: Vec<_> = std::fs::read_dir(t.path())
        .expect("ls")
        .filter_map(Result::ok)
        .filter(|e| e.file_name().to_string_lossy().contains(".tmp-"))
        .collect();
    assert_eq!(leftovers.len(), 0);
}

#[test]
fn check_reports_errors_with_exit_1() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "schema_version = 1\n[appearance]\nfont_size = 99\n").expect("write");
    let o = callssh(&["config", "check", "--file", f.to_str().expect("utf8")]);
    assert_eq!(code(&o), 1);
    assert!(String::from_utf8_lossy(&o.stdout).contains("appearance.font_size"));
}

#[test]
fn check_missing_file_is_io_error() {
    let o = callssh(&["config", "check", "--file", "/nonexistent/system.toml"]);
    assert_eq!(code(&o), 3);
}

#[test]
fn usage_error_is_exit_2() {
    assert_eq!(code(&callssh(&["no-such-command"])), 2);
}

#[test]
fn doctor_runs_and_never_panics() {
    let o = callssh(&["doctor"]);
    assert!(matches!(code(&o), 0 | 1));
    assert!(String::from_utf8_lossy(&o.stdout).contains("root-fs"));
}

#[test]
fn theme_check_passes_for_builtins() {
    assert_eq!(code(&callssh(&["theme", "check"])), 0);
}

#[test]
fn theme_render_writes_atomically_without_backup() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("hypr/callssh-theme.lua");
    let fs = f.to_str().expect("utf8");
    let o = callssh(&[
        "theme", "render", "hyprland", "--theme", "chini", "--output", fs,
    ]);
    assert_eq!(code(&o), 0);
    let text = std::fs::read_to_string(&f).expect("read");
    assert!(text.contains("background_color = \"rgb(F6F3EC)\""));
    assert_eq!(
        code(&callssh(&["theme", "render", "hyprland", "--output", fs])),
        0
    );
    assert!(!t.path().join("hypr/callssh-theme.lua.bak").exists());
}

#[test]
fn theme_render_rejects_unknown_names() {
    assert_eq!(code(&callssh(&["theme", "render", "nope"])), 2);
    assert_eq!(
        code(&callssh(&["theme", "render", "foot", "--theme", "nope"])),
        2
    );
}

fn callssh_env(args: &[&str], dir: &std::path::Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_callssh"))
        .args(args)
        .env("XDG_RUNTIME_DIR", dir)
        .env("XDG_STATE_HOME", dir)
        // A fake, empty /sys: tests must never read or change this
        // machine's real battery or backlight.
        .env("CALLSSH_SYSFS_ROOT", dir)
        // No helper programs: every part of the status must degrade to null.
        .env("PATH", dir)
        .output()
        .expect("run callssh")
}

#[test]
fn status_without_any_helpers_is_still_valid_json() {
    let t = tempfile::tempdir().expect("tmp");
    let o = callssh_env(&["status"], t.path());
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    for k in [
        "wifi",
        "battery",
        "brightness",
        "power_profile",
        "dnd",
        "night_light",
    ] {
        assert!(v.get(k).is_some(), "{k} missing");
    }
    assert_eq!(v["night_light"], serde_json::Value::Bool(false));
}

#[test]
fn wifi_refuses_bad_names_as_usage_errors() {
    let t = tempfile::tempdir().expect("tmp");
    assert_eq!(code(&callssh_env(&["wifi", "connect", ""], t.path())), 2);
    assert_eq!(code(&callssh_env(&["brightness", "101"], t.path())), 2);
    assert_eq!(code(&callssh_env(&["brightness", "bright"], t.path())), 2);
    assert_eq!(
        code(&callssh_env(&["brightness", "--restore", "40"], t.path())),
        2
    );
    // A machine without a backlight: a step is a clear usage error, and a
    // restore with nothing saved is a quiet no-op.
    assert_eq!(code(&callssh_env(&["brightness", "-5"], t.path())), 2);
    assert_eq!(
        code(&callssh_env(&["brightness", "--restore"], t.path())),
        0
    );
    assert_eq!(code(&callssh_env(&["power-profile", "turbo"], t.path())), 2);
}

#[test]
fn project_list_reads_system_toml_and_tolerates_absence() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    let fs = f.to_str().expect("utf8");
    let o = callssh(&["project", "list", "--file", fs]);
    assert_eq!(code(&o), 0);
    assert_eq!(String::from_utf8_lossy(&o.stdout).trim(), "[]");
    std::fs::write(
        &f,
        "schema_version = 1\n[[project]]\nname = \"callssh-os\"\npath = \"/home/s/code/callssh-os\"\nicon = \"code\"\n",
    )
    .expect("write");
    let o = callssh(&["project", "list", "--file", fs]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v[0]["name"], "callssh-os");
    assert_eq!(v[0]["icon"], "code");

    // `~/` reaches the shell already expanded.
    std::fs::write(
        &f,
        "schema_version = 1\n[[project]]\nname = \"x\"\npath = \"~/code/x\"\n",
    )
    .expect("write");
    let o = Command::new(env!("CARGO_BIN_EXE_callssh"))
        .args(["project", "list", "--file", fs])
        .env("HOME", "/home/s")
        .output()
        .expect("run");
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v[0]["path"], "/home/s/code/x");
}

#[test]
fn theme_renders_json_for_the_shell() {
    let o = callssh(&["theme", "render", "quickshell", "--theme", "lajvard"]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v["variant"], "dark");
    assert!(
        v["colors"]["on_accent"]
            .as_str()
            .is_some_and(|s| s.starts_with('#'))
    );
}

#[test]
fn system_changes_refuse_cleanly() {
    let t = tempfile::tempdir().expect("tmp");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_callssh"))
            .args(args)
            .env("HOME", t.path())
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("SUDO_USER")
            .output()
            .expect("run")
    };
    // Usage errors never reach the machine.
    assert_eq!(code(&run(&["rollback"])), 2);
    assert_eq!(code(&run(&["rollback", "3", "--list"])), 2);
    assert_eq!(code(&run(&["rollback", "0"])), 2);
    assert_eq!(code(&run(&["update", "--recover", "--dry-run"])), 2);
    assert_eq!(code(&run(&["update", "--recover", "-y"])), 2);
    assert_eq!(code(&run(&["update", "--reboot-if-needed"])), 2);
    // A broken system.toml stops an update before anything runs.
    std::fs::create_dir_all(t.path().join(".config/callssh")).expect("dir");
    std::fs::write(
        t.path().join(".config/callssh/system.toml"),
        "schema_version = 1\nbogus = 1\n",
    )
    .expect("write");
    let o = run(&["update"]);
    assert_eq!(code(&o), 2);
    assert!(String::from_utf8_lossy(&o.stderr).contains("callssh config check"));
}
