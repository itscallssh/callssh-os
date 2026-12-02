use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;

/// The whole machine, as described by `system.toml`.
///
/// Every section has defaults, so an empty file containing only
/// `schema_version = 1` is a valid config.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SystemConfig {
    /// Must equal [`crate::SCHEMA_VERSION`]. Required so that future
    /// migrations always know what they are reading.
    pub schema_version: u32,
    #[serde(default)]
    pub system: System,
    #[serde(default)]
    pub appearance: Appearance,
    #[serde(default)]
    pub keybindings: Keybindings,
    #[serde(default)]
    pub apps: Apps,
    #[serde(default)]
    pub update: Update,
    #[serde(default, rename = "project")]
    pub projects: Vec<Project>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct System {
    /// IANA zone, e.g. `Asia/Tehran`. `None` leaves the system setting alone.
    pub timezone: Option<String>,
    pub locale: String,
    /// XKB layouts in switch order, e.g. `["us", "ir"]`.
    pub keyboard_layouts: Vec<String>,
}

impl Default for System {
    fn default() -> Self {
        Self {
            timezone: None,
            locale: "en_US.UTF-8".into(),
            keyboard_layouts: vec!["us".into()],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Appearance {
    pub theme: String,
    pub font: String,
    pub font_size: u8,
    pub gaps: u8,
}

impl Default for Appearance {
    fn default() -> Self {
        Self {
            theme: "chini".into(),
            font: "JetBrainsMono Nerd Font".into(),
            font_size: 11,
            gaps: 6,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Modifier {
    Super,
    Alt,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Keybindings {
    /// The OS modifier. All built-in bindings are expressed relative to it.
    pub modifier: Modifier,
    /// Action id -> chord, e.g. `"palette.open" = "MOD+Space"`. Only actions
    /// the user wants to change need to be listed.
    pub overrides: BTreeMap<String, String>,
}

impl Default for Keybindings {
    fn default() -> Self {
        Self {
            modifier: Modifier::Super,
            overrides: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Apps {
    pub terminal: String,
    pub editor: String,
    pub browser: String,
}

impl Default for Apps {
    fn default() -> Self {
        Self {
            terminal: "foot".into(),
            editor: "nvim".into(),
            browser: "chromium".into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Channel {
    Stable,
    Testing,
    Nightly,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Update {
    pub channel: Channel,
    /// Take a btrfs snapshot before every update. Turning this off is allowed
    /// but produces a warning: it removes the rollback guarantee.
    pub snapshot_before_update: bool,
    /// How many pre-update snapshots to keep.
    pub keep_snapshots: u32,
}

impl Default for Update {
    fn default() -> Self {
        Self {
            channel: Channel::Stable,
            snapshot_before_update: true,
            keep_snapshots: 10,
        }
    }
}

/// A project workspace (phase 4). Declared now so the schema is stable.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Project {
    /// Short id used in commands and keybindings: `[a-z0-9-]`, 1..=32 chars.
    pub name: String,
    pub path: PathBuf,
    /// Commands started in terminal tabs when the project opens.
    #[serde(default)]
    pub terminals: Vec<String>,
    #[serde(default)]
    pub open_editor: bool,
    /// Browser profile name; `None` means the default profile.
    #[serde(default)]
    pub browser_profile: Option<String>,
    /// Icon name from the system icon set (`[a-z0-9-]`), shown in the
    /// Project Rail. `None` shows the project's initial.
    #[serde(default)]
    pub icon: Option<String>,
}
