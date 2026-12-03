/*
 * Bare-metal harness for the security execution probe on x64.
 *
 * QEMU enters through PVH; this file reaches long mode over a boot identity
 * map and gives Probe.swift the instructions it cannot write itself:
 * switching to the probe's own tables with the section 25.2 protections
 * on, the accesses an attacker would make, and recovery from the exception
 * each one must raise.  The serial port and the debug exit device are the
 * harness's reporting path, not kernel functionality.
 */
.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

/* probe_state fields */
.set RECOVER, 0
.set SAVED_SP, 8
.set CAUSE, 16
.set ADDRESS, 24
.set VALUE, 32
.set GADGET, 40
.set GUARD, 48

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $boot_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x620, %eax              /* PAE, OSFXSR and OSXMMEXCPT */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010003, %eax         /* PE, MP, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    lea probe_stack_top(%rip), %rsp
    xor %ebp, %ebp

    /* Every vector reaches probe_trap with its number and an error code. */
    lea stubs(%rip), %rsi
    lea idt(%rip), %rdi
    mov $32, %ecx
1:  mov %rsi, %rax
    movw %ax, (%rdi)
    movw $8, 2(%rdi)
    movw $0x8e00, 4(%rdi)         /* present 64-bit interrupt gate */
    shr $16, %rax
    movw %ax, 6(%rdi)
    shr $16, %rax
    movl %eax, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rsi
    add $16, %rdi
    dec %ecx
    jnz 1b
    lidt idtr

    call probe_main
    test %rax, %rax
    jnz fail
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp leave
fail:
    lea fail_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
leave:
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
.globl probe_write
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

/* uint64_t probe_symbol(index): an address of the image layout. */
.globl probe_symbol
probe_symbol:
    lea symbols(%rip), %rax
    mov (%rax,%rdi,8), %rax
    ret

/* uint64_t probe_feature(index): 0 supervisor-mode execution prevention,
 * 1 supervisor-mode access prevention, 2 shadow stacks, 3 indirect branch
 * tracking, 4 supervisor protection keys. */
.globl probe_feature
probe_feature:
    push %rbx
    mov %rdi, %r8
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    xor %eax, %eax
    cmp $0, %r8
    jne 1f
    bt $7, %ebx
    jmp 4f
1:  cmp $1, %r8
    jne 2f
    bt $20, %ebx
    jmp 4f
2:  cmp $2, %r8
    jne 3f
    bt $7, %ecx
    jmp 4f
3:  cmp $3, %r8
    jne 5f
    bt $20, %edx
    jmp 4f
5:  bt $31, %ecx
4:  setc %al
    pop %rbx
    ret

/* void probe_enable_protections(root): the probe's tables, with the kernel
 * unable to execute or touch user pages and unable to write read-only ones
 * (CR0.WP is already set), and with supervisor protection keys where the CPU
 * has them. */
.globl probe_enable_protections
probe_enable_protections:
    mov %rdi, %cr3
    mov %cr4, %rax
    or $0x300000, %rax            /* SMEP and SMAP */
    mov %rax, %cr4
    push %rbx
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    pop %rbx
    bt $31, %ecx
    jnc 1f
    mov %cr4, %rax
    or $0x1000000, %rax           /* PKS: the key in a supervisor leaf counts */
    mov %rax, %cr4
1:  clac
    ret

/* void probe_flush_translation(void) */
.globl probe_flush_translation
probe_flush_translation:
    mov %cr3, %rax
    mov %rax, %cr3
    ret

/* uint64_t probe_mask_interrupts(void); void probe_restore_interrupts(state) */
.globl probe_mask_interrupts
probe_mask_interrupts:
    pushfq
    pop %rax
    cli
    ret
.globl probe_restore_interrupts
probe_restore_interrupts:
    bt $9, %rdi
    jnc 1f
    sti
1:  ret

/* uint64_t probe_open_user_access(void): set AC, return the prior flags.
 * void probe_close_user_access(state): restore AC. */
.globl probe_open_user_access
probe_open_user_access:
    pushfq
    pop %rax
    stac
    ret
.globl probe_close_user_access
probe_close_user_access:
    bt $18, %rdi
    jc 1f
    clac
1:  ret

/* Trap record accessors. */
.macro field name, offset
.globl \name
\name:
    mov probe_state+\offset(%rip), %rax
    ret
.endm
field probe_trap_cause, CAUSE
field probe_trap_address, ADDRESS
field probe_value, VALUE
field probe_gadget_ran, GADGET
field probe_guard_failed, GUARD

.globl probe_reset
probe_reset:
    movq $0, probe_state+CAUSE(%rip)
    movq $0, probe_state+ADDRESS(%rip)
    movq $0, probe_state+VALUE(%rip)
    movq $0, probe_state+GADGET(%rip)
    movq $0, probe_state+GUARD(%rip)
    ret

/* uint64_t probe_try(routine, a, b): run one routine below.  Returns 0 when
 * it completed and 1 when it raised an exception, whose vector, error code
 * and fault address are then in the trap record. */
.globl probe_try
probe_try:
    push %rbp
    push %rbx
    push %r12
    push %r13
    push %r14
    push %r15
    mov %rsp, probe_state+SAVED_SP(%rip)
    lea 9f(%rip), %rax
    mov %rax, probe_state+RECOVER(%rip)
    lea routines(%rip), %rax
    mov (%rax,%rdi,8), %rax
    mov %rsi, %rdi
    mov %rdx, %rsi
    call *%rax
    movq $0, probe_state+RECOVER(%rip)
    xor %eax, %eax
    jmp 8f
9:  mov $1, %eax
8:  pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbx
    pop %rbp
    ret

/* 0: load(address) */
routine_load:
    mov (%rdi), %rax
    mov %rax, probe_state+VALUE(%rip)
    ret

/* 1: store(address, value) */
routine_store:
    mov %rsi, (%rdi)
    ret

/* 2: call(address) */
routine_call:
    call *%rdi
    ret

/* 5: a function that returns to its caller. */
routine_return:
    movq $0x600d, probe_state+VALUE(%rip)
    ret

/* 6: an indirect call to a function's entry. */
routine_indirect_call:
    lea routine_landing(%rip), %rax
    call *%rax
    ret

routine_landing:
    endbr64
    movq $0x600d, probe_state+VALUE(%rip)
    ret

/* 8: frame(count): a stack-protected frame that writes `count` bytes into
 * its 64-byte buffer. */
routine_frame:
    call probe_protected_frame
    ret

/* The stack protector's failure entry (the panic package's in the kernel):
 * record that a frame found its guard changed and abandon the frame, whose
 * return address is not to be trusted. */
.globl tarwin_stack_check_failed
tarwin_stack_check_failed:
    mov probe_state+RECOVER(%rip), %rax
    test %rax, %rax
    jz unexpected
    movq $0, probe_state+RECOVER(%rip)
    movq $1, probe_state+GUARD(%rip)
    mov probe_state+SAVED_SP(%rip), %rsp
    jmp *%rax

/* uint64_t probe_entropy(void): one draw from the CPU's random number
 * generator; 0 when it has none or the draw failed. */
.globl probe_entropy
probe_entropy:
    push %rbx
    mov $1, %eax
    cpuid
    xor %eax, %eax
    bt $30, %ecx
    jnc 1f
    rdrand %rax
    jc 1f
    xor %eax, %eax
1:  pop %rbx
    ret

/* 3, 4 and 7 need shadow stacks, indirect branch tracking and pointer
 * signing; Probe.swift never selects them on this ISA. */
routine_absent:
    ud2

/* The kernel upcalls of the architecture package's entry assembly, which
 * the probe never takes. */
.globl probe_unreached
probe_unreached:
    ud2

/* Each vector's stub: an error code of zero where the CPU pushes none, then
 * the vector number. */
.balign 16
stubs:
    .set vector, 0
    .rept 32
    .balign 16
    .if (vector == 8) || ((vector >= 10) && (vector <= 14)) || (vector == 17) || (vector == 21) || (vector == 29) || (vector == 30)
    .else
    push $0
    .endif
    push $vector
    jmp probe_trap
    .set vector, vector + 1
    .endr

/* An exception is expected only inside probe_try.  Interrupts are never
 * enabled and the probe stays in ring 0, so recovery unwinds to the saved
 * stack without returning through the interrupted frame. */
probe_trap:
    cmpq $0, probe_state+RECOVER(%rip)
    je unexpected
    mov (%rsp), %rax              /* vector */
    mov 8(%rsp), %rcx             /* error code */
    shl $8, %rcx
    or %rcx, %rax
    mov %rax, probe_state+CAUSE(%rip)
    mov %cr2, %rax
    mov %rax, probe_state+ADDRESS(%rip)
    mov probe_state+RECOVER(%rip), %rax
    movq $0, probe_state+RECOVER(%rip)
    mov probe_state+SAVED_SP(%rip), %rsp
    clac                          /* a fault inside the window closes it */
    cld
    jmp *%rax
unexpected:
    lea trap_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax
    jmp leave

.section .rodata,"a",@progbits
pass_message: .asciz "SECURITY-EXECUTION-PROBE x64\n"
fail_message: .asciz "FAIL security execution probe\n"
trap_message: .asciz "FAIL unexpected exception\n"
.balign 8
routines:
    .quad routine_load, routine_store, routine_call, routine_absent
    .quad routine_absent, routine_return, routine_indirect_call, routine_absent
    .quad routine_frame
symbols:
    .quad probe_text_start, probe_text_end, probe_rodata_end, probe_data_end
    .quad probe_tables_start, probe_tables_end, probe_alias_table
    .quad probe_user_data, probe_user_code, probe_spare, probe_image_end
    .quad routine_absent, routine_landing, probe_scratch, probe_image_end
    .quad probe_protected, probe_keyed, probe_port_state
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
gdtr:
    .word 23
    .long gdt
idtr:
    .word 32 * 16 - 1
    .quad idt

.section .data,"aw",@progbits
.balign 4096
boot_l4:
    .quad boot_l3 + 3
    .zero 4096 - 8
.balign 4096
boot_l3:
    .quad boot_l2 + 3
    .zero 4096 - 8
.balign 4096
boot_l2:
    /* Identity-map the first 64 MiB with 2 MiB supervisor pages. */
    .set page, 0
    .rept 32
    .quad page + 0x83
    .set page, page + 0x200000
    .endr
    .zero 4096 - 32 * 8

.section .bss,"aw",@nobits
.balign 16
idt: .zero 32 * 16
probe_state: .zero 56
.balign 16
probe_scratch: .zero 32
.balign 16
    .zero 262144
probe_stack_top:
