// The transfer probe's machine code: a serial port that needs no firmware,
// and the entry of the stand-in kernel.

        .text

// void probe_serial(uint64_t byte): one byte to the first 16550 UART.
        .globl  probe_serial
probe_serial:
        mov     $0x3fd, %edx
1:      in      %dx, %al
        test    $0x20, %al
        jz      1b
        mov     $0x3f8, %edx
        mov     %ecx, %eax
        out     %al, %dx
        ret

// uint64_t probe_control(uint64_t which): CR3 (0) or CR4 (1).
        .globl  probe_control
probe_control:
        mov     %cr3, %rax
        test    %rcx, %rcx
        jz      1f
        mov     %cr4, %rax
1:      ret

// void probe_enable_global_pages(void): CR4.PGE on. The probe engages the
// state firmware may have so tarboot's switch has to evict it.
        .globl  probe_enable_global_pages
probe_enable_global_pages:
        mov     %cr4, %rax
        bts     $7, %rax
        mov     %rax, %cr4
        ret

// The stand-in kernel's entry, reached as section 6.6 has a kernel entered:
// rdi = the boot information block. It hands rdi to `probe_kernel`.
        .globl  probe_kernel_entry
probe_kernel_entry:
        mov     %rdi, %rcx
        and     $-16, %rsp
        sub     $32, %rsp
        call    probe_kernel
1:      hlt
        jmp     1b

// const void *probe_kernel_address(void)
        .globl  probe_kernel_address
probe_kernel_address:
        lea     probe_kernel_entry(%rip), %rax
        ret

// const void *probe_five_level(uint64_t *bytes)
// The routine below and its length; it is copied to a page below 4 GiB and
// run from there.
        .globl  probe_five_level
probe_five_level:
        lea     five_begin(%rip), %rax
        movq    $(five_end - five_begin), (%rcx)
        ret

// void five(uint64_t root): turn five-level paging on, with the tables at
// `root`, the way firmware of a machine with 57-bit addressing leaves it.
// Paging changes depth only while it is off, so this goes through a 32-bit
// segment as tarboot's own switch does, in the other direction.
        .p2align 4
five_begin:
        push    %rbx
        push    %rbp
        push    %rdi
        push    %rsi
        push    %r12
        push    %r13
        push    %r14
        push    %r15
        cli
        lea     five_begin(%rip), %rbp
        mov     %rsp, five_stack - five_begin(%rbp)
        mov     %ecx, %esi
        lea     five_table - five_begin(%rbp), %rax
        movw    $31, five_pointer - five_begin(%rbp)
        mov     %rax, five_pointer + 2 - five_begin(%rbp)
        lgdt    five_pointer - five_begin(%rbp)
        lea     1f(%rip), %rax
        pushq   $0x10
        push    %rax
        lretq
        .code32
1:      mov     $0x18, %eax
        mov     %eax, %ds
        mov     %eax, %es
        mov     %eax, %ss
        lea     0x1000(%ebp), %esp
        mov     %cr0, %eax
        btr     $31, %eax
        mov     %eax, %cr0
        mov     %cr4, %eax
        bts     $12, %eax
        mov     %eax, %cr4
        mov     %esi, %cr3
        mov     %cr0, %eax
        bts     $31, %eax
        mov     %eax, %cr0
        lea     2f - five_begin(%ebp), %eax
        pushl   $0x08
        pushl   %eax
        lretl
        .code64
2:      mov     $0x18, %eax
        mov     %eax, %ds
        mov     %eax, %es
        mov     %eax, %ss
        lea     five_begin(%rip), %rbp
        mov     five_stack - five_begin(%rbp), %rsp
        pop     %r15
        pop     %r14
        pop     %r13
        pop     %r12
        pop     %rsi
        pop     %rdi
        pop     %rbp
        pop     %rbx
        ret
        .p2align 3
five_stack:
        .quad   0
five_table:
        .quad   0
        .quad   0x00209b0000000000
        .quad   0x00cf9b000000ffff
        .quad   0x00cf93000000ffff
five_pointer:
        .word   0
        .quad   0
five_end:
