import KCore
import TarwinBoot

// Fixed ACPI Smart Battery Table evidence (ACPI 6.5 §5.2.14). SBST gives
// Smart Battery systems their machine-specific warning, low and critical
// energy levels because interchangeable batteries cannot carry the platform's
// OEM-designed thresholds. This decoder reads exactly that immutable
// evidence. It does not set batteries to energy mode, aggregate mutable
// charge state or choose the sleeping-state or shutdown action.

/// Why fixed ACPI Smart Battery Table evidence was not usable.
public enum FixedAcpiSmartBatteryTableFailure: UInt8, Equatable, Sendable, Error {
  /// The table signature, fixed revision-one length, revision, checksum or
  /// physical backing extent is malformed.
  case malformed = 1
}

/// The SBST's machine-specific Smart Battery energy thresholds.
///
/// All three values are exact OEM evidence in milliwatt-hours. ACPI explains
/// how warning, low and critical levels are used, but does not permit the
/// decoder to replace, clamp or reorder firmware's numbers. Composition owns
/// battery aggregation and the power-management response.
public struct FixedAcpiSmartBatteryLevels: Equatable, Sendable {
  /// The table revision byte. Validated revision-one evidence always carries
  /// one here.
  public let revision: UInt8
  /// OEM-suggested total battery energy at which the operating system warns
  /// the user, in milliwatt-hours.
  public let warningEnergyMilliwattHours: UInt32
  /// OEM-estimated total battery energy needed to enter a supported sleeping
  /// state, in milliwatt-hours.
  public let lowEnergyMilliwattHours: UInt32
  /// OEM-suggested total battery energy at which emergency shutdown is
  /// required, in milliwatt-hours.
  public let criticalEnergyMilliwattHours: UInt32

  public init(
    revision: UInt8, warningEnergyMilliwattHours: UInt32,
    lowEnergyMilliwattHours: UInt32, criticalEnergyMilliwattHours: UInt32
  ) {
    self.revision = revision
    self.warningEnergyMilliwattHours = warningEnergyMilliwattHours
    self.lowEnergyMilliwattHours = lowEnergyMilliwattHours
    self.criticalEnergyMilliwattHours = criticalEnergyMilliwattHours
  }
}

private func fixedAcpiSmartBatteryChecksum<Table: ByteSource>(
  _ table: Table, length: UInt64
) -> Bool {
  var sum: UInt8 = 0
  var at: UInt64 = 0
  while at < length {
    sum &+= table.byteAt(at)
    at += 1
  }
  return sum == 0
}

/// Decode one fixed ACPI Smart Battery Table.
///
/// Revision one's SBST has exactly the fixed 48-byte form in ACPI. A stated
/// length different from that form, a different revision, a checksum failure
/// or a truncated backing extent is malformed evidence rather than a partial
/// threshold set.
public func fixedAcpiSmartBatteryLevels<Table: ByteSource>(
  _ table: Table
) -> Result<FixedAcpiSmartBatteryLevels, FixedAcpiSmartBatteryTableFailure> {
  guard table.byteCount() >= 48 else { return .failure(.malformed) }
  guard table.byteAt(0) == 0x53, table.byteAt(1) == 0x42,
    table.byteAt(2) == 0x53, table.byteAt(3) == 0x54,
    little(table, at: 4, bytes: 4) == 48, table.byteAt(8) == 1,
    fixedAcpiSmartBatteryChecksum(table, length: 48)
  else { return .failure(.malformed) }

  return .success(
    FixedAcpiSmartBatteryLevels(
      revision: 1,
      warningEnergyMilliwattHours: UInt32(little(table, at: 36, bytes: 4)),
      lowEnergyMilliwattHours: UInt32(little(table, at: 40, bytes: 4)),
      criticalEnergyMilliwattHours: UInt32(little(table, at: 44, bytes: 4))))
}
