import KCore
import TarwinBoot

// Fixed ACPI PM1 event evidence (ACPI 6.6 §§4.8.3.1 and 5.2.9). The FADT
// tells composition where the optional split event blocks are and which
// fixed-button/RTC capabilities exist. This decoder preserves those facts
// only; fixed register I/O, console-button policy and wake arming belong to
// the architecture power port and machine composition.

/// Why fixed ACPI PM1 event evidence was not usable.
public enum FixedAcpiPowerEventFailure: UInt8, Equatable, Sendable, Error {
  /// The FADT header, stated length, checksum, explicit reserved byte or
  /// hardware-reduced revision contract is malformed.
  case malformed = 1
  /// Legacy or extended PM1 event evidence is absent, partially zero,
  /// misaligned, outside system-memory/system-I/O space or outside ACPI's
  /// byte/word access contract.
  case malformedPowerEvent = 2
  /// Legacy or extended general-purpose event evidence is partially
  /// described, has an odd or missing length, is outside
  /// system-memory/system-I/O space or outside ACPI's byte/word access
  /// contract, or states a GPE1 base for a GPE1 block that does not exist.
  case malformedGeneralPurposeEvent = 3
}

/// The legacy and extended forms of one PM1 event block.
///
/// ACPI prefers a nonzero usable extended address over the legacy 32-bit
/// system-port field. Whether a nonzero extended address is usable belongs to
/// machine composition, so both forms remain exact evidence here.
/// `byteLength` is the shared PM1_EVT_LEN value; its first half is the status
/// register and its second half is the enable register.
public struct FixedAcpiPowerEventBlock: Equatable, Sendable {
  public let legacyPort: UInt32
  public let extended: FixedAcpiGenericAddress?
  public let byteLength: UInt8

  public init(legacyPort: UInt32, extended: FixedAcpiGenericAddress?, byteLength: UInt8) {
    self.legacyPort = legacyPort
    self.extended = extended
    self.byteLength = byteLength
  }

  /// Bytes in each of the status and enable halves.
  public var halfByteLength: UInt8 { byteLength / 2 }

  /// Byte offset from the block base to the enable register.
  public var enableByteOffset: UInt8 { halfByteLength }
}

/// The legacy and extended forms of one general-purpose event block.
///
/// Unlike the partitioned PM1 event registers, a GPE block is one contiguous
/// byte range whose first half is the sticky status of its general-purpose
/// events and whose second half is their enables; each bit of either half is
/// one event. The legacy 32-bit field and the extended GAS describe the same
/// block base, and ACPI prefers a nonzero usable extended address. GPE
/// registers are byte wide, so no fixed alignment is part of the evidence
/// contract. `byteLength` is the block's whole length in bytes; a zero
/// length means the block does not exist and is never decoded into this
/// form.
public struct FixedAcpiGPEBlock: Equatable, Sendable {
  public let legacyPort: UInt32
  public let extended: FixedAcpiGenericAddress?
  public let byteLength: UInt8

  public init(legacyPort: UInt32, extended: FixedAcpiGenericAddress?, byteLength: UInt8) {
    self.legacyPort = legacyPort
    self.extended = extended
    self.byteLength = byteLength
  }

  /// Bytes in each of the status and enable halves.
  public var halfByteLength: UInt8 { byteLength / 2 }

  /// Byte offset from the block base to the enable half.
  public var enableByteOffset: UInt8 { halfByteLength }

  /// The number of general-purpose events this block carries.
  public var eventCount: UInt16 { UInt16(halfByteLength) * 8 }
}

/// The FADT's fixed general-purpose event evidence.
///
/// GPE0's events are numbered from zero in the `\_GPE` number space and
/// GPE1's from `gpe1Base`, so `_PRW` bit numbers and `_SWS` indexes decode
/// against these lengths and the base. Either block may be absent; a machine
/// without either fixed block still has whatever namespace GPE block devices
/// describe, which this evidence does not cover.
public struct FixedAcpiGPEEvidence: Equatable, Sendable {
  public let gpe0: FixedAcpiGPEBlock?
  public let gpe1: FixedAcpiGPEBlock?
  /// The GPE number the GPE1 block's first event carries, per the FADT.
  /// Zero when no GPE1 block exists.
  public let gpe1Base: UInt8

  public init(gpe0: FixedAcpiGPEBlock?, gpe1: FixedAcpiGPEBlock?, gpe1Base: UInt8) {
    self.gpe0 = gpe0
    self.gpe1 = gpe1
    self.gpe1Base = gpe1Base
  }
}

/// The FADT's fixed PM1 event and fixed-feature evidence.
///
/// The positive fixed-hardware booleans are the inverse of the FADT's raw
/// PWR_BUTTON/SLP_BUTTON/FIX_RTC flag senses. They do not by themselves mean
/// composition must use fixed hardware: a PNP0C0C/PNP0C0E namespace device
/// selects the control-method programming model independent of the flag.
public struct FixedAcpiPowerEventEvidence: Equatable, Sendable {
  public let revision: UInt8
  public let hardwareReduced: Bool
  public let powerButtonFixedHardware: Bool
  public let sleepButtonFixedHardware: Bool
  public let rtcWakeFixedStatus: Bool
  public let rtcWakeFromS4: Bool
  public let pciExpressWake: Bool
  public let rtcS4StatusValid: Bool
  public let pm1aEvent: FixedAcpiPowerEventBlock?
  public let pm1bEvent: FixedAcpiPowerEventBlock?
  public let generalPurposeEvents: FixedAcpiGPEEvidence

  public init(
    revision: UInt8, hardwareReduced: Bool,
    powerButtonFixedHardware: Bool, sleepButtonFixedHardware: Bool,
    rtcWakeFixedStatus: Bool, rtcWakeFromS4: Bool,
    pciExpressWake: Bool, rtcS4StatusValid: Bool,
    pm1aEvent: FixedAcpiPowerEventBlock?, pm1bEvent: FixedAcpiPowerEventBlock?,
    generalPurposeEvents: FixedAcpiGPEEvidence
  ) {
    self.revision = revision
    self.hardwareReduced = hardwareReduced
    self.powerButtonFixedHardware = powerButtonFixedHardware
    self.sleepButtonFixedHardware = sleepButtonFixedHardware
    self.rtcWakeFixedStatus = rtcWakeFixedStatus
    self.rtcWakeFromS4 = rtcWakeFromS4
    self.pciExpressWake = pciExpressWake
    self.rtcS4StatusValid = rtcS4StatusValid
    self.pm1aEvent = pm1aEvent
    self.pm1bEvent = pm1bEvent
    self.generalPurposeEvents = generalPurposeEvents
  }
}

private func fixedAcpiPowerEventChecksum<Table: ByteSource>(_ table: Table, length: UInt64) -> Bool {
  var sum: UInt8 = 0
  var at: UInt64 = 0
  while at < length {
    sum &+= table.byteAt(at)
    at += 1
  }
  return sum == 0
}

private func fixedAcpiPowerEventGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> FixedAcpiGenericAddress {
  FixedAcpiGenericAddress(
    space: table.byteAt(offset),
    bitWidth: table.byteAt(offset + 1),
    bitOffset: table.byteAt(offset + 2),
    accessSize: table.byteAt(offset + 3),
    address: little(table, at: offset + 4, bytes: 8))
}

private func fixedAcpiPowerEventGASIsZero(_ gas: FixedAcpiGenericAddress) -> Bool {
  gas.space == 0 && gas.bitWidth == 0 && gas.bitOffset == 0 && gas.accessSize == 0
    && gas.address == 0
}

private func fixedAcpiOptionalPowerEventGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> Result<FixedAcpiGenericAddress?, FixedAcpiPowerEventFailure> {
  let gas = fixedAcpiPowerEventGAS(table, at: offset)
  if fixedAcpiPowerEventGASIsZero(gas) { return .success(nil) }
  guard gas.address != 0, (gas.address & 3) == 0, gas.bitWidth != 0, gas.bitOffset == 0,
    gas.accessSize <= 2, gas.space == 0 || gas.space == 1
  else { return .failure(.malformedPowerEvent) }
  return .success(gas)
}

/// One optional extended GPE block address. GPE registers are byte wide and
/// ACPI places no alignment contract on the block base, so the byte/word
/// access grouping is validated without the PM1 alignment rule.
private func fixedAcpiOptionalGPEGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> Result<FixedAcpiGenericAddress?, FixedAcpiPowerEventFailure> {
  let gas = fixedAcpiPowerEventGAS(table, at: offset)
  if fixedAcpiPowerEventGASIsZero(gas) { return .success(nil) }
  guard gas.address != 0, gas.bitWidth != 0, gas.bitOffset == 0,
    gas.accessSize <= 2, gas.space == 0 || gas.space == 1
  else { return .failure(.malformedGeneralPurposeEvent) }
  return .success(gas)
}

/// Decode one fixed GPE block's legacy/extended evidence. A block exists
/// exactly when its FADT length byte is nonzero; the length must then be
/// even because the block is defined as equal status and enable halves, and
/// some address form must describe it. A zero length with either address
/// form present is a partially described block, as malformed as a described
/// block with no length.
private func fixedAcpiGPEBlock(
  legacyPort: UInt32, extended: FixedAcpiGenericAddress?, byteLength: UInt8
) -> Result<FixedAcpiGPEBlock?, FixedAcpiPowerEventFailure> {
  if byteLength == 0 {
    guard legacyPort == 0, extended == nil else {
      return .failure(.malformedGeneralPurposeEvent)
    }
    return .success(nil)
  }
  guard byteLength & 1 == 0 else { return .failure(.malformedGeneralPurposeEvent) }
  guard legacyPort != 0 || extended != nil else {
    return .failure(.malformedGeneralPurposeEvent)
  }
  return .success(
    FixedAcpiGPEBlock(legacyPort: legacyPort, extended: extended, byteLength: byteLength))
}

/// Decode the FADT's fixed PM1 and general-purpose event evidence.
///
/// The table header, stated length, checksum and reserved byte validate
/// before any field is read. Hardware-reduced ACPI ignores the fixed event
/// blocks exactly as ACPI directs. On a legacy machine PM1_EVT_LEN must be
/// an even value of at least four because the block is defined as equal
/// status and enable halves; PM1a is required, PM1b is optional, every
/// described base must be 32-bit aligned, and extended addresses are limited
/// to system memory or system I/O with byte/word access. A partially zero or
/// malformed optional extended register is evidence of malformed firmware,
/// not a request to reinterpret it.
///
/// The fixed GPE blocks are optional in both directions: a nonzero length is
/// even because the block is equal status and enable halves and must carry
/// some address form, while either address form without a length is a
/// partially described block. GPE1_BASE belongs to a present GPE1 block and
/// is otherwise zero, as ACPI states. The decoder preserves both blocks
/// exactly; it does not decide whether an extended address is usable,
/// interpret the event numbering beyond the stated base, or touch the
/// namespace GPE block devices firmware may also describe.
public func fixedAcpiPowerEvents<Table: ByteSource>(
  _ table: Table
) -> Result<FixedAcpiPowerEventEvidence, FixedAcpiPowerEventFailure> {
  let size = table.byteCount()
  guard size >= 116, little(table, at: 0, bytes: 4) == 0x5043_4146 else {
    return .failure(.malformed)
  }
  let length = little(table, at: 4, bytes: 4)
  guard length >= 116, length <= size, table.byteAt(111) == 0,
    fixedAcpiPowerEventChecksum(table, length: length)
  else { return .failure(.malformed) }

  let revision = table.byteAt(8)
  let flags = little(table, at: 112, bytes: 4)
  let hardwareReduced = flags & (1 << 20) != 0
  guard !hardwareReduced || revision >= 5 else { return .failure(.malformed) }

  var pm1a: FixedAcpiPowerEventBlock? = nil
  var pm1b: FixedAcpiPowerEventBlock? = nil
  if !hardwareReduced {
    let byteLength = table.byteAt(88)
    guard byteLength >= 4, byteLength & 1 == 0 else { return .failure(.malformedPowerEvent) }
    let legacyA = UInt32(little(table, at: 56, bytes: 4))
    let legacyB = UInt32(little(table, at: 60, bytes: 4))
    var extendedA: FixedAcpiGenericAddress? = nil
    var extendedB: FixedAcpiGenericAddress? = nil
    if length >= 160 {
      switch fixedAcpiOptionalPowerEventGAS(table, at: 148) {
      case .success(let gas): extendedA = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    if length >= 172 {
      switch fixedAcpiOptionalPowerEventGAS(table, at: 160) {
      case .success(let gas): extendedB = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    guard legacyA != 0 else { return .failure(.malformedPowerEvent) }
    guard (legacyA & 3) == 0, legacyB == 0 || (legacyB & 3) == 0 else {
      return .failure(.malformedPowerEvent)
    }
    pm1a = FixedAcpiPowerEventBlock(
      legacyPort: legacyA, extended: extendedA, byteLength: byteLength)
    if legacyB != 0 || extendedB != nil {
      pm1b = FixedAcpiPowerEventBlock(
        legacyPort: legacyB, extended: extendedB, byteLength: byteLength)
    }
  }

  var gpe0: FixedAcpiGPEBlock? = nil
  var gpe1: FixedAcpiGPEBlock? = nil
  var gpe1Base = UInt8(0)
  if !hardwareReduced {
    let length0 = table.byteAt(92)
    let length1 = table.byteAt(93)
    let legacyGPE0 = UInt32(little(table, at: 80, bytes: 4))
    let legacyGPE1 = UInt32(little(table, at: 84, bytes: 4))
    var extendedGPE0: FixedAcpiGenericAddress? = nil
    var extendedGPE1: FixedAcpiGenericAddress? = nil
    if length >= 232 {
      switch fixedAcpiOptionalGPEGAS(table, at: 220) {
      case .success(let gas): extendedGPE0 = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    if length >= 244 {
      switch fixedAcpiOptionalGPEGAS(table, at: 232) {
      case .success(let gas): extendedGPE1 = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    switch fixedAcpiGPEBlock(
      legacyPort: legacyGPE0, extended: extendedGPE0, byteLength: length0)
    {
    case .success(let block): gpe0 = block
    case .failure(let failure): return .failure(failure)
    }
    switch fixedAcpiGPEBlock(
      legacyPort: legacyGPE1, extended: extendedGPE1, byteLength: length1)
    {
    case .success(let block): gpe1 = block
    case .failure(let failure): return .failure(failure)
    }
    let base = table.byteAt(94)
    // ACPI states GPE1_BASE is zero when no GPE1 block exists; a nonzero
    // base for absent events is a partially described block.
    if gpe1 != nil {
      gpe1Base = base
    } else if base != 0 {
      return .failure(.malformedGeneralPurposeEvent)
    }
  }

  return .success(
    FixedAcpiPowerEventEvidence(
      revision: revision, hardwareReduced: hardwareReduced,
      powerButtonFixedHardware: flags & (1 << 4) == 0,
      sleepButtonFixedHardware: flags & (1 << 5) == 0,
      rtcWakeFixedStatus: flags & (1 << 6) == 0,
      rtcWakeFromS4: flags & (1 << 7) != 0,
      pciExpressWake: flags & (1 << 14) != 0,
      rtcS4StatusValid: flags & (1 << 16) != 0,
      pm1aEvent: pm1a, pm1bEvent: pm1b,
      generalPurposeEvents: FixedAcpiGPEEvidence(gpe0: gpe0, gpe1: gpe1, gpe1Base: gpe1Base)))
}
