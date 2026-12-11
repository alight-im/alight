/* What the kernel half needs of the machine for the shared time page
 * (Tarwin.md sections 10.4 and 17.1) beyond the user-trap probe's boot code:
 * the grant that lets the unprivileged mode read the counter, what tells the
 * counter's frequency, and a page of kernel memory to publish from.
 */
#if defined(__aarch64__)
    .text
/* void probe_counter_grant(void): CNTKCTL_EL1.EL0VCTEN. The probe machine
 * is one identity-mapped memory without privileged-access isolation: the
 * backing store of the memory-object pool is memory of the process image's
 * range, and the kernel reaches it directly, so PAN stays clear. */
    .globl probe_counter_grant
probe_counter_grant:
    mrs x9, cntkctl_el1
    orr x9, x9, #2
    msr cntkctl_el1, x9
    mrs x9, sctlr_el1
    bic x9, x9, #(1 << 22)
    msr sctlr_el1, x9
    isb
    ret
/* uint64_t probe_counter_frequency(void): the firmware states it. */
    .globl probe_counter_frequency
probe_counter_frequency:
    mrs x0, cntfrq_el0
    ret
    .globl probe_clock_page
probe_clock_page:
    adrp x0, clock_page
    add x0, x0, :lo12:clock_page
    ret
    .globl probe_memory_region
probe_memory_region:
    adrp x0, memory_region
    add x0, x0, :lo12:memory_region
    ret
#elif defined(__x86_64__)
    .text
/* void probe_counter_grant(void): CR4.TSD clear, so RDTSC runs in ring 3,
 * and CR4.FSGSBASE set, so the process can establish the control block its
 * trace writer reads back. CR4.SMAP and CR4.SMEP stay clear with them: the
 * probe machine is one identity-mapped memory without privileged-access
 * isolation, and the kernel reaches the memory-object backing store of the
 * process image's range directly. */
    .globl probe_counter_grant
probe_counter_grant:
    mov %cr4, %rax
    and $~(4 | (1 << 20) | (1 << 21)), %rax
    /* CR4.FSGSBASE lets the process establish its TCB for the trace-token
     * probe without adding a thread-control call to this one-thread machine. */
    or $(1 << 16), %rax
    mov %rax, %cr4
    ret
/* uint64_t probe_port_in(uint64_t port); void probe_port_out(port, value):
 * the interval timer the kernel half measures the counter against. */
    .globl probe_port_in
probe_port_in:
    mov %edi, %edx
    xor %eax, %eax
    inb %dx, %al
    ret
    .globl probe_port_out
probe_port_out:
    mov %edi, %edx
    mov %esi, %eax
    outb %al, %dx
    ret
    .globl probe_clock_page
probe_clock_page:
    lea clock_page(%rip), %rax
    ret
    .globl probe_memory_region
probe_memory_region:
    lea memory_region(%rip), %rax
    ret
#elif defined(__riscv)
    .text
/* void probe_counter_grant(void): scounteren.TM, and sstatus.SUM set:
 * the probe machine is one identity-mapped memory without
 * privileged-access isolation, and the kernel reaches the memory-object
 * backing store of the process image's range directly. */
    .globl probe_counter_grant
probe_counter_grant:
    li t0, 2
    csrs scounteren, t0
    li t0, 1 << 18
    csrs sstatus, t0
    ret
    .globl probe_clock_page
probe_clock_page:
    la a0, clock_page
    ret
    .globl probe_memory_region
probe_memory_region:
    la a0, memory_region
    ret
#endif

    .section .bss.clock_page, "aw", %nobits
    .balign 4096
clock_page:
    .space 12288

/* The memory-object probe region: the first 16 pages are the backing store
 * the kernel's memory-object space hands out; the 64 KiB behind them hold
 * the space's fixed records, the composition and the process's address
 * space. Page aligned because the backing must be. */
    .section .bss.memory_region, "aw", %nobits
    .balign 4096
memory_region:
    .space 131072
