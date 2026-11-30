// tarboot as a PE32+ UEFI application for x64: the machine code the Swift
// boot sequence cannot express (Tarwin.md sections 5.1, 6.2 and 6.6;
// decision BO-069). Firmware enters `efi_main` (Main.swift) directly, in
// 64-bit long mode with the Microsoft x64 calling convention: arguments in
// rcx, rdx, r8 and r9; rbx, rbp, rdi, rsi and r12-r15 preserved. Everything
// is position independent.

        .text

// One CPUID leaf into four zeroed 64-bit words at \slot: eax, ebx, ecx, edx.
        .macro  leaf number, slot
        mov     $\number, %eax
        xor     %ecx, %ecx
        cpuid
        mov     %eax, 8*\slot(%rdi)
        mov     %ebx, 8*\slot+8(%rdi)
        mov     %ecx, 8*\slot+16(%rdi)
        mov     %edx, 8*\slot+24(%rdi)
        .endm

// One CPUID leaf and subleaf into four zeroed 64-bit words at \slot:
// eax, ebx, ecx, edx.
        .macro  leafsub number, subleaf, slot
        mov     $\number, %eax
        mov     $\subleaf, %ecx
        cpuid
        mov     %eax, 8*\slot(%rdi)
        mov     %ebx, 8*\slot+8(%rdi)
        mov     %ecx, 8*\slot+16(%rdi)
        mov     %edx, 8*\slot+24(%rdi)
        .endm

// void tarboot_processor_evidence(uint64_t words[44])
// The snapshot admitX64ProcessorEvidence reads, in its word order: CPUID
// leaves 0, 0x80000000, 1, 7.0, 0x80000001, 0x80000007, 0xd.0,
// 0x8000000a, 7.1 and 0x24.0, then IA32_VMX_PINBASED_CTLS and
// IA32_VMX_PROCBASED_CTLS2 where the processor has them, zero where it
// does not. Words 42-43 are zero.
        .globl  tarboot_processor_evidence
tarboot_processor_evidence:
        push    %rbx
        push    %rdi
        mov     %rcx, %rdi
        cld
        xor     %eax, %eax
        mov     $44, %ecx
        rep stosq
        sub     $352, %rdi
        leaf    0, 0
        leaf    0x80000000, 4
        leaf    1, 8
        leaf    7, 12
        leaf    0x80000001, 16
        leaf    0x80000007, 20
        leaf    0xd, 24
        leaf    0x8000000a, 28
        leafsub 7, 1, 32
        leaf    0x24, 36
        // The VMX capability registers exist only with CPUID.1:ECX.VMX, and
        // the secondary controls only when the primary ones may enable them
        // (IA32_VMX_PROCBASED_CTLS allowed-1 bit 31).
        cmpl    $1, (%rdi)
        jb      1f
        testl   $(1 << 5), 8*10(%rdi)
        jz      1f
        mov     $0x481, %ecx
        rdmsr
        mov     %eax, 8*40(%rdi)
        mov     %edx, 8*40+4(%rdi)
        mov     $0x482, %ecx
        rdmsr
        test    %edx, %edx
        jns     1f
        mov     $0x48b, %ecx
        rdmsr
        mov     %eax, 8*41(%rdi)
        mov     %edx, 8*41+4(%rdi)
1:      pop     %rdi
        pop     %rbx
        ret

// uint64_t tarboot_apic_id(void)
// This processor's local APIC identifier: the 32-bit x2APIC identifier where
// CPUID has the topology leaf, the 8-bit initial identifier otherwise.
        .globl  tarboot_apic_id
tarboot_apic_id:
        push    %rbx
        xor     %eax, %eax
        cpuid
        cmp     $0xb, %eax
        jb      1f
        mov     $0xb, %eax
        xor     %ecx, %ecx
        cpuid
        // An unimplemented topology leaf reports no level at all.
        test    %ebx, %ebx
        jz      1f
        mov     %edx, %eax
        pop     %rbx
        ret
1:      mov     $1, %eax
        cpuid
        mov     %ebx, %eax
        shr     $24, %eax
        pop     %rbx
        ret

// void tarboot_processor_probe(uint64_t words[46])
// What firmware runs on each application processor: that processor's own
// evidence in words 0-43, its APIC identifier in word 44, and word 45 = 1
// once both are complete.
tarboot_processor_probe:
        push    %rsi
        sub     $32, %rsp
        mov     %rcx, %rsi
        call    tarboot_processor_evidence
        call    tarboot_apic_id
        mov     %rax, 8*44(%rsi)
        movq    $1, 8*45(%rsi)
        add     $32, %rsp
        pop     %rsi
        ret

// const void *tarboot_processor_probe_entry(void)
        .globl  tarboot_processor_probe_entry
tarboot_processor_probe_entry:
        lea     tarboot_processor_probe(%rip), %rax
        ret

// void tarboot_reset_processor(uint64_t apic_id)
// Send INIT to one other processor, which leaves it in the wait-for-SIPI
// state: not started, as section 6.6 has every application processor at
// kernel entry. INIT cannot be masked by the target. The local APIC is put
// in x2APIC mode first (every admitted processor has it, section 5.1), so
// one register write addresses any 32-bit identifier.
        .globl  tarboot_reset_processor
tarboot_reset_processor:
        mov     %rcx, %r8
        mov     $0x1b, %ecx             // IA32_APIC_BASE
        rdmsr
        bt      $10, %eax
        jc      1f
        or      $((1 << 11) | (1 << 10)), %eax
        wrmsr
1:      mov     $0x830, %ecx            // x2APIC interrupt command register
        mov     %r8d, %edx
        mov     $0x4500, %eax           // INIT, assert, edge, physical
        wrmsr
        ret

// void tarboot_entry_state(uint64_t words[6])
// CR0, CR3, CR4, EFER, RFLAGS, and whether the code segment in use is a
// 64-bit one (the L bit of its descriptor), as the kernel will find them.
        .globl  tarboot_entry_state
tarboot_entry_state:
        mov     %cr0, %rax
        mov     %rax, 0(%rcx)
        mov     %cr3, %rax
        mov     %rax, 8(%rcx)
        mov     %cr4, %rax
        mov     %rax, 16(%rcx)
        mov     %rcx, %r8
        mov     $0xc0000080, %ecx
        rdmsr
        shl     $32, %rdx
        or      %rdx, %rax
        mov     %rax, 24(%r8)
        pushfq
        pop     %rax
        mov     %rax, 32(%r8)
        sub     $16, %rsp
        sgdt    (%rsp)
        mov     2(%rsp), %rdx
        add     $16, %rsp
        mov     %cs, %eax
        and     $0xfff8, %eax
        mov     (%rdx, %rax), %rax
        shr     $53, %rax
        and     $1, %eax
        mov     %rax, 40(%r8)
        ret

// const void *tarboot_map_switch(uint64_t *bytes)
// The map-switch routine below and its length. It is copied to a page below
// 4 GiB and run from there.
        .globl  tarboot_map_switch
tarboot_map_switch:
        lea     switch_begin(%rip), %rax
        movq    $(switch_end - switch_begin), (%rcx)
        ret

// void switch(uint64_t root): make the four-level tables at `root` the
// active translation and return.
//
// Firmware may run with five-level paging, which a processor leaves only
// with paging off, and paging goes off only outside long mode. So: into a
// 32-bit code segment, paging off, CR4.LA57 off, CR3 = root, paging on
// (long mode again, EFER.LME never changed), back into a 64-bit segment.
// With paging off addresses are physical and 32 bits wide, which is why
// this code, its descriptor table, its stack and `root` are below 4 GiB;
// firmware's map and the new one both map this page to itself. Interrupts
// stay off throughout. Control-flow enforcement and process-context
// identifiers, if firmware had them on, are turned off: both forbid the
// transition, and the kernel sets up its own. Global paging is turned off
// as well: loading CR3 does not evict global translations of firmware's old
// root, and the kernel enables global pages only for its own map.
        .p2align 4
switch_begin:
        push    %rbx
        push    %rbp
        push    %rdi
        push    %rsi
        push    %r12
        push    %r13
        push    %r14
        push    %r15
        cli
        lea     switch_begin(%rip), %rbp
        mov     %rsp, switch_stack - switch_begin(%rbp)
        mov     %ecx, %esi
        lea     switch_table - switch_begin(%rbp), %rax
        movw    $31, switch_pointer - switch_begin(%rbp)
        mov     %rax, switch_pointer + 2 - switch_begin(%rbp)
        lgdt    switch_pointer - switch_begin(%rbp)
        mov     %cr4, %rax
        btr     $23, %rax               // CET
        btr     $17, %rax               // PCIDE
        btr     $7, %rax                // PGE: drop firmware's global translations
        mov     %rax, %cr4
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
        btr     $12, %eax               // LA57
        mov     %eax, %cr4
        mov     %esi, %cr3
        mov     %cr0, %eax
        bts     $31, %eax
        mov     %eax, %cr0
        lea     2f - switch_begin(%ebp), %eax
        pushl   $0x08
        pushl   %eax
        lretl
        .code64
2:      mov     $0x18, %eax
        mov     %eax, %ds
        mov     %eax, %es
        mov     %eax, %ss
        lea     switch_begin(%rip), %rbp
        mov     switch_stack - switch_begin(%rbp), %rsp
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
switch_stack:
        .quad   0
switch_table:
        .quad   0
        .quad   0x00209b0000000000      // 0x08: 64-bit code
        .quad   0x00cf9b000000ffff      // 0x10: 32-bit code
        .quad   0x00cf93000000ffff      // 0x18: data
switch_pointer:
        .word   0
        .quad   0
switch_end:

// void tarboot_run(void (*routine)(uint64_t), uint64_t argument)
        .globl  tarboot_run
tarboot_run:
        mov     %rcx, %rax
        mov     %rdx, %rcx
        jmp     *%rax

// void tarboot_enter_kernel(uint64_t entry, uint64_t tbib) -- never returns.
// Section 6.6: rdi = physical address of the boot information block,
// interrupts disabled.
        .globl  tarboot_enter_kernel
tarboot_enter_kernel:
        cli
        cld
        mov     %rdx, %rdi
        jmp     *%rcx

        .globl  tarboot_stop
tarboot_stop:
        cli
1:      hlt
        jmp     1b

// Stack probe the compiler calls for frames larger than a page: rax = frame
// bytes. Touch each page downward; rax and rcx are preserved.
        .globl  __chkstk
__chkstk:
        push    %rcx
        push    %rax
        cmp     $0x1000, %rax
        lea     24(%rsp), %rcx
        jb      1f
2:      sub     $0x1000, %rcx
        test    %rcx, (%rcx)
        sub     $0x1000, %rax
        cmp     $0x1000, %rax
        ja      2b
1:      sub     %rax, %rcx
        test    %rcx, (%rcx)
        pop     %rax
        pop     %rcx
        ret

// const void *tarboot_trust_blob(uint64_t which, uint64_t *bytes)
// The trust material enrolled when this application was built (decision
// BO-057): 0 release root, 1 platform root, 2 revocation list.
        .globl  tarboot_trust_blob
tarboot_trust_blob:
        lea     tarboot_trust_table(%rip), %r8
        shl     $4, %rcx
        add     %rcx, %r8
        mov     (%r8), %rax
        mov     8(%r8), %r9
        sub     %rax, %r9
        mov     %r9, (%rdx)
        ret

        .section .rdata, "dr"
        .p2align 3
tarboot_trust_table:
        .quad   1f, 2f
        .quad   3f, 4f
        .quad   5f, 6f
1:      .incbin "release-root.der"
2:
3:      .incbin "platform-root.der"
4:
5:      .incbin "revocations.bin"
6:
