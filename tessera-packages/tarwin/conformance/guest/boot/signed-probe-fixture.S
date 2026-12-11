// The compiler-signed native probe fixture. `probe-signed.wire` is the
// canonical ELF image immediately followed by its detached hybrid signature:
// the exact byte string `Probe.attach` copies. `probe-signed.keys` is the
// compile service's concatenated Ed25519 and ML-DSA-65 public identity in
// verification order. Both are emitted for the target architecture by
// build.sh.

    .section .rodata.signed_probe_wire, "a"
    .balign 16
    .global guest_signed_probe_wire
guest_signed_probe_wire:
    .incbin "probe-signed.wire"
    .global guest_signed_probe_wire_end
guest_signed_probe_wire_end:

    .section .rodata.signed_probe_keys, "a"
    .balign 16
    .global guest_signed_probe_keys
guest_signed_probe_keys:
    .incbin "probe-signed.keys"
    .global guest_signed_probe_keys_end
guest_signed_probe_keys_end:
