/* The boot processor of the VMX machine monitor: a PVH image for QEMU with
 * KVM on an Intel host that offers nested virtualization.  It enters long
 * mode over an identity map of the first 4 GiB, loads a task register and
 * an interrupt table whose every vector reports and stops, and calls
 * monitor_main.  The rest of the file is the privileged instructions the
 * monitor's Swift needs, in the System V calling convention. */

.section .note.Xen, "a", @note
.p2align 2
.long 4, 4, 18
.asciz "Xen"
.long _start

.section .text.entry, "ax"
.code32
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $boot_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x620, %eax               /* PAE, OSFXSR, OSXMMEXCPT */
    movl %eax, %cr4
    movl $0xc0000080, %ecx
    rdmsr
    orl $0x900, %eax               /* LME, NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax
    orl $0x80010023, %eax          /* PG, WP, NE, MP, PE */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    xor %eax, %eax
    movw %ax, %fs
    movw %ax, %gs
    lea stack_top(%rip), %rsp
    /* No interrupt source is wanted: mask both legacy controllers. */
    mov $0xff, %al
    out %al, $0x21
    out %al, $0xa1
    /* Serial line: 8 data bits, no parity. */
    mov $0x3fb, %dx
    mov $3, %al
    out %al, (%dx)
    /* Task register. */
    lea tss(%rip), %rax
    lea tss_descriptor(%rip), %rcx
    movw $103, (%rcx)
    movw %ax, 2(%rcx)
    shr $16, %rax
    movb %al, 4(%rcx)
    movb $0x89, 5(%rcx)
    movb %ah, 7(%rcx)
    shr $16, %rax
    movl %eax, 8(%rcx)
    mov $24, %eax
    ltr %ax
    /* Interrupt table: vector n enters trap_stubs + 16 n. */
    lea idt(%rip), %rdi
    lea trap_stubs(%rip), %rsi
    mov $256, %ecx
1:  mov %rsi, %rax
    movw %ax, (%rdi)
    movw $8, 2(%rdi)
    movw $0x8e00, 4(%rdi)
    shr $16, %rax
    movw %ax, 6(%rdi)
    shr $16, %rax
    movl %eax, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rdi
    add $16, %rsi
    dec %ecx
    jnz 1b
    /* One vector is taken and returned from: the reschedule interrupt. */
    lea idt + 16 * RESCHEDULE_VECTOR(%rip), %rdi
    lea reschedule_interrupt(%rip), %rax
    movw %ax, (%rdi)
    shr $16, %rax
    movw %ax, 6(%rdi)
    shr $16, %rax
    movl %eax, 8(%rdi)
    lidt idtr(%rip)
    /* The local APIC in x2APIC mode, enabled, so the vector can be sent. */
    mov $0x1b, %ecx
    rdmsr
    or $0xc00, %eax
    wrmsr
    mov $0x80f, %ecx
    mov $0x1ff, %eax
    xor %edx, %edx
    wrmsr
    call monitor_main
    mov %eax, %edi
    call cpu_exit

.equ RESCHEDULE_VECTOR, 0xf0

/* The reschedule interrupt only has to arrive: it ends the guest's turn
   (an external-interrupt VM exit).  Acknowledge it and return. */
reschedule_interrupt:
    push %rax
    push %rcx
    push %rdx
    mov $0x80b, %ecx
    xor %eax, %eax
    xor %edx, %edx
    wrmsr
    pop %rdx
    pop %rcx
    pop %rax
    iretq

/* void cpu_reschedule(void): raise the reschedule interrupt on this
   processor.  It stays pending while interrupts are off. */
.globl cpu_reschedule, cpu_take_interrupts
cpu_reschedule:
    mov $0x83f, %ecx
    mov $RESCHEDULE_VECTOR, %eax
    xor %edx, %edx
    wrmsr
    ret
/* void cpu_take_interrupts(void): take what is pending. */
cpu_take_interrupts:
    sti
    nop
    cli
    ret

/* void cpu_exit(uint32_t code): leave through the debug-exit device. */
.globl cpu_exit
cpu_exit:
    mov %edi, %eax
    mov $0xf4, %dx
    out %eax, (%dx)
1:  hlt
    jmp 1b

.balign 16
trap_stubs:
.set vector, 0
.rept 256
    .balign 16
    push $vector
    jmp trap_common
    .set vector, vector + 1
.endr
trap_common:
    /* vector, then what the processor pushed (an error code first for the
       vectors that have one). */
    mov (%rsp), %rdi
    lea 8(%rsp), %rsi
    mov %cr2, %rdx
    and $-16, %rsp
    call monitor_trap
    mov $3, %edi
    call cpu_exit

/* The four entry points the kernel's entry file refers to.  None is
   reachable here: the monitor uses only its guest-entry routine. */
.globl tarwin_kernel_bootstrap, tarwin_x64_exception_dispatch
.globl tarwin_kernel_thread_exit, tarwin_x64_thread_work
tarwin_kernel_bootstrap:
tarwin_x64_exception_dispatch:
tarwin_kernel_thread_exit:
tarwin_x64_thread_work:
    ud2

.globl cpu_rdmsr, cpu_wrmsr, cpu_cr, cpu_set_cr, cpu_dr, cpu_set_dr
.globl cpu_xgetbv, cpu_xsetbv, cpu_xsave, cpu_xrstor, cpu_cpuid, cpu_rdtsc
.globl cpu_out8, cpu_in8, cpu_pause, cpu_table
.globl vmx_command, vmx_write, vmx_read, vmx_invept
cpu_rdmsr:
    mov %edi, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret
cpu_wrmsr:
    mov %edi, %ecx
    mov %esi, %eax
    mov %rsi, %rdx
    shr $32, %rdx
    wrmsr
    ret
cpu_cr:
    mov %cr0, %rax
    test %edi, %edi
    jz 1f
    mov %cr2, %rax
    cmp $2, %edi
    je 1f
    mov %cr3, %rax
    cmp $3, %edi
    je 1f
    mov %cr4, %rax
1:  ret
cpu_set_cr:
    test %edi, %edi
    jnz 1f
    mov %rsi, %cr0
    ret
1:  cmp $2, %edi
    jne 2f
    mov %rsi, %cr2
    ret
2:  mov %rsi, %cr4
    ret
cpu_dr:
    mov %dr0, %rax
    test %edi, %edi
    jz 1f
    mov %dr1, %rax
    cmp $1, %edi
    je 1f
    mov %dr2, %rax
    cmp $2, %edi
    je 1f
    mov %dr3, %rax
    cmp $3, %edi
    je 1f
    mov %dr6, %rax
1:  ret
cpu_set_dr:
    test %edi, %edi
    jnz 1f
    mov %rsi, %dr0
    ret
1:  cmp $1, %edi
    jne 2f
    mov %rsi, %dr1
    ret
2:  cmp $2, %edi
    jne 3f
    mov %rsi, %dr2
    ret
3:  cmp $3, %edi
    jne 4f
    mov %rsi, %dr3
    ret
4:  mov %rsi, %dr6
    ret
cpu_xgetbv:
    xor %ecx, %ecx
    xgetbv
    shl $32, %rdx
    or %rdx, %rax
    ret
cpu_xsetbv:
    xor %ecx, %ecx
    mov %edi, %eax
    mov %rdi, %rdx
    shr $32, %rdx
    xsetbv
    ret
/* cpu_xsave(area, mask), cpu_xrstor(area, mask) */
cpu_xsave:
    mov %esi, %eax
    mov %rsi, %rdx
    shr $32, %rdx
    xsave64 (%rdi)
    ret
cpu_xrstor:
    mov %esi, %eax
    mov %rsi, %rdx
    shr $32, %rdx
    xrstor64 (%rdi)
    ret
/* cpu_cpuid(leaf, subleaf, uint32_t out[4]) */
cpu_cpuid:
    push %rbx
    mov %rdx, %r8
    mov %edi, %eax
    mov %esi, %ecx
    cpuid
    mov %eax, (%r8)
    mov %ebx, 4(%r8)
    mov %ecx, 8(%r8)
    mov %edx, 12(%r8)
    pop %rbx
    ret
cpu_rdtsc:
    lfence
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret
cpu_out8:
    mov %edi, %edx
    mov %esi, %eax
    out %al, (%dx)
    ret
cpu_in8:
    mov %edi, %edx
    xor %eax, %eax
    in (%dx), %al
    ret
cpu_pause:
    pause
    ret
/* cpu_table(which): 0 descriptor table, 1 task state, 2 interrupt table,
   3 the heap, 4 the stage-two table arena. */
cpu_table:
    lea gdt(%rip), %rax
    test %edi, %edi
    jz 1f
    lea tss(%rip), %rax
    cmp $1, %edi
    je 1f
    lea idt(%rip), %rax
    cmp $2, %edi
    je 1f
    lea heap(%rip), %rax
    cmp $3, %edi
    je 1f
    lea tables(%rip), %rax
1:  ret
/* vmx_command(op, physical): 0 VMXON, 1 VMCLEAR, 2 VMPTRLD; 1 on success. */
vmx_command:
    push %rsi
    test %edi, %edi
    jnz 1f
    vmxon (%rsp)
    jmp 3f
1:  cmp $1, %edi
    jne 2f
    vmclear (%rsp)
    jmp 3f
2:  vmptrld (%rsp)
3:  seta %al
    pop %rsi
    movzbl %al, %eax
    ret
vmx_write:
    vmwrite %rsi, %rdi
    seta %al
    movzbl %al, %eax
    ret
vmx_read:
    xor %eax, %eax
    vmread %rdi, %rax
    ret
/* vmx_invept(pointer): single-context invalidation. */
vmx_invept:
    push $0
    push %rdi
    mov $1, %eax
    invept (%rsp), %rax
    seta %al
    add $16, %rsp
    movzbl %al, %eax
    ret

.balign 8
gdt: .quad 0, 0x00af9a000000ffff, 0x00cf92000000ffff
tss_descriptor: .quad 0, 0
gdtr: .word 39
      .long gdt
idtr: .word 4095
      .quad idt

.section .data, "aw"
.balign 4096
boot_l4: .quad boot_l3 + 3
.balign 4096
boot_l3: .quad boot_l2 + 3, boot_l2 + 4096 + 3, boot_l2 + 8192 + 3, boot_l2 + 12288 + 3
.balign 4096
boot_l2:
.set frame, 0
.rept 2048
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr

.section .bss, "aw", @nobits
.balign 4096
idt: .skip 4096
.equ MONITOR_HEAP_BYTES, 16 << 20
.equ MONITOR_TABLE_BYTES, 8 << 20
.globl monitor_heap_bytes, monitor_table_bytes
.set monitor_heap_bytes, MONITOR_HEAP_BYTES
.set monitor_table_bytes, MONITOR_TABLE_BYTES
heap: .skip MONITOR_HEAP_BYTES
tables: .skip MONITOR_TABLE_BYTES
tss: .skip 104
.balign 16
.skip 262144
stack_top:
