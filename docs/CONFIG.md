# system.toml reference (schema_version 1)

Location: `$XDG_CONFIG_HOME/simurvan/system.toml`, else
`~/.config/simurvan/system.toml`. Create it with `simurvan config init`,
validate with `simurvan config check`. A full example lives in
[config/system.example.toml](../config/system.example.toml).

Unknown keys are **errors**. Every section is optional except `schema_version`.

| Key | Type | Default | Rule |
|---|---|---|---|
| `schema_version` | int | required | must be `1` |
| `system.timezone` | string | unset | IANA zone (`Asia/Tehran`, `UTC`) |
| `system.locale` | string | `en_US.UTF-8` | non-empty |
| `system.keyboard_layouts` | [string] | `["us"]` | ≥1, XKB names; duplicates warn |
| `appearance.theme` | string | `chini` | non-empty |
| `appearance.font` | string | `JetBrainsMono Nerd Font` | non-empty |
| `appearance.font_size` | int | `11` | 6–32 |
| `appearance.gaps` | int | `6` | 0–64 |
| `keybindings.modifier` | `super`/`alt` | `super` | |
| `keybindings.overrides` | table | `{}` | `"action.id" = "MOD+Key"`; one key, ≥1 modifier, no chord used twice |
| `apps.terminal` / `editor` / `browser` | string | `foot` / `nvim` / `firefox` | non-empty |
| `update.channel` | `stable`/`testing`/`nightly` | `stable` | nightly warns |
| `update.snapshot_before_update` | bool | `true` | `false` warns |
| `update.keep_snapshots` | int | `10` | 1–100 |
| `[[project]].name` | string | required | `a-z0-9-`, 1–32, unique |
| `[[project]].path` | path | required | absolute or `~/…` |
| `[[project]].terminals` | [string] | `[]` | non-empty entries |
| `[[project]].open_editor` | bool | `false` | |
| `[[project]].browser_profile` | string | unset | |
| `[[project]].icon` | string | unset | icon name, `a-z0-9-`, 1–48; unset shows the initial |
