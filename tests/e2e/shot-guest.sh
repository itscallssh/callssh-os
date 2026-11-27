#!/usr/bin/env bash
# Inside the disposable VM, as root: install the desktop (Hyprland 0.57,
# Quickshell 0.3.2 and the callssh shell, set up exactly as callssh-install
# and setup-user do), log the user in on tty1 so .bash_profile starts
# Hyprland, wait for shots.sh to take screenshots with grim, then copy them
# and the logs to the FAT /boot disk, which the host can read.
set -uo pipefail
OUT=/boot/shots
mkdir -p "$OUT"
log() { printf 'SHOT: %s\n' "$*"; printf '%s\n' "$*" >>"$OUT/guest.log"; }
USER_NAME=saman

if [[ ! -f /var/lib/callssh-shot/installed ]]; then
    pacman-key --init >/dev/null 2>&1
    pacman-key --populate archlinuxarm >/dev/null 2>&1
    # The VM boots the host's kernel; its own kernel and firmware only cost
    # downloads (and mkinitcpio would rewrite /boot).
    mapfile -t kpkgs < <(pacman -Qq | grep -E '^linux-(aarch64|firmware)')
    ((${#kpkgs[@]})) && pacman -Rdd --noconfirm "${kpkgs[@]}" >>"$OUT/pacman.log" 2>&1
    ok=0
    for _ in 1 2 3; do
        if pacman -Syu --noconfirm --needed hyprland quickshell qt6-svg qt6-wayland foot mako grim \
            inter-font ttf-jetbrains-mono noto-fonts mesa wl-clipboard power-profiles-daemon \
            hypridle hyprsunset libnotify git jq >>"$OUT/pacman.log" 2>&1; then ok=1; break; fi
        sleep 15
    done
    ((ok)) || { log "pacman failed"; sync; systemctl poweroff; exit 1; }
    log "installed: $(pacman -Q hyprland quickshell | tr '\n' ' ')"

    useradd -m -G wheel,video,input -s /bin/bash "$USER_NAME"
    passwd -d "$USER_NAME" >/dev/null
    # What callssh-install does after archinstall.
    cp -rT /root/shot/rootfs /
    chmod 755 /usr/local/lib/callssh/setup-user
    install -d /usr/share/callssh/themes /usr/share/doc/callssh
    for t in chini lajvard; do
        callssh theme render quickshell --theme "$t" --output "/usr/share/callssh/themes/$t.json"
    done
    install -m644 /root/shot/KEYBINDINGS.md /usr/share/doc/callssh/KEYBINDINGS.md
    fc-cache -f >/dev/null
    systemctl enable --now power-profiles-daemon >/dev/null 2>&1
    runuser -l "$USER_NAME" -c 'CALLSSH_THEME=chini /usr/local/lib/callssh/setup-user' >>"$OUT/guest.log" 2>&1
    # The example system.toml has the project ~/code/callssh-os: give it a
    # repository with a change, so the island shows a branch and a count.
    runuser -l "$USER_NAME" -c 'mkdir -p ~/code/callssh-os && cd ~/code/callssh-os && git init -q -b main &&
        echo "# callssh OS" >README.md && git add README.md &&
        git -c user.name=Saman -c user.email=s@example.org commit -qm init && echo wip >>README.md && touch notes.md'
    install -m755 /root/shot/shots.sh "/home/$USER_NAME/.config/hypr/shots.sh"
    chown "$USER_NAME:" "/home/$USER_NAME/.config/hypr/shots.sh"
    cat >>"/home/$USER_NAME/.config/hypr/user.lua" <<'LUA'

-- VM screenshot run (tests/e2e/shots.sh); not part of callssh.
hl.on("hyprland.start", function()
    hl.exec_cmd("sh ~/.config/hypr/shots.sh")
end)
LUA
    install -d /etc/systemd/system/getty@tty1.service.d
    cat >/etc/systemd/system/getty@tty1.service.d/autologin.conf <<EOF2
[Service]
ExecStart=
ExecStart=-/sbin/agetty -o '-p -f -- \\\\u' --noclear --autologin $USER_NAME %I \$TERM
EOF2
    mkdir -p /var/lib/callssh-shot && touch /var/lib/callssh-shot/installed
    log "set up; logging $USER_NAME in on tty1"
    systemctl daemon-reload
    systemctl restart getty@tty1
fi

# Wait for the screenshots (software rendering in an emulated CPU is slow).
for _ in $(seq 1 720); do
    [[ -f /tmp/callssh-shots/done ]] && break
    sleep 10
done
cp /tmp/callssh-shots/*.png "$OUT/" 2>/dev/null
cp /tmp/callssh-shots/*.log "$OUT/" 2>/dev/null
cp /run/user/*/hypr/*/hyprland.log "$OUT/hyprland.log" 2>/dev/null
journalctl -b --no-pager >"$OUT/journal.log" 2>&1
log "copied: $(find "$OUT" -maxdepth 1 -type f -printf '%f ')"
sync
systemctl poweroff
