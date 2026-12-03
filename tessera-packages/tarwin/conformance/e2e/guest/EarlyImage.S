// Stand-in for the early members of a boot set (tessera.init,
// devicekit.manager, LibTessera, the boot storage driver) on every
// architecture. tarboot checks that each is a native image of its role and
// measures it; nothing runs them, since the composed kernel starts no process
// yet. The tree builds none of them as boot-set images.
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
1:      hlt
        jmp     1b
#else
#error "no early stand-in for this architecture"
#endif
