/* Bare-metal execution probe for the x64 kernel-debug register primitives.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * establishes long mode and one flat kernel GDT/IDT, then uses the production
 * indexed debug-register accessors in Entry.S. Real hardware raises the two
 * architectural debug events used by a kernel-debug session: an execution
 * breakpoint and a write watchpoint. The handler records DR6/DR7 evidence and
 * disables only the slot that fired, proving the events are distinct.
 */

.macro ROUNDTRIP_DEBUG_SLOT idx, value
    mov $\idx, %rdi
    mov $\value, %rsi
    call tarwin_x64_write_debug_address
    mov $\idx, %rdi
    call tarwin_x64_read_debug_address
    movabs $\value, %rdx
    cmp %rdx, %rax
    jne fail
.endm

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $host_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x20, %eax               /* PAE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010001, %eax         /* PE, MP, PG and NE */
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
    lea harness_stack_top(%rip), %rsp
    xor %ebp, %ebp

    /* Every vector first fails closed as unexpected; vector 1 then receives
       the probe's debug-exception handler. */
    lea idt(%rip), %rdi
    lea unexpected_trap(%rip), %rsi
    xor %ecx, %ecx
1:
    push %rcx
    push %rdi
    call write_idt_entry
    pop %rdi
    pop %rcx
    add $16, %rdi
    inc %rcx
    cmp $256, %rcx
    jne 1b

    lea idt+16(%rip), %rdi
    lea debug_exception_handler(%rip), %rsi
    call write_idt_entry
    lea idt+48(%rip), %rdi
    lea break_instruction_handler(%rip), %rsi
    call write_idt_entry
    lea idtr(%rip), %rax
    lidt (%rax)

    /* The indexed accessors round-trip all four architectural address slots. */
    ROUNDTRIP_DEBUG_SLOT 0, 0x1000
    ROUNDTRIP_DEBUG_SLOT 1, 0x2000
    ROUNDTRIP_DEBUG_SLOT 2, 0x3000
    ROUNDTRIP_DEBUG_SLOT 3, 0x4000

    /* An out-of-range write is a no-op and an out-of-range read is zero. */
    xor %edi, %edi
    mov $0x12345000, %esi
    call tarwin_x64_write_debug_address
    mov $4, %rdi
    mov $0x77777000, %esi
    call tarwin_x64_write_debug_address
    xor %edi, %edi
    call tarwin_x64_read_debug_address
    cmp $0x12345000, %rax
    jne fail
    mov $4, %rdi
    call tarwin_x64_read_debug_address
    test %rax, %rax
    jnz fail

    /* Clear the slots and status/control registers through the production
       accessors before installing the two live debug events. */
    xor %edi, %edi
    xor %esi, %esi
    call tarwin_x64_write_debug_address
    mov $1, %rdi
    xor %esi, %esi
    call tarwin_x64_write_debug_address
    mov $2, %rdi
    xor %esi, %esi
    call tarwin_x64_write_debug_address
    mov $3, %rdi
    xor %esi, %esi
    call tarwin_x64_write_debug_address
    xor %edi, %edi
    call tarwin_x64_write_dr6
    xor %edi, %edi
    call tarwin_x64_write_dr7
    call tarwin_x64_read_dr6
    test $0xf, %rax
    jnz fail

    /* DR0: execute at debug_breakpoint_target. DR1: writes to the aligned
       eight-byte watch_slot. DR7 bits 0 and 2 locally enable them; DR1's
       RW=01 (write) and LEN=10 (eight bytes) occupy bits 20 and 23. */
    lea debug_breakpoint_target(%rip), %rsi
    xor %edi, %edi
    call tarwin_x64_write_debug_address
    lea watch_slot(%rip), %rsi
    mov $1, %rdi
    call tarwin_x64_write_debug_address
    movabs $0x900005, %rdi
    call tarwin_x64_write_dr7
    call tarwin_x64_read_dr7
    and $0x900005, %rax
    cmp $0x900005, %rax
    jne fail

    call debug_breakpoint_target
    cmpq $1, target_executed(%rip)
    jne fail
    cmpq $1, execution_events(%rip)
    jne fail

    movabs $0x1122334455667788, %rax
    mov %rax, watch_slot(%rip)
    cmpq $1, write_events(%rip)
    jne fail

    mov execution_dr6(%rip), %rax
    and $3, %rax
    cmp $1, %rax
    jne fail
    mov write_dr6(%rip), %rax
    and $3, %rax
    cmp $2, %rax
    jne fail
    cmpq $0, unexpected_events(%rip)
    jne fail
    movabs $0xfeedfacefeedface, %rax
    cmp %rax, watch_slot+8(%rip)
    jne fail

    /* A placed break trap names the continuation after INT3. */
    int3
after_int3:
    cmpq $1, break_events(%rip)
    jne fail
    lea after_int3(%rip), %rax
    cmp %rax, break_rip(%rip)
    jne fail

    /* Single-step four ordinary instructions through TF. The first report
       may architecturally be for the instruction boundary immediately after
       POPFQ or for the first stepped instruction; either way four reports
       cover this four-instruction sequence, and the fourth report clears TF
       in the interrupted frame so execution continues normally. */
    movq $0, step_events(%rip)
    movq $0, step_instructions(%rip)
    movq $-1, step_dr6s(%rip)
    pushfq
    orq $0x100, (%rsp)            /* RFLAGS.TF */
    popfq
stepped_one:
    incq step_instructions(%rip)
stepped_two:
    incq step_instructions(%rip)
stepped_three:
    incq step_instructions(%rip)
stepped_four:
    incq step_instructions(%rip)
after_steps:
    cmpq $4, step_events(%rip)
    jne fail
    cmpq $4, step_instructions(%rip)
    jne fail
    mov step_dr6s(%rip), %rax
    test $0x4000, %rax            /* DR6.BS in every step report */
    jz fail
    pushfq
    pop %rax
    test $0x100, %rax
    jnz fail

    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* Write one present 64-bit interrupt-gate descriptor. rdi is the entry and
   rsi the handler address. */
write_idt_entry:
    mov %si, 0(%rdi)
    movw $8, 2(%rdi)
    movw $0, 4(%rdi)
    movb $0x8e, 5(%rdi)
    mov %rsi, %rax
    shr $16, %rax
    mov %ax, 6(%rdi)
    shr $16, %rax
    mov %eax, 8(%rdi)
    movl $0, 12(%rdi)
    ret

/* The execution breakpoint is a fault and the write watchpoint a trap. DR6
   says which slots matched. Disable just those slots so the first event can
   return to execute its target and the second cannot repeat, then clear DR6
   so the second report is not polluted by the first. */
.balign 16
debug_exception_handler:
    mov %dr6, %rax
    test $1, %al
    jz 1f
    incq execution_events(%rip)
    mov %rax, execution_dr6(%rip)
    mov %dr7, %rdx
    mov %rdx, execution_dr7(%rip)
    and $~1, %rdx
    mov %rdx, %dr7
1:
    test $2, %al
    jz 2f
    incq write_events(%rip)
    mov %rax, write_dr6(%rip)
    mov %dr7, %rdx
    mov %rdx, write_dr7(%rip)
    and $~4, %rdx
    mov %rdx, %dr7
2:
    test $0x4000, %rax
    jz 3f
    incq step_events(%rip)
    and %rax, step_dr6s(%rip)
    cmpq $4, step_events(%rip)
    jb 3f
    andq $~0x100, 16(%rsp)        /* clear TF in the interrupted frame */
3:
    xor %eax, %eax
    mov %rax, %dr6
    iretq

/* INT3 is a trap: its frame already names the instruction after the placed
   break. Record that continuation and resume it unchanged. */
.balign 16
break_instruction_handler:
    incq break_events(%rip)
    mov 0(%rsp), %rax
    mov %rax, break_rip(%rip)
    iretq

.balign 16
debug_breakpoint_target:
    incq target_executed(%rip)
    ret

unexpected_trap:
    incq unexpected_events(%rip)
    jmp fail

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
   None is reachable in this primitive probe; any such path is a harness
   fault rather than testable kernel-debug behavior. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-KERNEL-DEBUG-BREAK-STEP-AND-WATCH\n"
fail_string: .asciz "X64-KERNEL-DEBUG-FAIL\n"

.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
gdtr:
    .word 23
    .long gdt

.section .data,"aw",@progbits
.balign 4096
host_l4:
    .quad host_l3 + 7
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 7
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with 2 MiB supervisor pages. */
    .quad 0x0000000000000083
    .quad 0x0000000000200083
    .quad 0x0000000000400083
    .quad 0x0000000000600083
    .quad 0x0000000000800083
    .quad 0x0000000000a00083
    .quad 0x0000000000c00083
    .quad 0x0000000000e00083
    .zero 4096 - 8 * 8

.balign 8
idtr:
    .word 4095
    .quad idt

execution_events: .quad 0
write_events:     .quad 0
unexpected_events:.quad 0
execution_dr6:    .quad 0
execution_dr7:    .quad 0
write_dr6:        .quad 0
write_dr7:        .quad 0
target_executed:  .quad 0
break_events:     .quad 0
break_rip:        .quad 0
step_events:      .quad 0
step_instructions:.quad 0
step_dr6s:        .quad 0

.balign 8
watch_slot:       .quad 0
                  .quad 0xfeedfacefeedface

.balign 4096
idt:
    .zero 4096

.section .bss,"aw",@nobits
.balign 16
    .zero 16384
harness_stack_top:

.section .note.GNU-stack,"",@progbits
