//! What the user chose, checked. The interface fills it question by
//! question; `--answers FILE` fills it from `KEY=VALUE` lines (the format
//! the ISO end-to-end test has used since ADR 0007).

use crate::Error;

/// The user's choices. The password is kept only until it is hashed.
#[derive(Clone, PartialEq, Eq)]
pub struct Answers {
    pub disk: String,
    pub username: String,
    pub password: String,
    pub hostname: String,
    pub timezone: String,
    pub keymap: String,
    /// Must repeat `disk` to allow erasing it.
    pub erase: String,
}

impl std::fmt::Debug for Answers {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Answers")
            .field("disk", &self.disk)
            .field("username", &self.username)
            .field("password", &"<hidden>")
            .field("hostname", &self.hostname)
            .field("timezone", &self.timezone)
            .field("keymap", &self.keymap)
            .finish_non_exhaustive()
    }
}

impl Default for Answers {
    fn default() -> Self {
        Self {
            disk: String::new(),
            username: String::new(),
            password: String::new(),
            hostname: "simurvan".into(),
            timezone: "UTC".into(),
            keymap: "us".into(),
            erase: String::new(),
        }
    }
}

/// A user name Linux and Simurvan accept: lowercase, starts with a letter
/// or `_`, at most 32 characters, not `root`.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_username(u: &str) -> Result<(), String> {
    let mut c = u.chars();
    let first_ok = c.next().is_some_and(|f| f.is_ascii_lowercase() || f == '_');
    if !first_ok
        || u.len() > 32
        || !u
            .chars()
            .all(|x| x.is_ascii_lowercase() || x.is_ascii_digit() || x == '_' || x == '-')
    {
        return Err("lowercase letters, digits, - and _; starting with a letter; up to 32".into());
    }
    if u == "root" {
        return Err("root is not a user name you can choose".into());
    }
    Ok(())
}

/// A host name: lowercase letters, digits and `-`, 1 to 63, no `-` at
/// either end.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_hostname(h: &str) -> Result<(), String> {
    let ok = !h.is_empty()
        && h.len() <= 63
        && !h.starts_with('-')
        && !h.ends_with('-')
        && h.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
    if ok {
        Ok(())
    } else {
        Err("lowercase letters, digits and -, up to 63, not starting or ending with -".into())
    }
}

/// A password: not empty, no line break.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_password(p: &str) -> Result<(), String> {
    if p.is_empty() {
        Err("the password cannot be empty".into())
    } else if p.contains('\n') || p.contains('\r') {
        Err("the password cannot contain a line break".into())
    } else {
        Ok(())
    }
}

/// A time zone known to this system (`Region/City` under `zoneinfo`).
///
/// # Errors
///
/// Says it is unknown.
pub fn check_timezone(zoneinfo: &std::path::Path, tz: &str) -> Result<(), String> {
    let safe = !tz.is_empty() && !tz.contains("..") && !tz.starts_with('/');
    if safe && zoneinfo.join(tz).is_file() {
        Ok(())
    } else {
        Err(format!("unknown time zone: {tz}"))
    }
}

/// A console keymap name (letters, digits, `-`, `_`).
///
/// # Errors
///
/// Says it is not a keymap name.
pub fn check_keymap(k: &str) -> Result<(), String> {
    if !k.is_empty()
        && k.len() <= 32
        && k.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        Ok(())
    } else {
        Err(format!("not a keymap name: {k}"))
    }
}

impl Answers {
    /// Read `KEY=VALUE` lines: `DISK`, `USERNAME`, `PASSWORD`, `HOSTNAME`,
    /// `TIMEZONE`, `KEYMAP`, `ERASE`. Values are taken literally; an unknown
    /// key is an error.
    ///
    /// # Errors
    ///
    /// Fails on an unknown key or a line without `=`.
    pub fn parse(text: &str) -> Result<Self, Error> {
        let mut a = Self::default();
        for (n, line) in text.lines().enumerate() {
            if line.trim().is_empty() || line.trim_start().starts_with('#') {
                continue;
            }
            let (k, v) = line
                .split_once('=')
                .ok_or_else(|| Error::Answer(format!("line {}: not KEY=VALUE", n + 1)))?;
            let v = v.to_owned();
            match k.trim() {
                "DISK" => a.disk = v,
                "USERNAME" => a.username = v,
                "PASSWORD" => a.password = v,
                "HOSTNAME" => a.hostname = v,
                "TIMEZONE" => a.timezone = v,
                "KEYMAP" => a.keymap = v,
                "ERASE" => a.erase = v,
                other => return Err(Error::Answer(format!("unknown key: {other}"))),
            }
        }
        Ok(a)
    }

    /// Every answer checked; the first problem is the error.
    ///
    /// # Errors
    ///
    /// Names the answer that is not acceptable.
    pub fn check(&self, zoneinfo: &std::path::Path) -> Result<(), Error> {
        let field = |name: &str, r: Result<(), String>| {
            r.map_err(|e| Error::Answer(format!("{name}: {e}")))
        };
        if self.disk.is_empty() {
            return Err(Error::Answer("DISK: no disk chosen".into()));
        }
        field("USERNAME", check_username(&self.username))?;
        field("PASSWORD", check_password(&self.password))?;
        field("HOSTNAME", check_hostname(&self.hostname))?;
        field("TIMEZONE", check_timezone(zoneinfo, &self.timezone))?;
        field("KEYMAP", check_keymap(&self.keymap))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_answers_file_format() {
        let a = Answers::parse(
            "# test\nDISK=/dev/vda\nUSERNAME=saman\nPASSWORD=p=w d\nHOSTNAME=box\nTIMEZONE=Asia/Tehran\nERASE=/dev/vda\n",
        );
        let a = a.unwrap_or_default();
        assert_eq!(a.disk, "/dev/vda");
        assert_eq!(a.password, "p=w d");
        assert_eq!(a.keymap, "us");
        assert!(format!("{a:?}").contains("<hidden>") && !format!("{a:?}").contains("p=w d"));
        assert!(Answers::parse("NOPE=1").is_err());
        assert!(Answers::parse("DISK").is_err());
    }

    #[test]
    fn checks_every_answer() {
        let Ok(t) = tempfile::tempdir() else { return };
        assert!(std::fs::create_dir_all(t.path().join("Asia")).is_ok());
        assert!(std::fs::write(t.path().join("Asia/Tehran"), "TZif").is_ok());
        let good = Answers {
            disk: "/dev/vda".into(),
            username: "saman".into(),
            password: "x".into(),
            hostname: "box".into(),
            timezone: "Asia/Tehran".into(),
            keymap: "us".into(),
            erase: "/dev/vda".into(),
        };
        assert!(good.check(t.path()).is_ok());
        for (f, bad) in [
            (
                "USERNAME",
                Answers {
                    username: "Root".into(),
                    ..good.clone()
                },
            ),
            (
                "USERNAME",
                Answers {
                    username: "root".into(),
                    ..good.clone()
                },
            ),
            (
                "PASSWORD",
                Answers {
                    password: String::new(),
                    ..good.clone()
                },
            ),
            (
                "HOSTNAME",
                Answers {
                    hostname: "-x".into(),
                    ..good.clone()
                },
            ),
            (
                "TIMEZONE",
                Answers {
                    timezone: "../../etc/passwd".into(),
                    ..good.clone()
                },
            ),
            (
                "TIMEZONE",
                Answers {
                    timezone: "Mars/Base".into(),
                    ..good.clone()
                },
            ),
            (
                "KEYMAP",
                Answers {
                    keymap: "us;rm".into(),
                    ..good.clone()
                },
            ),
            (
                "DISK",
                Answers {
                    disk: String::new(),
                    ..good.clone()
                },
            ),
        ] {
            assert!(
                matches!(bad.check(t.path()), Err(Error::Answer(e)) if e.starts_with(f)),
                "{f}"
            );
        }
    }
}
