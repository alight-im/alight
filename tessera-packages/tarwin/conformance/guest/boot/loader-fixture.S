// The signed native image the Loader and code signing cases judge, and the
// root certificate those cases pin as their only trust anchor. build.sh takes
// both out of the loader's interoperability boot set and names their
// directory with -I; the bytes are read-only data of the guest.
    .section .rodata.loader_fixture, "a"
    .balign 16
    .global guest_loader_image
guest_loader_image:
    .incbin "loader-image.elf"
    .global guest_loader_image_end
guest_loader_image_end:
    .balign 16
    .global guest_loader_root
guest_loader_root:
    .incbin "loader-root.der"
    .global guest_loader_root_end
guest_loader_root_end:
