# Machines for the hardware report (ADR 0025 decision 3)

Each file describes one machine as the report reads it (`/sys`, the
kernel's log, the disks' own health), one fact per line; the format is in
`crates/simurvan-install-core/src/hardware.rs` (its tests, `build`).

- `qemu-q35-ovmf.txt`: the end-to-end test's virtual machine (QEMU q35,
  OVMF without Secure Boot, standard VGA, virtio disk), as its live ISO
  saw it in CI.
- `laptop-intel-nvidia.txt`: an Intel Tiger Lake laptop with an NVIDIA
  RTX 3060 (hybrid graphics), Intel AX201 Wi-Fi whose firmware file is
  missing, Intel Bluetooth.
- `desktop-amd-secureboot.txt`: an AMD Rembrandt machine with Secure Boot
  on, a Realtek USB Bluetooth dongle without its firmware, and a SATA disk
  that reports it is failing.

The device ids are real (pci.ids, usb.ids); the two real-machine files are
written from those ids and the kernel's own messages, not yet recorded on
the machines themselves. A recording from a real machine replaces them:
`/run/simurvan/hardware.txt` and the ids under `/sys/bus/pci/devices` of
the live ISO on that machine are what a bug report sends.
