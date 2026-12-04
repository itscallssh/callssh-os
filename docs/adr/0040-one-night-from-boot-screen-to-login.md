# 0040. One night from the boot screen to the login screen

- Status: accepted
- Date: 2026-12-04

## Context

Between Simurvan's boot screen (Plymouth, ADR 0023) and its login screen
(ADR 0014) the screen went black. Measured in the ISO E2E install job of
#112's head, 190fdd8f (run 47254330217, boot 1, QEMU's screen once a
second, kept on the branch `e2e/iso-47254330217`): the boot screen with the
name at 4 to 8 s (`shots/boot1-004…008`), a screen that is 100 % rgb(0, 0,
0) at 9 s (`boot1-009-0009s.png`), the login screen at 11 s. Sampled once a
second, a shorter black frame could also have been missed.

Where the black comes from, read in the sources of the versions Simurvan
ships (snapshot 2026-11-29):

1. greetd 0.9.0 puts the greeter's VT into text mode before it starts the
   greeter (`greetd/src/session/worker.rs:149`, `KDSETMODE KD_TEXT`, "for
   compatibility"; also `server.rs:26`). It has no setting for this.
2. Linux (`drivers/video/fbdev/core/fbcon.c`, `fbcon_unblank`;
   `drivers/gpu/drm/clients/drm_fbdev_helper.c`, `drm_fb_helper_set_par`):
   the switch of the foreground VT from graphics to text makes the
   framebuffer console show itself with `FB_ACTIVATE_KD_TEXT`, which
   *forces* the console's picture onto the display even past a DRM master.
   The console is bound early on purpose (`fbcon=nodefer`, ADR 0029's first
   fact; it fixed a failing console setup), so it is always there to do so.
   Its picture is the empty console: colour 0, black.
3. Plymouth (26.134.222) removes its framebuffers when it ends
   (`ply_renderer_buffer_free`, `drmModeRmFB`), and its last close of the
   DRM device hands the display back to the console.

So the frame Plymouth retains with `plymouth quit --retain-splash` cannot
reach the greeter here: whatever Plymouth leaves, greetd's text mode puts
the console in front of it, and Hyprland's first frame replaces it after
that. Keeping Plymouth alive and inactive (`plymouth deactivate`) until the
greeter draws was weighed and set aside: point 2 shows the console all the
same, and it would add a root service between greetd and Plymouth, a new
order between `plymouth-quit-wait.service` (which greetd's own unit waits
for) and the greeter, and a new way for the text login to stay hidden
while Plymouth holds the device. Hyprland cannot take over Plymouth's
picture either: aquamarine 0.16 commits its own first frame.

## Decision

The handoff is not black because the screen is never black in it: every
layer that is on the screen between the boot screen and the login screen
shows the boot screen's night, rgb(10, 16, 39), the middle of the boot
screen's gradient (`simurvan.script`: 0.047, 0.078, 0.188 at the top,
0.027, 0.047, 0.118 at the bottom).

1. **The console's black is the night.** Every installed boot entry
   carries `vt.default_red=10 vt.default_grn=16 vt.default_blu=39`: the
   kernel's palette entry 0 only (the array parameter takes its first
   value; the other 15 colours stay the kernel's). It is in the installer's
   command line and a machine-state fact (ADR 0029, `CMDLINE_PARAMS`), so
   machines installed before it get it with their next update, and an
   admin's own value for one of the keys is kept. The console greetd shows
   (point 2) is then the night with nothing on it (the cursor is already
   hidden, `vt.global_cursor_default=0`).
2. **The greeter's Hyprland shows the night.** `greeter/hyprland.lua` sets
   `misc.background_color = "rgb(0a1027)"`: Hyprland's frames before the
   greeter's first are the night, not its default grey.
3. **The greeter rises out of it.** The greeter's window is transparent
   and its whole face, background included, fades in once over the night
   (`Greeter.qml`, `face`: 640 ms, at once when motion is reduced). Its
   first frame is the night.
4. **Nothing else changes.** Plymouth quits as before
   (`plymouth-quit.service`, before greetd); greetd, the greeter's
   watchdog (20 s, ADR 0036) and its text login, the software path, the
   passphrase on the boot screen (ADR 0034), VT switching and the shutdown
   splash keep their units and their order.
5. **The proof is the screen.** Boot 1 of the ISO E2E install job and of
   the dual-boot job (encrypted: through the passphrase) is watched from
   its start to E2E-GREETER-READY: QEMU's screen every 0.1 s as raw PPM,
   each sorted by `tests/e2e/check_handoff.py` (boot screen, black, dark,
   light), all of them in `handoff.tsv`, the screens where the kind changes
   kept as `shots/boot1-handoff-*.png`. The job fails when a screen after
   the first boot screen is black (98 % of it with no channel over 12),
   when the login screen never came after it, or when the screens of the
   handoff were more than 0.75 s apart.

## Measured

- Before: run 47254330217 (above), once a second: splash, a black frame,
  the login screen.
- After: filled in from this change's ISO E2E run (below).

## Consequences

- The text consoles (the text login, tty2 to tty6, a boot that fails to
  the console) are on the night instead of black, and text a program
  writes in colour 0 on them is that blue, not black. `check_greeter.py
  --text-login` still takes them (luminance 17, under its 40).
- The look of the handoff is: the boot screen, then for about a second the
  night without the name (Plymouth has quit; greetd starts Hyprland), then
  the login screen rising out of it.
- The live ISO is not changed by this: it shows the installer on the text
  console, not a greeter.

## Not in this decision

- Keeping the name on the screen through the handoff (the night alone is
  carried): that needs the boot screen's picture handed to Hyprland, which
  aquamarine does not take.
- The frame after the password, from the greeter to the desktop.

## Test

- `tests/greeter_test.sh`: the console's colour in the machine state and
  in the installer's command line, the greeter's Hyprland background and
  the middle of the boot screen's gradient are one colour; the greeter's
  window is transparent and its face rises.
- `tests/qmp_shots_test.sh`: the watch against a stand-in QEMU monitor:
  screens sorted and kept, the watch ends at the ready line; a black frame
  after the boot screen fails, as do no boot screen, no login screen, and
  screens too far apart.
- `tests/pixel_checks_test.sh`: the kinds of real screens (the boot screen
  with the name and the black frame of run 47254330217, the login screen,
  the text login on the night).
- Unit tests: the installer's command line and the machine-state fact
  carry the three parameters; an admin's value for a key is kept.
- ISO E2E: the guest reads the palette back from
  `/sys/module/vt/parameters`; `handoff.tsv` judged on the install job's
  and the dual-boot job's boot 1. The watchdog's failure injection (the
  `gpu` job, case `watchdog`: the greeter draws nothing) still has to end
  at a text login that `check_greeter.py --text-login` takes.
