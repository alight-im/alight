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

  public init(
    revision: UInt8, hardwareReduced: Bool,
    powerButtonFixedHardware: Bool, sleepButtonFixedHardware: Bool,
    rtcWakeFixedStatus: Bool, rtcWakeFromS4: Bool,
    pciExpressWake: Bool, rtcS4StatusValid: Bool,
    pm1aEvent: FixedAcpiPowerEventBlock?, pm1bEvent: FixedAcpiPowerEventBlock?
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

/// Decode the FADT's fixed PM1 event evidence.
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

  return .success(
    FixedAcpiPowerEventEvidence(
      revision: revision, hardwareReduced: hardwareReduced,
      powerButtonFixedHardware: flags & (1 << 4) == 0,
      sleepButtonFixedHardware: flags & (1 << 5) == 0,
      rtcWakeFixedStatus: flags & (1 << 6) == 0,
      rtcWakeFromS4: flags & (1 << 7) != 0,
      pciExpressWake: flags & (1 << 14) != 0,
      rtcS4StatusValid: flags & (1 << 16) != 0,
      pm1aEvent: pm1a, pm1bEvent: pm1b))
}
