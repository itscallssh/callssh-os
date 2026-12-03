| GPU case | result | outcome | renderer | seconds |
|---|---|---|---|---|
| watchdog | PASS | fallback by its test file: the text login, then the greeter in software drew | - | 119 |
| vmware | PASS | fallback: vmwgfx refuses QEMU's device, the text login; boot 2 (standard VGA, the software set) drew | the apps in software: Mesa with LIBGL_ALWAYS_SOFTWARE gives pci id for fd 3: 1234:1111, driver (null) | 70 |
| std | PASS | drew | pci id for fd 3: 1234:1111, driver (null) | 58 |
| virtio-vga | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card1; GPU: virtio-pci 0x1af4:0x1050 | 55 |
| virtio-gpu-pci | PASS | drew | llvmpipe (LLVM 23.1.5, 256 bits) (OpenGL ES 3.2 Mesa 26.3.1-arch1.3) on /dev/dri/card0; GPU: virtio-pci 0x1af4:0x1050 | 58 |
| qxl-vga | FAIL | did not draw as it should | pci id for fd 3: 1b36:0100, driver (null) | 60 |
| bochs-display | PASS | drew | pci id for fd 3: 1234:1111, driver (null) | 60 |
