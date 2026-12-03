/*
 * Bare-metal harness for Tarwin's panic, lockup and watchdog code on QEMU's
 * q35 machine: four CPUs, their local APICs (timer, stop interrupt and NMI)
 * and the chipset's TCO watchdog.  The probe is the machine's firmware, so
 * nothing runs before it after a reset: the processor starts in the reset
 * page at the top of the ROM, which copies the probe to RAM at 1 MiB.
 * Everything the subsystem decides is in Probe.swift, Machine.swift and the
 * packages they link; this file is the CPU entry, the interrupt frame, the
 * port and register accessors and the debug exit, which is the harness's
 * way out and not kernel functionality.
 */

.set ROM_BASE, 0xffe00000
.set IMAGE_BASE, 0x100000
.set RESET_BASE, 0xfffff000
.set TRAMPOLINE, 0x8000
.set LAPIC, 0xfee00000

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
    movl $probe_image_words, %ecx   /* only what the image holds: under
                                     * instruction counting a copy is time */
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

/* Protected-mode entry of every CPU: the first from the reset page, the
 * others from the trampoline.  No stack is used before long mode. */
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
    movl $0x1b, %ecx                /* IA32_APIC_BASE: bit 8, the boot CPU */
    rdmsr
    testl $0x100, %eax
    jz 4f
    /* The first CPU clears the image's zero-initialized data, which holds
     * every stack, the page tables and the interrupt table. */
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
    /* Where the other CPUs will start. */
    movl $trampoline_start, %esi
    movl $TRAMPOLINE, %edi
    movl $(trampoline_end - trampoline_start), %ecx
    rep movsb
4:  movl %cr4, %eax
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
    movl $1, %eax
    cpuid
    shrl $24, %ebx                  /* the local APIC's identifier */
    cmpl $4, %ebx
    jae probe_park
    leaq probe_stacks(%rip), %rsp
    leal 1(%rbx), %eax
    shlq $16, %rax
    addq %rax, %rsp
    xorl %ebp, %ebp
    testl %ebx, %ebx
    jnz 1f
    call probe_fill_vectors
    lidt probe_idtptr(%rip)
    call probe_primary
    jmp probe_park
1:  lidt probe_idtptr(%rip)
    movl %ebx, %edi
    call probe_secondary

/* void probe_park(void): this CPU is done for good. */
.globl probe_park
probe_park:
    cli
1:  hlt
    jmp 1b

/* What a CPU started by a startup interrupt runs, in real mode, copied to
 * TRAMPOLINE. */
trampoline_start:
.code16
    cli
    xorw %ax, %ax
    movw %ax, %ds
    lgdtl (TRAMPOLINE + trampoline_gdtptr - trampoline_start)
    movl %cr0, %eax
    orl $1, %eax
    movl %eax, %cr0
    ljmpl $0x08, $_start32
trampoline_gdtptr:
    .word 31
    .long probe_gdt
trampoline_end:
.code64

/* Every vector reports and ends the run, then the three in use. */
probe_fill_vectors:
    xorl %edi, %edi
    leaq probe_unexpected_stubs(%rip), %rsi
1:  call probe_set_vector
    cmpl $32, %edi
    jae 2f
    addq $(probe_unexpected_stub_end - probe_unexpected_stubs) / 33, %rsi
2:  incl %edi
    cmpl $256, %edi
    jne 1b
    movl $2, %edi
    leaq probe_vector_nmi(%rip), %rsi
    call probe_set_vector
    movl $0x40, %edi
    leaq probe_vector_timer(%rip), %rsi
    call probe_set_vector
    movl $0x41, %edi
    leaq probe_vector_stop(%rip), %rsi
    call probe_set_vector
    movl $0xff, %edi
    leaq probe_vector_spurious(%rip), %rsi
    jmp probe_set_vector

/* (vector in edi, handler in rsi): an interrupt gate, taken on the stack
 * the CPU is on.  Preserves both. */
probe_set_vector:
    leaq probe_idt(%rip), %rax
    movl %edi, %ecx
    shlq $4, %rcx
    addq %rcx, %rax
    movq %rsi, %rdx
    movw %dx, (%rax)
    movw $0x18, 2(%rax)
    movb $0, 4(%rax)
    movb $0x8e, 5(%rax)
    shrq $16, %rdx
    movw %dx, 6(%rax)
    shrq $16, %rdx
    movl %edx, 8(%rax)
    movl $0, 12(%rax)
    ret

/* The interrupt frame, from its lowest address: RAX, RBX, RCX, RDX, RSI,
 * RDI, RBP, R8-R15, then what the processor pushed (RIP, CS, RFLAGS, RSP,
 * SS) of the interrupted context.  Below it a frame record (the interrupted
 * frame pointer and program counter, so a backtrace from the handler
 * continues into what was interrupted) and the vector state, which compiled
 * Swift uses for copies. */
.macro vector name, kind
.balign 16
\name:
    pushq %r15
    pushq %r14
    pushq %r13
    pushq %r12
    pushq %r11
    pushq %r10
    pushq %r9
    pushq %r8
    pushq %rbp
    pushq %rdi
    pushq %rsi
    pushq %rdx
    pushq %rcx
    pushq %rbx
    pushq %rax
    pushq 120(%rsp)
    pushq %rbp
    movq %rsp, %rbp
    subq $512, %rsp
    fxsave64 (%rsp)
    cld
    leaq 16(%rbp), %rdi
    movl $\kind, %esi
    call probe_interrupt
    fxrstor64 (%rsp)
    leaq 16(%rbp), %rsp
    popq %rax
    popq %rbx
    popq %rcx
    popq %rdx
    popq %rsi
    popq %rdi
    popq %rbp
    popq %r8
    popq %r9
    popq %r10
    popq %r11
    popq %r12
    popq %r13
    popq %r14
    popq %r15
    iretq
.endm

vector probe_vector_timer, 0
vector probe_vector_stop, 1
vector probe_vector_nmi, 2

probe_vector_spurious:
    iretq

/* One stub per exception, so the report names it; one more for the rest. */
.balign 16
probe_unexpected_stubs:
.set number, 0
.rept 33
.balign 16
    movl $number, %edi
    jmp probe_unexpected
.set number, number + 1
.endr
.balign 16
probe_unexpected_stub_end:

/* "X", the vector, the faulting address register and the three words the
 * processor pushed last (an error code where the exception has one, then
 * the program counter), in hexadecimal; then the run ends. */
probe_unexpected:
    movb $'X', %al
    outb %al, $0xe9
    movq %rdi, %rbx
    call probe_hex
    movq %cr2, %rbx
    call probe_hex
    movq (%rsp), %rbx
    call probe_hex
    movq 8(%rsp), %rbx
    call probe_hex
    movq 16(%rsp), %rbx
    call probe_hex
    movb $'\n', %al
    outb %al, $0xe9
    movl $2, %edi
    jmp probe_exit
probe_hex:
    movb $' ', %al
    outb %al, $0xe9
    movl $16, %ecx
1:  rolq $4, %rbx
    movl %ebx, %eax
    andl $15, %eax
    cmpb $10, %al
    jb 2f
    addb $'a' - '0' - 10, %al
2:  addb $'0', %al
    outb %al, $0xe9
    decl %ecx
    jnz 1b
    ret

/* void probe_stall(void): a CPU that stops taking interrupts: it clears the
 * interrupt flag, which only an NMI gets past.  It marks RBX so the panic
 * record can be tied to this CPU, and never returns. */
.balign 16
.globl probe_stall
probe_stall:
    pushq %rbp
    movq %rsp, %rbp
    movabsq $0x544152574e490002, %rbx
    cli
1:  jmp 1b
.globl probe_stall_end
probe_stall_end:

/* void probe_hang(void): a CPU that neither schedules nor takes any
 * interrupt.  Never returns.  Its timer is masked and it waits rather than
 * spins: under instruction counting a spinning CPU is handed the whole of
 * the time to the machine's next timer deadline, so the clock would leap
 * for the CPUs still running. */
.balign 16
.globl probe_hang
probe_hang:
    cli
    movl $(LAPIC + 0x320), %eax
    movl $0x10000, (%rax)
1:  hlt
    jmp 1b

.macro accessor name
.balign 16
.globl \name
\name:
.endm

accessor probe_stall_start_address
    leaq probe_stall(%rip), %rax
    ret
accessor probe_stall_end_address
    leaq probe_stall_end(%rip), %rax
    ret
accessor probe_stacks_address
    leaq probe_stacks(%rip), %rax
    ret
accessor probe_stack_pointer
    movq %rsp, %rax
    ret
/* void probe_snapshot(uint64_t frame[20]): the calling context in the
 * interrupt frame's layout: the registers as they are on entry (RDI is the
 * frame), the return address as the program counter, and the stack pointer
 * the caller has once this returns. */
accessor probe_snapshot
    movq %rax, (%rdi)
    movq %rbx, 8(%rdi)
    movq %rcx, 16(%rdi)
    movq %rdx, 24(%rdi)
    movq %rsi, 32(%rdi)
    movq %rdi, 40(%rdi)
    movq %rbp, 48(%rdi)
    movq %r8, 56(%rdi)
    movq %r9, 64(%rdi)
    movq %r10, 72(%rdi)
    movq %r11, 80(%rdi)
    movq %r12, 88(%rdi)
    movq %r13, 96(%rdi)
    movq %r14, 104(%rdi)
    movq %r15, 112(%rdi)
    movq (%rsp), %rax
    movq %rax, 120(%rdi)
    movq $0x18, 128(%rdi)
    pushfq
    popq %rax
    movq %rax, 136(%rdi)
    leaq 8(%rsp), %rax
    movq %rax, 144(%rdi)
    movq $0x10, 152(%rdi)
    ret
accessor probe_read32
    movl (%rdi), %eax
    ret
accessor probe_write32
    movl %esi, (%rdi)
    ret
accessor probe_in8
    movl %edi, %edx
    xorl %eax, %eax
    inb %dx, %al
    ret
accessor probe_in16
    movl %edi, %edx
    xorl %eax, %eax
    inw %dx, %ax
    ret
accessor probe_in32
    movl %edi, %edx
    inl %dx, %eax
    ret
accessor probe_out8
    movl %edi, %edx
    movl %esi, %eax
    outb %al, %dx
    ret
accessor probe_out16
    movl %edi, %edx
    movl %esi, %eax
    outw %ax, %dx
    ret
accessor probe_out32
    movl %edi, %edx
    movl %esi, %eax
    outl %eax, %dx
    ret
accessor probe_counter
    lfence
    rdtsc
    shlq $32, %rdx
    orq %rdx, %rax
    ret
accessor probe_mask_all
    cli
    ret
accessor probe_unmask
    sti
    ret
accessor probe_relax
    pause
    ret
accessor probe_wait
    hlt
    ret
accessor probe_putc
    movl %edi, %eax
    outb %al, $0xe9
    ret
accessor probe_exit                     /* (status) */
    movl %edi, %eax
    outl %eax, $0xf4
    jmp probe_park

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
.globl probe_gdt
probe_gdt:
    .quad 0
    .quad 0x00cf9a000000ffff            /* 0x08: 32-bit code */
    .quad 0x00cf92000000ffff            /* 0x10: data */
    .quad 0x00af9a000000ffff            /* 0x18: 64-bit code */
probe_gdtptr:
    .word 31
    .long probe_gdt
.balign 8
probe_idtptr:
    .word 4095
    .quad probe_idt

.section .bss,"aw",@nobits
.balign 4096
probe_pml4: .skip 4096
probe_pdpt: .skip 4096
probe_pd: .skip 4 * 4096
probe_idt: .skip 4096
.globl probe_stacks
probe_stacks: .skip 4 * 65536
