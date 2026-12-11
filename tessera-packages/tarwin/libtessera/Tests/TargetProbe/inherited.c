// What the process is started with beyond its first handle. The boot code
// hands over one handle name in a register; the kernel half leaves the name
// of the process's job handle in the image header's verdict word, where it
// stays until the process reports.
extern const volatile unsigned long long probe_image_header[];

unsigned long long probe_inherited_job(void) { return probe_image_header[3]; }

// Where the image is mapped. The kernel half publishes the time page at a
// distance from it that both halves know.
unsigned long long probe_image_address(void) { return (unsigned long long)probe_image_header; }

// Establish the probe process's one thread control block. A real runtime
// uses Thread.setTlsBase where the machine needs kernel mediation; this
// single-thread machine's harness uses the user-accessible architectural
// register directly so the no-entry trace token has exactly the value the
// kernel preserves across later system calls.
void probe_set_thread_pointer(unsigned long long value) {
#if defined(__aarch64__)
    __asm__ volatile("msr tpidr_el0, %0" : : "r"(value) : "memory");
#elif defined(__x86_64__)
    __asm__ volatile("wrfsbase %0" : : "r"(value) : "memory");
#elif defined(__riscv) && __riscv_xlen == 64
    __asm__ volatile("mv tp, %0" : : "r"(value) : "memory");
#endif
}
