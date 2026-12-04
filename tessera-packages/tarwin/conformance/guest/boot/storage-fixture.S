// The NIST CAVP XTSGenAES256 vectors the Storage suite's encryption case
// reproduces on the machine with each cipher. build.sh names the directory
// of TRFS's external-reference vectors with -I; the bytes are read-only data
// of the guest.
    .section .rodata.storage_fixture, "a"
    .balign 16
    .global guest_storage_xts_vectors
guest_storage_xts_vectors:
    .incbin "XTSGenAES256-DataUnitSeqNo.rsp"
    .global guest_storage_xts_vectors_end
guest_storage_xts_vectors_end:
    .byte 0
