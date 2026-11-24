/* Single-CPU q35 diagnostic entered through QEMU's PVH note in 32-bit
   protected mode with the start information block in EBX. Interrupts stay
   masked and there is no interrupt table: a trap resets the machine, which
   the harness sees as a status that is not the probe's. The serial port and
   the debug-exit port are harness output only. */
.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.boot,"ax",@progbits
.code32
.globl _start
_start:
  cli
  cld
  movl %ebx, %esi
  lgdtl gdtr
  movl $pml4, %eax
  movl %eax, %cr3
  movl %cr4, %eax
  orl $0x620, %eax                /* PAE, OSFXSR, OSXMMEXCPT */
  movl %eax, %cr4
  movl $0xc0000080, %ecx
  rdmsr
  orl $0x100, %eax                /* LME */
  wrmsr
  movl %cr0, %eax
  andl $~4, %eax                  /* EM clear */
  orl $0x80010023, %eax           /* PG, WP, NE, MP, PE */
  movl %eax, %cr0
  ljmpl $8, $long_entry

.code64
long_entry:
  movw $16, %ax
  movw %ax, %ds
  movw %ax, %es
  movw %ax, %ss
  xorl %eax, %eax
  movw %ax, %fs
  movw %ax, %gs
  leaq stack_top(%rip), %rsp
  xorl %ebp, %ebp
  movl %esi, %edi
  call reference_probe
  /* isa-debug-exit: status ((value << 1) | 1). */
  movw $0xf4, %dx
  outl %eax, %dx
1: hlt
  jmp 1b

.globl probe_ticks
probe_ticks:
  lfence
  rdtsc
  lfence
  shlq $32, %rdx
  orq %rdx, %rax
  ret

/* cpuid(leaf, subleaf, register index 0...3 = EAX, EBX, ECX, EDX) */
.globl probe_cpuid
probe_cpuid:
  pushq %rbx
  movl %edx, %r8d
  movl %edi, %eax
  movl %esi, %ecx
  cpuid
  cmpl $1, %r8d
  cmovel %ebx, %eax
  cmpl $2, %r8d
  cmovel %ecx, %eax
  cmpl $3, %r8d
  cmovel %edx, %eax
  popq %rbx
  ret

.globl probe_in32
probe_in32:
  movl %edi, %edx
  inl %dx, %eax
  ret

.globl probe_out8
probe_out8:
  movl %edi, %edx
  movl %esi, %eax
  outb %al, %dx
  ret

.globl probe_read8
probe_read8:
  movzbl (%rdi), %eax
  ret

.globl probe_read32
probe_read32:
  movl (%rdi), %eax
  ret

.globl probe_write32
probe_write32:
  movl %esi, (%rdi)
  ret

.globl probe_relax
probe_relax:
  pause
  ret

.section .rodata
.p2align 3
gdt:
  .quad 0
  .quad 0x00af9a000000ffff
  .quad 0x00cf92000000ffff
gdtr:
  .word 23
  .long gdt

/* Identity map of the first 4 GiB in 2 MiB pages: firmware's tables are
   below the top of memory and the event timer's registers just under 4 GiB. */
.data
.p2align 12
pml4:
  .quad pdpt + 3
  .fill 511, 8, 0
pdpt:
  .quad pd + 3
  .quad pd + 0x1000 + 3
  .quad pd + 0x2000 + 3
  .quad pd + 0x3000 + 3
  .fill 508, 8, 0
pd:
.set page, 0
.rept 2048
  .quad page + 0x83
  .set page, page + 0x200000
.endr

.bss
.p2align 4
.space 262144
stack_top:
