#ifndef TARWIN_ARCH_AARCH64_LAYOUT_H
#define TARWIN_ARCH_AARCH64_LAYOUT_H

/* Shared machine-layout constants for Entry.S and the bare-metal probes.
 * These are assembler definitions, not a C interface: the C view of this
 * header is empty.  Swift's published layout in ArmTrapLayout.swift and
 * MachineContext.swift is checked against the same values by the hosted
 * cross-language tests. */
#ifdef __ASSEMBLER__

.equ TARWIN_CONTEXT_SIZE, 656
.equ TARWIN_CONTEXT_SP, 96
.equ TARWIN_CONTEXT_FPCR, 104
.equ TARWIN_CONTEXT_FPSR, 112
.equ TARWIN_CONTEXT_GCSPR, 120
.equ TARWIN_CONTEXT_MTE_FAULTS, 640
.equ TARWIN_CONTEXT_Q0, 128

.equ TARWIN_FRAME_SIZE, 848
.equ TARWIN_FRAME_ALLOC, 864      /* frame plus 16 bytes of entry metadata */
.equ TARWIN_FRAME_TOTAL, 880      /* frame allocation plus entry scratch */
.equ TARWIN_FRAME_KIND, 848
.equ TARWIN_FRAME_FAR, 856
.equ TARWIN_FRAME_SP, 248
.equ TARWIN_FRAME_ELR, 256
.equ TARWIN_FRAME_SPSR, 264
.equ TARWIN_FRAME_ESR, 272
.equ TARWIN_FRAME_TPIDR, 280
.equ TARWIN_FRAME_FPCR, 288
.equ TARWIN_FRAME_FPSR, 296
.equ TARWIN_FRAME_USER_GCSPR, 304
/* Interrupted GCSPR_EL2; zero unless kernel GCS is on. */
.equ TARWIN_FRAME_KERNEL_GCSPR, 312
/* Interrupted POR_EL0; zero unless user FEAT_S1POE state is live.
 * The next word is the pinned kernel address of the runnable thread's
 * five-pair process PAC bank when user key separation is live, zero before
 * publication. It keeps the vector lane sixteen-byte aligned. */
.equ TARWIN_FRAME_USER_POR, 320
.equ TARWIN_FRAME_USER_PAC_KEYS, 328
.equ TARWIN_FRAME_Q0, 336
.equ TARWIN_VECTOR_TEMP, 96

/* Per-CPU exception control at TPIDR_EL1. */
.equ TARWIN_PERCPU_EXCEPTION_TOP, 0
.equ TARWIN_PERCPU_EXCEPTION_NESTING, 8
.equ TARWIN_PERCPU_USER_GCS, 16
.equ TARWIN_PERCPU_MTE, 24
.equ TARWIN_PERCPU_SPECULATION, 32
.equ TARWIN_PERCPU_THREAD_WORK, 40
.equ TARWIN_PERCPU_THREAD_STACK_TOP, 48
/* Read only when TARWIN_PERCPU_GCS_KERNEL is set. */
.equ TARWIN_PERCPU_EXCEPTION_GCS, 56
/* The pinned kernel address of the process PAC bank active at the most recent
 * lower-EL return, zero before the first user thread. Entry copies it into a
 * lower-EL frame before restoring kernel keys; return republishes the frame's
 * validated binding so migration and thread work preserve the process bank. */
.equ TARWIN_PERCPU_USER_PAC_BANK, 64
/* Dense logical processor number and native-probe helper-frame publication.
 * Entry assembly does not interpret these words; they are fixed here because
 * probe helper entry and architecture publication share the control block. */
.equ TARWIN_PERCPU_PROCESSOR, 72
.equ TARWIN_PERCPU_PROBE_FRAME_TABLE, 80
.equ TARWIN_PERCPU_PROBE_FRAME_SLOTS, 88
.equ TARWIN_PERCPU_PROBE_FRAME_SLOT, 96
.equ TARWIN_PERCPU_CONTROL_SIZE, 104
/* Bits of the word at TARWIN_PERCPU_USER_GCS. */
.equ TARWIN_PERCPU_GCS_USER, 0        /* user GCS execution is on */
.equ TARWIN_PERCPU_GCS_KERNEL, 1      /* this CPU's kernel runs on a guarded control stack */
.equ TARWIN_PERCPU_POE_USER, 2        /* user POR_EL0 state exists and is live */
.equ TARWIN_PERCPU_PAC_USER, 3        /* process PAC key separation is live */
/* GCSCR_EL2: PCRSEL and RVCHKEN; PUSHMEn, STREn and EXLOCKEN clear. */
.equ TARWIN_GCSCR_KERNEL, 0x21

/* Forms of the per-CPU entry speculation word (bits 7:0). */
.equ TARWIN_SPECULATION_NONE, 0
.equ TARWIN_SPECULATION_CLEAR_INSTRUCTION, 1
.equ TARWIN_SPECULATION_BRANCH_LOOP, 2
.equ TARWIN_SPECULATION_FIRMWARE, 3

/* Suspend block of tarwin_aarch64_cpu_suspend (ArmSuspendContextLayout). */
.equ TARWIN_SUSPEND_STATE, 0
.equ TARWIN_SUSPEND_RESULT, 8
.equ TARWIN_SUSPEND_ENTRY, 16
.equ TARWIN_SUSPEND_PHYSICAL, 24
.equ TARWIN_SUSPEND_TRANSITION, 32
.equ TARWIN_SUSPEND_KEYS, 40
.equ TARWIN_SUSPEND_FEATURES, 48
.equ TARWIN_SUSPEND_VIRTUAL, 56
.equ TARWIN_SUSPEND_CONTINUATION, 64
.equ TARWIN_SUSPEND_SP, 72
.equ TARWIN_SUSPEND_X19, 80
.equ TARWIN_SUSPEND_X20, 88
.equ TARWIN_SUSPEND_X21, 96
.equ TARWIN_SUSPEND_X22, 104
.equ TARWIN_SUSPEND_X23, 112
.equ TARWIN_SUSPEND_X24, 120
.equ TARWIN_SUSPEND_X25, 128
.equ TARWIN_SUSPEND_X26, 136
.equ TARWIN_SUSPEND_X27, 144
.equ TARWIN_SUSPEND_X28, 152
.equ TARWIN_SUSPEND_X29, 160
.equ TARWIN_SUSPEND_X30, 168
.equ TARWIN_SUSPEND_PSTATE, 176
.equ TARWIN_SUSPEND_SCTLR, 184
.equ TARWIN_SUSPEND_TCR, 192
.equ TARWIN_SUSPEND_MAIR, 200
.equ TARWIN_SUSPEND_TTBR0, 208
.equ TARWIN_SUSPEND_TTBR1, 216
.equ TARWIN_SUSPEND_VBAR, 224
.equ TARWIN_SUSPEND_HCR, 232
.equ TARWIN_SUSPEND_CPTR, 240
.equ TARWIN_SUSPEND_MDCR, 248
.equ TARWIN_SUSPEND_CNTHCTL, 256
.equ TARWIN_SUSPEND_TPIDR_EL1, 264
.equ TARWIN_SUSPEND_TPIDR_EL2, 272
.equ TARWIN_SUSPEND_TPIDR_EL0, 280
.equ TARWIN_SUSPEND_TPIDRRO_EL0, 288
.equ TARWIN_SUSPEND_SP_EL0, 296
.equ TARWIN_SUSPEND_ICC_SRE, 304
.equ TARWIN_SUSPEND_ICC_CTLR, 312
.equ TARWIN_SUSPEND_ICC_PMR, 320
.equ TARWIN_SUSPEND_ICC_BPR1, 328
.equ TARWIN_SUSPEND_ICC_IGRPEN1, 336
.equ TARWIN_SUSPEND_CNTHP_CTL, 344
.equ TARWIN_SUSPEND_CNTHP_CVAL, 352
.equ TARWIN_SUSPEND_TCR2, 360
.equ TARWIN_SUSPEND_PIR, 368
.equ TARWIN_SUSPEND_PIRE0, 376
.equ TARWIN_SUSPEND_GCSCR, 384
.equ TARWIN_SUSPEND_GCSPR, 392
.equ TARWIN_SUSPEND_GCSCRE0, 400
.equ TARWIN_SUSPEND_GCSPR_EL0, 408
.equ TARWIN_SUSPEND_RGSR, 416
.equ TARWIN_SUSPEND_GCR, 424
.equ TARWIN_SUSPEND_TFSR, 432
.equ TARWIN_SUSPEND_TFSRE0, 440
.equ TARWIN_SUSPEND_ZCR, 448
.equ TARWIN_SUSPEND_SMCR, 456
.equ TARWIN_SUSPEND_POR, 464
.equ TARWIN_SUSPEND_POR_EL0, 472
.equ TARWIN_SUSPEND_SIZE, 480
.equ TARWIN_SUSPEND_ARMED, 0x54575350      /* state word while firmware holds the CPU */
/* Bits of the block's feature word: the optional register banks it holds. */
.equ TARWIN_SUSPEND_HAS_TCR2, 0
.equ TARWIN_SUSPEND_HAS_PIE, 1
.equ TARWIN_SUSPEND_HAS_GCS, 2
.equ TARWIN_SUSPEND_HAS_MTE, 3
.equ TARWIN_SUSPEND_HAS_SVE, 4
.equ TARWIN_SUSPEND_HAS_SME, 5
.equ TARWIN_SUSPEND_HAS_POE, 6
/* What tarwin_aarch64_cpu_suspend returns. */
.equ TARWIN_SUSPEND_REFUSED, 0
.equ TARWIN_SUSPEND_RETURNED, 1
.equ TARWIN_SUSPEND_RESTORED, 2

/* Guest state block of tarwin_aarch64_guest_run: words 0 to 30 are the
 * guest's x0 to x30 at offsets 0 to 240, the rest named below.  Every word
 * is read on entry and written on exit except the syndrome words and the
 * slot, which are exit-only. */
.equ TARWIN_GUEST_SP_EL0, 248
.equ TARWIN_GUEST_SP_EL1, 256
.equ TARWIN_GUEST_ELR, 264
.equ TARWIN_GUEST_SPSR, 272
.equ TARWIN_GUEST_HCR, 280
.equ TARWIN_GUEST_ESR, 288
.equ TARWIN_GUEST_FAR, 296
.equ TARWIN_GUEST_HPFAR, 304
.equ TARWIN_GUEST_SLOT, 312
.equ TARWIN_GUEST_SIZE, 320
/* What tarwin_aarch64_guest_run returns. */
.equ TARWIN_GUEST_REFUSED, 0
.equ TARWIN_GUEST_EXIT, 1
/* Vector slots of the private run table: the lower-EL AArch64 group. */
.equ TARWIN_GUEST_SLOT_SYNC, 8
.equ TARWIN_GUEST_SLOT_IRQ, 9
.equ TARWIN_GUEST_SLOT_FIQ, 10
.equ TARWIN_GUEST_SLOT_SERROR, 11

#endif /* __ASSEMBLER__ */
#endif /* TARWIN_ARCH_AARCH64_LAYOUT_H */
