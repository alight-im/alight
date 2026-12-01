#ifndef TARWIN_ARCH_AARCH64_ASM_H
#define TARWIN_ARCH_AARCH64_ASM_H

#include <stdint.h>

/* Boot entry and vector table symbols.  The composition supplies
 * tarwin_kernel_bootstrap and tarwin_aarch64_exception_dispatch. */
extern uint8_t tarwin_aarch64_boot_stack_bottom[];
extern uint8_t tarwin_aarch64_boot_stack_top[];
void tarwin_aarch64_kernel_entry(void);
void tarwin_aarch64_thread_entry(void);
void tarwin_aarch64_vectors(void);

/* Machine contexts and first user-thread entry.  Addresses are integer facts
 * because these primitives cross translation regimes before Swift objects exist. */
uint64_t tarwin_aarch64_context_init(uint64_t storage, uint64_t stackTop, uint64_t entry, uint64_t argument);
void tarwin_aarch64_context_switch(uint64_t save, uint64_t restore);
uint64_t tarwin_aarch64_install_exception_vectors(uint64_t table);
void tarwin_aarch64_eret_frame(uint64_t frame, uint64_t kernelStackTop);

/* Expected-fault user copies and their exact fixup-boundary symbols. */
uint64_t tarwin_aarch64_ldtr8(uint64_t address, uint64_t out);
uint64_t tarwin_aarch64_sttr8(uint64_t address, uint64_t value);
void tarwin_aarch64_ldtr8_access(void);
void tarwin_aarch64_ldtr8_fixup(void);
void tarwin_aarch64_sttr8_access(void);
void tarwin_aarch64_sttr8_fixup(void);

/* PSCI and validated translation-root transitions. */
uint64_t tarwin_psci_smc(uint64_t fid, uint64_t a, uint64_t b, uint64_t c);
uint32_t tarwin_w1_switch_user_root(uint64_t user, uint64_t host);
uint32_t tarwin_w1_switch_guarded_root(uint64_t user, uint64_t host);
uint32_t tarwin_w1_check_host_write(uint64_t root, uint64_t virtualAddress, uint64_t physical);

/* Interrupt masking, per-CPU state, identity and the architectural counter. */
uint64_t tarwin_aarch64_daif_mask(void);
uint64_t tarwin_aarch64_daif_read(void);
void tarwin_aarch64_daif_write(uint64_t value);
uint64_t tarwin_aarch64_read_percpu_base(void);
void tarwin_aarch64_write_percpu_base(uint64_t value);
uint64_t tarwin_aarch64_read_mpidr(void);
uint64_t tarwin_aarch64_read_cntfrq(void);
uint64_t tarwin_aarch64_read_cntvct(void);
void tarwin_aarch64_read_id_registers(uint64_t out12Words);

/* EL2 control state.  Complete values are constructed and validated in Swift. */
uint64_t tarwin_aarch64_read_hcr(void);
void tarwin_aarch64_write_hcr(uint64_t value);
uint64_t tarwin_aarch64_read_cptr(void);
void tarwin_aarch64_write_cptr(uint64_t value);
uint64_t tarwin_aarch64_read_sctlr(void);
void tarwin_aarch64_write_sctlr(uint64_t value);
void tarwin_aarch64_write_tcr(uint64_t value);
void tarwin_aarch64_write_mair(uint64_t value);
void tarwin_aarch64_set_pan(void);

/* Stage-one TLB invalidation.  x0 is the ArmTlbiOp encoding and x1 its
 * validated operand; the result is nonzero when the operation was known. */
uint64_t tarwin_aarch64_tlbi(uint64_t operation, uint64_t operand);

/* GICv3 CPU-interface primitives. */
uint64_t tarwin_aarch64_icc_read_iar1(void);
void tarwin_aarch64_icc_write_eoir1(uint64_t value);
void tarwin_aarch64_icc_write_dir(uint64_t value);
void tarwin_aarch64_icc_write_pmr(uint64_t value);
void tarwin_aarch64_icc_write_bpr1(uint64_t value);
void tarwin_aarch64_icc_write_igrpen1(uint64_t value);
uint64_t tarwin_aarch64_icc_read_igrpen1(void);
void tarwin_aarch64_icc_write_sgi1r(uint64_t value);
uint64_t tarwin_aarch64_icc_read_sre_el2(void);
void tarwin_aarch64_icc_write_sre_el2(uint64_t value);
void tarwin_aarch64_icc_write_ctlr_el1(uint64_t value);

/* Volatile memory-mapped I/O.  Each width is exactly one architected access;
 * the primitives carry system-domain ordering barriers at their boundaries. */
uint8_t tarwin_aarch64_mmio_load8(uint64_t address);
uint16_t tarwin_aarch64_mmio_load16(uint64_t address);
uint32_t tarwin_aarch64_mmio_load32(uint64_t address);
uint64_t tarwin_aarch64_mmio_load64(uint64_t address);
void tarwin_aarch64_mmio_store8(uint64_t address, uint8_t value);
void tarwin_aarch64_mmio_store16(uint64_t address, uint16_t value);
void tarwin_aarch64_mmio_store32(uint64_t address, uint32_t value);
void tarwin_aarch64_mmio_store64(uint64_t address, uint64_t value);
void tarwin_aarch64_mmio_order(void);
void tarwin_aarch64_mmio_sync(void);

/* Scheduler and spin-wait hints. */
void tarwin_aarch64_wfi(void);
void tarwin_aarch64_sev(void);
void tarwin_aarch64_pause(void);

#endif
