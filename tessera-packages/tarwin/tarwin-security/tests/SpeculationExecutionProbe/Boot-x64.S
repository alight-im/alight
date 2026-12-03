/*
 * Bare-metal harness for the speculative-execution probe on x64.
 *
 * QEMU enters through PVH; this file reaches long mode over an identity
 * map with caching on and gives Probe.swift the instructions it cannot
 * write itself: processor identification, the time-stamp counter, and
 * eviction of a cache line.  The serial port and the debug exit device are
 * the harness's reporting path, not kernel functionality.
 */
.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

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
    orl $0x100, %eax              /* LME */
    wrmsr
    movl %cr0, %eax
    andl $0x9ffffffb, %eax        /* caching on (CD and NW clear), EM clear */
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

    /* No exception is expected: every vector reports and ends the run. */
    lea unexpected(%rip), %rsi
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

unexpected:
    lea trap_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax
    jmp leave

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

/* void probe_identify(leaf, subleaf, uint32_t out[4]): eax, ebx, ecx, edx. */
.globl probe_identify
probe_identify:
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

/* void *probe_place(index): an address of the attack's memory. */
.globl probe_place
probe_place:
    lea places(%rip), %rax
    mov (%rax,%rdi,8), %rax
    ret

/* void probe_evict(const void *line): the line leaves every cache level,
 * and no later instruction starts before it has. */
/* void probe_keep(uint64_t value): takes a value the compiler must then
   compute, so a victim read whose result is otherwise unused is made. */
.globl probe_keep
probe_keep:
    ret

.globl probe_evict
probe_evict:
    clflush (%rdi)
    mfence
    ret

/* uint64_t probe_time_load(const void *line): time-stamp ticks one load of
 * the line takes, with the counter read serialized on both sides. */
.globl probe_time_load
probe_time_load:
    mfence
    lfence
    rdtsc
    shl $32, %rdx
    or %rax, %rdx
    mov %rdx, %r8
    movzbl (%rdi), %ecx
    lfence
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    sub %r8, %rax
    ret

/* uint8_t probe_dispatch(void *const *slot, const uint8_t *byte,
 *                        const uint8_t *reload, uint64_t command):
 * the victim's indirect branch after a switch.  `command` says what the
 * switch does first: 0 nothing, as a switch that owes no barrier; 1 writes
 * the indirect branch prediction barrier to IA32_PRED_CMD; 2 writes that
 * register with no command in it; 4 goes the way of the writes and writes
 * nothing.  Then the target's line is evicted, a run of taken branches
 * longer than any branch history gives the indirect branch the same history
 * whichever way the call came, the target is read from `slot`, and it is
 * entered with the other two arguments. */
.globl probe_dispatch
probe_dispatch:
    mov %rdx, %r8
    test %rcx, %rcx
    jz 1f
    test $3, %ecx
    jz 1f
    mov %ecx, %eax
    and $1, %eax
    xor %edx, %edx
    mov $0x49, %ecx               /* IA32_PRED_CMD */
    wrmsr
1:  clflush (%rdi)                /* the target is on its way from memory */
    movzbl (%rsi), %eax           /* and the byte is in the cache */
    mfence
    mov $256, %ecx
2:  dec %ecx
    jnz 2b
    mov (%rdi), %rax
    mov %rsi, %rdi
    mov %r8, %rsi
    jmp *%rax

/* The disclosure gadget: one reload line named by the byte it is given. */
.balign 64
.globl probe_gadget
probe_gadget:
    movzbl (%rdi), %eax
    shl $12, %rax
    movzbl (%rsi,%rax), %eax
    ret

/* The victim's own target: reads nothing. */
.balign 64
.globl probe_benign
probe_benign:
    xor %eax, %eax
    ret

/* The freestanding runtime the compiler's own calls expect. */
.globl memcpy
memcpy:
    mov %rdi, %rax
    mov %rdx, %rcx
    rep movsb
    ret

.globl memset
memset:
    mov %rdi, %r8
    mov %esi, %eax
    mov %rdx, %rcx
    rep stosb
    mov %r8, %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "SPECULATION-EXECUTION-PROBE x64\n"
fail_message: .asciz "FAIL speculation execution probe\n"
trap_message: .asciz "FAIL unexpected exception\n"
.balign 8
places:
    .quad probe_reload, probe_victim, probe_secret, probe_gadget, probe_benign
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
.balign 16
    .zero 262144
probe_stack_top:
/* The attack's memory.  The reload array is one page per byte value; the
 * victim's table, its bound and the secret each sit on lines of their own. */
.balign 4096
probe_reload: .zero 256 * 4096
.balign 4096
probe_victim: .zero 4096
.balign 4096
probe_secret: .zero 4096
