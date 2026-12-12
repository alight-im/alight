// The architectural counter the kernel time page is calibrated against
// (Tarwin.md section 17.1), read from user mode and ordered against the
// time-page loads on both sides of the sample: DSB/ISB around CNTVCT_EL0 on
// aarch64, LFENCE around the invariant TSC read on x64 and full IORW fences
// around `time` on rv64.
#ifndef LIBTESSERA_COUNTER_H
#define LIBTESSERA_COUNTER_H
unsigned long long libtessera_tarwin_counter(void);
// The calling thread's Tarwin thread-pointer token: TPIDR_EL0 on aarch64,
// the control block's invariant self pointer through FS on x64 and tp on
// rv64. It is the opaque per-thread identity a user trace writer compares.
unsigned long long libtessera_tarwin_thread_pointer(void);
#endif
