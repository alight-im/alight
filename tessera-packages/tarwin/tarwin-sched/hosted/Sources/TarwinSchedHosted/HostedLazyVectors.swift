import TarwinArchHostedMachine
import TarwinSched

// The hosted frame machine's lazy SVE/SME/AMX state as the scheduler's
// machine boundary (Tarwin.md section 12.10 rule 3). The scheduler owns the
// mask and passes it at every transition; these operations carry that mask
// into the machine's exact register-file moves. Unit numbers have the
// same meaning on both sides, so conversion is by raw value and never by a
// host-platform-dependent table.
extension HostedSchedulerMachine {
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.saveExtendedUnits(forThread: thread, mask: mask)
  }

  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.restoreExtendedUnits(forThread: thread, mask: mask)
  }

  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    guard let hosted = HostedExtendedUnit(rawValue: unit.rawValue) else { return false }
    // Units already in the thread's mask are normally already enabled; the
    // fixed-size pass is a no-op for them. It still admits every unit the
    // scheduler's mask names before confirming the trapping unit.
    for admitted in HostedExtendedUnit.allCases where mask & admitted.bit != 0 {
      guard machine.enableExtendedUnit(admitted, forThread: thread) else { return false }
    }
    return machine.enableExtendedUnit(hosted, forThread: thread)
  }
}
