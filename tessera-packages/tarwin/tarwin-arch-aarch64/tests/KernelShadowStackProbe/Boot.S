/*
 * Bare-metal harness for Tarwin's kernel guarded control stacks (Tarwin
 * section 8.3, FEAT_GCS), run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses,
 * the way Tarwin section 6.6 hands the kernel a CPU: EL2, MMU off.
 * Probe.swift builds a kernel root of the guarded permission layout with the
 * package's own code, turns translation on and continues at its linked
 * address.  It then enters a real EL0 thread whose checked call, syscall and
 * return prove live user GCSPR_EL0 capture and restoration through the
 * package's vectors.  Independent link and return-label evidence exposed here
 * lets the trap handlers validate the production walker's hardware pop order
 * rather than merely rereading the shadow bytes.  Semihosting is the harness
 * exit path, not kernel functionality.
 */
.arch armv8.5-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr tpidr_el1, xzr
    adrp x0, probe_boot_stack_top
    add x0, x0, :lo12:probe_boot_stack_top
    mov sp, x0
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* HCR_EL2 = E2H | TGE | RW: the EL2 host regime with two ranges. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    msr pan, #1
    msr ssbs, #1
    isb
    /* FPEN: the context switch saves FPCR and FPSR. */
    mov x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    bl probe_boot               /* returns only to report */
    cbz x0, 1f
    b probe_fail
1:  adr x1, absent_message      /* the CPU has no FEAT_GCS or FEAT_S1PIE */
    b report

/* void probe_high_entry(argument): where tarwin_aarch64_enable_translation
 * continues, at its upper-half address and on the upper-half stack. */
.balign 16
.globl probe_high_entry
probe_high_entry:
    bti c
    ldr x1, =probe_vectors      /* the vectors' linked, upper-half address */
    msr vbar_el2, x1
    isb
    bl probe_high               /* returns only to report a failure */
    b probe_fail

/* Where tarwin_aarch64_gcs_enter continues: the first frame of the boot thread's
 * guarded control stack. */
.balign 16
.globl probe_guarded_entry
probe_guarded_entry:
    bti c
    bl probe_guarded            /* does not return */
.globl probe_guarded_return
probe_guarded_return:
    mov x0, #0xff
    b probe_fail

/* Entry of the second thread, reached through tarwin_aarch64_thread_entry. */
.balign 16
.globl probe_second_entry
probe_second_entry:
    bti c
    bl probe_second             /* does not return */
    mov x0, #0xfe
    b probe_fail

.globl probe_pass
probe_pass:
    bti c
    adr x1, pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" and stop. */
.globl probe_fail
probe_fail:
    bti c
    adr x1, fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Addresses of the image's parts as the CPU sees them now: physical before
 * translation is on, upper-half after. */
.macro address_of name, symbol
.balign 16
.globl \name
\name:
    bti c
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_text_start_address, probe_text_start
address_of probe_rodata_start_address, probe_rodata_start
address_of probe_data_start_address, probe_data_start
address_of probe_image_end_address, probe_image_end
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_high_entry_address, probe_high_entry
address_of probe_guarded_entry_address, probe_guarded_entry
address_of probe_guarded_return_address, probe_guarded_return
address_of probe_second_entry_address, probe_second_entry
address_of probe_second_stack_top, probe_second_stack_end
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_percpu_address, probe_percpu
address_of probe_contexts_address, probe_contexts
address_of probe_vectors_address, tarwin_aarch64_vectors
address_of probe_user_text_start_address, probe_user_text_start
address_of probe_user_main_address, probe_user_main
address_of probe_user_return_address, probe_user_return
address_of probe_roots_address, probe_roots
address_of probe_user_frame_address, probe_user_frame
address_of probe_user_load_access_address, tarwin_aarch64_ldtr8_access
address_of probe_user_load_fixup_address, tarwin_aarch64_ldtr8_fixup

/* ID registers the admission decision reads. */
.macro id_register name, register
.balign 16
.globl \name
\name:
    bti c
    mrs x0, \register
    ret
.endm
id_register probe_memory_features, id_aa64mmfr0_el1
id_register probe_memory_features3, s3_0_c0_c7_3    /* ID_AA64MMFR3_EL1 */
id_register probe_processor_features1, id_aa64pfr1_el1

/* uint64_t probe_stack_pointer(void) */
.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    bti c
    mov x0, sp
    ret

/* uint64_t probe_call_depth(void): GCSPR_EL2 as a function one call below
 * this one sees it. */
.balign 16
.globl probe_call_depth
probe_call_depth:
    bti c
    stp x29, x30, [sp, #-16]!
    bl tarwin_aarch64_read_gcspr
    ldp x29, x30, [sp], #16
    ret

/* void probe_kernel_trap(void): a synchronous exception from kernel code
 * with interrupts masked. */
.balign 16
.globl probe_kernel_trap
probe_kernel_trap:
    bti c
    adrp x9, probe_kernel_trap_link
    str x30, [x9, :lo12:probe_kernel_trap_link]
    svc #0x55
    ret

/* void probe_nested_trap(void): an exception taken inside the dispatcher. */
.balign 16
.globl probe_nested_trap
probe_nested_trap:
    bti c
    svc #0x57
    ret

/* void probe_kernel_trap_unmasked(void): the same with IRQs unmasked, which
 * is what lets the exit path run thread work.  No interrupt source is on. */
.balign 16
.globl probe_kernel_trap_unmasked
probe_kernel_trap_unmasked:
    bti c
    msr daifclr, #2
    svc #0x56
    msr daifset, #2
    ret

/* Accesses that may fault.  Each returns 1 when the access completed and 0
 * when it raised a synchronous exception; the vector resumes at the
 * recovery address the access left in probe_recover.  x9-x12 are scratch.
 */
.macro arm_recovery
    adr x9, 9f
    adrp x10, probe_recover
    str x9, [x10, :lo12:probe_recover]
.endm
.macro disarm_recovery
    adrp x10, probe_recover
    str xzr, [x10, :lo12:probe_recover]
.endm

/* uint64_t probe_try_read(address, uint64_t *out) */
.balign 16
.globl probe_try_read
probe_try_read:
    bti c
    arm_recovery
    ldr x11, [x0]
    str x11, [x1]
    disarm_recovery
    mov x0, #1
    ret
9:  bti jc
    mov x0, #0
    ret

/* uint64_t probe_try_write(address, value) */
.balign 16
.globl probe_try_write
probe_try_write:
    bti c
    arm_recovery
    str x1, [x0]
    disarm_recovery
    mov x0, #1
    ret
9:  bti jc
    mov x0, #0
    ret

/* uint64_t probe_try_forged_return(void): return to an address the call did
 * not push, as an overwritten stack slot would make a function do.  1 when
 * the forged return was taken, 0 when it raised an exception.
 *
 * The inner call pushes the address of label 7.  The forged ret is compared
 * with that entry and faults without consuming it, so the recovery path
 * returns through label 7 honestly, which leaves the control stack as this
 * function found it. */
.balign 16
.globl probe_try_forged_return
probe_try_forged_return:
    bti c
    mov x12, x30
    arm_recovery
    bl 2f
7:  mov x30, x12
    ret                          /* x0 was set by whichever path came here */
2:  adr x30, 3f
    ret                          /* forged */
3:  bti jc                       /* reached only without return checking */
    disarm_recovery
    mov x0, #1
    mov x30, x12
    ret
9:  bti jc
    mov x0, #0
    adr x30, 7b
    ret

/* uint64_t probe_last_syndrome(void): ESR_EL2 of the last recovered fault. */
.balign 16
.globl probe_last_syndrome
probe_last_syndrome:
    bti c
    adrp x0, probe_syndrome
    ldr x0, [x0, :lo12:probe_syndrome]
    ret

/* uint64_t probe_kernel_trap_link_value(void): the interrupted call's exact
 * x30 return target, captured before its SVC. */
.balign 16
.globl probe_kernel_trap_link_value
probe_kernel_trap_link_value:
    bti c
    adrp x0, probe_kernel_trap_link
    ldr x0, [x0, :lo12:probe_kernel_trap_link]
    ret

/* A synchronous exception from EL2 on SP_EL2 is expected only while a
 * recovery address is armed.  The handler uses x9-x11, which the accessors
 * above treat as scratch, so it needs no stack and makes no call. */
probe_synchronous:
    adrp x10, probe_recover
    ldr x9, [x10, :lo12:probe_recover]
    cbz x9, probe_unexpected
    str xzr, [x10, :lo12:probe_recover]
    mrs x11, esr_el2
    adrp x10, probe_syndrome
    str x11, [x10, :lo12:probe_syndrome]
    msr elr_el2, x9
    eret

probe_unexpected:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 4
    .balign 128
    b probe_unexpected
    .endr
    .balign 128
    b probe_synchronous         /* current EL, SP_ELx, synchronous */
    .rept 11
    .balign 128
    b probe_unexpected
    .endr

/* User text.  It is position independent and fits in the one page the
 * probe maps executable into the user root.  The first SVC is made inside a
 * call, so the trap frame must capture a GCSPR_EL0 one entry below the
 * initial end marker; returning must restore it exactly or the checked ret
 * cannot complete.  The second SVC proves the entry was popped back to the
 * initial pointer. */
.section .text.user,"ax"
.balign 16384
.globl probe_user_text_start
probe_user_text_start:
    nop
    nop
    nop
    nop
.balign 16
.globl probe_user_main
probe_user_main:
    bl probe_user_call
.globl probe_user_return
probe_user_return:
    svc #0x67
    brk #0
.balign 16
probe_user_call:
    bti c
    svc #0x66
    ret

.section .text.after_user,"ax"

/* The strings and the exit block are read with adr at either address, so
 * they sit with the code. */
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-KERNEL-SHADOW-STACK\n"
absent_message: .asciz "AARCH64-KERNEL-SHADOW-STACK-ABSENT\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .data
.balign 8
probe_recover: .quad 0
probe_syndrome: .quad 0
probe_kernel_trap_link: .quad 0
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_boot_stack_bottom: .skip 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
probe_second_stack: .skip 32768
probe_second_stack_end:
probe_exception_stack: .skip 32768
probe_exception_stack_end:
.balign 16
probe_percpu: .skip 128
probe_contexts: .skip 2 * 1024
.balign 16
probe_roots: .skip 128
probe_user_frame: .skip 864
