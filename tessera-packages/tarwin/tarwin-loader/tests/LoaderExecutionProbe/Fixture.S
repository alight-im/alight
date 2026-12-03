/* The signed image under test and the pinned root certificate, as read-only
 * bytes of the probe. */
.section .rodata
.balign 16
.globl probe_image
probe_image:
    .incbin "init.elf"
.globl probe_image_end
probe_image_end:
.balign 8
.globl probe_image_bytes
probe_image_bytes:
    .quad probe_image_end - probe_image
.globl probe_root
probe_root:
    .incbin "root.der"
probe_root_end:
.balign 8
.globl probe_root_bytes
probe_root_bytes:
    .quad probe_root_end - probe_root
