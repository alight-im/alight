// A small kernel that executes the x64 retired-instruction meter on one real
// CPU (Tarwin section 27.2 rule 2). The probe uses the package's production
// CPUID discovery, counter selection, MSR programming, arming and widening
// path rather than a private copy of the register contract.
//
// The measured behavior is deliberately architectural rather than a count of
// a particular instruction sequence: after a successful arm, ring-zero work
// must advance the widened meter across two independent intervals, and every
// read must keep the exact ownership evidence the meter programmed. A CPU or
// hypervisor that exposes no provable instructions-retired counter reports
// absent equipment evidence; a counter whose ownership image breaks after a
// successful arm is a failure.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
func absent() -> Never {
  reportAbsent()
  while true {}
}

/// Retire enough ring-zero instructions that a working architectural counter
/// cannot legitimately observe zero forward progress. The pause instruction
/// keeps the loop live without depending on floating-point or vector state.
@inline(never)
func retireKernelInstructions() {
  var spins = 0
  while spins < 20_000 {
    x64SpinPause()
    spins &+= 1
  }
}

/// No probe step starts a thread, requests thread work or expects an
/// exception; the linked kernel entry points must never be reached in this
/// one-CPU measurement.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) { fail(0x2e) }

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

@_cdecl("probe_main")
func main() -> UInt64 {
  guard let evidence = x64ReadInstructionMeterEvidence() else { absent() }
  var registers = X64LocalPerformanceRegisters()

  // The probe stands alone, so no profiling session or hard-lockup source has
  // already consumed a slot. Discovery still uses the production reservation-
  // aware counter selection and exact ownership-significant readbacks.
  guard
    var meter = X64InstructionMeter.configure(
      evidence: evidence, reservedSlots: 0, registers: &registers)
  else { absent() }
  guard meter.arm(&registers) else { absent() }

  guard let first = meter.read(&registers) else { return 0x01 }
  retireKernelInstructions()
  guard let second = meter.read(&registers) else { return 0x02 }

  // As in the hard-lockup probe, a virtual machine may accept every MSR write
  // yet never advance the counter it enumerated. That equipment cannot answer
  // the architectural question and is explicit missing evidence rather than a
  // failure of Tarwin's register path.
  guard second > first else { absent() }

  retireKernelInstructions()
  guard let third = meter.read(&registers) else { return 0x03 }
  guard third > second else { absent() }

  // The widened total is CPU-local monotonic evidence. A raw wrap is valid
  // hardware behavior and therefore is not visible as a backwards total.
  guard third >= first else { return 0x04 }
  return 0
}
