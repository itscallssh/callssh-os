-- Simurvan: the default apps (system layer). The keys open these. Change
-- one in ~/.config/simurvan/apps.lua, for example:
--   simurvan.apps.browser = "firefox"
-- Files and links opened from other apps follow the XDG defaults, set at
-- first login (setup-user: Nautilus, Chromium, Neovim); change those
-- with `xdg-mime default`.

simurvan.apps = {
    terminal = "foot",
    launcher = "fuzzel",
    files = "nautilus --new-window",
    browser = "chromium",
    editor = "foot -e nvim",
}
