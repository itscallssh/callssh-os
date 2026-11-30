//! Limine, the boot loader (ADR 0021): the one place that knows its files.
//!
//! Everything about booting goes through here: the installer, `simurvan
//! update`, recovery, rollback and doctor call these functions and never
//! write the EFI partition or the boot variables themselves.
//!
//! Layout on the EFI partition (mounted at `/boot`, FAT):
//!
//! * `/EFI/simurvan/BOOTX64.EFI` (with a firmware boot entry) and the
//!   removable copy `/EFI/BOOT/BOOTX64.EFI`; neither directory holds a
//!   config, so both find the single [`CONFIG`].
//! * [`CONFIG`]: a static config ([`standard`]) listing, in this order,
//!   [`ENTRY_CURRENT`], [`ENTRY_PREVIOUS_A`], [`ENTRY_PREVIOUS_B`] and
//!   [`ENTRY_FALLBACK`]. It never sets `default_entry` or
//!   `remember_last_entry`, so the `LoaderEntryDefault` EFI variable
//!   decides what boots ([`EfiVars`]); the probe in tests/limine/probe.sh
//!   checks that on real firmware.
//! * Two slots, [`SLOT_A`] and [`SLOT_B`], each a copy of a kernel, its
//!   microcode and its initramfs, with a manifest written last
//!   ([`fill_slot`], [`slot_ok`]).

use crate::{Error, Exec, Machine, io_err};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// The EFI partition.
pub const ESP: &str = "/boot";
/// The single config, relative to the EFI partition.
pub const CONFIG: &str = "limine/limine.conf";
/// The config before the last change.
pub const CONFIG_PREV: &str = "limine/limine.conf.prev";
/// Fallback slots, relative to the EFI partition.
pub const SLOT_A: &str = "simurvan/slot-a";
pub const SLOT_B: &str = "simurvan/slot-b";
/// Entry titles. They double as the identifiers written to the Boot Loader
/// Interface variables (Limine accepts an entry's path), so they stay plain
/// ASCII without `/`, `\`, `#` or spaces.
pub const ENTRY_CURRENT: &str = "simurvan";
pub const ENTRY_PREVIOUS_A: &str = "simurvan-previous-a";
pub const ENTRY_PREVIOUS_B: &str = "simurvan-previous-b";
pub const ENTRY_FALLBACK: &str = "simurvan-fallback-initramfs";
/// The current kernel with [`TRIAL_ARGS`]: what a new kernel's first boot
/// starts, once (`LoaderEntryOneShot`).
pub const ENTRY_TRIAL: &str = "simurvan-trial";
/// Present while a slot is the default for an update; holds its entry.
pub const ARMED: &str = "simurvan/armed";
/// Present while a new kernel waits for its trial boot to be confirmed.
pub const TRIAL: &str = "simurvan/trial";
/// Present while a new Limine binary waits for a boot through it before it
/// replaces the removable copy too.
pub const LIMINE_PENDING: &str = "simurvan/limine-pending";
/// The package's binary, and the two copies on the EFI partition.
pub const LIMINE_SHIPPED: &str = "/usr/share/limine/BOOTX64.EFI";
pub const LIMINE_PRIMARY: &str = "EFI/simurvan/BOOTX64.EFI";
pub const LIMINE_REMOVABLE: &str = "EFI/BOOT/BOOTX64.EFI";
/// Left by a trial that did not reach the boot check: the machine runs the
/// previous kernel; doctor and `simurvan status` report it.
pub const TRIAL_FAILED: &str = "simurvan/trial-failed";
/// Added to the command line of a kernel's first, trial boot (ADR 0021
/// decision 6): a panic or a failed initramfs reboots instead of waiting.
pub const TRIAL_ARGS: &str = "panic=10 rd.shell=0 rd.emergency=reboot";
/// The slot manifest, written after the files.
const MANIFEST: &str = "manifest";

/// The Boot Loader Interface's vendor GUID (systemd's, which Limine uses).
pub const LOADER_GUID: &str = "4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
/// Where the kernel exposes EFI variables.
pub const EFIVARS: &str = "/sys/firmware/efi/efivars";

/// One menu entry (Linux protocol only: all Simurvan boots).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub title: String,
    /// The kernel, a path on the EFI partition (`vmlinuz-linux`).
    pub kernel: String,
    /// Microcode then initramfs, paths on the EFI partition.
    pub modules: Vec<String>,
    pub cmdline: String,
}

/// The config Simurvan writes: two global options and the entries.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    /// Seconds before the default boots; 0 boots at once without a menu.
    pub timeout: u32,
    pub entries: Vec<Entry>,
}

/// What the files of a kernel are called, on the EFI partition or in a slot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KernelFiles {
    pub kernel: String,
    pub ucode: Option<String>,
    pub initramfs: String,
    pub fallback_initramfs: Option<String>,
}

impl KernelFiles {
    /// Arch's `linux` package with mkinitcpio's default preset.
    pub fn arch_linux(ucode: Option<&str>) -> Self {
        Self {
            kernel: "vmlinuz-linux".into(),
            ucode: ucode.map(str::to_owned),
            initramfs: "initramfs-linux.img".into(),
            fallback_initramfs: Some("initramfs-linux-fallback.img".into()),
        }
    }
    fn modules(&self, dir: &str, initramfs: &str) -> Vec<String> {
        let at = |n: &str| {
            if dir.is_empty() {
                n.to_owned()
            } else {
                format!("{dir}/{n}")
            }
        };
        self.ucode
            .iter()
            .map(|u| at(u))
            .chain(std::iter::once(at(initramfs)))
            .collect()
    }
    /// Every file, in slot order (kernel, microcode, initramfs).
    pub(crate) fn all(&self) -> Vec<&str> {
        let mut v = vec![self.kernel.as_str()];
        v.extend(self.ucode.as_deref());
        v.push(&self.initramfs);
        v
    }
}

/// The config of ADR 0021: the current kernel, the two slots, the current
/// kernel with its fallback initramfs.
pub fn standard(files: &KernelFiles, cmdline: &str) -> Config {
    let slot = |title: &str, dir: &str| Entry {
        title: title.into(),
        kernel: format!("{dir}/{}", files.kernel),
        modules: files.modules(dir, &files.initramfs),
        cmdline: cmdline.into(),
    };
    let mut entries = vec![
        Entry {
            title: ENTRY_CURRENT.into(),
            kernel: files.kernel.clone(),
            modules: files.modules("", &files.initramfs),
            cmdline: cmdline.into(),
        },
        slot(ENTRY_PREVIOUS_A, SLOT_A),
        slot(ENTRY_PREVIOUS_B, SLOT_B),
    ];
    entries.push(Entry {
        title: ENTRY_TRIAL.into(),
        kernel: files.kernel.clone(),
        modules: files.modules("", &files.initramfs),
        cmdline: format!("{cmdline} {TRIAL_ARGS}"),
    });
    if let Some(fb) = &files.fallback_initramfs {
        entries.push(Entry {
            title: ENTRY_FALLBACK.into(),
            kernel: files.kernel.clone(),
            modules: files.modules("", fb),
            cmdline: cmdline.into(),
        });
    }
    Config {
        timeout: 0,
        entries,
    }
}

impl Config {
    /// The text Limine reads.
    pub fn render(&self) -> String {
        let mut s = String::from(
            "# Written by simurvan (ADR 0021). Edits are replaced: change the\n# kernel command line in /etc/simurvan/cmdline and run `simurvan boot config`.\n",
        );
        let _ = writeln!(s, "timeout: {}", self.timeout);
        for e in &self.entries {
            let _ = write!(
                s,
                "\n/{}\n    protocol: linux\n    path: boot():/{}\n",
                e.title, e.kernel
            );
            for m in &e.modules {
                let _ = writeln!(s, "    module_path: boot():/{m}");
            }
            let _ = writeln!(s, "    cmdline: {}", e.cmdline);
        }
        s
    }

    /// Read a config, accepting exactly what [`Config::render`] writes plus
    /// comments and blank lines; anything else is an error naming the line,
    /// so a config edited by hand is never silently rewritten.
    ///
    /// # Errors
    ///
    /// Fails on an option or entry Simurvan does not write.
    pub fn parse(text: &str) -> Result<Self, Error> {
        let bad = |n: usize, why: &str| Error::Invalid(format!("{CONFIG} line {}: {why}", n + 1));
        let mut timeout = None;
        let mut entries: Vec<Entry> = Vec::new();
        let mut proto: Vec<bool> = Vec::new();
        for (n, raw) in text.lines().enumerate() {
            let line = raw.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(title) = line.strip_prefix('/') {
                if title.starts_with('/') {
                    return Err(bad(n, "sub-entries are not used by simurvan"));
                }
                entries.push(Entry {
                    title: title.trim().to_owned(),
                    kernel: String::new(),
                    modules: Vec::new(),
                    cmdline: String::new(),
                });
                proto.push(false);
                continue;
            }
            let (key, value) = line
                .split_once(':')
                .map(|(k, v)| (k.trim().to_ascii_lowercase(), v.trim()))
                .ok_or_else(|| bad(n, "not `option: value`"))?;
            let Some(e) = entries.last_mut() else {
                match key.as_str() {
                    "timeout" => {
                        timeout = Some(
                            value
                                .parse::<u32>()
                                .map_err(|_| bad(n, "timeout is not a whole number of seconds"))?,
                        );
                    }
                    "default_entry" | "remember_last_entry" => {
                        return Err(bad(
                            n,
                            "must not be set: LoaderEntryDefault decides (ADR 0021)",
                        ));
                    }
                    other => {
                        return Err(bad(
                            n,
                            &format!("global option `{other}` is not one simurvan writes"),
                        ));
                    }
                }
                continue;
            };
            let path = |v: &str| {
                v.strip_prefix("boot():/")
                    .map(str::to_owned)
                    .filter(|p| !p.is_empty() && !p.contains('#') && !p.starts_with('/'))
                    .ok_or_else(|| {
                        bad(
                            n,
                            "paths are `boot():/<file>` on the EFI partition, without a hash",
                        )
                    })
            };
            match key.as_str() {
                "protocol" if value == "linux" => {
                    if let Some(p) = proto.last_mut() {
                        *p = true;
                    }
                }
                "protocol" => return Err(bad(n, "only `protocol: linux` is used")),
                "path" | "kernel_path" => e.kernel = path(value)?,
                "module_path" => e.modules.push(path(value)?),
                "cmdline" | "kernel_cmdline" => value.clone_into(&mut e.cmdline),
                other => {
                    return Err(bad(
                        n,
                        &format!("entry option `{other}` is not one simurvan writes"),
                    ));
                }
            }
        }
        let timeout = timeout.ok_or_else(|| Error::Invalid(format!("{CONFIG}: no timeout")))?;
        for (e, p) in entries.iter().zip(&proto) {
            if !p || e.kernel.is_empty() {
                return Err(Error::Invalid(format!(
                    "{CONFIG}: entry `{}` has no `protocol: linux` or no kernel",
                    e.title
                )));
            }
        }
        Ok(Self { timeout, entries })
    }

    /// Problems that would stop a boot, checked against the files on the
    /// EFI partition `esp`: a title that is not a valid identifier or not
    /// unique, an entry missing, a file missing or empty, no entries.
    pub fn problems(&self, esp: &Path) -> Vec<String> {
        let mut out = Vec::new();
        if self.entries.is_empty() {
            out.push("no entries".to_owned());
        }
        let mut seen = std::collections::BTreeSet::new();
        for e in &self.entries {
            if e.title.is_empty()
                || !e
                    .title
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.' || c == '_')
            {
                out.push(format!(
                    "entry title `{}` is not a plain identifier",
                    e.title
                ));
            }
            if !seen.insert(e.title.as_str()) {
                out.push(format!("entry `{}` appears twice", e.title));
            }
            if e.cmdline.contains('\n') {
                out.push(format!(
                    "entry `{}`: command line has a line break",
                    e.title
                ));
            }
            for f in std::iter::once(&e.kernel).chain(&e.modules) {
                match std::fs::metadata(esp.join(f)) {
                    Ok(md) if md.is_file() && md.len() > 0 => {}
                    Ok(_) => out.push(format!("entry `{}`: {f} is empty or not a file", e.title)),
                    Err(_) => out.push(format!("entry `{}`: {f} is missing", e.title)),
                }
            }
        }
        out
    }

    pub fn entry(&self, title: &str) -> Option<&Entry> {
        self.entries.iter().find(|e| e.title == title)
    }
}

/// Read and parse the machine's config.
///
/// # Errors
///
/// Fails when it is missing or not one simurvan wrote.
pub fn read_config<E: Exec>(m: &Machine<E>) -> Result<Config, Error> {
    let p = m.path(ESP).join(CONFIG);
    let text = std::fs::read_to_string(&p).map_err(io_err(&p))?;
    Config::parse(&text)
}

/// Write `config` as the machine's config, after checking it: it must parse
/// back to itself and name only files that exist and are not empty. The
/// current config is kept as [`CONFIG_PREV`] first.
///
/// FAT has no atomic replace (ADR 0010): the new text is written beside,
/// synced, and renamed over, then synced again under its name. This runs
/// at install, at migration and when the command line changes; never during
/// an update.
///
/// # Errors
///
/// Fails, leaving the current config in place, when the config does not
/// check out or a write fails.
pub fn write_config<E: Exec>(m: &Machine<E>, config: &Config) -> Result<(), Error> {
    let esp = m.path(ESP);
    let text = config.render();
    if Config::parse(&text)? != *config {
        return Err(Error::Invalid(
            "the config does not read back as written".into(),
        ));
    }
    let problems = config.problems(&esp);
    if !problems.is_empty() {
        return Err(Error::Invalid(format!(
            "refusing to write {CONFIG}: {}",
            problems.join("; ")
        )));
    }
    let path = esp.join(CONFIG);
    if path.exists() {
        let prev = esp.join(CONFIG_PREV);
        crate::fail_point("limine.config:prev")?;
        let tmp = crate::boot::stage(&path, &prev)?;
        std::fs::rename(&tmp, &prev).map_err(io_err(&prev))?;
        crate::settle_rename(&prev).map_err(io_err(&prev))?;
    }
    crate::fail_point("limine.config:write")?;
    crate::write_atomic(&path, text.as_bytes())?;
    // Read it back from the disk: what Limine will see.
    let back = std::fs::read_to_string(&path).map_err(io_err(&path))?;
    if back != text {
        return Err(Error::Invalid(format!(
            "{CONFIG} reads back different from what was written"
        )));
    }
    Ok(())
}

/// The Boot Loader Interface variables, read and written in efivarfs.
#[derive(Debug, Clone)]
pub struct EfiVars {
    pub dir: PathBuf,
}

/// Non-volatile, boot service and runtime access.
const ATTRS: [u8; 4] = [7, 0, 0, 0];

impl EfiVars {
    pub fn of<E: Exec>(m: &Machine<E>) -> Self {
        Self {
            dir: m.path(EFIVARS),
        }
    }
    fn file(&self, name: &str) -> PathBuf {
        self.dir.join(format!("{name}-{LOADER_GUID}"))
    }
    /// A string variable (UTF-16LE, NUL terminated), or `None` when unset.
    pub fn get(&self, name: &str) -> Option<String> {
        let bytes = std::fs::read(self.file(name)).ok()?;
        let data = bytes.get(4..)?;
        let units: Vec<u16> = data
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .take_while(|&u| u != 0)
            .collect();
        String::from_utf16(&units).ok()
    }
    /// Set a string variable. efivarfs takes the attributes and the value in
    /// one write, and an existing variable is immutable until `chattr -i`.
    ///
    /// # Errors
    ///
    /// Fails when the variable cannot be written or reads back different.
    pub fn set<E: Exec>(&self, exec: &E, name: &str, value: &str) -> Result<(), Error> {
        let f = self.file(name);
        let mut bytes = ATTRS.to_vec();
        for u in value.encode_utf16().chain(std::iter::once(0)) {
            bytes.extend_from_slice(&u.to_le_bytes());
        }
        if f.exists() {
            exec.output("chattr", &["-i", &f.to_string_lossy()])?;
        }
        crate::fail_point(&format!("efivar:{name}"))?;
        std::fs::write(&f, &bytes).map_err(io_err(&f))?;
        if self.get(name).as_deref() != Some(value) {
            return Err(Error::Invalid(format!(
                "EFI variable {name} reads back different from `{value}`"
            )));
        }
        Ok(())
    }
    /// Remove a variable; an unset one is fine.
    ///
    /// # Errors
    ///
    /// Fails when it exists and cannot be removed.
    pub fn remove<E: Exec>(&self, exec: &E, name: &str) -> Result<(), Error> {
        let f = self.file(name);
        if !f.exists() {
            return Ok(());
        }
        exec.output("chattr", &["-i", &f.to_string_lossy()])?;
        crate::fail_point(&format!("efivar-rm:{name}"))?;
        std::fs::remove_file(&f).map_err(io_err(&f))
    }
}

/// FNV-1a over a file: slot manifests name files by content (integrity,
/// not security: everything on the EFI partition is checked by the
/// firmware's own limits, and Secure Boot is out of scope, ADR 0021).
fn content_hash(p: &Path) -> Result<String, Error> {
    use std::io::Read;
    let mut f = std::fs::File::open(p).map_err(io_err(p))?;
    let mut buf = vec![0u8; 1 << 20];
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    loop {
        let n = f.read(&mut buf).map_err(io_err(p))?;
        if n == 0 {
            return Ok(format!("{h:016x}"));
        }
        for &b in &buf[..n] {
            h ^= u64::from(b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    }
}

/// Fill `slot` (on the EFI partition `esp`) with the files `from` names,
/// read from `src`. Files go in under new names and are renamed into place,
/// each synced; the manifest (name, size, hash per file) is written last,
/// so a slot cut off half way has no valid manifest and [`slot_ok`] says so.
/// The slot must not be the one `LoaderEntryDefault` names: callers pick the
/// other ([`spare_slot`]).
///
/// # Errors
///
/// Fails on a missing source file or a failed write; the slot is then
/// incomplete and must not be made the default.
pub fn fill_slot(esp: &Path, slot: &str, src: &Path, from: &KernelFiles) -> Result<(), Error> {
    let dir = esp.join(slot);
    std::fs::create_dir_all(&dir).map_err(io_err(&dir))?;
    let man = dir.join(MANIFEST);
    if man.exists() {
        std::fs::remove_file(&man).map_err(io_err(&man))?;
        crate::boot::sync_dir(&dir)?;
    }
    let mut manifest = String::new();
    for name in from.all() {
        let s = src.join(name);
        let to = dir.join(name);
        let hash = content_hash(&s)?;
        let fresh = to.exists() && content_hash(&to)? == hash;
        if !fresh {
            crate::fail_point(&format!("limine.slot:{name}"))?;
            let tmp = crate::boot::stage(&s, &to)?;
            if let Err(e) = std::fs::rename(&tmp, &to) {
                let _ = std::fs::remove_file(&tmp);
                return Err(io_err(&to)(e));
            }
            crate::settle_rename(&to).map_err(io_err(&to))?;
        }
        let size = std::fs::metadata(&to).map_err(io_err(&to))?.len();
        let _ = writeln!(manifest, "{name} {size} {hash}");
    }
    crate::fail_point("limine.slot:manifest")?;
    crate::write_atomic(&man, manifest.as_bytes())
}

/// Whether `slot` holds a complete, unchanged copy: a manifest, and every
/// file it names with that size and hash.
///
/// # Errors
///
/// Says what is wrong with the slot.
pub fn slot_ok(esp: &Path, slot: &str) -> Result<(), String> {
    let dir = esp.join(slot);
    let text = std::fs::read_to_string(dir.join(MANIFEST))
        .map_err(|_| format!("{slot}: no manifest (never filled, or cut off while filling)"))?;
    let mut n = 0;
    for line in text.lines() {
        let mut w = line.split_whitespace();
        let (Some(name), Some(size), Some(hash)) = (w.next(), w.next(), w.next()) else {
            return Err(format!("{slot}: bad manifest line `{line}`"));
        };
        let p = dir.join(name);
        let md = std::fs::metadata(&p).map_err(|_| format!("{slot}: {name} is missing"))?;
        if md.len().to_string() != size {
            return Err(format!(
                "{slot}: {name} is {} bytes, the manifest says {size}",
                md.len()
            ));
        }
        if content_hash(&p).map_err(|e| e.to_string())? != hash {
            return Err(format!("{slot}: {name} has changed since it was copied"));
        }
        n += 1;
    }
    if n == 0 {
        return Err(format!("{slot}: empty manifest"));
    }
    Ok(())
}

/// The slot and entry that are not the current default: the one to fill
/// before an update.
pub fn spare_slot(vars: &EfiVars) -> (&'static str, &'static str) {
    if vars.get("LoaderEntryDefault").as_deref() == Some(ENTRY_PREVIOUS_A) {
        (SLOT_B, ENTRY_PREVIOUS_B)
    } else {
        (SLOT_A, ENTRY_PREVIOUS_A)
    }
}

/// The EFI partition as the system sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EspState {
    pub source: String,
    pub fstype: String,
    pub avail: u64,
}

/// Check that the EFI partition is mounted at [`ESP`] as FAT, writable, and
/// has `need` bytes free.
///
/// # Errors
///
/// Names what is wrong: not mounted, not FAT, read-only, or too full.
pub fn esp_check<E: Exec>(m: &Machine<E>, need: u64) -> Result<EspState, Error> {
    let out = m
        .exec
        .output(
            "findmnt",
            &["-n", "-o", "SOURCE,FSTYPE,OPTIONS", "--mountpoint", ESP],
        )
        .map_err(|_| Error::Layout(format!("the EFI partition is not mounted at {ESP}")))?;
    let mut w = out.split_whitespace();
    let (Some(source), Some(fstype), Some(opts)) = (w.next(), w.next(), w.next()) else {
        return Err(Error::Layout(format!(
            "the EFI partition is not mounted at {ESP}"
        )));
    };
    if fstype != "vfat" {
        return Err(Error::Layout(format!(
            "{ESP} is {fstype}, not a FAT EFI partition"
        )));
    }
    if opts.split(',').any(|o| o == "ro") {
        return Err(Error::Layout(format!(
            "{ESP} is mounted read-only (a FAT error makes the kernel do that: run fsck.fat on {source})"
        )));
    }
    let df = m.exec.output("df", &["-B1", "--output=avail", ESP])?;
    let avail = df
        .lines()
        .find_map(|l| l.trim().parse::<u64>().ok())
        .ok_or_else(|| Error::Invalid(format!("cannot read free space of {ESP}")))?;
    if avail < need {
        return Err(Error::NoSpace(format!(
            "{ESP} has {} MiB free, {} MiB are needed for a copy of the kernel",
            avail >> 20,
            need.div_ceil(1 << 20)
        )));
    }
    Ok(EspState {
        source: source.to_owned(),
        fstype: fstype.to_owned(),
        avail,
    })
}

/// Bytes a slot copy of `files` (read from `src`) needs, minus what the
/// slot already holds identically.
///
/// # Errors
///
/// Fails when a source file is missing.
pub fn slot_need(esp: &Path, slot: &str, src: &Path, files: &KernelFiles) -> Result<u64, Error> {
    let mut need = 0;
    for name in files.all() {
        let s = src.join(name);
        let len = std::fs::metadata(&s).map_err(io_err(&s))?.len();
        let t = esp.join(slot).join(name);
        if !(t.exists() && crate::boot::same_file(&s, &t)) {
            need += len;
        }
    }
    Ok(need)
}

/// Whether this machine boots through Limine (its config is on the ESP).
pub fn active<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ESP).join(CONFIG).is_file()
}

/// The kernel files the current entry boots, as slot file names.
///
/// # Errors
///
/// Fails when the config has no current entry, or it names files outside
/// the top of the ESP or more than one microcode image.
pub fn current_files(c: &Config) -> Result<KernelFiles, Error> {
    let e = c
        .entry(ENTRY_CURRENT)
        .ok_or_else(|| Error::Invalid(format!("{CONFIG} has no `{ENTRY_CURRENT}` entry")))?;
    let top = |f: &str| {
        if f.contains('/') {
            Err(Error::Invalid(format!(
                "{CONFIG}: `{f}` is not at the top of the EFI partition"
            )))
        } else {
            Ok(f.to_owned())
        }
    };
    let (initramfs, ucode) = match e.modules.as_slice() {
        [i] => (top(i)?, None),
        [u, i] => (top(i)?, Some(top(u)?)),
        _ => {
            return Err(Error::Invalid(format!(
                "{CONFIG}: `{ENTRY_CURRENT}` needs an initramfs and at most one microcode image"
            )));
        }
    };
    let fallback = c
        .entry(ENTRY_FALLBACK)
        .and_then(|f| f.modules.last().cloned());
    Ok(KernelFiles {
        kernel: top(&e.kernel)?,
        ucode,
        initramfs,
        fallback_initramfs: fallback,
    })
}

/// Before an update: copy the running kernel into the slot that is not the
/// default and make that slot the default, so an update cut off half way
/// boots the kernel from before it (ADR 0021 decision 5). Returns `false`
/// when the machine does not boot through Limine.
///
/// # Errors
///
/// Fails, leaving the default as it was, when the ESP is not mounted, not
/// FAT, read-only or too full, or a copy does not verify.
pub fn arm<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !active(m) {
        return Ok(false);
    }
    let esp = m.path(ESP);
    let cfg = read_config(m)?;
    let files = current_files(&cfg)?;
    let vars = EfiVars::of(m);
    let (slot, entry) = spare_slot(&vars);
    let need = slot_need(&esp, slot, &esp, &files)?;
    esp_check(m, need + (16 << 20))?;
    fill_slot(&esp, slot, &esp, &files)?;
    slot_ok(&esp, slot).map_err(Error::Invalid)?;
    if cfg.entry(entry).is_none() {
        return Err(Error::Invalid(format!("{CONFIG} has no `{entry}` entry")));
    }
    vars.set(&m.exec, "LoaderEntryDefault", entry)?;
    // A trial still pending from an earlier update is for the kernel this
    // update is about to replace: the slot just filled holds that kernel,
    // and booting it as a one-shot while pacman rewrites it could start a
    // half-written one. The end of this update decides afresh.
    vars.remove(&m.exec, "LoaderEntryOneShot")?;
    let trial = esp.join(TRIAL);
    if trial.exists() {
        std::fs::remove_file(&trial).map_err(io_err(&trial))?;
    }
    crate::write_atomic(&esp.join(ARMED), format!("{entry}\n").as_bytes())?;
    Ok(true)
}

/// Whether a slot is the default for an update now.
pub fn is_armed<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ESP).join(ARMED).exists()
}

fn slot_of(entry: &str) -> Option<&'static str> {
    match entry {
        ENTRY_PREVIOUS_A => Some(SLOT_A),
        ENTRY_PREVIOUS_B => Some(SLOT_B),
        _ => None,
    }
}

/// After an update, verified or undone. If the kernel the machine will boot
/// is the one in the armed slot (nothing changed, or the undo put it back),
/// the default goes back to the current entry. If it is a new kernel, its
/// first boot is a trial (ADR 0021 decision 6): the slot stays the default,
/// `LoaderEntryOneShot` names [`ENTRY_TRIAL`] for one boot, and
/// [`boot_check`] confirms it once it has booted.
///
/// # Errors
///
/// Fails when a variable or marker cannot be written; the slot (the kernel
/// from before the update) then stays the default, which still boots.
pub fn disarm<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let esp = m.path(ESP);
    let armed = esp.join(ARMED);
    let Ok(entry) = std::fs::read_to_string(&armed) else {
        return Ok(());
    };
    let entry = entry.trim().to_owned();
    let vars = EfiVars::of(m);
    let changed = match (
        slot_of(&entry),
        read_config(m).and_then(|c| current_files(&c)),
    ) {
        (Some(slot), Ok(files)) => files
            .all()
            .iter()
            .any(|f| !crate::boot::same_file(&esp.join(f), &esp.join(slot).join(f))),
        _ => false,
    };
    if changed {
        vars.set(&m.exec, "LoaderEntryOneShot", ENTRY_TRIAL)?;
        crate::write_atomic(&esp.join(TRIAL), format!("{entry}\n").as_bytes())?;
    } else {
        vars.remove(&m.exec, "LoaderEntryDefault")?;
    }
    std::fs::remove_file(&armed).map_err(io_err(&armed))?;
    crate::boot::sync_dir(&esp.join("simurvan"))
}

/// What [`boot_check`] found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Check {
    /// No trial pending.
    Nothing,
    /// The new kernel booted (as the trial): it is the default now.
    Blessed,
    /// A trial was pending but this boot is not it: the new kernel did not
    /// boot. The previous kernel stays the default.
    Failed { booted: String },
}

/// Run once per boot, after the system came up (`simurvan-boot-check`):
/// confirms a new kernel whose trial boot reached this point.
///
/// # Errors
///
/// Fails when a variable or marker cannot be changed.
pub fn boot_check<E: Exec>(m: &Machine<E>) -> Result<Check, Error> {
    let esp = m.path(ESP);
    // This boot got this far: a new Limine it came through is good.
    promote_binary(m)?;
    let trial = esp.join(TRIAL);
    if !trial.exists() {
        return Ok(Check::Nothing);
    }
    let vars = EfiVars::of(m);
    let booted = vars.get("LoaderEntrySelected").unwrap_or_default();
    if booted == ENTRY_TRIAL {
        vars.remove(&m.exec, "LoaderEntryDefault")?;
        vars.remove(&m.exec, "LoaderEntryOneShot")?;
        std::fs::remove_file(&trial).map_err(io_err(&trial))?;
        crate::boot::sync_dir(&esp.join("simurvan"))?;
        return Ok(Check::Blessed);
    }
    let failed = esp.join(TRIAL_FAILED);
    crate::write_atomic(
        &failed,
        format!("booted {booted} instead of {ENTRY_TRIAL}\n").as_bytes(),
    )?;
    std::fs::remove_file(&trial).map_err(io_err(&trial))?;
    crate::boot::sync_dir(&esp.join("simurvan"))?;
    Ok(Check::Failed { booted })
}

/// After the limine package changed: the copy the firmware entry starts gets
/// the new binary (written beside, synced, renamed, checked). The removable
/// copy keeps the previous one, which the firmware still finds when the new
/// one cannot be loaded, until a boot through the new one (see
/// [`promote_binary`]). Returns whether anything changed.
///
/// # Errors
///
/// Fails when the package's binary is missing or a write does not verify;
/// the removable copy is untouched either way.
pub fn update_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !active(m) {
        return Ok(false);
    }
    let esp = m.path(ESP);
    let shipped = m.path(LIMINE_SHIPPED);
    let primary = esp.join(LIMINE_PRIMARY);
    if !shipped.is_file() {
        return Err(Error::Invalid(format!(
            "{LIMINE_SHIPPED} is missing (is the limine package installed?)"
        )));
    }
    if primary.exists() && crate::boot::same_file(&shipped, &primary) {
        return Ok(false);
    }
    let len = std::fs::metadata(&shipped).map_err(io_err(&shipped))?.len();
    esp_check(m, len + (1 << 20))?;
    if let Some(d) = primary.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::fail_point("limine.binary:primary")?;
    let tmp = crate::boot::stage(&shipped, &primary)?;
    if let Err(e) = std::fs::rename(&tmp, &primary) {
        let _ = std::fs::remove_file(&tmp);
        return Err(io_err(&primary)(e));
    }
    crate::settle_rename(&primary).map_err(io_err(&primary))?;
    if !crate::boot::same_file(&shipped, &primary) {
        return Err(Error::Invalid(format!(
            "{LIMINE_PRIMARY} reads back different from {LIMINE_SHIPPED}"
        )));
    }
    crate::write_atomic(
        &esp.join(LIMINE_PENDING),
        b"new Limine at /EFI/simurvan; /EFI/BOOT keeps the previous one\n",
    )?;
    Ok(true)
}

/// The installed limine package's upstream version (`12.11.1` of
/// `12.11.1-1`), from pacman's database.
pub fn installed_limine_version<E: Exec>(m: &Machine<E>) -> Option<String> {
    let dir = m.path("/var/lib/pacman/local");
    let entry = std::fs::read_dir(dir)
        .ok()?
        .filter_map(Result::ok)
        .find(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.strip_prefix("limine-")
                .is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit()))
        })?;
    let desc = std::fs::read_to_string(entry.path().join("desc")).ok()?;
    let mut lines = desc.lines();
    while let Some(l) = lines.next() {
        if l == "%VERSION%" {
            let v = lines.next()?;
            let v = v.rsplit_once('-').map_or(v, |(up, _)| up);
            let v = v.split_once(':').map_or(v, |(_, up)| up);
            return Some(v.to_owned());
        }
    }
    None
}

/// During the boot check: when a new Limine is pending and this boot came
/// through the copy at `/EFI/simurvan` (the loader says so in
/// `LoaderImageIdentifier`, or `LoaderInfo` names the installed version),
/// the removable copy gets it too. Without that
/// evidence nothing changes: the previous binary stays the fallback.
///
/// # Errors
///
/// Fails when a write does not verify.
pub fn promote_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let esp = m.path(ESP);
    let pending = esp.join(LIMINE_PENDING);
    if !pending.exists() {
        return Ok(false);
    }
    let vars = EfiVars::of(m);
    let image = vars
        .get("LoaderImageIdentifier")
        .unwrap_or_default()
        .replace('/', "\\")
        .to_ascii_lowercase();
    // Limine 12.11 sets LoaderInfo ("Limine 12.11.1") but not
    // LoaderImageIdentifier (ISO E2E run 46332926536). The removable copy
    // still holds the previous version, so the installed package's version
    // in LoaderInfo means this boot came through the new binary.
    let via_info = installed_limine_version(m)
        .is_some_and(|v| vars.get("LoaderInfo").as_deref() == Some(format!("Limine {v}").as_str()));
    if !(image.contains("\\efi\\simurvan\\") || via_info) {
        return Ok(false);
    }
    let primary = esp.join(LIMINE_PRIMARY);
    let removable = esp.join(LIMINE_REMOVABLE);
    if let Some(d) = removable.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::fail_point("limine.binary:removable")?;
    let tmp = crate::boot::stage(&primary, &removable)?;
    if let Err(e) = std::fs::rename(&tmp, &removable) {
        let _ = std::fs::remove_file(&tmp);
        return Err(io_err(&removable)(e));
    }
    crate::settle_rename(&removable).map_err(io_err(&removable))?;
    if !crate::boot::same_file(&primary, &removable) {
        return Err(Error::Invalid(format!(
            "{LIMINE_REMOVABLE} reads back different from {LIMINE_PRIMARY}"
        )));
    }
    std::fs::remove_file(&pending).map_err(io_err(&pending))?;
    Ok(true)
}

/// Files every entry of the config names, as `(entry, file)`, for the
/// update's health check.
pub fn entry_files(esp: &Path) -> Vec<(String, String)> {
    let Ok(text) = std::fs::read_to_string(esp.join(CONFIG)) else {
        return Vec::new();
    };
    let Ok(c) = Config::parse(&text) else {
        return vec![(CONFIG.to_owned(), CONFIG.to_owned() + " (does not parse)")];
    };
    c.entries
        .iter()
        .flat_map(|e| {
            std::iter::once(&e.kernel)
                .chain(&e.modules)
                .map(|f| (e.title.clone(), f.clone()))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    fn files() -> KernelFiles {
        KernelFiles::arch_linux(Some("intel-ucode.img"))
    }
    fn esp_with_kernel(t: &Path) -> PathBuf {
        let esp = t.join("boot");
        for (n, body) in [
            ("vmlinuz-linux", "K1"),
            ("intel-ucode.img", "U1"),
            ("initramfs-linux.img", "I1"),
            ("initramfs-linux-fallback.img", "F1"),
        ] {
            assert!(std::fs::create_dir_all(&esp).is_ok());
            assert!(std::fs::write(esp.join(n), body).is_ok());
        }
        esp
    }
    fn m(t: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: s,
        }
    }

    #[test]
    fn standard_config_renders_and_reads_back() {
        let c = standard(&files(), "root=UUID=x rw rootflags=subvol=@ quiet");
        assert_eq!(c.entries.len(), 5);
        assert_eq!(c.entries[3].title, ENTRY_TRIAL);
        assert!(c.entries[3].cmdline.ends_with(TRIAL_ARGS));
        assert_eq!(c.entries[0].title, ENTRY_CURRENT);
        assert_eq!(c.entries[1].kernel, "simurvan/slot-a/vmlinuz-linux");
        assert_eq!(
            c.entries[1].modules,
            vec![
                "simurvan/slot-a/intel-ucode.img",
                "simurvan/slot-a/initramfs-linux.img"
            ]
        );
        assert_eq!(
            c.entries[4].modules,
            vec!["intel-ucode.img", "initramfs-linux-fallback.img"]
        );
        let text = c.render();
        assert!(
            text.contains("\n/simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n")
        );
        assert!(!text.contains("default_entry"));
        assert_eq!(Config::parse(&text).ok(), Some(c));
    }

    #[test]
    fn parse_refuses_what_simurvan_does_not_write() {
        let ok = "timeout: 0\n/a\n protocol: linux\n path: boot():/k\n";
        assert!(Config::parse(ok).is_ok());
        for bad in [
            "timeout: 0\ndefault_entry: 2\n/a\n protocol: linux\n path: boot():/k\n",
            "timeout: 0\nremember_last_entry: yes\n/a\n protocol: linux\n path: boot():/k\n",
            "timeout: 0\nwallpaper: boot():/w.png\n",
            "timeout: 0\n/a\n protocol: efi\n path: boot():/k\n",
            "timeout: 0\n/a\n protocol: linux\n path: hdd(1:1):/k\n",
            "timeout: 0\n/a\n protocol: linux\n path: boot():/k#abc\n",
            "timeout: 0\n/a\n path: boot():/k\n",
            "timeout: 0\n/a\n protocol: linux\n",
            "timeout: 0\n/a\n//b\n protocol: linux\n path: boot():/k\n",
            "timeout: soon\n",
            "/a\n protocol: linux\n path: boot():/k\n",
            "timeout 0\n",
        ] {
            assert!(Config::parse(bad).is_err(), "accepted: {bad:?}");
        }
    }

    #[test]
    fn problems_name_missing_and_empty_files_and_bad_titles() {
        let Ok(t) = tempfile::tempdir() else { return };
        let esp = esp_with_kernel(t.path());
        let mut c = standard(&files(), "quiet");
        // The slots are empty: those entries name missing files.
        let p = c.problems(&esp);
        assert!(
            p.iter()
                .any(|x| x.contains("simurvan/slot-a/vmlinuz-linux is missing")),
            "{p:?}"
        );
        c.entries.truncate(1);
        assert_eq!(c.problems(&esp), Vec::<String>::new());
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "").is_ok());
        assert!(c.problems(&esp).iter().any(|x| x.contains("empty")));
        c.entries.push(c.entries[0].clone());
        assert!(c.problems(&esp).iter().any(|x| x.contains("twice")));
        c.entries[1].title = "has space".into();
        assert!(
            c.problems(&esp)
                .iter()
                .any(|x| x.contains("not a plain identifier"))
        );
        assert!(
            Config {
                timeout: 0,
                entries: vec![]
            }
            .problems(&esp)
            .contains(&"no entries".to_owned())
        );
    }

    #[test]
    fn write_config_checks_keeps_prev_and_reads_back() {
        let Ok(t) = tempfile::tempdir() else { return };
        let esp = esp_with_kernel(t.path());
        let mm = m(t.path(), Script::default());
        let full = standard(&files(), "quiet");
        // Slots empty: refused, nothing written.
        assert!(write_config(&mm, &full).is_err());
        assert!(!esp.join(CONFIG).exists());
        let mut one = full.clone();
        one.entries.truncate(1);
        assert!(write_config(&mm, &one).is_ok());
        assert_eq!(read_config(&mm).ok(), Some(one.clone()));
        // Fill both slots, then the full config goes in; the old one is kept.
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        assert!(write_config(&mm, &full).is_ok());
        assert_eq!(read_config(&mm).ok(), Some(full));
        let prev = std::fs::read_to_string(esp.join(CONFIG_PREV)).unwrap_or_default();
        assert_eq!(Config::parse(&prev).ok(), Some(one));
    }

    #[test]
    fn a_failed_config_write_leaves_the_current_one() {
        let Ok(t) = tempfile::tempdir() else { return };
        let esp = esp_with_kernel(t.path());
        let mm = m(t.path(), Script::default());
        let mut one = standard(&files(), "quiet");
        one.entries.truncate(1);
        assert!(write_config(&mm, &one).is_ok());
        let mut two = one.clone();
        two.entries[0].cmdline = "quiet splash".into();
        for fp in ["limine.config:prev", "limine.config:write"] {
            crate::failpoint::arm(fp);
            assert!(write_config(&mm, &two).is_err());
            crate::failpoint::disarm_all();
            assert_eq!(read_config(&mm).ok(), Some(one.clone()), "after {fp}");
        }
        let _ = esp;
    }

    #[test]
    fn efivars_round_trip_utf16_and_need_chattr_when_present() {
        let Ok(t) = tempfile::tempdir() else { return };
        let dir = t.path().join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        let f = dir.join(format!("LoaderEntryDefault-{LOADER_GUID}"));
        let s = Script::default().out(&format!("chattr -i {}", f.display()), "");
        let mm = m(t.path(), s);
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert!(
            v.set(&mm.exec, "LoaderEntryDefault", ENTRY_PREVIOUS_A)
                .is_ok()
        );
        let raw = std::fs::read(&f).unwrap_or_default();
        assert_eq!(&raw[..4], &[7, 0, 0, 0]);
        assert_eq!(&raw[4..8], &[b's', 0, b'i', 0]);
        assert_eq!(&raw[raw.len() - 2..], &[0, 0]);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        // Now it exists: changing it needs chattr -i first (scripted above).
        assert!(
            v.set(&mm.exec, "LoaderEntryDefault", ENTRY_PREVIOUS_B)
                .is_ok()
        );
        assert_eq!(spare_slot(&v), (SLOT_A, ENTRY_PREVIOUS_A));
        assert!(mm.exec.done());
    }

    #[test]
    fn efivar_failures_are_reported() {
        let Ok(t) = tempfile::tempdir() else { return };
        let dir = t.path().join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        let mm = m(t.path(), Script::default());
        let v = EfiVars::of(&mm);
        crate::failpoint::arm("efivar:LoaderEntryOneShot");
        assert!(
            v.set(&mm.exec, "LoaderEntryOneShot", ENTRY_CURRENT)
                .is_err()
        );
        crate::failpoint::disarm_all();
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(v.remove(&mm.exec, "LoaderEntryOneShot").is_ok());
        assert_eq!(spare_slot(&v), (SLOT_A, ENTRY_PREVIOUS_A));
    }

    #[test]
    fn slots_fill_verify_and_detect_damage() {
        let Ok(t) = tempfile::tempdir() else { return };
        let esp = esp_with_kernel(t.path());
        assert!(slot_ok(&esp, SLOT_A).is_err());
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
        // Truncated or changed file: caught.
        assert!(std::fs::write(esp.join(SLOT_A).join("initramfs-linux.img"), "I2").is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("changed")));
        assert!(std::fs::write(esp.join(SLOT_A).join("initramfs-linux.img"), "").is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("bytes")));
        assert!(std::fs::remove_file(esp.join(SLOT_A).join("vmlinuz-linux")).is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("missing")));
        // Filled again: whole again.
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
    }

    #[test]
    fn a_slot_cut_off_at_any_step_has_no_valid_manifest() {
        let Ok(t) = tempfile::tempdir() else { return };
        let esp = esp_with_kernel(t.path());
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        // A new kernel: refilling is cut off at each step in turn.
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "I2").is_ok());
        for fp in [
            "boot.copy:vmlinuz-linux",
            "limine.slot:vmlinuz-linux",
            "limine.slot:initramfs-linux.img",
            "limine.slot:manifest",
        ] {
            crate::failpoint::arm(fp);
            assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_err(), "{fp}");
            crate::failpoint::disarm_all();
            assert!(
                slot_ok(&esp, SLOT_B).is_err(),
                "slot looked whole after {fp}"
            );
        }
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_B), Ok(()));
        assert_eq!(slot_need(&esp, SLOT_B, &esp, &files()).ok(), Some(0));
    }

    #[test]
    fn esp_check_names_each_problem() {
        let Ok(t) = tempfile::tempdir() else { return };
        let find = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
        let df = "df -B1 --output=avail /boot";
        let ok = Script::default()
            .out(find, "/dev/vda1 vfat rw,relatime\n")
            .out(df, "     Avail\n 524288000\n");
        assert_eq!(
            esp_check(&m(t.path(), ok), 1 << 20).map(|s| s.avail).ok(),
            Some(524_288_000)
        );
        let unmounted = Script::default().fail(find, "");
        assert!(
            matches!(esp_check(&m(t.path(), unmounted), 1), Err(Error::Layout(e)) if e.contains("not mounted"))
        );
        let ext4 = Script::default().out(find, "/dev/vda1 ext4 rw\n");
        assert!(
            matches!(esp_check(&m(t.path(), ext4), 1), Err(Error::Layout(e)) if e.contains("not a FAT"))
        );
        let ro = Script::default().out(find, "/dev/vda1 vfat ro,relatime\n");
        assert!(
            matches!(esp_check(&m(t.path(), ro), 1), Err(Error::Layout(e)) if e.contains("read-only"))
        );
        let full = Script::default()
            .out(find, "/dev/vda1 vfat rw\n")
            .out(df, "Avail\n1048576\n");
        assert!(matches!(
            esp_check(&m(t.path(), full), 300 << 20),
            Err(Error::NoSpace(_))
        ));
    }

    /// A Limine machine: ESP with a kernel, both slots, the standard config,
    /// efivarfs.
    fn limine_machine(t: &Path, s: Script) -> Machine<Script> {
        let esp = esp_with_kernel(t);
        assert!(std::fs::create_dir_all(t.join("sys/firmware/efi/efivars")).is_ok());
        for slot in [SLOT_A, SLOT_B] {
            assert!(fill_slot(&esp, slot, &esp, &files()).is_ok());
        }
        let mm = m(t, s);
        assert!(write_config(&mm, &standard(&files(), "root=UUID=x rw quiet")).is_ok());
        mm
    }
    const FIND: &str = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
    const DF: &str = "df -B1 --output=avail /boot";
    fn var(t: &Path, name: &str) -> PathBuf {
        t.join(format!("sys/firmware/efi/efivars/{name}-{LOADER_GUID}"))
    }

    #[test]
    fn an_update_that_changes_the_kernel_ends_in_a_trial_then_a_blessing() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        let v = EfiVars::of(&mm);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(is_armed(&mm));
        // pacman installs a new kernel.
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        assert!(!is_armed(&mm));
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A),
            "the old kernel stays the default"
        );
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        // Limine consumed the one-shot and booted the trial; it came up.
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntryOneShot")).is_ok());
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntrySelected"),
                [
                    &[6u8, 0, 0, 0][..],
                    &ENTRY_TRIAL
                        .encode_utf16()
                        .chain([0])
                        .flat_map(u16::to_le_bytes)
                        .collect::<Vec<u8>>()
                ]
                .concat()
            )
            .is_ok()
        );
        assert_eq!(boot_check(&mm).ok(), Some(Check::Blessed));
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert_eq!(boot_check(&mm).ok(), Some(Check::Nothing));
    }

    #[test]
    fn a_trial_that_did_not_boot_leaves_the_previous_kernel_and_says_so() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "broken").is_ok());
        assert!(disarm(&mm).is_ok());
        // The trial panicked; the firmware came back through the default.
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntrySelected"),
                [
                    &[6u8, 0, 0, 0][..],
                    &ENTRY_PREVIOUS_A
                        .encode_utf16()
                        .chain([0])
                        .flat_map(u16::to_le_bytes)
                        .collect::<Vec<u8>>()
                ]
                .concat()
            )
            .is_ok()
        );
        assert_eq!(
            boot_check(&mm).ok(),
            Some(Check::Failed {
                booted: ENTRY_PREVIOUS_A.into()
            })
        );
        assert!(esp.join(TRIAL_FAILED).exists());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
    }

    #[test]
    fn a_new_update_cancels_a_pending_trial_before_pacman_runs() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        assert!(esp.join(TRIAL).exists());
        // Another update before any reboot: the trial of K2 is called off,
        // K2 goes into the other slot and becomes the default.
        assert_eq!(arm(&mm).ok(), Some(true));
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(!esp.join(TRIAL).exists());
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_B)
        );
        assert_eq!(slot_ok(&esp, SLOT_B), Ok(()));
        assert!(crate::boot::same_file(
            &esp.join("vmlinuz-linux"),
            &esp.join(SLOT_B).join("vmlinuz-linux")
        ));
    }

    #[test]
    fn an_undone_update_simply_goes_back_to_the_current_entry() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        assert_eq!(arm(&mm).ok(), Some(true));
        // Kernel unchanged (or put back by the undo).
        assert!(disarm(&mm).is_ok());
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(!t.path().join("boot").join(TRIAL).exists());
        // Next update uses the other slot? No: the default is unset, so slot A again.
        assert_eq!(spare_slot(&v), (SLOT_A, ENTRY_PREVIOUS_A));
    }

    #[test]
    fn arm_refuses_a_full_or_missing_esp_and_changes_nothing() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n1000\n");
        let mm = limine_machine(t.path(), s);
        // A new kernel needs copying into slot A, and there is no room.
        assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K-new-and-bigger").is_ok());
        assert!(matches!(arm(&mm), Err(Error::NoSpace(_))));
        assert_eq!(EfiVars::of(&mm).get("LoaderEntryDefault"), None);
        assert!(!is_armed(&mm));
        let s = Script::default().fail(FIND, "");
        let mm = Machine {
            root: t.path().to_owned(),
            exec: s,
        };
        assert!(matches!(arm(&mm), Err(Error::Layout(_))));
    }

    #[test]
    fn health_lists_every_file_the_config_names() {
        let Ok(t) = tempfile::tempdir() else { return };
        let _mm = limine_machine(t.path(), Script::default());
        let f = entry_files(&t.path().join("boot"));
        assert!(f.contains(&(
            ENTRY_PREVIOUS_B.to_owned(),
            "simurvan/slot-b/initramfs-linux.img".to_owned()
        )));
        assert!(f.contains(&(ENTRY_TRIAL.to_owned(), "vmlinuz-linux".to_owned())));
        assert_eq!(current_files(&standard(&files(), "q")).ok(), Some(files()));
    }

    #[test]
    fn a_new_limine_goes_to_the_primary_copy_then_after_a_boot_through_it_to_the_removable_one() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let w = |p: &str, b: &str| {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        w("usr/share/limine/BOOTX64.EFI", "limine-12.11.3");
        w("boot/EFI/simurvan/BOOTX64.EFI", "limine-12.11.1");
        w("boot/EFI/BOOT/BOOTX64.EFI", "limine-12.11.1");
        assert_eq!(update_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_PRIMARY)).unwrap_or_default(),
            "limine-12.11.3"
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_REMOVABLE)).unwrap_or_default(),
            "limine-12.11.1",
            "the fallback moved too early"
        );
        // A boot that does not say it came through /EFI/simurvan changes nothing.
        assert_eq!(promote_binary(&mm).ok(), Some(false));
        assert!(esp.join(LIMINE_PENDING).exists());
        let mut v = vec![6u8, 0, 0, 0];
        v.extend(
            "\\EFI\\simurvan\\BOOTX64.EFI"
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(std::fs::write(var(t.path(), "LoaderImageIdentifier"), v).is_ok());
        assert_eq!(promote_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_REMOVABLE)).unwrap_or_default(),
            "limine-12.11.3"
        );
        assert!(!esp.join(LIMINE_PENDING).exists());
        // Nothing new: nothing to do.
        assert_eq!(update_binary(&mm).ok(), Some(false));
    }

    #[test]
    fn a_failed_primary_write_leaves_both_copies_bootable() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        for (p, b) in [
            ("usr/share/limine/BOOTX64.EFI", "new"),
            ("boot/EFI/simurvan/BOOTX64.EFI", "old"),
            ("boot/EFI/BOOT/BOOTX64.EFI", "old"),
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        }
        crate::failpoint::arm("limine.binary:primary");
        assert!(update_binary(&mm).is_err());
        crate::failpoint::disarm_all();
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_PRIMARY)).unwrap_or_default(),
            "old"
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_REMOVABLE)).unwrap_or_default(),
            "old"
        );
        assert!(!esp.join(LIMINE_PENDING).exists());
    }

    #[test]
    fn loader_info_with_the_new_version_promotes_the_binary() {
        let Ok(t) = tempfile::tempdir() else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        for (p, b) in [
            ("usr/share/limine/BOOTX64.EFI", "new"),
            ("boot/EFI/simurvan/BOOTX64.EFI", "old"),
            ("boot/EFI/BOOT/BOOTX64.EFI", "old"),
            (
                "var/lib/pacman/local/limine-12.11.3-1/desc",
                "%NAME%\nlimine\n\n%VERSION%\n12.11.3-1\n",
            ),
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        }
        assert_eq!(installed_limine_version(&mm).as_deref(), Some("12.11.3"));
        assert_eq!(update_binary(&mm).ok(), Some(true));
        let info = |v: &str| {
            let mut b = vec![6u8, 0, 0, 0];
            b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            assert!(std::fs::write(var(t.path(), "LoaderInfo"), b).is_ok());
        };
        // Booted through the old binary (the firmware fell back): no.
        info("Limine 12.11.1");
        assert_eq!(promote_binary(&mm).ok(), Some(false));
        info("Limine 12.11.3");
        assert_eq!(promote_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read_to_string(esp.join(LIMINE_REMOVABLE)).unwrap_or_default(),
            "new"
        );
    }
}
