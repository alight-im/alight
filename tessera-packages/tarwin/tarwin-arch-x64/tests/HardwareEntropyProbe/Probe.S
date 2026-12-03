#if defined(__x86_64__)
/* Host execution probe for the exported x64 entropy primitives. It requires
 * the architectural CPUID evidence Tarwin requires, then proves each assembly
 * boundary can execute a real RDSEED/RDRAND attempt successfully without
 * corrupting guard memory. Composition-level retry policy is intentionally not
 * tested by the primitive: the probe itself supplies bounded retries because a
 * transient CF=0 is valid hardware behavior.
 */
.text
.globl _start
_start:
    /* CPUID.1:ECX.RDRAND[bit 30] */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    bt $30, %ecx
    jnc unsupported

    /* CPUID.7.0:EBX.RDSEED[bit 18] */
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    bt $18, %ebx
    jnc unsupported

    mov $16, %r12d
1:
    lea seed_slot(%rip), %rdi
    call tarwin_x64_rdseed_checked
    cmp $1, %eax
    je 2f
    dec %r12d
    jnz 1b
    jmp failed
2:
    movabs $0x5152535455565758, %rax
    cmp %rax, seed_before(%rip)
    jne corrupted
    movabs $0x595a5b5c5d5e5f60, %rax
    cmp %rax, seed_after(%rip)
    jne corrupted

    mov $16, %r12d
3:
    lea rand_slot(%rip), %rdi
    call tarwin_x64_rdrand_checked
    cmp $1, %eax
    je 4f
    dec %r12d
    jnz 3b
    jmp failed
4:
    movabs $0x6162636465666768, %rax
    cmp %rax, rand_before(%rip)
    jne corrupted
    movabs $0x696a6b6c6d6e6f70, %rax
    cmp %rax, rand_after(%rip)
    jne corrupted

    mov $1, %eax
    mov $1, %edi
    lea pass_message(%rip), %rsi
    mov $pass_end-pass_message, %edx
    syscall
    xor %edi, %edi
    jmp exit

unsupported:
    mov $1, %eax
    mov $2, %edi
    lea unsupported_message(%rip), %rsi
    mov $unsupported_end-unsupported_message, %edx
    syscall
    mov $2, %edi
    jmp exit
failed:
    mov $1, %eax
    mov $2, %edi
    lea fail_message(%rip), %rsi
    mov $fail_end-fail_message, %edx
    syscall
    mov $1, %edi
    jmp exit
corrupted:
    mov $1, %eax
    mov $2, %edi
    lea corrupt_message(%rip), %rsi
    mov $corrupt_end-corrupt_message, %edx
    syscall
    mov $3, %edi
exit:
    mov $60, %eax
    syscall

.section .rodata
pass_message: .ascii "x64 hardware entropy probe: PASS\n"
pass_end:
unsupported_message: .ascii "x64 hardware entropy probe: FAIL missing architectural CPUID evidence\n"
unsupported_end:
fail_message: .ascii "x64 hardware entropy probe: FAIL architectural attempt never succeeded\n"
fail_end:
corrupt_message: .ascii "x64 hardware entropy probe: FAIL primitive wrote outside output word\n"
corrupt_end:

.section .data,"aw",@progbits
.balign 8
seed_before: .quad 0x5152535455565758
seed_slot: .quad 0
seed_after: .quad 0x595a5b5c5d5e5f60
rand_before: .quad 0x6162636465666768
rand_slot: .quad 0
rand_after: .quad 0x696a6b6c6d6e6f70

.text
/* Composition-owned symbols referenced by the complete privileged object.
   None is reachable in this primitive probe; any such path is a harness
   fault rather than testable entropy behavior. */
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

.section .note.GNU-stack,"",@progbits
#endif
