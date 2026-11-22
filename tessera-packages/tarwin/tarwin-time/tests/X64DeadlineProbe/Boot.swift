// Pinned single-CPU q35 diagnostic entered through QEMU's PVH note in 32-bit
// protected mode. Interrupts are unmasked only inside timer_probe_wait, never
// in Swift; the timer handler uses and preserves three scratch registers.
// The serial port and the debug-exit port are harness output only.
let messages: [(String, String)] = [
  ("ok", "X64-TSC-DEADLINE-LVT-SLICE-AND-TICKLESS-IDLE\\nX64-TWO-TIMERS-ONE-IRQ\\n"),
  ("bad1", "X64-DEADLINE-FAILED-1-CONFIG\\n"),
  ("bad2", "X64-DEADLINE-FAILED-2-ARM\\n"),
  ("bad3", "X64-DEADLINE-FAILED-3-FIRST\\n"),
  ("bad4", "X64-DEADLINE-FAILED-4-SLICE\\n"),
  ("bad5", "X64-DEADLINE-FAILED-5-COALESCE\\n"),
  ("ref6", "X64-NO-TSC-DEADLINE-REFUSED\\n"),
  ("ref7", "X64-NO-INVARIANT-TSC-REFUSED\\n"),
  ("ref8", "X64-NO-TSC-FREQUENCY-REFUSED\\n"),
  ("ref9", "X64-WRONG-TSC-RATE-REFUSED\\n"),
  ("bad10", "X64-DEADLINE-FAILED-10-RATE-DRIFT\\n"),
  ("trap", "X64-DEADLINE-FAILED-UNEXPECTED-VECTOR "),
  ("newline", "\\n"),
]
print("""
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
  /* Every vector traps to the failure path except the timer and the
     spurious vector. */
  leaq idt(%rip), %rdi
  leaq stubs(%rip), %rsi
  movl $256, %ecx
1: call set_gate
  addq $16, %rdi
  addq $8, %rsi
  decl %ecx
  jnz 1b
  leaq idt + 0x40 * 16(%rip), %rdi
  leaq timer_irq(%rip), %rsi
  call set_gate
  leaq idt + 0xff * 16(%rip), %rdi
  leaq spurious(%rip), %rsi
  call set_gate
  lidt idtr(%rip)
  /* The legacy interrupt controllers would deliver the interval timer as
     vector 8 through the virtual wire; mask every line. */
  movb $0xff, %al
  outb %al, $0x21
  outb %al, $0xa1
  call timer_probe
  leaq table(%rip), %rsi
  cmpl $\(messages.count - 3), %eax
  ja 2f
  movq (%rsi,%rax,8), %rsi
  jmp report
2: leaq bad1(%rip), %rsi
  movl $1, %eax
report:
  movl %eax, %ebx
1: lodsb
  testb %al, %al
  jz 2f
  movw $0x3f8, %dx
  outb %al, %dx
  jmp 1b
2: /* isa-debug-exit: status ((value << 1) | 1). Pass is 0x10, a specified
     refusal 0x20 + its code, a failure 0x40 + its code. */
  movl $0x10, %eax
  testl %ebx, %ebx
  jz 3f
  leal 0x40(%ebx), %eax
  cmpl $6, %ebx
  jb 3f
  cmpl $9, %ebx
  ja 3f
  leal 0x20(%ebx), %eax
3: movw $0xf4, %dx
  outl %eax, %dx
4: hlt
  jmp 4b

set_gate:
  movq %rsi, %rax
  movw %ax, (%rdi)
  movw $8, 2(%rdi)
  movw $0x8e00, 4(%rdi)
  shrq $16, %rax
  movw %ax, 6(%rdi)
  shrq $16, %rax
  movl %eax, 8(%rdi)
  movl $0, 12(%rdi)
  ret

/* One stub per vector, so a stray trap names itself: the vector and the
   two words on top of its frame (the interrupted address, after the error
   code where the vector has one). */
.p2align 3
stubs:
.set vector, 0
.rept 256
  .p2align 3
  pushq $vector - 128              /* sign-extended byte keeps stubs 8 bytes */
  jmp unexpected
  .set vector, vector + 1
.endr
unexpected:
  addq $128, (%rsp)
  leaq trap(%rip), %rsi
1: lodsb
  testb %al, %al
  jz 2f
  movw $0x3f8, %dx
  outb %al, %dx
  jmp 1b
2: movl $3, %ebp
3: popq %rbx
  movl $16, %ecx
4: rolq $4, %rbx
  movl %ebx, %eax
  andl $15, %eax
  addb $48, %al
  cmpb $58, %al
  jb 5f
  addb $39, %al
5:
  movw $0x3f8, %dx
  outb %al, %dx
  decl %ecx
  jnz 4b
  movb $32, %al
  outb %al, %dx
  decl %ebp
  jnz 3b
  leaq newline(%rip), %rsi
  movl $\(messages.count - 1), %eax
  jmp report

spurious:
  iretq

timer_irq:
  pushq %rax
  pushq %rcx
  pushq %rdx
  lfence
  rdtsc
  lfence
  shlq $32, %rdx
  orq %rdx, %rax
  movq %rax, state + 8(%rip)
  /* TSC-deadline is one-shot: the comparator disarmed itself on delivery. */
  movl $0x80b, %ecx               /* x2APIC EOI */
  xorl %eax, %eax
  xorl %edx, %edx
  wrmsr
  lock incq state(%rip)
  popq %rdx
  popq %rcx
  popq %rax
  iretq

/* STI's one-instruction shadow makes STI; HLT unable to miss a timer that
   arrives before HLT. */
.globl timer_probe_wait
timer_probe_wait:
  movq state(%rip), %rdx
1: sti
  hlt
  cli
  cmpq state(%rip), %rdx
  je 1b
  ret

.globl timer_probe_count
timer_probe_count:
  movq state(%rip), %rax
  ret

.globl timer_probe_delivered
timer_probe_delivered:
  movq state + 8(%rip), %rax
  ret

/* The armed compare word: zero when disarmed or after delivery. */
.globl timer_probe_armed
timer_probe_armed:
  movl $0x6e0, %ecx
  rdmsr
  shlq $32, %rdx
  orq %rdx, %rax
  ret

/* cpuid(leaf, subleaf, register index 0...3 = EAX, EBX, ECX, EDX) */
.globl timer_probe_cpuid
timer_probe_cpuid:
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

/* x2APIC on, software enabled with spurious vector 0xff, task priority
   zero, LVT timer unmasked in TSC-deadline mode at vector 0x40. Returns 1
   when every register reads back as written. */
.globl timer_probe_apic
timer_probe_apic:
  movl $0x1b, %ecx
  rdmsr
  orl $0xc00, %eax
  wrmsr
  rdmsr
  andl $0xc00, %eax
  cmpl $0xc00, %eax
  jne 1f
  movl $0x808, %ecx
  xorl %eax, %eax
  xorl %edx, %edx
  wrmsr
  movl $0x80f, %ecx
  movl $0x1ff, %eax
  wrmsr
  movl $0x832, %ecx
  movl $0x40040, %eax
  wrmsr
  rdmsr
  cmpl $0x40040, %eax
  jne 1f
  movl $0x80f, %ecx
  rdmsr
  andl $0x1ff, %eax
  cmpl $0x1ff, %eax
  jne 1f
  movl $1, %eax
  ret
1: xorl %eax, %eax
  ret

/* The ICH9 power-management timer: 3.579545 MHz, 24 bits, at PMBASE + 8.
   Bus 0 device 31 function 0: PMBASE is register 0x40, ACPI enable is bit 7
   of register 0x44. */
.globl timer_probe_pm_enable
timer_probe_pm_enable:
  movw $0xcf8, %dx
  movl $0x8000f840, %eax
  outl %eax, %dx
  movw $0xcfc, %dx
  movl $0x601, %eax
  outl %eax, %dx
  movw $0xcf8, %dx
  movl $0x8000f844, %eax
  outl %eax, %dx
  movw $0xcfc, %dx
  inb %dx, %al
  orb $0x80, %al
  outb %al, %dx
  ret

.globl timer_probe_pm
timer_probe_pm:
  movw $0x608, %dx
  inl %dx, %eax
  andl $0xffffff, %eax
  ret

.section .rodata
.p2align 3
table:
""")
for (label, _) in messages.dropLast(2) { print("  .quad \(label)") }
for (label, text) in messages { print("\(label): .asciz \"\(text)\"") }
print("""
.p2align 3
gdt:
  .quad 0
  .quad 0x00af9a000000ffff
  .quad 0x00cf92000000ffff
gdtr:
  .word 23
  .long gdt
idtr:
  .word 256 * 16 - 1
  .quad idt

/* Identity map of the first GiB in 2 MiB pages. */
.data
.p2align 12
pml4:
  .quad pdpt + 3
  .fill 511, 8, 0
pdpt:
  .quad pd + 3
  .fill 511, 8, 0
pd:
.set page, 0
.rept 512
  .quad page + 0x83
  .set page, page + 0x200000
.endr

.bss
.p2align 4
state: .space 16
idt: .space 256 * 16
/* On x64 the boot CPU's value-type construction keeps several 20 KiB frames
   live at once (measured with -fstack-usage); 64 KiB is not enough. */
.space 262144
stack_top:
""")
