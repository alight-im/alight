/*
 * Reset code and memory of the x64 multiprocessor scheduling probe (Tarwin
 * sections 12 and 17.2), run on QEMU with four CPUs.
 *
 * ../SMPSchedulingProbe/Scenario.swift and Platform.swift are the kernel
 * here.  The image is linked in the upper half and loaded at physical
 * addresses.  QEMU enters the boot CPU through PVH in 32-bit protected mode;
 * this file establishes long mode with the first 128 MiB mapped at their
 * physical addresses and at the kernel's upper-half addresses, turns on the
 * processor state the kernel's exception path saves, and continues in
 * Platform.swift at its linked address.
 *
 * The other CPUs are started with the architecture package's INIT and
 * startup commands, but through this harness's own real-mode trampoline:
 * the package's trampoline turns supervisor shadow stacks on before its
 * first jump into the kernel, which the processors this probe runs on do
 * not have.  How a CPU reaches long mode is not what the probe proves.  The
 * serial port, the debug exit device, the power-management timer and the
 * hypervisor's stolen-time records are the harness's reporting path and
 * time references, not kernel functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ IDLE_STACK_BYTES, 262144
.equ THREADS, 16
.equ CPUS, 4
.equ CONTEXT_SLOT, 1152
.equ CPU_BLOCK, 512
.equ ARENA_BYTES, 4194304
.equ PM_BASE, 0x600               /* where this file puts the ACPI I/O block */
.equ TRAMPOLINE, 0x8000           /* physical page a started CPU begins in */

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

/* A started CPU, from the trampoline: flat 32-bit protected mode. */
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
    lea probe_idle_stacks + IDLE_STACK_BYTES(%rip), %rsp   /* CPU 0 idles here */
    xor %ebp, %ebp
    call probe_main
    jmp probe_fail_code           /* the probe ends in probe_exit; a return is a failure */

.balign 16
ap_long_entry:
    lea 1f(%rip), %rbx
    jmp long_mode_state
1:
    mov probe_starting(%rip), %rdi     /* the number the boot CPU gave this one */
    lea 1(%rdi), %rax
    shl $18, %rax                      /* IDLE_STACK_BYTES */
    lea probe_idle_stacks(%rip), %rsp
    add %rax, %rsp
    xor %ebp, %ebp
    call probe_secondary_main
    jmp probe_fail_code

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
/* rax = failure number: report what the host took from the CPUs, then
 * "FAIL <two letters>", and stop. */
probe_fail_code:
    /* One failure is reported: a second CPU that fails meanwhile stops. */
    mov $1, %edx
    xchg %edx, probe_failing(%rip)
    test %edx, %edx
    jnz 9f
    and $-16, %rsp
    push %rax
    push %rax
    call probe_host_report
    pop %rax
    pop %rax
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
    jmp probe_leave
9:  hlt
    jmp 9b

/* void probe_exit(void): end a run that passed. */
.balign 16
.globl probe_exit
probe_exit:
    endbr64
    cli
    and $-16, %rsp
    call probe_host_report
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
probe_leave:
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
    jmp probe_leave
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

/* void probe_write(const char *text): NUL-terminated text to COM1. */
.balign 16
.globl probe_write
probe_write:
    endbr64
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

/* void probe_idle_wait(void): let interrupts in and stop until one arrives.
 * STI takes effect after the instruction that follows it, so an interrupt
 * that became pending while they were masked ends the HLT instead of being
 * taken before it. */
.balign 16
.globl probe_idle_wait
probe_idle_wait:
    endbr64
    sti
    hlt
    ret

/* uint64_t probe_install_trampoline(cpu): copy the trampoline to its
 * physical page, record the number the CPU about to start will read, and
 * return that page's physical address. */
.balign 16
.globl probe_install_trampoline
probe_install_trampoline:
    endbr64
    mov %rdi, probe_starting(%rip)
    lea probe_ap_trampoline(%rip), %rsi
    movabs $(PROBE_OFFSET + TRAMPOLINE), %rdi
    mov $(probe_ap_trampoline_end - probe_ap_trampoline), %ecx
    rep movsb
    mov $TRAMPOLINE, %eax
    ret

/* void timer_probe_pm_enable(void): give the chipset's ACPI I/O block an
 * address and turn it on (the LPC bridge's PMBASE and ACPI control). */
.balign 16
.globl timer_probe_pm_enable
timer_probe_pm_enable:
    endbr64
    mov $0xcf8, %dx
    mov $0x8000f840, %eax
    out %eax, (%dx)
    mov $0xcfc, %dx
    mov $(PM_BASE + 1), %eax
    out %eax, (%dx)
    mov $0xcf8, %dx
    mov $0x8000f844, %eax
    out %eax, (%dx)
    mov $0xcfc, %dx
    in (%dx), %al
    or $0x80, %al
    out %al, (%dx)
    ret

/* uint32_t timer_probe_pm(void): the 24-bit power-management timer. */
.balign 16
.globl timer_probe_pm
timer_probe_pm:
    endbr64
    mov $(PM_BASE + 8), %dx
    in (%dx), %eax
    and $0xffffff, %eax
    ret

/* uint32_t timer_probe_cpuid(leaf, subleaf, register): one register of a
 * CPUID leaf; register 0 is eax, 1 ebx, 2 ecx and 3 edx. */
.balign 16
.globl timer_probe_cpuid
timer_probe_cpuid:
    endbr64
    push %rbx
    mov %edx, %r8d
    mov %edi, %eax
    mov %esi, %ecx
    cpuid
    cmp $1, %r8d
    cmove %ebx, %eax
    cmp $2, %r8d
    cmove %ecx, %eax
    cmp $3, %r8d
    cmove %edx, %eax
    pop %rbx
    ret

/* uint64_t probe_steal_physical_address(cpu): where the hypervisor is told
 * to keep its record of the time it took from CPU `cpu`. */
.balign 16
.globl probe_steal_physical_address
probe_steal_physical_address:
    endbr64
    lea probe_steal(%rip), %rax
    shl $6, %rdi
    add %rdi, %rax
    movabs $PROBE_OFFSET, %rdx
    sub %rdx, %rax
    ret

/* uint64_t probe_stolen_ns(cpu): the nanoseconds the hypervisor has kept
 * CPU `cpu` off the processor.  The record's version is odd while it is
 * being written. */
.balign 16
.globl probe_stolen_ns
probe_stolen_ns:
    endbr64
    lea probe_steal(%rip), %rcx
    shl $6, %rdi
    add %rdi, %rcx
1:  mov 8(%rcx), %edx
    mov (%rcx), %rax
    test $1, %edx
    jnz 1b
    cmp 8(%rcx), %edx
    jne 1b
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
address_of probe_text_address, probe_text
address_of probe_host_text_address, probe_host_text
address_of probe_arena_address, probe_arena
address_of probe_thread_entry_address, probe_thread_entry
address_of probe_idt_address, probe_idt
address_of probe_arrived_address, probe_arrived

/* uint64_t probe_arena_bytes(void) */
.balign 16
.globl probe_arena_bytes
probe_arena_bytes:
    endbr64
    mov $ARENA_BYTES, %eax
    ret

/* uint64_t probe_cpu_block_address(cpu): the CPU's control block (128
 * bytes), then its number at 128, its GDT at 192, TSS at 256 and
 * descriptor pointer at 384. */
.balign 16
.globl probe_cpu_block_address
probe_cpu_block_address:
    endbr64
    lea probe_cpu_blocks(%rip), %rax
    imul $CPU_BLOCK, %rdi, %rdi
    add %rdi, %rax
    ret

/* uint64_t probe_exception_stack_top(cpu) */
.balign 16
.globl probe_exception_stack_top
probe_exception_stack_top:
    endbr64
    lea probe_exception_stacks(%rip), %rax
    inc %rdi
    shl $15, %rdi                 /* STACK_BYTES */
    add %rdi, %rax
    ret

/* uint64_t probe_idle_stack_top(cpu): top of the 256 KiB stack CPU `cpu`
 * boots and idles on. */
.balign 16
.globl probe_idle_stack_top
probe_idle_stack_top:
    endbr64
    lea probe_idle_stacks(%rip), %rax
    inc %rdi
    shl $18, %rdi                 /* IDLE_STACK_BYTES */
    add %rdi, %rax
    ret

/* uint64_t probe_thread_stack_top(index): top of thread `index`'s 32 KiB
 * kernel stack, index 1 and up. */
.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    endbr64
    lea probe_stacks(%rip), %rax
    shl $15, %rdi                 /* STACK_BYTES */
    add %rdi, %rax
    ret

/* uint64_t probe_context_address(index): context `index`.  Threads have
 * their own number; CPU `cpu` idles in context THREADS + cpu. */
.balign 16
.globl probe_context_address
probe_context_address:
    endbr64
    lea probe_contexts(%rip), %rax
    imul $CONTEXT_SLOT, %rdi, %rdi
    add %rdi, %rax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

.section .rodata,"a",@progbits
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

/* What a started CPU runs first, in real mode at TRAMPOLINE: protected mode
 * with a flat 32-bit code segment, then ap32 in the image. */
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
 * and no two start at once. */
long_target:
    .long 0
    .word 8
.balign 8
/* The number of the CPU being started; one is started at a time. */
probe_starting: .quad 0
probe_failing: .long 0
/* The first 128 MiB with 2 MiB pages, at virtual address zero and at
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
probe_stacks: .zero THREADS * STACK_BYTES
probe_idle_stacks: .zero CPUS * IDLE_STACK_BYTES
probe_exception_stacks: .zero CPUS * STACK_BYTES
.balign 64
probe_contexts: .zero (THREADS + CPUS) * CONTEXT_SLOT
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_cpu_blocks: .zero CPUS * CPU_BLOCK
probe_steal: .zero CPUS * 64
probe_arrived: .zero 64
probe_words: .zero THREADS * 16 * 8
probe_text: .zero 128
probe_host_text: .zero 64
.balign 4096
probe_arena: .zero ARENA_BYTES
