// Entry of the Tarwin conformance guest on QEMU's x64 `q35` machine.
//
// QEMU enters an ELF `-kernel` carrying the PVH note in 32-bit protected mode
// with paging off. This stub identity-maps the first 4 GiB with 2 MiB pages,
// enters long mode, enables SSE (compiled Swift uses it for ordinary copies),
// establishes a stack and zeroed .bss, installs an interrupt table whose every
// vector reports instead of triple-faulting, and calls the Swift entry. It is
// conformance scaffolding, not the kernel's entry path (tarwin-arch-x64).
    .section .note.Xen, "a", @note
    .p2align 2
    .long   4, 4, 18
    .asciz  "Xen"
    .long   _start

    .section .text.boot, "ax"
    .code32
    .global _start
_start:
    cli
    cld
    // Four page directories of 2 MiB leaves cover the first 4 GiB.
    movl    $guest_pd, %edi
    xorl    %ecx, %ecx
1:  movl    %ecx, %eax
    shll    $21, %eax
    orl     $0x83, %eax
    movl    %eax, (%edi, %ecx, 8)
    movl    %ecx, %eax
    shrl    $11, %eax
    movl    %eax, 4(%edi, %ecx, 8)
    incl    %ecx
    cmpl    $2048, %ecx
    jne     1b
    movl    $guest_pdpt, %edi
    movl    $guest_pd, %eax
    orl     $3, %eax
    movl    $4, %ecx
2:  movl    %eax, (%edi)
    movl    $0, 4(%edi)
    addl    $0x1000, %eax
    addl    $8, %edi
    decl    %ecx
    jnz     2b
    movl    $guest_pdpt, %eax
    orl     $3, %eax
    movl    %eax, guest_pml4
    movl    $0, guest_pml4 + 4
    movl    $guest_pml4, %eax
    movl    %eax, %cr3
    movl    %cr4, %eax
    orl     $0x620, %eax            // PAE, OSFXSR, OSXMMEXCPT
    movl    %eax, %cr4
    movl    $0xc0000080, %ecx
    rdmsr
    orl     $0x900, %eax            // LME, NXE
    wrmsr
    movl    %cr0, %eax
    andl    $~4, %eax               // clear EM
    orl     $0x80010003, %eax       // PG, WP, MP, PE
    movl    %eax, %cr0
    lgdt    guest_gdtr
    ljmp    $8, $guest_long

    .code64
guest_long:
    movw    $16, %ax
    movw    %ax, %ds
    movw    %ax, %es
    movw    %ax, %ss
    xorl    %eax, %eax
    movw    %ax, %fs
    movw    %ax, %gs
    leaq    __stack_top(%rip), %rsp
    leaq    __bss_start(%rip), %rdi
    leaq    __bss_end(%rip), %rcx
    subq    %rdi, %rcx
    shrq    $3, %rcx
    xorl    %eax, %eax
    rep stosq
    // Point every vector at its own reporting thunk.
    leaq    guest_idt(%rip), %rdi
    leaq    guest_thunks(%rip), %rsi
    movl    $256, %ecx
3:  movq    %rsi, %rax
    movw    %ax, (%rdi)
    movw    $8, 2(%rdi)
    movw    $0x8e00, 4(%rdi)
    shrq    $16, %rax
    movw    %ax, 6(%rdi)
    shrq    $16, %rax
    movl    %eax, 8(%rdi)
    movl    $0, 12(%rdi)
    addq    $16, %rdi
    addq    $16, %rsi
    decl    %ecx
    jnz     3b
    lidt    guest_idtr(%rip)
    call    guest_main
4:  hlt
    jmp     4b

    // Long-mode entry of an application processor, reached from the
    // trampoline below. The boot processor starts them one at a time and
    // publishes each one's stack top; the actor index is stored just below.
guest_ap_long:
    movw    $16, %ax
    movw    %ax, %ds
    movw    %ax, %es
    movw    %ax, %ss
    xorl    %eax, %eax
    movw    %ax, %fs
    movw    %ax, %gs
    movq    guest_ap_stack(%rip), %rsp
    lidt    guest_idtr(%rip)
    movq    -16(%rsp), %rdi
    subq    $16, %rsp
    call    guest_secondary
6:  hlt
    jmp     6b

    // The CPU pushes an error code for vectors 8, 10–14, 17, 21, 29 and 30.
    // The handler never returns, so it only needs the interrupted RIP, which
    // is at a vector-dependent offset; pass both candidates and the vector.
guest_fault:
    movq    %rax, %rdi              // vector
    movq    16(%rsp), %rsi          // error code when one was pushed
    movq    24(%rsp), %rdx          // RIP when an error code was pushed
    movq    16(%rsp), %rcx          // RIP when none was pushed
    movq    %cr2, %r8
    andq    $-16, %rsp              // report on the faulting processor's stack
    call    guest_trap_x64
5:  hlt
    jmp     5b

    .balign 16
guest_thunks:
    .set    vector, 0
    .rept   256
    .balign 16
    pushq   %rax
    pushq   %rax
    movl    $vector, %eax
    jmp     guest_fault
    .set    vector, vector + 1
    .endr

    .global guest_out8
guest_out8:
    movl    %edi, %edx
    movl    %esi, %eax
    outb    %al, %dx
    ret
    .global guest_out16
guest_out16:
    movl    %edi, %edx
    movl    %esi, %eax
    outw    %ax, %dx
    ret
    .global guest_in8
guest_in8:
    movl    %edi, %edx
    xorl    %eax, %eax
    inb     %dx, %al
    ret
    .global guest_out32
guest_out32:
    movl    %edi, %edx
    movl    %esi, %eax
    outl    %eax, %dx
    ret
    .global guest_in32
guest_in32:
    movl    %edi, %edx
    inl     %dx, %eax
    ret
    .global guest_pause
guest_pause:
    pause
    ret

    // Low-power idle and its wake sources, for the power cases. HLT returns
    // only for an interrupt the processor takes, so the wait opens the
    // interrupt window for exactly the halt: STI takes effect after the next
    // instruction, which makes the enable and the halt one step. The wake
    // vectors return at once; the caller reads the local APIC's in-service
    // register to learn which interrupt arrived and ends it there.
    .global guest_idle_wait
guest_idle_wait:
    sti
    hlt
    cli
    ret
    .global guest_wake_vector
guest_wake_vector:
    iretq

    // Real-mode entry of an application processor. The boot processor copies
    // these bytes to physical 0x8000 and sends a startup IPI for that page, so
    // every address here is written as its place in the copy. It repeats the
    // boot stub's mode switch on the tables the boot processor already built.
    .section .rodata
    .set    trampoline, 0x8000
    .balign 16
    .global guest_ap_trampoline
    .global guest_ap_trampoline_end
guest_ap_trampoline:
    .code16
    cli
    cld
    xorw    %ax, %ax
    movw    %ax, %ds
    lgdtl   trampoline + (7f - guest_ap_trampoline)
    movl    %cr0, %eax
    orl     $1, %eax
    movl    %eax, %cr0
    ljmpl   $24, $(trampoline + (8f - guest_ap_trampoline))
    .balign 4
7:  .word   guest_gdtr - guest_gdt - 1
    .long   guest_gdt
    .code32
8:  movw    $16, %ax
    movw    %ax, %ds
    movw    %ax, %es
    movw    %ax, %ss
    movl    $guest_pml4, %eax
    movl    %eax, %cr3
    movl    %cr4, %eax
    orl     $0x620, %eax
    movl    %eax, %cr4
    movl    $0xc0000080, %ecx
    rdmsr
    orl     $0x900, %eax
    wrmsr
    movl    %cr0, %eax
    andl    $~4, %eax
    orl     $0x80010003, %eax
    movl    %eax, %cr0
    ljmp    $8, $guest_ap_long
guest_ap_trampoline_end:
    .code64

    .balign 16
guest_gdt:
    .quad   0
    .quad   0x00af9a000000ffff      // 64-bit code
    .quad   0x00cf92000000ffff      // data
    .quad   0x00cf9a000000ffff      // 32-bit code, for the trampoline
guest_gdtr:
    .word   guest_gdtr - guest_gdt - 1
    .long   guest_gdt
    .balign 16
guest_idtr:
    .word   256 * 16 - 1
    .quad   guest_idt

    .section .bss
    .balign 8
    .global guest_ap_stack
guest_ap_stack:
    .quad   0
    .balign 4096
    .global guest_idt
guest_idt:
    .space  256 * 16
    .section .pagetables, "aw", @nobits
    .balign 4096
guest_pml4:
    .space  4096
guest_pdpt:
    .space  4096
guest_pd:
    .space  4 * 4096
