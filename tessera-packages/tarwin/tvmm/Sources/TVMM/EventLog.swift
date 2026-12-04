// TCG PC Client crypto-agile event-log composition for the measurements a
// direct-booting tvmm makes in the boot loader's place (Tarwin.md §6.4 rule
// 1). tvmm's machines have one SHA-256 PCR bank, so the Spec ID Event03
// header declares exactly that bank. The digests are supplied already
// measured; this serializer never hashes or reinterprets the payload.

/// One measurement as it is recorded in the event log. `event` is the
/// immutable description a verifier reads; it is never the measured bytes.
public struct TvmmTcgMeasurement: Equatable, Sendable {
  public let pcr: Int
  public let digest: [UInt8]
  public let event: [UInt8]

  public init?(pcr: Int, digest: [UInt8], event: [UInt8]) {
    guard (0...23).contains(pcr), digest.count == 32, !event.isEmpty,
      event.count <= 1024
    else { return nil }
    self.pcr = pcr
    self.digest = digest
    self.event = event
  }
}

public enum TvmmTcgEventLog {
  /// The header's exact length: the legacy EV_NO_ACTION event of 32 bytes
  /// plus the 33-byte Spec ID Event03 payload.
  public static let headerBytes = 65
  /// The composition is bounded independently of machine or migration
  /// history. tvmm's boot loaders measure a handful of objects; 1,024 is far
  /// beyond the profile and keeps hostile embedders from making memory grow
  /// without a bound.
  public static let measurementLimit = 1024

  private static func appendLE(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
    for index in 0..<width {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
    }
  }

  /// One EV_IPL event2 record in the SHA-256 bank.
  public static func eventBytes(_ measurement: TvmmTcgMeasurement) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(50 + measurement.event.count)
    appendLE(&bytes, UInt64(measurement.pcr), 4)
    appendLE(&bytes, 13, 4)  // EV_IPL
    appendLE(&bytes, 1, 4)  // one digest
    appendLE(&bytes, 0x000b, 2)  // TPM_ALG_SHA256
    bytes.append(contentsOf: measurement.digest)
    appendLE(&bytes, UInt64(measurement.event.count), 4)
    bytes.append(contentsOf: measurement.event)
    return bytes
  }

  /// The complete log for `measurements`, in extension order. Nil when the
  /// input is outside the bounded profile; a boot that cannot record what it
  /// measured must not run with a partial or misleading log.
  public static func compose(_ measurements: [TvmmTcgMeasurement]) -> [UInt8]? {
    guard !measurements.isEmpty, measurements.count <= measurementLimit else { return nil }
    var bytes = [UInt8](repeating: 0, count: headerBytes)
    // PCR 0, EV_NO_ACTION, twenty zero SHA-1 digest bytes, event size 33.
    bytes[4] = 3
    appendLE32(&bytes, at: 28, 33)
    let signature = Array("Spec ID Event03".utf8)
    for (index, byte) in signature.enumerated() { bytes[32 + index] = byte }
    // bytes 48...51: platform class zero. Specification version 2.0,
    // 64-bit UINTN, one algorithm, SHA-256/32-byte digest, no vendor bytes.
    bytes[53] = 2
    bytes[55] = 2
    appendLE32(&bytes, at: 56, 1)
    appendLE16(&bytes, at: 60, 0x000b)
    appendLE16(&bytes, at: 62, 32)

    for measurement in measurements {
      bytes.append(contentsOf: eventBytes(measurement))
    }
    return bytes
  }

  /// Exact byte count of the log for valid measurements, without composing
  /// it. Placement uses this before any guest memory is written.
  public static func byteCount(_ measurements: [TvmmTcgMeasurement]) -> Int? {
    guard !measurements.isEmpty, measurements.count <= measurementLimit else { return nil }
    var count = headerBytes
    for measurement in measurements {
      guard measurement.event.count <= Int.max - 50 else { return nil }
      let eventBytes = 50 + measurement.event.count
      guard count <= Int.max - eventBytes else { return nil }
      count += eventBytes
    }
    return count
  }

  private static func appendLE16(_ bytes: inout [UInt8], at: Int, _ value: UInt64) {
    for index in 0..<2 {
      bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  private static func appendLE32(_ bytes: inout [UInt8], at: Int, _ value: UInt64) {
    for index in 0..<4 {
      bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }
}
