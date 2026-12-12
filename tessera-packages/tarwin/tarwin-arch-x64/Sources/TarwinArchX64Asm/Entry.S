/*
 * Tarwin x64 privileged entry, exception and machine-context primitives.
 *
 * This file is the only x64 privileged-assembly implementation in the
 * kernel.  It is empty for hosted x64 tools (Linux, macOS and Windows define
 * their host OS macros); the freestanding x64 kernel build has no host-OS
 * macro and therefore emits the primitives.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.equ TARWIN_X64_CONTEXT_RBX, 0
.equ TARWIN_X64_CONTEXT_RBP, 8
.equ TARWIN_X64_CONTEXT_R12, 16
.equ TARWIN_X64_CONTEXT_R13, 24
.equ TARWIN_X64_CONTEXT_R14, 32
.equ TARWIN_X64_CONTEXT_R15, 40
.equ TARWIN_X64_CONTEXT_RSP, 48
.equ TARWIN_X64_CONTEXT_RIP, 56
.equ TARWIN_X64_CONTEXT_SHADOW_TOKEN, 64
/* Zero-extended user PKRU. It is per-thread machine state outside the fixed
 * ordinary XSAVE image; the switch paths access it only while CR4.PKE is on.
 */
.equ TARWIN_X64_CONTEXT_PKRU, 72
.equ TARWIN_X64_CONTEXT_XSAVE, 128
.equ TARWIN_X64_CONTEXT_XSAVE_MXCSR, (TARWIN_X64_CONTEXT_XSAVE + 24)
.equ TARWIN_X64_MXCSR_RESET, 0x1f80
.equ TARWIN_X64_CONTEXT_SIZE, 1152
.equ TARWIN_X64_CONTEXT_ALIGN, 64
.equ TARWIN_X64_XSAVE_EAGER_AVX512_MASK, 0xe7
.equ TARWIN_X64_XSAVE_EAGER_APX_MASK, 0x80007
.equ TARWIN_X64_XSAVE_EAGER_AVX512_APX_MASK, 0x800e7

.equ TARWIN_X64_FRAME_RAX, 0
.equ TARWIN_X64_FRAME_RBX, 8
.equ TARWIN_X64_FRAME_RCX, 16
.equ TARWIN_X64_FRAME_RDX, 24
.equ TARWIN_X64_FRAME_RSI, 32
.equ TARWIN_X64_FRAME_RDI, 40
.equ TARWIN_X64_FRAME_RBP, 48
.equ TARWIN_X64_FRAME_RSP, 56
.equ TARWIN_X64_FRAME_R8, 64
.equ TARWIN_X64_FRAME_R9, 72
.equ TARWIN_X64_FRAME_R10, 80
.equ TARWIN_X64_FRAME_R11, 88
.equ TARWIN_X64_FRAME_R12, 96
.equ TARWIN_X64_FRAME_R13, 104
.equ TARWIN_X64_FRAME_R14, 112
.equ TARWIN_X64_FRAME_R15, 120
.equ TARWIN_X64_FRAME_RIP, 128
.equ TARWIN_X64_FRAME_RFLAGS, 136
.equ TARWIN_X64_FRAME_CS, 144
.equ TARWIN_X64_FRAME_SS, 152
.equ TARWIN_X64_FRAME_ERROR, 160
.equ TARWIN_X64_FRAME_VECTOR, 168
.equ TARWIN_X64_FRAME_CR2, 176
.equ TARWIN_X64_FRAME_FROM_USER, 184
.equ TARWIN_X64_FRAME_FRED, 192
.equ TARWIN_X64_FRAME_FRED_EVENT_INFO, 200
.equ TARWIN_X64_FRAME_FRED_EVENT_DATA, 208
.equ TARWIN_X64_FRAME_FRED_CS, 216
/* IA32_U_CET and IA32_PL3_SSP of a user entry. These are per-thread machine
 * state, not per-CPU policy: preserving them with the frame is what lets one
 * CPU leave one user thread in the kernel and later return to another with
 * each thread's own control-flow state.
 */
.equ TARWIN_X64_FRAME_USER_CET, 224
.equ TARWIN_X64_FRAME_USER_SSP, 232
/* IA32_XFD_ERR copied out of the per-CPU MSR for a user #NM. The MSR is then
 * zeroed: the frame is the only copy the exception composition may consume,
 * and a stale or later first-use trap cannot rewrite this thread's evidence.
 */
.equ TARWIN_X64_FRAME_XFD_ERROR, 240
.equ TARWIN_X64_FRAME_XSAVE, 256
.equ TARWIN_X64_FRAME_IRET, 1280
.equ TARWIN_X64_FRAME_ALLOC, 1408

/* Per-CPU control published through the kernel GS base.  The block itself is
 * owned by the composition, pinned, and 64-byte aligned.  Offset zero is the
 * aligned per-CPU exception-stack top, eight the entry-owned nesting count,
 * sixteen the system-call kernel-stack top, twenty-four entry scratch for the
 * user stack pointer, and thirty-two/forty the user SS/CS facts the composition
 * installs with its GDT and STAR/MSR setup.  Forty-eight is this CPU's
 * X64EntrySpeculationControl word (Tarwin section 25.8): bit 0 selects the
 * short and bit 4 the long branch-history clearing sequence, bit 1 return
 * stack filling, bit 2 a predictor barrier with the IA32_PRED_CMD value in
 * bits 31:24, and bit 3 IBRS switched at the boundary with the kernel's
 * IA32_SPEC_CTRL value in bits 47:32 and the user's in bits 63:48.
 */
.equ TARWIN_X64_PERCPU_EXCEPTION_TOP, 0
.equ TARWIN_X64_PERCPU_EXCEPTION_NESTING, 8
.equ TARWIN_X64_PERCPU_SYSCALL_TOP, 16
.equ TARWIN_X64_PERCPU_USER_RSP, 24
.equ TARWIN_X64_PERCPU_USER_SS, 32
.equ TARWIN_X64_PERCPU_USER_CS, 40
.equ TARWIN_X64_PERCPU_SPECULATION, 48
.equ TARWIN_X64_PERCPU_THREAD_WORK, 56
.equ TARWIN_X64_PERCPU_THREAD_STACK_TOP, 64
.equ TARWIN_X64_PERCPU_PROCESSOR, 72
.equ TARWIN_X64_PERCPU_PROBE_FRAME_TABLE, 80
.equ TARWIN_X64_PERCPU_PROBE_FRAME_SLOTS, 88
.equ TARWIN_X64_PERCPU_PROBE_FRAME_SLOT, 96
.equ TARWIN_X64_PERCPU_RESERVED, 104
.equ TARWIN_X64_PERCPU_CONTROL_SIZE, 128

.equ TARWIN_X64_SPECULATION_HISTORY_SHORT, 1
.equ TARWIN_X64_SPECULATION_RETURN_STACK, 2
.equ TARWIN_X64_SPECULATION_BARRIER, 4
.equ TARWIN_X64_SPECULATION_IBRS, 8
.equ TARWIN_X64_SPECULATION_HISTORY_LONG, 16
.equ TARWIN_X64_RETURN_STACK_ENTRIES, 32

/* On the way back to user mode, give IA32_SPEC_CTRL the user's value when
 * this CPU switches IBRS at the boundary.  Kernel GS must still be active.
 * Clobbers rax, rcx and rdx, which every caller restores afterwards.
 */
.macro TARWIN_X64_SPECULATION_EXIT
    mov %gs:TARWIN_X64_PERCPU_SPECULATION, %rax
    test $TARWIN_X64_SPECULATION_IBRS, %al
    je 771f
    shr $48, %rax
    xor %edx, %edx
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL */
    wrmsr
771:
.endm

.equ TARWIN_X64_SYSCALL_VECTOR, 256

.equ TARWIN_X64_MSR_U_CET, 0x6a0
.equ TARWIN_X64_MSR_PL3_SSP, 0x6a7
.equ TARWIN_X64_MSR_XFD_ERR, 0x1c5
/* X64UserCET.tarwinUser: shadow stacks and indirect-branch tracking, with
 * WRSS, legacy interworking and NOTRACK all clear.
 */
.equ TARWIN_X64_USER_CET_TARWIN, 5
/* Tarwin's complete IA32_PAT image, split for WRMSR's EDX:EAX form.
 * Entries are 0=WB, 1=WT, 2=UC-, 3=UC, 4=WB, 5=WT, 6=WC, 7=UC;
 * entry 6 is the write-combining answer the kernel's leaf encodings require.
 */
.equ TARWIN_X64_PAT_IMAGE_LO, 0x00070406
.equ TARWIN_X64_PAT_IMAGE_HI, 0x00010406

.section .bss.tarwin_x64_boot_stack, "aw", @nobits
.balign 4096
.globl tarwin_x64_boot_stack_bottom
.hidden tarwin_x64_boot_stack_bottom
tarwin_x64_boot_stack_bottom:
    .zero 24576
.globl tarwin_x64_boot_stack_top
tarwin_x64_boot_stack_top:

.section .text.tarwin_x64_ap_trampoline, "ax", @progbits
.balign 4096
.globl tarwin_x64_ap_trampoline_start
.type tarwin_x64_ap_trampoline_start, @object
tarwin_x64_ap_trampoline_start:
    /* Real-mode SIPI enters at page offset zero.  This exact near jump is
     * rel16 +253, landing at offset 0x100.  Bytes 3...0xff are the fixed
     * boot-data header copied with the template. */
    .byte 0xe9, 0xfd, 0x00
    .byte 0
.type tarwin_x64_ap_magic, @object
tarwin_x64_ap_magic:
    .long 0x50415854              /* "TXAP" little endian */
.type tarwin_x64_ap_boot_cr0, @object
tarwin_x64_ap_boot_cr0:          /* 0x08 */
    .quad 0
.type tarwin_x64_ap_boot_cr3, @object
tarwin_x64_ap_boot_cr3:          /* 0x10 */
    .quad 0
.type tarwin_x64_ap_boot_cr4, @object
tarwin_x64_ap_boot_cr4:          /* 0x18 */
    .quad 0
.type tarwin_x64_ap_boot_efer, @object
tarwin_x64_ap_boot_efer:         /* 0x20 */
    .quad 0
.type tarwin_x64_ap_supervisor_cet, @object
tarwin_x64_ap_supervisor_cet:    /* 0x28 */
    .quad 0
.type tarwin_x64_ap_shadow_token, @object
tarwin_x64_ap_shadow_token:      /* 0x30 */
    .quad 0
.type tarwin_x64_ap_stack_top, @object
tarwin_x64_ap_stack_top:         /* 0x38 */
    .quad 0
.type tarwin_x64_ap_percpu_base, @object
tarwin_x64_ap_percpu_base:       /* 0x40 */
    .quad 0
.type tarwin_x64_ap_entry, @object
tarwin_x64_ap_entry:             /* 0x48 */
    .quad 0
.type tarwin_x64_ap_cpu_id, @object
tarwin_x64_ap_cpu_id:            /* 0x50 */
    .quad 0
.type tarwin_x64_ap_status, @object
tarwin_x64_ap_status:            /* 0x58 */
    .quad 0
.type tarwin_x64_ap_far_target, @object
tarwin_x64_ap_far_target:        /* 0x60: offset32 + selector16 */
    .long 0
    .word 0
    .word 0
.type tarwin_x64_ap_gdtr, @object
tarwin_x64_ap_gdtr:              /* 0x68: limit16 + base32 */
    .word 31
    .long 0
    .word 0
.type tarwin_x64_ap_gdtr64, @object
tarwin_x64_ap_gdtr64:            /* 0x70: limit16 + base64 */
    .word 31
    .quad 0
    .space 6, 0
.type tarwin_x64_ap_gdt, @object
tarwin_x64_ap_gdt:               /* 0x80 */
    .quad 0
    .quad 0x00cf9b000000ffff      /* 0x08: flat 32-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
    .quad 0x00af9b000000ffff      /* 0x18: flat 64-bit code */
    .space 0xa0 - (. - tarwin_x64_ap_trampoline_start), 0
.type tarwin_x64_ap_high_half, @object
tarwin_x64_ap_high_half:         /* 0xa0 */
    .quad 0
    .space 0x100 - (. - tarwin_x64_ap_trampoline_start), 0

.equ TARWIN_X64_AP_OFF_MAGIC, tarwin_x64_ap_magic - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_CR0, tarwin_x64_ap_boot_cr0 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_CR3, tarwin_x64_ap_boot_cr3 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_CR4, tarwin_x64_ap_boot_cr4 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_EFER, tarwin_x64_ap_boot_efer - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_FAR, tarwin_x64_ap_far_target - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_GDTR, tarwin_x64_ap_gdtr - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_GDTR64, tarwin_x64_ap_gdtr64 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_GDT, tarwin_x64_ap_gdt - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_REAL, tarwin_x64_ap_real_entry - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_32, tarwin_x64_ap32 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_64, tarwin_x64_ap64 - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_OFF_ACPI, tarwin_x64_ap_acpi_entry - tarwin_x64_ap_trampoline_start
.equ TARWIN_X64_AP_MAGIC_VALUE, 0x50415854

.code16
.type tarwin_x64_ap_real_entry, @function
tarwin_x64_ap_real_entry:
    cli
    cld
    mov %cs, %ax
    mov %ax, %ds
    mov %ax, %es
    mov %ax, %ss
    xor %ebx, %ebx
    mov %cs, %bx
    shl $4, %ebx                  /* physical base of this trampoline page */

    mov $TARWIN_X64_AP_OFF_MAGIC, %si
    mov (%si), %eax
    cmp $TARWIN_X64_AP_MAGIC_VALUE, %eax
    jne tarwin_x64_ap_halt16

    mov %ebx, %eax
    add $TARWIN_X64_AP_OFF_GDT, %eax
    mov $TARWIN_X64_AP_OFF_GDTR, %si
    mov %eax, 2(%si)              /* physical base in the 16/32-bit GDTR */
    mov %ebx, %eax
    add $TARWIN_X64_AP_OFF_32, %eax
    mov $TARWIN_X64_AP_OFF_FAR, %si
    mov %eax, (%si)
    movw $0x8, 4(%si)             /* flat 32-bit code selector */

    mov $TARWIN_X64_AP_OFF_GDTR, %si
    lgdtl (%si)
    mov %cr0, %eax
    or $1, %eax                   /* CR0.PE, paging remains off */
    mov %eax, %cr0
    mov $TARWIN_X64_AP_OFF_FAR, %si
    ljmpl *(%si)

.type tarwin_x64_ap_halt16, @function
tarwin_x64_ap_halt16:
    cli
0:  hlt
    jmp 0b

.code32
.type tarwin_x64_ap32, @function
tarwin_x64_ap32:
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov %eax, %fs
    mov %eax, %gs

    mov TARWIN_X64_AP_OFF_CR4(%ebx), %eax
    mov %eax, %cr4
    mov TARWIN_X64_AP_OFF_CR3(%ebx), %eax
    mov %eax, %cr3               /* low secondary root, decision AX-023 */
    mov $0xc0000080, %ecx         /* IA32_EFER */
    mov TARWIN_X64_AP_OFF_EFER(%ebx), %eax
    mov TARWIN_X64_AP_OFF_EFER + 4(%ebx), %edx
    wrmsr
    mov TARWIN_X64_AP_OFF_CR0(%ebx), %eax
    mov %eax, %cr0               /* PE|PG and Tarwin's cache/write-protect state */

    mov %ebx, %eax
    add $TARWIN_X64_AP_OFF_64, %eax
    mov %eax, TARWIN_X64_AP_OFF_FAR(%ebx)
    movw $0x18, TARWIN_X64_AP_OFF_FAR + 4(%ebx)
    ljmp *TARWIN_X64_AP_OFF_FAR(%ebx)

.code64
/* Common 64-bit tail used by the real-mode transition.  Execution is still
 * in the low identity-mapped trampoline.  Every dynamic input comes from the
 * copied page through RIP-relative accesses; no static image address is used.
 */
.type tarwin_x64_ap64, @function
tarwin_x64_ap64:
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov %eax, %fs
    mov %eax, %gs
    jmp tarwin_x64_ap64_common

.space 0x300 - (. - tarwin_x64_ap_trampoline_start), 0

/* ACPI multiprocessor-wakeup entry. Firmware enters in 64-bit long mode with
 * paging enabled through identity translation. It may name this interior
 * entry address; unlike SIPI it does not start at offset zero.  Derive the
 * copied page base from the live RIP before touching absolute memory.
 */
.globl tarwin_x64_ap_acpi_entry
.balign 16
.type tarwin_x64_ap_acpi_entry, @function
tarwin_x64_ap_acpi_entry:
    lea 0(%rip), %rbx
    sub $TARWIN_X64_AP_OFF_ACPI + 7, %rbx
    cli
    cld
    /* Publish a 64-bit GDTR for our copied GDT.  The temporary stack in the
     * trampoline page exists only for the far return that reloads CS. */
    lea TARWIN_X64_AP_OFF_GDT(%rbx), %rax
    mov %rax, tarwin_x64_ap_gdtr64 + 2 - tarwin_x64_ap_trampoline_start(%rbx)
    lea TARWIN_X64_AP_OFF_GDTR64(%rbx), %rax
    lgdt (%rax)
    mov %rbx, %rsp
    add $0xf00, %rsp
    mov %rbx, %rax
    add $TARWIN_X64_AP_OFF_ACPI + 1f - tarwin_x64_ap_acpi_entry, %rax
    pushq $0x18
    pushq %rax
    lretq
1:
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov %eax, %fs
    mov %eax, %gs
    /* LA57 cannot be changed while paging is enabled.  The ACPI path is
     * valid only when firmware entered in the paging mode the kernel uses. */
    mov %cr4, %rax
    xor tarwin_x64_ap_boot_cr4(%rip), %rax
    test $0x1000, %rax            /* CR4.LA57 */
    jnz tarwin_x64_ap_halt64
    mov tarwin_x64_ap_boot_cr4(%rip), %rax
    mov %rax, %cr4
    mov tarwin_x64_ap_boot_cr3(%rip), %rax
    mov %rax, %cr3               /* the root identity-maps this page */
    mov $0xc0000080, %ecx
    mov tarwin_x64_ap_boot_efer(%rip), %rax
    mov tarwin_x64_ap_boot_efer(%rip), %rdx
    shr $32, %rdx
    wrmsr
    mov tarwin_x64_ap_boot_cr0(%rip), %rax
    mov %rax, %cr0
    jmp tarwin_x64_ap64_common

.type tarwin_x64_ap_halt64, @function
tarwin_x64_ap_halt64:
    cli
0:  hlt
    jmp 0b

/* Final transition.  Interrupts are off and the kernel secondary root is
 * active.  Activate mandatory supervisor CET before the first indirect jump
 * to kernel composition code; the token write uses WRSS, never an ordinary
 * store.  The first ordinary kernel entry receives the published x2APIC ID
 * in rdi and is otherwise owned entirely by the composition.
 */
.type tarwin_x64_ap64_common, @function
tarwin_x64_ap64_common:
    cmpl $TARWIN_X64_AP_MAGIC_VALUE, tarwin_x64_ap_magic(%rip)
    jne tarwin_x64_ap_halt64
    mov tarwin_x64_ap_stack_top(%rip), %rax
    test %rax, %rax
    je tarwin_x64_ap_halt64
    test $15, %rax
    jne tarwin_x64_ap_halt64
    mov tarwin_x64_ap_percpu_base(%rip), %rdi
    test %rdi, %rdi
    je tarwin_x64_ap_halt64
    test $63, %rdi
    jne tarwin_x64_ap_halt64
    mov tarwin_x64_ap_shadow_token(%rip), %rsi
    test %rsi, %rsi
    je tarwin_x64_ap_halt64
    test $7, %rsi
    jne tarwin_x64_ap_halt64
    mov tarwin_x64_ap_entry(%rip), %r8
    test %r8, %r8
    je tarwin_x64_ap_halt64

    mov %rax, %rsp
    xor %ebp, %ebp
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx         /* IA32_GS_BASE: kernel per-CPU base */
    wrmsr

    /* IA32_PAT is per logical processor and entry 6 must be WC before any
     * kernel or device leaf using Tarwin's cache-policy encoding is accessed.
     * Machine-wide admission has already required the mechanism for this AP;
     * write the complete image once and fail the CPU offline unless exact
     * readback proves it. */
    mov %rbx, %r9
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    bt $16, %edx                 /* CPUID.1:EDX bit 16: PAT */
    jnc tarwin_x64_ap_halt64
    mov $0x277, %ecx             /* IA32_PAT */
    mov $TARWIN_X64_PAT_IMAGE_LO, %eax
    mov $TARWIN_X64_PAT_IMAGE_HI, %edx
    wrmsr
    rdmsr
    cmp $TARWIN_X64_PAT_IMAGE_LO, %eax
    jne tarwin_x64_ap_halt64
    cmp $TARWIN_X64_PAT_IMAGE_HI, %edx
    jne tarwin_x64_ap_halt64
    mov %r9, %rbx

    /* IA32_S_CET: enable WRSS first, construct the end-of-stack restore
     * token, then publish Tarwin's complete supervisor-CET state before
     * RSTORSSP activates the stack.  No CALL executes while enforcement is
     * without a valid SSP because this sequence is straight-line assembly.
     */
    mov $0x6a2, %ecx              /* IA32_S_CET */
    mov $3, %eax                  /* SH_STK_EN | WR_SHSTK_EN: WRSS needs both */
    xor %edx, %edx
    wrmsr
    lea 8(%rsi), %rax
    or $1, %rax                   /* 64-bit restore token: token+8|1 */
    wrssq %rax, (%rsi)
    mov tarwin_x64_ap_supervisor_cet(%rip), %rax
    mov tarwin_x64_ap_supervisor_cet(%rip), %rdx
    shr $32, %rdx
    wrmsr
    rstorssp (%rsi)
    mov $1, %edi
    incsspq %rdi                /* discard the previous-SSP token; no prior stack exists */

    movq $1, tarwin_x64_ap_status(%rip)
    mov tarwin_x64_ap_cpu_id(%rip), %rdi
    /* Enter the kernel half through the architecture's own secondary
     * entry when the handoff published one: the trampoline executes in
     * the low half, where LASS would fault the next fetch, so the control
     * can be armed only after the first upper-half fetch.  The template
     * is position-independent, so the kernel-half address arrives as data
     * in the copied page; a zero field is the legacy handoff and jumps to
     * the composition entry directly. */
    mov tarwin_x64_ap_high_half(%rip), %rax
    test %rax, %rax
    je 1f
    jmp *%rax
1:  jmp *%r8
    ud2

    .space 4096 - (. - tarwin_x64_ap_trampoline_start), 0
.globl tarwin_x64_ap_trampoline_end
tarwin_x64_ap_trampoline_end:

.section .text.tarwin_x64_entry, "ax", @progbits
.balign 16
.globl tarwin_x64_ap_trampoline_address
.type tarwin_x64_ap_trampoline_address, @function
tarwin_x64_ap_trampoline_address:
    endbr64
    lea tarwin_x64_ap_trampoline_start(%rip), %rax
    ret

/* Kernel-image virtual address of the secondary CPU's first upper-half
 * entry, for the high-half handoff word of a copied trampoline. */
.balign 16
.globl tarwin_x64_secondary_high_half_entry_address
.type tarwin_x64_secondary_high_half_entry_address, @function
tarwin_x64_secondary_high_half_entry_address:
    endbr64
    lea tarwin_x64_secondary_high_half_entry(%rip), %rax
    ret

/*
 * uint64_t tarwin_x64_enter_translation(transition_cr3, continuation,
 *                                       stack_top, argument)
 *
 * Move the boot CPU from the boot loader's identity map (section 6.6) to the
 * kernel's own tables.  `transition_cr3` is a root that maps this routine's
 * pages at the addresses they run at now and holds the kernel half; the
 * instructions after the CR3 load are therefore fetched at the same
 * addresses through the new root.  The routine then moves to `stack_top`,
 * and jumps to `continuation` with `argument` in rdi, the stack as a call
 * leaves it (a zero return address: the continuation never returns) and rbp
 * zero.  EFER.NXE is set first because the kernel's tables use
 * execute-disable in every writable leaf, and CR4.PGE because its leaves are
 * global.
 *
 * Nothing is changed and 0 is returned when interrupts are enabled, the root
 * is zero or not page aligned, CR4.PCIDE is set (the low CR3 bits would be a
 * PCID), the continuation or the stack is not in the upper half, the stack is
 * not 16-byte aligned, or the CPU has no execute-disable.  It does not return
 * otherwise.
 */
.balign 16
.globl tarwin_x64_enter_translation
.type tarwin_x64_enter_translation, @function
tarwin_x64_enter_translation:
    endbr64
    pushfq
    pop %rax
    test $0x200, %eax
    jnz 9f
    test %rdi, %rdi
    jz 9f
    test $0xfff, %edi
    jnz 9f
    mov %cr4, %rax
    test $0x20000, %eax         /* PCIDE */
    jnz 9f
    bt $63, %rsi
    jnc 9f
    bt $63, %rdx
    jnc 9f
    test $15, %edx
    jnz 9f
    mov %rdx, %r9               /* stack top; CPUID and WRMSR own rdx */
    mov %rcx, %r8               /* argument */
    mov %rbx, %r10              /* CPUID owns rbx; restored on both paths */
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb 8f
    mov $0x80000001, %eax
    cpuid
    bt $20, %edx                /* execute-disable */
    jnc 8f
    mov %r10, %rbx
    mov $0xc0000080, %ecx       /* IA32_EFER */
    rdmsr
    or $0x800, %eax             /* NXE */
    wrmsr
    mov %cr4, %rax
    or $0x80, %rax              /* PGE */
    mov %rax, %cr4
    mov %rdi, %cr3
    mov %r9, %rsp
    xor %ebp, %ebp
    mov %r8, %rdi
    push %rbp                   /* the return address a call would leave */
    jmp *%rsi
8:  mov %r10, %rbx
9:  xor %eax, %eax
    ret
tarwin_x64_enter_translation_end:

/* The first and one-past-last address of the routine above as the CPU sees
 * them now, for the transition root's identity mapping. */
.balign 16
.globl tarwin_x64_enter_translation_start_address
.type tarwin_x64_enter_translation_start_address, @function
tarwin_x64_enter_translation_start_address:
    endbr64
    lea tarwin_x64_enter_translation(%rip), %rax
    ret
.balign 16
.globl tarwin_x64_enter_translation_end_address
.type tarwin_x64_enter_translation_end_address, @function
tarwin_x64_enter_translation_end_address:
    endbr64
    lea tarwin_x64_enter_translation_end(%rip), %rax
    ret

/*
 * uint64_t tarwin_x64_retire_transition_root(kernel_cr3, transition_root)
 *
 * Replace the transition root with the kernel root, which has no lower half:
 * the CR3 load drops every identity translation (they are not global).
 * Refused with 0, nothing changed, unless the live root is
 * `transition_root`, `kernel_cr3` is a different nonzero page-aligned root,
 * CR4.PCIDE is clear, and everything the CPU needs after the switch is in
 * the upper half: this code, its return address, the stack, and the GDT and
 * IDT bases (an exception through a lower-half IDT would be a triple fault).
 * Returns 1 once the kernel root is live.
 */
.balign 16
.globl tarwin_x64_retire_transition_root
.type tarwin_x64_retire_transition_root, @function
tarwin_x64_retire_transition_root:
    endbr64
    test %rdi, %rdi
    jz 9f
    test $0xfff, %edi
    jnz 9f
    cmp %rdi, %rsi
    je 9f
    mov %cr4, %rax
    test $0x20000, %eax         /* PCIDE */
    jnz 9f
    mov %cr3, %rax
    and $-4096, %rax
    cmp %rax, %rsi
    jne 9f
    lea 9f(%rip), %rax
    bt $63, %rax
    jnc 9f
    bt $63, %rsp
    jnc 9f
    mov (%rsp), %rax
    bt $63, %rax
    jnc 9f
    sub $16, %rsp
    sgdt (%rsp)
    mov 2(%rsp), %rax
    sidt (%rsp)
    mov 2(%rsp), %rdx
    add $16, %rsp
    bt $63, %rax
    jnc 9f
    bt $63, %rdx
    jnc 9f
    mov %rdi, %cr3
    /* Linear Address Space Separation (section 5.1, used when present).
     * This is the first point where every fetch and data access of the
     * running CPU is in the upper half by construction: the kernel root
     * has no lower half, and the validation above proved this code, the
     * stack, the return address and the GDT and IDT bases upper-half.
     * CPUID.(7,1).EAX bit 6 enumerates LASS; CR4 bit 27 arms it.  User
     * copies keep working exactly because STAC lifts LASS for data
     * accesses while AC is set; instruction fetches from the user half
     * stay blocked, which is the mechanism's point. */
    mov %rbx, %r10
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 7f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax             /* leaf 7 subleaf count above zero */
    je 7f
    mov $7, %eax
    mov $1, %ecx
    cpuid
    bt $6, %eax                 /* CPUID.(7,1).EAX bit 6: LASS */
    jnc 7f
    mov %cr4, %rax
    or $0x8000000, %rax         /* CR4 bit 27: LASS */
    mov %rax, %cr4
7:  mov %r10, %rbx
    mov $1, %eax
    ret
9:  xor %eax, %eax
    ret

/*
 * The five-level paging switch (section 5.1: LA57 is used when present).
 * The boot loader hands the kernel a CPU in four-level long mode (section
 * 6.6) and CR4.LA57 cannot change while paging is on, so the boot CPU leaves
 * long mode for a moment: compatibility mode, paging off, CR4.LA57 on, the
 * five-level root in CR3, paging on, 64-bit mode again. All of that runs at
 * physical addresses below 4 GiB, from one page the composition filled from
 * this template (X64FiveLevelSwitch in PagingModeSwitch.swift) and that is
 * identity-mapped, read-execute, by the root live at each paging step.
 *
 * The template is position independent and never writes its page: the
 * fields that depend on where the copy lies (the two far pointers and the
 * descriptor-table base) are published with it. Its descriptors have their
 * accessed bits set, so loading them stores nothing either. Offsets:
 *   0x00 64-bit entry          0x08 magic "TX57"
 *   0x10 five-level root       0x18 continuation
 *   0x20 stack top             0x28 argument
 *   0x30 far pointer to the 32-bit part (offset32, selector 0x08)
 *   0x38 far pointer to the 64-bit part (offset32, selector 0x18)
 *   0x40 descriptor-table register image (limit16, base64)
 *   0x50 descriptors: null, 32-bit code, data, 64-bit code
 *   0x70 code
 * Every far target begins with a landing pad: an indirect far jump is a
 * tracked branch where supervisor indirect-branch tracking is already on.
 */
.section .text.tarwin_x64_five_level_switch, "ax", @progbits
.balign 64
.globl tarwin_x64_five_level_switch_start
.type tarwin_x64_five_level_switch_start, @object
tarwin_x64_five_level_switch_start:
.Ltarwin_x64_five_level_switch_base:
.type tarwin_x64_five_level_switch_entry, @function
tarwin_x64_five_level_switch_entry:
    endbr64
    jmp tarwin_x64_five_level_switch_long
    .balign 8
.type tarwin_x64_five_level_switch_magic, @object
tarwin_x64_five_level_switch_magic:          /* 0x08 */
    .long 0x37355854              /* "TX57" little endian */
    .long 0
.type tarwin_x64_five_level_switch_root, @object
tarwin_x64_five_level_switch_root:           /* 0x10 */
    .quad 0
.type tarwin_x64_five_level_switch_continuation, @object
tarwin_x64_five_level_switch_continuation:   /* 0x18 */
    .quad 0
.type tarwin_x64_five_level_switch_stack_top, @object
tarwin_x64_five_level_switch_stack_top:      /* 0x20 */
    .quad 0
.type tarwin_x64_five_level_switch_argument, @object
tarwin_x64_five_level_switch_argument:       /* 0x28 */
    .quad 0
.type tarwin_x64_five_level_switch_far32, @object
tarwin_x64_five_level_switch_far32:          /* 0x30 */
    .long 0
    .word 0x08
    .word 0
.type tarwin_x64_five_level_switch_far64, @object
tarwin_x64_five_level_switch_far64:          /* 0x38 */
    .long 0
    .word 0x18
    .word 0
.type tarwin_x64_five_level_switch_gdtr, @object
tarwin_x64_five_level_switch_gdtr:           /* 0x40 */
    .word 31
    .quad 0
    .space 6, 0
.type tarwin_x64_five_level_switch_gdt, @object
tarwin_x64_five_level_switch_gdt:            /* 0x50 */
    .quad 0
    .quad 0x00cf9b000000ffff      /* 0x08: flat 32-bit code, accessed */
    .quad 0x00cf93000000ffff      /* 0x10: flat data, accessed */
    .quad 0x00af9b000000ffff      /* 0x18: flat 64-bit code, accessed */

.equ TARWIN_X64_FIVE_LEVEL_OFF_ROOT, tarwin_x64_five_level_switch_root - tarwin_x64_five_level_switch_start
.equ TARWIN_X64_FIVE_LEVEL_OFF_FAR64, tarwin_x64_five_level_switch_far64 - tarwin_x64_five_level_switch_start

.type tarwin_x64_five_level_switch_long, @function
tarwin_x64_five_level_switch_long:           /* 0x70 */
    lea .Ltarwin_x64_five_level_switch_base(%rip), %rbx
    cmpl $0x37355854, tarwin_x64_five_level_switch_magic(%rip)
    jne tarwin_x64_five_level_switch_halt
    lgdt tarwin_x64_five_level_switch_gdtr(%rip)
    ljmpl *tarwin_x64_five_level_switch_far32(%rip)

.type tarwin_x64_five_level_switch_halt, @function
tarwin_x64_five_level_switch_halt:
    cli
0:  hlt
    jmp 0b

.code32
.type tarwin_x64_five_level_switch_32, @function
tarwin_x64_five_level_switch_32:
    endbr32
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov %cr0, %eax
    and $0x7fffffff, %eax         /* paging off: the CPU leaves long mode */
    mov %eax, %cr0
    mov %cr4, %eax
    or $0x1000, %eax              /* LA57 */
    mov %eax, %cr4
    mov TARWIN_X64_FIVE_LEVEL_OFF_ROOT(%ebx), %eax
    mov %eax, %cr3                /* the five-level root, below 4 GiB */
    mov %cr0, %eax
    or $0x80000000, %eax          /* paging on: long mode, five levels */
    mov %eax, %cr0
    ljmp *TARWIN_X64_FIVE_LEVEL_OFF_FAR64(%ebx)

.code64
.type tarwin_x64_five_level_switch_64, @function
tarwin_x64_five_level_switch_64:
    endbr64
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov tarwin_x64_five_level_switch_continuation(%rip), %rsi
    mov tarwin_x64_five_level_switch_stack_top(%rip), %rsp
    mov tarwin_x64_five_level_switch_argument(%rip), %rdi
    xor %ebp, %ebp
    push %rbp                   /* the return address a call would leave */
    jmp *%rsi
    ud2
.globl tarwin_x64_five_level_switch_end
tarwin_x64_five_level_switch_end:

.equ TARWIN_X64_FIVE_LEVEL_OFF_32, tarwin_x64_five_level_switch_32 - tarwin_x64_five_level_switch_start
.equ TARWIN_X64_FIVE_LEVEL_OFF_64, tarwin_x64_five_level_switch_64 - tarwin_x64_five_level_switch_start

.section .text.tarwin_x64_entry, "ax", @progbits

/* Where the template is in the image, and the offsets of its two far
 * targets, for the publication. */
.balign 16
.globl tarwin_x64_five_level_switch_address
.type tarwin_x64_five_level_switch_address, @function
tarwin_x64_five_level_switch_address:
    endbr64
    lea tarwin_x64_five_level_switch_start(%rip), %rax
    ret
.balign 16
.globl tarwin_x64_five_level_switch_bytes
.type tarwin_x64_five_level_switch_bytes, @function
tarwin_x64_five_level_switch_bytes:
    endbr64
    mov $(tarwin_x64_five_level_switch_end - tarwin_x64_five_level_switch_start), %eax
    ret
.balign 16
.globl tarwin_x64_five_level_switch_targets
.type tarwin_x64_five_level_switch_targets, @function
tarwin_x64_five_level_switch_targets:
    endbr64
    mov $(TARWIN_X64_FIVE_LEVEL_OFF_64 << 16 | TARWIN_X64_FIVE_LEVEL_OFF_32), %eax
    ret

/*
 * uint64_t tarwin_x64_enter_five_level(hop_cr3, switch_page)
 *
 * Start the switch above. `hop_cr3` is a four-level root that identity-maps
 * this routine's pages and `switch_page`, the published copy of the
 * template; the live root (the boot loader's) need not map that page. The
 * routine loads the hop root and jumps to the copy; it uses no stack after
 * the load, since the hop root maps none.
 *
 * Nothing is changed and 0 is returned when interrupts are enabled, a root
 * or the page is zero or not page aligned, the page is not below 4 GiB,
 * CR4.PCIDE or CR4.LA57 is set, a supervisor shadow stack is active (its
 * pointer would not survive compatibility mode), or the CPU has no
 * five-level paging or no execute-disable. It does not return otherwise.
 * EFER.NXE and CR4.PGE are set first, as tarwin_x64_enter_translation sets
 * them, because the five-level root uses both.
 */
.balign 16
.globl tarwin_x64_enter_five_level
.type tarwin_x64_enter_five_level, @function
tarwin_x64_enter_five_level:
    endbr64
    pushfq
    pop %rax
    test $0x200, %eax
    jnz 9f
    test %rdi, %rdi
    jz 9f
    test $0xfff, %edi
    jnz 9f
    test %rsi, %rsi
    jz 9f
    test $0xfff, %esi
    jnz 9f
    mov %rsi, %rax
    shr $32, %rax
    jnz 9f
    mov %cr4, %rax
    test $0x21000, %eax         /* PCIDE, LA57 */
    jnz 9f
    test $0x800000, %eax        /* CET */
    jz 1f
    mov $0x6a2, %ecx            /* IA32_S_CET */
    rdmsr
    test $1, %eax               /* SH_STK_EN */
    jnz 9f
1:  mov %rbx, %r10              /* CPUID owns rbx; restored on a refusal */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 8f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    bt $16, %ecx                /* five-level paging */
    jnc 8f
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb 8f
    mov $0x80000001, %eax
    cpuid
    bt $20, %edx                /* execute-disable */
    jnc 8f
    mov $0xc0000080, %ecx       /* IA32_EFER */
    rdmsr
    or $0x800, %eax             /* NXE */
    wrmsr
    mov %cr4, %rax
    or $0x80, %rax              /* PGE */
    mov %rax, %cr4
    mov %rdi, %cr3
    jmp *%rsi
8:  mov %r10, %rbx
9:  xor %eax, %eax
    ret
tarwin_x64_enter_five_level_end:

.balign 16
.globl tarwin_x64_enter_five_level_start_address
.type tarwin_x64_enter_five_level_start_address, @function
tarwin_x64_enter_five_level_start_address:
    endbr64
    lea tarwin_x64_enter_five_level(%rip), %rax
    ret
.balign 16
.globl tarwin_x64_enter_five_level_end_address
.type tarwin_x64_enter_five_level_end_address, @function
tarwin_x64_enter_five_level_end_address:
    endbr64
    lea tarwin_x64_enter_five_level_end(%rip), %rax
    ret

.balign 16
.globl tarwin_x64_kernel_entry
.type tarwin_x64_kernel_entry, @function
tarwin_x64_kernel_entry:
    endbr64
    cli
    cld
    mov %rdi, %r12              /* physical TBIB address; CPUID owns rbx */

    /* Section 6.7: this CPU's security features are on before any other
     * kernel code runs.  Each control is set exactly where CPUID enumerates
     * it, so no reserved bit is written; a CPU that lacks a mandatory one is
     * refused by the bootstrap's feature admission, which can say so.  CR0.WP
     * is the architectural precondition of CR4.CET and of read-only kernel
     * memory.  The supervisor shadow stack needs a shadow-stack page, which
     * the boot loader's identity map does not hold: the bootstrap activates
     * it through tarwin_x64_activate_shadow_stack on the kernel's own tables.
     */
    mov %cr0, %rax
    or $0x10000, %rax           /* WP */
    mov %rax, %cr0
    xor %esi, %esi              /* CR4 bits to set */
    xor %edi, %edi              /* IA32_S_CET value */
    xor %eax, %eax
    cpuid
    mov %eax, %r10d             /* maximum basic leaf; CPUID does not own r10 */
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %eax
    and $0x80, %eax             /* CPUID.(7,0).EBX bit 7: SMEP */
    shl $13, %eax               /* CR4 bit 20 */
    or %eax, %esi
    mov %ebx, %eax
    and $0x100000, %eax         /* EBX bit 20: SMAP */
    shl $1, %eax                /* CR4 bit 21 */
    or %eax, %esi
    mov %ecx, %eax
    and $0x4, %eax              /* ECX bit 2: UMIP */
    shl $9, %eax                /* CR4 bit 11 */
    or %eax, %esi
    mov %ecx, %eax
    and $0x8, %eax              /* ECX bit 3: user protection keys */
    shl $19, %eax               /* CR4 bit 22: PKE */
    or %eax, %esi
    mov %ecx, %eax
    and $0x80, %eax             /* ECX bit 7: CET shadow stacks */
    shl $16, %eax               /* CR4 bit 23: CET */
    or %eax, %esi
    mov %edx, %eax
    and $0x100000, %eax         /* EDX bit 20: CET indirect branch tracking */
    shl $3, %eax                /* CR4 bit 23: CET */
    or %eax, %esi
    shr $18, %edx
    and $4, %edx                /* IA32_S_CET bit 2: ENDBR_EN */
    mov %edx, %edi
1:  mov %cr4, %rax
    or %rsi, %rax
    mov %rax, %cr4
    test $0x200000, %esi
    je 2f
    clac                        /* SMAP is live with user access closed */
2:  test $0x800000, %esi
    je 3f
    mov %edi, %eax              /* tracking on where enumerated, else all off */
    xor %edx, %edx
    mov $0x6a2, %ecx            /* IA32_S_CET */
    wrmsr
3:
    /* Publish the complete PAT image before any kernel code can use Tarwin's
     * cache-policy leaf encodings.  A CPU without CPUID.1:EDX[16] is left
     * unwritten so bootstrap admission can report the missing mandatory
     * mechanism; a CPU whose write does not read back exactly cannot provide
     * the memory-type contract at all and is kept offline. */
    cmp $1, %r10d
    jb 4f
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    bt $16, %edx                 /* CPUID.1:EDX bit 16: PAT */
    jnc 4f
    mov $0x277, %ecx             /* IA32_PAT */
    mov $TARWIN_X64_PAT_IMAGE_LO, %eax
    mov $TARWIN_X64_PAT_IMAGE_HI, %edx
    wrmsr
    rdmsr
    cmp $TARWIN_X64_PAT_IMAGE_LO, %eax
    jne 5f
    cmp $TARWIN_X64_PAT_IMAGE_HI, %edx
    je 4f
5:  cli
6:  hlt
    jmp 6b
4:
    lea tarwin_x64_boot_stack_top(%rip), %rsp
    and $-16, %rsp
    xor %ebp, %ebp
    mov %r12, %rdi
    call tarwin_kernel_bootstrap
    /* The bootstrap contract is noreturn.  A return is a fatal composition
     * error; keep the CPU offline rather than executing stale input state.
     */
    cli
0:  hlt
    jmp 0b

/* The first upper-half instruction fetch of a secondary CPU.  The copied
 * trampoline reaches here with the kernel secondary root active, supervisor
 * CET live, kernel GS published, the APIC id in rdi and the composition's
 * entry in r8.  Arm LASS where the machine enumerates it — every access of
 * this CPU is upper-half from the first fetch here, exactly as the boot
 * CPU's are once tarwin_x64_retire_transition_root has run — then join the
 * composition.  rbx is the only callee-saved register CPUID owns.
 */
.balign 16
.globl tarwin_x64_secondary_high_half_entry
.type tarwin_x64_secondary_high_half_entry, @function
tarwin_x64_secondary_high_half_entry:
    endbr64
    mov %rbx, %r9
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax
    je 1f
    mov $7, %eax
    mov $1, %ecx
    cpuid
    bt $6, %eax                 /* CPUID.(7,1).EAX bit 6: LASS */
    jnc 1f
    mov %cr4, %rax
    or $0x8000000, %rax         /* CR4 bit 27: LASS */
    mov %rax, %cr4
1:  mov %r9, %rbx
    jmp *%r8
    ud2

/* The composition supplies tarwin_kernel_thread_exit.  Initial machine
 * contexts carry their entry in rbx and argument in rbp; the first switch to
 * them returns here because the context's instruction pointer names this
 * symbol.  ENDBR64 is required: kernel IBT is mandatory on Tarwin x64.
 */
.balign 16
.globl tarwin_x64_thread_entry
.type tarwin_x64_thread_entry, @function
tarwin_x64_thread_entry:
    endbr64
    mov %rbp, %rdi
    call *%rbx
    call tarwin_kernel_thread_exit
    /* Thread entry functions and the exit call are noreturn. */
    ud2

/* Initialize one 1,152-byte machine context.  Arguments:
 *   rdi = 64-byte-aligned context storage
 *   rsi = 16-byte-aligned kernel stack top
 *   rdx = thread entry, rcx = thread argument
 *   r8  = shadow-stack restore-token address, or zero while CET is inactive
 * Result: eax = 1 on exact validation, zero otherwise.
 * The context XSAVE image is zero except for the reset MXCSR value. Its zero
 * XSTATE_BV header makes standard-form XRSTOR initialize x87 state, every XMM
 * register and every AVX high lane. Standard-form XRSTOR is deliberately
 * special here: it still loads MXCSR from the legacy image even when the SSE
 * component bit is clear, so a zeroed image without this reset control word
 * would not produce architectural initial state.
 */
.balign 16
.globl tarwin_x64_context_init
.type tarwin_x64_context_init, @function
tarwin_x64_context_init:
    test %rdi, %rdi
    je 9f
    test %rdx, %rdx
    je 9f
    test $63, %rdi
    jne 9f
    test $15, %rsi
    jne 9f
    mov %rdi, %r9
    xor %eax, %eax
    mov $(TARWIN_X64_CONTEXT_SIZE / 8), %r10d
1:  mov %rax, (%r9)
    add $8, %r9
    dec %r10d
    jne 1b
    mov %rdx, TARWIN_X64_CONTEXT_RBX(%rdi)
    mov %rcx, TARWIN_X64_CONTEXT_RBP(%rdi)
    lea tarwin_x64_thread_entry(%rip), %r9
    sub $8, %rsi
    mov %rsi, TARWIN_X64_CONTEXT_RSP(%rdi)
    mov %r9, (%rsi)               /* first context switch returns here */
    mov %r9, TARWIN_X64_CONTEXT_RIP(%rdi)
    mov %r8, TARWIN_X64_CONTEXT_SHADOW_TOKEN(%rdi)
    movl $TARWIN_X64_MXCSR_RESET, TARWIN_X64_CONTEXT_XSAVE_MXCSR(%rdi)
    mov $1, %eax
    ret
9:  xor %eax, %eax
    ret

/* Process-boundary form of the machine-context switch.  IA32_PRED_CMD.IBPB
 * is written before the outgoing thread's state leaves the predictor pipeline
 * domain and before the incoming thread can execute, and the return stack
 * buffer is then overwritten, because IBPB is not guaranteed to clear return
 * predictions on every CPU; the actual register and
 * XSAVE transition then remains exactly the ordinary primitive.  Availability
 * is machine evidence owned by the scheduler composition: this entry must only
 * be selected when CPUID proves IBPB.  WRMSR clobbers only ecx/eax/edx, so the
 * System V context arguments in rdi/rsi pass through unchanged.
 */
.balign 16
.globl tarwin_x64_context_switch_process
.type tarwin_x64_context_switch_process, @function
tarwin_x64_context_switch_process:
    endbr64
    test $63, %rdi
    jne 9f
    test $63, %rsi
    jne 9f
    mov $0x49, %ecx              /* IA32_PRED_CMD */
    mov $1, %eax                 /* IBPB */
    xor %edx, %edx
    wrmsr
    call tarwin_x64_fill_return_stack   /* IBPB need not clear return predictions */
    jmp tarwin_x64_context_switch
9:  ud2

/* Save the outgoing kernel thread's callee-owned integer state and its eager
 * x87/SSE/AVX state, then restore the incoming context.  Interrupt exclusion,
 * queue ownership and pinned context storage are scheduler invariants.  The
 * XSAVE mask x87|SSE|AVX is Tarwin's mandatory ordinary-vector state; XFD-
 * controlled AMX and any optional wider architectural units are lazy state
 * owned by the scheduler composition, not silently discarded here.
 */
.balign 16
.globl tarwin_x64_context_switch
.type tarwin_x64_context_switch, @function
tarwin_x64_context_switch:
    endbr64
    test $63, %rdi
    jne 8f
    test $63, %rsi
    jne 8f
    mov %rbx, TARWIN_X64_CONTEXT_RBX(%rdi)
    mov %rbp, TARWIN_X64_CONTEXT_RBP(%rdi)
    mov %r12, TARWIN_X64_CONTEXT_R12(%rdi)
    mov %r13, TARWIN_X64_CONTEXT_R13(%rdi)
    mov %r14, TARWIN_X64_CONTEXT_R14(%rdi)
    mov %r15, TARWIN_X64_CONTEXT_R15(%rdi)
    mov %rsp, TARWIN_X64_CONTEXT_RSP(%rdi)
    mov (%rsp), %rax             /* continuation return address */
    mov %rax, TARWIN_X64_CONTEXT_RIP(%rdi)

    /* PKRU is user machine state but is outside Tarwin's ordinary XSAVE
     * mask. Save and restore it explicitly whenever PKE is active. The
     * register is zero in a first context, the architectural all-open state.
     */
    mov %cr4, %rax
    test $0x400000, %eax         /* CR4.PKE */
    je 5f
    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    mov %rax, TARWIN_X64_CONTEXT_PKRU(%rdi)
5:
    mov $7, %eax
    xor %edx, %edx
    xsave64 TARWIN_X64_CONTEXT_XSAVE(%rdi)

    mov TARWIN_X64_CONTEXT_RSP(%rsi), %rsp
    mov $7, %eax
    xor %edx, %edx
    xrstor64 TARWIN_X64_CONTEXT_XSAVE(%rsi)
    mov %cr4, %rax
    test $0x400000, %eax         /* CR4.PKE */
    je 6f
    mov TARWIN_X64_CONTEXT_PKRU(%rsi), %rax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
6:

    /* Switch supervisor shadow stacks with the architected restore-token
     * handoff.  RDSSP is a NOP while CET is inactive, so the seeded value one
     * selects the non-CET boot path.  When active, remember where SAVEPREVSSP
     * will place the outgoing thread's next restore token (SSP is 8-byte
     * aligned in 64-bit mode), restore the incoming token, then immediately
     * save the previous stack.  RSTORSSP's CF must reach SAVEPREVSSP intact;
     * the two instructions are therefore adjacent with no flag-writing work
     * between them.
     */
    mov $1, %eax
    rdsspq %rax
    cmp $1, %rax
    je 7f
    mov %rax, %rdx
    sub $8, %rdx
    mov %rdx, TARWIN_X64_CONTEXT_SHADOW_TOKEN(%rdi)
    mov TARWIN_X64_CONTEXT_SHADOW_TOKEN(%rsi), %rcx
    rstorssp (%rcx)
    saveprevssp
7:
    mov TARWIN_X64_CONTEXT_RBX(%rsi), %rbx
    mov TARWIN_X64_CONTEXT_RBP(%rsi), %rbp
    mov TARWIN_X64_CONTEXT_R12(%rsi), %r12
    mov TARWIN_X64_CONTEXT_R13(%rsi), %r13
    mov TARWIN_X64_CONTEXT_R14(%rsi), %r14
    mov TARWIN_X64_CONTEXT_R15(%rsi), %r15
    mov TARWIN_X64_CONTEXT_RIP(%rsi), %rax
    cmp %rax, (%rsp)
    jne 8f
    /* RET, never a NOTRACK indirect jump, is the context-switch control
     * transfer.  IBT remains enforced for every true indirect branch while
     * the shadow stack checks this backward edge against the continuation.
     */
    ret
8:  ud2

/* Process-boundary form of the complete eager-vector switch.  WRMSR uses
 * ecx/edx/eax, so the two XSAVE storage arguments live in r9/r10 across the
 * barrier and are restored before tail-entering the unchanged primitive.
 */
.balign 16
.globl tarwin_x64_context_switch_process_xsave
.type tarwin_x64_context_switch_process_xsave, @function
tarwin_x64_context_switch_process_xsave:
    endbr64
    test $63, %rdi
    jne 9f
    test $63, %rsi
    jne 9f
    mov %rdx, %r9
    mov %rcx, %r10
    mov $0x49, %ecx              /* IA32_PRED_CMD */
    mov $1, %eax                 /* IBPB */
    xor %edx, %edx
    wrmsr
    call tarwin_x64_fill_return_stack   /* clobbers rax and ecx only */
    mov %r9, %rdx
    mov %r10, %rcx
    jmp tarwin_x64_context_switch_xsave
9:  ud2

/* Complete eager-vector machine-context switch.  Arguments:
 *   rdi/rsi = save/restore machine contexts
 *   rdx/rcx = save/restore 64-byte-aligned standard-XSAVE images
 *   r8      = complete eager component mask (x87|SSE|AVX plus every exposed
 *             wider ordinary component; AMX is never part of this contract)
 * The extended images are separate because AVX-512 state does not fit in the
 * baseline context's fixed 1 KiB image.  The integer and CET transition is
 * identical to the ordinary primitive, while the complete outgoing vector
 * file is saved before the incoming image is restored.  The incoming image
 * is restored before the final register handoff: no kernel floating-point or
 * vector instruction executes in the interval, so architectural state never
 * becomes visible to the wrong thread.  A first-entered thread starts from a
 * zero-XSTATE_BV initial image whose legacy MXCSR field carries the reset
 * value: standard-form XRSTOR initializes the clear components but still
 * consumes that control word from memory.
 */
.balign 16
.globl tarwin_x64_context_switch_xsave
.type tarwin_x64_context_switch_xsave, @function
tarwin_x64_context_switch_xsave:
    endbr64
    test $63, %rdi
    jne 8f
    test $63, %rsi
    jne 8f
    test $63, %rdx
    jne 8f
    test $63, %rcx
    jne 8f
    cmp $TARWIN_X64_XSAVE_EAGER_AVX512_MASK, %r8
    je 6f                     /* exact eager baseline|AVX512, never AMX */
    cmp $TARWIN_X64_XSAVE_EAGER_APX_MASK, %r8
    je 6f                     /* baseline and R16...R31 */
    cmp $TARWIN_X64_XSAVE_EAGER_AVX512_APX_MASK, %r8
    jne 8f                    /* no other set is an eager image */
6:

    mov %rdx, %r9             /* outgoing XSAVE storage */
    mov %rcx, %r10            /* incoming XSAVE storage */

    mov %rbx, TARWIN_X64_CONTEXT_RBX(%rdi)
    mov %rbp, TARWIN_X64_CONTEXT_RBP(%rdi)
    mov %r12, TARWIN_X64_CONTEXT_R12(%rdi)
    mov %r13, TARWIN_X64_CONTEXT_R13(%rdi)
    mov %r14, TARWIN_X64_CONTEXT_R14(%rdi)
    mov %r15, TARWIN_X64_CONTEXT_R15(%rdi)
    mov %rsp, TARWIN_X64_CONTEXT_RSP(%rdi)
    mov (%rsp), %rax
    mov %rax, TARWIN_X64_CONTEXT_RIP(%rdi)

    mov %cr4, %rax
    test $0x400000, %eax         /* CR4.PKE */
    je 5f
    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    mov %rax, TARWIN_X64_CONTEXT_PKRU(%rdi)
5:
    mov %r8, %rax
    mov %r8, %rdx
    shr $32, %rdx
    xsave64 (%r9)

    mov TARWIN_X64_CONTEXT_RSP(%rsi), %rsp

    mov %r8, %rax
    mov %r8, %rdx
    shr $32, %rdx
    xrstor64 (%r10)
    mov %cr4, %rax
    test $0x400000, %eax         /* CR4.PKE */
    je 6f
    mov TARWIN_X64_CONTEXT_PKRU(%rsi), %rax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
6:

    /* The CET token handoff is the architected sequence used by the ordinary
     * primitive.  It is repeated here rather than tail-entered because the
     * extended XSAVE handoff must occur inside the same non-restartable
     * privileged transition.
     */
    mov $1, %eax
    rdsspq %rax
    cmp $1, %rax
    je 7f
    mov %rax, %rdx
    sub $8, %rdx
    mov %rdx, TARWIN_X64_CONTEXT_SHADOW_TOKEN(%rdi)
    mov TARWIN_X64_CONTEXT_SHADOW_TOKEN(%rsi), %rcx
    rstorssp (%rcx)
    saveprevssp
7:
    mov TARWIN_X64_CONTEXT_RBX(%rsi), %rbx
    mov TARWIN_X64_CONTEXT_RBP(%rsi), %rbp
    mov TARWIN_X64_CONTEXT_R12(%rsi), %r12
    mov TARWIN_X64_CONTEXT_R13(%rsi), %r13
    mov TARWIN_X64_CONTEXT_R14(%rsi), %r14
    mov TARWIN_X64_CONTEXT_R15(%rsi), %r15
    mov TARWIN_X64_CONTEXT_RIP(%rsi), %rax
    cmp %rax, (%rsp)
    jne 8f
    ret
8:  ud2

/* Standalone ordinary floating-point/vector copies for the scheduler's
 * @KernelFloatingPoint bracket.  The storage is independent of both machine
 * contexts and user trap frames: one 64-byte-aligned 1,024-byte standard
 * XSAVE image.  x87|SSE|AVX is Tarwin's eager ordinary-state mask; AMX and
 * other optional XSAVE components are deliberately outside this bracket and
 * remain lazy per-thread state.  Interrupt/nesting ownership and the restore
 * obligation are scheduler composition invariants, not hidden policy here.
 */
.balign 16
.globl tarwin_x64_fp_save
.type tarwin_x64_fp_save, @function
tarwin_x64_fp_save:
    endbr64
    test $63, %rdi
    jne 9f
    mov $7, %eax
    xor %edx, %edx
    xsave64 (%rdi)
    ret
9:  ud2

.balign 16
.globl tarwin_x64_fp_restore
.type tarwin_x64_fp_restore, @function
tarwin_x64_fp_restore:
    endbr64
    test $63, %rdi
    jne 9f
    mov $7, %eax
    xor %edx, %edx
    xrstor64 (%rdi)
    ret
9:  ud2

/* void tarwin_x64_fp_kernel_defaults(void): the control state kernel
 * floating-point code starts from inside a @KernelFloatingPoint bracket,
 * after the bracket has saved the interrupted state: FNINIT (control word
 * 0x37f, status and tags empty) and MXCSR 0x1f80 (every exception masked,
 * round to nearest, no flag, no flush or denormals-are-zero mode).  No vector
 * register changes.
 */
.balign 16
.globl tarwin_x64_fp_kernel_defaults
.type tarwin_x64_fp_kernel_defaults, @function
tarwin_x64_fp_kernel_defaults:
    endbr64
    fninit
    push $0x1f80
    ldmxcsr (%rsp)
    add $8, %rsp
    ret

/* Mask-exact XSAVE/XRSTOR primitives for lazy optional components.  The
 * composition supplies a validated standard-format area and a mask already
 * admitted through XCR0; the primitive deliberately performs no feature
 * policy.  In particular, XFD remains a thread-admission control and is not
 * changed by moving XTILECFG/XTILEDATA bytes.
 */
.balign 16
.globl tarwin_x64_xsave_mask
.type tarwin_x64_xsave_mask, @function
tarwin_x64_xsave_mask:
    endbr64
    test $63, %rdi
    jne 9f
    mov %rsi, %rax
    mov %rsi, %rdx
    shr $32, %rdx
    xsave64 (%rdi)
    ret
9:  ud2

.balign 16
.globl tarwin_x64_xrstor_mask
.type tarwin_x64_xrstor_mask, @function
tarwin_x64_xrstor_mask:
    endbr64
    test $63, %rdi
    jne 9f
    mov %rsi, %rax
    mov %rsi, %rdx
    shr $32, %rdx
    xrstor64 (%rdi)
    ret
9:  ud2

/* User-copy primitives.  The access and fixup symbols are the exact expected-
 * fault boundary used by the page-fault dispatcher.  SMAP is mandatory, so
 * every user access is bracketed by STAC/CLAC after composition range checks.
 */
.balign 16
.globl tarwin_x64_user_load8
.type tarwin_x64_user_load8, @function
tarwin_x64_user_load8:
    endbr64
    stac
.globl tarwin_x64_user_load8_access
tarwin_x64_user_load8_access:
    mov (%rdi), %rax
    clac
    mov %rax, (%rsi)
    mov $1, %eax
    ret
.globl tarwin_x64_user_load8_fixup
.type tarwin_x64_user_load8_fixup, @function
tarwin_x64_user_load8_fixup:
    clac
    xor %eax, %eax
    ret

.balign 16
.globl tarwin_x64_user_store8
.type tarwin_x64_user_store8, @function
tarwin_x64_user_store8:
    endbr64
    stac
.globl tarwin_x64_user_store8_access
tarwin_x64_user_store8_access:
    mov %rsi, (%rdi)
    clac
    mov $1, %eax
    ret
.globl tarwin_x64_user_store8_fixup
.type tarwin_x64_user_store8_fixup, @function
tarwin_x64_user_store8_fixup:
    clac
    xor %eax, %eax
    ret

/* Fault-recoverable byte copies through user permissions.  rdi is the kernel
 * destination and rsi the user source for copyin; rdi is the user destination
 * and rsi the kernel source for copyout.  rdx is the byte count.  The caller
 * has already proven that the user span is inside the current process's valid
 * user range and that the kernel span is private kernel memory.  These routines
 * enforce only fail-closed zero/null/overflow shape and perform the user side
 * exclusively while AC is set.  A user fault redirects RIP to the function's
 * fixup, which clears AC and returns zero.  Kernel-side faults are not at an
 * exported access label and are deliberately not recoverable.
 *
 * x64 ordinary MOV permits unaligned operands at supervisor privilege.  The
 * copy therefore aligns the user side for the common case but never falls back
 * to a byte-at-a-time copy merely because the kernel side's relative alignment
 * differs; doing so would multiply the cost of ordinary IPC copies without any
 * architectural correctness benefit (decision AX-028).
 */
.balign 16
.globl tarwin_x64_copyin
.type tarwin_x64_copyin, @function
tarwin_x64_copyin:
    endbr64
    test %rdx, %rdx
    je 8f
    test %rdi, %rdi
    je 9f
    test %rsi, %rsi
    je 9f
    mov %rdi, %rax
    add %rdx, %rax
    jc 9f
    mov %rsi, %rax
    add %rdx, %rax
    jc 9f
    stac

1:  test $7, %rsi
    je 2f
.globl tarwin_x64_copyin_head_access
tarwin_x64_copyin_head_access:
    mov (%rsi), %al
    mov %al, (%rdi)
    inc %rdi
    inc %rsi
    dec %rdx
    jne 1b
    jmp 7f

2:  cmp $8, %rdx
    jb 3f
.globl tarwin_x64_copyin_chunk_access
tarwin_x64_copyin_chunk_access:
    mov (%rsi), %rax
    mov %rax, (%rdi)
    add $8, %rdi
    add $8, %rsi
    sub $8, %rdx
    cmp $8, %rdx
    jae 2b

3:  test %rdx, %rdx
    je 7f
.globl tarwin_x64_copyin_tail_access
tarwin_x64_copyin_tail_access:
    mov (%rsi), %al
    mov %al, (%rdi)
    inc %rdi
    inc %rsi
    dec %rdx
    jne 3b

7:  clac
8:  mov $1, %eax
    ret
9:  xor %eax, %eax
    ret
.globl tarwin_x64_copyin_fixup
.type tarwin_x64_copyin_fixup, @function
tarwin_x64_copyin_fixup:
    clac
    xor %eax, %eax
    ret

.balign 16
.globl tarwin_x64_copyout
.type tarwin_x64_copyout, @function
tarwin_x64_copyout:
    endbr64
    test %rdx, %rdx
    je 8f
    test %rdi, %rdi
    je 9f
    test %rsi, %rsi
    je 9f
    mov %rdi, %rax
    add %rdx, %rax
    jc 9f
    mov %rsi, %rax
    add %rdx, %rax
    jc 9f
    stac

1:  test $7, %rdi
    je 2f
    mov (%rsi), %al
.globl tarwin_x64_copyout_head_access
tarwin_x64_copyout_head_access:
    mov %al, (%rdi)
    inc %rdi
    inc %rsi
    dec %rdx
    jne 1b
    jmp 7f

2:  cmp $8, %rdx
    jb 3f
    mov (%rsi), %r8
.globl tarwin_x64_copyout_chunk_access
tarwin_x64_copyout_chunk_access:
    mov %r8, (%rdi)
    add $8, %rdi
    add $8, %rsi
    sub $8, %rdx
    cmp $8, %rdx
    jae 2b

3:  test %rdx, %rdx
    je 7f
    mov (%rsi), %al
.globl tarwin_x64_copyout_tail_access
tarwin_x64_copyout_tail_access:
    mov %al, (%rdi)
    inc %rdi
    inc %rsi
    dec %rdx
    jne 3b

7:  clac
8:  mov $1, %eax
    ret
9:  xor %eax, %eax
    ret
.globl tarwin_x64_copyout_fixup
.type tarwin_x64_copyout_fixup, @function
tarwin_x64_copyout_fixup:
    clac
    xor %eax, %eax
    ret

/* Publish the exact link addresses expected by the exception dispatcher.
 * rdi is caller-owned storage for twelve UInt64 words in the order defined by
 * X64ExpectedUserCopyFaults.  RIP-relative materialization keeps the table
 * correct for the kernel's linked base without runtime relocations.
 */
.balign 16
.globl tarwin_x64_populate_user_copy_faults
.type tarwin_x64_populate_user_copy_faults, @function
tarwin_x64_populate_user_copy_faults:
    endbr64
    lea tarwin_x64_user_load8_access(%rip), %rax
    mov %rax, 0(%rdi)
    lea tarwin_x64_user_load8_fixup(%rip), %rax
    mov %rax, 8(%rdi)
    lea tarwin_x64_user_store8_access(%rip), %rax
    mov %rax, 16(%rdi)
    lea tarwin_x64_user_store8_fixup(%rip), %rax
    mov %rax, 24(%rdi)
    lea tarwin_x64_copyin_head_access(%rip), %rax
    mov %rax, 32(%rdi)
    lea tarwin_x64_copyin_chunk_access(%rip), %rax
    mov %rax, 40(%rdi)
    lea tarwin_x64_copyin_tail_access(%rip), %rax
    mov %rax, 48(%rdi)
    lea tarwin_x64_copyin_fixup(%rip), %rax
    mov %rax, 56(%rdi)
    lea tarwin_x64_copyout_head_access(%rip), %rax
    mov %rax, 64(%rdi)
    lea tarwin_x64_copyout_chunk_access(%rip), %rax
    mov %rax, 72(%rdi)
    lea tarwin_x64_copyout_tail_access(%rip), %rax
    mov %rax, 80(%rdi)
    lea tarwin_x64_copyout_fixup(%rip), %rax
    mov %rax, 88(%rdi)
    ret

/* Fixed-stride indirect-branch thunks.  Every entry is exactly sixteen bytes:
 * one near jump plus trap padding.  The composition constructs IDT descriptors
 * at runtime as base + vector * 16, avoiding absolute code-address data in the
 * kernel image.
 */
.balign 16
.globl tarwin_x64_vector_stub_base
.type tarwin_x64_vector_stub_base, @function
tarwin_x64_vector_stub_base:
.macro TARWIN_X64_VECTOR_TRAMPOLINE n
    jmp tarwin_x64_isr\n
    .space 11, 0xf1
.endm
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,64,65,66,67,68,69,70,71,72,73,74,75,76,77,78,79,80,81,82,83,84,85,86,87,88,89,90,91,92,93,94,95,96,97,98,99,100,101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,123,124,125,126,127,128,129,130,131,132,133,134,135,136,137,138,139,140,141,142,143,144,145,146,147,148,149,150,151,152,153,154,155,156,157,158,159,160,161,162,163,164,165,166,167,168,169,170,171,172,173,174,175,176,177,178,179,180,181,182,183,184,185,186,187,188,189,190,191,192,193,194,195,196,197,198,199,200,201,202,203,204,205,206,207,208,209,210,211,212,213,214,215,216,217,218,219,220,221,222,223,224,225,226,227,228,229,230,231,232,233,234,235,236,237,238,239,240,241,242,243,244,245,246,247,248,249,250,251,252,253,254,255
    TARWIN_X64_VECTOR_TRAMPOLINE \n
.endr

/* Architecture stubs normalize error-code and no-error-code vectors to:
 * vector, error, RIP, CS, RFLAGS, [RSP, SS].  Each body is private; only the
 * fixed-stride trampoline is an IDT target.
 */
.macro TARWIN_X64_ISR_NOERROR n
.balign 16
tarwin_x64_isr\n:
    endbr64
    pushq $0
    pushq $\n
    jmp tarwin_x64_exception_common
.endm
.macro TARWIN_X64_ISR_ERROR n
.balign 16
tarwin_x64_isr\n:
    endbr64
    pushq $\n
    jmp tarwin_x64_exception_common
.endm

.irp n,0,1,2,3,4,5,6,7,9,15,16,18,19
    TARWIN_X64_ISR_NOERROR \n
.endr
.irp n,8,10,11,12,13,14,17,21,29,30
    TARWIN_X64_ISR_ERROR \n
.endr
.irp n,20,22,23,24,25,26,27,28,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,64,65,66,67,68,69,70,71,72,73,74,75,76,77,78,79,80,81,82,83,84,85,86,87,88,89,90,91,92,93,94,95,96,97,98,99,100,101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,123,124,125,126,127,128,129,130,131,132,133,134,135,136,137,138,139,140,141,142,143,144,145,146,147,148,149,150,151,152,153,154,155,156,157,158,159,160,161,162,163,164,165,166,167,168,169,170,171,172,173,174,175,176,177,178,179,180,181,182,183,184,185,186,187,188,189,190,191,192,193,194,195,196,197,198,199,200,201,202,203,204,205,206,207,208,209,210,211,212,213,214,215,216,217,218,219,220,221,222,223,224,225,226,227,228,229,230,231,232,233,234,235,236,237,238,239,240,241,242,243,244,245,246,247,248,249,250,251,252,253,254,255
    TARWIN_X64_ISR_NOERROR \n
.endr


/* FRED event entry.  Both architectural entry points land here; hardware
 * chooses the page-aligned user entry or the kernel entry exactly 256 bytes
 * later.  Delivery has already formed the eight-word architectural frame at
 * RSP and, for a user event, performed the GS-base transition.  Push a
 * legacy-shaped input frame without touching a general register, using the
 * complete SS/event-information word as a distinguishable vector word; the
 * common entry decodes it after saving the interrupted registers.
 */
.section .text.tarwin_x64_fred_entry, "ax", @progbits
.balign 4096
.globl tarwin_x64_fred_entrypoint_user
.type tarwin_x64_fred_entrypoint_user, @function
tarwin_x64_fred_entrypoint_user:
    jmp tarwin_x64_fred_common
.org tarwin_x64_fred_entrypoint_user + 256, 0xf1
.globl tarwin_x64_fred_entrypoint_kernel
.type tarwin_x64_fred_entrypoint_kernel, @function
tarwin_x64_fred_entrypoint_kernel:
    jmp tarwin_x64_fred_common

.balign 16
.type tarwin_x64_fred_common, @function
tarwin_x64_fred_common:
    pushq 40(%rsp)                 /* SS and event information */
    pushq 40(%rsp)                 /* interrupted RSP */
    pushq 40(%rsp)                 /* RFLAGS */
    pushq 40(%rsp)                 /* CS and auxiliary information */
    pushq 40(%rsp)                 /* RIP */
    pushq 40(%rsp)                 /* error code */
    pushq 88(%rsp)                 /* complete SS word: FRED evidence */
    jmp tarwin_x64_exception_common

.section .text.tarwin_x64_entry, "ax", @progbits

.balign 16
.globl tarwin_x64_fred_entrypoint_user_address
.type tarwin_x64_fred_entrypoint_user_address, @function
tarwin_x64_fred_entrypoint_user_address:
    lea tarwin_x64_fred_entrypoint_user(%rip), %rax
    ret

/* SYSCALL entry.  Tarwin returns through the complete frame/IRET path rather
 * than SYSRET so every non-result register is preserved exactly.  The user
 * SS/CS facts are composition-owned because the GDT layout is a boot decision.
 */
.balign 16
.globl tarwin_x64_syscall_entry
.type tarwin_x64_syscall_entry, @function
tarwin_x64_syscall_entry:
    endbr64
    swapgs
    mov %rsp, %gs:TARWIN_X64_PERCPU_USER_RSP
    mov %gs:TARWIN_X64_PERCPU_SYSCALL_TOP, %rsp
    test $15, %rsp
    jne tarwin_x64_bad_percpu
    /* SYSCALL leaves SSP zero when supervisor shadow stacks are on; nothing
     * may CALL before the thread's supervisor shadow stack is loaded from
     * IA32_PL0_SSP and its token marked busy, as an interrupt gate does by
     * itself.  RDSSP is a NOP while shadow stacks are off, so the seeded
     * one survives exactly then.  IRET to user clears the busy bit.
     */
    push %rax
    mov $1, %eax
    rdsspq %rax
    test %rax, %rax
    jne 0f
    setssbsy
0:  pop %rax
    pushq %gs:TARWIN_X64_PERCPU_USER_SS
    pushq %gs:TARWIN_X64_PERCPU_USER_RSP
    pushq %r11
    pushq %gs:TARWIN_X64_PERCPU_USER_CS
    pushq %rcx
    pushq $0
    pushq $TARWIN_X64_SYSCALL_VECTOR
    jmp tarwin_x64_exception_common

/* Common exception/interrupt entry.  Interrupt gates clear IF; this entry
 * nevertheless executes LFENCE before kernel state interpretation at a user
 * boundary so speculative user control flow does not carry into dispatch.
 * First entries run on the per-CPU exception stack; nested entries continue
 * below the existing exception frame.  The frame layout is the Swift-visible
 * X64TrapLayout contract.
 */
.balign 16
.type tarwin_x64_exception_common, @function
tarwin_x64_exception_common:
    /* The kernel ABI requires DF clear.  SYSCALL already masks DF, but an
     * exception or interrupt can arrive while user code has it set.
     */
    cld
    /* Preserve the four scratch registers needed for entry control without
     * interpreting kernel memory first.  S points at this temporary block;
     * the normalized vector frame begins at S+32.
     */
    push %r15
    push %r14
    push %r13
    push %r12
    push %rax
    mov %rsp, %r12

    xor %r15d, %r15d
    mov 64(%r12), %rax            /* hardware CS */
    test $3, %eax
    je 1f
    mov $1, %r15d
    mov 40(%r12), %rax
    cmp $0x200, %rax
    jae 1f                         /* FRED delivery already established kernel GS */
    cmpq $TARWIN_X64_SYSCALL_VECTOR, 40(%r12)
    je 1f                         /* syscall entry already performed swapgs */
    swapgs
1:  lfence
    mov $1, %r13
    lock xaddq %r13, %gs:TARWIN_X64_PERCPU_EXCEPTION_NESTING
    test %r13, %r13
    jne 2f
    mov %gs:TARWIN_X64_PERCPU_EXCEPTION_TOP, %r14
    test %r14, %r14
    je tarwin_x64_bad_percpu
    test $63, %r14
    jne tarwin_x64_bad_percpu
    mov %r14, %rsp
2:
    sub $(TARWIN_X64_FRAME_ALLOC + 64), %rsp
    and $-64, %rsp

    /* Whole interrupted integer state.  R12...R15 come from the temporary
     * block; every other register is still live at this point.
     */
    mov %rax, TARWIN_X64_FRAME_RAX(%rsp)   /* overwritten below */
    mov %rbx, TARWIN_X64_FRAME_RBX(%rsp)
    mov %rcx, TARWIN_X64_FRAME_RCX(%rsp)
    mov %rdx, TARWIN_X64_FRAME_RDX(%rsp)
    mov %rsi, TARWIN_X64_FRAME_RSI(%rsp)
    mov %rdi, TARWIN_X64_FRAME_RDI(%rsp)
    mov %rbp, TARWIN_X64_FRAME_RBP(%rsp)
    mov %r8, TARWIN_X64_FRAME_R8(%rsp)
    mov %r9, TARWIN_X64_FRAME_R9(%rsp)
    mov %r10, TARWIN_X64_FRAME_R10(%rsp)
    mov %r11, TARWIN_X64_FRAME_R11(%rsp)
    mov 8(%r12), %rax
    mov %rax, TARWIN_X64_FRAME_R12(%rsp)
    mov 16(%r12), %rax
    mov %rax, TARWIN_X64_FRAME_R13(%rsp)
    mov 24(%r12), %rax
    mov %rax, TARWIN_X64_FRAME_R14(%rsp)
    mov 32(%r12), %rax
    mov %rax, TARWIN_X64_FRAME_R15(%rsp)

    /* A legacy vector is at most the architecture-internal syscall value
     * 256.  FRED's placeholder is the complete SS/event-information word,
     * whose type bits make it larger; decode vector 1 of type OTHER in long
     * mode as Tarwin's architectural syscall event and retain the complete
     * event evidence for dispatch and the matching ERETU/ERETS return.
     */
    mov 40(%r12), %rax
    cmp $0x200, %rax
    jae 40f
    mov %rax, TARWIN_X64_FRAME_VECTOR(%rsp)
    movq $0, TARWIN_X64_FRAME_FRED(%rsp)
    movq $0, TARWIN_X64_FRAME_FRED_EVENT_INFO(%rsp)
    movq $0, TARWIN_X64_FRAME_FRED_EVENT_DATA(%rsp)
    movq $0, TARWIN_X64_FRAME_FRED_CS(%rsp)
    jmp 41f
40: mov %rax, %rbx
    shr $32, %rbx
    movzbl %bl, %ebx
    mov 136(%r12), %rcx           /* FRED SS/event information */
    mov %rcx, %rdx
    shr $48, %rdx
    and $0xf, %edx
    cmp $7, %edx                  /* EVENT_TYPE_OTHER */
    jne 42f
    cmp $1, %ebx                  /* FRED syscall vector */
    jne 42f
    bt $57, %rcx                  /* long-mode event */
    jnc 42f
    mov $TARWIN_X64_SYSCALL_VECTOR, %ebx
42: mov %rbx, TARWIN_X64_FRAME_VECTOR(%rsp)
    movq $1, TARWIN_X64_FRAME_FRED(%rsp)
    mov %rcx, TARWIN_X64_FRAME_FRED_EVENT_INFO(%rsp)
    mov 144(%r12), %rdx           /* FRED event data */
    mov %rdx, TARWIN_X64_FRAME_FRED_EVENT_DATA(%rsp)
    mov 112(%r12), %rdx           /* FRED CS and auxiliary information */
    mov %rdx, TARWIN_X64_FRAME_FRED_CS(%rsp)
41: mov 48(%r12), %rax            /* error */
    mov %rax, TARWIN_X64_FRAME_ERROR(%rsp)
    mov 56(%r12), %rax            /* RIP */
    /* An idle wait that takes its interrupt enables interrupts with STI
     * directly before HLT or MWAIT, and STI holds maskable interrupts off
     * for one instruction, so the interrupt that ends the wait arrives
     * inside it.  An NMI, a machine check or a debug trap is not held off
     * on every processor: it can arrive on the wait instruction itself,
     * and its return ends the hold, so the interrupt the wait was for is
     * taken before the wait and the wait then sleeps with nothing left to
     * end it.  Whatever arrives exactly on the wait instruction therefore
     * resumes after it: the wait ends early, which every caller allows.
     */
    lea tarwin_x64_halt_wait_halt(%rip), %r13
    cmp %r13, %rax
    jne 30f
    lea tarwin_x64_halt_wait_resume(%rip), %rax
30: lea tarwin_x64_monitor_wait_taken(%rip), %r13
    cmp %r13, %rax
    jne 31f
    lea tarwin_x64_monitor_wait_resume(%rip), %rax
31: mov %rax, TARWIN_X64_FRAME_RIP(%rsp)
    mov 64(%r12), %rax            /* CS selector; FRED auxiliaries stay separate */
    movzwl %ax, %eax
    mov %rax, TARWIN_X64_FRAME_CS(%rsp)
    mov 72(%r12), %rax            /* RFLAGS */
    mov %rax, TARWIN_X64_FRAME_RFLAGS(%rsp)
    mov %r15, TARWIN_X64_FRAME_FROM_USER(%rsp)
    /* A 64-bit IDT gate always pushes the old SS and RSP, including an
     * intra-privilege kernel exception.  Unlike a legacy protected-mode
     * frame there is no three-word kernel-only form in long mode, so both
     * user and kernel entries load the architectural words directly.
     */
    mov 80(%r12), %rax            /* interrupted RSP */
    mov %rax, TARWIN_X64_FRAME_RSP(%rsp)
    mov 88(%r12), %rax            /* interrupted SS selector */
    movzwl %ax, %eax
    mov %rax, TARWIN_X64_FRAME_SS(%rsp)
    cmpq $1, TARWIN_X64_FRAME_FRED(%rsp)
    jne 50f
    cmpq $14, TARWIN_X64_FRAME_VECTOR(%rsp)
    jne 50f
    mov TARWIN_X64_FRAME_FRED_EVENT_DATA(%rsp), %rax
    jmp 51f
50: mov %cr2, %rax
51: mov %rax, TARWIN_X64_FRAME_CR2(%rsp)
    mov 0(%r12), %rax
    mov %rax, TARWIN_X64_FRAME_RAX(%rsp)

    /* Capture the user control-flow MSRs before any kernel path can replace
     * them for another thread. The MSRs exist whenever CR4.CET is active;
     * without CET there is no architectural user control-flow state to carry
     * and both frame words remain zero. Kernel entries never overwrite the
     * interrupted kernel thread's unrelated user facts.
     */
    movq $0, TARWIN_X64_FRAME_USER_CET(%rsp)
    movq $0, TARWIN_X64_FRAME_USER_SSP(%rsp)
    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    je 52f
    mov %cr4, %rax
    test $0x800000, %eax              /* CR4.CET */
    je 52f
    mov $TARWIN_X64_MSR_U_CET, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, TARWIN_X64_FRAME_USER_CET(%rsp)
    mov $TARWIN_X64_MSR_PL3_SSP, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, TARWIN_X64_FRAME_USER_SSP(%rsp)
52:

    /* A user device-not-available trap can be the architectural first-use
     * request for a dynamic extended-vector component. IA32_XFD_ERR is
     * per-CPU machine evidence and can be overwritten by the next such trap,
     * so copy it into this frame before dispatch and then clear it. CPUID
     * leaf D subleaf 1 bit 4 is the architectural evidence that the MSR
     * exists; machines without XFD, kernel entries and every other vector
     * keep a zero frame word. The integer registers have already been saved,
     * making the CPUID/MSR scratch use exact.
     */
    movq $0, TARWIN_X64_FRAME_XFD_ERROR(%rsp)
    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    je 53f
    cmpq $7, TARWIN_X64_FRAME_VECTOR(%rsp)
    jne 53f
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb 53f
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10, %eax               /* CPUID.D.1:EAX.XFD */
    je 53f
    mov $TARWIN_X64_MSR_XFD_ERR, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, TARWIN_X64_FRAME_XFD_ERROR(%rsp)
    xor %eax, %eax
    xor %edx, %edx
    mov $TARWIN_X64_MSR_XFD_ERR, %ecx
    wrmsr
53:

    /* Save eager ordinary x87/SSE/AVX state.  The frame base is 64-byte
     * aligned and the xsave offset is 256, satisfying XSAVE alignment.
     */
    mov $7, %eax
    xor %edx, %edx
    xsave64 TARWIN_X64_FRAME_XSAVE(%rsp)

    /* Section 25.8, user to kernel.  Everything executed so far is straight
     * code and direct branches; the mitigations run here, with the whole
     * interrupted state saved, before the first return or indirect branch
     * the kernel executes on behalf of this entry.  A nested kernel entry
     * crosses no boundary and skips them.
     */
    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    je 3f
    mov %gs:TARWIN_X64_PERCPU_SPECULATION, %rbx
    test %ebx, %ebx
    je 3f
    call tarwin_x64_entry_speculation
3:
    mov %rsp, %rdi
    mov TARWIN_X64_FRAME_VECTOR(%rsp), %rsi
    call tarwin_x64_exception_dispatch

    cli
    mov $-1, %rax
    lock xaddq %rax, %gs:TARWIN_X64_PERCPU_EXCEPTION_NESTING
    test %rax, %rax
    je tarwin_x64_bad_percpu

    /* Tarwin section 12.9: the kernel is fully preemptible, and section 8.3
     * runs exceptions on this per-CPU stack, where nothing may sleep or
     * switch threads: the next first-level entry of this CPU reuses it.  So
     * when the outermost exception of this CPU returns and the composition
     * has requested thread work, the frame moves to the interrupted thread's
     * own kernel stack and the work runs there.  Kernel code that had
     * RFLAGS.IF clear is not interrupted by thread work: it is in a section
     * that must not be preempted, and the request stays for the exception
     * that returns to code that can be.  rax is the nesting depth this exit
     * left: one for the outermost.  The shadow stack does not move: an
     * interrupt gate without IST keeps a kernel thread on its own shadow
     * stack and loads a user thread's from IA32_PL0_SSP, which the
     * composition publishes per thread with the stack top.
     */
    cmp $1, %rax
    jne 8f
    cmpq $0, %gs:TARWIN_X64_PERCPU_THREAD_WORK
    je 8f
    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    jne 6f
    testq $0x200, TARWIN_X64_FRAME_RFLAGS(%rsp)
    je 8f
    mov TARWIN_X64_FRAME_RSP(%rsp), %rdi   /* below the interrupted kernel frame */
    jmp 7f
6:  mov %gs:TARWIN_X64_PERCPU_THREAD_STACK_TOP, %rdi
    test %rdi, %rdi
    je tarwin_x64_bad_percpu
7:  sub $TARWIN_X64_FRAME_ALLOC, %rdi
    and $-64, %rdi
    mov %rdi, %rdx
    mov %rsp, %rsi
    mov $(TARWIN_X64_FRAME_ALLOC / 8), %ecx
    rep movsq
    /* The exception stack is free from here: the nesting count is zero and
     * the frame no longer lives on it. */
    mov %rdx, %rsp
    mov %rsp, %rdi
    mov TARWIN_X64_FRAME_VECTOR(%rsp), %rsi
    call tarwin_x64_thread_work
    /* The work may return with interrupts on, and on another CPU. */
    cli
8:

    /* A return into kernel code under supervisor shadow stacks: the
     * processor pushed CS, the interrupted instruction's linear address and
     * the old SSP on the interrupted thread's shadow stack, and IRET
     * compares the address with the one it is given (#CP on a mismatch).
     * Where the frame resumes somewhere else (a user-copy fixup, an idle
     * wait skipped above, a resume address the composition stored), the
     * shadow word is rewritten to match, with WRSS.  SSP is back where
     * delivery left it: every call made since has returned, and thread work
     * runs on this thread's own shadow stack.  RDSSP leaves rax zero while
     * shadow stacks are off.
     */
    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    jne 32f
    xor %eax, %eax
    rdsspq %rax
    test %rax, %rax
    je 32f
    mov TARWIN_X64_FRAME_RIP(%rsp), %rcx
    cmp 8(%rax), %rcx
    je 32f
    wrssq %rcx, 8(%rax)
32:
    /* Construct the architectural return frame in the tail of our frame
     * before any register restore can overwrite the source values.  FRED
     * uses the exact eight-word delivery shape, with zero in its reserved
     * word; legacy delivery uses the five-word IRET shape.
     */
    cmpq $1, TARWIN_X64_FRAME_FRED(%rsp)
    jne 33f
    mov TARWIN_X64_FRAME_ERROR(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET(%rsp)
    mov TARWIN_X64_FRAME_RIP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 8(%rsp)
    mov TARWIN_X64_FRAME_FRED_CS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 16(%rsp)
    mov TARWIN_X64_FRAME_RFLAGS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 24(%rsp)
    mov TARWIN_X64_FRAME_RSP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 32(%rsp)
    mov TARWIN_X64_FRAME_FRED_EVENT_INFO(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 40(%rsp)
    mov TARWIN_X64_FRAME_FRED_EVENT_DATA(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 48(%rsp)
    movq $0, TARWIN_X64_FRAME_IRET + 56(%rsp)
    jmp 34f
33: mov TARWIN_X64_FRAME_RIP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET(%rsp)
    mov TARWIN_X64_FRAME_CS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 8(%rsp)
    mov TARWIN_X64_FRAME_RFLAGS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 16(%rsp)
    mov TARWIN_X64_FRAME_RSP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 24(%rsp)
    mov TARWIN_X64_FRAME_SS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 32(%rsp)
34:

    cmpq $0, TARWIN_X64_FRAME_FROM_USER(%rsp)
    je 4f
    /* Restore this thread's control-flow state before the architected user
     * transition. Another thread may have run on this CPU while this frame
     * slept; IA32_U_CET and IA32_PL3_SSP are therefore frame state exactly
     * like the interrupted integer and vector registers. The writes are
     * skipped in the pre-CET boot window, where entry captured zeros.
     */
    mov %cr4, %rax
    test $0x800000, %eax              /* CR4.CET */
    je 3f
    mov TARWIN_X64_FRAME_USER_CET(%rsp), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $TARWIN_X64_MSR_U_CET, %ecx
    wrmsr
    mov TARWIN_X64_FRAME_USER_SSP(%rsp), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $TARWIN_X64_MSR_PL3_SSP, %ecx
    wrmsr
3:  TARWIN_X64_SPECULATION_EXIT
4:
    mov $7, %eax
    xor %edx, %edx
    xrstor64 TARWIN_X64_FRAME_XSAVE(%rsp)

    cmpq $1, TARWIN_X64_FRAME_FRED(%rsp)
    je 5f                         /* ERETU performs the GS transition */
    mov TARWIN_X64_FRAME_FROM_USER(%rsp), %rax
    test %rax, %rax
    je 5f
    swapgs
5:  mov TARWIN_X64_FRAME_RBX(%rsp), %rbx
    mov TARWIN_X64_FRAME_RCX(%rsp), %rcx
    mov TARWIN_X64_FRAME_RDX(%rsp), %rdx
    mov TARWIN_X64_FRAME_RSI(%rsp), %rsi
    mov TARWIN_X64_FRAME_RDI(%rsp), %rdi
    mov TARWIN_X64_FRAME_RBP(%rsp), %rbp
    mov TARWIN_X64_FRAME_R8(%rsp), %r8
    mov TARWIN_X64_FRAME_R9(%rsp), %r9
    mov TARWIN_X64_FRAME_R10(%rsp), %r10
    mov TARWIN_X64_FRAME_R11(%rsp), %r11
    mov TARWIN_X64_FRAME_R12(%rsp), %r12
    mov TARWIN_X64_FRAME_R13(%rsp), %r13
    mov TARWIN_X64_FRAME_R14(%rsp), %r14
    mov TARWIN_X64_FRAME_R15(%rsp), %r15
    mov TARWIN_X64_FRAME_RAX(%rsp), %rax
    cmpq $1, TARWIN_X64_FRAME_FRED(%rsp)
    jne 60f
    lea TARWIN_X64_FRAME_IRET(%rsp), %rsp
    testq $3, 16(%rsp)
    jnz 61f
    .byte 0xf2, 0x0f, 0x01, 0xca  /* ERETS */
61: .byte 0xf3, 0x0f, 0x01, 0xca  /* ERETU */
60: lea TARWIN_X64_FRAME_IRET(%rsp), %rsp
    iretq

/* Apply this CPU's user-to-kernel mitigations.  rbx is the nonzero
 * X64EntrySpeculationControl word; rax, rcx and rdx are clobbered.  The
 * return of this function is predicted by the entry its own call pushed, so
 * calling it adds no return the user could have steered.
 */
.balign 16
.type tarwin_x64_entry_speculation, @function
tarwin_x64_entry_speculation:
    test $TARWIN_X64_SPECULATION_IBRS, %bl
    je 1f
    mov %rbx, %rax
    shr $32, %rax
    movzwl %ax, %eax
    xor %edx, %edx
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL: the kernel's value */
    wrmsr
1:  test $TARWIN_X64_SPECULATION_BARRIER, %bl
    je 2f
    mov %ebx, %eax
    shr $24, %eax
    xor %edx, %edx
    mov $0x49, %ecx                 /* IA32_PRED_CMD */
    wrmsr
2:  test $(TARWIN_X64_SPECULATION_HISTORY_SHORT | TARWIN_X64_SPECULATION_HISTORY_LONG), %bl
    je 3f
    mov $5, %ecx                    /* short sequence: 5 outer, 5 inner */
    mov $5, %edx
    test $TARWIN_X64_SPECULATION_HISTORY_LONG, %bl
    je 21f
    mov $12, %ecx                   /* long sequence: 12 outer, 7 inner */
    mov $7, %edx
21: call tarwin_x64_clear_branch_history
3:  test $TARWIN_X64_SPECULATION_RETURN_STACK, %bl
    je 4f
    call tarwin_x64_fill_return_stack
4:  ret

/* The vendor's software sequence that overwrites the branch history buffer:
 * ecx outer iterations, each one call and edx taken jumps.  The calls nest,
 * one return address per outer iteration, and unwind through matching
 * returns, so the stack and the shadow stack end where they began.
 * Clobbers eax and ecx.
 */
.balign 16
.type tarwin_x64_clear_branch_history, @function
tarwin_x64_clear_branch_history:
    call 1f
    lfence
    ret
1:  call 2f
    ret
2:  mov %edx, %eax
3:  jmp 4f
    nop
4:  sub $1, %eax
    jnz 3b
    sub $1, %ecx
    jnz 1b
    ret

/* Overwrite every entry of the return stack buffer with the address of a
 * speculation trap.  Each call pushes one return address that is never
 * returned to; the stack pointer, and the shadow-stack pointer when
 * supervisor shadow stacks are on (RDSSP leaves rax zero otherwise), are
 * then moved back over them.  Clobbers rax and ecx.
 */
.balign 16
.globl tarwin_x64_fill_return_stack
.type tarwin_x64_fill_return_stack, @function
tarwin_x64_fill_return_stack:
    endbr64
    mov $(TARWIN_X64_RETURN_STACK_ENTRIES / 2), %ecx
1:  call 3f
2:  pause
    lfence
    jmp 2b
3:  call 5f
4:  pause
    lfence
    jmp 4b
5:  dec %ecx
    jnz 1b
    add $(TARWIN_X64_RETURN_STACK_ENTRIES * 8), %rsp
    xor %eax, %eax
    rdsspq %rax
    test %rax, %rax
    je 6f
    mov $TARWIN_X64_RETURN_STACK_ENTRIES, %eax
    incsspq %rax
6:  lfence
    ret

/* tarwin_x64_activate_shadow_stack(token, supervisorCET)
 * Activate the supervisor shadow stack of the running CPU and return on it.
 * rdi is the 8-byte-aligned address of the top word of a mapped supervisor
 * shadow-stack page that nothing else uses; rsi is the complete IA32_S_CET
 * value the kernel runs with (shadow stack enabled).  The boot CPU calls
 * this once, on the kernel's own tables, with interrupts masked and CR4.CET
 * set by tarwin_x64_kernel_entry; secondary CPUs activate theirs in the
 * trampoline instead.
 *
 * Between enabling and the final RET no return executes: the restore token
 * is written and consumed, the previous-SSP token RSTORSSP leaves is
 * discarded, a local CALL pushes one word on both stacks, and that
 * shadow word is rewritten to this function's own return address so the
 * RET finds it.  The caller's frames above are not on the shadow stack: the
 * bootstrap never returns past the frame that called this.
 */
.balign 16
.globl tarwin_x64_activate_shadow_stack
.type tarwin_x64_activate_shadow_stack, @function
tarwin_x64_activate_shadow_stack:
    endbr64
    mov $0x6a2, %ecx              /* IA32_S_CET */
    rdmsr
    or $3, %eax                   /* SH_STK_EN | WR_SHSTK_EN, tracking kept */
    wrmsr
    lea 8(%rdi), %rax
    or $1, %rax                   /* 64-bit restore token: token+8|1 */
    wrssq %rax, (%rdi)
    rstorssp (%rdi)
    mov $1, %eax
    incsspq %rax                  /* discard the previous-SSP token */
    call 1f                       /* shadow word at the token address */
1:  add $8, %rsp
    mov (%rsp), %rax
    wrssq %rax, (%rdi)            /* ... becomes our return address */
    mov %rsi, %rax
    mov %rsi, %rdx
    shr $32, %rdx
    wrmsr                         /* ecx is still IA32_S_CET */
    ret

.type tarwin_x64_bad_percpu, @function
tarwin_x64_bad_percpu:
    cli
0:  hlt
    jmp 0b

/* Enter user execution with one complete frame.  rdi is the frame, rsi the
 * thread's 16-byte-aligned kernel stack top, rdx the user FS base (the TCB),
 * and rcx the user shadow-stack pointer.  The composition publishes the
 * kernel stack as the syscall entry stack before this transition.  Interrupts
 * are masked here because the transition is non-restartable.  This primitive
 * does not return.  User address canonicality is validated by the Swift
 * wrapper for the active paging mode.
 */
.balign 16
.globl tarwin_x64_iret_frame
.type tarwin_x64_iret_frame, @function
tarwin_x64_iret_frame:
    endbr64
    cli
    test $15, %rdi
    jne tarwin_x64_bad_percpu
    test $15, %rsi
    jne tarwin_x64_bad_percpu
    test %rdx, %rdx
    je tarwin_x64_bad_percpu
    test %rcx, %rcx
    je tarwin_x64_bad_percpu
    test $7, %rcx
    jne tarwin_x64_bad_percpu
    cmpq $1, TARWIN_X64_FRAME_FROM_USER(%rdi)
    jne tarwin_x64_bad_percpu
    mov %rsi, %r10
    mov %rdx, %r8
    mov %rcx, %r9
    mov $0xc0000100, %ecx           /* IA32_FS_BASE */
    mov %r8, %rax
    mov %r8, %rdx
    shr $32, %rdx
    wrmsr
    /* IA32_PL3_SSP exists only with CET shadow stacks.  RDSSP is a NOP
     * while supervisor shadow stacks are off, so the seeded one survives
     * exactly then, as in the context switch; Tarwin turns user shadow
     * stacks on only together with the supervisor's.
     */
    mov $1, %eax
    rdsspq %rax
    cmp $1, %rax
    je 0f
    mov $TARWIN_X64_MSR_U_CET, %ecx
    mov $TARWIN_X64_USER_CET_TARWIN, %eax
    xor %edx, %edx
    wrmsr
    mov $TARWIN_X64_MSR_PL3_SSP, %ecx
    mov %r9, %rax
    mov %r9, %rdx
    shr $32, %rdx
    wrmsr
0:  mov %r10, %rsi
    mov %rsi, %gs:TARWIN_X64_PERCPU_SYSCALL_TOP
    mov %rsi, %gs:TARWIN_X64_PERCPU_THREAD_STACK_TOP
    mov %rdi, %rsp
    /* FROM_USER was checked to be one above: this is always a user return. */
    TARWIN_X64_SPECULATION_EXIT

    /* IRET remains the legacy-mode transition.  Once CR4.FRED is active
     * SWAPGS is architecturally undefined, so synthesize the valid initial
     * user FRED frame instead: stack level zero, wait-for-endbranch user
     * control flow, long mode, the SYSCALL software event and no event data.  ERETU
     * then establishes the complete user context, including the GS transition.
     */
    mov %cr4, %rax
    bt $32, %rax                    /* CR4.FRED */
    jc 20f
    mov TARWIN_X64_FRAME_FROM_USER(%rsp), %rax
    test %rax, %rax
    je 2f
    swapgs
2:  mov TARWIN_X64_FRAME_RIP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET(%rsp)
    mov TARWIN_X64_FRAME_CS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 8(%rsp)
    mov TARWIN_X64_FRAME_RFLAGS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 16(%rsp)
    mov TARWIN_X64_FRAME_RSP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 24(%rsp)
    mov TARWIN_X64_FRAME_SS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 32(%rsp)
    jmp 21f
20: movq $1, TARWIN_X64_FRAME_FRED(%rsp)
    mov TARWIN_X64_FRAME_CS(%rsp), %rax
    or $(1 << 18), %rax             /* waiting for ENDBR */
    mov %rax, TARWIN_X64_FRAME_FRED_CS(%rsp)
    movabsq $0x2207000100020000, %rax
    or TARWIN_X64_FRAME_SS(%rsp), %rax
    /* type OTHER, vector one, length two, software-event and long mode:
     * the architectural encoding of the 64-bit SYSCALL transition this
     * frame logically represents. */
    mov %rax, TARWIN_X64_FRAME_FRED_EVENT_INFO(%rsp)
    movq $0, TARWIN_X64_FRAME_FRED_EVENT_DATA(%rsp)
    mov TARWIN_X64_FRAME_ERROR(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET(%rsp)
    mov TARWIN_X64_FRAME_RIP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 8(%rsp)
    mov TARWIN_X64_FRAME_FRED_CS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 16(%rsp)
    mov TARWIN_X64_FRAME_RFLAGS(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 24(%rsp)
    mov TARWIN_X64_FRAME_RSP(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 32(%rsp)
    mov TARWIN_X64_FRAME_FRED_EVENT_INFO(%rsp), %rax
    mov %rax, TARWIN_X64_FRAME_IRET + 40(%rsp)
    movq $0, TARWIN_X64_FRAME_IRET + 48(%rsp)
    movq $0, TARWIN_X64_FRAME_IRET + 56(%rsp)
21: mov $7, %eax
    xor %edx, %edx
    xrstor64 TARWIN_X64_FRAME_XSAVE(%rsp)
    mov TARWIN_X64_FRAME_RBX(%rsp), %rbx
    mov TARWIN_X64_FRAME_RCX(%rsp), %rcx
    mov TARWIN_X64_FRAME_RDX(%rsp), %rdx
    mov TARWIN_X64_FRAME_RSI(%rsp), %rsi
    mov TARWIN_X64_FRAME_RDI(%rsp), %rdi
    mov TARWIN_X64_FRAME_RBP(%rsp), %rbp
    mov TARWIN_X64_FRAME_R8(%rsp), %r8
    mov TARWIN_X64_FRAME_R9(%rsp), %r9
    mov TARWIN_X64_FRAME_R10(%rsp), %r10
    mov TARWIN_X64_FRAME_R11(%rsp), %r11
    mov TARWIN_X64_FRAME_R12(%rsp), %r12
    mov TARWIN_X64_FRAME_R13(%rsp), %r13
    mov TARWIN_X64_FRAME_R14(%rsp), %r14
    mov TARWIN_X64_FRAME_R15(%rsp), %r15
    mov TARWIN_X64_FRAME_RAX(%rsp), %rax
    cmpq $1, TARWIN_X64_FRAME_FRED(%rsp)
    jne 22f
    lea TARWIN_X64_FRAME_IRET(%rsp), %rsp
    testq $3, 16(%rsp)
    jnz 23f
    .byte 0xf2, 0x0f, 0x01, 0xca  /* ERETS */
23: .byte 0xf3, 0x0f, 0x01, 0xca  /* ERETU */
22: lea TARWIN_X64_FRAME_IRET(%rsp), %rsp
    iretq


/* Descriptor-table and task-register primitives. The operand is the pinned
 * architectural 10-byte pseudo-descriptor (limit at byte zero, base at byte
 * two); serialization and TSS validity are Swift composition work.
 */
.globl tarwin_x64_lgdt
.type tarwin_x64_lgdt, @function
tarwin_x64_lgdt:
    lgdt (%rdi)
    ret
.globl tarwin_x64_lidt
.type tarwin_x64_lidt, @function
tarwin_x64_lidt:
    lidt (%rdi)
    ret
.globl tarwin_x64_ltr
.type tarwin_x64_ltr, @function
tarwin_x64_ltr:
    ltr %di
    ret

/* Reload flat kernel data segments and far-return through the supplied code
 * selector. Composition passes the fixed Tarwin selectors and executes this
 * once during boot before interrupts or user transitions. */
.globl tarwin_x64_reload_kernel_segments
.type tarwin_x64_reload_kernel_segments, @function
tarwin_x64_reload_kernel_segments:
    mov %esi, %ds
    mov %esi, %es
    mov %esi, %ss
    pushq %rdi
    leaq 1f(%rip), %rax
    pushq %rax
    lretq
1:  ret

/* Control-register, MSR, CPUID and per-CPU primitives.  Validation of values
 * is Swift composition policy; these are exact single architectural operations.
 */
.balign 16
.globl tarwin_x64_cpuid
.type tarwin_x64_cpuid, @function
tarwin_x64_cpuid:
    push %rbx
    mov %rdx, %r8
    mov %esi, %ecx
    mov %edi, %eax
    cpuid
    mov %eax, 0(%r8)
    mov %ebx, 4(%r8)
    mov %ecx, 8(%r8)
    mov %edx, 12(%r8)
    pop %rbx
    ret

/* Architectural hardware-random instructions. Each primitive performs exactly
 * one architectural attempt: RDSEED/RDRAND report success in CF and leave the
 * destination register unspecified on failure, so the output word is written
 * only on the success branch and the boolean result is explicit. Retrying a
 * transient failure is caller policy; a hidden loop here could make entropy
 * collection an unbounded interrupt-disabled critical section. Use requires
 * machine-wide CPUID evidence, exactly as FEAT_RNG use does on aarch64.
 */
.balign 16
.globl tarwin_x64_rdseed_checked
.type tarwin_x64_rdseed_checked, @function
tarwin_x64_rdseed_checked:
    endbr64
    rdseed %rdx
    jnc 1f
    mov %rdx, (%rdi)
    mov $1, %eax
    ret
1:  xor %eax, %eax
    ret

.balign 16
.globl tarwin_x64_rdrand_checked
.type tarwin_x64_rdrand_checked, @function
tarwin_x64_rdrand_checked:
    endbr64
    rdrand %rdx
    jnc 1f
    mov %rdx, (%rdi)
    mov $1, %eax
    ret
1:  xor %eax, %eax
    ret

.balign 16
.globl tarwin_x64_read_msr
.type tarwin_x64_read_msr, @function
tarwin_x64_read_msr:
    mov %edi, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret

.balign 16
.globl tarwin_x64_write_msr
.type tarwin_x64_write_msr, @function
tarwin_x64_write_msr:
    mov %edi, %ecx
    mov %rsi, %rax
    mov %rsi, %rdx
    shr $32, %rdx
    wrmsr
    ret

/* Debug-register primitives for the kernel-debug session. Debug register
 * numbers are immediate fields in the instruction encodings, so the indexed
 * accessors are compare chains over the four architectural slots. Callers
 * validate the index; an out-of-range read is zero and a write is a no-op.
 */
.balign 16
.globl tarwin_x64_read_debug_address
.type tarwin_x64_read_debug_address, @function
tarwin_x64_read_debug_address:
    endbr64
    cmp $0, %rdi
    je 1f
    cmp $1, %rdi
    je 2f
    cmp $2, %rdi
    je 3f
    cmp $3, %rdi
    je 4f
    xor %eax, %eax
    ret
1:  mov %dr0, %rax
    ret
2:  mov %dr1, %rax
    ret
3:  mov %dr2, %rax
    ret
4:  mov %dr3, %rax
    ret

.balign 16
.globl tarwin_x64_write_debug_address
.type tarwin_x64_write_debug_address, @function
tarwin_x64_write_debug_address:
    endbr64
    cmp $0, %rdi
    je 1f
    cmp $1, %rdi
    je 2f
    cmp $2, %rdi
    je 3f
    cmp $3, %rdi
    je 4f
    ret
1:  mov %rsi, %dr0
    ret
2:  mov %rsi, %dr1
    ret
3:  mov %rsi, %dr2
    ret
4:  mov %rsi, %dr3
    ret

.balign 16
.globl tarwin_x64_read_dr6
.type tarwin_x64_read_dr6, @function
tarwin_x64_read_dr6:
    endbr64
    mov %dr6, %rax
    ret

.balign 16
.globl tarwin_x64_write_dr6
.type tarwin_x64_write_dr6, @function
tarwin_x64_write_dr6:
    endbr64
    mov %rdi, %dr6
    ret

.balign 16
.globl tarwin_x64_read_dr7
.type tarwin_x64_read_dr7, @function
tarwin_x64_read_dr7:
    endbr64
    mov %dr7, %rax
    ret

.balign 16
.globl tarwin_x64_write_dr7
.type tarwin_x64_write_dr7, @function
tarwin_x64_write_dr7:
    endbr64
    mov %rdi, %dr7
    ret

.balign 16
.globl tarwin_x64_read_gs_base
.type tarwin_x64_read_gs_base, @function
tarwin_x64_read_gs_base:
    mov $0xc0000101, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret

.balign 16
.globl tarwin_x64_write_gs_base
.type tarwin_x64_write_gs_base, @function
tarwin_x64_write_gs_base:
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx
    wrmsr
    ret

.balign 16
.globl tarwin_x64_read_cr0
.type tarwin_x64_read_cr0, @function
tarwin_x64_read_cr0:
    mov %cr0, %rax
    ret
.globl tarwin_x64_read_cr2
.type tarwin_x64_read_cr2, @function
tarwin_x64_read_cr2:
    mov %cr2, %rax
    ret
.globl tarwin_x64_read_cr3
.type tarwin_x64_read_cr3, @function
tarwin_x64_read_cr3:
    mov %cr3, %rax
    ret
.globl tarwin_x64_read_cr4
.type tarwin_x64_read_cr4, @function
tarwin_x64_read_cr4:
    mov %cr4, %rax
    ret
.globl tarwin_x64_write_cr3
.type tarwin_x64_write_cr3, @function
tarwin_x64_write_cr3:
    mov %rdi, %cr3
    ret
.globl tarwin_x64_write_cr4
.type tarwin_x64_write_cr4, @function
tarwin_x64_write_cr4:
    mov %rdi, %cr4
    ret

/* One raw architectural timestamp-counter sample.  Ordering fences,
 * frequency conversion and cross-CPU synchronization proof belong to the
 * time composition, so this wrapper adds no ordering or scaling behavior.
 */
.balign 16
.globl tarwin_x64_read_tsc
.type tarwin_x64_read_tsc, @function
tarwin_x64_read_tsc:
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret

/* XCR0 is the machine's architectural XSAVE component control.  XGETBV and
 * XSETBV use ecx=0 for XCR0; the composition proves component support through
 * CPUID before setting optional bits.  XFD remains the per-thread lazy-AMX
 * control, so XCR0 is not rewritten as a per-thread fast path.
 */
.balign 16
.globl tarwin_x64_xgetbv0
.type tarwin_x64_xgetbv0, @function
tarwin_x64_xgetbv0:
    xor %ecx, %ecx
    xgetbv
    shl $32, %rdx
    or %rdx, %rax
    ret
.balign 16
.globl tarwin_x64_xsetbv0
.type tarwin_x64_xsetbv0, @function
tarwin_x64_xsetbv0:
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    xor %ecx, %ecx
    xsetbv
    ret

/* Local x2APIC deadline-timer primitives.  The composition proves x2APIC,
 * invariant-TSC and TSC-deadline support before using them.  These wrappers
 * expose exactly the architectural MSRs and never install a vector, change
 * APIC mode or substitute a periodic timer.
 */
.balign 16
.globl tarwin_local_irq_masked
.type tarwin_local_irq_masked, @function
tarwin_local_irq_masked:
    pushfq
    pop %rax
    test $0x200, %rax             /* RFLAGS.IF */
    sete %al                      /* interrupts are masked when IF is zero */
    movzbl %al, %eax
    ret
.balign 16
.globl tarwin_local_apic_base
.type tarwin_local_apic_base, @function
tarwin_local_apic_base:
    mov $0x1b, %ecx               /* IA32_APIC_BASE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret
.balign 16
.globl tarwin_local_svr
.type tarwin_local_svr, @function
tarwin_local_svr:
    mov $0x80f, %ecx              /* x2APIC spurious-vector register */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret
.balign 16
.globl tarwin_local_lvt
.type tarwin_local_lvt, @function
tarwin_local_lvt:
    mov $0x832, %ecx              /* x2APIC LVT timer register */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret
.balign 16
.globl tarwin_local_tsc_compare
.type tarwin_local_tsc_compare, @function
tarwin_local_tsc_compare:
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    mov $0x6e0, %ecx              /* IA32_TSC_DEADLINE */
    wrmsr
    ret

/* Exact TLB primitives.  INVPCID's descriptor is a sixteen-byte pinned memory
 * operand whose type is the register operand; composition constructs it with
 * x64InvpcidDescriptor.  INVLPGB/TLBSYNC are optional-model operations and are
 * selected by composition only after CPUID evidence.
 */
.balign 16
.globl tarwin_x64_invlpg
.type tarwin_x64_invlpg, @function
tarwin_x64_invlpg:
    invlpg (%rdi)
    ret
.balign 16
.globl tarwin_x64_invpcid
.type tarwin_x64_invpcid, @function
tarwin_x64_invpcid:
    invpcid (%rsi), %rdi
    ret
/* INVPCID type 3: every translation of every PCID except global ones, on
 * this CPU. The descriptor is two zero words on the stack. */
.balign 16
.globl tarwin_x64_invpcid_all
.type tarwin_x64_invpcid_all, @function
tarwin_x64_invpcid_all:
    push $0
    push $0
    mov $3, %eax
    invpcid (%rsp), %rax
    add $16, %rsp
    ret
/* One INVEPT for a caller-built 128-bit descriptor. INVEPT reports both
 * VMfailInvalid (CF) and VMfailValid (ZF) through flags; reduce either flag
 * to boolean failure rather than guessing at a VM-instruction error the
 * caller cannot inspect without a current VMCS. */
.balign 16
.globl tarwin_x64_invept
.type tarwin_x64_invept, @function
tarwin_x64_invept:
    xor %eax, %eax
    invept (%rsi), %rdi
    setc %al
    setz %cl
    or %cl, %al
    xor $1, %al
    ret
/* One INVVPID for a caller-built 128-bit descriptor, with the same boolean
 * reduction of VMfailInvalid/VMfailValid as INVEPT. */
.balign 16
.globl tarwin_x64_invvpid
.type tarwin_x64_invvpid, @function
tarwin_x64_invvpid:
    xor %eax, %eax
    invvpid (%rsi), %rdi
    setc %al
    setz %cl
    or %cl, %al
    xor $1, %al
    ret
.balign 16
.globl tarwin_x64_invlpgb
.type tarwin_x64_invlpgb, @function
tarwin_x64_invlpgb:
    mov %rdi, %rax
    mov %rsi, %rcx
    /* rdx already carries the third architectural input word. */
    invlpgb
    ret
.balign 16
.globl tarwin_x64_tlbsync
.type tarwin_x64_tlbsync, @function
tarwin_x64_tlbsync:
    tlbsync
    ret

/* CET supervisor primitives.  Composition writes token memory only through
 * WRSS and uses RDSSP's nop-when-inactive property with an input of one to
 * distinguish inactive CET (one) from an architecturally aligned live SSP.
 */
.balign 16
.globl tarwin_x64_rdssp
.type tarwin_x64_rdssp, @function
tarwin_x64_rdssp:
    mov $1, %eax
    rdsspq %rax
    ret
.balign 16
.globl tarwin_x64_wrss
.type tarwin_x64_wrss, @function
tarwin_x64_wrss:
    wrssq %rsi, (%rdi)
    ret
.balign 16
.globl tarwin_x64_setssbsy
.type tarwin_x64_setssbsy, @function
tarwin_x64_setssbsy:
    setssbsy
    ret
.balign 16
.globl tarwin_x64_clrssbsy
.type tarwin_x64_clrssbsy, @function
tarwin_x64_clrssbsy:
    clrssbsy (%rdi)
    ret
.balign 16
.globl tarwin_x64_rstorssp
.type tarwin_x64_rstorssp, @function
tarwin_x64_rstorssp:
    rstorssp (%rdi)
    ret
.balign 16
.globl tarwin_x64_saveprevssp
.type tarwin_x64_saveprevssp, @function
tarwin_x64_saveprevssp:
    saveprevssp
    ret
.balign 16
.globl tarwin_x64_incssp
.type tarwin_x64_incssp, @function
tarwin_x64_incssp:
    incsspq %rdi
    ret

/* MMIO primitives.  Loads are fenced after the read so speculative ordering
 * cannot carry device side effects across the primitive boundary; stores are
 * followed by MFENCE.  The address and width are validated by composition.
 */
.balign 16
.globl tarwin_x64_mmio_load8
.type tarwin_x64_mmio_load8, @function
tarwin_x64_mmio_load8:
    movzbl (%rdi), %eax
    lfence
    ret
.globl tarwin_x64_mmio_load16
.type tarwin_x64_mmio_load16, @function
tarwin_x64_mmio_load16:
    movzwl (%rdi), %eax
    lfence
    ret
.globl tarwin_x64_mmio_load32
.type tarwin_x64_mmio_load32, @function
tarwin_x64_mmio_load32:
    movl (%rdi), %eax
    lfence
    ret
.globl tarwin_x64_mmio_load64
.type tarwin_x64_mmio_load64, @function
tarwin_x64_mmio_load64:
    movq (%rdi), %rax
    lfence
    ret
.globl tarwin_x64_mmio_store8
.type tarwin_x64_mmio_store8, @function
tarwin_x64_mmio_store8:
    mov %sil, (%rdi)
    mfence
    ret
.globl tarwin_x64_mmio_store16
.type tarwin_x64_mmio_store16, @function
tarwin_x64_mmio_store16:
    mov %si, (%rdi)
    mfence
    ret
.globl tarwin_x64_mmio_store32
.type tarwin_x64_mmio_store32, @function
tarwin_x64_mmio_store32:
    mov %esi, (%rdi)
    mfence
    ret
.globl tarwin_x64_mmio_store64
.type tarwin_x64_mmio_store64, @function
tarwin_x64_mmio_store64:
    mov %rsi, (%rdi)
    mfence
    ret
.globl tarwin_x64_mmio_order
.type tarwin_x64_mmio_order, @function
tarwin_x64_mmio_order:
    mfence
    ret

.balign 16
.globl tarwin_x64_hlt
.type tarwin_x64_hlt, @function
tarwin_x64_hlt:
    hlt
    ret
/* Idle states entered with MONITOR and MWAIT (Tarwin sections 12.7 and
 * 26.1; decision AX-053).
 *
 * u64 tarwin_x64_monitor_wait(hint, flags, word, expected)
 *
 * Arms the address monitor on the line of `word`, then waits in the state
 * `hint` names unless the word no longer holds `expected`: a store made to
 * the line after it was armed ends the wait, and one made before it is seen
 * by the comparison, so no wake is lost between the caller's last look at
 * the word and the wait. Bit 0 of `flags` is MWAIT's ECX bit 0 (an interrupt
 * ends the wait though RFLAGS.IF is clear; the caller runs with it clear, so
 * the interrupt is taken where the caller next enables it, never in here).
 * Bit 1 overwrites the CPU's buffers (VERW) as the last thing before the
 * wait, for CPUs whose idle logical processor hands its buffer entries to
 * the sibling. Bit 2 is for a CPU without the ECX extension: STI directly
 * before MWAIT, so that interrupts are recognized only once the wait has
 * begun, and CLI after it; the interrupt that ends the wait is taken in
 * here. The caller enters with RFLAGS.IF clear either way and gets it back
 * clear. Returns 1 when the word had changed and nothing waited, 2 after a
 * wait. Every register of the CPU is retained across the wait.
 */
.globl tarwin_x64_monitor_wait
.type tarwin_x64_monitor_wait, @function
tarwin_x64_monitor_wait:
    mov %rcx, %r8
    mov %rdx, %rax
    xor %ecx, %ecx
    xor %edx, %edx
    monitor
    cmp %r8, (%rax)
    jne 2f
    test $2, %esi
    jz 1f
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    verw (%rsp)
    pop %rax
1:  mov %edi, %eax
    mov %esi, %ecx
    and $1, %ecx
    test $4, %esi
    jnz 3f
    mwait
    mov $2, %eax
    ret
3:  sti
.globl tarwin_x64_monitor_wait_taken
tarwin_x64_monitor_wait_taken:
    mwait
.globl tarwin_x64_monitor_wait_resume
tarwin_x64_monitor_wait_resume:
    cli
    mov $2, %eax
    ret
2:  mov $1, %eax
    ret
/* Idle without MONITOR and MWAIT (Tarwin sections 12.7 and 26.1; decision
 * AX-056).
 *
 * u64 tarwin_x64_halt_wait(flags)
 *
 * The caller has RFLAGS.IF clear.  STI is the instruction directly before
 * HLT, so maskable interrupts are recognized only once the CPU has halted
 * and one that was already pending ends the halt at once; CLI follows, so
 * the caller gets IF back clear with the interrupt handled.  Bit 1 of
 * `flags` overwrites the CPU's buffers (VERW) first.  The common entry
 * resumes anything that arrives exactly on the HLT after it.  Returns 2.
 */
.globl tarwin_x64_halt_wait
.type tarwin_x64_halt_wait, @function
tarwin_x64_halt_wait:
    test $2, %edi
    jz 1f
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    verw (%rsp)
    pop %rax
1:  sti
.globl tarwin_x64_halt_wait_halt
tarwin_x64_halt_wait_halt:
    hlt
.globl tarwin_x64_halt_wait_resume
tarwin_x64_halt_wait_resume:
    cli
    mov $2, %eax
    ret
/* u64 tarwin_x64_port_wait(port, flags, settle)
 *
 * An ACPI processor idle state entered by reading a byte from a system I/O
 * port (the `_CST` SystemIO form, and the FADT's P_LVL2 and P_LVL3): the
 * chipset stops the CPU's clock on the read and starts it on the next
 * interrupt, whether RFLAGS.IF lets the CPU take it or not.  The caller
 * has IF clear and keeps it clear, so the interrupt that ends the state is
 * taken where the caller enables interrupts.  The chipset may assert the
 * stop some time after the read completes; bit 2 of `flags` follows it
 * with a 32-bit read of the port `settle`, a register whose read has no
 * effect (the ACPI power-management timer), so that nothing the caller
 * does next runs before the CPU has stopped.  Bit 1 overwrites the CPU's
 * buffers (VERW) first.  Returns 2.
 */
.globl tarwin_x64_port_wait
.type tarwin_x64_port_wait, @function
tarwin_x64_port_wait:
    mov %edx, %ecx
    test $2, %esi
    jz 1f
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    verw (%rsp)
    pop %rax
1:  mov %edi, %edx
    in %dx, %al
    test $4, %esi
    jz 2f
    mov %ecx, %edx
    in %dx, %eax
2:  mov $2, %eax
    ret
/* System I/O ports.  rdi is the port; the value read is zero-extended and
 * the value written is the low bits of rsi.
 */
.globl tarwin_x64_port_in8
.type tarwin_x64_port_in8, @function
tarwin_x64_port_in8:
    mov %edi, %edx
    xor %eax, %eax
    in %dx, %al
    ret
.globl tarwin_x64_port_in16
.type tarwin_x64_port_in16, @function
tarwin_x64_port_in16:
    mov %edi, %edx
    xor %eax, %eax
    in %dx, %ax
    ret
.globl tarwin_x64_port_in32
.type tarwin_x64_port_in32, @function
tarwin_x64_port_in32:
    mov %edi, %edx
    in %dx, %eax
    ret
.globl tarwin_x64_port_out8
.type tarwin_x64_port_out8, @function
tarwin_x64_port_out8:
    mov %edi, %edx
    mov %esi, %eax
    out %al, %dx
    ret
.globl tarwin_x64_port_out16
.type tarwin_x64_port_out16, @function
tarwin_x64_port_out16:
    mov %edi, %edx
    mov %esi, %eax
    out %ax, %dx
    ret
.globl tarwin_x64_port_out32
.type tarwin_x64_port_out32, @function
tarwin_x64_port_out32:
    mov %edi, %edx
    mov %esi, %eax
    out %eax, %dx
    ret
/* u64 tarwin_x64_wake_word_load(word); u64 tarwin_x64_wake_word_signal(word)
 * The word a CPU monitors while it waits: any CPU advances it with one
 * locked instruction, which is what ends the wait, and gets the new value.
 */
.globl tarwin_x64_wake_word_load
.type tarwin_x64_wake_word_load, @function
tarwin_x64_wake_word_load:
    mov (%rdi), %rax
    ret
.globl tarwin_x64_wake_word_signal
.type tarwin_x64_wake_word_signal, @function
tarwin_x64_wake_word_signal:
    mov $1, %eax
    lock xadd %rax, (%rdi)
    inc %rax
    ret
.globl tarwin_x64_pause
.type tarwin_x64_pause, @function
tarwin_x64_pause:
    pause
    ret
.globl tarwin_x64_cli
.type tarwin_x64_cli, @function
tarwin_x64_cli:
    cli
    ret
.globl tarwin_x64_sti
.type tarwin_x64_sti, @function
tarwin_x64_sti:
    sti
    ret
.globl tarwin_x64_read_rflags
.type tarwin_x64_read_rflags, @function
tarwin_x64_read_rflags:
    pushfq
    pop %rax
    ret
.globl tarwin_x64_write_rflags_if
.type tarwin_x64_write_rflags_if, @function
tarwin_x64_write_rflags_if:
    push %rdi
    popfq
    ret

/* Guest entry and exit (Tarwin section 23).
 *
 * A virtual CPU's integer registers that the processor does not keep in its
 * own save area travel in a 14-word spill bank, in the order RBX, RCX, RDX,
 * RSI, RDI, RBP, R8...R15.  RSP, RIP, RFLAGS and the control state always
 * live in the VMCB or VMCS; RAX lives in the VMCB under SVM and in a
 * caller-supplied word under VMX.  Vector state, CR2 under VMX, debug
 * registers and the guest's own IA32_SPEC_CTRL value are the hypervisor's
 * to switch around these calls.
 *
 * Both routines are called with interrupts disabled and return with them
 * disabled.  They preserve the callee-saved registers and clear the
 * caller-saved ones that held guest values, so no guest value survives in a
 * register the kernel did not ask for.
 *
 * Section 25.8, guest to host: each takes an X64GuestSpeculationControl
 * word.  Its low bits and operand fields are those of the user-to-kernel
 * word and are applied after the exit, once the guest's registers are saved
 * and before the first return the kernel executes; bit 5 asks for the CPU's
 * buffers to be overwritten (VERW) as the last instruction before the entry.
 */
.equ TARWIN_X64_SPECULATION_BUFFERS, 32
.equ TARWIN_X64_VMCS_HOST_RSP, 0x6c14
.equ TARWIN_X64_VMCS_HOST_RIP, 0x6c16
.equ TARWIN_X64_VMCS_HOST_SSP, 0x6c1a

/* void tarwin_x64_svm_run(uint64_t vmcbPhysical, uint64_t *spills,
 *                         uint64_t hostStatePhysical, uint64_t speculation)
 *
 * One VMRUN and the #VMEXIT that ends it.  hostStatePhysical names a page
 * this CPU owns for the part of its own state that VMRUN does not switch
 * (FS, GS, TR and LDTR with their hidden parts, KernelGSBase, the SYSCALL
 * and SYSENTER MSRs): VMSAVE stores it there, VMLOAD brings the guest's in
 * from the VMCB, and the reverse pair runs after the exit.  The global
 * interrupt flag is clear from before the first of these until after the
 * last, so no interrupt, NMI or SMI sees a mixture; RFLAGS.IF is set across
 * VMRUN itself so that, with virtual interrupt masking, a physical interrupt
 * ends the guest's run and is taken by the kernel after STGI and the
 * caller's own enable.  The exit code and exit information are read from
 * the VMCB by the caller.
 */
.equ TARWIN_X64_SVM_FRAME_SPILLS, 0
.equ TARWIN_X64_SVM_FRAME_HOST, 8
.equ TARWIN_X64_SVM_FRAME_SPECULATION, 16
.equ TARWIN_X64_SVM_FRAME_SELECTOR, 24
.equ TARWIN_X64_SVM_FRAME_SIZE, 32
.balign 16
.globl tarwin_x64_svm_run
.type tarwin_x64_svm_run, @function
tarwin_x64_svm_run:
    endbr64
    push %rbp
    push %rbx
    push %r12
    push %r13
    push %r14
    push %r15
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    push %rcx
    push %rdx
    push %rsi
    clgi
    mov %rdx, %rax
    vmsave
    mov %rdi, %rax
    vmload
    sti
    mov 0(%rsi), %rbx
    mov 8(%rsi), %rcx
    mov 16(%rsi), %rdx
    mov 32(%rsi), %rdi
    mov 40(%rsi), %rbp
    mov 48(%rsi), %r8
    mov 56(%rsi), %r9
    mov 64(%rsi), %r10
    mov 72(%rsi), %r11
    mov 80(%rsi), %r12
    mov 88(%rsi), %r13
    mov 96(%rsi), %r14
    mov 104(%rsi), %r15
    mov 24(%rsi), %rsi
    testb $TARWIN_X64_SPECULATION_BUFFERS, TARWIN_X64_SVM_FRAME_SPECULATION(%rsp)
    jz 1f
    verw TARWIN_X64_SVM_FRAME_SELECTOR(%rsp)
1:  vmrun
    cli
    /* #VMEXIT restored RSP and RAX (the VMCB address) and nothing else. */
    vmsave
    push %rbx
    mov 8 + TARWIN_X64_SVM_FRAME_SPILLS(%rsp), %rbx
    mov %rcx, 8(%rbx)
    mov %rdx, 16(%rbx)
    mov %rsi, 24(%rbx)
    mov %rdi, 32(%rbx)
    mov %rbp, 40(%rbx)
    mov %r8, 48(%rbx)
    mov %r9, 56(%rbx)
    mov %r10, 64(%rbx)
    mov %r11, 72(%rbx)
    mov %r12, 80(%rbx)
    mov %r13, 88(%rbx)
    mov %r14, 96(%rbx)
    mov %r15, 104(%rbx)
    popq (%rbx)
    mov TARWIN_X64_SVM_FRAME_HOST(%rsp), %rax
    vmload
    mov TARWIN_X64_SVM_FRAME_SPECULATION(%rsp), %rbx
    test $0x1f, %bl                 /* any of the after-exit mitigations */
    jz 2f
    call tarwin_x64_entry_speculation
2:
    xor %eax, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    xor %esi, %esi
    xor %edi, %edi
    xor %r8d, %r8d
    xor %r9d, %r9d
    xor %r10d, %r10d
    xor %r11d, %r11d
    stgi
    add $TARWIN_X64_SVM_FRAME_SIZE, %rsp
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbx
    pop %rbp
    ret
.size tarwin_x64_svm_run, . - tarwin_x64_svm_run

/* uint64_t tarwin_x64_vmx_run(uint64_t *spills, uint64_t *rax,
 *                             uint64_t launched, uint64_t speculation)
 *
 * One VM entry on the current VMCS and the VM exit that ends it: VMLAUNCH
 * when launched is zero, VMRESUME otherwise.  Returns 0 after a VM exit
 * (the exit reason is in the VMCS), 1 when the entry failed without a
 * current VMCS (VMfailInvalid) and 2 when it failed with an error number in
 * the VMCS's VM-instruction error field (VMfailValid).  After a failed
 * entry the spill bank and the RAX word are unchanged.
 *
 * The routine owns the three host-state fields that describe its own frame:
 * it writes the host RSP and RIP on every call, and the host SSP when
 * supervisor shadow stacks are active (the caller sets the exit control
 * that loads CET state exactly then).  Every other host-state field is the
 * caller's.
 */
.equ TARWIN_X64_VMX_FRAME_SPILLS, 0
.equ TARWIN_X64_VMX_FRAME_RAX, 8
.equ TARWIN_X64_VMX_FRAME_LAUNCHED, 16
.equ TARWIN_X64_VMX_FRAME_SPECULATION, 24
.equ TARWIN_X64_VMX_FRAME_SELECTOR, 32
.equ TARWIN_X64_VMX_FRAME_SIZE, 40
.balign 16
.globl tarwin_x64_vmx_run
.type tarwin_x64_vmx_run, @function
tarwin_x64_vmx_run:
    endbr64
    push %rbp
    push %rbx
    push %r12
    push %r13
    push %r14
    push %r15
    mov %ss, %eax
    push %rax                      /* a selector for VERW to name */
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    mov $TARWIN_X64_VMCS_HOST_RSP, %eax
    vmwrite %rsp, %rax
    jbe .Lvmx_entry_failed
    mov $TARWIN_X64_VMCS_HOST_RIP, %eax
    lea .Lvmx_exit(%rip), %rcx
    vmwrite %rcx, %rax
    jbe .Lvmx_entry_failed
    xor %eax, %eax
    rdsspq %rax                    /* stays zero without shadow stacks */
    test %rax, %rax
    jz 1f
    mov $TARWIN_X64_VMCS_HOST_SSP, %ecx
    vmwrite %rax, %rcx
    jbe .Lvmx_entry_failed
1:  mov (%rsi), %rax
    mov 0(%rdi), %rbx
    mov 8(%rdi), %rcx
    mov 16(%rdi), %rdx
    mov 24(%rdi), %rsi
    mov 40(%rdi), %rbp
    mov 48(%rdi), %r8
    mov 56(%rdi), %r9
    mov 64(%rdi), %r10
    mov 72(%rdi), %r11
    mov 80(%rdi), %r12
    mov 88(%rdi), %r13
    mov 96(%rdi), %r14
    mov 104(%rdi), %r15
    mov 32(%rdi), %rdi
    testb $TARWIN_X64_SPECULATION_BUFFERS, TARWIN_X64_VMX_FRAME_SPECULATION(%rsp)
    jz 2f
    verw TARWIN_X64_VMX_FRAME_SELECTOR(%rsp)
2:  cmpq $1, TARWIN_X64_VMX_FRAME_LAUNCHED(%rsp)   /* carry: not yet launched */
    jnc 3f
    vmlaunch
    jmp .Lvmx_entry_failed
3:  vmresume
    /* Reached only when the entry failed: carry without a current VMCS,
       zero with an error number.  The guest's values are discarded. */
.Lvmx_entry_failed:
    mov $1, %eax
    mov $2, %ecx
    cmovnc %ecx, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    xor %esi, %esi
    xor %edi, %edi
    xor %r8d, %r8d
    xor %r9d, %r9d
    xor %r10d, %r10d
    xor %r11d, %r11d
    add $TARWIN_X64_VMX_FRAME_SIZE, %rsp
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbx
    pop %rbp
    ret
.balign 16
.Lvmx_exit:
    endbr64
    push %rbx
    mov 8 + TARWIN_X64_VMX_FRAME_SPILLS(%rsp), %rbx
    mov %rcx, 8(%rbx)
    mov %rdx, 16(%rbx)
    mov %rsi, 24(%rbx)
    mov %rdi, 32(%rbx)
    mov %rbp, 40(%rbx)
    mov %r8, 48(%rbx)
    mov %r9, 56(%rbx)
    mov %r10, 64(%rbx)
    mov %r11, 72(%rbx)
    mov %r12, 80(%rbx)
    mov %r13, 88(%rbx)
    mov %r14, 96(%rbx)
    mov %r15, 104(%rbx)
    popq (%rbx)
    mov TARWIN_X64_VMX_FRAME_RAX(%rsp), %rbx
    mov %rax, (%rbx)
    mov TARWIN_X64_VMX_FRAME_SPECULATION(%rsp), %rbx
    test $0x1f, %bl                 /* any of the after-exit mitigations */
    jz 4f
    call tarwin_x64_entry_speculation
4:
    xor %eax, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    xor %esi, %esi
    xor %edi, %edi
    xor %r8d, %r8d
    xor %r9d, %r9d
    xor %r10d, %r10d
    xor %r11d, %r11d
    add $TARWIN_X64_VMX_FRAME_SIZE, %rsp
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbx
    pop %rbp
    ret
.size tarwin_x64_vmx_run, . - tarwin_x64_vmx_run

/* uint64_t tarwin_x64_vmxon(uint64_t regionPhysical)
 *
 * Enter VMX root operation on the current CPU.  The operand is the physical
 * address of the caller's validated VMXON region.  Returns 0 when the CPU is
 * in VMX root operation, 1 for VMfailInvalid and 2 for VMfailValid (whose
 * error number is architectural VMX-instruction-error evidence owned by the
 * caller).  Every register other than RAX is preserved.
 */
.balign 16
.globl tarwin_x64_vmxon
.type tarwin_x64_vmxon, @function
tarwin_x64_vmxon:
    endbr64
    push %rdi
    vmxon (%rsp)
    mov $0, %eax                    /* mov preserves the instruction result flags */
    jc 1f                           /* VMfailInvalid */
    jnz 2f                          /* success */
    mov $2, %eax                    /* VMfailValid */
    jmp 2f
1:  mov $1, %eax
2:  pop %rdi
    ret
.size tarwin_x64_vmxon, . - tarwin_x64_vmxon

/* uint64_t tarwin_x64_vmxoff(void)
 *
 * Leave VMX root operation on the current CPU, with the same result encoding
 * as tarwin_x64_vmxon.  CR4.VMXE is separate architectural state and remains
 * the caller's explicit second teardown step.
 */
.balign 16
.globl tarwin_x64_vmxoff
.type tarwin_x64_vmxoff, @function
tarwin_x64_vmxoff:
    endbr64
    vmxoff
    mov $0, %eax                    /* mov preserves the instruction result flags */
    jc 1f                           /* VMfailInvalid */
    jnz 2f                          /* success */
    mov $2, %eax                    /* VMfailValid */
    jmp 2f
1:  mov $1, %eax
2:  ret
.size tarwin_x64_vmxoff, . - tarwin_x64_vmxoff

#endif
