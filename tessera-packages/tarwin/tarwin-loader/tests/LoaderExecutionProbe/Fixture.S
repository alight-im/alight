/* The signed image under test, its signed dependency framework and the
 * pinned root certificate, as read-only bytes of the probe. */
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

/* The repository-signed executable carries the ProbeLib dependency closure.
 * On x64 and rv64 it is the same image as probe_image; on aarch64 probe_image
 * remains the independently signed interoperability image. */
.balign 16
.globl probe_closure_image
probe_closure_image:
    .incbin "closure.elf"
.globl probe_closure_image_end
probe_closure_image_end:
.balign 8
.globl probe_closure_image_bytes
probe_closure_image_bytes:
    .quad probe_closure_image_end - probe_closure_image
.globl probe_closure_root
probe_closure_root:
    .incbin "closure-root.der"
probe_closure_root_end:
.balign 8
.globl probe_closure_root_bytes
probe_closure_root_bytes:
    .quad probe_closure_root_end - probe_closure_root

.balign 16
.globl probe_library
probe_library:
    .incbin "library.elf"
.globl probe_library_end
probe_library_end:
.balign 8
.globl probe_library_bytes
probe_library_bytes:
    .quad probe_library_end - probe_library
