//! The machine's disks, and which of them may be erased.

use crate::Error;
use serde::Deserialize;
use simurvan_system::{Exec, Machine};

/// The smallest disk Simurvan installs to.
pub const MIN_SIZE: u64 = 20 << 30;

/// A partition, as the interface shows it before erasing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub path: String,
    pub size: u64,
    pub fstype: Option<String>,
    pub label: Option<String>,
    pub mountpoints: Vec<String>,
}

/// A whole disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Disk {
    pub path: String,
    pub size: u64,
    pub model: Option<String>,
    pub serial: Option<String>,
    pub transport: Option<String>,
    pub removable: bool,
    pub read_only: bool,
    pub parts: Vec<Part>,
    /// Why it may not be installed to; `None` when it may.
    pub refused: Option<String>,
}

impl Disk {
    pub fn installable(&self) -> bool {
        self.refused.is_none()
    }
    /// `path  size  model`, one line.
    pub fn summary(&self) -> String {
        format!(
            "{}  {}  {}",
            self.path,
            human(self.size),
            self.model.as_deref().unwrap_or("(no model name)")
        )
    }
}

/// Bytes as the interface shows them: GiB with one decimal, or MiB.
pub fn human(bytes: u64) -> String {
    #[allow(clippy::cast_precision_loss, reason = "a size shown to one decimal")]
    let gib = bytes as f64 / f64::from(1u32 << 30);
    if gib >= 1.0 {
        format!("{gib:.1} GiB")
    } else {
        format!("{} MiB", bytes >> 20)
    }
}

#[derive(Deserialize)]
struct Lsblk {
    blockdevices: Vec<Dev>,
}

#[derive(Deserialize)]
struct Dev {
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    pkname: Option<String>,
    path: String,
    #[serde(rename = "type")]
    kind: String,
    size: Option<u64>,
    model: Option<String>,
    serial: Option<String>,
    tran: Option<String>,
    #[serde(default)]
    rm: bool,
    #[serde(default)]
    ro: bool,
    fstype: Option<String>,
    label: Option<String>,
    #[serde(default)]
    mountpoints: Vec<Option<String>>,
    #[serde(default)]
    children: Vec<Dev>,
}

/// The lsblk call [`discover`] makes.
///
/// NAME is asked for although nothing reads it: without it lsblk prints a
/// flat list instead of a tree, and the partitions under a disk (with their
/// mount points) were lost (ISO E2E run 46329737216 showed a partitioned
/// disk as "no partitions"). PKNAME lets [`parse`] attach partitions even
/// from a flat list.
pub const LSBLK: [&str; 4] = [
    "-J",
    "-b",
    "-o",
    "NAME,PKNAME,PATH,TYPE,SIZE,MODEL,SERIAL,TRAN,RM,RO,FSTYPE,LABEL,MOUNTPOINTS",
];

fn clean(s: Option<String>) -> Option<String> {
    s.map(|v| v.trim().to_owned()).filter(|v| !v.is_empty())
}

/// Every whole disk, each with the reason it may not be erased, if any.
/// `boot_disk` is the disk the live ISO runs from (see [`boot_disk`]).
///
/// # Errors
///
/// Fails when lsblk cannot run or its output cannot be read.
pub fn discover<E: Exec>(m: &Machine<E>, boot_disk: Option<&str>) -> Result<Vec<Disk>, Error> {
    let out = m.exec.output("lsblk", &LSBLK)?;
    parse(&out, boot_disk)
}

/// [`discover`] from lsblk's JSON.
///
/// # Errors
///
/// Fails when the JSON is not lsblk's.
pub fn parse(json: &str, boot_disk: Option<&str>) -> Result<Vec<Disk>, Error> {
    let l: Lsblk = serde_json::from_str(json)
        .map_err(|e| Error::Disk(format!("cannot read lsblk's output: {e}")))?;
    // A flat list (no tree): put every child under its parent by PKNAME.
    let (mut tops, mut flat): (Vec<Dev>, Vec<Dev>) = l
        .blockdevices
        .into_iter()
        .partition(|d| d.pkname.as_deref().is_none_or(str::is_empty));
    let mut rounds = 0;
    while let Some(c) = flat.pop() {
        let parent = c.pkname.clone().unwrap_or_default();
        if let Some(p) = find_named(&mut tops, &parent) {
            p.children.push(c);
        } else if rounds < 64
            && flat
                .iter()
                .any(|f| f.name.as_deref() == Some(parent.as_str()))
        {
            // Its parent is itself still to be placed: later.
            rounds += 1;
            flat.insert(0, c);
        } else {
            tops.push(c);
        }
    }
    let mut disks = Vec::new();
    for d in tops.into_iter().filter(|d| d.kind == "disk") {
        let mut parts = Vec::new();
        let mut busy = None;
        let mut flat = Vec::new();
        collect(&d.children, &mut flat);
        for c in &flat {
            let mps: Vec<String> = c
                .mountpoints
                .iter()
                .flatten()
                .filter(|p| !p.is_empty())
                .cloned()
                .collect();
            if busy.is_none() {
                if c.kind == "crypt" || c.kind == "lvm" || c.kind.starts_with("raid") {
                    busy = Some(format!(
                        "{} is in use as {} (device mapper or RAID)",
                        c.path, c.kind
                    ));
                } else if c.fstype.as_deref() == Some("swap") && !mps.is_empty() {
                    busy = Some(format!("{} is active swap", c.path));
                } else if !mps.is_empty() {
                    busy = Some(format!("{} is mounted at {}", c.path, mps.join(", ")));
                }
            }
            if c.kind == "part" {
                parts.push(Part {
                    path: c.path.clone(),
                    size: c.size.unwrap_or(0),
                    fstype: clean(c.fstype.clone()),
                    label: clean(c.label.clone()),
                    mountpoints: mps,
                });
            }
        }
        let size = d.size.unwrap_or(0);
        let refused = if boot_disk == Some(d.path.as_str()) {
            Some("the Simurvan ISO runs from this disk".to_owned())
        } else if d.ro {
            Some("read-only".to_owned())
        } else if d.path.starts_with("/dev/zram")
            || d.path.starts_with("/dev/loop")
            || d.path.starts_with("/dev/sr")
        {
            Some("not a real disk".to_owned())
        } else if let Some(b) = busy {
            Some(b)
        } else if size < MIN_SIZE {
            Some(format!(
                "{} is too small ({} needed)",
                human(size),
                human(MIN_SIZE)
            ))
        } else {
            None
        };
        disks.push(Disk {
            path: d.path,
            size,
            model: clean(d.model),
            serial: clean(d.serial),
            transport: clean(d.tran),
            removable: d.rm,
            read_only: d.ro,
            parts,
            refused,
        });
    }
    Ok(disks)
}

fn find_named<'a>(devs: &'a mut [Dev], name: &str) -> Option<&'a mut Dev> {
    for d in devs {
        if d.name.as_deref() == Some(name) {
            return Some(d);
        }
        if let Some(c) = find_named(&mut d.children, name) {
            return Some(c);
        }
    }
    None
}

fn collect<'a>(devs: &'a [Dev], out: &mut Vec<&'a Dev>) {
    for d in devs {
        out.push(d);
        collect(&d.children, out);
    }
}

/// The whole disk the live ISO was started from: the parent of the device
/// mounted at archiso's boot mount, if any (an ISO copied to RAM has none).
pub fn boot_disk<E: Exec>(m: &Machine<E>) -> Option<String> {
    let src = m
        .exec
        .output("findmnt", &["-n", "-o", "SOURCE", "/run/archiso/bootmnt"])
        .ok()?;
    let src = src.trim();
    if src.is_empty() {
        return None;
    }
    let pk = m
        .exec
        .output("lsblk", &["-n", "-d", "-o", "PKNAME", src])
        .ok()?;
    let pk = pk.lines().next().unwrap_or("").trim();
    if pk.is_empty() {
        Some(src.to_owned())
    } else {
        Some(format!("/dev/{pk}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const JSON: &str = r#"{"blockdevices":[
      {"path":"/dev/sda","type":"disk","size":16106127360,"model":"SanDisk Ultra  ","serial":"4C53","tran":"usb","rm":true,"ro":false,"fstype":"iso9660","label":"SIMURVAN","mountpoints":[null],
       "children":[{"path":"/dev/sda1","type":"part","size":1000000000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
      {"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"Samsung SSD 980","serial":"S64","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/nvme0n1p1","type":"part","size":104857600,"fstype":"vfat","label":"SYSTEM","mountpoints":[null]},
                   {"path":"/dev/nvme0n1p2","type":"part","size":511000000000,"fstype":"ntfs","label":"Windows","mountpoints":[null]}]},
      {"path":"/dev/vda","type":"disk","size":10737418240,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
      {"path":"/dev/sdb","type":"disk","size":64424509440,"model":"Data","serial":"X","tran":"sata","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/sdb1","type":"part","size":64424509440,"fstype":"swap","label":null,"mountpoints":["[SWAP]"]}]},
      {"path":"/dev/sdc","type":"disk","size":64424509440,"model":"Crypt","serial":"Y","tran":"sata","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/sdc1","type":"part","size":64424509440,"fstype":"crypto_LUKS","label":null,"mountpoints":[null],
         "children":[{"path":"/dev/mapper/x","type":"crypt","size":64424509440,"fstype":"ext4","label":null,"mountpoints":[null]}]}]},
      {"path":"/dev/zram0","type":"disk","size":4294967296,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"swap","label":null,"mountpoints":["[SWAP]"]},
      {"path":"/dev/loop0","type":"loop","size":800000000,"model":null,"serial":null,"tran":null,"rm":false,"ro":true,"fstype":"squashfs","label":null,"mountpoints":["/run/archiso/airootfs"]}
    ]}"#;

    #[test]
    fn only_safe_disks_are_installable_and_each_refusal_says_why() {
        let d = parse(JSON, Some("/dev/sda")).unwrap_or_default();
        let get = |p: &str| d.iter().find(|x| x.path == p).cloned();
        assert!(
            get("/dev/sda").is_some_and(
                |x| x.refused.as_deref() == Some("the Simurvan ISO runs from this disk")
            )
        );
        let nvme = get("/dev/nvme0n1");
        assert!(nvme.as_ref().is_some_and(Disk::installable));
        assert_eq!(nvme.as_ref().map(|x| x.parts.len()), Some(2));
        assert_eq!(
            nvme.as_ref()
                .and_then(|x| x.parts[1].label.clone())
                .as_deref(),
            Some("Windows")
        );
        assert_eq!(
            nvme.as_ref().and_then(|x| x.model.clone()).as_deref(),
            Some("Samsung SSD 980")
        );
        assert!(get("/dev/vda").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("too small"))
        }));
        assert!(get("/dev/sdb").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("active swap"))
        }));
        assert!(get("/dev/sdc").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("device mapper"))
        }));
        assert!(get("/dev/zram0").is_some_and(|x| !x.installable()));
        assert!(get("/dev/loop0").is_none());
        assert_eq!(d.iter().filter(|x| x.installable()).count(), 1);
    }

    #[test]
    fn the_usb_stick_is_refused_even_when_boot_disk_is_unknown_if_mounted() {
        let d = parse(JSON, None).unwrap_or_default();
        assert!(d.iter().any(|x| {
            x.path == "/dev/sda"
                && x.refused
                    .as_deref()
                    .is_some_and(|r| r.contains("mounted at /run/archiso/bootmnt"))
        }));
    }

    #[test]
    fn sizes_read_like_people_write_them() {
        assert_eq!(human(512_110_190_592), "476.9 GiB");
        assert_eq!(human(104_857_600), "100 MiB");
        assert!(parse("not json", None).is_err());
    }

    #[test]
    fn a_flat_list_still_shows_partitions_and_their_mounts() {
        let flat = r#"{"blockdevices":[
          {"name":"vda","pkname":null,"path":"/dev/vda","type":"disk","size":32212254720,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
          {"name":"vda1","pkname":"vda","path":"/dev/vda1","type":"part","size":1073741824,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"vfat","label":"SIMURVAN","mountpoints":[null]},
          {"name":"vda2","pkname":"vda","path":"/dev/vda2","type":"part","size":31136415744,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"btrfs","label":"simurvan","mountpoints":["/mnt","/mnt/home"]}
        ]}"#;
        let d = parse(flat, None).unwrap_or_default();
        assert_eq!(d.len(), 1);
        assert_eq!(d[0].parts.len(), 2, "{d:?}");
        assert!(
            d[0].refused
                .as_deref()
                .is_some_and(|r| r.contains("/dev/vda2 is mounted at /mnt")),
            "{d:?}"
        );
    }
}
