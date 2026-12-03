/* Linux x64 execution probe for the exact tarwin_x64_cpuid object. CPUID is
 * architecturally unprivileged, so user-mode execution observes the same
 * register results as kernel execution while remaining deterministic and
 * local. The probe is assembly-only and uses Linux syscalls only as its
 * harness output/exit path.
 */

.equ CPU_MASK_BYTES, 8192

.section .text.probe,"ax",@progbits
.balign 16
.globl _start
_start:
    and $-16, %rsp

    /* CPUID leaf-one EBX contains the initial APIC ID. Pin the probe to one
       already-admitted logical CPU before comparing implementation output
       with independent output; otherwise a scheduler migration between the
       two reads can make correct code look mismatched. */
    mov $204, %eax              /* sched_getaffinity */
    xor %edi, %edi
    mov $CPU_MASK_BYTES, %esi
    lea cpu_mask(%rip), %rdx
    syscall
    test %rax, %rax
    js fail_harness

    lea cpu_mask(%rip), %r13
    xor %r12d, %r12d
scan_affinity:
    mov (%r13,%r12), %rax
    test %rax, %rax
    jnz found_affinity
    add $8, %r12
    cmp $CPU_MASK_BYTES, %r12
    jb scan_affinity
    jmp fail_harness
found_affinity:
    bsfq %rax, %rcx
    xor %edx, %edx
    btsq %rcx, %rdx
    lea pin_mask(%rip), %r13
    mov %rdx, (%r13,%r12)
    mov $203, %eax              /* sched_setaffinity */
    xor %edi, %edi
    mov $CPU_MASK_BYTES, %esi
    mov %r13, %rdx
    syscall
    test %rax, %rax
    js fail_harness

    /* Leaf zero through the implementation under test. */
    lea leaf0(%rip), %rdx
    xor %edi, %edi
    xor %esi, %esi
    call tarwin_x64_cpuid

    /* Independently repeat the architectural instruction and compare all
       four output words in their ABI positions. */
    push %rbx
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r8d
    mov %ebx, %r9d
    mov %ecx, %r10d
    mov %edx, %r11d
    pop %rbx
    cmpl %r8d, leaf0(%rip)
    jne fail_mismatch
    cmpl %r9d, leaf0+4(%rip)
    jne fail_mismatch
    cmpl %r10d, leaf0+8(%rip)
    jne fail_mismatch
    cmpl %r11d, leaf0+12(%rip)
    jne fail_mismatch

    /* Real x64 leaf-zero evidence has a nonzero maximum leaf and vendor
       words; this prevents an all-zero execution path from passing. */
    cmpl $0, leaf0(%rip)
    je fail_incoherent
    cmpl $0, leaf0+4(%rip)
    je fail_incoherent

    /* Leaf one exercises a different leaf selector and supplies the exact
       EAX model evidence decoded by X64ProcessorIdentity. */
    lea leaf1(%rip), %rdx
    mov $1, %edi
    xor %esi, %esi
    call tarwin_x64_cpuid

    push %rbx
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r8d
    mov %ebx, %r9d
    mov %ecx, %r10d
    mov %edx, %r11d
    pop %rbx
    cmpl %r8d, leaf1(%rip)
    jne fail_mismatch
    cmpl %r9d, leaf1+4(%rip)
    jne fail_mismatch
    cmpl %r10d, leaf1+8(%rip)
    jne fail_mismatch
    cmpl %r11d, leaf1+12(%rip)
    jne fail_mismatch

    mov $1, %eax
    mov $1, %edi
    lea pass_message(%rip), %rsi
    mov $PASS_LEN, %edx
    syscall
    mov $60, %eax
    xor %edi, %edi
    syscall

fail_mismatch:
    mov $1, %eax
    mov $1, %edi
    lea mismatch_message(%rip), %rsi
    mov $MISMATCH_LEN, %edx
    syscall
    mov $60, %eax
    mov $1, %edi
    syscall

fail_incoherent:
    mov $1, %eax
    mov $1, %edi
    lea incoherent_message(%rip), %rsi
    mov $INCOHERENT_LEN, %edx
    syscall
    mov $60, %eax
    mov $1, %edi
    syscall

fail_harness:
    mov $1, %eax
    mov $1, %edi
    lea harness_message(%rip), %rsi
    mov $HARNESS_LEN, %edx
    syscall
    mov $60, %eax
    mov $1, %edi
    syscall

/* Composition-owned symbols referenced by the complete privileged object.
   The probe never reaches them; executing one is a harness failure. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    ud2
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    ud2
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    ud2

.section .rodata,"a",@progbits
pass_message: .ascii "X64-CPUID-IDENTITY-EXACT\n"
.equ PASS_LEN, .-pass_message
mismatch_message: .ascii "X64-CPUID-IDENTITY-MISMATCH\n"
.equ MISMATCH_LEN, .-mismatch_message
incoherent_message: .ascii "X64-CPUID-IDENTITY-INCOHERENT\n"
.equ INCOHERENT_LEN, .-incoherent_message
harness_message: .ascii "X64-CPUID-IDENTITY-HARNESS-FAILED\n"
.equ HARNESS_LEN, .-harness_message

.section .bss,"aw",@nobits
.balign 16
leaf0: .space 16
leaf1: .space 16
cpu_mask: .space CPU_MASK_BYTES
pin_mask: .space CPU_MASK_BYTES

.section .note.GNU-stack,"",@progbits
