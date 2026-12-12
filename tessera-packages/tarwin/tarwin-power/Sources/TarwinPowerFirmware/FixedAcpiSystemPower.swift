import KCore
import TarwinBoot

// Fixed ACPI terminal-power evidence (ACPI 6.5 §5.2.9). This decoder reads
// only the FADT facts needed to construct a machine's reset and S5 primitive:
// the reset register, the hardware-reduced sleep-control register and the
// legacy PM1 control blocks. It does not invoke `_S5`, `_PTS`, `_TTS` or any
// register write; those belong to the ACPI system-power surface and the
// architecture port.

/// Why fixed ACPI terminal-power evidence was not usable.
public enum FixedAcpiSystemPowerFailure: UInt8, Equatable, Sendable, Error {
  /// The FADT header, stated length, checksum or explicit reserved byte is
  /// malformed, or required legacy PM1 evidence is absent or inconsistent.
  case malformed = 1
  /// RESET_REG_SUP is set but RESET_REG is absent or violates ACPI's space,
  /// width, offset or PCI device/function-number contract.
  case malformedResetRegister = 2
  /// SLEEP_CONTROL_REG violates ACPI's space, width, offset or PCI
  /// device/function-number contract or is a partially zero optional register.
  case malformedSleepControlRegister = 3
  /// SLEEP_STATUS_REG violates ACPI's space, width, offset or PCI
  /// device/function-number contract, is a partially zero optional register,
  /// or exactly one of the hardware-reduced sleep register pair is present.
  case malformedSleepStatusRegister = 4
  /// A PM1 control-block address is partially zero, misaligned, outside the
  /// system-memory/system-I/O spaces ACPI gives that register grouping, or
  /// wider than its byte/word access contract.
  case malformedPowerControl = 4
}

/// One raw ACPI Generic Address Structure. The fields are preserved exactly;
/// each consumer applies the contract of the register the structure names.
public struct FixedAcpiGenericAddress: Equatable, Sendable {
  public let space: UInt8
  public let bitWidth: UInt8
  public let bitOffset: UInt8
  public let accessSize: UInt8
  public let address: UInt64

  public init(space: UInt8, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8, address: UInt64) {
    self.space = space
    self.bitWidth = bitWidth
    self.bitOffset = bitOffset
    self.accessSize = accessSize
    self.address = address
  }
}

/// The legacy and extended forms of one PM1 control block.
///
/// ACPI prefers a nonzero usable extended address over the legacy 32-bit
/// system-port field. Whether a nonzero extended address is usable belongs to
/// machine composition, so both forms remain exact evidence here. `byteLength`
/// is the shared PM1_CNT_LEN value and is always at least two in validated
/// non-hardware-reduced evidence.
public struct FixedAcpiPowerControlBlock: Equatable, Sendable {
  public let legacyPort: UInt32
  public let extended: FixedAcpiGenericAddress?
  public let byteLength: UInt8

  public init(legacyPort: UInt32, extended: FixedAcpiGenericAddress?, byteLength: UInt8) {
    self.legacyPort = legacyPort
    self.extended = extended
    self.byteLength = byteLength
  }
}

/// The FADT's terminal-power register evidence.
///
/// On hardware-reduced ACPI the legacy PM1 rows are ignored exactly as ACPI
/// directs. On a legacy machine `pm1aControl` is required; `pm1bControl` is
/// optional. Reset evidence is present only when RESET_REG_SUP is set.
public struct FixedAcpiSystemPowerEvidence: Equatable, Sendable {
  public let revision: UInt8
  public let hardwareReduced: Bool
  public let resetRegister: FixedAcpiGenericAddress?
  public let resetValue: UInt8?
  public let sleepControlRegister: FixedAcpiGenericAddress?
  public let sleepStatusRegister: FixedAcpiGenericAddress?
  public let pm1aControl: FixedAcpiPowerControlBlock?
  public let pm1bControl: FixedAcpiPowerControlBlock?

  public init(
    revision: UInt8, hardwareReduced: Bool,
    resetRegister: FixedAcpiGenericAddress?, resetValue: UInt8?,
    sleepControlRegister: FixedAcpiGenericAddress?,
    sleepStatusRegister: FixedAcpiGenericAddress?,
    pm1aControl: FixedAcpiPowerControlBlock?, pm1bControl: FixedAcpiPowerControlBlock?
  ) {
    self.revision = revision
    self.hardwareReduced = hardwareReduced
    self.resetRegister = resetRegister
    self.resetValue = resetValue
    self.sleepControlRegister = sleepControlRegister
    self.sleepStatusRegister = sleepStatusRegister
    self.pm1aControl = pm1aControl
    self.pm1bControl = pm1bControl
  }
}

private func fixedAcpiChecksum<Table: ByteSource>(_ table: Table, length: UInt64) -> Bool {
  var sum: UInt8 = 0
  var at: UInt64 = 0
  while at < length {
    sum &+= table.byteAt(at)
    at += 1
  }
  return sum == 0
}

private func fixedAcpiGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> FixedAcpiGenericAddress {
  FixedAcpiGenericAddress(
    space: table.byteAt(offset),
    bitWidth: table.byteAt(offset + 1),
    bitOffset: table.byteAt(offset + 2),
    accessSize: table.byteAt(offset + 3),
    address: little(table, at: offset + 4, bytes: 8))
}

private func fixedAcpiGASIsZero(_ gas: FixedAcpiGenericAddress) -> Bool {
  gas.space == 0 && gas.bitWidth == 0 && gas.bitOffset == 0 && gas.accessSize == 0
    && gas.address == 0
}

private func fixedAcpiByteRegisterValid(
  _ gas: FixedAcpiGenericAddress, pciConfiguration: Bool
) -> Bool {
  guard gas.bitWidth == 8, gas.bitOffset == 0 else { return false }
  if gas.space == 0 || gas.space == 1 { return true }
  // PCI-configuration GAS addresses have a zero reserved highest word and
  // implicitly name PCI segment group zero, bus zero (ACPI 6.5 table 5.2).
  // The two middle words are a PCI device and function number, so values
  // outside their five-bit and three-bit hardware vocabularies are malformed.
  guard pciConfiguration, gas.space == 2, gas.address >> 48 == 0 else { return false }
  let device = (gas.address >> 32) & 0xffff
  let function = (gas.address >> 16) & 0xffff
  return device <= 31 && function <= 7
}

private func fixedAcpiOptionalGAS<Table: ByteSource>(
  _ table: Table, at offset: UInt64
) -> Result<FixedAcpiGenericAddress?, FixedAcpiSystemPowerFailure> {
  let gas = fixedAcpiGAS(table, at: offset)
  if fixedAcpiGASIsZero(gas) { return .success(nil) }
  guard gas.address != 0, (gas.address & 3) == 0, gas.accessSize <= 2,
    gas.space == 0 || gas.space == 1
  else {
    return .failure(.malformedPowerControl)
  }
  return .success(gas)
}

/// Decode the FADT's terminal-power evidence.
///
/// The table's signature, stated length, checksum and reserved byte are
/// validated before any field is read. RESET_REG is decoded only when flag
/// bit ten says it is supported; a supported reset register must use system
/// memory, system I/O or bus-zero PCI configuration space with in-range
/// device/function numbers, be eight bits wide and have no bit offset, as
/// ACPI requires. Hardware-reduced sleep control
/// has the same width and offset contract. Legacy PM1 control is required on
/// a non-hardware-reduced machine, PM1_CNT_LEN must be at least two, and the
/// extended block is preferred by composition only when it is nonzero and
/// usable. Partially zero or misaligned PM1 control fields, an access size
/// outside ACPI's byte/word PM1-control contract, or an extended address
/// outside the grouping's system-memory/system-I/O spaces, are malformed
/// rather than being silently reinterpreted.
public func fixedAcpiSystemPower<Table: ByteSource>(
  _ table: Table
) -> Result<FixedAcpiSystemPowerEvidence, FixedAcpiSystemPowerFailure> {
  let size = table.byteCount()
  guard size >= 116, little(table, at: 0, bytes: 4) == 0x5043_4146 else {
    return .failure(.malformed)
  }
  let length = little(table, at: 4, bytes: 4)
  guard length >= 116, length <= size, table.byteAt(111) == 0,
    fixedAcpiChecksum(table, length: length)
  else { return .failure(.malformed) }

  let revision = table.byteAt(8)
  let flags = little(table, at: 112, bytes: 4)
  let hardwareReduced = flags & (1 << 20) != 0
  // Hardware-reduced ACPI is defined only for revision five and later FADTs.
  guard !hardwareReduced || revision >= 5 else { return .failure(.malformed) }

  var resetRegister: FixedAcpiGenericAddress? = nil
  var resetValue: UInt8? = nil
  if flags & (1 << 10) != 0 {
    guard length >= 129 else { return .failure(.malformedResetRegister) }
    let gas = fixedAcpiGAS(table, at: 116)
    guard gas.address != 0, fixedAcpiByteRegisterValid(gas, pciConfiguration: true) else {
      return .failure(.malformedResetRegister)
    }
    resetRegister = gas
    resetValue = table.byteAt(128)
  }

  var sleepControl: FixedAcpiGenericAddress? = nil
  var sleepStatus: FixedAcpiGenericAddress? = nil
  if hardwareReduced, length >= 256 {
    let gas = fixedAcpiGAS(table, at: 244)
    if !fixedAcpiGASIsZero(gas) {
      guard gas.address != 0, fixedAcpiByteRegisterValid(gas, pciConfiguration: true)
      else { return .failure(.malformedSleepControlRegister) }
      sleepControl = gas
    }
  }
  if hardwareReduced, length >= 268 {
    let gas = fixedAcpiGAS(table, at: 256)
    if !fixedAcpiGASIsZero(gas) {
      guard gas.address != 0, fixedAcpiByteRegisterValid(gas, pciConfiguration: true)
      else { return .failure(.malformedSleepStatusRegister) }
      sleepStatus = gas
    }
  }
  // ACPI's hardware-reduced sleep register model is one pair: a machine
  // whose firmware implements sleeping states carries both the control and
  // the status register, because the control write is meaningless without
  // the WAK_STS readback and the readback without the entry. Exactly one
  // present is inconsistent firmware, not a machine with half an interface.
  if hardwareReduced, (sleepControl == nil) != (sleepStatus == nil) {
    return .failure(.malformedSleepStatusRegister)
  }

  var pm1a: FixedAcpiPowerControlBlock? = nil
  var pm1b: FixedAcpiPowerControlBlock? = nil
  if !hardwareReduced {
    let byteLength = table.byteAt(89)
    guard byteLength >= 2 else { return .failure(.malformed) }
    let legacyA = UInt32(little(table, at: 64, bytes: 4))
    let legacyB = UInt32(little(table, at: 68, bytes: 4))
    var extendedA: FixedAcpiGenericAddress? = nil
    var extendedB: FixedAcpiGenericAddress? = nil
    if length >= 184 {
      switch fixedAcpiOptionalGAS(table, at: 172) {
      case .success(let gas): extendedA = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    if length >= 196 {
      switch fixedAcpiOptionalGAS(table, at: 184) {
      case .success(let gas): extendedB = gas
      case .failure(let failure): return .failure(failure)
      }
    }
    // PM1a_CNT_BLK is a required legacy field even when a usable extended
    // address supersedes it. ACPI requires every implemented PM1 control
    // grouping base to be 32-bit aligned. Only optional PM1b may be absent.
    guard legacyA != 0 else { return .failure(.malformed) }
    guard (legacyA & 3) == 0, legacyB == 0 || (legacyB & 3) == 0 else {
      return .failure(.malformedPowerControl)
    }
    pm1a = FixedAcpiPowerControlBlock(
      legacyPort: legacyA, extended: extendedA, byteLength: byteLength)
    if legacyB != 0 || extendedB != nil {
      pm1b = FixedAcpiPowerControlBlock(
        legacyPort: legacyB, extended: extendedB, byteLength: byteLength)
    }
  }

  return .success(
    FixedAcpiSystemPowerEvidence(
      revision: revision, hardwareReduced: hardwareReduced,
      resetRegister: resetRegister, resetValue: resetValue,
      sleepControlRegister: sleepControl, sleepStatusRegister: sleepStatus,
      pm1aControl: pm1a, pm1bControl: pm1b))
}
