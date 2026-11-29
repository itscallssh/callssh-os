#!/usr/bin/env python3
"""Validate simurvan's Hyprland Lua config against Hyprland's own API.

Hyprland 0.57 reads only Lua. A wrong option name or dispatcher does not
fail loudly at build time, so this test runs the real config files under
Lua 5.4 with a mock `hl` built from the LuaLS stubs that Hyprland
generates from its source (tests/fixtures/hyprland-0.57.2-stubs.lua).

It checks: every hl.config key exists, every hl.* and hl.dsp.* function
exists, bind options and layer/monitor spec fields exist, no chord is
bound twice, and the theme file `simurvan theme render hyprland` writes.

Usage: python3 tests/hypr_lua_check.py [path/to/simurvan]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STUBS = os.path.join(ROOT, "tests/fixtures/hyprland-0.57.2-stubs.lua")
SYSTEM = os.path.join(ROOT, "system/usr/share/simurvan/hypr/simurvan.lua")
USER_SKEL = os.path.join(ROOT, "system/usr/share/simurvan/skel/hypr/hyprland.lua")
# The login screen's compositor (ADR 0014): checked the same way.
GREETER = os.path.join(ROOT, "system/usr/share/simurvan/hypr/greeter.lua")


def parse_stubs(text):
    keys = set(re.findall(r'^---\| "([a-z0-9_.:-]+)"', text, re.M))
    classes = {}
    current = None
    for line in text.splitlines():
        m = re.match(r"^---@class (HL\.[A-Za-z]+)", line)
        if m:
            current = m.group(1)
            classes.setdefault(current, set())
            continue
        m = re.match(r"^---@field (\[?'?[A-Za-z0-9_.]+'?\]?)\??", line)
        if m and current:
            classes[current].add(m.group(1).strip("[]'"))
            continue
        if not line.startswith("---"):
            current = None
    return keys, classes


MOCK = r"""
local spec = SPEC
local errors = {}
local function err(msg) errors[#errors + 1] = msg end
local function set(list) local s = {} for _, v in ipairs(list) do s[v] = true end return s end
local keys = set(spec.keys)
local api = set(spec.api)
local dsp = {}
for ns, names in pairs(spec.dsp) do dsp[ns] = set(names) end
local bindopts = set(spec.bindopts)
local layerspec = set(spec.layerspec)
local monitorspec = set(spec.monitorspec)

local function check_fields(what, t, allowed)
  for k in pairs(t) do
    if not allowed[k] then err(what .. ": unknown field '" .. tostring(k) .. "'") end
  end
end

local function flatten(prefix, t)
  for k, v in pairs(t) do
    local key = prefix == "" and k or (prefix .. "." .. k)
    if type(v) == "table" and not keys[key] then
      flatten(key, v)
    elseif not keys[key] then
      err("hl.config: unknown option '" .. key .. "'")
    end
  end
end

local function dispatcher(ns)
  local allowed = dsp[ns]
  return setmetatable({}, {
    __index = function(_, name)
      if dsp[ns .. "." .. name] then return dispatcher(ns .. "." .. name) end
      if not allowed[name] then err("unknown dispatcher hl.dsp." .. (ns == "root" and "" or ns:gsub("^root%.", "") .. ".") .. name) end
      return function(...) return { __dispatcher = name } end
    end,
  })
end

local chords = {}
local starts = {}
hl = setmetatable({
  config = function(t) flatten("", t) end,
  bind = function(chord, d, opts)
    if type(chord) ~= "string" or chord == "" then err("hl.bind: empty chord") end
    local norm = chord:upper():gsub("%s+", "")
    if chords[norm] then err("hl.bind: '" .. chord .. "' is bound twice") end
    chords[norm] = true
    if type(d) ~= "table" and type(d) ~= "function" then err("hl.bind '" .. chord .. "': not a dispatcher") end
    if opts then check_fields("hl.bind '" .. chord .. "' options", opts, bindopts) end
    return {}
  end,
  layer_rule = function(t)
    check_fields("hl.layer_rule", t, layerspec)
    for k in pairs(t.match or {}) do
      if k ~= "namespace" then err("hl.layer_rule: unknown match '" .. k .. "'") end
    end
    return {}
  end,
  monitor = function(t) check_fields("hl.monitor", t, monitorspec) end,
  env = function(k, v)
    if type(k) ~= "string" or type(v) ~= "string" then err("hl.env: needs two strings") end
  end,
  on = function(event, fn) starts[#starts + 1] = { event, fn } return {} end,
  exec_cmd = function(cmd) if type(cmd) ~= "string" then err("hl.exec_cmd: not a string") end end,
  curve = function(name, t) if type(name) ~= "string" or type(t) ~= "table" then err("hl.curve: bad arguments") end end,
  animation = function(t)
    if type(t) ~= "table" or type(t.leaf) ~= "string" then err("hl.animation: needs a leaf") end
  end,
  dsp = dispatcher("root"),
}, {
  __index = function(_, name)
    if not api[name] then err("unknown function hl." .. name) end
    return function() return {} end
  end,
})

for _, file in ipairs(FILES) do
  local chunk, e = loadfile(file)
  if not chunk then err(e) else
    local ok, e2 = pcall(chunk)
    if not ok then err(file .. ": " .. tostring(e2)) end
  end
end
for _, s in ipairs(starts) do
  if s[1] ~= "hyprland.start" then err("hl.on: unexpected event " .. s[1]) end
  local ok, e = pcall(s[2])
  if not ok then err("hl.on(" .. s[1] .. "): " .. tostring(e)) end
end

local n = 0 for _ in pairs(chords) do n = n + 1 end
if #errors > 0 then
  for _, e in ipairs(errors) do io.stderr:write("error: " .. e .. "\n") end
  os.exit(1)
end
print("ok: " .. #FILES .. " file(s), " .. n .. " binds")
"""


def lua_list(items):
    return "{" + ",".join(json.dumps(i) for i in sorted(items)) + "}"


def main():
    lua = shutil.which("lua5.4") or shutil.which("lua")
    if not lua:
        print("skip: no lua interpreter", file=sys.stderr)
        return 0
    simurvan = sys.argv[1] if len(sys.argv) > 1 else shutil.which("simurvan")
    with open(STUBS, encoding="utf-8") as f:
        keys, classes = parse_stubs(f.read())
    api = classes.get("HL.API", set())
    dsp = {
        "root": classes.get("HL.DspNamespace", set()),
        "root.window": classes.get("HL.DspWindowNamespace", set()),
        "root.workspace": classes.get("HL.DspWorkspaceNamespace", set()),
        "root.group": classes.get("HL.DspGroupNamespace", set()),
        "root.cursor": classes.get("HL.DspCursorNamespace", set()),
    }
    # Sub-namespaces are reached as hl.dsp.window etc.
    dsp_lua = "{" + ",".join(f"[{json.dumps(k)}]={lua_list(v)}" for k, v in dsp.items()) + "}"
    spec = (
        "{keys=" + lua_list(keys)
        + ",api=" + lua_list(api)
        + ",dsp=" + dsp_lua
        # `mouse` is a documented bind flag (wiki binds/flags, example
        # config) that the 0.57.2 stubs do not list.
        + ",bindopts=" + lua_list(classes.get("HL.BindOptions", set()) | {"mouse"})
        + ",layerspec=" + lua_list(classes.get("HL.LayerRuleSpec", set()))
        + ",monitorspec=" + lua_list(classes.get("HL.MonitorSpec", set()))
        + "}"
    )
    if len(keys) < 100 or not api:
        print("error: stubs did not parse", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        files = [SYSTEM, GREETER]
        if simurvan:
            for name in ("chini", "lajvard"):
                theme = os.path.join(tmp, f"theme-{name}.lua")
                subprocess.run(
                    [simurvan, "theme", "render", "hyprland", "--theme", name, "--output", theme],
                    check=True,
                )
                files.append(theme)
        else:
            print("note: no simurvan binary; theme file not checked", file=sys.stderr)
        mock = "local FILES = " + "{" + ",".join(json.dumps(f) for f in files) + "}\n"
        mock += MOCK.replace("SPEC", spec, 1)
        path = os.path.join(tmp, "check.lua")
        with open(path, "w", encoding="utf-8") as f:
            f.write(mock)
        r = subprocess.run([lua, path], capture_output=True, text=True)
        sys.stdout.write(r.stdout)
        sys.stderr.write(r.stderr)
        if r.returncode != 0:
            return r.returncode

        # The user's entry file must require the system part and stay
        # tolerant of a missing user.lua.
        with open(USER_SKEL, encoding="utf-8") as f:
            user = f.read()
        for needle in ('require("/usr/share/simurvan/hypr/simurvan")', 'pcall(require, "user")'):
            if needle not in user:
                print(f"error: {USER_SKEL} lacks {needle}", file=sys.stderr)
                return 1
        r = subprocess.run(["luac5.4" if shutil.which("luac5.4") else "luac", "-p", USER_SKEL])
        if r.returncode != 0:
            return r.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
