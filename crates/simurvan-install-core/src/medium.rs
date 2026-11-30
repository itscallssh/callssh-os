//! The boot medium proves itself before any disk is touched (ADR 0025,
//! decision 1).
//!
//! `iso/build.sh` writes [`MANIFEST`] on the medium: the SHA-256 of every
//! file of the ISO 9660 tree but its own two, in `sha256sum`'s format, and
//! [`SIGNATURE`], a detached signature of it by the key whose public half
//! the live system carries at [`KEYRING`]. On the live system
//! `simurvan-installer --medium-check` (the `simurvan-medium-check`
//! service) checks the signature with `gpgv`, then streams every file
//! against the manifest, and keeps the [`Verdict`] in [`STATE`] for the
//! session. The installer's *Install* step waits for a good verdict; a bad
//! one names the file, and nothing is written to any disk.
//!
//! Where the medium is: archiso leaves it mounted at [`BOOTMNT`], except
//! when it copied the root image to RAM (`copytoram`, the default on a USB
//! stick with enough memory) and unmounted it. Then the medium is found the
//! way archiso found it (`archisosearchuuid`, `archisolabel` or
//! `archisodevice` on the kernel command line), mounted read-only for the
//! check and unmounted after it; the root image is checked as the copy in
//! RAM, which is what the live system and the install read.
//!
//! `simurvan.medium_check=off` on the kernel command line turns the check
//! off (a developer booting a modified ISO); the verdict then says so, and
//! the release ISO never sets it.

use sha2::{Digest, Sha256};
use simurvan_system::{Exec, Machine};
use std::io::Read as _;
use std::path::{Path, PathBuf};

/// The verdict of this session, `key=value` lines ([`Verdict::render`]).
pub const STATE: &str = "/run/simurvan/medium";
/// The public key the manifest must be signed by, as `gpgv` reads it
/// (binary, from `gpg --export`). Inside the live root image, which the
/// manifest itself covers.
pub const KEYRING: &str = "/usr/local/share/simurvan/medium/key.gpg";
/// The manifest, relative to the medium's root.
pub const MANIFEST: &str = "simurvan/medium.sha256";
/// Its detached signature, relative to the medium's root.
pub const SIGNATURE: &str = "simurvan/medium.sha256.sig";
/// On the installed system: the verdict it was installed with.
pub const INSTALLED_RECORD: &str = "/var/log/simurvan/medium.txt";
/// On the kernel command line: no check (developers only).
pub const OFF: &str = "simurvan.medium_check=off";
/// The live root image every manifest must cover: the install reads it.
pub const ROOT_IMAGE: &str = "arch/x86_64/airootfs.sfs";
/// Where archiso mounts the medium (unmounted again after `copytoram`).
pub const BOOTMNT: &str = "/run/archiso/bootmnt";
/// archiso's copy of the root image in RAM (`copytoram`).
pub const RAM_COPY: &str = "/run/archiso/copytoram";
/// Where the check mounts the medium itself when archiso did not leave it.
pub const OWN_MOUNT: &str = "/run/simurvan/medium-mnt";

const BUF: usize = 1 << 20;

/// One file of the medium: its SHA-256 and its path from the medium's root.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub sha256: [u8; 32],
    pub path: String,
}

/// What the medium must hold, from [`MANIFEST`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub entries: Vec<Entry>,
}

impl Manifest {
    /// `sha256sum` lines: 64 lowercase hex digits, two spaces, a relative
    /// path. Refused: anything else (escaped names, binary mode, absolute
    /// paths, `.` or `..` components, a path twice), and a manifest that
    /// does not cover [`ROOT_IMAGE`].
    ///
    /// # Errors
    ///
    /// Names the first line that is not acceptable.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut entries: Vec<Entry> = Vec::new();
        for (n, line) in text.lines().enumerate() {
            let at = |why: &str| format!("manifest line {}: {why}", n + 1);
            let (hex, path) = line
                .split_once("  ")
                .ok_or_else(|| at("not `<sha256>  <path>`"))?;
            let sha256 = parse_hex(hex).ok_or_else(|| at("not a SHA-256"))?;
            if !path_ok(path) {
                return Err(at("not a plain relative path"));
            }
            if entries.iter().any(|e| e.path == path) {
                return Err(at("a path named twice"));
            }
            entries.push(Entry {
                sha256,
                path: path.to_owned(),
            });
        }
        if !entries.iter().any(|e| e.path == ROOT_IMAGE) {
            return Err(format!("the manifest does not cover {ROOT_IMAGE}"));
        }
        Ok(Self { entries })
    }
}

fn parse_hex(s: &str) -> Option<[u8; 32]> {
    if s.len() != 64 || !s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(s.get(2 * i..2 * i + 2)?, 16).ok()?;
    }
    Some(out)
}

fn path_ok(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('/')
        && !p.starts_with('*')
        && !p.contains('\\')
        && !p.chars().any(char::is_control)
        && p.split('/').all(|c| !matches!(c, "" | "." | ".."))
}

fn hex(b: &[u8]) -> String {
    use std::fmt::Write as _;
    b.iter()
        .fold(String::with_capacity(b.len() * 2), |mut s, x| {
            let _ = write!(s, "{x:02x}");
            s
        })
}

/// Where the check stands, as the installer shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Verdict {
    /// Reading the medium: `done` of `total` bytes.
    Checking { done: u64, total: u64 },
    /// Every file as built, the manifest signed by `key` (fingerprint).
    Good { key: String, files: usize },
    /// A file differs, is missing or cannot be read, or the manifest's
    /// signature does not verify: `file` names what, `detail` why.
    Bad { file: String, detail: String },
    /// `simurvan.medium_check=off` was on the kernel command line.
    Off,
    /// The check could not run (no medium found, no manifest): `detail`.
    Unavailable { detail: String },
}

impl Verdict {
    /// Whether the install may begin.
    pub fn allows_install(&self) -> bool {
        matches!(self, Self::Good { .. } | Self::Off)
    }

    /// Whether the check is over (the verdict will not change).
    pub fn is_final(&self) -> bool {
        !matches!(self, Self::Checking { .. })
    }

    /// The verdict in a few words, for the interface and the logs.
    pub fn summary(&self) -> String {
        match self {
            Self::Checking { done, total } => {
                format!("checking the install medium: {}%", percent(*done, *total))
            }
            Self::Good { key, files } => format!(
                "the install medium is as built: {files} files, signed by {}",
                short_key(key)
            ),
            Self::Bad { file, detail } => format!(
                "the install medium is damaged: {file} {detail}. Write the ISO to the stick again"
            ),
            Self::Off => format!("the install medium was not checked ({OFF})"),
            Self::Unavailable { detail } => format!(
                "the install medium could not be checked: {detail}. Restart from the stick; if this stays, write the ISO to it again"
            ),
        }
    }

    /// `key=value` lines, [`STATE`]'s format.
    pub fn render(&self) -> String {
        match self {
            Self::Checking { done, total } => {
                format!("state=checking\ndone={done}\ntotal={total}\n")
            }
            Self::Good { key, files } => format!("state=good\nkey={key}\nfiles={files}\n"),
            Self::Bad { file, detail } => {
                format!(
                    "state=bad\nfile={}\ndetail={}\n",
                    one_line(file),
                    one_line(detail)
                )
            }
            Self::Off => "state=off\n".into(),
            Self::Unavailable { detail } => {
                format!("state=unavailable\ndetail={}\n", one_line(detail))
            }
        }
    }

    /// Read back what [`Verdict::render`] wrote.
    pub fn parse(text: &str) -> Option<Self> {
        let get = |k: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(k)?.strip_prefix('='))
                .map(str::to_owned)
        };
        let num = |k: &str| get(k)?.parse::<u64>().ok();
        Some(match get("state")?.as_str() {
            "checking" => Self::Checking {
                done: num("done")?,
                total: num("total")?,
            },
            "good" => Self::Good {
                key: get("key")?,
                files: usize::try_from(num("files")?).ok()?,
            },
            "bad" => Self::Bad {
                file: get("file")?,
                detail: get("detail")?,
            },
            "off" => Self::Off,
            "unavailable" => Self::Unavailable {
                detail: get("detail")?,
            },
            _ => return None,
        })
    }
}

fn one_line(s: &str) -> String {
    s.replace(['\n', '\r'], " ")
}

fn percent(done: u64, total: u64) -> u64 {
    if total == 0 {
        0
    } else {
        (u128::from(done.min(total)) * 100 / u128::from(total))
            .try_into()
            .unwrap_or(100)
    }
}

fn short_key(fpr: &str) -> &str {
    fpr.get(fpr.len().saturating_sub(16)..).unwrap_or(fpr)
}

/// The verdict of this session; [`Verdict::Checking`] at 0 while the
/// service has not written one yet.
pub fn current<E: Exec>(m: &Machine<E>) -> Verdict {
    std::fs::read_to_string(m.path(STATE))
        .ok()
        .and_then(|t| Verdict::parse(&t))
        .unwrap_or(Verdict::Checking { done: 0, total: 0 })
}

/// How long the installer waits for the service's first word before it
/// says the check is not running.
pub const START_GRACE: std::time::Duration = std::time::Duration::from_secs(60);

/// [`current`], for a reader that started waiting at `since`: once
/// [`START_GRACE`] has passed with no verdict written at all, the check is
/// not running, and that is [`Verdict::Unavailable`] (never a silent wait).
pub fn observed<E: Exec>(m: &Machine<E>, since: std::time::Instant) -> Verdict {
    if !m.path(STATE).exists() && since.elapsed() >= START_GRACE {
        return Verdict::Unavailable {
            detail: "the check did not start (systemctl status simurvan-medium-check)".into(),
        };
    }
    current(m)
}

/// Write the verdict so a reader never sees half of it.
///
/// # Errors
///
/// Fails when [`STATE`] cannot be written.
pub fn publish<E: Exec>(m: &Machine<E>, v: &Verdict) -> Result<(), String> {
    let path = m.path(STATE);
    let dir = path.parent().unwrap_or(Path::new("/"));
    std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let tmp = dir.join(".medium.tmp");
    std::fs::write(&tmp, v.render()).map_err(|e| format!("{}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, &path).map_err(|e| format!("{}: {e}", path.display()))
}

/// The medium's device, from the kernel command line, as archiso found it:
/// `archisodevice`, else `archisosearchuuid` (`/dev/disk/by-uuid`), else
/// `archisolabel` (`/dev/disk/by-label`). The link is resolved, so this is
/// the block device itself (`/dev/sda`, `/dev/sr0`).
pub fn device<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    let cmdline = std::fs::read_to_string(m.path("/proc/cmdline")).ok()?;
    let arg = |k: &str| {
        cmdline
            .split_whitespace()
            .find_map(|w| w.strip_prefix(k)?.strip_prefix('='))
            .filter(|v| !v.is_empty())
    };
    let link = if let Some(d) = arg("archisodevice") {
        resolve_spec(d)?
    } else if let Some(u) = arg("archisosearchuuid") {
        by("uuid", u)?
    } else {
        by("label", arg("archisolabel")?)?
    };
    let target = std::fs::canonicalize(m.path(&link)).ok()?;
    // Back to a path on the machine (tests run under a root directory).
    let root = std::fs::canonicalize(&m.root).ok()?;
    let on_machine = target.strip_prefix(&root).ok()?;
    Some(Path::new("/").join(on_machine))
}

/// `UUID=x`, `LABEL=x` or a device path, as archiso's `resolve_device`
/// reads them.
fn resolve_spec(spec: &str) -> Option<String> {
    if let Some(u) = spec.strip_prefix("UUID=") {
        by("uuid", u)
    } else if let Some(l) = spec.strip_prefix("LABEL=") {
        by("label", l)
    } else {
        spec.starts_with("/dev/").then(|| spec.to_owned())
    }
}

/// A `/dev/disk/by-*` link; a name that would leave that directory is no
/// name.
fn by(kind: &str, name: &str) -> Option<String> {
    (!name.is_empty() && !name.contains('/') && name != "." && name != "..")
        .then(|| format!("/dev/disk/by-{kind}/{name}"))
}

/// The medium, mounted for the check: archiso's mount when it is there,
/// else our own read-only one, unmounted on drop.
struct Mounted<'a, E: Exec> {
    m: &'a Machine<E>,
    root: PathBuf,
    own: bool,
}

impl<E: Exec> Drop for Mounted<'_, E> {
    fn drop(&mut self) {
        if self.own {
            let _ = self.m.exec.output("umount", &[OWN_MOUNT]);
            let _ = std::fs::remove_dir(self.m.path(OWN_MOUNT));
        }
    }
}

fn mount<E: Exec>(m: &Machine<E>) -> Result<Mounted<'_, E>, String> {
    let at = m.path(BOOTMNT);
    if at.join(MANIFEST).is_file() {
        return Ok(Mounted {
            m,
            root: at,
            own: false,
        });
    }
    let dev = device(m).ok_or("the kernel command line names no install medium that is present")?;
    let dev = dev.to_string_lossy();
    std::fs::create_dir_all(m.path(OWN_MOUNT)).map_err(|e| format!("{OWN_MOUNT}: {e}"))?;
    m.exec
        .output("mount", &["-o", "ro", "-t", "iso9660", &dev, OWN_MOUNT])
        .map_err(|e| format!("cannot mount {dev}: {e}"))?;
    Ok(Mounted {
        m,
        root: m.path(OWN_MOUNT),
        own: true,
    })
}

/// Check the medium; `progress` gets each [`Verdict::Checking`] step
/// (about every 64 MiB) and the final verdict is returned.
pub fn check<E: Exec>(m: &Machine<E>, progress: &mut dyn FnMut(&Verdict)) -> Verdict {
    let cmdline = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    if cmdline.split_whitespace().any(|w| w == OFF) {
        return Verdict::Off;
    }
    let medium = match mount(m) {
        Ok(x) => x,
        Err(detail) => return Verdict::Unavailable { detail },
    };
    check_at(m, &medium.root, &m.path(KEYRING), progress)
}

/// [`check`] against a medium already at `root`, its manifest signed by
/// the key in `keyring` (also what `iso/build.sh` runs on the ISO it
/// built, read back).
pub fn check_at<E: Exec>(
    m: &Machine<E>,
    root: &Path,
    keyring: &Path,
    progress: &mut dyn FnMut(&Verdict),
) -> Verdict {
    let (manifest, sig) = (root.join(MANIFEST), root.join(SIGNATURE));
    let text = match std::fs::read_to_string(&manifest) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Verdict::Unavailable {
                detail: format!("the medium has no {MANIFEST} (not a Simurvan ISO?)"),
            };
        }
        Err(e) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail: format!("cannot be read ({e})"),
            };
        }
    };
    let key = match verify_signature(m, keyring, &manifest, &sig) {
        Ok(k) => k,
        Err(detail) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail,
            };
        }
    };
    let list = match Manifest::parse(&text) {
        Ok(l) => l,
        Err(detail) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail,
            };
        }
    };
    let ram = m.path(RAM_COPY);
    let files: Vec<(PathBuf, &Entry)> = list
        .entries
        .iter()
        .map(|e| (source(root, &ram, &e.path), e))
        .collect();
    let mut total = 0u64;
    for (p, e) in &files {
        match std::fs::metadata(p) {
            Ok(md) if md.is_file() => total += md.len(),
            Ok(_) => return bad(e, "is not a file"),
            Err(_) => return bad(e, "is missing"),
        }
    }
    let mut done = 0u64;
    let mut reported = 0u64;
    progress(&Verdict::Checking { done, total });
    let mut buf = vec![0u8; BUF];
    for (p, e) in &files {
        let mut f = match std::fs::File::open(p) {
            Ok(f) => f,
            Err(err) => return bad(e, &format!("cannot be read ({err})")),
        };
        let mut h = Sha256::new();
        loop {
            match f.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => {
                    h.update(&buf[..n]);
                    done += n as u64;
                    if done - reported >= 64 << 20 {
                        reported = done;
                        progress(&Verdict::Checking { done, total });
                    }
                }
                Err(err) if err.kind() == std::io::ErrorKind::Interrupted => {}
                Err(err) => return bad(e, &format!("cannot be read ({err})")),
            }
        }
        if h.finalize().as_slice() != e.sha256 {
            return bad(e, "is not as built (its SHA-256 differs)");
        }
    }
    Verdict::Good {
        key,
        files: files.len(),
    }
}

fn bad(e: &Entry, detail: &str) -> Verdict {
    Verdict::Bad {
        file: e.path.clone(),
        detail: detail.into(),
    }
}

/// Where a manifest entry is read from: the root image from archiso's copy
/// in RAM when there is one (what the live system runs on), every other
/// file from the medium.
fn source(root: &Path, ram: &Path, rel: &str) -> PathBuf {
    if rel == ROOT_IMAGE {
        let copy = ram.join("airootfs.sfs");
        if copy.is_file() {
            return copy;
        }
    }
    root.join(rel)
}

/// `gpgv` against [`KEYRING`] alone: the fingerprint of the key that made
/// a valid signature, or why there is none.
fn verify_signature<E: Exec>(
    m: &Machine<E>,
    keyring: &Path,
    data: &Path,
    sig: &Path,
) -> Result<String, String> {
    if !keyring.is_file() {
        return Err(format!(
            "cannot be checked: no key at {}",
            keyring.display()
        ));
    }
    if !sig.is_file() {
        return Err(format!("has no signature ({SIGNATURE} is missing)"));
    }
    let out = m
        .exec
        .output(
            "gpgv",
            &[
                "--status-fd",
                "1",
                "--keyring",
                &keyring.to_string_lossy(),
                &sig.to_string_lossy(),
                &data.to_string_lossy(),
            ],
        )
        .map_err(|_| "is not signed by Simurvan's key (gpgv refused its signature)".to_owned())?;
    // VALIDSIG <signing key> ... <primary key>: the primary key names the
    // key (a release key may sign with a subkey); older gpgv omit it.
    out.lines()
        .find_map(|l| l.strip_prefix("[GNUPG:] VALIDSIG "))
        .and_then(|rest| {
            let f: Vec<&str> = rest.split_whitespace().collect();
            f.get(9).or_else(|| f.first()).copied()
        })
        .filter(|f| f.len() >= 40 && f.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(str::to_ascii_uppercase)
        .ok_or_else(|| "is not signed by Simurvan's key (no valid signature)".to_owned())
}

/// The manifest of the tree at `root`: every regular file but the manifest
/// and its signature, sorted, in [`Manifest::parse`]'s format.
///
/// # Errors
///
/// Fails on a file that cannot be read, a symlink or special file (an ISO
/// 9660 tree has none), or a name the manifest cannot carry.
pub fn write_manifest(root: &Path) -> Result<String, String> {
    let mut paths = Vec::new();
    walk(root, root, &mut paths)?;
    paths.sort();
    let mut out = String::new();
    let mut buf = vec![0u8; BUF];
    for rel in paths {
        if rel == MANIFEST || rel == SIGNATURE {
            continue;
        }
        if !path_ok(&rel) {
            return Err(format!("{rel}: a name the manifest cannot carry"));
        }
        let p = root.join(&rel);
        let mut f = std::fs::File::open(&p).map_err(|e| format!("{}: {e}", p.display()))?;
        let mut h = Sha256::new();
        loop {
            let n = f
                .read(&mut buf)
                .map_err(|e| format!("{}: {e}", p.display()))?;
            if n == 0 {
                break;
            }
            h.update(&buf[..n]);
        }
        out.push_str(&hex(&h.finalize()));
        out.push_str("  ");
        out.push_str(&rel);
        out.push('\n');
    }
    Manifest::parse(&out)?;
    Ok(out)
}

fn walk(root: &Path, dir: &Path, out: &mut Vec<String>) -> Result<(), String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for ent in rd {
        let ent = ent.map_err(|e| format!("{}: {e}", dir.display()))?;
        let p = ent.path();
        let ty = ent
            .file_type()
            .map_err(|e| format!("{}: {e}", p.display()))?;
        if ty.is_dir() {
            walk(root, &p, out)?;
        } else if ty.is_file() {
            let rel = p
                .strip_prefix(root)
                .map_err(|e| e.to_string())?
                .to_str()
                .ok_or_else(|| format!("{}: not UTF-8", p.display()))?
                .to_owned();
            out.push(rel);
        } else {
            return Err(format!("{}: not a file or a directory", p.display()));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    const FPR: &str = "0123456789ABCDEF0123456789ABCDEF01234567";

    fn write(root: &Path, rel: &str, data: &[u8]) {
        let p = root.join(rel.trim_start_matches('/'));
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d).ok();
        }
        std::fs::write(p, data).ok();
    }

    /// A machine whose medium is mounted at archiso's place, with a
    /// manifest of its files and a key; `gpgv` answers from `script`.
    fn machine(script: Script) -> Option<(tempfile::TempDir, Machine<Script>)> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        let med = r.join(BOOTMNT.trim_start_matches('/'));
        write(&med, ROOT_IMAGE, &vec![7u8; 3 * BUF + 5]);
        write(&med, "arch/boot/x86_64/vmlinuz-linux", b"kernel");
        write(&med, "EFI/BOOT/BOOTx64.EFI", b"loader");
        let man = write_manifest(&med).ok()?;
        write(&med, MANIFEST, man.as_bytes());
        write(&med, SIGNATURE, b"sig");
        write(r, KEYRING, b"key");
        write(
            r,
            "proc/cmdline",
            b"archisobasedir=arch archisosearchuuid=2026-11-30-00-00-00-00 quiet\n",
        );
        let m = Machine {
            root: r.to_path_buf(),
            exec: script,
        };
        Some((t, m))
    }

    fn good_sig() -> Script {
        Script::default().ok(
            "gpgv --status-fd 1 --keyring",
            &format!("[GNUPG:] NEWSIG\n[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {FPR} 2026-11-30 0 4 0 1 10 00 {FPR}\n"),
        )
    }

    fn run(m: &Machine<Script>) -> (Verdict, Vec<Verdict>) {
        let mut seen = Vec::new();
        let v = check(m, &mut |p| seen.push(p.clone()));
        (v, seen)
    }

    #[test]
    fn a_medium_as_built_is_good() {
        let Some((_t, m)) = machine(good_sig()) else {
            return;
        };
        let (v, steps) = run(&m);
        assert_eq!(
            v,
            Verdict::Good {
                key: FPR.into(),
                files: 3
            }
        );
        assert!(v.allows_install());
        assert_eq!(
            steps.first(),
            Some(&Verdict::Checking {
                done: 0,
                total: 3 * BUF as u64 + 5 + 6 + 6
            })
        );
        let med = m.path(BOOTMNT);
        assert_eq!(
            m.exec.seen(),
            vec![format!(
                "gpgv --status-fd 1 --keyring {} {} {}",
                m.path(KEYRING).display(),
                med.join(SIGNATURE).display(),
                med.join(MANIFEST).display()
            )]
        );
    }

    #[test]
    fn one_changed_byte_is_bad_and_names_the_file() {
        let Some((_t, m)) = machine(good_sig()) else {
            return;
        };
        let p = m.path(BOOTMNT).join(ROOT_IMAGE);
        let mut data = std::fs::read(&p).unwrap_or_default();
        if let Some(b) = data.get_mut(2 * BUF + 1) {
            *b ^= 1;
        }
        std::fs::write(&p, data).ok();
        let (v, _) = run(&m);
        assert_eq!(
            v,
            Verdict::Bad {
                file: ROOT_IMAGE.into(),
                detail: "is not as built (its SHA-256 differs)".into()
            }
        );
        assert!(!v.allows_install());
        assert!(v.summary().contains("Write the ISO to the stick again"));
    }

    #[test]
    fn a_missing_file_is_bad_before_anything_is_read() {
        let Some((_t, m)) = machine(good_sig()) else {
            return;
        };
        std::fs::remove_file(m.path(BOOTMNT).join("EFI/BOOT/BOOTx64.EFI")).ok();
        let (v, steps) = run(&m);
        assert_eq!(
            v,
            Verdict::Bad {
                file: "EFI/BOOT/BOOTx64.EFI".into(),
                detail: "is missing".into()
            }
        );
        assert!(steps.is_empty(), "{steps:?}");
    }

    #[test]
    fn a_signature_gpgv_refuses_is_bad_and_nothing_is_hashed() {
        let s = Script::default().fail("gpgv", "BAD signature");
        let Some((_t, m)) = machine(s) else { return };
        let (v, steps) = run(&m);
        assert!(
            matches!(&v, Verdict::Bad { file, .. } if file == MANIFEST),
            "{v:?}"
        );
        assert!(steps.is_empty(), "{steps:?}");
    }

    #[test]
    fn a_subkeys_signature_names_the_primary_key() {
        let sub = "FEDCBA9876543210FEDCBA9876543210FEDCBA98";
        let s = Script::default().ok(
            "gpgv",
            &format!("[GNUPG:] VALIDSIG {sub} 2026-11-30 1 0 4 0 22 10 00 {FPR}\n"),
        );
        let Some((_t, m)) = machine(s) else { return };
        assert!(matches!(run(&m).0, Verdict::Good { key, .. } if key == FPR));
    }

    #[test]
    fn gpgv_without_a_valid_signature_line_is_bad() {
        let s = Script::default().ok("gpgv", "[GNUPG:] NEWSIG\n[GNUPG:] ERRSIG X\n");
        let Some((_t, m)) = machine(s) else { return };
        assert!(matches!(run(&m).0, Verdict::Bad { .. }));
    }

    #[test]
    fn no_signature_or_no_key_is_bad_without_running_gpgv() {
        let Some((_t, m)) = machine(Script::default()) else {
            return;
        };
        std::fs::remove_file(m.path(BOOTMNT).join(SIGNATURE)).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
        let Some((_t, m)) = machine(Script::default()) else {
            return;
        };
        std::fs::remove_file(m.path(KEYRING)).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_tampered_manifest_line_is_refused() {
        let Some((_t, m)) = machine(good_sig()) else {
            return;
        };
        let p = m.path(BOOTMNT).join(MANIFEST);
        let t = std::fs::read_to_string(&p).unwrap_or_default();
        std::fs::write(&p, t.replace("EFI/BOOT", "../BOOT")).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
    }

    #[test]
    fn the_root_image_is_checked_as_the_copy_in_ram() {
        let Some((_t, m)) = machine(good_sig()) else {
            return;
        };
        // archiso copied the image to RAM and unmounted the medium; the
        // check mounts it again, read-only, from the command line's UUID.
        let med = m.path(BOOTMNT);
        let own = m.path(OWN_MOUNT);
        std::fs::create_dir_all(own.parent().unwrap_or(&own)).ok();
        std::fs::rename(&med, &own).ok();
        write(
            &m.root,
            &format!("{RAM_COPY}/airootfs.sfs"),
            &vec![7u8; 3 * BUF + 5],
        );
        std::fs::remove_file(own.join(ROOT_IMAGE)).ok();
        write(&m.root, "dev/sdb", b"");
        std::fs::create_dir_all(m.path("/dev/disk/by-uuid")).ok();
        #[cfg(unix)]
        std::os::unix::fs::symlink(
            "../../sdb",
            m.path("/dev/disk/by-uuid/2026-11-30-00-00-00-00"),
        )
        .ok();
        let s = Script::default()
            .ok(
                "mount -o ro -t iso9660 /dev/sdb /run/simurvan/medium-mnt",
                "",
            )
            .ok(
                "gpgv --status-fd 1 --keyring",
                &format!("[GNUPG:] VALIDSIG {FPR} x\n"),
            )
            .ok("umount /run/simurvan/medium-mnt", "");
        let m = Machine {
            root: m.root.clone(),
            exec: s,
        };
        let (v, _) = run(&m);
        assert!(matches!(v, Verdict::Good { files: 3, .. }), "{v:?}");
        assert!(
            m.exec
                .seen()
                .last()
                .is_some_and(|c| c.starts_with("umount")),
            "{:?}",
            m.exec.seen()
        );
        // The copy in RAM is what counts: damage there is found.
        write(&m.root, &format!("{RAM_COPY}/airootfs.sfs"), b"short");
        let s = Script::default()
            .ok("mount", "")
            .ok("gpgv", &format!("[GNUPG:] VALIDSIG {FPR} x\n"))
            .ok("umount", "");
        let m = Machine {
            root: m.root.clone(),
            exec: s,
        };
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == ROOT_IMAGE));
    }

    #[test]
    fn no_medium_found_is_unavailable_and_blocks_the_install() {
        let Some((_t, m)) = machine(Script::default()) else {
            return;
        };
        std::fs::remove_dir_all(m.path(BOOTMNT)).ok();
        let (v, _) = run(&m);
        assert!(matches!(v, Verdict::Unavailable { .. }), "{v:?}");
        assert!(!v.allows_install());
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn off_on_the_command_line_skips_the_check() {
        let Some((_t, m)) = machine(Script::default()) else {
            return;
        };
        write(
            &m.root,
            "proc/cmdline",
            b"archisobasedir=arch simurvan.medium_check=off\n",
        );
        let (v, _) = run(&m);
        assert_eq!(v, Verdict::Off);
        assert!(v.allows_install());
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn device_follows_archisos_parameters() {
        let Some(t) = tempfile::tempdir().ok() else {
            return;
        };
        let r = t.path();
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default(),
        };
        write(r, "dev/sr0", b"");
        write(r, "dev/sda", b"");
        std::fs::create_dir_all(r.join("dev/disk/by-uuid")).ok();
        std::fs::create_dir_all(r.join("dev/disk/by-label")).ok();
        std::os::unix::fs::symlink("../../sr0", r.join("dev/disk/by-uuid/U1")).ok();
        std::os::unix::fs::symlink("../../sda", r.join("dev/disk/by-label/SIMURVAN_202611")).ok();
        for (cmd, want) in [
            (
                "archisosearchuuid=U1 archisolabel=SIMURVAN_202611",
                Some("/dev/sr0"),
            ),
            ("archisolabel=SIMURVAN_202611", Some("/dev/sda")),
            ("archisodevice=UUID=U1", Some("/dev/sr0")),
            ("archisodevice=/dev/sda", Some("/dev/sda")),
            ("archisosearchuuid=../../sda", None),
            ("archisosearchuuid=gone", None),
            ("quiet", None),
        ] {
            write(r, "proc/cmdline", cmd.as_bytes());
            assert_eq!(device(&m), want.map(PathBuf::from), "{cmd}");
        }
    }

    #[test]
    fn manifests_are_strict() {
        let h = "a".repeat(64);
        let ok = format!("{h}  {ROOT_IMAGE}\n{h}  EFI/BOOT/BOOTx64.EFI\n");
        assert_eq!(Manifest::parse(&ok).map(|m| m.entries.len()), Ok(2));
        for bad in [
            format!("{h}  EFI/x\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  {ROOT_IMAGE}\n"),
            format!("{h} {ROOT_IMAGE}\n"),
            format!("{h}  *{ROOT_IMAGE}\n"),
            format!("\\{h}  {ROOT_IMAGE}\n"),
            format!("{}  {ROOT_IMAGE}\n", "A".repeat(64)),
            format!("{}  {ROOT_IMAGE}\n", "a".repeat(63)),
            format!("{h}  {ROOT_IMAGE}\n{h}  /etc/passwd\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  a/../b\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  a//b\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  ./a\n"),
        ] {
            assert!(Manifest::parse(&bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_manifest_leaves_out_itself_and_matches_sha256sum() {
        let Some(t) = tempfile::tempdir().ok() else {
            return;
        };
        let r = t.path();
        write(r, ROOT_IMAGE, b"abc");
        write(r, MANIFEST, b"old");
        write(r, SIGNATURE, b"old");
        let man = write_manifest(r).unwrap_or_default();
        // sha256("abc"), as sha256sum prints it.
        assert_eq!(
            man,
            format!(
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  {ROOT_IMAGE}\n"
            )
        );
    }

    #[test]
    fn the_verdict_survives_its_file() {
        for v in [
            Verdict::Checking { done: 5, total: 10 },
            Verdict::Good {
                key: FPR.into(),
                files: 9,
            },
            Verdict::Bad {
                file: ROOT_IMAGE.into(),
                detail: "cannot be read (EIO)".into(),
            },
            Verdict::Off,
            Verdict::Unavailable {
                detail: "no medium".into(),
            },
        ] {
            assert_eq!(Verdict::parse(&v.render()), Some(v.clone()));
        }
        assert_eq!(Verdict::parse("state=maybe\n"), None);
        assert_eq!(Verdict::parse("state=checking\ndone=1\n"), None);
        assert_eq!(
            Verdict::parse(
                &Verdict::Bad {
                    file: "a\nstate=good".into(),
                    detail: "x".into()
                }
                .render()
            )
            .map(|v| v.allows_install()),
            Some(false)
        );
        assert_eq!(percent(1, 3), 33);
        assert_eq!(percent(0, 0), 0);
    }

    #[test]
    fn a_check_that_never_starts_is_unavailable_after_the_grace() {
        let Some(t) = tempfile::tempdir().ok() else {
            return;
        };
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
        };
        let now = std::time::Instant::now();
        assert_eq!(observed(&m, now), Verdict::Checking { done: 0, total: 0 });
        if let Some(then) = now.checked_sub(START_GRACE) {
            assert!(matches!(observed(&m, then), Verdict::Unavailable { .. }));
            assert_eq!(publish(&m, &Verdict::Off), Ok(()));
            assert_eq!(observed(&m, then), Verdict::Off);
        }
    }

    #[test]
    fn publish_then_current() {
        let Some(t) = tempfile::tempdir().ok() else {
            return;
        };
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
        };
        assert_eq!(current(&m), Verdict::Checking { done: 0, total: 0 });
        let v = Verdict::Good {
            key: FPR.into(),
            files: 1,
        };
        assert_eq!(publish(&m, &v), Ok(()));
        assert_eq!(current(&m), v);
        assert!(!m.path("/run/simurvan/.medium.tmp").exists());
    }
}
