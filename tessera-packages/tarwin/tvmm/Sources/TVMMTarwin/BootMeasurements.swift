import KCore
import TVMM
import Tarboot

// What tarboot measures before it enters the kernel (section 6.4 rule 1),
// measured by the monitor of a direct boot, which is that guest's boot
// loader (section 6.6, VM-061): the boot set into PCR 8 and the boot
// configuration, the set's `boot.json` member, into PCR 9.

private struct ArchiveBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct ConfigurationName: ByteSource {
  static let name = Array("boot.json".utf8)
  func byteCount() -> UInt64 { UInt64(Self.name.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { Self.name[Int(offset)] }
}

public enum TvmmTarwinBootMeasurements {
  private static let bootSetEvent = Array("Tarwin boot set".utf8)
  private static let configurationEvent = Array("Tarwin boot configuration".utf8)

  /// The stored boot configuration of `bootSet`, exactly as measurement
  /// composition sees it.
  private static func configuration(in bootSet: [UInt8]) -> [UInt8]? {
    let member = findBootMember(ArchiveBytes(bytes: bootSet), name: ConfigurationName())
    guard member.validArchive, member.found, member.compression == 0, member.stored == member.size,
      member.offset <= UInt64(bootSet.count), member.size <= UInt64(bootSet.count) - member.offset
    else { return nil }
    let start = Int(member.offset)
    return Array(bootSet[start..<start + Int(member.size)])
  }

  /// The measurements of a direct boot of `bootSet`, in the order they are
  /// extended. A set without a stored boot configuration (a development
  /// set) measures nothing into PCR 9, which keeps its reset value.
  public static func of(bootSet: [UInt8]) -> [TvmmBootMeasurement] {
    var measurements = [TvmmBootMeasurement(pcr: 8, measuring: bootSet)]
    if let configuration = configuration(in: bootSet) {
      measurements.append(TvmmBootMeasurement(pcr: 9, measuring: configuration))
    }
    return measurements
  }

  /// The measurements and their TCG events from one digest pass. Direct
  /// boot uses the pair: the events become the firmware log while the
  /// measurements extend the machine's TPM, so the two cannot diverge and
  /// the boot set is never hashed twice.
  public static func measured(bootSet: [UInt8])
    -> (measurements: [TvmmBootMeasurement], events: [TvmmTcgMeasurement])
  {
    let measurements = of(bootSet: bootSet)
    var entries: [TvmmTcgMeasurement] = []
    for measurement in measurements {
      let event = measurement.pcr == 8 ? bootSetEvent : configurationEvent
      if let entry = TvmmTcgMeasurement(
        pcr: measurement.pcr, digest: measurement.digest, event: event)
      {
        entries.append(entry)
      }
    }
    return (measurements, entries)
  }

  /// Byte count of the TCG log these measurements produce. Unlike digest
  /// composition this only inspects the archive's shape, so machine firmware
  /// can reserve and name the log before the one digest pass the boot makes.
  public static func tcgEventLogByteCount(bootSet: [UInt8]) -> Int? {
    guard !bootSet.isEmpty else { return nil }
    // Zero digests stand in for the SHA-256 digests here: record sizes depend
    // on the bank's fixed digest width and the labels, never on the hash.
    let digest = [UInt8](repeating: 0, count: 32)
    var entries: [TvmmTcgMeasurement] = []
    guard let bootSetEntry = TvmmTcgMeasurement(pcr: 8, digest: digest, event: bootSetEvent)
    else { return nil }
    entries.append(bootSetEntry)
    if configuration(in: bootSet) != nil {
      guard let entry = TvmmTcgMeasurement(pcr: 9, digest: digest, event: configurationEvent)
      else { return nil }
      entries.append(entry)
    }
    return TvmmTcgEventLog.byteCount(entries)
  }

  /// The same measurements with the event labels tarboot records for them
  /// (§6.4 rule 1), for callers that need the log records alone.
  public static func tcgMeasurements(bootSet: [UInt8]) -> [TvmmTcgMeasurement] {
    measured(bootSet: bootSet).events
  }
}
