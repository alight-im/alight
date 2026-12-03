/*
 * Tarwin section 28.3 on x64: model-specific registers and CPUID.  Leaf
 * code, general-purpose registers only.  Empty on a hosted build.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__)

.section .text.tarwin_counters_x64,"ax",@progbits

/* uint64_t tarwin_counters_x64_rdmsr(uint32_t register) */
.balign 16
.globl tarwin_counters_x64_rdmsr
.type tarwin_counters_x64_rdmsr, @function
tarwin_counters_x64_rdmsr:
    endbr64
    movl %edi, %ecx
    rdmsr
    shlq $32, %rdx
    movl %eax, %eax
    orq %rdx, %rax
    ret
.size tarwin_counters_x64_rdmsr, . - tarwin_counters_x64_rdmsr

/* void tarwin_counters_x64_wrmsr(uint32_t register, uint64_t value) */
.balign 16
.globl tarwin_counters_x64_wrmsr
.type tarwin_counters_x64_wrmsr, @function
tarwin_counters_x64_wrmsr:
    endbr64
    movl %edi, %ecx
    movl %esi, %eax
    movq %rsi, %rdx
    shrq $32, %rdx
    wrmsr
    ret
.size tarwin_counters_x64_wrmsr, . - tarwin_counters_x64_wrmsr

/* void tarwin_counters_x64_cpuid(uint32_t leaf, uint32_t subleaf,
 *                                uint32_t out[4])   EAX, EBX, ECX, EDX */
.balign 16
.globl tarwin_counters_x64_cpuid
.type tarwin_counters_x64_cpuid, @function
tarwin_counters_x64_cpuid:
    endbr64
    pushq %rbx
    movq %rdx, %r8
    movl %edi, %eax
    movl %esi, %ecx
    cpuid
    movl %eax, 0(%r8)
    movl %ebx, 4(%r8)
    movl %ecx, 8(%r8)
    movl %edx, 12(%r8)
    popq %rbx
    ret
.size tarwin_counters_x64_cpuid, . - tarwin_counters_x64_cpuid

#endif
