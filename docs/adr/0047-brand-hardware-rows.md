# 0047. Brand hardware: what the table adds for makers' machines, and what it refuses

- Status: proposed (2026-12-05)
- Date: 2026-12-05
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (the hardware table; this is its step H4), [0043](0043-simurvan-nonfree.md) (NVIDIA's 580 driver from `[simurvan-nonfree]`), [0044](0044-the-table-is-held-to-the-kernel.md) (current hardware; "Intel CPUs of family 18 and later: to be decided"), [0045](0045-driver-cache-on-the-iso.md) (the driver cache and what it leaves out), [0046](0046-every-boot-looks-again.md) (doctor's `video` check)
- Measured: (nothing ran on such hardware; every row is matched on a recorded machine written from real ids, and every package resolves on the 2026/11/29 snapshot)

## Context

ADR 0042 left a list for H4 (decision 5): Surface touch, Apple T2, the
makers' laptop tools, Broadcom Wi-Fi, `libva-nvidia-driver`, NVIDIA's
suspend services. ADR 0044 left Intel CPUs of family 18. Each needs either
a package that exists on Simurvan's Arch snapshot or a reason it is not
there. What was found on the snapshot (2026/11/29: `core.db`, `extra.db`,
`core.files`, `extra.files`) and in the upstream sources:

- **NVIDIA's VA-API.** `libva-nvidia-driver` 0.0.18-1 is in `extra`
  (65 KiB; its dependencies, GStreamer's bad-plugin libraries and libegl,
  are in the system image). It needs NVIDIA's driver 470 or 500+ and
  `nvidia-drm.modeset=1` (its README), both of which both NVIDIA rows give.
  libva picks it by itself on a GPU bound to `nvidia-drm` (libva 2.24.0,
  `va/drm/va_drm_utils.c`: `nvidia-drm` → `nvidia`), so no environment is
  needed. doctor's `video` check already tells an NVIDIA machine without it
  to `simurvan update --add libva-nvidia-driver`.
- **NVIDIA's suspend services.** Arch's `nvidia-utils` 620.73.04-1 ships
  `nvidia-suspend`, `-hibernate` and `-resume` but enables none, and its
  install script disables them on upgrade: "With 595+ open kernel modules,
  video memory preservation is handled by kernel suspend notifiers, making
  the nvidia suspend/hibernate services unnecessary." NVIDIA's own (not
  open) 580 modules still need them with
  `NVreg_PreserveVideoMemoryAllocations=1` (580.196.07 README, "Power
  Management Support"), which Simurvan's `nvidia-580xx-utils` sets and
  whose install script enables them.
- **Intel family 18.** Nova Lake is `IFM(18, 0x01)` and `IFM(18, 0x03)`,
  Razor Lake family 18 too, and family 19 is Xeon (Linux
  `arch/x86/include/asm/intel-family.h`). thermald 2.5.13 (Arch
  2:2.5.13-1) lists Nova Lake S and U/P/H/HX (base family 15 with
  extended family 3, models 0x01 and 0x03), for adaptive mode, which its
  unit uses (`--adaptive`); on a model it does not know it exits 2, which
  its unit counts as success (`SuccessExitStatus=2`). The `intel-thermald`
  row matched family 6 only.
- **Makers' tools in Arch.** `asusctl` and `framework-system` are already
  rows. `libsmbios` 2.4.3-9 (Dell: `smbios-battery-ctl`,
  `smbios-thermal-ctl`, `smbios-keyboard-ctl`, Python tools with their
  bindings; Python is in the base set) is in `extra`. Nothing else is:
  no `supergfxctl`, `thinkfan`, `tp_smapi`, Lenovo or HP tool. The
  snapshot's `linux` has the makers' platform drivers (`thinkpad_acpi`,
  `ideapad-laptop`, the `lenovo-wmi-*` and `think-lmi` drivers, `hp-wmi`,
  `hp-bioscfg`, `dell-laptop`, `dell-pc`): battery charge limits through
  the standard power-supply files where the firmware has them, and power
  profiles through `platform_profile`, which `power-profiles-daemon` (base
  set) uses.
- **Surface touch and pen.** `iptsd` is not in Arch, and the snapshot's
  `linux` has no IPTS or ITHC driver (its module list in `core.files`:
  Surface's aggregator, keyboard, battery, fan and platform profile
  drivers, but nothing for touch). iptsd does nothing without the
  linux-surface kernel.
- **Apple T2.** `linux-t2`, `apple-bcm-firmware`, `t2fanrd`, `tiny-dfr` are
  not in Arch, and the snapshot's `linux` has no `apple-bce` (the T2's
  keyboard, trackpad and sound path); it has the Touch Bar's
  `hid-appletb-kbd`, `hid-appletb-bl` and `appletbdrm`.

## Decision

1. **`libva-nvidia-driver` on both NVIDIA rows.** `nvidia-turing-and-newer`
   and `nvidia-maxwell-pascal-volta` install it with the driver; a row is
   applied whole, so it waits with the driver when the driver waits. The
   driver cache leaves it out (`iso/driver-cache.conf`): beside NVIDIA's
   left-out driver a cached copy could never be used. `hardware-notice` and
   doctor call it part of "the NVIDIA graphics driver".

2. **NVIDIA's suspend services on the 580 row only.** The row gives
   `nvidia-hibernate.service`, `nvidia-resume.service` and
   `nvidia-suspend.service`, so they are a fact of the plan, enabled by the
   install and by a later row's `services` fact (ADR 0046) as well as by the
   package's script, and a row demoted for a missing package takes them
   with it. The open row gives none, by Arch's and NVIDIA's word above; a
   test holds both.

3. **Intel CPUs of family 18 get thermald on laptops.** `intel-thermald`
   gains a second block: `GenuineIntel`, family 18, any model, a battery,
   no `hypervisor`. Any model, because thermald's own list decides whether
   it acts and its unit never fails on a model it does not know; a model
   list in the table would only go stale. Family 19 (Xeon) is not matched.
   Microcode needs nothing: `intel-microcode` matches every Intel CPU.

4. **Dell laptops get `libsmbios`.** `dell`: `sys_vendor` `Dell Inc.` with
   a battery, x86_64; its note names the two commands. Not on desktops (no
   charge mode), not for other makers.

5. **No rows for Lenovo, HP and others' laptops**, because the kernel gives
   what a tool would and Arch has none. They are *kernel only* in
   `docs/HARDWARE.md`.

6. **Surface touch and Apple T2 stay notes.** Both need a kernel Simurvan
   does not build (linux-surface, linux-t2), and a package without its
   kernel would install something that does nothing. Shipping another
   kernel flavour is a decision of its own (its modules, the NVIDIA build
   pinned to `linux`, the coverage data, the fallback image), not a row: it
   is left to a later ADR, and the rows keep saying what does not work.

7. **Broadcom Wi-Fi is its own step.** `broadcom-wl-dkms` (the only `wl` in
   Arch, 6.30.223.271-50) builds a module on the machine with DKMS, which
   Simurvan has never done; whether that build works for the snapshot's
   `linux` must be proved before a row gives it. A separate change and,
   if it adds DKMS, its own decision.

## Consequences

- An NVIDIA desktop decodes video on the GPU through VA-API out of the box,
  and doctor's `video` warning goes away once the driver is installed.
- A Maxwell, Pascal or Volta machine keeps its session across suspend even
  if the package's own script did not enable the services; a Turing or
  newer machine gets nothing it does not need.
- A Nova Lake laptop is cooled by its firmware's thermal tables like the
  Intel laptops before it.
- The driver cache grows by `libsmbios` only (0.2 MiB; 35 of 48 MiB).
- Nothing here ran on real hardware: these rows are *matched*, never
  *verified*, until a hardware report says otherwise.
- Rollback: revert the change; a machine that installed these packages
  keeps them, and `simurvan rollback` undoes an install made through an
  update (ADR 0006).
