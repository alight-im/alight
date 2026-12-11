// The compiled probes the Probes cases enter natively. build.sh has
// `tarwin-probe-build` compile, verify and link each probe under probes/ for
// this architecture and names the directory holding the results with -I:
// `probe-<name>.bin` is the probe's text and `probe-<name>.inc` gives its
// entry offset and its verified worst-case cost. The texts are read-only
// data of the guest, copied below a helper vector before they run; the table
// names them in the order `ProbesNative.swift` indexes them by.
    .macro  probe name
    .section .rodata.probe_fixture, "a"
    .balign 16
1:  .incbin "probe-\name\().bin"
2:
    .section .rodata.probe_table, "a"
    .quad   1b, 2b
    .include "probe-\name\().inc"
    .endm

    .section .rodata.probe_table, "a"
    .balign 8
    .global guest_probe_table
guest_probe_table:
    probe   tally
    probe   guard
    probe   route
    probe   deliver
    probe   tracepoint
    probe   entry
    probe   exit
    probe   scheduler
    probe   sysenter
    probe   sysexit
    probe   block
    probe   file
    probe   audit
    probe   trivial
    probe   wide

    // void guest_probe_sync_text(start, bytes): make instructions stored at
    // [start, start + bytes) the ones that execute there.
    .text
    .balign 16
    .global guest_probe_sync_text
guest_probe_sync_text:
#if defined(__aarch64__)
    add     x1, x0, x1
1:  ic      ivau, x0
    add     x0, x0, #4
    cmp     x0, x1
    b.lo    1b
    dsb     ish
    isb
    ret
#elif defined(__riscv)
    fence.i
    ret
#else
    ret
#endif
