/*
 * The aarch64 floating-point status register, for the lazy vector port
 * (Tarwin section 12.10 rule 3).  Entering or leaving SME's streaming mode
 * resets FPSR, so a switch to a thread that is in streaming mode carries
 * the thread's status across the mode change.  Reading and writing a
 * system register uses no vector register.  Empty for every other target
 * and for host tools.
 */
#if defined(__aarch64__) && !defined(__linux__) && !defined(__APPLE__)

.arch armv8.5-a

.text
.balign 16
.globl tarwin_sched_ports_fpsr_read
.type tarwin_sched_ports_fpsr_read, %function
tarwin_sched_ports_fpsr_read:
    bti c
    mrs x0, fpsr
    ret

.balign 16
.globl tarwin_sched_ports_fpsr_write
.type tarwin_sched_ports_fpsr_write, %function
tarwin_sched_ports_fpsr_write:
    bti c
    msr fpsr, x0
    ret

#endif

/*
 * Cross-domain read ordering for paravirtual steal-time consistent-copy
 * reads.  These instructions are unprivileged and are emitted for each
 * freestanding kernel target; hosted builds neither instantiate the
 * production barrier types nor need this ELF-only assembly interface.
 */
#if !defined(__linux__) && !defined(__APPLE__)
#if defined(__aarch64__)
.text
.balign 16
.globl tarwin_sched_ports_paravirtual_read_barrier
.type tarwin_sched_ports_paravirtual_read_barrier, %function
tarwin_sched_ports_paravirtual_read_barrier:
    dmb sy
    ret
#elif defined(__riscv) && (__riscv_xlen == 64)
.text
.balign 4
.globl tarwin_sched_ports_paravirtual_read_barrier
.type tarwin_sched_ports_paravirtual_read_barrier, %function
tarwin_sched_ports_paravirtual_read_barrier:
    fence rw, rw
    ret
#elif defined(__x86_64__)
.text
.balign 16
.globl tarwin_sched_ports_paravirtual_read_barrier
.type tarwin_sched_ports_paravirtual_read_barrier, @function
tarwin_sched_ports_paravirtual_read_barrier:
    lfence
    ret
#endif
#endif
