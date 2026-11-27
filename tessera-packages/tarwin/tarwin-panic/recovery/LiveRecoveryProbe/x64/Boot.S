/*
 * Bare-metal entry for the live recovery probe on QEMU's q35 machine
 * (x64): one CPU, entered at the reset vector as the machine's firmware.
 * The probe is the ROM: the reset page at its end enters protected mode,
 * copies the probe's loaded bytes to RAM at 1 MiB and jumps to them, where
 * the image sets long mode up and runs `recovery_probe_main`.  Everything
 * recovery decides is in Probe.swift and the packages it links; this file
 * is the CPU entry, the memory and port accessors, the C memory routines a
 * kernel supplies, and the reset and exit ports, which are the harness's
 * way out and not kernel functionality.
 */

.set ROM_BASE, 0xffc00000
.set IMAGE_BASE, 0x100000
.set RESET_BASE, 0xfffff000

/* The reset page: real mode at 0xfffffff0 with the code segment based at
 * 0xffff0000.  Enter protected mode, copy the probe to RAM, jump to it. */
.section .reset,"ax"
.code16
reset_start:
reset16:
    cli
    lgdtl %cs:(0xf000 + reset_gdtptr - reset_start)
    movl %cr0, %eax
    orl $1, %eax
    movl %eax, %cr0
    ljmpl $0x08, $(RESET_BASE + reset32 - reset_start)
.code32
reset32:
    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movl $ROM_BASE, %esi
    movl $IMAGE_BASE, %edi
    movl $probe_image_words, %ecx
    cld
    rep movsl
    movl $IMAGE_BASE, %eax
    jmp *%eax
.balign 8
reset_gdt:
    .quad 0
    .quad 0x00cf9a000000ffff
    .quad 0x00cf92000000ffff
reset_gdtptr:
    .word 23
    .long RESET_BASE + reset_gdt - reset_start
.org 0xff0
.code16
    jmp reset16
.org 0x1000

/* Protected-mode entry in RAM.  No interrupt is ever unmasked: the program
 * is polled, so no interrupt table exists and an exception, which triples
 * into a reset the harness reads as the machine ending, is a failure. */
.section .text.boot,"ax"
.code32
.globl _start32
_start32:
    cli
    cld
    lgdt probe_gdtptr
    ljmpl $0x08, $1f
1:  movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    /* The image's zero-initialized data, which holds the page tables. */
    movl $probe_bss_start, %edi
    movl $probe_bss_end, %ecx
    subl %edi, %ecx
    shrl $2, %ecx
    xorl %eax, %eax
    rep stosl
    /* The first 4 GiB, mapped where they are with 2 MiB pages. */
    movl $(probe_pdpt + 3), probe_pml4
    movl $probe_pdpt, %edi
    movl $(probe_pd + 3), %eax
    movl $4, %ecx
2:  movl %eax, (%edi)
    addl $8, %edi
    addl $0x1000, %eax
    decl %ecx
    jnz 2b
    movl $probe_pd, %edi
    movl $0x83, %eax
    movl $2048, %ecx
3:  movl %eax, (%edi)
    addl $8, %edi
    addl $0x200000, %eax
    decl %ecx
    jnz 3b
    movl %cr4, %eax
    orl $0x620, %eax                /* PAE, OSFXSR, OSXMMEXCPT */
    movl %eax, %cr4
    movl $probe_pml4, %eax
    movl %eax, %cr3
    movl $0xc0000080, %ecx
    rdmsr
    orl $0x100, %eax                /* LME */
    wrmsr
    movl %cr0, %eax
    andl $0x9ffffffb, %eax          /* caches on, no x87 emulation */
    orl $0x80010023, %eax           /* PG, WP, NE, MP, PE */
    movl %eax, %cr0
    ljmpl $0x18, $start64

.code64
start64:
    movl $0x10, %eax
    movl %eax, %ds
    movl %eax, %es
    movl %eax, %ss
    xorl %eax, %eax
    movl %eax, %fs
    movl %eax, %gs
    leaq probe_stack_top(%rip), %rsp
    xorl %ebp, %ebp
    xorl %edi, %edi
    call recovery_probe_main
    movl %eax, %edi
    jmp probe_exit

/* void probe_exit(uint32_t status): leave the emulator through the debug
 * exit device, whose status is twice this one's plus one, so even a return
 * of zero cannot pass for a reset.  Never reached on a passing run: the
 * program serves until the host asks for the restart. */
.globl probe_exit
probe_exit:
    movl %edi, %eax
    outl %eax, $0xf4
1:  hlt
    jmp 1b

/* void probe_reset(void): the chipset's reset control, a full reset of the
 * machine. */
.globl probe_reset
probe_reset:
    movl $6, %eax
    movl $0xcf9, %edx
    outb %al, %dx
1:  hlt
    jmp 1b

.macro accessor name
.balign 16
.globl \name
\name:
.endm

/* uint8_t probe_read8(uintptr_t address); void probe_write8(uintptr_t, uint8_t) */
accessor probe_read8
    movzbl (%rdi), %eax
    ret
accessor probe_write8
    movl %esi, %eax
    movb %al, (%rdi)
    ret
/* uint8_t probe_in8(uint32_t port); void probe_out8(uint32_t port, uint8_t value) */
accessor probe_in8
    movl %edi, %edx
    xorl %eax, %eax
    inb %dx, %al
    ret
accessor probe_out8
    movl %edi, %edx
    movl %esi, %eax
    outb %al, %dx
    ret

accessor memset
    movq %rdi, %r8
    movl %esi, %eax
    movq %rdx, %rcx
    rep stosb
    movq %r8, %rax
    ret
accessor memcpy
    movq %rdi, %rax
    movq %rdx, %rcx
    rep movsb
    ret
accessor memmove
    movq %rdi, %rax
    movq %rdx, %rcx
    cmpq %rsi, %rdi
    jbe 1f
    leaq -1(%rdi, %rdx), %rdi
    leaq -1(%rsi, %rdx), %rsi
    std
    rep movsb
    cld
    ret
1:  rep movsb
    ret
accessor memcmp
    xorl %eax, %eax
1:  testq %rdx, %rdx
    jz 2f
    movzbl (%rdi), %eax
    movzbl (%rsi), %ecx
    incq %rdi
    incq %rsi
    decq %rdx
    subl %ecx, %eax
    jz 1b
2:  ret

.section .rodata
.balign 8
probe_gdt:
    .quad 0
    .quad 0x00cf9a000000ffff            /* 0x08: 32-bit code */
    .quad 0x00cf92000000ffff            /* 0x10: data */
    .quad 0x00af9a000000ffff            /* 0x18: 64-bit code */
probe_gdtptr:
    .word 31
    .long probe_gdt

.section .bss,"aw",@nobits
.balign 4096
probe_pml4: .skip 4096
probe_pdpt: .skip 4096
probe_pd: .skip 4 * 4096
.balign 16
probe_stack: .skip 65536
.globl probe_stack_top
probe_stack_top:
