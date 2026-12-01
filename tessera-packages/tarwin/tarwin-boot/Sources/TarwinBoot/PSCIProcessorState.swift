/// The power states Tarwin can use as final PSCI affinity evidence. Architecture
/// code maps errors, unknown values and transitional states to nil before
/// calling the validator.
public enum PSCIProcessorPowerState: UInt64 {
  case on = 0
  case off = 1
}

/// Validate the packed version returned by PSCI_VERSION against Tarwin's
/// mandatory PSCI 1.1 floor. Bit 31 is reserved in the SMC64 return value;
/// accepting it would let an error-like or malformed response masquerade as a
/// high future version.
public func validTarwinPSCIVersion(_ packed: UInt32) -> Bool {
  guard packed & 0x8000_0000 == 0 else { return false }
  let major = packed >> 16
  let minor = packed & 0xffff
  return major > 1 || (major == 1 && minor >= 1)
}

/// Validate the §6.6 aarch64 handoff invariant from fresh PSCI affinity
/// evidence: the MPIDR-matched boot CPU is on and every other firmware-enabled
/// CPU is off. `powerState` must interrogate firmware independently for each
/// hardware ID; a cached answer from mutable memory is not evidence. This
/// function does not encode or issue AFFINITY_INFO64 itself.
public func psciSecondaryCPUsHeld(
  inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64,
  powerState: (UInt64) -> PSCIProcessorPowerState?
) -> Bool {
  guard inventory.count > 0, inventory.count <= FirmwareProcessor.maximumCount,
    bootHardwareID & ~UInt64(0xff00_ffffff) == 0
  else { return false }
  var foundBoot = false
  for i in inventory.indices {
    let processor = inventory[i]
    guard processor.hardwareID & ~UInt64(0xff00_ffffff) == 0 else { return false }
    for j in 0..<i
    where inventory[j].hardwareID == processor.hardwareID
      || (processor.acpiUID != nil && processor.acpiUID == inventory[j].acpiUID)
    {
      return false
    }
    let boot = processor.hardwareID == bootHardwareID
    guard powerState(processor.hardwareID) == (boot ? PSCIProcessorPowerState.on : .off)
    else { return false }
    if boot {
      guard !foundBoot else { return false }
      foundBoot = true
    }
  }
  return foundBoot
}
