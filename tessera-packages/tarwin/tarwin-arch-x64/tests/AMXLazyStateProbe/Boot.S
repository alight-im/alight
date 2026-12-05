/* Bare-metal QEMU execution probe for lazy x64 AMX machine state.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation with a TSS
 * for the ring transition, long-mode translation, a minimal architectural
 * IDT for the two deliberate traps, and XCR0's baseline-plus-AMX component
 * set where the processor enumerates it. The first measured object is the
 * architectural XFD contract: a ring-3 LDTILECFG with XTILEDATA disabled
 * faults exactly once in #NM and leaves IA32_XFD_ERR naming component 18.
 * The second is Entry.S's real mask-exact XSAVE/XRSTOR primitive pair moving
 * a populated tile configuration and tile data through the standard-format
 * lazy-state image without dropping or aliasing a byte.
 */

.equ XSAVE_IMAGE_SIZE, 65536
.equ XSAVE_AMX_MASK, 0x60007       /* x87|SSE|AVX plus components 17 and 18 */
.equ XSAVE_AMX_COMPONENT_MASK, 0x60000
.equ XFD_AMX_DATA_BIT, 0x40000
.equ XSTATE_BV_OFFSET, 512
.equ TILE_CONFIG_BYTES, 64
.equ TILE_DATA_BYTES, 8192
.equ TILE_ACTIVE_BYTES, 1024       /* 16 rows of 64 bytes in tmm0 */
.equ TILE_ACTIVE_WORDS, 128
.equ TILE_DATA_WORDS, 1024
.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23
.equ TSS_SELECTOR, 0x28

/* Exact architectural encodings used regardless of assembler AMX feature
   support. LDTILECFG/STTILECFG use (%rdi); TILELOADD/TILESTORED use the
   required SIB form with base %rsi, index %rdx and scale one. */
.macro LDTILECFG_RDI
    .byte 0xc4, 0xe2, 0x78, 0x49, 0x07
.endm
.macro STTILECFG_RDI
    .byte 0xc4, 0xe2, 0x79, 0x49, 0x07
.endm
.macro TILERELEASE_EXACT
    .byte 0xc4, 0xe2, 0x78, 0x49, 0xc0
.endm
.macro TILELOADD_TMM0_RSI_RDX
    .byte 0xc4, 0xe2, 0x7b, 0x4b, 0x04, 0x16
.endm
.macro TILESTORED_TMM0_RSI_RDX
    .byte 0xc4, 0xe2, 0x7a, 0x4b, 0x04, 0x16
.endm

.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld

    /* Positive evidence requires AMX tile state, both XSAVE tile components
       and XFD. Absence is bounded non-evidence; malformed component geometry
       on a CPU claiming the feature is a harness failure once long mode is
       running. */
    xor %edi, %edi
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %edx         /* CPUID.(7,0).EDX bit 24: AMX-TILE */
    je 1f
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb 1f
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    and $XSAVE_AMX_COMPONENT_MASK, %eax
    cmp $XSAVE_AMX_COMPONENT_MASK, %eax
    jne 1f
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10, %eax              /* CPUID.(D,1).EAX bit 4: XFD */
    je 1f
    jmp 2f
1:  mov $1, %edi
2:  mov %edi, feature_absent

    lgdt gdtr
    movl $host_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    test %edi, %edi
    jne 3f
    xorl %ecx, %ecx               /* XCR0: baseline plus XTILECFG/XTILEDATA */
    movl $XSAVE_AMX_MASK, %eax
    xorl %edx, %edx
    xsetbv
3:  movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x901, %eax              /* SCE, LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64

/* rdi is the vector and rsi the handler of one present 64-bit interrupt
   gate. Selector 8 is this harness's flat kernel code selector; IST zero is
   enough because every deliberate exception enters on TSS RSP0 from ring 3. */
.balign 16
install_gate:
    mov %rdi, %rdx
    shl $4, %rdx
    lea idt(%rip), %rax
    add %rax, %rdx
    mov %rsi, %rax
    mov %ax, 0(%rdx)
    movw $8, 2(%rdx)
    movw $0, 4(%rdx)
    movb $0x8e, 5(%rdx)
    shr $16, %rax
    mov %ax, 6(%rdx)
    shr $16, %rax
    mov %eax, 8(%rdx)
    movl $0, 12(%rdx)
    ret

.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    lea harness_stack_top(%rip), %rsp
    xor %ebp, %ebp

    cmpl $0, feature_absent(%rip)
    jne feature_absent_exit

    /* CPUID.(D,17) and CPUID.(D,18) are the hardware-enumerated standard-
       format geometry. XTILECFG is exactly 64 bytes and XTILEDATA exactly
       8192; both must be 64-byte aligned, nonoverlapping and inside the
       probe's pinned images. */
    mov $0xd, %eax
    mov $17, %ecx
    cpuid
    cmp $TILE_CONFIG_BYTES, %eax
    jne fail_harness
    test $63, %ebx
    jne fail_harness
    cmp $576, %ebx
    jb fail_harness
    mov %ebx, cfg_offset(%rip)

    mov $0xd, %eax
    mov $18, %ecx
    cpuid
    cmp $TILE_DATA_BYTES, %eax
    jne fail_harness
    test $63, %ebx
    jne fail_harness
    cmp $576, %ebx
    jb fail_harness
    mov %ebx, data_offset(%rip)

    mov cfg_offset(%rip), %eax
    add $TILE_CONFIG_BYTES, %eax
    cmp $XSAVE_IMAGE_SIZE, %eax
    ja fail_harness
    mov data_offset(%rip), %ecx
    cmp %ecx, %eax
    jbe 4f
    mov %ecx, %eax
    add $TILE_DATA_BYTES, %eax
    mov cfg_offset(%rip), %ecx
    cmp %ecx, %eax
    ja fail_harness
4:  mov data_offset(%rip), %eax
    add $TILE_DATA_BYTES, %eax
    cmp $XSAVE_IMAGE_SIZE, %eax
    ja fail_harness

    /* Load the TSS. Ring-3 exceptions switch to its RSP0 before either
       deliberate handler runs. The descriptor base bitfields are runtime
       arithmetic because cross-section link-time bitfield expressions cannot
       be assembled. */
    lea exception_stack_top(%rip), %rcx
    mov %rcx, tss+4(%rip)           /* RSP0 is the qword at TSS offset 4 */
    lea tss(%rip), %rax
    mov $103, %rdx                  /* limit: the 104-byte architectural TSS */
    mov %rax, %rcx
    and $0xffff, %rcx
    shl $16, %rcx
    or %rcx, %rdx                   /* base bits 0...15 */
    mov %rax, %rcx
    shr $16, %rcx
    and $0xff, %rcx
    shl $32, %rcx
    or %rcx, %rdx                   /* base bits 16...23 */
    mov $0x89, %rcx
    shl $40, %rcx
    or %rcx, %rdx                   /* present, available 64-bit TSS */
    mov %rax, %rcx
    shr $24, %rcx
    and $0xff, %rcx
    shl $56, %rcx
    or %rcx, %rdx                   /* base bits 24...31 */
    mov %rdx, gdt+40(%rip)
    shr $32, %rax
    mov %rax, gdt+48(%rip)          /* base bits 32...63, reserved zero */
    mov $TSS_SELECTOR, %ax
    ltr %ax

    mov $6, %edi
    lea kernel_trap_entry(%rip), %rsi
    call install_gate
    mov $7, %edi
    lea xfd_trap_entry(%rip), %rsi
    call install_gate
    lea idtr(%rip), %rax
    lidt (%rax)

    /* A valid palette-one tile configuration: tmm0 has sixteen rows of
       sixty-four bytes and every unused tile row is zero. */
    movb $1, tilecfg(%rip)          /* palette 1 */
    movw $64, tilecfg+16(%rip)      /* tmm0 column bytes */
    movb $16, tilecfg+48(%rip)      /* tmm0 rows */

    /* Populate the complete active tmm0 tile with distinct nonzero qwords. */
    lea tile_source(%rip), %rdi
    xor %ecx, %ecx
5:  lea 1(%rcx), %rax
    mov %rax, (%rdi,%rcx,8)
    inc %ecx
    cmp $TILE_ACTIVE_WORDS, %ecx
    jne 5b

    /* Arm the lazy first-use trap and enter ring 3. Only XTILEDATA is under
       XFD control; XTILECFG has no independent XFD bit. */
    mov $0x1c4, %ecx                /* IA32_XFD */
    mov $XFD_AMX_DATA_BIT, %eax
    xor %edx, %edx
    wrmsr

    push $USER_DATA
    lea user_stack_top(%rip), %rax
    push %rax
    pushq $0x2                      /* user interrupts stay masked */
    push $USER_CODE
    lea user_entry(%rip), %rax
    push %rax
    iretq

/* Ring-3 first-use experiment. LDTILECFG is five bytes in this exact
   register-indirect encoding. A correct XFD machine never executes it while
   bit 18 is armed: #NM arrives once, the trap handler skips those five bytes,
   and the deliberate #UD below returns control to the harness. */
.balign 16
user_entry:
    lea tilecfg(%rip), %rdi
.globl amx_xfd_fault_insn
amx_xfd_fault_insn:
    LDTILECFG_RDI
    cmpq $1, nm_count(%rip)
    je 6f
    movq $1, user_status(%rip)
6:  ud2
0:  hlt
    jmp 0b

/* #NM from the user instruction. The frame came from ring 3, so it has five
   machine words. Advance only the exact faulting RIP and only by the exact
   LDTILECFG encoding length; any other #NM is harness failure evidence. */
.balign 16
xfd_trap_entry:
    push %rax
    lea amx_xfd_fault_insn(%rip), %rax
    cmp %rax, 8(%rsp)
    jne fail_mismatch
    pop %rax
    incq nm_count(%rip)
    addq $5, (%rsp)
    iretq

/* #UD is the probe's deliberate ring-3 completion doorbell. The handler is
   already in ring 0 on TSS RSP0; it abandons the user frame and resumes the
   privileged measurement. There is no user context left worth preserving. */
.balign 16
kernel_trap_entry:
    lea harness_stack_top(%rip), %rsp
    jmp kernel_continue

.balign 16
kernel_continue:
    cmpq $1, nm_count(%rip)
    jne fail_mismatch
    cmpq $0, user_status(%rip)
    jne fail_mismatch

    /* IA32_XFD_ERR names XTILEDATA exactly. It is sticky evidence and must
       be cleared before the architectural first-use admission is complete. */
    mov $0x1c5, %ecx                /* IA32_XFD_ERR */
    rdmsr
    test %edx, %edx
    jne fail_mismatch
    cmp $XFD_AMX_DATA_BIT, %eax
    jne fail_mismatch
    xor %eax, %eax
    xor %edx, %edx
    wrmsr

    mov $0x1c4, %ecx                /* IA32_XFD */
    xor %eax, %eax
    xor %edx, %edx
    wrmsr
    rdmsr
    test $XFD_AMX_DATA_BIT, %eax
    jne fail_mismatch

    /* Configure tmm0 and populate all sixteen active rows from memory. */
    lea tilecfg(%rip), %rdi
    LDTILECFG_RDI
    lea tile_source(%rip), %rsi
    mov $64, %edx                   /* one row every 64 bytes */
    TILELOADD_TMM0_RSI_RDX

    /* Save only the two AMX components through Entry.S's real lazy-state
       primitive. The complete populated configuration and active tile bytes
       must land at their CPUID-enumerated standard-format offsets. */
    lea save_image(%rip), %rdi
    mov $XSAVE_AMX_COMPONENT_MASK, %esi
    call tarwin_x64_xsave_mask

    mov save_image+XSTATE_BV_OFFSET(%rip), %rax
    and $XSAVE_AMX_COMPONENT_MASK, %rax
    cmp $XSAVE_AMX_COMPONENT_MASK, %rax
    jne fail_mismatch

    mov cfg_offset(%rip), %eax
    lea save_image(%rip), %r10
    add %rax, %r10
    lea tilecfg(%rip), %r11
    xor %ecx, %ecx
7:  mov (%r10,%rcx,8), %rax
    cmp (%r11,%rcx,8), %rax
    jne fail_mismatch
    inc %ecx
    cmp $8, %ecx
    jne 7b

    mov data_offset(%rip), %eax
    lea save_image(%rip), %r10
    add %rax, %r10
    lea tile_source(%rip), %r11
    xor %ecx, %ecx
8:  mov (%r10,%rcx,8), %rax
    cmp (%r11,%rcx,8), %rax
    jne fail_mismatch
    inc %ecx
    cmp $TILE_ACTIVE_WORDS, %ecx
    jne 8b
81: mov (%r10,%rcx,8), %rax
    test %rax, %rax
    jne fail_mismatch
    inc %ecx
    cmp $TILE_DATA_WORDS, %ecx
    jne 81b

    /* TILERELEASE returns both tile configuration and data to init state.
       Restoring the saved image must therefore recreate both sides; a mere
       data-byte copy into memory would not pass the architectural reload. */
    TILERELEASE_EXACT
    lea save_image(%rip), %rdi
    mov $XSAVE_AMX_COMPONENT_MASK, %esi
    call tarwin_x64_xrstor_mask

    lea cfg_capture(%rip), %rdi
    STTILECFG_RDI
    lea tilecfg(%rip), %rsi
    xor %ecx, %ecx
9:  mov (%rdi,%rcx,8), %rax
    cmp (%rsi,%rcx,8), %rax
    jne fail_mismatch
    inc %ecx
    cmp $8, %ecx
    jne 9b

    lea tile_output(%rip), %rsi
    mov $64, %edx
    TILESTORED_TMM0_RSI_RDX
    lea tile_source(%rip), %rdi
    xor %ecx, %ecx
10: mov (%rsi,%rcx,8), %rax
    cmp (%rdi,%rcx,8), %rax
    jne fail_mismatch
    inc %ecx
    cmp $TILE_ACTIVE_WORDS, %ecx
    jne 10b

    lea pass_message(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

feature_absent_exit:
    lea absent_message(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* same bounded exit; the marker decides */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_mismatch:
    lea mismatch_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_harness:
    lea harness_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* rsi names a NUL-terminated harness message. COM1 is polling-only here. */
write_serial:
    mov $0x3fd, %dx
1:  in (%dx), %al
    test $0x20, %al
    jz 1b
    lodsb
    test %al, %al
    jz 2f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp write_serial
2:  ret

/* Composition-owned symbols referenced by the complete privileged object.
   They are unreachable in this probe; reaching one is harness failure. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail_harness
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail_harness
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail_harness

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .rodata,"a",@progbits
pass_message: .asciz "X64-AMX-LAZY-STATE-EXACT\n"
absent_message: .asciz "X64-AMX-LAZY-STATE-ABSENT\n"
mismatch_message: .asciz "X64-AMX-LAZY-STATE-MISMATCH\n"
harness_message: .asciz "X64-AMX-LAZY-STATE-HARNESS-FAILED\n"

.section .data,"aw",@progbits
.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
    .quad 0x00affa000000ffff      /* 0x18: flat 64-bit user code */
    .quad 0x00cff2000000ffff      /* 0x20: flat user data */
    .quad 0                       /* 0x28: TSS low, patched before ltr */
    .quad 0                       /* 0x30: TSS high */
gdtr:
    .word 55
    .long gdt
idtr:
    .word 4095
    .quad idt
feature_absent:
    .long 0
cfg_offset:
    .long 0
data_offset:
    .long 0
nm_count:
    .quad 0
user_status:
    .quad 0

.balign 4096
host_l4:
    .quad host_l3 + 0x7
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 0x7
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with writable user-accessible 2 MiB
       pages. SMEP/SMAP composition is outside this harness; the user bit is
       what lets ring 3 execute and touch its deliberate first-use memory. */
    .quad 0x0000000000000087
    .quad 0x0000000000200087
    .quad 0x0000000000400087
    .quad 0x0000000000600087
    .quad 0x0000000000800087
    .quad 0x0000000000a00087
    .quad 0x0000000000c00087
    .quad 0x0000000000e00087
    .zero 4096 - 8 * 8

.section .bss,"aw",@nobits
.balign 16
    .zero 8192
harness_stack_top:
.balign 16
    .zero 8192
exception_stack_top:
.balign 16
    .zero 8192
user_stack_top:

.balign 8
tss: .zero 104
.balign 4096
idt: .zero 4096
.balign 64
tilecfg: .zero TILE_CONFIG_BYTES
.balign 64
cfg_capture: .zero TILE_CONFIG_BYTES
.balign 64
tile_source: .zero TILE_ACTIVE_BYTES
.balign 64
tile_output: .zero TILE_ACTIVE_BYTES
.balign 64
save_image: .zero XSAVE_IMAGE_SIZE
