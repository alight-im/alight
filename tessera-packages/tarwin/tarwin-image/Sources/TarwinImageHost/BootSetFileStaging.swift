import Foundation
import Tarboot
import TarwinImageStage

// File-boundary copying of an already admitted boot-set archive into a staged
// memory image. The archive passes through bounded chunks exactly once: the
// same bytes are written, hashed as the complete artifact and measured for
// the PCR 8/9 event evidence. Comparing the copied stream's BLAKE3 with the
// digest established by verification closes the mutation window between
// admission and installation without making the archive resident.

/// The measurements of the exact archive stream copied into a staged image.
public struct BootSetArchiveCopyMeasurements {
  public let archiveSHA256: InlineArray<32, UInt8>
  public let configurationSHA256: InlineArray<32, UInt8>

  public init(
    archiveSHA256: InlineArray<32, UInt8>,
    configurationSHA256: InlineArray<32, UInt8>
  ) {
    self.archiveSHA256 = archiveSHA256
    self.configurationSHA256 = configurationSHA256
  }
}

/// Why the admitted archive stream could not be installed and measured.
public enum BootSetArchiveCopyRejection: Error, Equatable, Sendable {
  /// The input no longer supplies the byte extent verification admitted.
  case unreadableArchive
  /// The staged memory image output cannot receive the archive bytes.
  case unwritableOutput
  /// The copied stream's artifact digest differs from verification's digest,
  /// so the input changed after admission.
  case archiveChanged
  /// One of the streaming digest constructions failed. This is not a valid
  /// measurement state and never produces partial evidence.
  case unmeasurable
}

private func archiveCopyDigestEquals(
  _ digest: InlineArray<32, UInt8>, _ expected: [UInt8]
) -> Bool {
  guard expected.count == 32 else { return false }
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= digest[index] ^ expected[index] }
  return difference == 0
}

/// Copy `byteCount` bytes of the admitted archive at `path` to `output` at
/// `outputOffset`, in bounded chunks. `configuration` is the canonical
/// configuration member extent inside the archive; its measurement is taken
/// from the same bytes as the whole-archive measurement. The copy is accepted
/// only when its BLAKE3-256 is exactly the artifact digest verification
/// established, so bytes changed after admission never become boot evidence.
public func copyBootSetArchiveFile(
  at path: String, byteCount: UInt64, configuration: Range<UInt64>,
  expectedBLAKE3: [UInt8], to output: FileHandle, at outputOffset: UInt64
) throws(BootSetArchiveCopyRejection) -> BootSetArchiveCopyMeasurements {
  guard let input = FileHandle(forReadingAtPath: path) else { throw .unreadableArchive }
  defer { try? input.close() }
  do {
    try output.seek(toOffset: outputOffset)
  } catch {
    throw .unwritableOutput
  }
  var archiveSHA256 = StagedMeasurementSHA256Stream()
  var configurationSHA256 = StagedMeasurementSHA256Stream()
  var archiveBLAKE3 = BootBlake3Stream()
  var copied: UInt64 = 0
  var configurationCopied: UInt64 = 0
  while copied < byteCount {
    let amount = Int(min(UInt64(1 << 20), byteCount - copied))
    let data: Data?
    do {
      data = try input.read(upToCount: amount)
    } catch {
      throw .unreadableArchive
    }
    guard let data, !data.isEmpty else { throw .unreadableArchive }
    let measured = data.withUnsafeBytes { raw in
      archiveSHA256.append(raw) && archiveBLAKE3.append(raw)
    }
    guard measured else { throw .unmeasurable }
    let end = copied + UInt64(data.count)
    let lower = max(copied, configuration.lowerBound)
    let upper = min(end, configuration.upperBound)
    if lower < upper {
      let configurationMeasured = data.withUnsafeBytes { raw in
        let start = Int(lower - copied)
        let length = Int(upper - lower)
        let part = UnsafeRawBufferPointer(rebasing: raw[start..<(start + length)])
        return configurationSHA256.append(part)
      }
      guard configurationMeasured else { throw .unmeasurable }
      configurationCopied += upper - lower
    }
    do {
      try output.write(contentsOf: data)
    } catch {
      throw .unwritableOutput
    }
    copied = end
  }
  guard configurationCopied == configuration.upperBound - configuration.lowerBound else {
    throw .unreadableArchive
  }
  guard let blake3Copy = archiveBLAKE3.finish(),
    let archiveDigest = archiveSHA256.finish(),
    let configurationDigest = configurationSHA256.finish()
  else { throw .unmeasurable }
  guard archiveCopyDigestEquals(blake3Copy, expectedBLAKE3) else { throw .archiveChanged }
  return BootSetArchiveCopyMeasurements(
    archiveSHA256: archiveDigest, configurationSHA256: configurationDigest)
}
