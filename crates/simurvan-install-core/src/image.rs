//! The system image on the ISO (ADR 0027 decision 3): the new system is
//! unpacked, not downloaded.
//!
//! `iso/build.sh` installs the base system once, at build time, from the
//! same snapshot of Arch, and puts it on the medium under [`DIR`]:
//!
//! * [`ROOT_TAR`]: the root without `/boot` and without the files the live
//!   system already holds byte for byte (zstd, tar with xattrs and ACLs);
//! * [`BOOT_TAR`]: `/boot` (the kernel and microcode), unpacked onto the
//!   ESP without owners or modes, which FAT has not;
//! * [`SHARED`]: the files left out of [`ROOT_TAR`] because the live root
//!   has them (most of `linux-firmware` and the kernel's modules): one
//!   [`Shared`] line each, copied from the live system and checked against
//!   its SHA-256 as it is copied.
//!
//! Measured on the 2026/11/29 snapshot: the whole root is 1.22 GiB as a
//! zstd stream, which would take the ISO over GitHub's 2 GiB limit for one
//! release file; 1.37 GiB of its 2.36 GiB are files the live root has, and
//! the rest packs to about 290 MiB.
//!
//! All three are files of the medium, so the signed manifest covers them
//! (ADR 0025); [`open`] checks them against it again just before the
//! install, since the medium was checked when the ISO started.

use crate::medium::{self, Manifest};
use sha2::{Digest, Sha256};
use simurvan_system::{Exec, Machine};
use std::io::{Read, Write};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

/// Where the image is on the medium.
pub const DIR: &str = "simurvan/image";
pub const ROOT_TAR: &str = "root.tar.zst";
pub const BOOT_TAR: &str = "boot.tar.zst";
pub const SHARED: &str = "shared.list";
/// zstd's long-distance window the image is written with (`--long=27`):
/// the reader must name it too.
pub const ZSTD_LONG: &str = "--long=27";
/// Files under this size are left in [`ROOT_TAR`]: a shared line costs
/// more than it saves.
pub const SHARE_MIN: u64 = 16 * 1024;

/// A file of the new system copied from the live root.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shared {
    pub sha256: [u8; 32],
    pub mode: u32,
    pub uid: u32,
    pub gid: u32,
    pub size: u64,
    /// Relative to `/`, no leading slash.
    pub path: String,
}

fn hex(b: &[u8]) -> String {
    use std::fmt::Write as _;
    b.iter().fold(String::with_capacity(64), |mut s, x| {
        let _ = write!(s, "{x:02x}");
        s
    })
}

fn unhex(s: &str) -> Option<[u8; 32]> {
    if s.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(s.get(2 * i..2 * i + 2)?, 16).ok()?;
    }
    Some(out)
}

/// A path the list may carry: relative, plain components, no newline.
fn path_ok(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('/')
        && !p.contains('\n')
        && p.split('/').all(|c| !c.is_empty() && c != "." && c != "..")
}

impl Shared {
    /// `<sha256> <mode octal> <uid> <gid> <size> <path>`.
    #[must_use]
    pub fn render(&self) -> String {
        format!(
            "{} {:o} {} {} {} {}\n",
            hex(&self.sha256),
            self.mode,
            self.uid,
            self.gid,
            self.size,
            self.path
        )
    }

    /// The lines of [`SHARED`].
    ///
    /// # Errors
    ///
    /// Names the first line that is not one.
    pub fn parse_list(text: &str) -> Result<Vec<Self>, String> {
        text.lines()
            .enumerate()
            .filter(|(_, l)| !l.is_empty())
            .map(|(n, l)| {
                let bad = || format!("{SHARED} line {}: not a shared file", n + 1);
                let mut f = l.splitn(6, ' ');
                let mut next = || f.next().ok_or_else(bad);
                let sha256 = unhex(next()?).ok_or_else(bad)?;
                let mode = u32::from_str_radix(next()?, 8).map_err(|_| bad())?;
                let uid = next()?.parse().map_err(|_| bad())?;
                let gid = next()?.parse().map_err(|_| bad())?;
                let size = next()?.parse().map_err(|_| bad())?;
                let path = next()?.to_owned();
                if !path_ok(&path) || mode & !0o7777 != 0 {
                    return Err(bad());
                }
                Ok(Self {
                    sha256,
                    mode,
                    uid,
                    gid,
                    size,
                    path,
                })
            })
            .collect()
    }
}

fn sha256_of(p: &Path, buf: &mut [u8]) -> std::io::Result<[u8; 32]> {
    let mut f = std::fs::File::open(p)?;
    let mut h = Sha256::new();
    loop {
        match f.read(buf) {
            Ok(0) => break,
            Ok(n) => h.update(&buf[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(h.finalize().into())
}

/// Whether `p` carries extended attributes (capabilities, ACLs), which a
/// plain copy would lose: such a file stays in [`ROOT_TAR`].
fn has_xattrs(p: &Path) -> bool {
    let mut buf = [0u8; 1];
    // Ok(0): none. Err(ERANGE): some (the list does not fit one byte).
    // Any other error: treat as having some, so the file stays in the tar.
    !matches!(rustix::fs::llistxattr(p, &mut buf), Ok(0))
}

/// The files of `target` (the new system, built) that `live` (the live
/// root) holds byte for byte at the same path: regular, one link, no
/// extended attributes, at least [`SHARE_MIN`] bytes. Build time only.
///
/// # Errors
///
/// A directory or file that cannot be read.
pub fn dedup(target: &Path, live: &Path) -> Result<Vec<Shared>, String> {
    let mut out = Vec::new();
    let mut buf = vec![0u8; 1 << 20];
    let mut stack = vec![target.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let rd = std::fs::read_dir(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        for ent in rd {
            let ent = ent.map_err(|e| format!("{}: {e}", dir.display()))?;
            let p = ent.path();
            let md = std::fs::symlink_metadata(&p).map_err(|e| format!("{}: {e}", p.display()))?;
            if md.is_dir() {
                stack.push(p);
                continue;
            }
            if !md.is_file() || md.nlink() != 1 || md.len() < SHARE_MIN {
                continue;
            }
            let Some(rel) = p
                .strip_prefix(target)
                .ok()
                .and_then(Path::to_str)
                .map(str::to_owned)
            else {
                continue;
            };
            if !path_ok(&rel) || rel.starts_with("boot/") || has_xattrs(&p) {
                continue;
            }
            let l = live.join(&rel);
            match std::fs::symlink_metadata(&l) {
                Ok(lm) if lm.is_file() && lm.len() == md.len() => {}
                _ => continue,
            }
            let a = sha256_of(&p, &mut buf).map_err(|e| format!("{}: {e}", p.display()))?;
            let b = sha256_of(&l, &mut buf).map_err(|e| format!("{}: {e}", l.display()))?;
            if a != b {
                continue;
            }
            out.push(Shared {
                sha256: a,
                mode: md.mode() & 0o7777,
                uid: md.uid(),
                gid: md.gid(),
                size: md.len(),
                path: rel,
            });
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(out)
}

/// GNU tar's `-X` list for [`dedup`]'s files (with `--anchored
/// --no-wildcards`, members named `./path`).
#[must_use]
pub fn excludes(list: &[Shared]) -> String {
    list.iter().fold(String::new(), |mut out, s| {
        out.push_str("./");
        out.push_str(&s.path);
        out.push('\n');
        out
    })
}

/// The image on the medium, checked against the signed manifest.
pub struct Found<'a, E: Exec> {
    medium: medium::Mounted<'a, E>,
    pub shared: Vec<Shared>,
}

impl<E: Exec> std::fmt::Debug for Found<'_, E> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Found")
            .field("dir", &self.dir())
            .field("shared", &self.shared.len())
            .finish_non_exhaustive()
    }
}

impl<E: Exec> Found<'_, E> {
    /// The medium's root, as seen from the live system (its driver cache,
    /// ADR 0045, is read from there while the image holds it mounted).
    #[must_use]
    pub fn medium_root(&self) -> &Path {
        self.medium.root()
    }

    /// The image's directory, as seen from the live system.
    #[must_use]
    pub fn dir(&self) -> PathBuf {
        self.medium.root().join(DIR)
    }

    /// The live system's root image (ADR 0025): archiso's copy in RAM when
    /// there is one, else the medium's. The shared files are read from a
    /// mount of their own of it (ADR 0039).
    #[must_use]
    pub fn root_image(&self, m: &Machine<E>) -> PathBuf {
        medium::source(
            self.medium.root(),
            &m.path(medium::RAM_COPY),
            medium::ROOT_IMAGE,
        )
    }
}

/// Whether this medium carries an image at all (no check yet).
pub fn present<E: Exec>(m: &Machine<E>) -> bool {
    medium::mount(m).is_ok_and(|md| md.root().join(DIR).join(ROOT_TAR).is_file())
}

/// The image, its three files checked against the medium's manifest, whose
/// signature is checked again. `Ok(None)`: this medium has no image (an
/// ISO built without one, or a medium no longer there).
///
/// # Errors
///
/// An image that is there but not as built: never installed from.
pub fn open<E: Exec>(m: &Machine<E>) -> Result<Option<Found<'_, E>>, String> {
    let Ok(md) = medium::mount(m) else {
        return Ok(None);
    };
    let root = md.root().to_path_buf();
    if !root.join(DIR).join(ROOT_TAR).is_file() {
        return Ok(None);
    }
    let manifest = root.join(medium::MANIFEST);
    medium::verify_signature(
        m,
        &m.path(medium::KEYRING),
        &manifest,
        &root.join(medium::SIGNATURE),
    )
    .map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let text =
        std::fs::read_to_string(&manifest).map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let list = Manifest::parse(&text)?;
    let mut buf = vec![0u8; 1 << 20];
    for name in [ROOT_TAR, BOOT_TAR, SHARED] {
        let rel = format!("{DIR}/{name}");
        let want = list
            .entries
            .iter()
            .find(|e| e.path == rel)
            .ok_or_else(|| format!("{rel} is not in the medium's manifest"))?;
        let got = sha256_of(&root.join(&rel), &mut buf).map_err(|e| format!("{rel}: {e}"))?;
        if got != want.sha256 {
            return Err(format!("{rel} is not as built (its SHA-256 differs)"));
        }
    }
    let shared = Shared::parse_list(
        &std::fs::read_to_string(root.join(DIR).join(SHARED))
            .map_err(|e| format!("{SHARED}: {e}"))?,
    )?;
    Ok(Some(Found { medium: md, shared }))
}

/// Copy the [`Shared`] files from the live root `live` into the new system
/// at `target`, each checked against its SHA-256 as it is written, then
/// given its owner, mode and the live file's time. Returns the bytes
/// copied.
///
/// Several files at once (ADR 0039): reading the live root (a compressed
/// squashfs), hashing and the new file system's compression each take a
/// processor, so [`COPY_WORKERS`] threads share the list. `each` is called
/// on this thread, once per file, as files finish (in no fixed order). No file is synced here:
/// the install syncs the whole file system once before it marks the
/// system installed (steps, step 12), so a power cut before that leaves
/// an unmarked install, never a marked one with a file missing.
///
/// # Errors
///
/// A file missing from the live root, not as built, or not writable: the
/// install stops (the half-written file is removed, and no further file is
/// started).
pub fn copy_shared(
    live: &Path,
    target: &Path,
    list: &[Shared],
    each: &mut dyn FnMut(&Shared),
) -> Result<u64, String> {
    copy_shared_until(
        live,
        target,
        list,
        each,
        &std::sync::atomic::AtomicBool::new(false),
    )
}

/// [`copy_shared`], stopping early (with an error) once `cancel` is set:
/// the install's other half failed while this one ran beside it.
///
/// # Errors
///
/// As [`copy_shared`], or "stopped" after `cancel`.
pub fn copy_shared_until(
    live: &Path,
    target: &Path,
    list: &[Shared],
    each: &mut dyn FnMut(&Shared),
    cancel: &std::sync::atomic::AtomicBool,
) -> Result<u64, String> {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    let next = AtomicUsize::new(0);
    let stop = AtomicBool::new(false);
    let workers = std::thread::available_parallelism()
        .map_or(1, std::num::NonZeroUsize::get)
        .clamp(1, COPY_WORKERS);
    let (tx, rx) = std::sync::mpsc::channel::<(usize, Result<(), String>)>();
    std::thread::scope(|scope| {
        for _ in 0..workers {
            let tx = tx.clone();
            let (next, stop) = (&next, &stop);
            scope.spawn(move || {
                let mut buf = vec![0u8; 1 << 20];
                loop {
                    if stop.load(Ordering::Relaxed) || cancel.load(Ordering::Relaxed) {
                        break;
                    }
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    let Some(s) = list.get(i) else { break };
                    let to = target.join(&s.path);
                    let r = copy_one(&live.join(&s.path), &to, s, &mut buf);
                    if r.is_err() {
                        stop.store(true, Ordering::Relaxed);
                        let _ = std::fs::remove_file(&to);
                    }
                    if tx.send((i, r)).is_err() {
                        break;
                    }
                }
            });
        }
        drop(tx);
        let mut total = 0u64;
        let mut first_err: Option<(usize, String)> = None;
        for (i, r) in rx {
            match r {
                Ok(()) => {
                    each(&list[i]);
                    total += list[i].size;
                }
                Err(e) => {
                    // The first in the list's order, whichever thread saw it
                    // first: the same message for the same broken medium.
                    if first_err.as_ref().is_none_or(|(j, _)| i < *j) {
                        first_err = Some((i, e));
                    }
                }
            }
        }
        match first_err {
            Some((i, e)) => Err(format!("/{}: {e}", list[i].path)),
            None if cancel.load(Ordering::Relaxed) => Err("stopped".into()),
            None => Ok(total),
        }
    })
}

/// How many files [`copy_shared`] copies at once, at most (fewer on a
/// machine with fewer processors).
pub const COPY_WORKERS: usize = 4;

fn copy_one(from: &Path, to: &Path, s: &Shared, buf: &mut [u8]) -> Result<(), String> {
    let mut src = std::fs::File::open(from).map_err(|e| format!("the live system's copy: {e}"))?;
    let smd = src.metadata().map_err(|e| e.to_string())?;
    if let Some(d) = to.parent() {
        std::fs::create_dir_all(d).map_err(|e| format!("{}: {e}", d.display()))?;
    }
    let mut dst = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(to)
        .map_err(|e| e.to_string())?;
    let mut h = Sha256::new();
    let mut n = 0u64;
    loop {
        match src.read(buf) {
            Ok(0) => break,
            Ok(k) => {
                h.update(&buf[..k]);
                dst.write_all(&buf[..k]).map_err(|e| e.to_string())?;
                n += k as u64;
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.to_string()),
        }
    }
    let sum: [u8; 32] = h.finalize().into();
    if n != s.size || sum != s.sha256 {
        return Err("the live system's copy is not the one the image was built against".into());
    }
    std::os::unix::fs::fchown(&dst, Some(s.uid), Some(s.gid)).map_err(|e| e.to_string())?;
    dst.set_permissions(std::fs::Permissions::from_mode(s.mode))
        .map_err(|e| e.to_string())?;
    if let Ok(t) = smd.modified() {
        let _ = dst.set_modified(t);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    fn put(root: &Path, rel: &str, data: &[u8]) {
        let p = root.join(rel);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(p, data).is_ok());
    }

    fn big(fill: u8) -> Vec<u8> {
        vec![fill; usize::try_from(SHARE_MIN).unwrap_or(16384) + 1]
    }

    #[test]
    fn dedup_shares_only_identical_big_plain_files() {
        let Ok(t) = tempfile::tempdir() else { return };
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        put(&tg, "usr/lib/firmware/a.bin", &big(1));
        put(&lv, "usr/lib/firmware/a.bin", &big(1));
        put(&tg, "usr/lib/firmware/changed.bin", &big(2));
        put(&lv, "usr/lib/firmware/changed.bin", &big(3));
        put(&tg, "usr/lib/small", b"x");
        put(&lv, "usr/lib/small", b"x");
        put(&tg, "usr/lib/only-here", &big(4));
        put(&tg, "boot/vmlinuz-linux", &big(5));
        put(&lv, "boot/vmlinuz-linux", &big(5));
        let l = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(
            l.iter().map(|s| s.path.as_str()).collect::<Vec<_>>(),
            vec!["usr/lib/firmware/a.bin"]
        );
        assert_eq!(excludes(&l), "./usr/lib/firmware/a.bin\n");
    }

    #[test]
    fn the_list_round_trips_and_refuses_bad_lines() {
        let s = Shared {
            sha256: [7; 32],
            mode: 0o644,
            uid: 0,
            gid: 0,
            size: 20000,
            path: "usr/lib/a b".into(),
        };
        assert_eq!(Shared::parse_list(&s.render()), Ok(vec![s]));
        for bad in [
            "zz 644 0 0 1 usr/x",
            &format!("{} 644 0 0 1 /usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 usr/../x", "0".repeat(64)),
            &format!("{} 99999 0 0 1 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 usr/x", "0".repeat(64)),
        ] {
            assert!(Shared::parse_list(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn copy_checks_every_file_and_keeps_mode() {
        let Ok(t) = tempfile::tempdir() else { return };
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        put(&tg, "usr/lib/firmware/a.bin", &big(1));
        put(&lv, "usr/lib/firmware/a.bin", &big(1));
        assert!(
            std::fs::set_permissions(
                tg.join("usr/lib/firmware/a.bin"),
                std::fs::Permissions::from_mode(0o640)
            )
            .is_ok()
        );
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(list.len(), 1);
        let new = t.path().join("new");
        assert_eq!(
            copy_shared(&lv, &new, &list, &mut |_| {}),
            Ok(big(1).len() as u64)
        );
        let md = std::fs::metadata(new.join("usr/lib/firmware/a.bin"));
        assert!(md.is_ok_and(|m| m.mode() & 0o7777 == 0o640));
        // A live file that changed since the build: refused, nothing left.
        put(&lv, "usr/lib/firmware/a.bin", &big(9));
        let other = t.path().join("other");
        let r = copy_shared(&lv, &other, &list, &mut |_| {});
        assert!(
            r.as_ref().is_err_and(|e| e.contains("not the one")),
            "{r:?}"
        );
        assert!(!other.join("usr/lib/firmware/a.bin").exists());
        // A missing one too.
        assert!(std::fs::remove_file(lv.join("usr/lib/firmware/a.bin")).is_ok());
        assert!(copy_shared(&lv, &t.path().join("third"), &list, &mut |_| {}).is_err());
    }

    /// The medium with an image whose manifest says `sums` for its files.
    #[test]
    fn many_files_are_copied_at_once_each_said_once_and_a_bad_one_stops_the_rest() {
        // ADR 0039: several threads copy; every file arrives checked, `each`
        // hears of each one once, and one changed file stops the copy with
        // its name, its half-written copy removed.
        let Ok(t) = tempfile::tempdir() else { return };
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        for i in 0..64u8 {
            let rel = format!("usr/lib/d{}/f{i}.bin", i % 5);
            put(&tg, &rel, &big(i));
            put(&lv, &rel, &big(i));
        }
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(list.len(), 64);
        let new = t.path().join("new");
        let mut heard = Vec::new();
        let r = copy_shared(&lv, &new, &list, &mut |s| heard.push(s.path.clone()));
        assert_eq!(r, Ok(64 * big(0).len() as u64));
        heard.sort();
        let mut want: Vec<String> = list.iter().map(|s| s.path.clone()).collect();
        want.sort();
        assert_eq!(heard, want);
        for s in &list {
            assert_eq!(
                std::fs::read(new.join(&s.path)).ok(),
                std::fs::read(lv.join(&s.path)).ok()
            );
        }
        put(&lv, "usr/lib/d0/f10.bin", &big(99));
        let other = t.path().join("other");
        let r = copy_shared(&lv, &other, &list, &mut |_| {});
        assert!(
            r.as_ref()
                .is_err_and(|e| e.starts_with("/usr/lib/d0/f10.bin: ") && e.contains("not the one")),
            "{r:?}"
        );
        assert!(!other.join("usr/lib/d0/f10.bin").exists());
    }

    fn medium_with_image(t: &Path, tamper: bool) {
        let mnt = t.join("run/archiso/bootmnt");
        put(&mnt, "simurvan/image/root.tar.zst", b"root");
        put(&mnt, "simurvan/image/boot.tar.zst", b"boot");
        let line = Shared {
            sha256: [1; 32],
            mode: 0o644,
            uid: 0,
            gid: 0,
            size: 20000,
            path: "usr/lib/firmware/a.bin".into(),
        }
        .render();
        put(&mnt, "simurvan/image/shared.list", line.as_bytes());
        put(&mnt, "arch/x86_64/airootfs.sfs", b"sfs");
        let manifest = medium::write_manifest(&mnt).unwrap_or_default();
        if tamper {
            put(&mnt, "simurvan/image/root.tar.zst", b"evil");
        }
        put(&mnt, medium::MANIFEST, manifest.as_bytes());
        put(&mnt, medium::SIGNATURE, b"sig");
        put(t, medium::KEYRING.trim_start_matches('/'), b"key");
    }

    const VALID: &str = "[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 2026-12-01 0 4 0 22 8 00 0123456789ABCDEF0123456789ABCDEF01234567\n";

    #[test]
    fn an_image_as_built_is_opened() {
        let Ok(t) = tempfile::tempdir() else { return };
        medium_with_image(t.path(), false);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("gpgv", VALID),
        };
        let f = open(&m);
        assert!(f.as_ref().is_ok_and(|f| {
            f.as_ref()
                .is_some_and(|f| f.shared.len() == 1 && f.dir().ends_with("simurvan/image"))
        }));
    }

    #[test]
    fn a_changed_image_or_a_bad_signature_is_refused() {
        let Ok(t) = tempfile::tempdir() else { return };
        medium_with_image(t.path(), true);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("gpgv", VALID),
        };
        let r = open(&m);
        assert!(
            r.as_ref()
                .is_err_and(|e| e.contains("root.tar.zst is not as built")),
            "{r:?}"
        );
        let Ok(t) = tempfile::tempdir() else { return };
        medium_with_image(t.path(), false);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().fail("gpgv", "BAD signature"),
        };
        assert!(open(&m).is_err());
    }

    #[test]
    fn no_image_is_no_image() {
        let Ok(t) = tempfile::tempdir() else { return };
        put(t.path(), "run/archiso/bootmnt/simurvan/medium.sha256", b"");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
        };
        assert!(matches!(open(&m), Ok(None)));
        assert!(!present(&m));
    }
}
