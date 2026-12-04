#ifndef TARWIN_SECURITY_PORTS_ASM_H
#define TARWIN_SECURITY_PORTS_ASM_H

#include <stdint.h>

uint64_t tarwin_security_aarch64_read_por(void);
void tarwin_security_aarch64_write_por(uint64_t value);

#endif
