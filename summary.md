| GPU case | result | outcome | renderer | seconds |
|---|---|---|---|---|
| watchdog | PASS | fallback by its test file: the text login, then the greeter in software drew | - | 111 |
| vmware | PASS | fallback: vmwgfx refuses QEMU's device, the text login; boot 2 (standard VGA, the software set) drew | the apps in software (LIBGL_ALWAYS_SOFTWARE: Mesa's software rasterizer; Qt Quick's software backend; GTK's cairo); boot 2's Hyprland on the standard VGA: not named in Hyprland's log | 65 |
| std | PASS | drew | not named in Hyprland's log; GPU: bochs-drm 0x1234:0x1111 | 51 |
| virtio-vga | FAIL | did not draw as it should | Renderer: EXT_create_context_robustness supported, requesting lose on reset; GPU: virtio-pci 0x1af4:0x1050 | 51 |
| virtio-gpu-pci | FAIL | did not draw as it should | Renderer: EXT_create_context_robustness supported, requesting lose on reset; GPU: virtio-pci 0x1af4:0x1050 | 53 |
| qxl-vga | FAIL | did not draw as it should | - | 0 |
| bochs-display | PASS | drew | not named in Hyprland's log; GPU: bochs-drm 0x1234:0x1111 | 51 |
