/*
 * The two x64 idle waits that only an interrupt ends (Tarwin sections 12.7
 * and 26.1; decisions PW-095 and PW-096): HLT, and the read of an ACPI
 * processor-control I/O port.
 *
 * The file is empty for hosted x64 tools (Linux, macOS and Windows define
 * their host OS macros); the freestanding x64 kernel build has no host-OS
 * macro and therefore emits the routines.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.text

/* void tarwin_power_x64_halt(uint64_t flags)
 *
 * The caller has RFLAGS.IF clear and gets it back clear. STI takes effect
 * after the instruction that follows it, so no interrupt is recognized
 * between the two: one that became pending at any time since the caller
 * masked interrupts is recognized with HLT executed, ends it at once, and
 * is taken here before CLI. An interrupt cannot arrive and leave the
 * CPU halted with nothing to end the halt. Bit 1 of `flags` overwrites the
 * CPU's buffers (VERW) as the last thing before the wait, for CPUs whose
 * idle logical processor hands its buffer entries to the sibling. No
 * register a caller holds across a call is changed.
 */
.balign 16
.globl tarwin_power_x64_halt
.type tarwin_power_x64_halt, @function
tarwin_power_x64_halt:
    endbr64
    test $2, %edi
    jz 1f
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    verw (%rsp)
    pop %rax
1:  sti
    hlt
    cli
    ret
.size tarwin_power_x64_halt, . - tarwin_power_x64_halt

/* void tarwin_power_x64_port_idle(uint64_t flags, uint64_t port,
 *                                 uint64_t settle)
 *
 * Reads one byte from the processor-control port `port`: the chipset stops
 * the processor in the state the port names until an interrupt is pending.
 * RFLAGS.IF is clear throughout, so that interrupt stays pending for the
 * caller. Bit 1 of `flags` is as for tarwin_power_x64_halt. With bit 2,
 * four bytes are then read from the port `settle`, a read with no effect:
 * the stop may be asserted a few instructions after the first read, and
 * this gives it instructions that are not the caller's.
 */
.balign 16
.globl tarwin_power_x64_port_idle
.type tarwin_power_x64_port_idle, @function
tarwin_power_x64_port_idle:
    endbr64
    mov %edx, %ecx
    test $2, %edi
    jz 1f
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    verw (%rsp)
    pop %rax
1:  mov %esi, %edx
    in (%dx), %al
    test $4, %edi
    jz 2f
    mov %ecx, %edx
    in (%dx), %eax
2:  ret
.size tarwin_power_x64_port_idle, . - tarwin_power_x64_port_idle

#endif

#if defined(__ELF__)
/* Nothing here needs an executable stack; without this note a hosted link
 * of the empty file would ask for one. */
.section .note.GNU-stack,"",%progbits
#endif
