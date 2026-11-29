# Keybindings specification (v1)

`MOD` is the OS modifier, `Super` by default (`keybindings.modifier`).

## The grammar

The layout is a grammar, not a list, so it can be learned once:

| Prefix | Meaning |
|---|---|
| `MOD + key` | go to / open / toggle |
| `MOD + SHIFT + key` | move / send / the stronger variant |
| `MOD + CTRL + key` | system: session, power, displays |
| `MOD + ALT + key` | **reserved for the user**; Simurvan never binds it |

Rules:
1. No Simurvan binding uses `CTRL` or `ALT` without `MOD`, so app shortcuts
   are never stolen.
2. Directions are always `H J K L` (with arrow keys as aliases).
3. Every binding is an *action id*; users remap actions, not keys.
4. `MOD + /` always shows this sheet, filtered to the current context.

## Core

| Chord | Action id | Does |
|---|---|---|
| `MOD+Space` | `palette.open` | command palette |
| `MOD+/` | `help.keys` | keybinding sheet |
| `MOD+Return` | `terminal.open` | terminal in current project |
| `MOD+E` | `editor.open` | editor in current project |
| `MOD+B` | `browser.open` | browser with project profile |
| `MOD+Q` | `window.close` | close focused window |

## Projects

| Chord | Action id | Does |
|---|---|---|
| `MOD+P` | `project.switch` | project switcher |
| `MOD+grave` | `project.previous` | back to previous project |
| `MOD+SHIFT+P` | `project.save` | save current session now |

## Windows

| Chord | Action id | Does |
|---|---|---|
| `MOD+H/J/K/L` | `window.focus.{left,down,up,right}` | move focus |
| `MOD+SHIFT+H/J/K/L` | `window.move.{left,down,up,right}` | move window |
| `MOD+F` | `window.fullscreen` | toggle fullscreen |
| `MOD+T` | `window.float` | toggle floating |
| `MOD+Tab` | `window.last` | last focused window |
| `MOD+1..9` | `workspace.go.N` | go to workspace |
| `MOD+SHIFT+1..9` | `workspace.send.N` | send window to workspace |

## Tools

| Chord | Action id | Does |
|---|---|---|
| `MOD+V` | `clipboard.history` | clipboard history |
| `MOD+N` | `notifications.center` | notification center |
| `MOD+M` | `focus.mode` | focus mode picker |
| `MOD+comma` | `settings.open` | settings |
| `MOD+SHIFT+S` | `screenshot.region` | screenshot a region |
| `MOD+SHIFT+R` | `screen.record` | toggle screen recording |

## System

| Chord | Action id | Does |
|---|---|---|
| `MOD+CTRL+L` | `session.lock` | lock |
| `MOD+CTRL+Escape` | `session.power` | power menu |
| `MOD+CTRL+D` | `display.settings` | displays |
