// Fixed MSR indices, private kernel text. LLVM handles the C argument
// register for both the ELF and diagnostic EFI PE calling conventions.
//
// With the argument `kernel` only the kernel-facing veneer is printed: an
// image linked with the x64 architecture package already has the
// `tarwin_local_*` routines from its entry assembly.
if !CommandLine.arguments.dropFirst().contains("kernel") {
  print("""
  define i64 @tarwin_local_irq_masked() {
    %f = call i64 asm sideeffect "pushfq; popq $0", "=r,~{memory}"()
    %i = and i64 %f, 512
    %m = icmp eq i64 %i, 0
    %z = zext i1 %m to i64
    ret i64 %z
  }
  """)
  for (name,index) in [("apic_base", 0x1b), ("svr", 0x80f), ("lvt", 0x832)] {
    print("""
    define i64 @tarwin_local_\(name)() {
      %r = call {i32,i32} asm sideeffect "rdmsr", "={ax},={dx},{cx},~{memory}"(i32 \(index))
      %a = extractvalue {i32,i32} %r, 0
      %d = extractvalue {i32,i32} %r, 1
      %l = zext i32 %a to i64
      %h = zext i32 %d to i64
      %s = shl i64 %h, 32
      %v = or i64 %s, %l
      ret i64 %v
    }
    """)
  }
  print("""
  define void @tarwin_local_tsc_compare(i64 %v) {
    %lo = trunc i64 %v to i32
    %s = lshr i64 %v, 32
    %hi = trunc i64 %s to i32
    call void asm sideeffect "mfence; wrmsr", "{ax},{dx},{cx},~{memory}"(i32 %lo,i32 %hi,i32 1760)
    ret void
  }
  """)
}

// The time package's kernel-facing veneer. Keep the firmware/boot-local
// spelling above for tarboot probes; these symbols are the scheduler-time
// interface linked into Tarwin after invariant-TSC and TSC-deadline CPUID
// admission. RDTSC is bracketed by LFENCE so the sample is ordered against
// time-page reads, IA32_TSC_DEADLINE (0x6e0) is zero to disarm, and the
// exported load barrier orders host-published pvclock record copies.
print("""
define i64 @tarwin_x64_tsc_ticks() {
  %r = call {i32,i32} asm sideeffect "lfence; rdtsc; lfence", "={ax},={dx},~{memory}"()
  %a = extractvalue {i32,i32} %r, 0
  %d = extractvalue {i32,i32} %r, 1
  %l = zext i32 %a to i64
  %h = zext i32 %d to i64
  %s = shl i64 %h, 32
  %v = or i64 %s, %l
  ret i64 %v
}

define void @tarwin_x64_tsc_deadline(i64 %v) {
  %lo = trunc i64 %v to i32
  %s = lshr i64 %v, 32
  %hi = trunc i64 %s to i32
  call void asm sideeffect "mfence; wrmsr", "{ax},{dx},{cx},~{memory}"(i32 %lo,i32 %hi,i32 1760)
  ret void
}

define void @tarwin_x64_tsc_disarm() {
  call void asm sideeffect "mfence; wrmsr", "{ax},{dx},{cx},~{memory}"(i32 0,i32 0,i32 1760)
  ret void
}

define void @tarwin_x64_load_barrier() {
  call void asm sideeffect "lfence", "~{memory}"()
  ret void
}
""")
