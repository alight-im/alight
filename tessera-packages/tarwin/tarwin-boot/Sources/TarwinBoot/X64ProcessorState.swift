/// The x64 start states Tarwin can use as final application-processor hold
/// evidence. Architecture code maps unknown, transitional or unavailable
/// evidence to nil before calling the validator.
public enum X64ProcessorStartState: UInt64 {
  case running = 0
  case notStarted = 1
}

/// Validate the §6.6 x64 handoff invariant: the firmware-inventory boot
/// processor is running and every other enabled processor is not started.
/// x64 has no architectural firmware query for this state, so `startState`
/// must come from the boot path's authoritative INIT-SIPI-SIPI or ACPI
/// multiprocessor-wakeup control evidence, interrogated independently for
/// each hardware ID. Cached mutable memory is not evidence.
public func x64ApplicationProcessorsHeld(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  startState: (UInt64) -> X64ProcessorStartState?
) -> Bool {
  guard inventory.count > 0, inventory.count <= FirmwareProcessor.maximumCount,
    bootHardwareID < UInt32.max
  else { return false }
  var foundBoot = false
  for i in inventory.indices {
    let processor = inventory[i]
    guard processor.hardwareID < UInt32.max else { return false }
    for j in 0..<i
    where inventory[j].hardwareID == processor.hardwareID
      || (processor.acpiUID != nil && processor.acpiUID == inventory[j].acpiUID)
    {
      return false
    }
    let boot = processor.hardwareID == bootHardwareID
    guard startState(processor.hardwareID) == (boot ? X64ProcessorStartState.running : .notStarted)
    else { return false }
    if boot {
      guard !foundBoot else { return false }
      foundBoot = true
    }
  }
  return foundBoot
}
