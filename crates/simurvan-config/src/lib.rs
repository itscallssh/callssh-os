//! Typed model, parser and validator for `system.toml`, the single file
//! that describes a Simurvan machine.
//!
//! Loading is split in two stages on purpose:
//!
//! 1. **Parse** ([`SystemConfig::from_toml_str`]): syntax and shape. Unknown
//!    keys are rejected so a typo never silently turns into a default.
//! 2. **Validate** ([`SystemConfig::validate`]): semantic rules that a parser
//!    cannot express (ranges, duplicates, cross-field rules). Validation never
//!    stops at the first problem; it returns every [`Diagnostic`] so the user
//!    can fix the whole file in one pass.
//!
//! [`load`] runs both stages and is what callers should normally use.

mod model;
mod validate;

pub use model::{
    Appearance, Apps, Channel, Keybindings, Modifier, Project, System, SystemConfig, Update,
};
pub use validate::{Diagnostic, Severity};

use std::path::{Path, PathBuf};

/// The schema version this build understands.
pub const SCHEMA_VERSION: u32 = 1;

/// The example configuration shipped with Simurvan. It is guaranteed by a
/// test to parse and validate without errors.
pub const EXAMPLE: &str = include_str!("../../../config/system.example.toml");

/// Errors that stop a config from being loaded at all.
#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("could not read {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{path}: {source}")]
    Parse {
        path: PathBuf,
        #[source]
        source: Box<toml::de::Error>,
    },
    #[error("{path}: {} error(s) found", .diagnostics.iter().filter(|d| d.severity == Severity::Error).count())]
    Invalid {
        path: PathBuf,
        diagnostics: Vec<Diagnostic>,
    },
}

/// A config that parsed and has no validation errors. Warnings are kept so
/// callers can show them.
#[derive(Debug, Clone)]
pub struct Loaded {
    pub config: SystemConfig,
    pub warnings: Vec<Diagnostic>,
}

impl SystemConfig {
    /// Parse a TOML document. Does not validate.
    ///
    /// # Errors
    /// Returns the TOML error when the document is malformed, has the wrong
    /// shape, or contains unknown keys.
    pub fn from_toml_str(input: &str) -> Result<Self, toml::de::Error> {
        toml::from_str(input)
    }
}

/// Read, parse and validate a config file.
///
/// # Errors
/// Fails on I/O errors, parse errors, or any validation diagnostic of
/// [`Severity::Error`].
pub fn load(path: &Path) -> Result<Loaded, ConfigError> {
    let text = std::fs::read_to_string(path).map_err(|source| ConfigError::Io {
        path: path.to_path_buf(),
        source,
    })?;
    load_str(&text, path)
}

/// Like [`load`] but from an in-memory string; `path` is used for messages.
///
/// # Errors
/// See [`load`].
pub fn load_str(text: &str, path: &Path) -> Result<Loaded, ConfigError> {
    let config = SystemConfig::from_toml_str(text).map_err(|source| ConfigError::Parse {
        path: path.to_path_buf(),
        source: Box::new(source),
    })?;
    let diagnostics = config.validate();
    if diagnostics.iter().any(|d| d.severity == Severity::Error) {
        return Err(ConfigError::Invalid {
            path: path.to_path_buf(),
            diagnostics,
        });
    }
    Ok(Loaded {
        config,
        warnings: diagnostics,
    })
}

/// The default location: `$XDG_CONFIG_HOME/simurvan/system.toml`, falling back
/// to `$HOME/.config/simurvan/system.toml`. Returns `None` when neither
/// variable is set to an absolute path.
pub fn default_path() -> Option<PathBuf> {
    default_path_from(
        std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from),
        std::env::var_os("HOME").map(PathBuf::from),
    )
}

/// Expand a leading `~/` (the only form `system.toml` allows besides
/// absolute paths) against `home`. Other paths are returned unchanged.
/// Programs that take the path later (git, the terminal) never see `~`,
/// which no shell is there to expand.
pub fn expand_home(path: &std::path::Path, home: Option<&std::path::Path>) -> PathBuf {
    match (path.strip_prefix("~"), home) {
        (Ok(rest), Some(h)) if h.is_absolute() => h.join(rest),
        _ => path.to_owned(),
    }
}

fn default_path_from(xdg: Option<PathBuf>, home: Option<PathBuf>) -> Option<PathBuf> {
    // The XDG spec says relative values must be ignored.
    let base = xdg
        .filter(|p| p.is_absolute())
        .or_else(|| home.filter(|p| p.is_absolute()).map(|h| h.join(".config")))?;
    Some(base.join("simurvan").join("system.toml"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_only_a_leading_tilde() {
        use std::path::Path;
        let h = Some(Path::new("/home/s"));
        assert_eq!(
            expand_home(Path::new("~/code/x"), h),
            Path::new("/home/s/code/x")
        );
        assert_eq!(expand_home(Path::new("/srv/x"), h), Path::new("/srv/x"));
        assert_eq!(expand_home(Path::new("~other/x"), h), Path::new("~other/x"));
        assert_eq!(expand_home(Path::new("~/x"), None), Path::new("~/x"));
        assert_eq!(
            expand_home(Path::new("~/x"), Some(Path::new("rel"))),
            Path::new("~/x")
        );
    }

    #[test]
    fn xdg_wins_over_home() {
        let p = default_path_from(Some("/x".into()), Some("/home/u".into()));
        assert_eq!(p, Some(PathBuf::from("/x/simurvan/system.toml")));
    }

    #[test]
    fn relative_xdg_is_ignored() {
        let p = default_path_from(Some("rel".into()), Some("/home/u".into()));
        assert_eq!(
            p,
            Some(PathBuf::from("/home/u/.config/simurvan/system.toml"))
        );
    }

    #[test]
    fn no_base_gives_none() {
        assert_eq!(default_path_from(None, Some("rel".into())), None);
    }
}
