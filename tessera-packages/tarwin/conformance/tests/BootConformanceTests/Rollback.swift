import Tarboot
import TarwinBoot
import Testing

@Test func antiRollbackAdmissionRequiresExactPathAndMonotonicFloor() {
  let a = BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 7)

  // Equality with the floor is still a permitted boot; only a version below
  // durable monotonic evidence is rollback refusal.
  #expect(admitBootConfiguration(a, selection: .slot(.a), securityFloor: 7) == .normal(.a))
  #expect(admitBootConfiguration(a, selection: .slot(.a), securityFloor: 8) == .rollback)

  // Absence of counter evidence is not floor zero, and protected-state
  // uncertainty cannot be laundered into an ordinary boot.
  #expect(admitBootConfiguration(a, selection: .slot(.a), securityFloor: nil) == .securityFloorUnavailable)
  #expect(admitBootConfiguration(a, selection: .persistenceUncertain, securityFloor: 0) == .selectionUnavailable)

  // Even a sufficiently new authenticated configuration may boot only from
  // the exact protected path whose bytes were selected and measured.
  #expect(admitBootConfiguration(a, selection: .slot(.b), securityFloor: 0) == .slotMismatch)
  #expect(admitBootConfiguration(a, selection: .recovery, securityFloor: 0) == .slotMismatch)

  let recovery = BootConfiguration(slot: 2, flags: 0, kernelOptions: 0, securityVersion: 7)
  #expect(admitBootConfiguration(recovery, selection: .recovery, securityFloor: 7) == .recovery)
  #expect(admitBootConfiguration(recovery, selection: .recovery, securityFloor: 8) == .rollback)
}
