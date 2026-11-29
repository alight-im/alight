/*
 * Bare-metal harness for Tarwin's production x64 secondary-CPU trampoline.
 *
 * QEMU enters the boot CPU through PVH in 32-bit protected mode. This file
 * establishes long mode with the low memory and kernel upper-half aliases the
 * trampoline contract needs, then Probe.swift copies and publishes the real
 * Entry.S trampoline. The measured path is the production template's real-mode
 * entry, protected/long-mode transition, per-CPU base publication, supervisor
 * shadow-stack activation, status publication and upper-half handoff.
 *
 * The two fixed pages at 16 MiB are supervisor shadow-stack pages. Every other
 * page in their 2 MiB slot is ordinary read/write memory; both kinds are
 * represented with exact 4 KiB leaves because a 2 MiB leaf cannot carry the
 * shadow-stack Write=0/Dirty=1 encoding for only those pages.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ TRAMPOLINE, 0x8000
.equ SHADOW_BASE, 0x1000000
.equ SHADOW_TOP, 0x1001000

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start - PROBE_OFFSET

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    /* Tarwin uses the local APIC only; legacy PIC lines must never interrupt
     * this harness before its machine state exists. */
    movb $0xff, %al
    outb %al, $0x21
    outb %al, $0xa1
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $0xfffffff3, %eax        /* no EM, no TS */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $(long_entry - PROBE_OFFSET)

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    xor %ecx, %ecx
    mov $7, %eax                  /* x87, SSE and AVX baseline state */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_boot_stack_top(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
probe_fail_code:
    lea fail_digits(%rip), %rdi
    mov %eax, %edx
    and $0xf, %edx
    add $'a', %edx
    mov %dl, 6(%rdi)
    shr $4, %eax
    and $0xf, %eax
    add $'a', %eax
    mov %al, 5(%rdi)
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
probe_exit:
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_absent(): the CPU cannot run the CET-gated production path. */
.balign 16
.globl probe_absent
probe_absent:
    endbr64
    cli
    lea absent_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax
    jmp probe_exit

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
probe_write:
    mov %rdi, %rsi
1:  mov $0x3fd, %dx
2:  in (%dx), %al
    test $0x20, %al
    jz 2b
    lodsb
    test %al, %al
    jz 3f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp 1b
3:  ret

/* The composition entry the copied trampoline reaches through the
 * architecture's upper-half secondary entry. It must begin with ENDBR64:
 * supervisor indirect-branch tracking is active before that indirect jump.
 * RDI already carries the published CPU number for probe_secondary_main. */
.balign 16
.globl probe_secondary_entry
probe_secondary_entry:
    endbr64
    /* The architectural high-half entry preserves the trampoline base in
     * r9 while CPUID owns rbx. In this reset handoff the direct legacy jump
     * has r9 zero, so the marker distinguishes the two paths. Pass it as the
     * second argument before the first call. */
    mov %r9, %rsi
    call probe_secondary_main
    cli
0:  hlt
    jmp 0b

.balign 16
.globl probe_stop
probe_stop:
    endbr64
    cli
0:  hlt
    jmp 0b

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_secondary_entry_address, probe_secondary_entry
address_of probe_cpu1_block_address, probe_cpu1_block
address_of probe_words_address, probe_words
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_secondary_stack_base_address, probe_secondary_stack_base
address_of probe_secondary_stack_top_address, probe_secondary_stack_top

.balign 16
.globl probe_trampoline_address
probe_trampoline_address:
    endbr64
    movabs $(PROBE_OFFSET + TRAMPOLINE), %rax
    ret

.balign 16
.globl probe_shadow_token_address
probe_shadow_token_address:
    endbr64
    movabs $(PROBE_OFFSET + SHADOW_TOP - 8), %rax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-AP-TRAMPOLINE\n"
absent_message: .asciz "X64-AP-TRAMPOLINE-ABSENT\n"
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
boot_gdtr:
    .word 23
    .long boot_gdt - PROBE_OFFSET
empty_idtr:
    .word 0
    .quad 0

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"

/* The first 128 MiB at virtual zero and at PROBE_OFFSET. The 16...18 MiB
 * slot is walked at 4 KiB granularity so its first two pages can be shadow
 * stack memory while the rest stay ordinary writable memory. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
.balign 4096
boot_l3:
    .quad boot_l2 - PROBE_OFFSET + 3
    .zero 4096 - 8
.balign 4096
boot_l2:
.set frame, 0
.rept 8
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .quad boot_pt_16m - PROBE_OFFSET + 3
    .set frame, frame + 0x200000
.rept 55
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8
.balign 4096
boot_pt_16m:
    .quad SHADOW_BASE + 0x8000000000000041     /* present, dirty, NX: shadow */
    .quad SHADOW_BASE + 4096 + 0x8000000000000041
.set frame, SHADOW_BASE + 8192
.rept 510
    .quad frame + 0x8000000000000003           /* present, writable, NX */
    .set frame, frame + 4096
.endr

.section .bss,"aw",@nobits
.balign 4096
probe_boot_stack: .zero STACK_BYTES
probe_boot_stack_top:
probe_secondary_stack_base: .zero STACK_BYTES
probe_secondary_stack_top:
.balign 64
probe_cpu1_block: .zero 128
probe_words: .zero 8 * 8
