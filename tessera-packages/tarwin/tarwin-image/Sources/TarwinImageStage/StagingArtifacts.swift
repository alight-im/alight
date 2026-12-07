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

private struct StagedArrayBytes: ByteSource {
  let bytes: [UInt8]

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

private func stagedRequiredMember<S: ByteSource>(
  _ archive: S, path: StaticString, scratch: inout BootBlake3Scratch
) -> Result<BootMember, StagedBootSetRejection> {
  let name = String(describing: path)
  let member = findBootMember(archive, name: stagedMemberName(path))
  guard member.validArchive else { return .failure(.invalidArchive) }
  guard member.found else { return .failure(.missingMember(name)) }
  guard member.compression == 0 else { return .failure(.compressedMember(name)) }
  let archiveBytes = archive.byteCount()
  guard member.digestAt <= archiveBytes, archiveBytes - member.digestAt >= 32,
    member.offset <= archiveBytes, member.size <= archiveBytes - member.offset
  else { return .failure(.invalidArchive) }
  var expectedBytes = [UInt8](repeating: 0, count: 32)
  for index in 0..<32 {
    expectedBytes[index] = archive.byteAt(member.digestAt + UInt64(index))
  }
  let digestMatches = expectedBytes.withUnsafeBytes { expected in
    bootSetMemberDigestMatches(
      archive, offset: member.offset, length: member.size,
      expected: expected, scratch: &scratch)
  }
  guard digestMatches else { return .failure(.digestInvalid(name)) }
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
  /// The exact archive byte count. `BootInfo.bootSetSize` carries this count,
  /// while the memory map owns the whole pages the bytes are copied into.
  public let archiveBytes: UInt64
  /// Where the kernel member sits in the archive.
  public let kernel: Range<UInt64>
  /// Where the canonical boot configuration member measured into PCR 9 sits
  /// in the archive.
  public let configuration: Range<UInt64>

  /// Admit one archive exposed as a byte source without retaining or copying
  /// the archive itself. The fixed-member scan and digest proofs stream over
  /// the source; the kernel-member comparison is direct evidence that the
  /// measured member is the image being installed.
  public init<S: ByteSource>(
    archive: S, kernelImage: [UInt8]
  ) throws(StagedBootSetRejection) {
    guard archive.byteCount() != 0, !kernelImage.isEmpty else { throw .invalidArchive }
    var scratch = BootBlake3Scratch()
    var kernelMember: BootMember?
    var configurationMember: BootMember?
    var index = 0
    for path: StaticString in [
      "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
      "system.trfs.root",
    ] {
      switch stagedRequiredMember(archive, path: path, scratch: &scratch) {
      case .success(let member):
        if index == 0 { kernelMember = member }
        if index == 1 { configurationMember = member }
      case .failure(let rejection):
        throw rejection
      }
      index += 1
    }
    guard let kernelMember, let configurationMember,
      kernelMember.size <= UInt64.max - kernelMember.offset,
      configurationMember.size <= UInt64.max - configurationMember.offset,
      kernelMember.offset + kernelMember.size <= archive.byteCount(),
      configurationMember.offset + configurationMember.size <= archive.byteCount()
    else { throw .invalidArchive }
    let kernel = kernelMember.offset..<(kernelMember.offset + kernelMember.size)
    let configuration =
      configurationMember.offset..<(configurationMember.offset + configurationMember.size)
    guard kernelMember.size == UInt64(kernelImage.count) else { throw .kernelMismatch }
    if let bulk = archive as? any BulkByteSource {
      // A file-backed archive answers one host read per byte through `byteAt`;
      // the member is already resident-sized evidence on the image side, so
      // the comparison reads it in bounded chunks instead. The digest proof
      // above has already streamed these exact bytes, so a bulk read failing
      // here is mutation evidence: the member can no longer be shown to be
      // the image being installed, which is the mismatch refusal.
      var compared = 0
      while compared < kernelImage.count {
        let wanted = min(1 << 20, kernelImage.count - compared)
        guard let chunk = bulk.bytesAt(kernelMember.offset + UInt64(compared), count: wanted),
          chunk.count == wanted,
          chunk.elementsEqual(kernelImage[compared..<(compared + wanted)])
        else { throw .kernelMismatch }
        compared += wanted
      }
    } else {
      for index in 0..<kernelImage.count
      where archive.byteAt(kernelMember.offset + UInt64(index)) != kernelImage[index] {
        throw .kernelMismatch
      }
    }
    archiveBytes = archive.byteCount()
    self.kernel = kernel
    self.configuration = configuration
  }

  /// The in-memory convenience form of byte-source staging admission, kept
  /// for tests and small artifact producers. It carries out exactly the same
  /// proof rather than a separate memory-only admission path.
  public init(archive: [UInt8], kernelImage: [UInt8]) throws(StagedBootSetRejection) {
    try self.init(archive: StagedArrayBytes(bytes: archive), kernelImage: kernelImage)
  }
}

/// A boot-set archive admitted for staging only after both proofs the
/// handoff depends on have passed: the kernel member is exactly the image
/// being installed, and the complete archive verifies under the boot-set
/// artifact verifier for the target and installation driver policy.
public struct VerifiedStagedBootSet: Sendable {
  public let staged: StagedBootSet
  public let verification: BootSetVerification

  /// Admit one archive byte source. Verification and staging admission both
  /// read this same source, so the hosted boundary can use a bounded file
  /// window while small in-memory artifacts use the convenience form below.
  /// When the archive's detached TSG1 proof has already authenticated,
  /// `authenticatedSigner` is the enrolled signer it returned and
  /// `nonKernelImageAuthentication` carries that proof's independent
  /// revocations, trusted instant and enrolled roots. The archive verification
  /// then uses the exact signer class's configuration allowance and
  /// authenticates every non-kernel embedded native-image proof during the
  /// same inventory pass, exactly as tarboot's production admission composes
  /// them. Leaving both nil remains internal bring-up artifact evidence, not
  /// boot authority.
  public init<S: ByteSource>(
    archive: S, kernelImage: [UInt8], architecture: KernelImageArchitecture,
    driverNames: [String], authenticatedSigner: BootSignerClass? = nil,
    nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput? = nil
  ) throws(StagedBootSetRejection) {
    let verified: BootSetVerification
    do {
      verified = try verifyBootSetArtifact(
        archive, architecture: architecture, driverNames: driverNames,
        authenticatedSigner: authenticatedSigner,
        nonKernelImageAuthentication: nonKernelImageAuthentication)
    } catch let rejection {
      throw .verification(rejection)
    }
    staged = try StagedBootSet(archive: archive, kernelImage: kernelImage)
    verification = verified
  }

  public init(
    archive: [UInt8], kernelImage: [UInt8], architecture: KernelImageArchitecture,
    driverNames: [String], authenticatedSigner: BootSignerClass? = nil,
    nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput? = nil
  ) throws(StagedBootSetRejection) {
    try self.init(
      archive: StagedArrayBytes(bytes: archive), kernelImage: kernelImage,
      architecture: architecture, driverNames: driverNames,
      authenticatedSigner: authenticatedSigner,
      nonKernelImageAuthentication: nonKernelImageAuthentication)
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
/// when the protected platform state has it enabled. The digests are inputs
/// rather than archive bytes so the staging writer can measure the exact
/// stream it copies without holding that archive resident. In developer mode
/// the statement is included only because the invoker explicitly staged that
/// platform state.
private func copyInlineArray32(
  _ digest: borrowing InlineArray<32, UInt8>
) -> InlineArray<32, UInt8> {
  var copy = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { copy[index] = digest[index] }
  return copy
}

@available(macOS 26, *)
public func stagedBootEventLog(
  archiveDigest: borrowing InlineArray<32, UInt8>,
  configurationDigest: borrowing InlineArray<32, UInt8>, developerMode: Bool = false
) -> [UInt8]? {
  let capacity = Int(socBootEventLogBytes(developerMode: developerMode))
  var bytes = [UInt8](repeating: 0, count: capacity)
  var complete = false
  var archiveDigestCopy = copyInlineArray32(archiveDigest)
  var configurationDigestCopy = copyInlineArray32(configurationDigest)
  bytes.withUnsafeMutableBytes { storage in
    guard var state = beginSoCEventLog(storage) else { return }
    var window = RawByteWindow(storage)
    let archiveRecorded = withUnsafeBytes(of: &archiveDigestCopy) { digest in
      recordMeasurement(
        state: &state, log: &window, pcr: 8,
        digest: StagedBytes(bytes: digest),
        event: StagedMeasurementLabel(text: "Tarwin boot set"))
    }
    guard archiveRecorded else { return }
    let configurationRecorded = withUnsafeBytes(of: &configurationDigestCopy) { digest in
      recordMeasurement(
        state: &state, log: &window, pcr: 9,
        digest: StagedBytes(bytes: digest),
        event: StagedMeasurementLabel(text: "Tarwin boot configuration"))
    }
    guard configurationRecorded else { return }
    if developerMode {
      guard var statementDigest = developerModeMeasurementDigest() else { return }
      let statementRecorded = withUnsafeBytes(of: &statementDigest) { digest in
        recordMeasurement(
          state: &state, log: &window, pcr: 9,
          digest: StagedBytes(bytes: digest),
          event: StagedMeasurementLabel(text: developerModeMeasurementLabel))
      }
      guard statementRecorded else { return }
    }
    complete = !state.stopped && state.used == UInt64(capacity)
  }
  return complete ? bytes : nil
}

/// Pages reserved for the x64 exact identity map: root, directory-pointer,
/// at most four directories below 4 GiB and the four edge small-page tables.
public let stagedX64IdentityTablePages: UInt64 = 10

/// The number of aligned starts inside one contiguous free physical range
/// that can hold a measured kernel image.
///
/// `range` starts at the first byte the staging layout may use; bytes before
/// it are already owned by the handoff. The strictest image alignment, not
/// merely the architecture page, determines both the first candidate and the
/// stride between candidates. This is the single contiguous-range case of
/// the boot-options uniform placement proof used by the flat staged image.
public func stagedKernelPhysicalPositionCount(
  in range: Range<UInt64>, geometry: KernelImagePlacementGeometry
) -> UInt64 {
  kernelPhysicalPositionCount(in: range, geometry: geometry)
}

/// The physical base of `rank` in the same uniform contiguous-range position
/// set counted by `stagedKernelPhysicalPositionCount`, or nil outside it.
public func stagedKernelPhysicalBase(
  in range: Range<UInt64>, geometry: KernelImagePlacementGeometry, rank: UInt64
) -> UInt64? {
  kernelPhysicalBase(in: range, geometry: geometry, rank: rank)
}

/// The uniform aligned-start position set of one contiguous physical range
/// after whole-page firmware backing has been removed.
///
/// This hosted staging type is intentionally small evidence, not a second
/// placement policy: positions inside every free subrange are still exactly
/// those counted by `kernelPhysicalPositionCount`, and rank selection is a
/// single uniform rank over their sum. Exclusions are clipped to the range
/// and unioned, so overlapping backing cannot remove the same byte twice.
public struct StagedKernelPhysicalPositionSet: Equatable, Sendable {
  public let geometry: KernelImagePlacementGeometry
  public let positions: UInt64
  private let freeRanges: [Range<UInt64>]

  public init?(
    in range: Range<UInt64>, geometry: KernelImagePlacementGeometry,
    excluding exclusions: [Range<UInt64>]
  ) {
    guard range.lowerBound <= range.upperBound else { return nil }
    var normalized: [Range<UInt64>] = []
    for exclusion in exclusions {
      let lower = max(exclusion.lowerBound, range.lowerBound)
      let upper = min(exclusion.upperBound, range.upperBound)
      guard lower < upper else { continue }
      normalized.append(lower..<upper)
    }
    normalized.sort { $0.lowerBound < $1.lowerBound }
    var merged: [Range<UInt64>] = []
    for exclusion in normalized {
      if let last = merged.last, exclusion.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, exclusion.upperBound)
      } else {
        merged.append(exclusion)
      }
    }

    var free: [Range<UInt64>] = []
    var cursor = range.lowerBound
    var positions: UInt64 = 0
    func account(_ freeRange: Range<UInt64>) -> Bool {
      guard freeRange.lowerBound < freeRange.upperBound else { return true }
      let count = kernelPhysicalPositionCount(in: freeRange, geometry: geometry)
      guard count <= UInt64.max - positions else { return false }
      positions += count
      free.append(freeRange)
      return true
    }
    for exclusion in merged {
      if cursor < exclusion.lowerBound, !account(cursor..<exclusion.lowerBound) { return nil }
      cursor = max(cursor, exclusion.upperBound)
    }
    if cursor < range.upperBound, !account(cursor..<range.upperBound) { return nil }
    self.geometry = geometry
    self.positions = positions
    self.freeRanges = free
  }

  /// The physical base of `rank` in the uniform position set, or nil when
  /// the rank is outside it.
  public func base(rank: UInt64) -> UInt64? {
    guard rank < positions else { return nil }
    var remaining = rank
    for range in freeRanges {
      let count = kernelPhysicalPositionCount(in: range, geometry: geometry)
      if remaining < count {
        return kernelPhysicalBase(in: range, geometry: geometry, rank: remaining)
      }
      remaining -= count
    }
    return nil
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

/// A firmware-table root whose bytes are already machine-resident outside
/// the flat staged image. The structural prefix is all the handoff validator
/// may require; the backing reservation is rounded to whole pages because
/// memory-map ownership is physical, never byte-granular borrowing inside a
/// page the table format may later extend through.
public struct StagedFirmwareTableRoot: Equatable, Sendable {
  public let base: UInt64
  public let structuralBytes: UInt64
  public let alignment: UInt64

  public init?(base: UInt64, structuralBytes: UInt64, alignment: UInt64) {
    guard base != 0, structuralBytes != 0, alignment != 0, base % alignment == 0,
      validExtent(base, length: structuralBytes)
    else { return nil }
    self.base = base
    self.structuralBytes = structuralBytes
    self.alignment = alignment
  }
}

/// Normalized whole-page backing extents of machine-resident firmware-table
/// roots. The returned ranges are sorted, disjoint and merged across overlap
/// or adjacency. Structural prefixes themselves must be pairwise disjoint:
/// shared backing is normal ownership, but overlapping table bytes are
/// corruption no memory-map encoding can repair. nil is failure evidence for
/// malformed arithmetic, a non-power-of-two page or overlapping prefixes.
public func stagedFirmwareBackingSpans(
  pageBytes: UInt64, roots: [StagedFirmwareTableRoot]
) -> [Range<UInt64>]? {
  guard pageBytes != 0, pageBytes & (pageBytes - 1) == 0 else { return nil }
  for first in roots.indices {
    guard roots[first].structuralBytes <= UInt64.max - roots[first].base else { return nil }
    let firstEnd = roots[first].base + roots[first].structuralBytes
    for second in roots.indices.dropFirst(first + 1) {
      guard roots[second].structuralBytes <= UInt64.max - roots[second].base else { return nil }
      let secondEnd = roots[second].base + roots[second].structuralBytes
      if max(roots[first].base, roots[second].base) < min(firstEnd, secondEnd) { return nil }
    }
  }

  struct Backing {
    var base: UInt64
    var end: UInt64
  }
  let pageMask = pageBytes - 1
  var spans: [Backing] = []
  for root in roots {
    guard root.structuralBytes <= UInt64.max - root.base else { return nil }
    let end = root.base + root.structuralBytes
    let remainder = end % pageBytes
    var backingEnd = end
    if remainder != 0 {
      let padding = pageBytes - remainder
      guard padding <= UInt64.max - end else { return nil }
      backingEnd = end + padding
    }
    spans.append(Backing(base: root.base & ~pageMask, end: backingEnd))
  }
  spans.sort { $0.base < $1.base }
  var normalized: [Backing] = []
  for span in spans {
    if let last = normalized.last, span.base <= last.end {
      normalized[normalized.count - 1].end = max(last.end, span.end)
    } else {
      normalized.append(span)
    }
  }
  return normalized.map { $0.base..<$0.end }
}

/// One Appendix A.1 memory-map entry of a staged handoff.
public struct StagedMemoryMapEntry: Equatable, Sendable {
  public let base: UInt64
  public let bytes: UInt64
  public let kind: UInt32

  public init(base: UInt64, bytes: UInt64, kind: UInt32) {
    self.base = base
    self.bytes = bytes
    self.kind = kind
  }
}

/// The physical memory map `tarwin-image-stage` publishes.
///
/// The construction is shared by the tool and its tests so ownership cannot
/// be merely asserted by the writer: entry code, the kernel reservation,
/// architecture transition tables and whole-page backing of copied firmware
/// tables are reserved; the block and map are boot information; the archive
/// is boot-set memory; holes remain usable. Machine-resident firmware
/// tables named only by address receive page-rounded reserved backing extents
/// carved out of usable memory. Their backing may share or adjoin pages, in
/// which case one merged reserved extent describes it, but their structural
/// prefixes and every other handoff object remain pairwise disjoint.
public struct StagedHandoffMemoryMap: Equatable, Sendable {
  public let entries: [StagedMemoryMapEntry]

  public init?(
    ramStart: UInt64, ramEnd: UInt64, load: UInt64,
    layout: StagedHandoffLayout, kernelBase: UInt64, kernelBytes: UInt64,
    pageBytes: UInt64, framebufferBytes: UInt64 = 0, panicBytes: UInt64 = 0,
    externalFirmwareTable: StagedFirmwareTableRoot? = nil,
    externalUEFISystemTable: StagedFirmwareTableRoot? = nil
  ) {
    func end(_ base: UInt64, _ bytes: UInt64) -> UInt64? {
      bytes <= UInt64.max - base ? base + bytes : nil
    }
    guard pageBytes != 0, pageBytes & (pageBytes - 1) == 0,
      ramStart <= load, load % pageBytes == 0, kernelBytes != 0,
      kernelBase % pageBytes == 0, kernelBytes % pageBytes == 0,
      let handoffEnd = end(load, layout.bytes),
      let kernelEnd = end(kernelBase, kernelBytes),
      handoffEnd <= kernelBase, kernelEnd <= ramEnd
    else { return nil }

    var entries: [StagedMemoryMapEntry] = []
    func span(_ base: UInt64, _ end: UInt64, _ kind: UInt32) {
      if base < end {
        entries.append(StagedMemoryMapEntry(base: base, bytes: end - base, kind: kind))
      }
    }

    span(ramStart, load, 0)
    span(load, load + pageBytes, 1)
    span(load + pageBytes, load + 3 * pageBytes, 8)
    let bootSetBase = load + layout.bootSetOffset
    span(bootSetBase, bootSetBase + layout.bootSetReservedBytes, 7)
    if let standin = layout.firmwareStandinOffset {
      span(load + standin, load + standin + pageBytes, 1)
    }
    span(
      load + layout.eventLogOffset,
      load + layout.eventLogOffset + layout.eventLogReservedBytes, 1)
    // A copied device tree is loader-reserved firmware evidence, exactly as
    // tarboot's raw-payload map publishes the tree reservation. It is not
    // boot information merely because the loader copied it.
    span(
      load + layout.deviceTreeOffset,
      load + layout.deviceTreeOffset + layout.deviceTreeReservedBytes, 1)
    if let tables = layout.architectureTableOffset {
      span(load + tables, load + tables + stagedX64IdentityTablePages * pageBytes, 1)
    }
    span(handoffEnd, kernelBase, 0)
    span(kernelBase, kernelEnd, 1)
    span(kernelEnd, ramEnd, 0)

    guard framebufferBytes == 0 || validExtent(ramEnd, length: framebufferBytes),
      let framebufferEnd = end(ramEnd, framebufferBytes),
      panicBytes == 0 || validExtent(framebufferEnd, length: panicBytes),
      let panicEnd = end(framebufferEnd, panicBytes)
    else { return nil }
    span(ramEnd, framebufferEnd, 1)
    span(framebufferEnd, panicEnd, 9)

    var externalRoots: [StagedFirmwareTableRoot] = []
    if let externalFirmwareTable { externalRoots.append(externalFirmwareTable) }
    if let externalUEFISystemTable { externalRoots.append(externalUEFISystemTable) }
    if !externalRoots.isEmpty {
      guard let normalizedBacking = stagedFirmwareBackingSpans(
        pageBytes: pageBytes, roots: externalRoots)
      else { return nil }
      for backing in normalizedBacking {
        var pieces: [StagedMemoryMapEntry] = []
        pieces.reserveCapacity(entries.count + 3)
        for entry in entries {
          guard let entryEnd = end(entry.base, entry.bytes) else { return nil }
          if backing.upperBound <= entry.base || backing.lowerBound >= entryEnd {
            pieces.append(entry)
            continue
          }
          // External firmware backing may replace usable memory, but can
          // never share bytes with the block, archive, kernel or another
          // object.
          guard entry.kind == 0 else { return nil }
          if entry.base < backing.lowerBound {
            pieces.append(
              StagedMemoryMapEntry(
                base: entry.base, bytes: backing.lowerBound - entry.base, kind: 0))
          }
          if backing.upperBound < entryEnd {
            pieces.append(
              StagedMemoryMapEntry(
                base: backing.upperBound, bytes: entryEnd - backing.upperBound, kind: 0))
          }
        }
        pieces.append(
          StagedMemoryMapEntry(
            base: backing.lowerBound, bytes: backing.upperBound - backing.lowerBound, kind: 1))
        entries = pieces
      }
    }

    entries.sort { $0.base < $1.base }
    var previousEnd: UInt64 = 0
    var first = true
    for entry in entries {
      guard entry.bytes != 0, validExtent(entry.base, length: entry.bytes),
        let entryEnd = end(entry.base, entry.bytes)
      else { return nil }
      if !first, entry.base < previousEnd { return nil }
      first = false
      previousEnd = entryEnd
    }
    self.entries = entries
  }

  /// The entries serialized exactly as Appendix A.1 places them after the
  /// TBIB: base, length, type and zero attributes/reserved words.
  public var serializedBytes: [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(entries.count * 32)
    func append32(_ value: UInt32) {
      for shift in stride(from: 0, through: 24, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: value >> shift))
      }
    }
    func append64(_ value: UInt64) {
      for shift in stride(from: 0, through: 56, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: value >> shift))
      }
    }
    for entry in entries {
      append64(entry.base)
      append64(entry.bytes)
      append32(entry.kind)
      append32(0)
      append64(0)
    }
    return bytes
  }
}

/// Admit a serialized staged block and memory map through the same ownership
/// proof the early-boot composition uses. This is structural handoff evidence:
/// firmware-table format validation, CPU inventory, measurement and platform
/// policy remain their owning consumers' proofs.
public func admitStagedHandoffOwnership(
  block: [UInt8], at blockAddress: UInt64,
  memoryMap: StagedHandoffMemoryMap, at mapAddress: UInt64
) -> Result<BootInfo, HandoffAdmissionFailure> {
  let mapBytes = memoryMap.serializedBytes
  return block.withUnsafeBytes { blockRaw in
    mapBytes.withUnsafeBytes { mapRaw in
      admitHandoffOwnership(
        block: blockRaw, at: blockAddress,
        map: mapRaw, at: mapAddress)
    }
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
