import KCore
import Tarboot
import TarwinImage

// The staged handoff is a firmware stand-in, not a second boot chain. These
// proofs keep its artifacts in the shape tarboot publishes: a structurally
// valid TIRA whose kernel member is exactly the kernel image being entered,
// whole-page ownership of the archive, and a layout in which every boot-time
// object is disjoint and page backed.

private struct StagedBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }
}

/// Why a boot-set archive cannot be staged as the one tarboot measured.
public enum StagedBootSetRejection: Error, Equatable, Sendable {
  /// The archive is not one structurally valid TIRA archive.
  case invalidArchive
  /// A fixed member section 6.3 requires is absent.
  case missingMember(String)
  /// A fixed member is compressed; Tarwin boot sets are uncompressed.
  case compressedMember(String)
  /// A fixed member's bytes do not match the digest its directory carries.
  case digestInvalid(String)
  /// The archive's kernel member is not exactly the kernel image being
  /// staged. tarboot installs the member from the measured archive itself;
  /// substituting another image would make the staged handoff evidence for a
  /// boot that cannot happen.
  case kernelMismatch
}

private func stagedMemberName(_ path: StaticString) -> StagedBytes {
  StagedBytes(
    bytes: UnsafeRawBufferPointer(
      start: path.utf8Start, count: path.utf8CodeUnitCount))
}

private func stagedRequiredMember(
  _ archive: StagedBytes, bytes: UnsafeRawBufferPointer, path: StaticString,
  scratch: inout BootBlake3Scratch
) -> Result<BootMember, StagedBootSetRejection> {
  let name = String(describing: path)
  let member = findBootMember(archive, name: stagedMemberName(path))
  guard member.validArchive else { return .failure(.invalidArchive) }
  guard member.found else { return .failure(.missingMember(name)) }
  guard member.compression == 0 else { return .failure(.compressedMember(name)) }
  guard member.digestAt <= UInt64(bytes.count), UInt64(bytes.count) - member.digestAt >= 32,
    member.offset <= UInt64(bytes.count), member.size <= UInt64(bytes.count) - member.offset
  else { return .failure(.invalidArchive) }
  let digestAt = Int(member.digestAt)
  let expected = UnsafeRawBufferPointer(rebasing: bytes[digestAt..<digestAt + 32])
  guard bootMemberDigestMatches(
    archive, offset: member.offset, length: member.size,
    expected: expected, scratch: &scratch)
  else { return .failure(.digestInvalid(name)) }
  return .success(member)
}

/// A boot-set archive admitted for direct staging.
///
/// This is not archive-signature authentication or chain enrollment: those
/// belong to tarboot and the platform key chain, exactly as they do for the
/// kernel image signature. It is the artifact-consistency proof the staging
/// tool can make without policy: the complete TIRA structure is valid, the
/// fixed members of section 6.3 are present, uncompressed and digest exact,
/// and the kernel member is byte-for-byte the image being installed. A boot
/// set failing those facts could not be the measured source of this staged
/// kernel on any boot chain.
public struct StagedBootSet: Sendable {
  /// The exact archive bytes. `BootInfo.bootSetSize` carries this count,
  /// while the memory map owns the whole pages the bytes are copied into.
  public let archive: [UInt8]
  /// Where the kernel member sits in `archive`.
  public let kernel: Range<Int>

  public init(archive: [UInt8], kernelImage: [UInt8]) throws(StagedBootSetRejection) {
    guard !archive.isEmpty, !kernelImage.isEmpty else { throw .invalidArchive }
    var scratch = BootBlake3Scratch()
    let members: Result<Range<Int>, StagedBootSetRejection> = archive.withUnsafeBytes { raw in
      let source = StagedBytes(bytes: raw)
      var kernelMember: BootMember?
      for path: StaticString in [
        "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
        "system.trfs.root",
      ] {
        switch stagedRequiredMember(source, bytes: raw, path: path, scratch: &scratch) {
        case .success(let member):
          // `kernel` is the first required member scanned above.
          if kernelMember == nil { kernelMember = member }
        case .failure(let rejection):
          return .failure(rejection)
        }
      }
      guard let kernelMember, kernelMember.size <= UInt64(Int.max),
        kernelMember.offset <= UInt64(Int.max),
        kernelMember.size <= UInt64(Int.max) - kernelMember.offset
      else { return .failure(.invalidArchive) }
      let lower = Int(kernelMember.offset)
      let upper = lower + Int(kernelMember.size)
      guard upper <= archive.count else { return .failure(.invalidArchive) }
      return .success(lower..<upper)
    }
    let kernel: Range<Int>
    switch members {
    case .success(let range): kernel = range
    case .failure(let rejection): throw rejection
    }
    guard archive[kernel].count == kernelImage.count,
      archive[kernel].elementsEqual(kernelImage)
    else { throw .kernelMismatch }
    self.archive = archive
    self.kernel = kernel
  }
}

/// Byte layout of the objects before the kernel's drawn physical placement
/// in one staged memory image. Offsets are relative to the memory image's
/// load base.
///
/// The first three pages remain the entry code, boot information block and
/// memory map. The boot set begins at the fourth page and owns every page its
/// exact byte count rounds up to, as tarboot's page allocation does. When a
/// real archive occupies that page range and no device tree or external
/// firmware table is being handed over, one zeroed stand-in firmware page
/// follows it; the historical empty one-page boot set already is that zero
/// page and needs no extra one. Device-tree pages and the x64 transition
/// tables follow in order.
public struct StagedHandoffLayout: Equatable, Sendable {
  public let bootSetOffset: UInt64
  public let bootSetReservedBytes: UInt64
  public let firmwareStandinOffset: UInt64?
  public let deviceTreeOffset: UInt64
  public let deviceTreeReservedBytes: UInt64
  public let architectureTableOffset: UInt64?
  public let bytes: UInt64
  public let pages: UInt64

  public init?(
    architecture: KernelImageArchitecture, pageBytes: UInt64, bootSetBytes: UInt64,
    deviceTreeBytes: UInt64, dedicatedFirmwareStandin: Bool
  ) {
    guard pageBytes != 0, bootSetBytes != 0 else { return nil }
    func rounded(_ bytes: UInt64) -> UInt64? {
      guard bytes != 0 else { return 0 }
      let pages = 1 + (bytes - 1) / pageBytes
      guard pages <= UInt64.max / pageBytes else { return nil }
      return pages * pageBytes
    }
    guard let bootSetReserved = rounded(bootSetBytes),
      let deviceTreeReserved = rounded(deviceTreeBytes),
      pageBytes <= UInt64.max / 3
    else { return nil }
    var cursor = 3 * pageBytes
    bootSetOffset = cursor
    guard cursor <= UInt64.max - bootSetReserved else { return nil }
    cursor += bootSetReserved
    bootSetReservedBytes = bootSetReserved
    if dedicatedFirmwareStandin {
      firmwareStandinOffset = cursor
      guard cursor <= UInt64.max - pageBytes else { return nil }
      cursor += pageBytes
    } else {
      firmwareStandinOffset = nil
    }
    deviceTreeOffset = cursor
    guard cursor <= UInt64.max - deviceTreeReserved else { return nil }
    cursor += deviceTreeReserved
    deviceTreeReservedBytes = deviceTreeReserved
    if architecture == .x64 {
      architectureTableOffset = cursor
      guard pageBytes <= UInt64.max / 6, cursor <= UInt64.max - 6 * pageBytes else { return nil }
      cursor += 6 * pageBytes
    } else {
      architectureTableOffset = nil
    }
    bytes = cursor
    pages = cursor / pageBytes
  }
}
