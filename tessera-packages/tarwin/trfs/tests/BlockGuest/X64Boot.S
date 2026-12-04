// Boot stub of the x64 block guest: QEMU microvm, entered through PVH in
// 32-bit protected mode with paging off.
        .section .note.Xen, "a", @note
        .p2align 2
        .long   4, 4, 18
        .asciz  "Xen"
        .long   _start

        .section .text.boot, "ax"
        .code32
        .globl _start
_start:
        cli
        cld
        // Four page directories of 2 MiB leaves cover the first 4 GiB.
        movl    $guest_pd, %edi
        xorl    %ecx, %ecx
1:      movl    %ecx, %eax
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
2:      movl    %eax, (%edi)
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
        leaq    guest_stack_top(%rip), %rsp
        // QEMU zeroes RAM, but not a reused memory image; .bss is zero by contract.
        leaq    __bss_start(%rip), %rdi
        leaq    __bss_end(%rip), %rcx
        subq    %rdi, %rcx
        shrq    $3, %rcx
        xorl    %eax, %eax
        rep stosq
        leaq    guest_scratch(%rip), %rdi
        call    block_guest
        // isa-debug-exit at 0xf4. QEMU exits with (value << 1) | 1; the
        // check reads the serial log and does not depend on that status.
        movl    $0xf4, %edx
        movl    $0x10, %eax
        outb    %al, %dx
4:      hlt
        jmp     4b

        // The guest hashes nothing; the standard library only links this.
        .globl arc4random_buf
arc4random_buf:
        ret

        .globl block_guest_out8
block_guest_out8:
        movl    %edi, %edx
        movl    %esi, %eax
        outb    %al, %dx
        ret

        .globl __stack_chk_fail
__stack_chk_fail:
        movl    $0x3f8, %edx
        movl    $'S', %eax
        outb    %al, %dx
        movl    $0xf4, %edx
        movl    $0x11, %eax
        outb    %al, %dx
5:      hlt
        jmp     5b

        // Byte memory routines. Loop-idiom recognition is off nowhere here,
        // so write them in assembly rather than letting memset lower to itself.
        .globl memset
memset:
        movq    %rdi, %r8
        movq    %rdx, %rcx
        movl    %esi, %eax
        rep stosb
        movq    %r8, %rax
        ret

        .globl memcpy
memcpy:
        movq    %rdi, %r8
        movq    %rdx, %rcx
        rep movsb
        movq    %r8, %rax
        ret

        .globl memmove
memmove:
        movq    %rdi, %r8
        cmpq    %rsi, %rdi
        jbe     1f
        leaq    -1(%rdi,%rdx), %rdi
        leaq    -1(%rsi,%rdx), %rsi
        movq    %rdx, %rcx
        std
        rep movsb
        cld
        movq    %r8, %rax
        ret
1:      movq    %rdx, %rcx
        rep movsb
        movq    %r8, %rax
        ret

        .balign 16
guest_gdt:
        .quad   0
        .quad   0x00af9a000000ffff      // 64-bit code
        .quad   0x00cf92000000ffff      // data
guest_gdtr:
        .word   guest_gdtr - guest_gdt - 1
        .long   guest_gdt

        .data
        .balign 8
        .globl __stack_chk_guard
__stack_chk_guard: .quad 0x5d1c9a3be2f40786

        .section .pagetables, "aw", @nobits
        .balign 4096
guest_pml4:
        .space  4096
guest_pdpt:
        .space  4096
guest_pd:
        .space  4 * 4096

        .bss
        .balign 4096
guest_scratch: .space 36 * 4096
