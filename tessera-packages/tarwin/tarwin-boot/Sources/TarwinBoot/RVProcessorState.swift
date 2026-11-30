/// The HSM states Tarwin can use as final secondary-hold evidence.
/// Architecture code maps errors, unknown values and transitional states to nil.
public enum RVHartPowerState: UInt64 {
  case started = 0
  case stopped = 1
}

/// Validate the §6.6 RV64 handoff invariant from fresh SBI HSM status
/// evidence: the firmware-inventory boot hart is started and every other
/// enabled hart is stopped. The status closure must interrogate HSM
/// independently for each hardware ID; cached mutable memory is not evidence.
public func rvSecondaryHartsHeld(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  hartStatus: (UInt64) -> RVHartPowerState?
) -> Bool {
  guard inventory.count > 0, inventory.count <= FirmwareProcessor.maximumCount,
    bootHardwareID != .max
  else { return false }
  var foundBoot = false
  for i in inventory.indices {
    let processor = inventory[i]
    guard processor.hardwareID != .max else { return false }
    for j in 0..<i
    where inventory[j].hardwareID == processor.hardwareID
      || (processor.acpiUID != nil && processor.acpiUID == inventory[j].acpiUID)
    {
      return false
    }
    let boot = processor.hardwareID == bootHardwareID
    guard hartStatus(processor.hardwareID) == (boot ? RVHartPowerState.started : .stopped)
    else { return false }
    if boot {
      guard !foundBoot else { return false }
      foundBoot = true
    }
  }
  return foundBoot
}
