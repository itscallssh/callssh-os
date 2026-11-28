-- Simurvan: your Hyprland config.
--
-- The system part is read-only and verified by `simurvan doctor`; it holds
-- the keys, the session and the defaults. Your colors come next, generated
-- from your theme. Your own changes go in ~/.config/hypr/user.lua, which
-- is loaded last, so anything there wins. Hyprland reloads on save.

require("/usr/share/simurvan/hypr/simurvan")

local ok, err = pcall(require, "simurvan-theme")
if not ok then print("simurvan: theme colors not loaded: " .. tostring(err)) end

-- A missing or broken user.lua must never take the desktop down with it.
local ok_user, err_user = pcall(require, "user")
if not ok_user and not tostring(err_user):find("not found", 1, true) then
    print("simurvan: ~/.config/hypr/user.lua: " .. tostring(err_user))
end
