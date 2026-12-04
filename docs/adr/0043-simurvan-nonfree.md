# 0043. [simurvan-nonfree]: proprietary drivers in their own repository, GitHub only

- Status: accepted (2026-12-04, Saman: option B, a separate signed repository published on GitHub only)
- Date: 2026-12-04
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (H2b built NVIDIA's 580 legacy driver; this is H2d, how it reaches machines), [0020](0020-second-repository-host.md) (the Codeberg mirror), [0012](0012-dated-arch-snapshots.md) (the snapshot), [0013](0013-stable-channel-by-promotion.md) (testing and stable)

## Context

ADR 0042 H2b added recipes for NVIDIA's 580 legacy driver, the last one for
Maxwell, Pascal and Volta GPUs: `nvidia-580xx-utils` (user space) and
`nvidia-580xx` (NVIDIA's proprietary kernel modules, built by Simurvan for
the exact `linux` of the snapshot and depending on exactly it,
`linux=7.3.6.arch1-1`). The hardware table names them for those GPUs, but
nothing published them and the installer did not read them, so such a
machine stayed on nouveau, its row *pending*.

They could not simply go into `[simurvan]`:

- **Codeberg.** Every package of `[simurvan]` is copied to the Codeberg
  mirror (ADR 0020). Codeberg's terms of use, section 2(1), accept content
  under free licenses only, and its default storage quota is 1.5 GiB. The
  driver is not free software, and its user space alone is a few hundred
  MB per version.
- **The license.** NVIDIA's driver license (the LICENSE in the `.run`;
  the current text is nvidia.com/en-us/drivers/nvidia-license, v. February
  25, 2025) allows, in section 1.1(d), distributing the software "for use
  with operating system kernels distributed under the terms of an
  OSI-approved open source license", provided (i) its binary files are not
  modified in any way (except uncompressing) and (ii) the agreement goes to
  each recipient. Section 2.7 forbids any other distribution, and 2.3 any
  modification or derivative of what it ships in binary form.

## Decision

1. **A repository of its own, `[simurvan-nonfree]`.** Software that is not
   free goes there and only there. It is a pacman repository like
   `[simurvan]`, signed with the same key (`REPO_KEY_FPR`: each package
   and the database), with its own database `simurvan-nonfree.db`.
   `packaging/repo.conf` names it once: `NONFREE_NAME`, `NONFREE_SUFFIX`
   (`-nonfree`), `NONFREE_PACKAGES` (the whole list of what it may carry:
   `nvidia-580xx nvidia-580xx-utils`, which a test ties to the recipes
   whose license is `LicenseRef-*` and to the table's `nonfree` key) and
   `NONFREE_CHANNELS` (the channels it is published for).

2. **GitHub only.** It is published on GitHub releases of `REPO_GITHUB`
   (`simurlabs/pkgs`), one release per channel tagged `<channel>-nonfree`
   (`testing-nonfree`), and served from `REPO_URL` alone: never from
   `REPO_MIRRORS` nor `CHANNEL_MIRRORS`. This is enforced, not just
   intended:
   - `mirror-sync.sh` refuses any `-nonfree` channel before reading
     anything, and refuses a channel whose signed database names a package
     of `NONFREE_PACKAGES` or one with a `LicenseRef-*` license before
     uploading anything;
   - `publish-github.sh` refuses those packages for every free channel
     (`candidates` too, which feeds stable, which is mirrored), and refuses
     anything else for a `-nonfree` channel, before any network call;
   - tests check both, and that no workflow hands a `-nonfree` channel to
     `mirror-sync.sh`.

3. **Built in its own job, for the snapshot's kernel, or not published.**
   The Packages workflow has a `nonfree` job beside `publish`, with no
   dependency either way and its own concurrency group: `[simurvan]`'s
   publish never waits for NVIDIA's build nor fails with it. It runs after
   CI passes on main, by hand, and daily (so a failed run heals; it builds
   only when the recipes' versions are not published). Before building,
   `nonfree.sh plan` refuses a recipe pinned to another `linux` than the
   snapshot's (`move-snapshot.sh` moves the pin with the snapshot; a new
   kernel series stops the move, ADR 0042 H2b). After building,
   `nonfree.sh verify` refuses to publish anything but the whole set:
   exactly `NONFREE_PACKAGES`, each at its recipe's version, the modules
   depending on exactly the snapshot's `linux` and on the user space given
   with them. A failure is loud (the job fails) and publishes nothing. Pull
   requests do not build NVIDIA's driver; CI runs `tests/nonfree_test.sh`,
   the structural check, instead.

4. **The installer reads it when the plan needs it.** When a row with
   `nonfree` packages fires and the install downloads its packages:
   - the section comes from `pacman-repo.sh --print-nonfree` (repo.conf;
     refused for a channel it is not published for);
   - the repository key is trusted by the live system (the medium's own
     `simurvan-keyring`, installed with `pacman -U`; pacstrap's new
     keyring is populated from the same keyrings directory);
   - its signed database is synced into the empty fetch root, and pacman
     resolves the row with the whole base set (`pacman -Sp`); since the
     modules depend on exactly one `linux`, a build for another kernel is
     refused there, and the row says so ("no build for this install's linux
     in [simurvan-nonfree] yet", with pacman's line);
   - the packages join the base set's one download and one `pacstrap`
     transaction, through a copy of the live `pacman.conf` with the section
     (`pacstrap -C`); after it, each must be in the new system's database.

   Anything that fails (the channel has none, the repository cannot be
   read, the key, pacman's refusal, the download, the transaction) leaves
   the row pending with the reason, the GPU on nouveau, and the install
   goes on with the base set: the hardware never costs an install (ADR 0042
   H2a). An install from the system image downloads nothing, so there the
   row is pending and says why. The record,
   `/var/lib/simurvan/hardware-plan.json`, is format 3: `nonfree` in the
   plan, each row and the decision, and `nonfree_repo` (the server, the
   `linux` the modules were resolved against, whether it went into
   `pacman.conf`). The installer's *This computer* list shows the row with
   `+` or, with its reason, `~`.

5. **In the installed system's `pacman.conf` exactly when one of its
   packages is installed.** `pacman-repo.sh` writes `[simurvan-nonfree]`
   inside Simurvan's marked block, after `[simurvan]` and before Arch's
   repositories, when the system's pacman database holds a package of
   `NONFREE_PACKAGES`, and removes it when the last one is gone. So the
   installer gets it exactly when it installed the driver, and every later
   run (each `simurvan` upgrade rewrites the block) keeps it while the
   driver is there. On a channel that has no `-nonfree` release it refuses
   and leaves the file as it is, rather than write a server that does not
   exist (which would stop every `pacman -Sy`).

6. **Kernel updates wait for their modules.** `nvidia-580xx` depends on
   `linux=VERSION`. When a snapshot move brings a new `linux` before the
   nonfree job has published modules for it, pacman refuses the upgrade as
   a whole ("installing linux … breaks dependency 'linux=…' required by
   nvidia-580xx"): nothing changes, and the machine never boots a kernel
   without its driver. `pacman-fetch.sh`, the first step of `simurvan
   update` to ask pacman, says this refusal for what it is (not a download
   failure, no second pass) and why; `simurvan update` stops before its
   snapshot with nothing changed. The window is one run of the nonfree job
   after the move reaches main. A `doctor` check that names a held kernel
   is left for H3, with the per-boot check.

7. **Stable: not yet.** `NONFREE_CHANNELS` is `testing`. Promotion (ADR
   0013) cuts from `testing`'s database, which has no nonfree package, so
   it never carries them; there is no `stable-nonfree` release.
   `publish-github.sh` refuses `stable-nonfree`, and `pacman-repo.sh`
   refuses to move a machine with the driver to stable. A `stable-nonfree`
   promoted with stable's lock (the modules must match stable's snapshot,
   not testing's) is needed before stable becomes the channel new installs
   use.

## Consequences

- Maxwell, Pascal and Volta machines installed with a network get NVIDIA's
  580 driver in the install, with the table's `nvidia_drm` arguments, once
  the nonfree job has published it; the row stops being pending on such a
  machine. Not tested on real hardware.
- `[simurvan]` and the Codeberg mirror stay free software only, and a
  mistake that would put a nonfree package there is refused by two
  scripts, before upload.
- GitHub is the only host of `[simurvan-nonfree]`: when it is down, new
  installs leave the row pending and installed machines' updates stop at
  `pacman -Sy` for that repository (as for `[simurvan]` without its mirror).
- Rollback: reverting removes the nonfree job, the installer's reading of
  the repository and the section in `pacman-repo.sh`; machines that have
  the driver keep it (its packages become foreign to pacman) and their
  kernel then holds at the modules' version until they are removed.

### Risks, honestly

- **Secure Boot.** The modules are not signed. Simurvan installs with
  Secure Boot off (ADR 0025), so they load (and taint the kernel). A
  machine on which Secure Boot is turned on later would have its kernel
  refuse them, and the desktop falls back to software drawing (ADR 0036).
  Signing them (a Simurvan MOK) is not part of this decision.
- **The license.** Section 1.1(d) is read as allowing this distribution:
  for use with Linux, binaries unmodified, the agreement in each package
  (`/usr/share/licenses/<package>/LICENSE`, from the `.run` itself). The
  modules are built from NVIDIA's kernel interface source, which NVIDIA
  ships in source form, linked with NVIDIA's precompiled objects
  unmodified, as Arch's own `nvidia` package was until 580.119.02; the
  `.ko` files are then zstd-compressed, which pacman's packages do to every
  module. That linking a binary object counts as not "modifying" it under
  2.3 is the reading every distribution that ships these modules relies
  on; it is not a legal opinion, and NVIDIA (driver-licensing@nvidia.com)
  has not been asked. Section 2.8 limits GeForce software to GeForce
  hardware the user owns: a term for the user, stated by the license in
  the package.
- **Kernels.** Every new `linux` needs a rebuild; a new series needs
  NVIDIA's 580 code checked first (the AUR's 580.196.07 needs a patch for
  7.4), and until then `move-snapshot.sh` stops the snapshot. NVIDIA's 580
  branch will end; after that the modules can only follow kernels its code
  still builds against.

## Alternatives

- **Exclude nonfree files from the mirror, inside `[simurvan]`.** One
  repository, the mirror copying only free files. Rejected: the mirror's
  database would name files it does not have (pacman fails on them, or
  `mirror-sync.sh`'s byte-for-byte check of the database is given up), and
  free software would sit in the same repository as packages whose terms
  forbid what the mirror does.
- **DKMS on the user's machine, as other distributions do.** Ship
  `nvidia-580xx-dkms` and build the modules at install and at every kernel
  update. Rejected: it compiles during the install (minutes, and
  `linux-headers` plus a compiler on every such machine), and a kernel
  update whose build fails (a new series NVIDIA's code does not support
  yet) boots a kernel without its driver, on a machine with nobody there to
  read the error. Prebuilt for the exact pinned kernel, signed, and
  verified before install means a failure happens in CI, where it stops a
  publish, never on the user's machine.
- **Nothing: nouveau for these GPUs.** Rejected with ADR 0042's decision
  3, which gives them NVIDIA's driver: nouveau cannot reclock second
  generation Maxwell and newer GPUs (their firmware must be signed by
  NVIDIA), so they stay at their lowest clocks.
