# Moving to the `callssh` organization

The repository starts private at `itscallssh/callssh-os`. Every link in the
project already points to its final home, `https://github.com/callssh/os`
(`Cargo.toml`, `README.md`, `docs/ISO.md`, `iso/profile/profiledef.sh`).

## Steps

1. Create the organization `callssh` on GitHub (free plan is enough).
2. In `itscallssh/callssh-os` → **Settings → General → Transfer ownership**,
   transfer to `callssh` and rename the repository to `os`.
   GitHub redirects the old URL, so existing clones keep working.
3. In the organization: **Settings → Actions → General**, allow GitHub
   Actions and set workflow permissions to *Read and write* (the ISO job
   attaches the image to releases on `v*` tags).
4. Protect `main`: require the `CI` workflow to pass before merging.
5. Update local clones: `git remote set-url origin https://github.com/callssh/os.git`.
6. Tick "Create the `callssh` GitHub org and push" in [ROADMAP.md](ROADMAP.md).

## Building the ISO

- **By hand:** Actions → **ISO** → *Run workflow*. When it finishes (about
  20–40 min), download the `callssh-iso` artifact: the `.iso` and its `.sha256`.
  Artifacts are kept for 14 days.
- **For a release:** tag and push (`git tag -s v0.1.0 -m v0.1.0 && git push --tags`).
  The ISO is attached to the GitHub release for that tag.

The job runs in an `archlinux:latest` container with `--privileged`, which
`mkarchiso` needs. Private repositories spend Actions minutes from the
account's quota; public ones build for free.
