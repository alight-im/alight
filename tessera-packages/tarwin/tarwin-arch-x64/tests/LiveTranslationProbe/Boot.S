/*
 * Bare-metal harness for Tarwin's x64 translation code, run on a hardware
 * page-table walker (QEMU's).
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * what Tarwin section 6.6 hands the kernel: long mode, paging on with an
 * identity map, interrupts disabled.  Probe.swift then builds the kernel
 * root, the direct map and the transition root with the package's own Swift
 * code while running at physical addresses, enters the kernel's tables
 * through tarwin_x64_enter_translation and continues at its linked
 * upper-half address.  Everything before that point is position independent
 * or names its physical address as `symbol - PROBE_OFFSET`.  The serial port
 * and the debug exit device are the harness's reporting path, not kernel
 * functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000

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
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x20, %eax               /* PAE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x100, %eax              /* LME; the kernel's entry sets NXE */
    wrmsr
    movl %cr0, %eax
    orl $0x80010001, %eax         /* PE, WP and PG */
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
    lea probe_boot_stack_top(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)         /* any exception before the switch is a triple fault */
    call probe_boot               /* returns only to report a failure */
    jmp probe_fail_code

/* void probe_high_entry(argument): where tarwin_x64_enter_translation
 * continues, at its upper-half address and on the upper-half stack. */
.balign 16
.globl probe_high_entry
probe_high_entry:
    endbr64
    mov %rdi, %r12
    /* The descriptor tables at their linked, upper-half addresses. */
    lea probe_vector_stubs(%rip), %rax
    lea probe_idt(%rip), %rdx
    mov $32, %ecx
1:  mov %ax, (%rdx)
    movw $8, 2(%rdx)
    movw $0x8e00, 4(%rdx)         /* present interrupt gate, no IST */
    mov %rax, %r8
    shr $16, %r8
    mov %r8w, 6(%rdx)
    shr $16, %r8
    mov %r8d, 8(%rdx)
    movl $0, 12(%rdx)
    add $16, %rax
    add $16, %rdx
    dec %ecx
    jnz 1b
    lea probe_gdt(%rip), %rax
    mov %rax, high_gdtr + 2(%rip)
    lgdt high_gdtr(%rip)
    lea probe_idt(%rip), %rax
    mov %rax, high_idtr + 2(%rip)
    lidt high_idtr(%rip)
    mov %r12, %rdi
    call probe_high
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* void probe_fail(void): the symbol the link gives every kernel upcall the
 * probe never makes. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    mov $0xff, %eax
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

/* Addresses of the image's parts as the CPU sees them now: physical before
 * the switch, upper-half after. */
.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_text_start_address, probe_text_start
address_of probe_rodata_start_address, probe_rodata_start
address_of probe_data_start_address, probe_data_start
address_of probe_image_end_address, probe_image_end
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_high_entry_address, probe_high_entry
address_of probe_trampoline_address, tarwin_x64_enter_translation

/* uint64_t probe_features(void): bit 0 is 1 GiB pages
 * (CPUID.80000001H:EDX bit 26), bit 1 PCIDs (CPUID.01H:ECX bit 17), bit 2
 * INVPCID (CPUID.(07H,0):EBX bit 10); bits 8-15 are the physical address
 * width (CPUID.80000008H:EAX bits 7:0). */
.balign 16
.globl probe_features
probe_features:
    endbr64
    push %rbx
    mov $0x80000001, %eax
    cpuid
    shr $26, %edx
    and $1, %edx
    mov %edx, %esi
    mov $1, %eax
    cpuid
    shr $16, %ecx
    and $2, %ecx
    or %ecx, %esi
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    shr $8, %ebx
    and $4, %ebx
    or %ebx, %esi
    mov $0x80000008, %eax
    cpuid
    movzbl %al, %eax
    shl $8, %eax
    or %esi, %eax
    pop %rbx
    ret

/* void probe_note_pcids(void): say on COM1 that the PCID switches run. */
.balign 16
.globl probe_note_pcids
probe_note_pcids:
    endbr64
    lea pcid_message(%rip), %rdi
    jmp probe_write

/* Accesses that may fault.  Each returns 1 when the access completed and 0
 * when it raised an exception; the handler resumes at the recovery address
 * the access left in probe_recover. */
/* uint64_t probe_try_read(address, uint64_t *out) */
.balign 16
.globl probe_try_read
probe_try_read:
    endbr64
    lea 9f(%rip), %rax
    mov %rax, probe_recover(%rip)
    mov (%rdi), %rax
    mov %rax, (%rsi)
    movq $0, probe_recover(%rip)
    mov $1, %eax
    ret
9:  xor %eax, %eax
    ret

/* uint64_t probe_try_write(address, value) */
.balign 16
.globl probe_try_write
probe_try_write:
    endbr64
    lea 9f(%rip), %rax
    mov %rax, probe_recover(%rip)
    mov %rsi, (%rdi)
    movq $0, probe_recover(%rip)
    mov $1, %eax
    ret
9:  xor %eax, %eax
    ret

/* uint64_t probe_try_call(address): call the code at `address`.  A fault on
 * the first instruction there leaves the call's return address pushed, so
 * the recovery path restores the stack pointer it saved. */
.balign 16
.globl probe_try_call
probe_try_call:
    endbr64
    push %rbx
    mov %rsp, %rbx
    lea 9f(%rip), %rax
    mov %rax, probe_recover(%rip)
    call *%rdi
    movq $0, probe_recover(%rip)
    mov $1, %eax
    pop %rbx
    ret
9:  mov %rbx, %rsp
    xor %eax, %eax
    pop %rbx
    ret

/* uint64_t probe_last_fault(void): vector << 32 | error code of the last
 * recovered exception. */
.balign 16
.globl probe_last_fault
probe_last_fault:
    endbr64
    mov probe_fault(%rip), %rax
    ret

/* One stub per vector, 16 bytes apart.  Vectors 8, 10-14, 17 and 21 push an
 * error code; the others get a zero so the frame is the same. */
.balign 16
probe_vector_stubs:
.set vector, 0
.rept 32
    .balign 16
    endbr64
    .if vector != 8 && (vector < 10 || vector > 14) && vector != 17 && vector != 21
    push $0
    .endif
    push $vector
    jmp probe_exception
    .set vector, vector + 1
.endr

/* An exception is expected only while a recovery address is armed.  The
 * handler runs on the interrupted stack and uses rax, which every accessor
 * above overwrites on its recovery path. */
.balign 16
probe_exception:
    mov probe_recover(%rip), %rax
    test %rax, %rax
    jz probe_unexpected
    movq $0, probe_recover(%rip)
    mov %rax, 16(%rsp)            /* RIP of the interrupted frame */
    mov (%rsp), %rax              /* vector */
    shl $32, %rax
    or 8(%rsp), %rax              /* error code */
    mov %rax, probe_fault(%rip)
    add $16, %rsp
    iretq

probe_unexpected:
    lea trap_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax
    jmp probe_exit

.section .rodata,"a",@progbits
pass_message: .asciz "X64-LIVE-TRANSLATION\n"
pcid_message: .asciz "X64-PCID-SWITCHES\n"
trap_message: .asciz "FAIL unexpected exception\n"
.balign 8
boot_gdt:
probe_gdt:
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
probe_recover: .quad 0
probe_fault: .quad 0
fail_digits: .asciz "FAIL aa\n"
.balign 8
high_gdtr:
    .word 23
    .quad 0
.balign 8
high_idtr:
    .word 32 * 16 - 1
    .quad 0
/* The boot loader's identity map: the first 128 MiB with 2 MiB supervisor
 * pages, which covers the image and the frames the probe builds tables in. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 4096 - 8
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
probe_idt: .zero 4096
.balign 4096
probe_boot_stack_bottom: .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
