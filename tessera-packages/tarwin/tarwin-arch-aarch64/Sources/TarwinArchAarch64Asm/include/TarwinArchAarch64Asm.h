#ifndef TARWIN_ARCH_AARCH64_ASM_H
#define TARWIN_ARCH_AARCH64_ASM_H

#include <stdint.h>

/* Boot entry and vector table symbols.  The composition supplies
 * tarwin_kernel_bootstrap, tarwin_aarch64_exception_dispatch and
 * tarwin_aarch64_thread_work.
 *
 * void tarwin_aarch64_exception_dispatch(uint64_t frame, uint64_t slot) runs
 * on the per-CPU exception stack and returns on it: it never sleeps and never
 * switches threads.
 *
 * void tarwin_aarch64_thread_work(uint64_t frame, uint64_t slot) runs on the
 * interrupted thread's own kernel stack, off the exception stack, with
 * interrupts masked. The exit path calls it when the outermost exception of
 * this CPU returns while the per-CPU thread-work word is nonzero and the
 * interrupted code was user code or kernel code with IRQs unmasked. It may
 * unmask interrupts, sleep and switch threads; it returns, with interrupts
 * in any state, when the frame is to be resumed. It clears the word.
 *
 * The exit path knows only PSTATE.I. A kernel thread that disabled
 * preemption another way (a preemption count, the GIC priority mask of an
 * interrupt-masking lock) can still take a synchronous exception or a
 * pseudo-NMI, and thread work is then called for it: the function checks
 * that state itself and returns without sleeping or switching. The code that
 * re-enables preemption runs the deferred work. */
extern uint8_t tarwin_aarch64_boot_stack_bottom[];
extern uint8_t tarwin_aarch64_boot_stack_top[];
/* Boot CPU kernel PAC keys in storage order APIA, APIB, APDA, APDB, APGA
 * (low word then high word), derived from the TBIB entropy seed by the entry
 * shim.  Composition copies them into every secondary CPU's handoff. */
extern uint8_t tarwin_aarch64_pac_key_storage[];
void tarwin_aarch64_kernel_entry(void);
void tarwin_aarch64_secondary_entry(void);
void tarwin_aarch64_thread_entry(void);
void tarwin_aarch64_vectors(void);

/* Machine contexts and first user-thread entry.  Addresses are integer facts
 * because these primitives cross translation regimes before Swift objects exist. */
uint64_t tarwin_aarch64_context_init(uint64_t storage, uint64_t stackTop, uint64_t entry, uint64_t argument, uint64_t shadowStackPointer);
void tarwin_aarch64_context_switch(uint64_t save, uint64_t restore);
void tarwin_aarch64_context_switch_process(uint64_t save, uint64_t restore);
void tarwin_aarch64_context_switch_gcs(uint64_t save, uint64_t restore);
void tarwin_aarch64_context_switch_process_gcs(uint64_t save, uint64_t restore);
/* Zero on refusal; does not return once the guarded control stack is on. */
uint64_t tarwin_aarch64_gcs_enter(uint64_t threadPointer, uint64_t exceptionPointer, uint64_t continuation, uint64_t argument, uint64_t stackTop);
uint64_t tarwin_aarch64_install_exception_vectors(uint64_t table);
void tarwin_aarch64_eret_frame(uint64_t frame, uint64_t kernelStackTop);

/* Exact ordinary floating-point/vector copies used inside the scheduler's
 * @KernelFloatingPoint bracket. Storage is 16-byte aligned and 528 bytes. */
void tarwin_aarch64_fp_save(uint64_t storage);
void tarwin_aarch64_fp_restore(uint64_t storage);
/* FPCR and FPSR at their reset meaning: what kernel floating-point code
 * runs under once the bracket has saved the interrupted state. */
void tarwin_aarch64_fp_kernel_defaults(void);

/* Lazy non-streaming SVE z/p/FFR copies. Valid only after machine-wide SVE
 * evidence and while the composition knows the lane is not in streaming mode.
 * Storage is 16-byte aligned; its required size is the dynamic layout
 * 64 + 32*vl + 17*(vl/8), where vl is the current vector length in bytes. */
uint64_t tarwin_aarch64_sve_vector_length(void);
uint64_t tarwin_aarch64_sve_save(uint64_t storage, uint64_t count);
uint64_t tarwin_aarch64_sve_restore(uint64_t storage, uint64_t count);

/* Lazy SME copies. SVCR carries only architectural SM/ZA bits. Streaming
 * z/p storage is 64 + 32*svl + 16*(svl/8) bytes; ZA/ZT storage is
 * 128 + svl*svl bytes. Valid only after machine-wide SME2 evidence and the
 * mode/control evidence documented beside the assembly primitives. */
uint64_t tarwin_aarch64_sme_svcr_read(void);
uint64_t tarwin_aarch64_sme_svcr_write(uint64_t value);
uint64_t tarwin_aarch64_streaming_sve_vector_length(void);
uint64_t tarwin_aarch64_streaming_sve_save(uint64_t storage, uint64_t count);
uint64_t tarwin_aarch64_streaming_sve_restore(uint64_t storage, uint64_t count);
uint64_t tarwin_aarch64_sme_za_save(uint64_t storage, uint64_t count);
uint64_t tarwin_aarch64_sme_za_restore(uint64_t storage, uint64_t count);

/* Expected-fault user copies and their exact fixup-boundary symbols. */
uint64_t tarwin_aarch64_ldtr8(uint64_t address, uint64_t out);
uint64_t tarwin_aarch64_sttr8(uint64_t address, uint64_t value);
uint64_t tarwin_aarch64_copyin(uint64_t kernelDestination, uint64_t userSource, uint64_t count);
uint64_t tarwin_aarch64_copyout(uint64_t userDestination, uint64_t kernelSource, uint64_t count);
void tarwin_aarch64_ldtr8_access(void);
void tarwin_aarch64_ldtr8_fixup(void);
void tarwin_aarch64_sttr8_access(void);
void tarwin_aarch64_sttr8_fixup(void);
void tarwin_aarch64_copyin_head_access(void);
void tarwin_aarch64_copyin_chunk_access(void);
void tarwin_aarch64_copyin_tail_access(void);
void tarwin_aarch64_copyin_byte_access(void);
void tarwin_aarch64_copyin_fixup(void);
void tarwin_aarch64_copyout_head_access(void);
void tarwin_aarch64_copyout_chunk_access(void);
void tarwin_aarch64_copyout_tail_access(void);
void tarwin_aarch64_copyout_byte_access(void);
void tarwin_aarch64_copyout_fixup(void);
void tarwin_aarch64_populate_user_copy_faults(uint64_t *out14);

/* PSCI and validated translation-root transitions. */
uint64_t tarwin_psci_smc(uint64_t fid, uint64_t a, uint64_t b, uint64_t c);
void tarwin_aarch64_smccc_call(uint64_t fid, uint64_t a, uint64_t b, uint64_t c, uint64_t *results4);

/* One SMC64 RMI invocation. The eight scalar arguments are the function id
 * followed by architectural x1-x7; results8 receives x0-x7 exactly. Returns
 * nonzero after the monitor call completes. The caller validates the RMI
 * function, pins the result block and owns concurrency/delegation proofs. */
uint64_t tarwin_aarch64_rmi_call(uint64_t fid, uint64_t x1, uint64_t x2,
  uint64_t x3, uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7,
  uint64_t *results8);
uint32_t tarwin_w1_switch_user_root(uint64_t user, uint64_t host);
uint32_t tarwin_w1_switch_user_root_tagged(uint64_t user, uint64_t host);
uint32_t tarwin_w1_switch_guarded_root(uint64_t user, uint64_t host);
uint32_t tarwin_w1_switch_guarded_root_tagged(uint64_t user, uint64_t host);
uint32_t tarwin_aarch64_enable_translation(uint64_t transitionRoot, uint64_t kernelRoot, uint64_t tcr, uint64_t mair, uint64_t sctlr, uint64_t continuation, uint64_t stackTop, uint64_t argument);
uint64_t tarwin_aarch64_enable_translation_start_address(void);
uint64_t tarwin_aarch64_enable_translation_end_address(void);
uint32_t tarwin_aarch64_retire_transition_root(uint64_t lowerRoot, uint64_t kernelRoot);
uint32_t tarwin_w1_switch_user_root_configured(uint64_t user, uint64_t host, uint64_t tcr, uint64_t tcr2OrOnes, uint64_t pir, uint64_t pire0, uint64_t mair);
uint32_t tarwin_w1_switch_guarded_root_configured(uint64_t user, uint64_t host, uint64_t tcr, uint64_t tcr2OrOnes, uint64_t pir, uint64_t pire0, uint64_t mair);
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
uint64_t tarwin_aarch64_read_cntpct(void);
uint64_t tarwin_aarch64_read_cnthctl(void);
void tarwin_aarch64_write_cnthctl(uint64_t value);
uint64_t tarwin_aarch64_read_cntkctl(void);
void tarwin_aarch64_write_cntkctl(uint64_t value);
uint64_t tarwin_aarch64_read_cntvoff(void);
void tarwin_aarch64_write_cntvoff(uint64_t value);
uint64_t tarwin_aarch64_read_cntv_ctl(void);
void tarwin_aarch64_write_cntv_ctl(uint64_t value);
uint64_t tarwin_aarch64_read_cntv_cval(void);
void tarwin_aarch64_write_cntv_cval(uint64_t value);
uint64_t tarwin_aarch64_read_cntv_tval(void);
void tarwin_aarch64_write_cntv_tval(uint64_t value);
uint64_t tarwin_aarch64_read_cntp_ctl(void);
void tarwin_aarch64_write_cntp_ctl(uint64_t value);
uint64_t tarwin_aarch64_read_cntp_cval(void);
void tarwin_aarch64_write_cntp_cval(uint64_t value);
uint64_t tarwin_aarch64_read_cntp_tval(void);
void tarwin_aarch64_write_cntp_tval(uint64_t value);
uint64_t tarwin_aarch64_read_cnthp_ctl(void);
void tarwin_aarch64_write_cnthp_ctl(uint64_t value);
uint64_t tarwin_aarch64_read_cnthp_cval(void);
void tarwin_aarch64_write_cnthp_cval(uint64_t value);
void tarwin_aarch64_write_cnthp_tval(uint64_t value);
uint64_t tarwin_aarch64_rndr_checked(uint64_t outWord);
uint64_t tarwin_aarch64_rndrrs_checked(uint64_t outWord);
void tarwin_aarch64_read_id_registers(uint64_t out17Words);

/* EL2 control state.  Complete values are constructed and validated in Swift. */
uint64_t tarwin_aarch64_read_hcr(void);
void tarwin_aarch64_write_hcr(uint64_t value);
uint64_t tarwin_aarch64_read_cptr(void);
void tarwin_aarch64_write_cptr(uint64_t value);
uint64_t tarwin_aarch64_read_cpacr(void);
void tarwin_aarch64_write_cpacr(uint64_t value);
uint64_t tarwin_aarch64_read_zcr(void);
void tarwin_aarch64_write_zcr(uint64_t value);
uint64_t tarwin_aarch64_read_smcr(void);
void tarwin_aarch64_write_smcr(uint64_t value);
uint64_t tarwin_aarch64_read_sctlr(void);
void tarwin_aarch64_write_sctlr(uint64_t value);
uint64_t tarwin_aarch64_read_tcr(void);
void tarwin_aarch64_write_tcr(uint64_t value);
void tarwin_aarch64_write_mair(uint64_t value);
uint64_t tarwin_aarch64_read_ttbr0(void);
void tarwin_aarch64_write_ttbr0(uint64_t value);
uint64_t tarwin_aarch64_read_ttbr1(void);
void tarwin_aarch64_write_ttbr1(uint64_t value);
uint64_t tarwin_aarch64_read_tcr2(void);
void tarwin_aarch64_write_tcr2(uint64_t value);
uint64_t tarwin_aarch64_read_pir(void);
void tarwin_aarch64_write_pir(uint64_t value);
uint64_t tarwin_aarch64_read_pire0(void);
void tarwin_aarch64_write_pire0(uint64_t value);
uint64_t tarwin_aarch64_read_por(void);
void tarwin_aarch64_write_por(uint64_t value);
void tarwin_aarch64_set_pan(void);

/* Optional FEAT_GCS control state, used only after machine-wide feature proof. */
uint64_t tarwin_aarch64_read_gcscr(void);
void tarwin_aarch64_write_gcscr(uint64_t value);
uint64_t tarwin_aarch64_read_gcscre0(void);
void tarwin_aarch64_write_gcscre0(uint64_t value);
uint64_t tarwin_aarch64_read_gcspr(void);
void tarwin_aarch64_write_gcspr(uint64_t value);
void tarwin_aarch64_gcsb_dsync(void);

/* Stage-one TLB invalidation.  x0 is the ArmTlbiOp encoding and x1 its
 * validated operand; the result is nonzero when the operation was known. */
uint64_t tarwin_aarch64_tlbi(uint64_t operation, uint64_t operand);

/* Drop every stage-one translation cached by this CPU alone. */
void tarwin_aarch64_tlbi_local_all(void);

/* Stage-two TLB invalidation for the VM context currently installed in
 * VTTBR_EL2. x0 is the ArmStage2TlbiOp encoding and x1 its validated operand;
 * the result is nonzero when the operation was known. */
uint64_t tarwin_aarch64_tlbi_stage2(uint64_t operation, uint64_t operand);

/* GICv3 CPU-interface primitives. */
uint64_t tarwin_aarch64_icc_read_iar1(void);
uint64_t tarwin_aarch64_icc_read_pmr(void);
uint64_t tarwin_aarch64_icc_read_ctlr_el1(void);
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
/* Initialize the local Group-1 CPU interface and return nonzero only after
 * read-back proof. The argument is the canonical interrupts-on PMR byte. */
uint64_t tarwin_aarch64_gic_cpu_init(uint64_t interruptsOnPMR);

/* Virtual GICv3 CPU-interface machine access. Indexed list-register access
 * is zero/no-op outside zero...fifteen; indexed active-priority access is
 * zero/no-op outside group zero/one and word zero...three. */
uint64_t tarwin_aarch64_ich_read_vtr(void);
uint64_t tarwin_aarch64_ich_read_vmcr(void);
void tarwin_aarch64_ich_write_vmcr(uint64_t value);
uint64_t tarwin_aarch64_ich_read_hcr(void);
void tarwin_aarch64_ich_write_hcr(uint64_t value);
uint64_t tarwin_aarch64_ich_read_misr(void);
uint64_t tarwin_aarch64_ich_read_eisr(void);
uint64_t tarwin_aarch64_ich_read_elrsr(void);
uint64_t tarwin_aarch64_ich_read_lr(uint64_t index);
void tarwin_aarch64_ich_write_lr(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_ich_read_apr(uint64_t group1, uint64_t index);
void tarwin_aarch64_ich_write_apr(uint64_t group1, uint64_t index, uint64_t value);

/* RAS error-record access, serialized by the composition. */
uint64_t tarwin_aarch64_read_erridr(void);
uint64_t tarwin_aarch64_read_errselr(void);
void tarwin_aarch64_write_errselr(uint64_t value);
uint64_t tarwin_aarch64_read_erxfr(void);
uint64_t tarwin_aarch64_read_erxstatus(void);
void tarwin_aarch64_write_erxstatus(uint64_t value);
uint64_t tarwin_aarch64_read_erxaddr(void);

/* Self-hosted debug registers.  Indexed accessors take a breakpoint or
 * watchpoint number the caller has checked against ID_AA64DFR0_EL1; one of
 * sixteen or more reads zero and writes nothing.  tarwin_aarch64_debug_unlock
 * clears the OS lock and the OS double lock. */
uint64_t tarwin_aarch64_read_id_aa64dfr0(void);
uint64_t tarwin_aarch64_read_mdscr(void);
void tarwin_aarch64_write_mdscr(uint64_t value);
void tarwin_aarch64_debug_unlock(void);
uint64_t tarwin_aarch64_read_dbgbvr(uint64_t index);
void tarwin_aarch64_write_dbgbvr(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_read_dbgbcr(uint64_t index);
void tarwin_aarch64_write_dbgbcr(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_read_dbgwvr(uint64_t index);
void tarwin_aarch64_write_dbgwvr(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_read_dbgwcr(uint64_t index);
void tarwin_aarch64_write_dbgwcr(uint64_t index, uint64_t value);

/* PMUv3 hard-lockup counter registers.  Indexed counter accesses use direct
 * PMEVCNTRn/PMEVTYPERn encodings so watchdog ownership never depends on or
 * changes profiling's indirect selection register. */
uint64_t tarwin_aarch64_pmu_read_pmcr(void);
void tarwin_aarch64_pmu_write_pmcr(uint64_t value);
uint64_t tarwin_aarch64_pmu_read_pmceid0(void);
uint64_t tarwin_aarch64_pmu_read_pmceid1(void);
uint64_t tarwin_aarch64_pmu_read_pmuserenr(void);
void tarwin_aarch64_pmu_write_pmuserenr(uint64_t value);
/* PMCCNTR_EL0/PMCCFILTR_EL0 are the separate architected cycle counter and
 * its privilege filter; bit thirty-one of the shared PMU bitmaps is never an
 * index into the PMEVCNTRn/PMEVTYPERn families below. */
uint64_t tarwin_aarch64_pmu_read_pmccntr(void);
void tarwin_aarch64_pmu_write_pmccntr(uint64_t value);
uint64_t tarwin_aarch64_pmu_read_pmccfiltr(void);
void tarwin_aarch64_pmu_write_pmccfiltr(uint64_t value);
uint64_t tarwin_aarch64_pmu_read_pmevcntr(uint64_t index);
void tarwin_aarch64_pmu_write_pmevcntr(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_pmu_read_pmevtyper(uint64_t index);
void tarwin_aarch64_pmu_write_pmevtyper(uint64_t index, uint64_t value);
uint64_t tarwin_aarch64_pmu_read_pmcntenset(void);
void tarwin_aarch64_pmu_write_pmcntenset(uint64_t bits);
void tarwin_aarch64_pmu_write_pmcntenclr(uint64_t bits);
uint64_t tarwin_aarch64_pmu_read_pmintenset(void);
void tarwin_aarch64_pmu_write_pmintenset(uint64_t bits);
void tarwin_aarch64_pmu_write_pmintenclr(uint64_t bits);
uint64_t tarwin_aarch64_pmu_read_pmovsclr(void);
void tarwin_aarch64_pmu_write_pmovsclr(uint64_t bits);

/* Statistical Profiling Extension registers for Tarwin's EL2&0 host regime.
 * PMSCR_EL2 is deliberate: E2SPE and E0HSPE are the host kernel/user enables,
 * while the EL1 enables belong to guest profiling.  The synchronize primitive
 * is the architectural PSB/DSB/ISB drain sequence. */
uint64_t tarwin_aarch64_spe_read_pmsidr(void);
uint64_t tarwin_aarch64_spe_read_pmbidr(void);
uint64_t tarwin_aarch64_spe_read_pmscr_el2(void);
void tarwin_aarch64_spe_write_pmscr_el2(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsicr(void);
void tarwin_aarch64_spe_write_pmsicr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsirr(void);
void tarwin_aarch64_spe_write_pmsirr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsfcr(void);
void tarwin_aarch64_spe_write_pmsfcr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsevfr(void);
void tarwin_aarch64_spe_write_pmsevfr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsnevfr(void);
void tarwin_aarch64_spe_write_pmsnevfr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmsdsfr(void);
void tarwin_aarch64_spe_write_pmsdsfr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmslatfr(void);
void tarwin_aarch64_spe_write_pmslatfr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmbptr(void);
void tarwin_aarch64_spe_write_pmbptr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmblimitr(void);
void tarwin_aarch64_spe_write_pmblimitr(uint64_t value);
uint64_t tarwin_aarch64_spe_read_pmbsr(void);
void tarwin_aarch64_spe_write_pmbsr(uint64_t value);
void tarwin_aarch64_spe_synchronize(void);

/* Cache maintenance for rare control-memory publication.  The primitive
 * cleans the line containing the kernel virtual address to the point of
 * coherency and completes with a system barrier. */
void tarwin_aarch64_cache_clean_poc(uint64_t address);

/* CTR_EL0 cache geometry discovery and exact-range data-cache maintenance
 * to the point of coherency.  Ranges are nonempty and representable; an
 * invalidate range is additionally whole-line owned at the discovered
 * DminLine stride.  Each primitive maintains every touched line in ascending
 * order between system barriers. */
uint64_t tarwin_aarch64_read_ctr(void);
void tarwin_aarch64_cache_clean_poc_range(uint64_t base, uint64_t byteCount);
void tarwin_aarch64_cache_flush_poc_range(uint64_t base, uint64_t byteCount);
void tarwin_aarch64_cache_invalidate_poc_range(uint64_t base, uint64_t byteCount);

/* Local instruction-cache synchronization for [base, base + byteCount), a
 * nonempty representable range validated by the caller.  The primitive cleans
 * the touched data lines to the point of unification, invalidates the matching
 * instruction lines and completes the inner-shareable barriers and ISB before
 * returning.  Cross-processor stop/restart discipline is composition work. */
void tarwin_aarch64_instruction_cache_sync(uint64_t base, uint64_t byteCount);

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

/* Optional FEAT_MTE primitives, used only after machine-wide feature proof. */
uint64_t tarwin_aarch64_mte_read_rgsr(void);
void tarwin_aarch64_mte_write_rgsr(uint64_t value);
uint64_t tarwin_aarch64_mte_read_gcr(void);
void tarwin_aarch64_mte_write_gcr(uint64_t value);
uint64_t tarwin_aarch64_mte_read_tfsr_el2(void);
void tarwin_aarch64_mte_write_tfsr_el2(uint64_t value);
uint64_t tarwin_aarch64_mte_read_tfsre0_el1(void);
void tarwin_aarch64_mte_write_tfsre0_el1(uint64_t value);
void tarwin_aarch64_mte_write_tco(uint64_t value);
uint64_t tarwin_aarch64_mte_irg(uint64_t address);
uint64_t tarwin_aarch64_mte_load_granule_tag(uint64_t address);
void tarwin_aarch64_mte_store_granule_tag(uint64_t address, uint64_t tag);
void tarwin_aarch64_mte_zero_and_tag(uint64_t address, uint64_t byteCount, uint64_t tag);
void tarwin_aarch64_mte_save_page_tags(uint64_t page, uint64_t storage);
void tarwin_aarch64_mte_restore_page_tags(uint64_t page, uint64_t storage);

/* Scheduler and spin-wait hints. */
void tarwin_aarch64_wfi(void);
void tarwin_aarch64_sev(void);
void tarwin_aarch64_pause(void);

/* Firmware idle states: PSCI CPU_SUSPEND with the processor context kept in
 * a caller-owned block across a power-down state (ArmSuspendContextLayout). */
uint64_t tarwin_aarch64_cpu_suspend(uint64_t powerState, uint64_t block);
void tarwin_aarch64_suspend_resume_entry(uint64_t blockPhysical);
uint64_t tarwin_aarch64_suspend_resume_entry_address(void);

/* tarwin_aarch64_install_cfi is an assembly-only custom-ABI entry helper:
 * the machine-wide pointer-authentication key block arrives in x16, not a C
 * argument register.  It is exported for assembly probe boot images and is
 * deliberately not given a misleading C prototype. */

/* Exact VTCR_EL2 and VTTBR_EL2 access for stage-two translation control.
 * Values are architecture-owned complete encodings; writes end in ISB. */
uint64_t tarwin_aarch64_read_vtcr(void);
void tarwin_aarch64_write_vtcr(uint64_t value);
uint64_t tarwin_aarch64_read_vttbr(void);
void tarwin_aarch64_write_vttbr(uint64_t value);
uint64_t tarwin_aarch64_read_s2pir(void);
void tarwin_aarch64_write_s2pir(uint64_t value);
uint64_t tarwin_aarch64_read_s2por(void);
void tarwin_aarch64_write_s2por(uint64_t value);
uint64_t tarwin_aarch64_read_hdbssbr(void);
void tarwin_aarch64_write_hdbssbr(uint64_t value);
uint64_t tarwin_aarch64_read_hdbssprod(void);
void tarwin_aarch64_write_hdbssprod(uint64_t value);
uint64_t tarwin_aarch64_read_amcgcr(void);
uint64_t tarwin_aarch64_read_amevcntr00(void);
uint64_t tarwin_aarch64_read_amevcntr01(void);
uint64_t tarwin_aarch64_read_amevcntr02(void);
uint64_t tarwin_aarch64_read_amevcntr03(void);

/* Hypervisor guest entry and exit (Tarwin section 23). state is the
 * TARWIN_GUEST_SIZE block of TarwinArchAarch64Layout.h, read on entry and
 * written back on exit with the exact interrupted guest state; the syndrome
 * and slot words classify the exit. Returns TARWIN_GUEST_REFUSED with
 * nothing changed when the run's preconditions do not hold and
 * TARWIN_GUEST_EXIT after the run. Floating-point, vector, scalable-vector,
 * memory-tagging, pointer-authentication key and guarded-control-stack
 * state are the hypervisor's to switch around the call. */
uint64_t tarwin_aarch64_guest_run(uint64_t state);
void tarwin_aarch64_guest_vectors(void);

/* Stopped-vCPU EL1 system-state transfer. state is the fixed twenty-three
 * word ArmGuestSystemStateLayout image. CNTKCTL_EL1 and the two timer
 * control/compare pairs are deliberately supplied by their exact primitives;
 * these routines transfer the remaining core architectural words in that
 * sparse layout. Validation and machine-shape admission are Swift-owned. */
void tarwin_aarch64_guest_system_capture(uint64_t state);
void tarwin_aarch64_guest_system_publish(uint64_t state);

#endif
