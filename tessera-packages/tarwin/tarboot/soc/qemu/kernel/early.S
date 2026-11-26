// Stand-in for the early images of a boot set in the boot-path test
// (tessera.init, devicekit.manager, LibTessera, the boot storage driver).
// tarboot checks that each is a native image of its role and measures it; it
// never runs them, and the test kernel starts nothing. The real images are
// built by their own packages.
        .section .text.startup, "ax"
        .globl  _start
_start:
#if defined(__aarch64__)
1:      wfe
        b       1b
#elif defined(__riscv)
1:      wfi
        j       1b
#elif defined(__x86_64__)
        endbr64
1:      hlt
        jmp     1b
#endif
