# 0029. Machine state converges on every update

- Status: proposed
- Date: 2026-12-02

## Context

The installer writes the machine's system state once: the kernel command
line in each Limine entry, the mkinitcpio drop-in, the console and
Plymouth settings, zram, fstab options, enabled units. Nothing revisits
them. The `simurvan` package's `post_upgrade` enables units and rewrites
`/etc/simurvan` (ADR 0028), and that is all. So a fix to any of them reaches
new installs only, and a machine installed today stays on today's choices
for good. Saman's 30-day machine is the first one this would strand.

Two easy answers are wrong for Simurvan:

- **Numbered one-shot scripts** run once per machine. They cannot tell a
  machine that already has the state from one that does not (a guard that
  checks the file on disk misses an initramfs never rebuilt), they run
  outside the update's snapshot pair, and a failure half way leaves the
  machine between two states with nobody to notice.
- **Rewriting files from the package hooks** (`post_upgrade`) runs inside
  pacman's transaction, before the health check, with no undo of its own,
  and cannot batch a rebuild.

Simurvan already has the parts for a better answer: `simurvan update` takes
a snapshot pair, keeps a journal that a power cut is recovered from (ADR
0009), checks health strictly after, and undoes on failure; Limine's config
has one validated writer (`limine::write_config`); the machine layer
`/etc/simurvan` keeps what an admin changed (ADR 0028).

## Decision

1. **Facts, not migrations.** The machine's system state is a list of
   *facts*, in `simurvan-system::state`, each a typed check of one thing:
   what the machine has (`observe`), what this release wants (`desired`),
   and how to make the one into the other (`apply`). A fact is true or it
   is not; there is no "already ran". Running all facts twice changes
   nothing the second time. Each fact says what its change needs after:
   nothing, an initramfs build, a Limine config write, or a reboot.

2. **What a fact compares with is what takes effect.** A fact about the
   initramfs compares with the files inside the built images (`lsinitcpio`),
   not the drop-in on disk; a fact about the command line compares with
   each Limine entry's `cmdline` and, for "needs a reboot", with
   `/proc/cmdline`; a fact about a unit compares with `systemctl
   is-enabled`. A file that says the right thing in front of an image built
   before it does not make the fact true.

3. **Only inside `simurvan update`.** After pacman and before the health
   check, inside the same snapshot pair and journal: the update's journal
   gets a phase `State` between `Pacman` and the check, so recovery after a
   power cut knows the state was being changed and undoes the whole update
   as it does today. Facts are applied in a fixed order; the rebuilds they
   need are done once at the end (one `mkinitcpio -P`, one Limine write
   through the validated writer). A fact that fails, or a rebuild that
   fails, fails the update, which is undone. `simurvan update` with nothing
   to upgrade still converges the facts, so a machine reaches the state
   without waiting for a package.

4. **The admin wins.** A file a fact owns carries the line
   `# Simurvan state: <fact name>` at its top. A file without it is the
   admin's (ADR 0028's rule for `/etc/simurvan`): the fact is reported as
   "kept: changed by hand" and is never written. Command-line parameters
   are owned one by one: a fact adds or removes only the parameters in its
   own list, and leaves any other parameter in the entry alone.

5. **Visible.** `simurvan doctor` gets a `state` check: the facts that are
   not true yet, by name, and those waiting for a reboot (the entry has
   the parameter, `/proc/cmdline` does not). `simurvan state` lists every
   fact with its state (true / will change on the next update / kept by
   the admin / needs a reboot); `simurvan state --check` exits non-zero
   when any is not true. Nothing changes state outside `simurvan update`.

6. **The first facts** are the ones this ADR is proven with:
   - `cmdline`: every Simurvan Limine entry carries the parameters this
     release requires (the installer's formula, from one shared function),
     with the root and LUKS parts read from the entry itself, never
     guessed;
   - `fstrim`: `fstrim.timer` is enabled (SSDs trimmed weekly; on a disk
     without discard support it does nothing).
   The P0 items that follow (Latin keyboard layout, the firmware boot
   entry) land as facts, so they reach installed machines too.

## Consequences

- A fix to system state reaches every installed machine on its next
  `simurvan update`, under the same snapshot, health check and undo as a
  package.
- A release that changes a fact must ship the fact, its unit tests against
  the fake exec (true, false, applied, applied twice, kept by the admin),
  and an E2E that installs, updates to a package that changes it, reboots
  and asserts from the running system (`/proc/cmdline`, `lsinitcpio`,
  `systemctl`).
- `post_upgrade` keeps only what must happen inside pacman (enabling the
  recovery service); it does not grow into a second place that changes the
  machine.
- Removing a fact leaves what it set; a later fact undoes it explicitly
  when that is wanted.
