#ifndef TARWIN_SCHED_PORTS_ASM_H
#define TARWIN_SCHED_PORTS_ASM_H

#include <stdint.h>

/* The aarch64 floating-point status register (FPSR). */
uint64_t tarwin_sched_ports_fpsr_read(void);
void tarwin_sched_ports_fpsr_write(uint64_t value);

#endif
