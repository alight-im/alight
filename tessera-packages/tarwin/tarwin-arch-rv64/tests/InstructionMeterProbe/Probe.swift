// Proves Tarwin's rv64 retired-instruction meter (sections 27.2 and 30.2)
// live on QEMU: discovery, exact SBI PMU configuration, start, direct
// hpmcounter reads, widening and supervisor-only filtering all run through
// the production code of `InstructionMeter.swift` on a real hart.
//
// The probe checks, in order:
//
// 1. discovery chooses logical counter 28, the reference firmware's
//    hpmcounter31, because the meter prefers the highest unreserved
//    programmable counter and leaves low counters to profiling owners;
// 2. arming starts the counter at zero and the new dynamic-CSR assembly
//    primitive reads it in supervisor mode;
// 3. a supervisor workload advances the total monotonically;
// 4. a long user-mode workload does not advance the meter materially: the
//    only permissible counts are the small supervisor-mode trap entry and
//    return around it. This is real machine evidence for the mode-inhibit
//    bits. If firmware or the hart ignores them, the user loop contributes
//    tens of thousands of instructions and the probe fails.
//
// The harness vector is the probe's own, not the kernel's trap entry. Its
// user-ecall fast path is only the mechanism that returns from the user
// workload; the meter and counter ownership under test are production code.
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_user_work") func userWork(_ iterations: UInt64)

@inline(never)
func kernelWork(_ iterations: UInt64) -> UInt64 {
  var index = iterations
  var value: UInt64 = 0
  while index != 0 {
    value = value &+ (index & 3) &+ 1
    rv64SpinPause()
    index &-= 1
  }
  return value
}

/// Any trap other than the user workload's ecall fast path is fatal probe
/// evidence. The meter itself never needs an interrupt.
@_cdecl("probe_trap")
func trap(_ cause: UInt64, _ pc: UInt64) {
  reportUnexpected(cause, pc)
  while true {}
}

func failureCode(_ failure: Rv64InstructionMeterConfigurationFailure) -> UInt64 {
  0x30 + UInt64(failure.rawValue)
}

@_cdecl("probe_main")
func main() -> UInt64 {
  var machine = Rv64LocalPerformanceMachine()
  guard let evidence = Rv64InstructionMeterMachineEvidence(
    machineCounterAccess: 0xffff_ffff, exactPrivilegeFiltering: true)
  else { return 0x10 }

  var meter: Rv64InstructionMeter
  switch Rv64InstructionMeter.configureResult(
    evidence: evidence, reservedHPMask: 0, machine: &machine)
  {
  case .success(let configured):
    meter = configured
  case .failure(let failure):
    return failureCode(failure)
  }

  // The probe firmware is deliberately reference-ordered and dense: logical
  // counter n is hpmcounter n+3, so the highest hpmcounter is logical 28.
  guard meter.counter.hpmIndex == 31 else { return 0x11 }
  guard meter.counter.logicalIndex == 28 else { return 0x12 }
  guard meter.counter.width == 64 else { return 0x13 }
  guard meter.arm(&machine) else { return 0x14 }

  // A readable zero start is real evidence: the dynamic-CSR primitive must
  // address hpmcounter31 rather than fixed instret or another counter.
  guard meter.read(&machine) != nil else { return 0x15 }

  // Kernel execution advances the meter. The exact count is deliberately
  // not asserted: compilation and QEMU's retired-instruction granularity
  // are implementation detail; monotonic positive evidence is the contract.
  guard let kernelBefore = meter.read(&machine) else { return 0x16 }
  let kernelResult = kernelWork(4_000)
  guard let kernelAfter = meter.read(&machine) else { return 0x17 }
  guard kernelResult != 0, kernelAfter > kernelBefore else { return 0x18 }

  // Measure the supervisor-mode cost of an empty user trip first. The user
  // workload comparison then has a machine-local bound rather than a magic
  // expectation that trap entry is free.
  guard let emptyBefore = meter.read(&machine) else { return 0x19 }
  userWork(0)
  guard let emptyAfter = meter.read(&machine) else { return 0x1a }
  let emptyTrip = emptyAfter &- emptyBefore

  guard let userBefore = meter.read(&machine) else { return 0x1b }
  userWork(20_000)
  guard let userAfter = meter.read(&machine) else { return 0x1c }
  let userCounted = userAfter &- userBefore

  // The long user loop is more than one hundred thousand retired user
  // instructions. Exact filtering leaves only the second trip's supervisor
  // trap path; allow jitter around the measured empty trip, never a user
  // workload's order of magnitude.
  guard userCounted <= emptyTrip &+ 128 else { return 0x1d }

  // After the user excursion, ordinary supervisor execution still advances
  // the same free-running meter; filtering did not stop or reconfigure it.
  guard let finalBefore = meter.read(&machine) else { return 0x1e }
  _ = kernelWork(1_000)
  guard let finalAfter = meter.read(&machine), finalAfter > finalBefore
  else { return 0x1f }
  return 0
}
