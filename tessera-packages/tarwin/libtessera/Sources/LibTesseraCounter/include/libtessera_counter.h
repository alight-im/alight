// The architectural counter the kernel time page is calibrated against
// (Tarwin.md section 17.1), read from user mode and ordered after the loads
// that precede the call: CNTVCT_EL0 after `isb` on aarch64, the invariant
// TSC after `lfence` on x64, `time` on rv64.
#ifndef LIBTESSERA_COUNTER_H
#define LIBTESSERA_COUNTER_H
unsigned long long libtessera_tarwin_counter(void);
#endif
