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

.equ TARWIN_FRAME_SIZE, 832
.equ TARWIN_FRAME_ALLOC, 848      /* frame plus 16 bytes of entry metadata */
.equ TARWIN_FRAME_TOTAL, 864      /* frame allocation plus entry scratch */
.equ TARWIN_FRAME_KIND, 832
.equ TARWIN_FRAME_FAR, 840
.equ TARWIN_FRAME_SP, 248
.equ TARWIN_FRAME_ELR, 256
.equ TARWIN_FRAME_SPSR, 264
.equ TARWIN_FRAME_ESR, 272
.equ TARWIN_FRAME_TPIDR, 280
.equ TARWIN_FRAME_FPCR, 288
.equ TARWIN_FRAME_FPSR, 296
.equ TARWIN_FRAME_USER_GCSPR, 304
.equ TARWIN_FRAME_Q0, 320
.equ TARWIN_VECTOR_TEMP, 96

/* Per-CPU exception control at TPIDR_EL1. */
.equ TARWIN_PERCPU_EXCEPTION_TOP, 0
.equ TARWIN_PERCPU_EXCEPTION_NESTING, 8
.equ TARWIN_PERCPU_USER_GCS, 16
.equ TARWIN_PERCPU_MTE, 24
.equ TARWIN_PERCPU_SPECULATION, 32
.equ TARWIN_PERCPU_THREAD_WORK, 40
.equ TARWIN_PERCPU_THREAD_STACK_TOP, 48
.equ TARWIN_PERCPU_CONTROL_SIZE, 56

/* Forms of the per-CPU entry speculation word (bits 7:0). */
.equ TARWIN_SPECULATION_NONE, 0
.equ TARWIN_SPECULATION_CLEAR_INSTRUCTION, 1
.equ TARWIN_SPECULATION_BRANCH_LOOP, 2
.equ TARWIN_SPECULATION_FIRMWARE, 3

#endif /* __ASSEMBLER__ */
#endif /* TARWIN_ARCH_AARCH64_LAYOUT_H */
