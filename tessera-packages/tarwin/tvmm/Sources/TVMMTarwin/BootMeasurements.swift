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
  /// The measurements of a direct boot of `bootSet`, in the order they are
  /// extended. A set without a stored boot configuration (a development
  /// set) measures nothing into PCR 9, which keeps its reset value.
  public static func of(bootSet: [UInt8]) -> [TvmmBootMeasurement] {
    var measurements = [TvmmBootMeasurement(pcr: 8, measuring: bootSet)]
    let member = findBootMember(ArchiveBytes(bytes: bootSet), name: ConfigurationName())
    if member.validArchive, member.found, member.compression == 0, member.stored == member.size,
      member.offset <= UInt64(bootSet.count), member.size <= UInt64(bootSet.count) - member.offset
    {
      let start = Int(member.offset)
      measurements.append(
        TvmmBootMeasurement(pcr: 9, measuring: Array(bootSet[start..<start + Int(member.size)])))
    }
    return measurements
  }
}
