// Firmware handout verification (DeviceKit.md section 17). Pure decision
// logic: the manager shell owns the package archive, the image bytes, their
// hashing, Memory objects and sealing. This file decides whether one
// `DriverContext.firmware(name)` request may be granted and in what shape.

/// A firmware image digest. Firmware resources are hashed as exact bytes by
/// the package pipeline (expected) and by the manager over the image it is
/// about to hand out (measured); both sides use SHA-256. Digests are not
/// secret, so equality is plain byte equality.
public struct FirmwareDigest: Equatable, Sendable {
  public let bytes: (UInt64, UInt64, UInt64, UInt64)

  public init?(bytes: [UInt8]) {
    guard bytes.count == 32 else { return nil }
    func word(_ at: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in at..<(at + 8) { value = (value << 8) | UInt64(bytes[index]) }
      return value
    }
    self.bytes = (word(0), word(8), word(16), word(24))
  }

  public init(words: (UInt64, UInt64, UInt64, UInt64)) {
    self.bytes = words
  }

  public static func == (a: FirmwareDigest, b: FirmwareDigest) -> Bool {
    a.bytes == b.bytes
  }
}

/// The pipeline's signed evidence for one firmware resource of the package:
/// its exact declared path and the digest the pipeline recorded for the
/// resource's bytes. `DriverFirmwareResource` carries the manifest shape;
/// this evidence is what section 17.3's "verifies its hash against the
/// package" compares against (DV-021).
public struct FirmwareResourceEvidence: Equatable, Sendable {
  public let path: String
  public let expected: FirmwareDigest

  public init(path: String, expected: FirmwareDigest) {
    self.path = path
    self.expected = expected
  }
}

/// The measurement the manager took of the image bytes it sealed for one
/// request. `measured` is the digest of exactly the bytes inside the Memory
/// object; a digest of anything else (a streaming pass over bytes that were
/// later replaced, a truncated read) is not evidence for this handout.
public struct FirmwareMeasurement: Equatable, Sendable {
  public let measured: FirmwareDigest
  public let byteCount: UInt64

  public init(measured: FirmwareDigest, byteCount: UInt64) {
    self.measured = measured
    self.byteCount = byteCount
  }
}

/// What the driver receives on a granted request. Section 17.3: the image
/// is a sealed, read-only Memory object. Section 17.1: firmware is never
/// executed by the CPU, so the grant is never executable; it is not mutable
/// either, because a writable image would void the verified digest the
/// moment after handout. The digest of the exact sealed bytes travels with
/// the grant so the shell can attest which image the driver loaded.
public struct FirmwareGrant: Equatable, Sendable {
  public enum MemoryShape: String, Equatable, Sendable {
    /// Sealed, read-only, never executable; the only shape section 17
    /// permits.
    case sealedReadOnly = "sealedReadOnly"
  }

  public let shape: MemoryShape
  public let digest: FirmwareDigest
  public let byteCount: UInt64

  public init(digest: FirmwareDigest, byteCount: UInt64) {
    self.shape = .sealedReadOnly
    self.digest = digest
    self.byteCount = byteCount
  }
}

public enum FirmwareHandoutRefusal: Equatable, Sendable {
  /// No firmware resource of the requested name is declared in the driver's
  /// package. DK-0030 (firmware missing).
  case undeclared
  /// The resource is declared but its bytes are absent from the package the
  /// manager holds. DK-0030 (firmware missing).
  case missing
  /// The bytes measured for handout do not match the package's signed
  /// digest. DK-0030 (hash mismatch). Refusing keeps a corrupted or
  /// substituted image from ever reaching the device.
  case hashMismatch
  /// The measured image is empty. An empty image cannot be a firmware
  /// resource; accepting it would let a driver load nothing while believing
  /// it loaded firmware.
  case empty
}

public enum FirmwareHandout: Equatable, Sendable {
  case grant(FirmwareGrant)
  case refuse(FirmwareHandoutRefusal)
}

/// Evaluate one `DriverContext.firmware(name)` request. The name is the
/// exact declared resource path, byte for byte: paths are opaque lookup
/// keys here, never interpreted, joined or normalized, so there is no path
/// traversal inside the package boundary. The pipeline evidence list comes
/// from the signed package of the driver making the request; one driver can
/// never name another package's firmware because the evidence of that
/// package is not in its own list.
public func evaluateFirmwareRequest(
  name: String,
  evidence: [FirmwareResourceEvidence],
  measurement: FirmwareMeasurement?
) -> FirmwareHandout {
  guard let resource = evidence.first(where: { $0.path == name }) else {
    return .refuse(.undeclared)
  }
  guard let measurement else {
    // The resource is declared but the manager could not produce measured
    // bytes for it: the archive member is absent. DK-0030 covers this as
    // missing firmware exactly as it covers an undeclared name.
    return .refuse(.missing)
  }
  guard measurement.byteCount > 0 else { return .refuse(.empty) }
  guard measurement.measured == resource.expected else { return .refuse(.hashMismatch) }
  return .grant(FirmwareGrant(digest: measurement.measured, byteCount: measurement.byteCount))
}
