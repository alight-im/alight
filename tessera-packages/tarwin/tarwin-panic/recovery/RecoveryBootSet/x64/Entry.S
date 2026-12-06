/*
 * Entry of the recovery kernel on x64 (Tarwin.md section 6.6): tarboot
 * enters here in 64-bit long mode, paging on with its four-level identity
 * map of the loaded images and the boot information block, interrupts
 * disabled and rdi = that block's physical address, at the physical
 * placement it chose after sliding the image's relative relocations to the
 * virtual base it drew. Until that base is mapped every relocated pointer
 * names nothing, so this file maps it before any compiled code runs:
 *
 *   upper half   the image at its virtual base, in 4 KiB pages: code
 *                read-only and executable, constants read-only, data
 *                writable; nothing both writable and executable.
 *   lower half   an identity map of the machine's low physical address
 *                space in 2 MiB pages, never executable once the kernel
 *                runs in the upper half. The recovery program reaches the
 *                boot information, the memory it is told about and the
 *                serial port through it; the serial port itself is port I/O.
 *
 * tarboot's x64 handoff is always four-level paging (X64IdentityMap.swift):
 * CR4.LA57 set here is not a machine this kernel entered by tarboot. EFER.NXE
 * is enabled before the new root is loaded; x64.v3, the least processor
 * tarboot admits, has it.
 *
 * The machine is QEMU's q35: low physical memory and device windows inside
 * RECOVERY_PHYSICAL_GIGS GiB (32 unless the build says otherwise), the ISA
 * serial port at 0x3f8, and the chipset reset-control port for restart.
 */

.equ PAGE, 0x1000
.equ PAGE_SHIFT, 12
#ifndef RECOVERY_PHYSICAL_GIGS
#define RECOVERY_PHYSICAL_GIGS 32
#endif

.equ PTE_PRESENT, 0x01
.equ PTE_WRITABLE, 0x02
.equ PTE_ACCESSED, 0x20
.equ PTE_DIRTY, 0x40
.equ PTE_LARGE, 0x80
.equ PTE_NX, 0x8000000000000000
.equ TABLE_FLAGS, PTE_PRESENT | PTE_WRITABLE
.equ LOW_LEAF_FLAGS, PTE_PRESENT | PTE_WRITABLE | PTE_ACCESSED | PTE_DIRTY | PTE_LARGE
.equ ADDRESS_MASK, 0x000ffffffffff000
.equ IA32_EFER, 0xc0000080
.equ EFER_NXE, 0x800

.section .text.startup,"ax"
.balign 16
.globl _start
_start:
    endbr64
    cli
    cld
    mov %rdi, %r15                        /* the boot information block */

    /* tarboot hands over four-level paging. */
    mov %cr4, %rax
    test $0x1000, %rax                    /* LA57 */
    jnz stop_refused

    /* The image's physical base: kernel.ld puts _start one page in. */
    lea _start(%rip), %r14
    sub $PAGE, %r14
    test $(PAGE - 1), %r14
    jnz stop_refused
    /* The virtual base is the one relocated word tarboot slid. */
    mov recovery_start_slot(%rip), %r13
    sub $PAGE, %r13
    test $(PAGE - 1), %r13
    jnz stop_refused
    mov %r13, %rax
    sar $47, %rax                         /* an upper-half canonical address */
    cmp $-1, %rax
    jne stop_refused
    /* This machine's identity map must reach the whole image. */
    lea recovery_image_end(%rip), %rax
    sub $1, %rax
    shr $30, %rax
    cmp $RECOVERY_PHYSICAL_GIGS, %rax
    jae stop_refused

    /* The image's zero-initialized memory, which holds the tables below. */
    lea recovery_bss_start(%rip), %rdi
    lea recovery_image_end(%rip), %rcx
    sub %rdi, %rcx
    shr $3, %rcx
    xor %eax, %eax
1:  test %rcx, %rcx
    jz 2f
    mov %rax, (%rdi)
    add $8, %rdi
    dec %rcx
    jmp 1b
2:

    /* Lower half: PML4 slot zero names one PDPT, whose entries each name a
     * page directory of 2 MiB leaves. The leaves are executable for the few
     * instructions that switch to the upper half; upper_half writes their NX
     * bits before anything in the lower half is data alone. */
    lea recovery_root(%rip), %rdi
    lea recovery_low_pdpt(%rip), %rsi
    mov %rsi, %rax
    or $TABLE_FLAGS, %rax
    mov %rax, (%rdi)
    xor %ecx, %ecx                        /* the 1 GiB directory number */
3:  cmp $RECOVERY_PHYSICAL_GIGS, %rcx
    jae 6f
    mov %rcx, %rax
    shl $PAGE_SHIFT, %rax
    lea recovery_low_directories(%rip), %rdx
    add %rdx, %rax                        /* this directory's page */
    mov %rax, %rdx
    or $TABLE_FLAGS, %rdx
    mov %rdx, (%rsi,%rcx,8)
    xor %edx, %edx                        /* the 2 MiB leaf in it */
4:  mov %rcx, %r8
    shl $30, %r8
    mov %rdx, %r9
    shl $21, %r9
    add %r9, %r8
    or $LOW_LEAF_FLAGS, %r8
    mov %r8, (%rax,%rdx,8)
    inc %rdx
    cmp $512, %rdx
    jb 4b
    inc %rcx
    jmp 3b
6:

    /* Upper half: every page of the image but its first, which holds only
     * headers. r12 is the next unused table page. */
    lea recovery_table_pool(%rip), %r12
    lea recovery_table_pool_end(%rip), %r11
    lea recovery_text_end(%rip), %r8
    lea recovery_relro_end(%rip), %r9
    lea recovery_image_end(%rip), %r10
    lea PAGE(%r14), %rbx                  /* the page's physical address */
7:  cmp %r10, %rbx
    jae 10f
    /* The page's descriptor by what it holds. */
    movabs $(PTE_PRESENT | PTE_NX), %rcx  /* constants below text end are read-only */
    cmp %r8, %rbx
    jae 8f
    movabs $(PTE_PRESENT), %rcx           /* code is read-only and executable */
    jmp 9f
8:  cmp %r9, %rbx
    jb 9f
    movabs $(PTE_PRESENT | PTE_WRITABLE | PTE_NX), %rcx
9:  mov %rcx, %rdx
    or %rbx, %rdx                         /* small pages start 4 KiB aligned */
    mov %rbx, %rax
    sub %r14, %rax
    add %r13, %rax                        /* the page's virtual address */
    mov %rax, %rbp
    mov %rdx, %rsi                        /* keep the leaf while walking */
    lea recovery_root(%rip), %rdi
    mov %rbp, %rdx
    shr $39, %rdx
    and $511, %rdx
    call next_table
    mov %rbp, %rdx
    shr $30, %rdx
    and $511, %rdx
    call next_table
    mov %rbp, %rdx
    shr $21, %rdx
    and $511, %rdx
    call next_table
    mov %rbp, %rdx
    shr $12, %rdx
    and $511, %rdx
    mov %rsi, (%rdi,%rdx,8)
    add $PAGE, %rbx
    jmp 7b
10:

    /* The tables use NX, so turn no-execute support on before loading them.
     * PAE is already on (long mode is); OSFXSR and OSXMMEXCPT are the x64
     * kernel's baseline for compiled code. WP makes the read-only mappings
     * true in supervisor mode. */
    mov $IA32_EFER, %ecx
    rdmsr
    or $EFER_NXE, %eax
    wrmsr
    mov %cr4, %rax
    or $0x620, %rax                       /* PAE, OSFXSR, OSXMMEXCPT */
    mov %rax, %cr4
    mov %cr0, %rax
    or $0x10000, %rax                     /* WP */
    mov %rax, %cr0
    lea recovery_root(%rip), %rax
    mov %rax, %cr3

    /* Leave the lower half at the first instruction that has an upper-half
     * address. */
    lea upper_half(%rip), %rax
    sub %r14, %rax
    add %r13, %rax
    jmp *%rax

/* rdi = table, rdx = index: rdi becomes the table that entry names, taken
 * from the pool when the entry is empty. rsi is the leaf being built and is
 * preserved; rdx keeps the index for the caller's last store. Changes rax and rcx. */
next_table:
    mov (%rdi,%rdx,8), %rax
    test $PTE_PRESENT, %rax
    jnz 1f
    cmp %r11, %r12
    jae stop_refused
    mov %r12, %rax
    or $TABLE_FLAGS, %rax
    mov %rax, (%rdi,%rdx,8)
    add $PAGE, %r12
1:  movabs $ADDRESS_MASK, %rcx
    and %rcx, %rax
    mov %rax, %rdi
    ret

.balign 16
upper_half:
    endbr64
    /* Addresses are virtual from here. Nothing in the lower half executes:
     * every identity leaf becomes non-executable data. */
    lea recovery_low_directories(%rip), %rdi
    mov $(RECOVERY_PHYSICAL_GIGS * 512), %ecx
    movabs $PTE_NX, %rax
1:  or %rax, (%rdi)
    add $8, %rdi
    dec %ecx
    jnz 1b
    mov %cr3, %rax                        /* flush the executable low translations */
    mov %rax, %cr3

    /* Use the image's own descriptor table rather than memory tarboot may
     * reuse. Selector 0x08 is its 64-bit code descriptor, 0x10 data. */
    sub $16, %rsp
    lea recovery_gdt(%rip), %rax
    movw $23, (%rsp)
    mov %rax, 2(%rsp)
    lgdt (%rsp)
    add $16, %rsp
    lea 2f(%rip), %rax
    pushq $0x08
    pushq %rax
    lretq
2:  mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    xor %eax, %eax
    mov %eax, %fs
    mov %eax, %gs

    /* Publish the exception table. Its first 32 entries name the stubs in
     * recovery_fault_entries, whose words tarboot relocated to this virtual
     * base; the rest name the common vectorless fault. Interrupts remain
     * masked, so these are machine exceptions, not device interrupts. */
    lea recovery_idt(%rip), %rdi
    xor %ecx, %ecx
3:  cmp $256, %ecx
    jae 5f
    cmp $32, %ecx
    jae 4f
    lea recovery_fault_entries(%rip), %rax
    mov (%rax,%rcx,8), %rax
    jmp 44f
4:  lea fault_common(%rip), %rax
44: mov %rax, %rdx
    mov %ax, (%rdi)
    movw $0x08, 2(%rdi)                   /* kernel code selector */
    movw $0, 4(%rdi)                      /* no IST */
    movb $0x8e, 5(%rdi)                   /* present 64-bit interrupt gate */
    shr $16, %rdx
    mov %dx, 6(%rdi)
    shr $16, %rdx
    mov %edx, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rdi
    inc %ecx
    jmp 3b
5:  sub $16, %rsp
    lea recovery_idt(%rip), %rax
    movw $4095, (%rsp)
    mov %rax, 2(%rsp)
    lidt (%rsp)
    add $16, %rsp

    lea recovery_stack_top(%rip), %rsp
    and $-16, %rsp
    xor %ebp, %ebp
    mov %r15, %rdi
    call recovery_kernel_main
    /* The program returns only when it cannot serve: its number is kept
     * where the machine's memory can be read. */
    lea recovery_stopped(%rip), %rdi
    movq $1, (%rdi)
    mov %rax, 8(%rdi)
    jmp stop

/* The uniform exception tail. Every vector stub leaves the stack as:
 * vector, error code (zero when the exception has none), then the machine's
 * interrupt frame. The cause word is the error code in its high half and
 * the vector in its low half; the other words are the faulting instruction
 * and CR2, the address touched for a page fault. */
.balign 16
fault_common:
    cli
    mov (%rsp), %rax                      /* vector */
    mov 8(%rsp), %rdx                     /* error code */
    mov 16(%rsp), %rcx                    /* interrupted RIP */
    shl $32, %rdx
    or %rdx, %rax
    mov %cr2, %rdx
    lea recovery_stopped(%rip), %rdi
    movq $2, (%rdi)
    mov %rax, 8(%rdi)
    mov %rcx, 16(%rdi)
    mov %rdx, 24(%rdi)
    jmp stop

.macro fault_no_error vector
.balign 16
fault_stub_\vector:
    endbr64
    push $0
    push $\vector
    jmp fault_common
.endm

.macro fault_error vector
.balign 16
fault_stub_\vector:
    endbr64
    push $\vector
    jmp fault_common
.endm

/* Exceptions 8, 10-14, 17, 21, 29 and 30 carry an architectural error
 * code. The others get the zero above. */
fault_no_error 0
fault_no_error 1
fault_no_error 2
fault_no_error 3
fault_no_error 4
fault_no_error 5
fault_no_error 6
fault_no_error 7
fault_error 8
fault_no_error 9
fault_error 10
fault_error 11
fault_error 12
fault_error 13
fault_error 14
fault_no_error 15
fault_no_error 16
fault_error 17
fault_no_error 18
fault_no_error 19
fault_no_error 20
fault_error 21
fault_no_error 22
fault_no_error 23
fault_no_error 24
fault_no_error 25
fault_no_error 26
fault_no_error 27
fault_no_error 28
fault_error 29
fault_error 30
fault_no_error 31

stop_refused:
stop:
    cli
1:  hlt
    jmp 1b

.text
/* void recovery_reset(void): QEMU q35's reset-control port, a full reset
 * of the machine. */
.globl recovery_reset
recovery_reset:
    endbr64
    mov $6, %eax
    mov $0xcf9, %edx
    outb %al, %dx
1:  hlt
    jmp 1b

/* uint8_t recovery_read8(uintptr_t); void recovery_write8(uintptr_t, uint8_t) */
.globl recovery_read8
recovery_read8:
    endbr64
    movzbl (%rdi), %eax
    ret
.globl recovery_write8
recovery_write8:
    endbr64
    mov %esi, %eax
    movb %al, (%rdi)
    ret

/* uint8_t recovery_in8(uint32_t port); void recovery_out8(uint32_t, uint8_t) */
.globl recovery_in8
recovery_in8:
    endbr64
    mov %edi, %edx
    xor %eax, %eax
    inb %dx, %al
    ret
.globl recovery_out8
recovery_out8:
    endbr64
    mov %edi, %edx
    mov %esi, %eax
    outb %al, %dx
    ret

/* The device memory base the Swift machine configuration discovers in the
 * memory map. This is written once before the recovery program starts. */
.globl recovery_set_device_base
recovery_set_device_base:
    endbr64
    mov %rdi, recovery_device_base_storage(%rip)
    ret
.globl recovery_device_base
recovery_device_base:
    endbr64
    mov recovery_device_base_storage(%rip), %rax
    ret

.globl memset
memset:
    endbr64
    mov %rdi, %r8
    mov %esi, %eax
    mov %rdx, %rcx
    rep stosb
    mov %r8, %rax
    ret

.globl memcpy
memcpy:
    endbr64
    mov %rdi, %rax
    mov %rdx, %rcx
    rep movsb
    ret

.globl memmove
memmove:
    endbr64
    mov %rdi, %rax
    mov %rdx, %rcx
    cmp %rsi, %rdi
    jbe 1f
    lea -1(%rdi,%rdx), %rdi
    lea -1(%rsi,%rdx), %rsi
    std
    rep movsb
    cld
    ret
1:  rep movsb
    ret

.globl memcmp
memcmp:
    endbr64
    xor %eax, %eax
1:  test %rdx, %rdx
    jz 2f
    movzbl (%rdi), %eax
    movzbl (%rsi), %ecx
    inc %rdi
    inc %rsi
    dec %rdx
    sub %ecx, %eax
    jz 1b
2:  ret

/* The one pointer the entry reads before the image is mapped: tarboot slid
 * it to the virtual base it drew. */
.section .data.rel.ro,"aw"
.balign 8
recovery_start_slot:
    .quad _start

/* Virtual addresses of the exception stubs, relocated by tarboot with every
 * other pointer of .data.rel.ro. */
.balign 8
recovery_fault_entries:
    .quad fault_stub_0
    .quad fault_stub_1
    .quad fault_stub_2
    .quad fault_stub_3
    .quad fault_stub_4
    .quad fault_stub_5
    .quad fault_stub_6
    .quad fault_stub_7
    .quad fault_stub_8
    .quad fault_stub_9
    .quad fault_stub_10
    .quad fault_stub_11
    .quad fault_stub_12
    .quad fault_stub_13
    .quad fault_stub_14
    .quad fault_stub_15
    .quad fault_stub_16
    .quad fault_stub_17
    .quad fault_stub_18
    .quad fault_stub_19
    .quad fault_stub_20
    .quad fault_stub_21
    .quad fault_stub_22
    .quad fault_stub_23
    .quad fault_stub_24
    .quad fault_stub_25
    .quad fault_stub_26
    .quad fault_stub_27
    .quad fault_stub_28
    .quad fault_stub_29
    .quad fault_stub_30
    .quad fault_stub_31

.section .rodata,"a"
.balign 8
recovery_gdt:
    .quad 0
    .quad 0x00af9a000000ffff            /* 0x08: 64-bit code */
    .quad 0x00cf92000000ffff            /* 0x10: data */

.bss
.balign PAGE
recovery_root:
    .skip PAGE
recovery_low_pdpt:
    .skip PAGE
recovery_low_directories:
    .skip RECOVERY_PHYSICAL_GIGS * PAGE
recovery_table_pool:
    .skip 64 * PAGE
recovery_table_pool_end:
.balign 16
recovery_idt:
    .skip 4096
.globl recovery_stopped
recovery_stopped:
    .skip 32
    .balign 8
recovery_device_base_storage:
    .skip 8
    .balign 16
    .skip 0x40000
recovery_stack_top:
