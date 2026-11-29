# 0017. aarch64: a lock file for the copy, and how it is published

- Status: accepted (2026-11-29)
- Date: 2026-11-29
- Extends: [0016](0016-aarch64-packages.md) (the aarch64 copy)

## Context
ADR 0016 copies, for each snapshot date, the install set's closure from
Arch Linux Ports (drzee.net) into our own signed repositories, and lets
nothing aarch64 be published until e2e passes on that copy. Two facts make
"the copy" ambiguous as built so far (PRs #18, #19):

- **drzee is live and keeps only the latest version.** Every job that runs
  `aarch64-snapshot.sh all` resolves and downloads again. The copy that
  e2e tested on a pull request and the copy a publish job takes after the
  merge can differ: a package updated upstream in between would be
  published untested. Once upstream moves on, the date's files exist
  nowhere but in our releases.
- **Step 4 builds `[simurvan]` on aarch64 against the copy** (0016,
  decision 8), so the copy must hold the build tools too. Releases are
  immutable (0016, decision 3); a package missing from a published date can
  only come with a new date.

## Decision
1. **`packaging/aarch64.lock` is the copy.** It names the snapshot date and,
   per package, its repository, name, version, file and SHA-256. It is
   written by `aarch64-snapshot.sh lock` (live resolve, version gate,
   upstream SHA-256 and signature, as in 0016) and changes only in a pull
   request, where it is reviewed like code. Its date must equal `SNAPSHOT`
   in `packaging/snapshot.conf`, or every job stops.
2. **Nothing else resolves live.** CI, e2e and publication read the lock.
   Files come from our release for that date when it is published, else
   from drzee; every file must match the lock's SHA-256, and a file from
   drzee also drzee's signature by the pinned key. So the published bytes
   are exactly the bytes the pull request tested.
3. **The lock is a closure, checked.** After the repositories are built,
   pacman resolves the roots against them alone; it must pick exactly the
   lock's packages, no more and no fewer. A root added to
   `aarch64-extra.txt` without a new lock fails here.
4. **The roots include the build tools**: `base-devel` and the
   `makedepends` of our own PKGBUILDs, so `[simurvan]` builds on aarch64
   against the same date (step 4) without a second copy.
5. **Publication** is a workflow that runs only on `main`, when the lock
   changes or by hand, with the real key and a token limited to
   `simurlabs/pkgs`. Per repository it:
   - leaves a published release alone if its assets are exactly the lock's
     files (names, and the SHA-256 digest GitHub reports for each package)
     plus their signatures and the four database files, and fails
     otherwise; a published date is never changed;
   - deletes a draft left by a failed run;
   - creates the release as a draft, uploads packages and signatures
     first and the databases last, checks every asset's name, size and
     digest against the local file, and only then makes it public, never
     as the repository's "latest" release.
6. **The version gate** (0016, decision 7) runs when the lock is written,
   against upstream's whole database. CI repeats it from the lock for the
   gated packages the copy holds.

## Consequences
- A date's aarch64 packages are fixed by a file in git, and what users get
  is what CI tested, byte for byte.
- After publication, e2e and CI read our own release, not drzee: tests no
  longer depend on upstream still having the date's files.
- Moving the date or adding a package is a pull request that rewrites the
  lock (`aarch64-snapshot.sh lock`); after a date is published, adding a
  package needs a new date.
- The lock is a few hundred lines; it changes with every date move.
