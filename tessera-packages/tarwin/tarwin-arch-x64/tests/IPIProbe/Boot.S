/*
 * Bare-metal harness for Tarwin's x64 kernel IPIs (Tarwin section 18.3), run
 * on QEMU with two CPUs.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters the boot CPU through PVH in 32-bit protected mode; this file
 * establishes long mode with the first 128 MiB mapped at their physical
 * addresses and at the kernel's upper-half addresses and continues in
 * Probe.swift at its linked address.
 *
 * The second CPU is started with the package's INIT and startup commands,
 * but through this harness's own real-mode trampoline: the package's
 * trampoline turns supervisor shadow stacks on before its first jump into
 * the kernel, which the processors this probe runs on do not have.  How the
 * second CPU reaches long mode is not what the probe proves.  The serial
 * port and the debug exit device are the harness's reporting path, not
 * kernel functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ CPU_BLOCK, 512
.equ TRAMPOLINE, 0x8000            /* physical page the second CPU starts in */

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
    /* The machine's legacy interrupt controllers reset unmasked, with the
     * interval timer on vector 8.  Tarwin uses the local APIC only. */
    movb $0xff, %al
    outb %al, $0x21
    outb %al, $0xa1
    movl $(long_entry - PROBE_OFFSET), %esi
    jmp enter_long_mode

/* The second CPU, from the trampoline: flat 32-bit protected mode. */
.balign 16
ap32:
    movl $0x10, %eax
    movl %eax, %ds
    movl %eax, %es
    movl %eax, %ss
    movl $(ap_long_entry - PROBE_OFFSET), %esi

/* esi = physical address to continue at in long mode. */
enter_long_mode:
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
    andl $0x9ffffff3, %eax        /* no CD, no NW, no EM, no TS */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    movl %esi, long_target - PROBE_OFFSET
    ljmp *(long_target - PROBE_OFFSET)

.code64
.balign 16
long_entry:
    lea 1f(%rip), %rbx
    jmp long_mode_state
1:
    lea probe_stacks + STACK_BYTES(%rip), %rsp    /* the boot CPU's stack */
    xor %ebp, %ebp
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

.balign 16
ap_long_entry:
    lea 1f(%rip), %rbx
    jmp long_mode_state
1:
    lea probe_stacks + 2 * STACK_BYTES(%rip), %rsp
    xor %ebp, %ebp
    call probe_secondary_main
0:  hlt
    jmp 0b

/* Data segments, the vector state the exception path saves, and the linked
 * address: returns to its caller at the caller's upper-half address.  There
 * is no stack yet, so the return address is passed in rbx. */
long_mode_state:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    xor %ecx, %ecx
    mov $7, %eax                  /* XCR0: x87, SSE and AVX */
    xor %edx, %edx
    xsetbv
    lidt empty_idtr(%rip)         /* an exception before the kernel's IDT is a triple fault */
    movabs $PROBE_OFFSET, %rax
    add %rax, %rbx
    jmp *%rbx

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
/* rax = failure number: report "FAIL <two letters>" and stop. */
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

/* void probe_unexpected(vector, rip): an exception the probe has no use
 * for.  Reports "TRAP <vector> <rip>" in hexadecimal and stops. */
.balign 16
.globl probe_unexpected
probe_unexpected:
    endbr64
    cli
    lea trap_digits(%rip), %r8
    lea 5(%r8), %r9
    mov %rdi, %rax
    mov $4, %ecx
    call 5f
    lea 10(%r8), %r9
    mov %rsi, %rax
    mov $16, %ecx
    call 5f
    mov %r8, %rdi
    call probe_write
    mov $0x11, %eax
    jmp probe_exit
/* The low `ecx` hexadecimal digits of rax, most significant first, at r9. */
5:  lea hex_digits(%rip), %r10
6:  dec %ecx
    mov %rax, %rdx
    and $0xf, %edx
    mov (%r10,%rdx), %dl
    mov %dl, (%r9,%rcx)
    shr $4, %rax
    test %ecx, %ecx
    jnz 6b
    ret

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

/* uint64_t probe_install_trampoline(void): copy the trampoline to its
 * physical page and return that page's physical address. */
.balign 16
.globl probe_install_trampoline
probe_install_trampoline:
    endbr64
    lea probe_ap_trampoline(%rip), %rsi
    movabs $(PROBE_OFFSET + TRAMPOLINE), %rdi
    mov $(probe_ap_trampoline_end - probe_ap_trampoline), %ecx
    rep movsb
    mov $TRAMPOLINE, %eax
    ret

/* void probe_stop(void): this CPU runs nothing more. */
.balign 16
.globl probe_stop
probe_stop:
    endbr64
    cli
0:  hlt
    jmp 0b

/* Trigger one kernel-mode invalid-opcode trap. At the trapping instruction
 * the caller's return address is the word interrupted RSP names. */
.balign 16
.globl probe_trigger_invalid_opcode
probe_trigger_invalid_opcode:
    endbr64
    ud2
    ret

/* Native-probe recovery landing pad. The validated frame repair reaches it
 * through the exception return with the recovery argument in RDI and the
 * interrupted stack exactly restored; record the argument and return as the
 * original interrupted call would have. */
.balign 16
.globl probe_native_recovery
probe_native_recovery:
    endbr64
    mov %rdi, probe_native_state(%rip)
    movq $1, probe_native_state + 8(%rip)
    ret

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_vector_stubs_address, tarwin_x64_vector_stub_base
address_of probe_words_address, probe_words
address_of probe_idt_address, probe_idt
address_of probe_queue_address, probe_queue
address_of probe_calls_address, probe_calls
address_of probe_native_slots_address, probe_native_slots
address_of probe_native_recovery_address, probe_native_recovery
address_of probe_native_state_address, probe_native_state

/* uint64_t probe_cpu_block_address(cpu): the CPU's per-CPU section (192
 * bytes), then its GDT at 192, TSS at 256 and descriptor pointer at 384. */
.balign 16
.globl probe_cpu_block_address
probe_cpu_block_address:
    endbr64
    lea probe_cpu_blocks(%rip), %rax
    imul $CPU_BLOCK, %rdi, %rdi
    add %rdi, %rax
    ret

/* uint64_t probe_thread_stack_top(cpu), probe_exception_stack_top(cpu) */
.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    endbr64
    lea probe_stacks(%rip), %rax
    jmp 1f
.balign 16
.globl probe_exception_stack_top
probe_exception_stack_top:
    endbr64
    lea probe_exception_stacks(%rip), %rax
1:  inc %rdi
    shl $15, %rdi                 /* STACK_BYTES */
    add %rdi, %rax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-IPI\n"
hex_digits: .ascii "0123456789abcdef"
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

/* What the second CPU runs first, in real mode at TRAMPOLINE: protected
 * mode with a flat 32-bit code segment, then ap32 in the image. */
.code16
.balign 16
probe_ap_trampoline:
    cli
    cld
    mov %cs, %ax
    mov %ax, %ds
    mov $(ap_gdtr - probe_ap_trampoline), %si
    lgdtl (%si)
    mov %cr0, %eax
    or $1, %eax
    mov %eax, %cr0
    ljmpl $8, $(ap32 - PROBE_OFFSET)
.balign 8
ap_gdt:
    .quad 0
    .quad 0x00cf9b000000ffff      /* 0x08: flat 32-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
ap_gdtr:
    .word 23
    .long TRAMPOLINE + (ap_gdt - probe_ap_trampoline)
probe_ap_trampoline_end:
.code64

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP 0000 0000000000000000\n"
.balign 8
/* Where a CPU continues in long mode; each writes it just before its jump,
 * and the two never start at once. */
long_target:
    .long 0
    .word 8
/* The first 128 MiB with 2 MiB pages at virtual address zero and at
 * PROBE_OFFSET. */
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
.rept 64
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.section .bss,"aw",@nobits
.balign 4096
probe_stacks: .zero 2 * STACK_BYTES
probe_exception_stacks: .zero 2 * STACK_BYTES
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_cpu_blocks: .zero 2 * CPU_BLOCK
.balign 64
probe_queue: .zero 64
probe_calls: .zero 512
probe_words: .zero 16 * 8
.balign 8
probe_native_slots: .zero 16
probe_native_state: .zero 16
