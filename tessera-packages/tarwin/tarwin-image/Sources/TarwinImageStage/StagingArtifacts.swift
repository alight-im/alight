import KCore
import Tarboot
import TarwinBoot
import TarwinImage
import TarwinImageLink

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
  /// The archive fails the complete inventory, canonical configuration or
  /// native-image proof the independent boot-set verifier reports.
  case verification(BootSetVerificationRejection)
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
  /// Where the canonical boot configuration member measured into PCR 9 sits
  /// in `archive`.
  public let configuration: Range<Int>

  public init(archive: [UInt8], kernelImage: [UInt8]) throws(StagedBootSetRejection) {
    guard !archive.isEmpty, !kernelImage.isEmpty else { throw .invalidArchive }
    var scratch = BootBlake3Scratch()
    let members: Result<(kernel: Range<Int>, configuration: Range<Int>), StagedBootSetRejection> =
      archive.withUnsafeBytes { raw in
        let source = StagedBytes(bytes: raw)
        var kernelMember: BootMember?
        var configurationMember: BootMember?
        var index = 0
        for path: StaticString in [
          "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
          "system.trfs.root",
        ] {
          switch stagedRequiredMember(source, bytes: raw, path: path, scratch: &scratch) {
          case .success(let member):
            if index == 0 { kernelMember = member }
            if index == 1 { configurationMember = member }
          case .failure(let rejection):
            return .failure(rejection)
          }
          index += 1
        }
        func extent(_ member: BootMember) -> Range<Int>? {
          guard member.size <= UInt64(Int.max), member.offset <= UInt64(Int.max),
            member.size <= UInt64(Int.max) - member.offset
          else { return nil }
          let lower = Int(member.offset)
          let upper = lower + Int(member.size)
          return upper <= archive.count ? lower..<upper : nil
        }
        guard let kernelMember, let configurationMember,
          let kernel = extent(kernelMember), let configuration = extent(configurationMember)
        else { return .failure(.invalidArchive) }
        return .success((kernel: kernel, configuration: configuration))
      }
    let kernel: Range<Int>
    let configuration: Range<Int>
    switch members {
    case .success(let ranges):
      kernel = ranges.kernel
      configuration = ranges.configuration
    case .failure(let rejection):
      throw rejection
    }
    guard archive[kernel].count == kernelImage.count,
      archive[kernel].elementsEqual(kernelImage)
    else { throw .kernelMismatch }
    self.archive = archive
    self.kernel = kernel
    self.configuration = configuration
  }
}

/// A boot-set archive admitted for staging only after both proofs the
/// handoff depends on have passed: the kernel member is exactly the image
/// being installed, and the complete archive verifies under the boot-set
/// artifact verifier for the target and installation driver policy.
public struct VerifiedStagedBootSet: Sendable {
  public let staged: StagedBootSet
  public let verification: BootSetVerification

  public init(
    archive: [UInt8], kernelImage: [UInt8], architecture: KernelImageArchitecture,
    driverNames: [String]
  ) throws(StagedBootSetRejection) {
    let verified: BootSetVerification
    do {
      verified = try verifyBootSetArtifact(
        archive, architecture: architecture, driverNames: driverNames)
    } catch let rejection {
      throw .verification(rejection)
    }
    staged = try StagedBootSet(archive: archive, kernelImage: kernelImage)
    verification = verified
  }
}

/// Populate the TBIB fields tarboot takes from the admitted boot-set
/// configuration rather than from independent host copies. The kernel's
/// command options are the canonical configuration's admitted word, the
/// debug-image security bit is its signed debug flag with every other
/// security bit left as platform evidence, and the slot encoding is the
/// configuration's selected boot path.
public func bootInfoForVerifiedStagedBootSet(
  _ initial: BootInfo, bootSet: VerifiedStagedBootSet
) -> BootInfo {
  var info = initial
  info.options = bootSet.verification.kernelOptions
  let debugImage = bootSet.verification.flags & debugImageBootFlag != 0
  info.security = (info.security & ~UInt8(2)) | (debugImage ? 2 : 0)
  info.slot = bootSet.verification.slot
  return info
}

private struct StagedMeasurementLabel: ByteSource {
  let text: StaticString

  func byteCount() -> UInt64 { UInt64(text.utf8CodeUnitCount) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(text.utf8CodeUnitCount))
    return text.utf8Start[Int(offset)]
  }
}

/// The exact crypto-agile event log a measured staged boot hands the kernel.
///
/// A real boot chain extends PCR 8 with the whole archive and PCR 9 with the
/// canonical configuration member, then records the developer-mode statement
/// when the protected platform state has it enabled. The staging tool has no
/// TPM behind it, but the handoff still carries the same TCG log format and
/// exact measurements so the kernel's event-log evidence is complete rather
/// than a fabricated omission. In developer mode the statement is included
/// only because the invoker explicitly staged that platform state.
@available(macOS 26, *)
public func stagedBootEventLog(
  _ bootSet: VerifiedStagedBootSet, developerMode: Bool = false
) -> [UInt8]? {
  let capacity = Int(socBootEventLogBytes(developerMode: developerMode))
  var bytes = [UInt8](repeating: 0, count: capacity)
  var complete = false
  bytes.withUnsafeMutableBytes { storage in
    guard var state = beginSoCEventLog(storage) else { return }
    complete = bootSet.staged.archive.withUnsafeBytes { archive in
      let configuration = UnsafeRawBufferPointer(
        rebasing: archive[bootSet.staged.configuration])
      guard var archiveDigest = bootMeasurementSHA256(archive),
        var configurationDigest = bootMeasurementSHA256(configuration)
      else { return false }
      var window = RawByteWindow(storage)
      let archiveRecorded = withUnsafeBytes(of: &archiveDigest) { digest in
        recordMeasurement(
          state: &state, log: &window, pcr: 8,
          digest: StagedBytes(bytes: digest),
          event: StagedMeasurementLabel(text: "Tarwin boot set"))
      }
      guard archiveRecorded else { return false }
      let configurationRecorded = withUnsafeBytes(of: &configurationDigest) { digest in
        recordMeasurement(
          state: &state, log: &window, pcr: 9,
          digest: StagedBytes(bytes: digest),
          event: StagedMeasurementLabel(text: "Tarwin boot configuration"))
      }
      guard configurationRecorded else { return false }
      if developerMode {
        guard var statementDigest = developerModeMeasurementDigest() else { return false }
        let statementRecorded = withUnsafeBytes(of: &statementDigest) { digest in
          recordMeasurement(
            state: &state, log: &window, pcr: 9,
            digest: StagedBytes(bytes: digest),
            event: StagedMeasurementLabel(text: developerModeMeasurementLabel))
        }
        guard statementRecorded else { return false }
      }
      return !state.stopped && state.used == UInt64(capacity)
    }
  }
  return complete ? bytes : nil
}

/// Pages reserved for the x64 exact identity map: root, directory-pointer,
/// at most four directories below 4 GiB and the four edge small-page tables.
public let stagedX64IdentityTablePages: UInt64 = 10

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
/// page and needs no extra one. A real measured archive's event log then owns
/// the whole pages its exact byte count rounds up to. Device-tree pages and
/// the x64 transition tables follow in order. x64 reserves
/// `stagedX64IdentityTablePages` pages:
/// the root and directory-pointer table, at most four page directories
/// below 4 GiB, and enough page tables for the edge blocks of the two
/// independently placed extents being entered. Interior 2 MiB runs use
/// large pages, so those edge tables are the only small-page tables the
/// exact identity map needs.
public struct StagedHandoffLayout: Equatable, Sendable {
  public let bootSetOffset: UInt64
  public let bootSetReservedBytes: UInt64
  public let firmwareStandinOffset: UInt64?
  public let eventLogOffset: UInt64
  public let eventLogReservedBytes: UInt64
  public let deviceTreeOffset: UInt64
  public let deviceTreeReservedBytes: UInt64
  public let architectureTableOffset: UInt64?
  public let bytes: UInt64
  public let pages: UInt64

  public init?(
    architecture: KernelImageArchitecture, pageBytes: UInt64, bootSetBytes: UInt64,
    eventLogBytes: UInt64, deviceTreeBytes: UInt64, dedicatedFirmwareStandin: Bool
  ) {
    guard pageBytes != 0, bootSetBytes != 0 else { return nil }
    func rounded(_ bytes: UInt64) -> UInt64? {
      guard bytes != 0 else { return 0 }
      let pages = 1 + (bytes - 1) / pageBytes
      guard pages <= UInt64.max / pageBytes else { return nil }
      return pages * pageBytes
    }
    guard let bootSetReserved = rounded(bootSetBytes),
      let eventLogReserved = rounded(eventLogBytes),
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
    eventLogOffset = cursor
    guard cursor <= UInt64.max - eventLogReserved else { return nil }
    cursor += eventLogReserved
    eventLogReservedBytes = eventLogReserved
    deviceTreeOffset = cursor
    guard cursor <= UInt64.max - deviceTreeReserved else { return nil }
    cursor += deviceTreeReserved
    deviceTreeReservedBytes = deviceTreeReserved
    if architecture == .x64 {
      architectureTableOffset = cursor
      guard pageBytes <= UInt64.max / stagedX64IdentityTablePages,
        cursor <= UInt64.max - stagedX64IdentityTablePages * pageBytes
      else { return nil }
      cursor += stagedX64IdentityTablePages * pageBytes
    } else {
      architectureTableOffset = nil
    }
    bytes = cursor
    pages = cursor / pageBytes
  }
}

/// The exact four-level identity map the x64 staging entry installs.
///
/// The staged boot is confined below 4 GiB, so one root entry and one
/// directory-pointer table are enough. Page 0 of `bytes` is the root, page 1
/// the directory-pointer table, pages 2 to 5 the page directories and pages
/// 6 to 9 the small-page tables. Only the extents handed to the kernel
/// translate. A 2 MiB page is used only when its whole aligned block lies
/// inside one extent; partial edge blocks are mapped in 4 KiB pages, so a
/// hole inside a large page does not become readable by rounding.
public struct StagedX64IdentityTables: Equatable, Sendable {
  public let bytes: [UInt8]

  public init?(tableBase: UInt64, handoff: Range<UInt64>, kernel: Range<UInt64>) {
    let page: UInt64 = 4096
    let large: UInt64 = 2 << 20
    let capacityPages = stagedX64IdentityTablePages
    guard tableBase % page == 0, tableBase < 1 << 32 else { return nil }
    var ranges: [Range<UInt64>] = []
    for extent in [handoff, kernel].sorted(by: { $0.lowerBound < $1.lowerBound }) {
      guard extent.lowerBound < extent.upperBound, extent.lowerBound % page == 0,
        extent.upperBound % page == 0, extent.upperBound <= 1 << 32
      else { return nil }
      if let last = ranges.last, extent.lowerBound <= last.upperBound {
        ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, extent.upperBound)
      } else {
        ranges.append(extent)
      }
    }
    guard !ranges.isEmpty else { return nil }

    var bytes = [UInt8](repeating: 0, count: Int(capacityPages * page))
    func store(_ value: UInt64, tablePage: UInt64, index: UInt64) {
      let at = Int(tablePage * page + index * 8)
      for byte in 0..<8 { bytes[at + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }

    var nextDirectory: UInt64 = 2
    var nextSmallTable: UInt64 = 6
    var directories = [UInt64?](repeating: nil, count: 4)
    var smallTables: [UInt64: UInt64] = [:]

    // Root page 0, entry 0: the directory-pointer page for the low 512 GiB.
    store(tableBase + page | 3, tablePage: 0, index: 0)

    func directory(for address: UInt64) -> UInt64? {
      let index = address >> 30 & 511
      guard index < 4 else { return nil }
      if let table = directories[Int(index)] { return table }
      guard nextDirectory < 6 else { return nil }
      let table = nextDirectory
      nextDirectory += 1
      directories[Int(index)] = table
      store(tableBase + table * page | 3, tablePage: 1, index: index)
      return table
    }

    func smallTable(for address: UInt64, directory: UInt64) -> UInt64? {
      let index = address >> 21 & 511
      let key = (address >> 30 & 511) << 9 | index
      if let table = smallTables[key] { return table }
      guard nextSmallTable < stagedX64IdentityTablePages else { return nil }
      let table = nextSmallTable
      nextSmallTable += 1
      smallTables[key] = table
      store(tableBase + table * page | 3, tablePage: directory, index: index)
      return table
    }

    for range in ranges {
      var address = range.lowerBound
      while address < range.upperBound {
        guard let pageDirectory = directory(for: address) else { return nil }
        if address % large == 0 && range.upperBound - address >= large {
          store(address | 0x83, tablePage: pageDirectory, index: address >> 21 & 511)
          address += large
        } else {
          guard let table = smallTable(for: address, directory: pageDirectory) else { return nil }
          store(address | 3, tablePage: table, index: address >> 12 & 511)
          address += page
        }
      }
    }
    self.bytes = bytes
  }
}
