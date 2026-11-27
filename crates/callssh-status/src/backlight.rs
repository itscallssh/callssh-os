//! Screen brightness: read from `/sys/class/backlight`, set with
//! `brightnessctl` (which goes through logind, so no root is needed).

use crate::{Error, Host, Runner};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Backlight {
    pub current: u64,
    pub max: u64,
}

impl Backlight {
    pub fn percent(self) -> u8 {
        if self.max == 0 {
            return 0;
        }
        let p = (self.current.min(self.max) * 100 + self.max / 2) / self.max;
        u8::try_from(p).unwrap_or(100)
    }
}

/// The first backlight device, or `None` (desktops, most VMs).
pub fn read<R: Runner>(host: &Host<R>) -> Option<Backlight> {
    let dir = host.sys("/sys/class/backlight");
    let mut names: Vec<_> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.file_name())
        .collect();
    names.sort();
    let base = dir.join(names.first()?);
    let get = |f: &str| -> Option<u64> {
        std::fs::read_to_string(base.join(f))
            .ok()?
            .trim()
            .parse()
            .ok()
    };
    Some(Backlight {
        current: get("brightness")?,
        max: get("max_brightness")?,
    })
}

/// Set brightness in percent. Never goes below 5%, so the screen is never
/// turned fully dark by a slip of the keyboard.
///
/// # Errors
///
/// Fails when the value is out of range or `brightnessctl` fails.
pub fn set<R: Runner>(host: &Host<R>, percent: u8) -> Result<u8, Error> {
    if percent > 100 {
        return Err(Error::Invalid(format!(
            "brightness must be 0..=100, got {percent}"
        )));
    }
    let p = percent.max(5);
    host.run(
        "brightnessctl",
        &["--quiet", "--class=backlight", "set", &format!("{p}%")],
    )?;
    Ok(p)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::exec::fake::Script;

    #[test]
    fn percent_rounds() {
        assert_eq!(Backlight { current: 0, max: 0 }.percent(), 0);
        assert_eq!(
            Backlight {
                current: 96_000,
                max: 120_000
            }
            .percent(),
            80
        );
        assert_eq!(Backlight { current: 1, max: 3 }.percent(), 33);
        assert_eq!(Backlight { current: 9, max: 3 }.percent(), 100);
    }

    #[test]
    fn reads_first_device_and_sets_with_floor() {
        let Ok(t) = tempfile::tempdir() else { return };
        let d = t.path().join("sys/class/backlight/intel_backlight");
        assert!(std::fs::create_dir_all(&d).is_ok());
        assert!(std::fs::write(d.join("brightness"), "48000\n").is_ok());
        assert!(std::fs::write(d.join("max_brightness"), "96000\n").is_ok());
        let h = Host {
            root: t.path().to_owned(),
            runner: Script::default().expect("brightnessctl --quiet --class=backlight set 5%", ""),
            state_dir: t.path().join("s"),
            runtime_dir: t.path().to_owned(),
        };
        assert_eq!(read(&h).map(Backlight::percent), Some(50));
        assert_eq!(set(&h, 0).ok(), Some(5));
        assert!(set(&h, 101).is_err());
        assert!(h.runner.done());
    }
}
