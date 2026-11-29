//! `arch-snapshot`: Arch's repositories come from the dated snapshot.
//!
//! ADR 0012: on a Simurvan machine [core], [extra] and [multilib] read the
//! Arch Linux Archive as it was on the channel's day, through
//! `/etc/pacman.d/simurvan-archive` (owned by the simurvan-snapshot
//! package). Fails when pacman.conf points at that file and it is missing
//! or empty (pacman cannot sync at all); warns when Arch is read from live
//! mirrors instead (a partial upgrade against the tested set), or when the
//! snapshot is so old that updates have evidently stopped.

use crate::{CheckResult, Host, fail, pass, warn};

const ID: &str = "arch-snapshot";
const ARCHIVE: &str = "/etc/pacman.d/simurvan-archive";
const OLD_DAYS: i64 = 45;

/// The Include values of the official repository sections.
fn official_includes(conf: &str) -> Vec<String> {
    let mut sec = String::new();
    let mut out = Vec::new();
    for line in conf.lines() {
        let l = line.trim();
        if l.starts_with('[') && l.ends_with(']') {
            l[1..l.len() - 1].clone_into(&mut sec);
            continue;
        }
        if matches!(sec.as_str(), "core" | "extra" | "multilib")
            && let Some(v) = l.strip_prefix("Include")
            && let Some(v) = v.trim_start().strip_prefix('=')
        {
            out.push(v.trim().to_owned());
        }
    }
    out
}

/// Days since 1970-01-01 for a YYYY/MM/DD date.
fn days(date: &str) -> Option<i64> {
    let mut it = date.split('/');
    let y: i64 = it.next()?.parse().ok()?;
    let m: i64 = it.next()?.parse().ok()?;
    let d: i64 = it.next()?.parse().ok()?;
    if it.next().is_some() || !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    // Howard Hinnant's days_from_civil.
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

/// The snapshot date named by the archive list's first server.
fn snapshot_date(list: &str) -> Option<String> {
    list.lines().find_map(|l| {
        let url = l
            .trim()
            .strip_prefix("Server")?
            .trim_start()
            .strip_prefix('=')?
            .trim();
        let parts: Vec<&str> = url.split('/').collect();
        parts.windows(3).find_map(|w| {
            let d = format!("{}/{}/{}", w[0], w[1], w[2]);
            days(&d).map(|_| d)
        })
    })
}

pub(crate) fn check(host: &Host, now_days: i64) -> CheckResult {
    let Some(conf) = host.read("/etc/pacman.conf") else {
        return pass(ID, "no pacman.conf; nothing to check");
    };
    if !conf.lines().any(|l| l.trim() == "[simurvan]") {
        return pass(
            ID,
            "the Simurvan repository is not in pacman.conf; nothing to check",
        );
    }
    let includes = official_includes(&conf);
    let on_archive = !includes.is_empty() && includes.iter().all(|i| i == ARCHIVE);
    let list = host.read(ARCHIVE);
    let servers = list
        .as_deref()
        .is_some_and(|l| l.lines().any(|x| x.trim_start().starts_with("Server")));
    if includes.iter().any(|i| i == ARCHIVE) && !servers {
        return fail(
            ID,
            format!(
                "pacman.conf reads Arch from {ARCHIVE}, which is missing or names no server: pacman cannot sync"
            ),
            "reinstall it: sudo pacman -U the simurvan-snapshot package from https://github.com/simurlabs/pkgs/releases",
        );
    }
    if !on_archive {
        return warn(
            ID,
            "Arch's repositories are read from live mirrors, not the tested snapshot",
            "let simurvan set them again: sudo bash /usr/lib/simurvan/pacman-repo.sh /etc/pacman.conf",
        );
    }
    let Some(date) = list.as_deref().and_then(snapshot_date) else {
        return warn(
            ID,
            format!("{ARCHIVE} names no snapshot date"),
            "sudo simurvan update",
        );
    };
    let age = days(&date).map_or(0, |d| now_days - d);
    if age > OLD_DAYS {
        return warn(
            ID,
            format!("Arch is from {date}, {age} days ago: updates have not moved for a while"),
            "update: sudo simurvan update (if it brings nothing new, the channel is stuck: report it)",
        );
    }
    pass(
        ID,
        format!("Arch from the snapshot of {date} ({age} days old)"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Status;

    const CONF: &str = "[options]\n# BEGIN simurvan repository\n[simurvan]\nServer = x\n# END simurvan repository\n\n[core]\nInclude = /etc/pacman.d/simurvan-archive\n\n[extra]\nInclude = /etc/pacman.d/simurvan-archive\n";
    const LIST: &str = "# Written by simurvan-snapshot\nServer = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch\n";

    fn host(conf: &str, list: Option<&str>) -> Option<(tempfile::TempDir, Host)> {
        let t = tempfile::tempdir().ok()?;
        std::fs::create_dir_all(t.path().join("etc/pacman.d")).ok()?;
        std::fs::write(t.path().join("etc/pacman.conf"), conf).ok()?;
        if let Some(l) = list {
            std::fs::write(t.path().join("etc/pacman.d/simurvan-archive"), l).ok()?;
        }
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: vec![],
            config_path: None,
        };
        Some((t, h))
    }

    fn today() -> i64 {
        days("2026/11/29").unwrap_or(0)
    }

    #[test]
    fn dates() {
        assert_eq!(days("1970/01/01"), Some(0));
        assert_eq!(days("2000/03/01"), Some(11_017));
        assert_eq!(days("2026/13/01"), None);
        assert_eq!(snapshot_date(LIST).as_deref(), Some("2026/11/28"));
    }

    #[test]
    fn on_the_snapshot_passes() {
        let Some((_t, h)) = host(CONF, Some(LIST)) else {
            return;
        };
        let r = check(&h, today());
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("2026/11/28"), "{r}");
    }

    #[test]
    fn a_missing_list_fails() {
        let Some((_t, h)) = host(CONF, None) else {
            return;
        };
        assert_eq!(check(&h, today()).status, Status::Fail);
        let Some((_t, h)) = host(CONF, Some("# empty\n")) else {
            return;
        };
        assert_eq!(check(&h, today()).status, Status::Fail);
    }

    #[test]
    fn live_mirrors_warn() {
        let conf = CONF.replace("/etc/pacman.d/simurvan-archive", "/etc/pacman.d/mirrorlist");
        let Some((_t, h)) = host(&conf, Some(LIST)) else {
            return;
        };
        assert_eq!(check(&h, today()).status, Status::Warn);
    }

    #[test]
    fn an_old_snapshot_warns() {
        let Some((_t, h)) = host(CONF, Some(LIST)) else {
            return;
        };
        assert_eq!(check(&h, today() + 60).status, Status::Warn);
    }

    #[test]
    fn machines_without_the_repository_are_not_checked() {
        let Some((_t, h)) = host("[core]\nInclude = /etc/pacman.d/mirrorlist\n", None) else {
            return;
        };
        assert_eq!(check(&h, today()).status, Status::Pass);
    }
}
