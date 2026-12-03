| GPU case | result | outcome | renderer | seconds |
|---|---|---|---|---|
| watchdog | PASS | fallback by its test file: the text login, then the greeter in software drew | - | 114 |
| vmware | PASS | fallback: vmwgfx refuses QEMU's device, the text login; boot 2 (standard VGA, the software set) drew | the apps in software: Mesa with LIBGL_ALWAYS_SOFTWARE gives llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3); Qt Quick's software backend; GTK's cairo | 66 |
| std | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: bochs-drm 0x1234:0x1111 | 55 |
| virtio-vga | FAIL | did not draw as it should | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card1; GPU: virtio-pci 0x1af4:0x1050 | 72 |
| virtio-gpu-pci | FAIL | did not draw as it should | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: virtio-pci 0x1af4:0x1050 | 70 |
| qxl-vga | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card1; GPU: qxl 0x1b36:0x0100 | 53 |
| bochs-display | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: bochs-drm 0x1234:0x1111 | 53 |
