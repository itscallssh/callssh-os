//! This machine's GPUs, for the fallback initramfs (ADR 0035).
//!
//! The fallback image is built without mkinitcpio's `autodetect`, so its
//! `kms` hook would add every DRM driver of the kernel and, through each
//! driver's `firmware` list, every GPU's firmware: most of the image, and
//! a block too large for some firmware to hand the boot loader. Simurvan's
//! fallback adds instead the drivers of the display devices this machine
//! has ([`display_modules`], through the `simurvan-kms` hook), so it still
//! reaches the disk and types on any machine (every storage and input
//! driver stays) while carrying firmware only for GPUs that are here.
//!
//! A display device is a PCI device of class `0x03` (VGA, XGA, 3D or other
//! display controller). Its driver's module is the one bound to it now:
//! the driver this machine really uses (Simurvan's own builds run on this
//! machine, the installer's on the live system of the same hardware). A
//! driver built into the kernel has no module and needs nothing; a device
//! no driver took has nothing to add, and the boot screen still draws on
//! the firmware's framebuffer through the built-in simpledrm.

use std::collections::BTreeSet;
use std::path::Path;

/// The PCI class of display controllers (`class` in sysfs, the top byte).
const DISPLAY_CLASS: u32 = 0x03;

/// GPU drivers whose firmware is what makes an unfiltered fallback large.
/// The fallback fact ([`crate::state`]) reports a fallback image that holds
/// one of these for a GPU this machine does not have.
pub const FIRMWARE_DRIVERS: [&str; 5] = ["amdgpu", "i915", "nouveau", "radeon", "xe"];

/// Whether a sysfs `class` value (`0x030000`) is a display controller.
fn is_display(class: &str) -> bool {
    class
        .trim()
        .strip_prefix("0x")
        .and_then(|h| u32::from_str_radix(h, 16).ok())
        .is_some_and(|c| c >> 16 == DISPLAY_CLASS)
}

/// The modules of the drivers bound to the display devices of the machine
/// under `root` (its `sys/bus/pci/devices`), by the kernel's name (dashes as
/// underscores), sorted. Empty when sysfs cannot be read.
pub fn display_modules(root: &Path) -> BTreeSet<String> {
    let Ok(list) = std::fs::read_dir(root.join("sys/bus/pci/devices")) else {
        return BTreeSet::new();
    };
    list.flatten()
        .map(|e| e.path())
        .filter(|dev| is_display(&std::fs::read_to_string(dev.join("class")).unwrap_or_default()))
        .filter_map(|dev| {
            let link = std::fs::read_link(dev.join("driver/module")).ok()?;
            Some(crate::input::norm(&link.file_name()?.to_string_lossy()))
        })
        .collect()
}

/// The GPU drivers among [`FIRMWARE_DRIVERS`] that an initramfs listing
/// (`lsinitcpio -l`) holds although `present` (this machine's display
/// modules) does not name them: firmware for GPUs that are not here.
pub fn foreign_drivers(listing: &str, present: &BTreeSet<String>) -> Vec<&'static str> {
    FIRMWARE_DRIVERS
        .iter()
        .copied()
        .filter(|d| !present.contains(*d))
        .filter(|d| {
            listing.lines().any(|l| {
                l.contains("/kernel/drivers/gpu/drm/")
                    && l.rsplit('/')
                        .next()
                        .and_then(|f| f.split_once(".ko"))
                        .is_some_and(|(stem, _)| crate::input::norm(stem) == *d)
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    /// A PCI device in a fake sysfs: its class and, when bound, its driver
    /// (`builtin` for a driver with no module).
    fn device(root: &Path, slot: &str, class: &str, driver: Option<&str>) -> Option<()> {
        let devices = root.join("sys/devices/pci0000:00");
        let dev = devices.join(slot);
        std::fs::create_dir_all(&dev).ok()?;
        std::fs::write(dev.join("class"), format!("{class}\n")).ok()?;
        if let Some(d) = driver {
            let drv = root.join("sys/bus/pci/drivers").join(d);
            std::fs::create_dir_all(&drv).ok()?;
            if d != "builtin" {
                let module = root.join("sys/module").join(d);
                std::fs::create_dir_all(&module).ok()?;
                symlink(&module, drv.join("module")).ok()?;
            }
            symlink(&drv, dev.join("driver")).ok()?;
        }
        let bus = root.join("sys/bus/pci/devices");
        std::fs::create_dir_all(&bus).ok()?;
        symlink(&dev, bus.join(slot)).ok()
    }

    #[test]
    fn only_bound_display_devices_count() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        for (slot, class, driver) in [
            // An AMD GPU and its HDMI audio function.
            ("0000:03:00.0", "0x030000", Some("amdgpu")),
            ("0000:03:00.1", "0x040300", Some("snd_hda_intel")),
            // A hybrid laptop's second GPU, a 3D controller.
            ("0000:01:00.0", "0x030200", Some("nouveau")),
            // A display device no driver took, and one built in.
            ("0000:04:00.0", "0x038000", None),
            ("0000:05:00.0", "0x030000", Some("builtin")),
            // A network card and an NVMe disk: not displays.
            ("0000:02:00.0", "0x020000", Some("r8169")),
            ("0000:06:00.0", "0x010802", Some("nvme")),
        ] {
            assert!(device(r, slot, class, driver).is_some(), "{slot}");
        }
        let got: Vec<String> = display_modules(r).into_iter().collect();
        assert_eq!(got, vec!["amdgpu".to_owned(), "nouveau".to_owned()]);
    }

    #[test]
    fn a_dashed_module_is_named_as_the_kernel_names_it() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        assert!(device(t.path(), "0000:00:02.0", "0x030000", Some("virtio-gpu")).is_some());
        let got: Vec<String> = display_modules(t.path()).into_iter().collect();
        assert_eq!(got, vec!["virtio_gpu".to_owned()]);
    }

    #[test]
    fn no_sysfs_means_no_modules() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        assert_eq!(display_modules(t.path()), BTreeSet::new());
    }

    #[test]
    fn classes_are_read_as_numbers() {
        assert!(is_display("0x030000\n"));
        assert!(is_display("0x030200"));
        assert!(is_display("0x038000"));
        assert!(!is_display("0x040300"));
        assert!(!is_display("0x003000"));
        assert!(!is_display("030000"));
        assert!(!is_display(""));
    }

    #[test]
    fn a_fallback_with_other_gpus_drivers_is_found() {
        let listing = "\
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/i915/i915.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/ttm/ttm.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst
usr/lib/firmware/amdgpu/navi10_me.bin.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/net/xen-netfront.ko.zst
";
        let amd: BTreeSet<String> = ["amdgpu".to_owned()].into();
        assert_eq!(foreign_drivers(listing, &amd), vec!["i915"]);
        let vm: BTreeSet<String> = ["bochs".to_owned()].into();
        assert_eq!(foreign_drivers(listing, &vm), vec!["amdgpu", "i915"]);
        let filtered = "usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst\n";
        assert_eq!(foreign_drivers(filtered, &vm), Vec::<&str>::new());
        // A file that only starts like a driver's name is not that driver.
        let lookalike = "usr/lib/modules/k/kernel/drivers/gpu/drm/xe/xe_helper.ko.zst\n";
        assert_eq!(foreign_drivers(lookalike, &vm), Vec::<&str>::new());
    }
}
