// Runs TarwinPowerPorts' x64 performance-request port on bare-metal x64.
// CPUID decides which model-specific registers the processor model admits;
// each admitted register is written through the production port, read back
// exactly and restored. A value too wide for the field must be refused
// before the register changes. Hardware-controlled performance states also
// run as the collaborative target the port really composes: desired and
// maximum fields of one register are one exact write, and a maximum-only
// target caps the register without replacing the desired field. A processor
// model with none of the admitted controls, or with a control the machine
// model enumerates but does not implement, reports ABSENT rather than
// failing: QEMU exposes no performance control on several of its CPU models.
//
// Failure numbers are printed by Boot.S as two letters ('a' is 0): the high
// and low four bits of the number.
import TarwinArchX64
import TarwinPower
import TarwinPowerPorts

@_extern(c, "probe_absent") private func probeAbsent()
@_extern(c, "probe_scratch_address") private func scratchAddress() -> UInt64

private func fixed(_ msr: UInt32, width: UInt8, offset: UInt8 = 0) -> PerformanceRegister {
  PerformanceRegister(
    space: PerformanceRegister.fixedHardware, bitWidth: width, bitOffset: offset,
    accessSize: 4, address: UInt64(msr))
}

private func enableMSR(for msr: UInt32) -> UInt32? {
  switch msr {
  case x64PerformanceControlMSR: return 0x1a0
  case x64HardwareRequestMSR: return 0x770
  case x64AMDCollaborativeRequestMSR: return 0xc001_02b1
  default: return nil
  }
}

/// Exercise one admitted MSR through the production port. Returns zero on
/// success, 0xff when firmware has locked the control off, and otherwise a
/// failure number. The target and enable registers are restored after a
/// successful exercise; after a failure the virtual machine exits anyway.
private func exercise(
  msr: UInt32, width: UInt8, offset: UInt8 = 0, features: X64PerformanceFeatures,
  targetMemory: UnsafeMutablePointer<X64PerformanceTarget>,
  targets: UnsafeBufferPointer<X64PerformanceTarget>
) -> UInt64 {
  guard let field = X64PerformanceField(
    fixed(msr, width: width, offset: offset), features: features),
    let mask = field.register.fieldMask
  else { return 4 }
  unsafe targetMemory.pointee = X64PerformanceTarget(desired: field)
  let target = X64PerformanceTarget(desired: field)
  let port = X64PerformancePort(targets: targets)
  guard port.drives(cpu: 0), !port.drives(cpu: 1), !port.drives(cpu: -1),
    !port.request(0, cpu: 1), !port.request(0, cpu: -1)
  else { return 5 }

  let enable = enableMSR(for: msr)
  let oldEnable = enable.map { x64MSR($0) }
  guard x64EnablePerformanceControl(target) else { return 0xff }

  let before = x64MSR(msr)
  let offset = UInt64(field.register.bitOffset)
  let oldControl = (before & mask) >> offset
  let control = oldControl == 0 ? 1 : oldControl - 1

  // CPUID admission is not implementability evidence on every machine
  // model: QEMU can enumerate a performance feature while ignoring its
  // request register. First write the same field directly. If the machine
  // cannot make even that write visible, this register supplies no evidence
  // about the port; restore the original value where restoration is visible.
  guard let direct = field.register.merging(control, into: before) else { return 6 }
  x64WriteMSR(msr, direct)
  guard x64MSR(msr) == direct else {
    x64WriteMSR(msr, before)
    return 0xff
  }
  x64WriteMSR(msr, before)
  guard x64MSR(msr) == before else { return 7 }

  let widthValue = UInt64(width)
  let tooWide: UInt64 = 1 << widthValue
  guard !port.request(tooWide, cpu: 0), x64MSR(msr) == before else { return 8 }

  guard port.request(control, cpu: 0) else { return 9 }
  let expected = (before & ~mask) | (control << offset)
  guard x64MSR(msr) == expected else { return 10 }

  // Restoration is architectural rather than another request: a desired and
  // maximum field need not have held one value before the exercise.
  x64WriteMSR(msr, before)
  guard x64MSR(msr) == before else { return 11 }
  // IA32_PM_ENABLE is architecturally set-once until reset; the other
  // enable registers are reversible and are restored.
  if let enable, let oldEnable, msr != x64HardwareRequestMSR { x64WriteMSR(enable, oldEnable) }
  return 0
}

/// Exercise IA32_HWP_REQUEST as the collaborative target machine firmware
/// describes: desired performance at bits 16...23 and maximum performance
/// at bits 8...15 of the same register. Returns zero on success, 0xff when
/// the machine model does not implement the register, and otherwise a
/// failure number.
private func exerciseCombinedHardwareStates(
  features: X64PerformanceFeatures,
  targetMemory: UnsafeMutablePointer<X64PerformanceTarget>,
  targets: UnsafeBufferPointer<X64PerformanceTarget>
) -> UInt64 {
  let msr = x64HardwareRequestMSR
  guard
    let desired = X64PerformanceField(
      fixed(msr, width: 8, offset: 16), features: features),
    let maximum = X64PerformanceField(
      fixed(msr, width: 8, offset: 8), features: features),
    let desiredMask = desired.register.fieldMask,
    let maximumMask = maximum.register.fieldMask
  else { return 4 }
  unsafe targetMemory.pointee = X64PerformanceTarget(desired: desired, maximum: maximum)
  let target = X64PerformanceTarget(desired: desired, maximum: maximum)
  let port = X64PerformancePort(targets: targets)
  guard port.drives(cpu: 0), !port.drives(cpu: 1), !port.drives(cpu: -1),
    !port.request(0, cpu: 1), !port.request(0, cpu: -1)
  else { return 5 }
  guard x64EnablePerformanceControl(target) else { return 0xff }

  let before = x64MSR(msr)
  let desiredShift = UInt64(desired.register.bitOffset)
  let maximumShift = UInt64(maximum.register.bitOffset)
  let oldDesired = (before & desiredMask) >> desiredShift
  let oldMaximum = (before & maximumMask) >> maximumShift
  var control = (oldDesired + 1) & 0xff
  if control == oldMaximum { control = (control + 1) & 0xff }

  // First prove the machine model can make both fields visible in a direct
  // architectural write. The value differs from both old fields, so a
  // read-back of the old register cannot masquerade as a successful write.
  guard
    let directMaximum = maximum.register.merging(control, into: before),
    let direct = desired.register.merging(control, into: directMaximum)
  else { return 6 }
  x64WriteMSR(msr, direct)
  guard x64MSR(msr) == direct else {
    x64WriteMSR(msr, before)
    return 0xff
  }
  x64WriteMSR(msr, before)
  guard x64MSR(msr) == before else { return 7 }

  // Width validation covers both fields before the one collaborative write.
  guard !port.request(0x100, cpu: 0), x64MSR(msr) == before else { return 8 }

  guard port.request(control, cpu: 0) else { return 9 }
  guard
    let mergedMaximum = maximum.register.merging(control, into: before),
    let expected = desired.register.merging(control, into: mergedMaximum),
    x64MSR(msr) == expected
  else { return 10 }

  // A maximum-only target is driven too: the cap changes while the desired
  // field and every unrelated bit keep their collaborative values.
  let cap = control ^ 0x80
  unsafe targetMemory.pointee = X64PerformanceTarget(desired: nil, maximum: maximum)
  let maximumOnlyPort = X64PerformancePort(targets: targets)
  guard maximumOnlyPort.drives(cpu: 0), maximumOnlyPort.request(cap, cpu: 0),
    let expectedCap = maximum.register.merging(cap, into: expected),
    x64MSR(msr) == expectedCap
  else { return 11 }

  x64WriteMSR(msr, before)
  guard x64MSR(msr) == before else { return 12 }
  return 0
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  guard let scratch = unsafe UnsafeMutableRawPointer(bitPattern: UInt(scratchAddress())),
    UInt(bitPattern: scratch) & 0x3f == 0
  else { return 1 }
  let features = x64ProbePerformanceFeatures()
  guard features.speedStep || features.hardwareStates || features.amdStates
    || features.amdCollaborative
  else {
    probeAbsent()
    while true {}
  }

  let targetMemory = unsafe (scratch + 128).bindMemory(
    to: X64PerformanceTarget.self, capacity: 1)
  unsafe targetMemory.initialize(to: X64PerformanceTarget(desired: nil))
  let targets = UnsafeBufferPointer<X64PerformanceTarget>(start: targetMemory, count: 1)
  var exercised = 0

  if features.speedStep {
    let result = exercise(
      msr: x64PerformanceControlMSR, width: 8, offset: 8, features: features,
      targetMemory: targetMemory, targets: targets)
    if result != 0xff {
      guard result == 0 else { return 0x20 + result }
      exercised += 1
    }
  }
  if features.hardwareStates {
    let result = exercise(
      msr: x64HardwareRequestMSR, width: 8, offset: 16, features: features,
      targetMemory: targetMemory, targets: targets)
    if result != 0xff {
      guard result == 0 else { return 0x30 + result }
      exercised += 1
      let combined = exerciseCombinedHardwareStates(
        features: features, targetMemory: targetMemory, targets: targets)
      if combined != 0xff {
        guard combined == 0 else { return 0x60 + combined }
      }
    }
  }
  if features.amdStates {
    let result = exercise(
      msr: x64AMDStateControlMSR, width: 3, features: features,
      targetMemory: targetMemory, targets: targets)
    if result != 0xff {
      guard result == 0 else { return 0x40 + result }
      exercised += 1
    }
  }
  if features.amdCollaborative {
    let result = exercise(
      msr: x64AMDCollaborativeRequestMSR, width: 8, offset: 16, features: features,
      targetMemory: targetMemory, targets: targets)
    if result != 0xff {
      guard result == 0 else { return 0x50 + result }
      exercised += 1
    }
  }

  if exercised == 0 {
    probeAbsent()
    while true {}
  }
  return 0
}
