#!/bin/sh
# Run inside the Hyprland session of the screenshot VM (started from
# user.lua). Takes real screenshots of the callssh desktop with grim.
D=/tmp/callssh-shots
mkdir -p "$D"
IPC="qs -p /usr/share/callssh/shell ipc call shell"
step() { sleep "$1"; grim "$D/$2.png" 2>>"$D/shots.log"; echo "shot $2" >>"$D/shots.log"; }

step "${SHOT_WAIT:-300}" 1-desktop
foot -e sh -c 'callssh doctor; echo; callssh status | jq .; exec sleep 3600' &
step 90 2-terminal
$IPC toggle quick; step 60 3-quick-settings; $IPC close
$IPC toggle power; step 60 4-power; $IPC close
$IPC projects; step 60 5-projects; $IPC close
CALLSSH_THEME=lajvard /usr/local/lib/callssh/setup-user >/dev/null 2>&1
step 90 6-lajvard
$IPC toggle quick; step 60 7-lajvard-quick-settings; $IPC close
qs log -p /usr/share/callssh/shell >"$D/quickshell.log" 2>&1
touch "$D/done"
