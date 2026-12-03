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
