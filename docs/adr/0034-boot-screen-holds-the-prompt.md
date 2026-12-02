# 0034. The boot screen holds the passphrase prompt

- Status: accepted
- Date: 2026-12-02

## Context

Every boot shows Plymouth, and an encrypted boot asks for the passphrase
on it. Two failures are reported on Plymouth systems:

1. Since kernel 7.1 the initramfs is unpacked asynchronously by default,
   alongside device probing. Reports on 7.1 show init's early mounts
   failing while unpacking settles; plymouthd then exits, and the
   passphrase is asked on the bare text console. Typeable, but it looks
   broken, and nothing tells the user why. Simurvan pins kernel 7.3.6
   (snapshot 2026-11-29); no upstream change that names this race was
   found, so it is treated as present.
2. systemd 257 to 261 asked `/dev/console` for its size with ANSI
   sequences at start and could wait for a reply that never came, about
   one boot in ten, on a black screen until a key was pressed. Simurvan
   pins systemd 262.2, whose `terminal_fix_size()` and
   `query_term_for_tty()` do not query a virtual console at all (the
   kernel's size is authoritative there). Simurvan's console is a virtual
   console, so this hang cannot happen on 262.2 and needs no parameter.

## Decision

1. Every Simurvan boot entry carries `initramfs_async=0`: the kernel
   finishes unpacking before it runs init. It is in the installer's
   command line and in the machine-state facts (ADR 0029), so machines
   installed before it get it with their next update and keep an admin's
   own `initramfs_async=` value. The cost is the time to unpack an
   autodetected image (tens of MiB), well under a second; the size gate
   of gap P1-7 keeps it that way.
2. No terminal parameter for the console size query: systemd 262.2 skips
   it on a virtual console (read in its source at that tag). When the
   snapshot moves systemd to a new major version, this is read again.
3. The proof is the boot itself: on an encrypted boot, Plymouth's
   password agent forwarded the request (it only runs while plymouthd
   does) and the console agent never started. A boot that fell back to
   the text console fails the E2E.

## Not in this decision

- A per-boot health record and its trend in the doctor (prompt on the
  boot screen or not, seconds to the login screen, waits for a key):
  with the boot-time budget, gap P2-16.
- Removing `initramfs_async=0` when an upstream fix is identified: a new
  ADR, with the E2E above passing without it.

## Test

- Unit: the installer's command line has every machine-state parameter;
  older entries get both parameters, an admin's value for the same key is
  kept, keys are matched as keys.
- ISO E2E: the installed system boots with both parameters; the
  older-machine stage strips them and the state convergence brings them
  back. Dual-boot E2E (encrypted, virtio keyboard only): the passphrase
  was asked through Plymouth's agent and never on the text console.
