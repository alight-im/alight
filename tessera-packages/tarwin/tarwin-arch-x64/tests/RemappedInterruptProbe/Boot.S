/* Bare-metal harness for Tarwin's x64 interrupt-remapped IOAPIC path.
 *
 * QEMU enters this image through PVH in 32-bit protected mode. The harness
 * establishes long mode, maps the first 4 GiB both at physical addresses and
 * at the kernel upper-half offset (so the IOAPIC and VT-d physical windows
 * have the device-memory kernel addresses the architecture primitives
 * require), and continues in Probe.swift. The serial port is both the
 * interrupt source under test and, after the test, the harness's reporting
 * path. One page-aligned BSS page is the probe's interrupt-remapping table;
 * its physical address is its upper-half address minus PROBE_OFFSET because
 * the first 4 GiB is mapped identically at that offset.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ CPU_BLOCK, 512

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
    /* Tarwin uses the local APIC and IOAPIC, never the legacy PIC pair. */
    movb $0xff, %al
    outb %al, $0x21
    outb %al, $0xa1
    movl $(long_entry - PROBE_OFFSET), %esi
    jmp enter_long_mode

.balign 16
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
    lea probe_stack + STACK_BYTES(%rip), %rsp
    xor %ebp, %ebp
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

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

/* void probe_unexpected(vector, rip): report an exception the probe has no
 * use for as "TRAP <vector> <rip>" in hexadecimal and stop. */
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
address_of probe_interrupt_table_address, probe_interrupt_table
address_of probe_invalidation_queue_address, probe_invalidation_queue

/* The CPU per-CPU section (192 bytes), then its GDT at 192, TSS at 256 and
 * descriptor pointer at 384. */
.balign 16
.globl probe_cpu_block_address
probe_cpu_block_address:
    endbr64
    lea probe_cpu_block(%rip), %rax
    ret

.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    endbr64
    lea probe_stack + STACK_BYTES(%rip), %rax
    ret

.balign 16
.globl probe_exception_stack_top
probe_exception_stack_top:
    endbr64
    lea probe_exception_stack + STACK_BYTES(%rip), %rax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-REMAPPED-INTERRUPT\n"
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

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP 0000 0000000000000000\n"
.balign 8
long_target:
    .long 0
    .word 8

/* The first 4 GiB with 2 MiB pages at virtual address zero and at
 * PROBE_OFFSET. The last gigabyte includes the architectural IOAPIC window
 * at physical 0xfec00000. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
.balign 4096
boot_l3:
    .quad boot_l2_0 - PROBE_OFFSET + 3
    .quad boot_l2_1 - PROBE_OFFSET + 3
    .quad boot_l2_2 - PROBE_OFFSET + 3
    .quad boot_l2_3 - PROBE_OFFSET + 3
    .zero 4096 - 4 * 8

.macro map_2mib_pages table, first
.balign 4096
\table:
.set frame, \first
.rept 512
    /* MMIO frames at the top of the map are uncacheable device memory. */
    .if frame >= 0xfe000000
    .quad frame + 0x9b
    .else
    .quad frame + 0x83
    .endif
    .set frame, frame + 0x200000
.endr
.endm
map_2mib_pages boot_l2_0, 0
map_2mib_pages boot_l2_1, 0x40000000
map_2mib_pages boot_l2_2, 0x80000000
map_2mib_pages boot_l2_3, 0xc0000000

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .zero STACK_BYTES
probe_exception_stack: .zero STACK_BYTES
.balign 4096
probe_idt: .zero 4096
.balign 4096
probe_interrupt_table: .zero 4096
.balign 4096
probe_invalidation_queue: .zero 4096
.balign 64
probe_cpu_block: .zero CPU_BLOCK
probe_words: .zero 16 * 8
