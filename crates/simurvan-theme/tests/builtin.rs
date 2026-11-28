#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_theme::{BUILTIN, Theme, Variant, builtin};

#[test]
fn every_builtin_theme_parses_and_passes_accessibility() {
    for (name, src) in BUILTIN {
        let theme = Theme::from_toml_str(src).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!(theme.name, name, "file name and theme name must match");
        let issues = theme.check();
        assert_eq!(issues.len(), 0, "{issues:#?}");
    }
}

#[test]
fn there_is_one_light_and_one_dark_default() {
    let chini = builtin("chini").expect("exists").expect("parses");
    let lajvard = builtin("lajvard").expect("exists").expect("parses");
    assert_eq!(chini.variant, Variant::Light);
    assert_eq!(lajvard.variant, Variant::Dark);
}

#[test]
fn low_contrast_is_caught() {
    let src = BUILTIN[0].1.replace("#5D6785", "#B0B6C4");
    let theme = Theme::from_toml_str(&src).expect("parses");
    assert!(theme.check().iter().any(|i| i.message.contains("muted")));
}

#[test]
fn unknown_keys_are_rejected() {
    let src = BUILTIN[0].1.replace("[shape]", "[shape]\nglow = 1");
    assert!(Theme::from_toml_str(&src).is_err());
}

#[test]
fn low_contrast_terminal_color_is_caught() {
    let src = BUILTIN[0].1.replace("\"#7B2E8F\"", "\"#E0C8EA\"");
    let theme = Theme::from_toml_str(&src).expect("parses");
    assert!(theme.check().iter().any(|i| i.message.contains("ansi 5")));
}

#[test]
fn terminal_needs_sixteen_colors() {
    let src = BUILTIN[0]
        .1
        .replace("\"#08585A\", \"#FFFDF8\"", "\"#08585A\"");
    assert!(Theme::from_toml_str(&src).is_err());
}
