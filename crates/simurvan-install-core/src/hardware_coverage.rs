//! The hardware table held to the snapshot's kernel (ADR 0044).
//!
//! `packaging/hardware-coverage/linux.tsv` is made from the exact `linux`
//! of Simurvan's Arch snapshot (`packaging/hardware-coverage.sh`): every PCI
//! id its display, NPU, Wi-Fi, Bluetooth, camera, sensor hub and
//! Thunderbolt drivers bind, every id NVIDIA's open modules support, and the
//! Arch packages carrying the firmware each driver loads.
//! `packaging/hardware-coverage/coverage.toml` says, per driver, which rows
//! of the table take its ids, or why none needs to.
//!
//! These tests run the table's own matcher ([`plan_for`]) on one simulated
//! device per id, so hardware the kernel can drive cannot fall through the
//! table unnoticed: a new driver, an id no row takes, a row taking what it
//! must not (a virtual machine's GPU), or firmware that moved to a part of
//! linux-firmware the base set does not install, each fails here, in the
//! pull request that moves the kernel.

use crate::hardware::Pci;
use crate::hardware_plan::{Facts, Table, plan_for};
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

fn repo(rel: &str) -> String {
    let p = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(rel);
    let text = std::fs::read_to_string(&p).unwrap_or_default();
    assert!(!text.is_empty(), "{} is missing or empty", p.display());
    text
}

/// One `pci` line: `None` is the alias's `*`.
#[derive(Debug, Clone)]
struct Id {
    vendor: Option<u16>,
    device: Option<u16>,
    /// Six hex digits, `.` where the alias leaves it open.
    class: String,
}

impl Id {
    /// The class a simulated device has: what the alias gives, 0 where it
    /// leaves a digit open.
    fn class_code(&self) -> u32 {
        u32::from_str_radix(&self.class.replace('.', "0"), 16).unwrap_or(0)
    }

    fn text(&self, driver: &str) -> String {
        let h = |x: Option<u16>| x.map_or_else(|| "*".to_owned(), |v| format!("{v:04x}"));
        format!(
            "{driver} [{}:{}] class {}",
            h(self.vendor),
            h(self.device),
            self.class
        )
    }
}

#[derive(Debug, Default)]
struct Driver {
    ids: Vec<Id>,
    firmware: BTreeSet<String>,
}

#[derive(Debug, Default)]
struct Data {
    snapshot: String,
    linux: String,
    base_firmware: BTreeSet<String>,
    drivers: BTreeMap<String, Driver>,
}

fn hex(s: &str) -> Option<u16> {
    u16::from_str_radix(s, 16).ok()
}

fn data() -> Data {
    let mut d = Data::default();
    let mut unread = Vec::new();
    for (n, l) in repo("packaging/hardware-coverage/linux.tsv")
        .lines()
        .enumerate()
    {
        if l.starts_with('#') || l.is_empty() {
            continue;
        }
        let f: Vec<&str> = l.split('\t').collect();
        match f.as_slice() {
            ["snapshot", day] => (*day).clone_into(&mut d.snapshot),
            ["linux", v, _sha] => (*v).clone_into(&mut d.linux),
            ["linux-firmware" | "nvidia-open", _] | ["fw-missing", _, _] => {}
            ["base-firmware", p] => {
                d.base_firmware.insert((*p).to_owned());
            }
            ["driver", m, _where] => {
                d.drivers.entry((*m).to_owned()).or_default();
            }
            ["pci", m, v, dev, class] => {
                let class = class.trim_start_matches('~');
                assert!(
                    class.len() == 6 && class.chars().all(|c| c == '.' || c.is_ascii_hexdigit()),
                    "linux.tsv line {}: class {class:?}",
                    n + 1
                );
                let id = Id {
                    vendor: (*v != "*").then(|| hex(v)).flatten(),
                    device: (*dev != "*").then(|| hex(dev)).flatten(),
                    class: class.to_owned(),
                };
                assert!(
                    (*v == "*") == id.vendor.is_none() && (*dev == "*") == id.device.is_none(),
                    "linux.tsv line {}: {l}",
                    n + 1
                );
                d.drivers.entry((*m).to_owned()).or_default().ids.push(id);
            }
            ["fw-package", m, p] => {
                d.drivers
                    .entry((*m).to_owned())
                    .or_default()
                    .firmware
                    .insert((*p).to_owned());
            }
            _ => unread.push(format!("line {}: {l:?}", n + 1)),
        }
    }
    assert!(unread.is_empty(), "linux.tsv: {unread:?}");
    d
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Coverage {
    decision: Vec<Decision>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Decision {
    drivers: Vec<String>,
    vendor: Option<u16>,
    #[serde(default)]
    devices: Vec<u16>,
    class: Option<String>,
    #[serde(default)]
    rows: Vec<String>,
    base: Option<String>,
    unsupported: Option<String>,
}

impl Decision {
    fn narrow(&self) -> bool {
        self.vendor.is_some() || !self.devices.is_empty() || self.class.is_some()
    }

    fn takes(&self, driver: &str, id: &Id) -> bool {
        self.drivers.iter().any(|d| d == driver)
            && self.vendor.is_none_or(|v| id.vendor == Some(v))
            && (self.devices.is_empty() || id.device.is_some_and(|x| self.devices.contains(&x)))
            && self.class.as_ref().is_none_or(|c| *c == id.class)
    }

    fn allows(&self, row: &str) -> bool {
        self.rows.iter().any(|p| match p.strip_suffix('*') {
            Some(prefix) => row.starts_with(prefix),
            None => row == p,
        })
    }
}

fn coverage() -> Coverage {
    let c: Result<Coverage, _> = toml::from_str(&repo("packaging/hardware-coverage/coverage.toml"));
    assert!(c.is_ok(), "coverage.toml: {c:?}");
    c.unwrap_or(Coverage {
        decision: Vec::new(),
    })
}

fn table() -> Table {
    let t = Table::embedded();
    assert!(t.is_ok(), "{t:?}");
    t.unwrap_or(Table {
        version: 0,
        exclusive: Vec::new(),
        rows: Vec::new(),
    })
}

/// The values of one id's open fields worth trying: the matcher decides
/// by vendor, by device lists and ranges, and by class, so the answer is
/// the same between any two of the table's own boundaries; trying each
/// boundary, its neighbours and both ends covers every case.
fn samples(t: &Table, id: &Id) -> Vec<(u16, u16)> {
    let pcis = t
        .rows
        .iter()
        .flat_map(|r| &r.when)
        .flat_map(|w| w.pci.iter().chain(w.with_pci.as_ref()));
    let mut vendors: BTreeSet<u16> = [0x0001].into();
    let mut devices: BTreeSet<u16> = [0x0000, 0xffff].into();
    for p in pcis {
        vendors.extend(p.vendor);
        for d in p
            .devices
            .iter()
            .copied()
            .chain(p.ranges.iter().flat_map(|[a, b]| [*a, *b]))
        {
            devices.extend([d.saturating_sub(1), d, d.saturating_add(1)]);
        }
    }
    let vs: Vec<u16> = id
        .vendor
        .map_or_else(|| vendors.into_iter().collect(), |v| vec![v]);
    let ds: Vec<u16> = id
        .device
        .map_or_else(|| devices.into_iter().collect(), |d| vec![d]);
    vs.iter()
        .flat_map(|v| ds.iter().map(move |d| (*v, *d)))
        .collect()
}

/// The rows that take one device of `driver`, alone on an `x86_64` machine
/// with no battery and no CPU line.
fn takers<'a>(t: &'a Table, driver: &str, class: u32, vendor: u16, device: u16) -> Vec<&'a str> {
    let m = Facts {
        arch: "x86_64".into(),
        pci: vec![Pci {
            slot: "0000:00:00.0".into(),
            class,
            vendor,
            device,
            driver: Some(driver.to_owned()),
        }],
        ..Facts::default()
    };
    let word = format!("pci 0000:00:00.0 [{vendor:04x}:{device:04x}]");
    let p = plan_for(t, &m);
    p.fired
        .iter()
        .filter(|f| f.because.contains(&word))
        .filter_map(|f| t.rows.iter().find(|r| r.id == f.row).map(|r| r.id.as_str()))
        .collect()
}

#[test]
fn the_data_is_the_snapshots_kernel() {
    // The data was made for the snapshot and the linux Simurvan installs:
    // a snapshot move that forgot `packaging/hardware-coverage.sh` stops
    // here (move-snapshot.yml runs it).
    let d = data();
    let conf = repo("packaging/snapshot.conf");
    let snap = conf.lines().find_map(|l| l.strip_prefix("SNAPSHOT="));
    assert_eq!(
        Some(d.snapshot.as_str()),
        snap,
        "linux.tsv is for another snapshot: run packaging/hardware-coverage.sh"
    );
    let nv = repo("packaging/nvidia-580xx/PKGBUILD");
    let linux = nv.lines().find_map(|l| l.strip_prefix("_linux="));
    assert_eq!(
        Some(d.linux.as_str()),
        linux,
        "linux.tsv is for another linux than the snapshot's"
    );
    // The base set installs linux-firmware, whose parts are base-firmware.
    assert!(crate::steps::BASE.contains(&"linux-firmware"));
    assert!(d.base_firmware.contains("linux-firmware-intel"), "{d:?}");
    // The kernel's lists are all there, not a sample.
    for (driver, at_least) in [
        ("i915", 300),
        ("xe", 150),
        ("amdgpu", 300),
        ("radeon", 600),
        ("iwlwifi", 80),
        ("nvidia", 250),
    ] {
        let n = d.drivers.get(driver).map_or(0, |x| x.ids.len());
        assert!(n >= at_least, "{driver}: {n} ids in linux.tsv");
    }
}

#[test]
fn every_driver_of_the_kernel_has_one_decision_and_every_decision_is_used() {
    let d = data();
    let c = coverage();
    let t = table();
    for name in d.drivers.keys() {
        let own = c
            .decision
            .iter()
            .filter(|x| !x.narrow() && x.drivers.contains(name))
            .count();
        assert_eq!(
            own, 1,
            "driver {name} of the kernel has {own} decisions in coverage.toml (one, with no vendor, devices or class)"
        );
    }
    for (n, x) in c.decision.iter().enumerate() {
        let what = format!("coverage.toml decision #{} ({:?})", n + 1, x.drivers);
        let kinds = usize::from(!x.rows.is_empty())
            + usize::from(x.base.is_some())
            + usize::from(x.unsupported.is_some());
        assert_eq!(kinds, 1, "{what}: one of rows, base, unsupported");
        assert!(
            x.base
                .iter()
                .chain(&x.unsupported)
                .all(|why| !why.trim().is_empty()),
            "{what}: an empty reason"
        );
        for driver in &x.drivers {
            let used = d
                .drivers
                .get(driver)
                .is_some_and(|dr| !x.narrow() || dr.ids.iter().any(|id| x.takes(driver, id)));
            assert!(used, "{what}: nothing in linux.tsv for {driver} (stale)");
        }
        for p in &x.rows {
            let prefix = p.strip_suffix('*');
            let known = t.rows.iter().any(|r| match prefix {
                Some(pre) => r.id.starts_with(pre),
                None => r.id == *p,
            });
            assert!(known, "{what}: no row of hardware.toml is {p}");
        }
    }
}

#[test]
fn every_id_the_kernel_drives_is_decided_and_gets_its_firmware() {
    let d = data();
    let c = coverage();
    let t = table();
    let base: BTreeSet<&str> = d
        .base_firmware
        .iter()
        .map(String::as_str)
        .chain(crate::steps::BASE.iter().copied())
        .collect();
    let mut problems = Vec::new();
    let mut checked = 0usize;
    for (name, dr) in &d.drivers {
        let own = c
            .decision
            .iter()
            .find(|x| !x.narrow() && x.drivers.contains(name));
        let Some(own) = own else { continue }; // the test above says why
        let firmware_of = |rows: &[&str]| -> Vec<String> {
            dr.firmware
                .iter()
                .filter(|p| {
                    !base.contains(p.as_str())
                        && !rows.iter().any(|r| {
                            t.rows
                                .iter()
                                .any(|row| row.id == *r && row.packages.contains(p))
                        })
                })
                .cloned()
                .collect()
        };
        // A driver with no PCI id (btusb): its firmware only.
        if dr.ids.is_empty() && own.unsupported.is_none() {
            let lack = firmware_of(&[]);
            if !lack.is_empty() {
                problems.push(format!(
                    "{name}: firmware in {lack:?}, which the base set lacks"
                ));
            }
        }
        for id in &dr.ids {
            let x = c
                .decision
                .iter()
                .find(|x| x.narrow() && x.takes(name, id))
                .unwrap_or(own);
            if x.unsupported.is_some() {
                continue;
            }
            for (vendor, device) in samples(&t, id) {
                checked += 1;
                let mut rows = takers(&t, name, id.class_code(), vendor, device);
                if id.device.is_none() {
                    // A sample of an alias with no device id (USB4 hosts by
                    // class, any maker) that a row names by its exact id is
                    // that row's device, not one of this driver's: an NPU's
                    // id is never a USB4 host's.
                    rows.retain(|r| x.allows(r) || !names(&t, r, vendor, device));
                }
                let at = format!("{} as [{vendor:04x}:{device:04x}]", id.text(name));
                if x.base.is_some() {
                    if !rows.is_empty() {
                        problems.push(format!(
                            "{at}: coverage.toml says no row, but {rows:?} take it"
                        ));
                    }
                } else if rows.is_empty() {
                    problems.push(format!(
                        "{at}: no row takes it (coverage.toml: {:?})",
                        x.rows
                    ));
                } else if let Some(r) = rows.iter().find(|r| !x.allows(r)) {
                    problems.push(format!(
                        "{at}: row {r} takes it, coverage.toml allows {:?}",
                        x.rows
                    ));
                }
                let lack = firmware_of(&rows);
                if !lack.is_empty() {
                    problems.push(format!(
                        "{at}: its firmware is in {lack:?}, which neither the base set nor {rows:?} installs"
                    ));
                }
            }
        }
    }
    assert!(checked > 2000, "only {checked} devices tried");
    problems.dedup();
    assert!(
        problems.is_empty(),
        "{} problems (first 40):\n{}",
        problems.len(),
        problems
            .iter()
            .take(40)
            .cloned()
            .collect::<Vec<_>>()
            .join("\n")
    );
}

/// Whether row `id` lists device `vendor:device` by its exact id.
fn names(t: &Table, id: &str, vendor: u16, device: u16) -> bool {
    t.rows
        .iter()
        .filter(|r| r.id == id)
        .flat_map(|r| &r.when)
        .flat_map(|w| w.pci.iter().chain(w.with_pci.as_ref()))
        .any(|p| p.vendor == Some(vendor) && p.devices.contains(&device))
}

fn ids_of(d: &Data, driver: &str) -> BTreeSet<u16> {
    d.drivers
        .get(driver)
        .map(|dr| dr.ids.iter().filter_map(|i| i.device).collect())
        .unwrap_or_default()
}

fn row_devices(t: &Table, id: &str) -> BTreeSet<u16> {
    t.rows
        .iter()
        .filter(|r| r.id == id)
        .flat_map(|r| &r.when)
        .filter_map(|w| w.pci.as_ref())
        .flat_map(|p| p.devices.iter().copied())
        .collect()
}

#[test]
fn intel_generations_follow_the_kernel_split_between_i915_and_xe() {
    // xe takes Gen12 and newer; what i915 alone drives is older. The
    // Gen8-to-Gen11 row is exactly i915's ids less xe's and less the older
    // rows' (a closed list), and no id of xe's falls before the newest row.
    let d = data();
    let t = table();
    let i915 = ids_of(&d, "i915");
    let xe = ids_of(&d, "xe");
    let older: BTreeSet<u16> = [
        "intel-gpu-before-g45",
        "intel-gpu-g45-to-gen6",
        "intel-gpu-gen7",
    ]
    .iter()
    .flat_map(|r| row_devices(&t, r))
    .collect();
    let want: BTreeSet<u16> = i915
        .iter()
        .filter(|x| !xe.contains(x) && !older.contains(x))
        .copied()
        .collect();
    assert_eq!(row_devices(&t, "intel-gpu-gen8-to-gen11"), want);
    assert!(!want.is_empty() && older.iter().all(|x| !xe.contains(x)));
    for x in &xe {
        let rows = takers(&t, "xe", 0x03_0000, 0x8086, *x);
        assert_eq!(rows, ["intel-gpu"], "xe id {x:#06x}");
    }
    // Lunar Lake, Battlemage and Panther Lake are xe's alone.
    for x in [0x64a0, 0xe20b, 0xb080] {
        assert!(xe.contains(&x) && !i915.contains(&x), "{x:#06x}");
    }
}

#[test]
fn every_gpu_nvidias_open_modules_support_gets_them() {
    // NVIDIA's README for the snapshot's nvidia-open: every id from
    // Turing's first, so the open row's [0x1e00, 0xffff] holds them all.
    let d = data();
    let t = table();
    let ids = ids_of(&d, "nvidia");
    assert!(ids.iter().all(|x| *x >= 0x1e00), "{ids:?}");
    for x in [0x2b85, 0x2c58, 0x2d58, 0x2e12] {
        assert!(
            ids.contains(&x),
            "{x:#06x}: RTX 5090, 5090/5070 Laptop, GB10"
        );
    }
    for x in &ids {
        let rows = takers(&t, "nvidia", 0x03_0000, 0x10de, *x);
        assert_eq!(rows, ["nvidia-turing-and-newer"], "{x:#06x}");
    }
}

#[test]
fn the_npu_camera_and_sensor_rows_list_exactly_the_kernels_ids() {
    // A row written from the kernel's list keeps no id the kernel dropped;
    // a new id is caught by the coverage test above.
    let d = data();
    let t = table();
    for (row, drivers) in [
        ("intel-npu", &["intel_vpu"][..]),
        ("amd-npu", &["amdxdna"]),
        ("intel-ipu-camera", &["ipu3_cio2", "intel_ipu6"]),
        ("intel-ipu7-camera", &["intel_ipu7"]),
        ("sensor-hub", &["intel_ish_ipc", "amd_sfh"]),
        ("marvell-wifi", &["mwifiex_pcie", "mwl8k"]),
    ] {
        let kernel: BTreeSet<u16> = drivers.iter().flat_map(|x| ids_of(&d, x)).collect();
        assert_eq!(row_devices(&t, row), kernel, "row {row}");
    }
}

#[test]
fn virtual_machine_gpus_are_taken_by_no_row() {
    // The ISO E2E's VM (QEMU's standard VGA is bochs) and every other
    // hypervisor's GPU: the kernel's own ids, not a recorded machine.
    let d = data();
    let t = table();
    for driver in [
        "bochs",
        "cirrus_qemu",
        "qxl",
        "vmwgfx",
        "hyperv_drm",
        "vboxvideo",
    ] {
        let dr = d.drivers.get(driver);
        assert!(dr.is_some_and(|x| !x.ids.is_empty()), "{driver}");
        for id in dr.map(|x| x.ids.as_slice()).unwrap_or_default() {
            for (v, dev) in samples(&t, id) {
                assert!(
                    takers(&t, driver, id.class_code(), v, dev).is_empty(),
                    "{}",
                    id.text(driver)
                );
            }
        }
    }
    assert!(
        ids_of(&d, "bochs").contains(&0x1111),
        "QEMU's standard VGA 1234:1111"
    );
}
