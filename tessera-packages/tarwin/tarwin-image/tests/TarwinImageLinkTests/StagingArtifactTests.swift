import Foundation
import Tarboot
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinImageHost
import TarwinImageLink
import TarwinImageStage
import Testing

private let stagingTrain = KernelImageVersion(year: 26, month: 11, week: 1)

private func stagingKernelImage() throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  return try linkKernelImage(
    link.bytes(), architecture: .aarch64,
    metadata: KernelImageMetadata.baseline(
      .aarch64, buildTrain: stagingTrain, tirVersion: stagingTrain,
      expiryTrain: stagingTrain)!
  ).bytes
}

private func stagingX64KernelImage() throws -> [UInt8] {
  var link = StaticLink(architecture: .x64)
  link.relocatedSlots = 64
  return try linkKernelImage(
    link.bytes(), architecture: .x64,
    metadata: KernelImageMetadata.baseline(
      .x64, buildTrain: stagingTrain, tirVersion: stagingTrain,
      expiryTrain: stagingTrain)!
  ).bytes
}

private func stagingRV64KernelImage() throws -> [UInt8] {
  var link = StaticLink(architecture: .rv64)
  link.relocatedSlots = 64
  return try linkKernelImage(
    link.bytes(), architecture: .rv64,
    metadata: KernelImageMetadata.baseline(
      .rv64, buildTrain: stagingTrain, tirVersion: stagingTrain,
      expiryTrain: stagingTrain)!
  ).bytes
}

private func stagingBootSet(kernel: [UInt8]) throws -> [UInt8] {
  let configuration =
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"A\"}"
  return try packBootSetArchive([
    BootSetMember(path: "kernel", bytes: kernel),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: [1, 2, 3]),
    BootSetMember(path: "devicekit.manager", bytes: [4, 5]),
    BootSetMember(path: "LibTessera", bytes: [6, 7, 8]),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
  ])
}

private func stagingEmptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func stagingSigningRoot() throws -> [UInt8] {
  let chain = try testChain().chain
  let object = try JSONSerialization.jsonObject(with: Data(chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

private func stagingSignImage(_ bytes: [UInt8], role: ImageRole) throws -> [UInt8] {
  let prepared = try prepareImageSignature(
    bytes, architecture: .aarch64, role: role, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func stagingSignedBootSet() throws -> (
  archive: [UInt8], kernel: [UInt8], envelope: [UInt8], root: [UInt8], revocations: [UInt8]
) {
  let kernel = try stagingSignImage(bootSetImage(.kernel), role: .kernel)
  let fixture = try verificationBootSet(
    driver: stagingSignImage(bootSetImage(.driver), role: .driver),
    kernel: kernel,
    initProcess: stagingSignImage(bootSetImage(.systemExecutable), role: .systemExecutable),
    deviceKitManager: stagingSignImage(bootSetImage(.systemExecutable), role: .systemExecutable),
    libTessera: stagingSignImage(bootSetImage(.systemFramework), role: .systemFramework))
  let prepared = try prepareBootSetDetachedSignature(
    archive: fixture.archive, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  let envelope = try completeBootSetDetachedSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
  return (
    fixture.archive, kernel, envelope, try stagingSigningRoot(), stagingEmptyRevocations()
  )
}

private func stagedTestSHA256(_ bytes: [UInt8], chunkBytes: Int) -> InlineArray<32, UInt8>? {
  var stream = StagedMeasurementSHA256Stream()
  bytes.withUnsafeBytes { raw in
    var position = 0
    while position < raw.count {
      let amount = min(chunkBytes, raw.count - position)
      let chunk = UnsafeRawBufferPointer(rebasing: raw[position..<(position + amount)])
      if !stream.append(chunk) { return }
      position += amount
    }
  }
  return stream.finish()
}

private func stagedDigestBytes(_ digest: InlineArray<32, UInt8>) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  for index in 0..<32 { bytes.append(digest[index]) }
  return bytes
}

private func stagedFileBytes(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8] {
  try handle.seek(toOffset: offset)
  guard let data = try handle.read(upToCount: count), data.count == count else {
    throw CLIProcessFailure(detail: "the staged memory image ended inside an extent")
  }
  return [UInt8](data)
}

private func decodedStagedBootInfo(_ bytes: [UInt8], at address: UInt64) -> BootInfo? {
  guard bytes.count == 4096 else { return nil }
  var decoder = beginBootInfo(address, capacity: UInt64(bytes.count))
  for byte in bytes {
    guard acceptBootByte(&decoder, byte: byte) else { return nil }
  }
  return decoder.decoded
}

private func decodedStagedMemoryMapEntries(_ bytes: [UInt8]) -> [StagedMemoryMapEntry]? {
  guard bytes.count != 0, bytes.count % 32 == 0 else { return nil }
  func word(at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(bytes[offset + byte]) << UInt64(byte * 8) }
    return value
  }
  var entries: [StagedMemoryMapEntry] = []
  for index in 0..<(bytes.count / 32) {
    let at = index * 32
    let typeAndAttributes = word(at: at + 16)
    guard word(at: at + 24) == 0 else { return nil }
    entries.append(
      StagedMemoryMapEntry(
        base: word(at: at), bytes: word(at: at + 8),
        kind: UInt32(truncatingIfNeeded: typeAndAttributes)))
  }
  return entries
}

private func stagedKernelImageExtent(
  _ image: [UInt8], architecture: KernelImageArchitecture
) throws -> UInt64 {
  try verifyKernelImagePlacementGeometry(image, architecture: architecture).bytes
}

private enum StagedFixtureError: Error {
  case unrepresentable
}

private enum StagedFixtureFirmwareRoot {
  case copiedDeviceTree
  case external
  case standin
}

private struct StagedHandoffFixture {
  let block: [UInt8]
  let blockAddress: UInt64
  let memoryMap: StagedHandoffMemoryMap
  let mapAddress: UInt64
  let info: BootInfo
  let layout: StagedHandoffLayout
  let load: UInt64
  let kernelBase: UInt64
  let ramEnd: UInt64
}

private func stagedHandoffFixture(
  deviceTreeBytes: UInt64,
  dedicatedFirmwareStandin: Bool,
  rootKind: StagedFixtureFirmwareRoot,
  externalFirmwareTable: StagedFirmwareTableRoot? = nil
) throws -> StagedHandoffFixture {
  let architecture = KernelImageArchitecture.rv64
  let page = architecture.pageBytes
  let load: UInt64 = 0x10_0000
  guard
    let layout = StagedHandoffLayout(
      architecture: architecture, pageBytes: page, bootSetBytes: page,
      eventLogBytes: 0, deviceTreeBytes: deviceTreeBytes,
      dedicatedFirmwareStandin: dedicatedFirmwareStandin)
  else { throw StagedFixtureError.unrepresentable }
  let kernelBase = load + layout.bytes
  let kernelBytes = page
  let ramEnd = kernelBase + 8 * page
  guard
    let memoryMap = StagedHandoffMemoryMap(
      ramStart: load, ramEnd: ramEnd, load: load, layout: layout,
      kernelBase: kernelBase, kernelBytes: kernelBytes, pageBytes: page,
      externalFirmwareTable: externalFirmwareTable)
  else { throw StagedFixtureError.unrepresentable }

  let firmwareRoot: UInt64
  switch rootKind {
  case .copiedDeviceTree:
    firmwareRoot = load + layout.deviceTreeOffset
  case .external:
    guard let externalFirmwareTable else { throw StagedFixtureError.unrepresentable }
    firmwareRoot = externalFirmwareTable.base
  case .standin:
    guard let standin = layout.firmwareStandinOffset else { throw StagedFixtureError.unrepresentable }
    firmwareRoot = load + standin
  }

  var info = emptyBootInfo()
  let train = TarwinTrainVersion.current
  info.year = train.year
  info.month = train.month
  info.week = train.week
  info.mapAddress = load + 2 * page
  info.mapCount = UInt64(memoryMap.entries.count)
  info.deviceTree = firmwareRoot
  info.bootSet = load + layout.bootSetOffset
  info.bootSetSize = page
  info.entropy0 = 1
  guard let virtual = kernelImagePosition(architecture, index: 0)
  else { throw StagedFixtureError.unrepresentable }
  info.kernelVirtual = virtual
  info.kernelPhysical = kernelBase

  var block = [UInt8](repeating: 0, count: 4096)
  for offset in 0..<4096 {
    block[offset] = bootInfoByte(info, offset: UInt64(offset))
  }
  return StagedHandoffFixture(
    block: block, blockAddress: load + page, memoryMap: memoryMap,
    mapAddress: load + 2 * page, info: info, layout: layout, load: load,
    kernelBase: kernelBase, ramEnd: ramEnd)
}

private func stagedX64UEFIFixture(
  dedicatedFirmwareStandin: Bool,
  externalFirmwareTable: StagedFirmwareTableRoot? = nil,
  externalUEFISystemTable: StagedFirmwareTableRoot? = nil
) throws -> StagedHandoffFixture {
  let architecture = KernelImageArchitecture.x64
  let page = architecture.pageBytes
  let load: UInt64 = 0x10_0000
  guard
    let layout = StagedHandoffLayout(
      architecture: architecture, pageBytes: page, bootSetBytes: page,
      eventLogBytes: 0, deviceTreeBytes: 0,
      dedicatedFirmwareStandin: dedicatedFirmwareStandin)
  else { throw StagedFixtureError.unrepresentable }
  let kernelBase = load + layout.bytes
  let kernelBytes = page
  let ramEnd = kernelBase + 8 * page
  guard
    let memoryMap = StagedHandoffMemoryMap(
      ramStart: load, ramEnd: ramEnd, load: load, layout: layout,
      kernelBase: kernelBase, kernelBytes: kernelBytes, pageBytes: page,
      externalFirmwareTable: externalFirmwareTable,
      externalUEFISystemTable: externalUEFISystemTable)
  else { throw StagedFixtureError.unrepresentable }

  let standin = layout.firmwareStandinOffset.map { load + $0 } ?? 0
  var info = emptyBootInfo()
  let train = TarwinTrainVersion.current
  info.year = train.year
  info.month = train.month
  info.week = train.week
  info.mapAddress = load + 2 * page
  info.mapCount = UInt64(memoryMap.entries.count)
  info.rsdp = externalFirmwareTable?.base ?? standin
  info.uefiTable = externalUEFISystemTable?.base ?? (standin == 0 ? 0 : standin + 64)
  info.bootSet = load + layout.bootSetOffset
  info.bootSetSize = page
  info.entropy0 = 1
  guard let virtual = kernelImagePosition(architecture, index: 0)
  else { throw StagedFixtureError.unrepresentable }
  info.kernelVirtual = virtual
  info.kernelPhysical = kernelBase

  var block = [UInt8](repeating: 0, count: 4096)
  for offset in 0..<4096 {
    block[offset] = bootInfoByte(info, offset: UInt64(offset))
  }
  return StagedHandoffFixture(
    block: block, blockAddress: load + page, memoryMap: memoryMap,
    mapAddress: load + 2 * page, info: info, layout: layout, load: load,
    kernelBase: kernelBase, ramEnd: ramEnd)
}

private final class StagingBulkCountingBytes: BulkByteSource {
  let bytes: [UInt8]
  private(set) var extentCopies = 0
  private(set) var extentCopyBytes = 0
  private(set) var byteAtCalls = 0

  init(bytes: [UInt8]) { self.bytes = bytes }

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    byteAtCalls += 1
    return bytes[Int(offset)]
  }

  func bytesAt(_ offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= UInt64(bytes.count), count >= 0, UInt64(count) <= UInt64(bytes.count) - offset
    else { return nil }
    extentCopies += 1
    extentCopyBytes += count
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }
}

@Suite struct StagingArtifactTests {
  /// The flat staging placement uses the strictest measured load alignment
  /// for both the first candidate and the stride between candidates. A
  /// handoff-start address aligned only to the architecture page does not
  /// create misaligned low positions.
  @Test func stagedPhysicalPositionsUseTheStrictestLoadAlignment() throws {
    let geometry = try #require(
      KernelImagePlacementGeometry(architecture: .aarch64, bytes: 2 * 16384, alignment: 32768))
    let range: Range<UInt64> = 0x4000..<(0x4000 + 5 * 0x8000)
    #expect(stagedKernelPhysicalPositionCount(in: range, geometry: geometry) == 4)
    #expect(stagedKernelPhysicalBase(in: range, geometry: geometry, rank: 0) == 0x8000)
    #expect(stagedKernelPhysicalBase(in: range, geometry: geometry, rank: 3) == 0x20000)
    #expect(stagedKernelPhysicalBase(in: range, geometry: geometry, rank: 4) == nil)
  }

  /// A staged boot set is evidence only when its kernel member is the image
  /// the staging tool installs; tarboot never measures one kernel and enters
  /// another.
  @Test func bootSetKernelMustBeTheStagedImage() throws {
    let kernel = try stagingKernelImage()
    let archive = try stagingBootSet(kernel: kernel)
    let staged = try StagedBootSet(archive: archive, kernelImage: kernel)
    let kernelRange = Int(staged.kernel.lowerBound)..<Int(staged.kernel.upperBound)
    #expect(archive[kernelRange].elementsEqual(kernel))

    var otherKernel = kernel
    otherKernel[otherKernel.count / 2] ^= 1
    #expect(throws: StagedBootSetRejection.kernelMismatch) {
      try StagedBootSet(archive: archive, kernelImage: otherKernel)
    }
  }

  /// A bulk-capable source proves a multi-chunk member digest through bounded
  /// extent copies, never through one byte-source call per member byte. The
  /// empty input is included because BLAKE3's final-chunk rule makes it a real
  /// digest edge rather than a degenerate absence of work; truncation refuses
  /// instead of producing evidence over substitute bytes.
  @Test func bulkSourcesProveMemberDigestsInBoundedExtents() throws {
    var member = [UInt8](repeating: 0, count: 2 * 1_048_576 + 997)
    for index in member.indices {
      member[index] = UInt8((index * 31 + 7) & 0xff)
    }
    var referenceScratch = BootBlake3Scratch()
    let reference = try #require(
      bootBlake3(
        ArchiveArrayBytes(bytes: member), offset: 0, length: UInt64(member.count),
        scratch: &referenceScratch))
    let source = StagingBulkCountingBytes(bytes: member)
    var proofScratch = BootBlake3Scratch()
    var referenceCopy = reference
    let matches = withUnsafeBytes(of: &referenceCopy) { expected in
      bootSetMemberDigestMatches(
        source, offset: 0, length: UInt64(member.count), expected: expected,
        scratch: &proofScratch)
    }
    #expect(matches && source.extentCopies > 1 && source.byteAtCalls == 0)

    var damaged = member
    damaged[damaged.count - 1] ^= 1
    let damagedSource = StagingBulkCountingBytes(bytes: damaged)
    var damagedScratch = BootBlake3Scratch()
    var damagedReference = reference
    let damagedMatches = withUnsafeBytes(of: &damagedReference) { expected in
      bootSetMemberDigestMatches(
        damagedSource, offset: 0, length: UInt64(member.count), expected: expected,
        scratch: &damagedScratch)
    }
    #expect(!damagedMatches)

    let truncatedSource = StagingBulkCountingBytes(bytes: Array(member.dropLast()))
    var truncatedScratch = BootBlake3Scratch()
    var truncatedReference = reference
    let truncatedMatches = withUnsafeBytes(of: &truncatedReference) { expected in
      bootSetMemberDigestMatches(
        truncatedSource, offset: 0, length: UInt64(member.count), expected: expected,
        scratch: &truncatedScratch)
    }
    #expect(!truncatedMatches)

    var emptyReferenceScratch = BootBlake3Scratch()
    let emptyReference = try #require(
      bootBlake3(
        ArchiveArrayBytes(bytes: []), offset: 0, length: 0,
        scratch: &emptyReferenceScratch))
    let emptySource = StagingBulkCountingBytes(bytes: [1, 2, 3])
    var emptyScratch = BootBlake3Scratch()
    var emptyReferenceCopy = emptyReference
    let emptyMatches = withUnsafeBytes(of: &emptyReferenceCopy) { expected in
      bootSetMemberDigestMatches(
        emptySource, offset: 1, length: 0, expected: expected, scratch: &emptyScratch)
    }
    #expect(emptyMatches && emptySource.extentCopies == 0 && emptySource.byteAtCalls == 0)
  }

  /// A bulk-capable archive source answers both the kernel-member digest proof
  /// and the kernel-member comparison in bounded extent copies rather than one
  /// byte-source call per byte, while the refusal evidence for a substituted
  /// image stays exactly the mismatch. The kernel-sized member here crosses
  /// three chunks in each pass; the timing print is scale evidence and
  /// correctness is the byte-exact admission.
  @Test func bulkSourcesCompareTheKernelMemberInBoundedExtents() throws {
    var kernel = [UInt8](repeating: 0, count: 2 * 1_048_576 + 997)
    for index in kernel.indices {
      kernel[index] = UInt8((index * 31 + 7) & 0xff)
    }
    let archive = try stagingBootSet(kernel: kernel)
    let source = StagingBulkCountingBytes(bytes: archive)
    var staged: StagedBootSet?
    let elapsed = ContinuousClock().measure {
      staged = try? StagedBootSet(archive: source, kernelImage: kernel)
    }
    #expect(
      staged != nil && source.extentCopyBytes >= 2 * kernel.count
        && source.byteAtCalls < kernel.count)
    print("StagedBootSet bulk kernel digest and comparison: \(kernel.count) bytes in \(elapsed)")

    var otherKernel = kernel
    otherKernel[otherKernel.count - 17] ^= 1
    #expect(throws: StagedBootSetRejection.kernelMismatch) {
      try StagedBootSet(archive: source, kernelImage: otherKernel)
    }
  }

  /// The scan behind admission is tarboot's complete-archive scan and the
  /// fixed members prove their directory digests before any bytes are staged.
  @Test func incompleteOrTamperedBootSetsAreNotStaged() throws {
    let kernel = try stagingKernelImage()
    let archive = try stagingBootSet(kernel: kernel)
    let staged = try StagedBootSet(archive: archive, kernelImage: kernel)

    var damaged = archive
    damaged[Int(staged.kernel.lowerBound)] ^= 1
    #expect(throws: StagedBootSetRejection.digestInvalid("kernel")) {
      try StagedBootSet(archive: damaged, kernelImage: kernel)
    }

    let kernelOnly = try packBootSetArchive([BootSetMember(path: "kernel", bytes: kernel)])
    #expect(throws: StagedBootSetRejection.missingMember("boot.json")) {
      try StagedBootSet(archive: kernelOnly, kernelImage: kernel)
    }
  }

  /// A verified staged boot set hands the kernel the configuration tarboot
  /// would publish: its admitted option word and selected slot verbatim, and
  /// its debug-image security bit without disturbing the platform's other
  /// security evidence.
  @Test func verifiedBootSetConfigurationPopulatesTheHandoff() throws {
    let configuration =
      "{\"flags\":[],\"kernelOptions\":[4],\"securityVersion\":9,\"slot\":\"B\"}"
    let fixture = try verificationBootSet(configuration: configuration)
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    var initial = emptyBootInfo()
    initial.security = 1 | 2 | 8

    let handoff = bootInfoForVerifiedStagedBootSet(initial, bootSet: admitted)
    #expect(handoff.options == 0x10 && handoff.slot == 1 && handoff.security == (1 | 8))
  }

  /// A signed debug configuration sets the handoff's debug-image bit while
  /// preserving the platform security evidence around it.
  @Test func debugBootSetConfigurationSetsTheDebugHandoffBit() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    var initial = emptyBootInfo()
    initial.security = 1 | 8

    let handoff = bootInfoForVerifiedStagedBootSet(initial, bootSet: admitted)
    #expect(handoff.security == (1 | 2 | 8))
  }

  /// The installation's driver policy is part of staging admission: an
  /// archive carrying a boot driver cannot be staged as a driverless set.
  @Test func verifiedBootSetRequiresTheInstallationDriverPolicy() throws {
    let fixture = try verificationBootSet()
    #expect(throws: StagedBootSetRejection.self) {
      try VerifiedStagedBootSet(
        archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
        driverNames: [])
    }
  }

  /// A file-backed archive passes exactly the admission and image proofs of
  /// its in-memory bytes while the source remains a bounded window rather
  /// than a retained archive array.
  @Test func fileBackedBootSetAdmissionMatchesInMemoryProof() throws {
    let fixture = try verificationBootSet()
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-stage-test-" + UUID().uuidString)
    try Data(fixture.archive).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let source = try #require(ArchiveFileByteSource.open(file.path))

    let admitted = try VerifiedStagedBootSet(
      archive: source, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let memory = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])

    #expect(
      admitted.staged.archiveBytes == UInt64(fixture.archive.count)
        && admitted.staged.kernel == memory.staged.kernel
        && admitted.staged.configuration == memory.staged.configuration
        && admitted.verification == memory.verification && !source.failed)
  }

  /// The copy boundary writes exactly the admitted stream at the requested
  /// sparse-image offset and measures PCR evidence from those copied bytes,
  /// not from a second resident archive snapshot.
  @Test func streamedArchiveCopyWritesAndMeasuresExactBytes() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-copy-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveFile = directory.appendingPathComponent("boot-set.tira")
    let outputFile = directory.appendingPathComponent("memory.image")
    try Data(fixture.archive).write(to: archiveFile)
    try Data().write(to: outputFile)
    let output = try FileHandle(forWritingTo: outputFile)
    let offset: UInt64 = 8192

    let measurements = try copyBootSetArchiveFile(
      at: archiveFile.path, byteCount: admitted.staged.archiveBytes,
      configuration: admitted.staged.configuration,
      expectedBLAKE3: admitted.verification.archiveBLAKE3Digest,
      to: output, at: offset)
    try output.close()

    let written = [UInt8](try Data(contentsOf: outputFile))
    let archiveEnd = Int(offset) + fixture.archive.count
    let copiedArchive = Array(written[Int(offset)..<archiveEnd])
    let configurationRange = Int(admitted.staged.configuration.lowerBound)..<Int(
      admitted.staged.configuration.upperBound)
    let configurationBytes = Array(fixture.archive[configurationRange])
    let archiveReference = try #require(
      fixture.archive.withUnsafeBytes { bootMeasurementSHA256($0) })
    let configurationReference = try #require(
      configurationBytes.withUnsafeBytes { bootMeasurementSHA256($0) })
    #expect(
      written.count == archiveEnd && copiedArchive == fixture.archive
        && written[..<Int(offset)].allSatisfy { $0 == 0 }
        && stagedDigestBytes(measurements.archiveSHA256) == stagedDigestBytes(archiveReference)
        && stagedDigestBytes(measurements.configurationSHA256)
          == stagedDigestBytes(configurationReference))
  }

  /// Verification's BLAKE3 proof is replayed over the copied stream: when a
  /// file changes after admission, copying refuses the mutation instead of
  /// installing unverified bytes with freshly measured evidence.
  @Test func streamedArchiveCopyRefusesMutationAfterVerification() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-copy-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveFile = directory.appendingPathComponent("boot-set.tira")
    let outputFile = directory.appendingPathComponent("memory.image")
    var mutated = fixture.archive
    mutated[mutated.count - 1] ^= 1
    try Data(mutated).write(to: archiveFile)
    try Data().write(to: outputFile)
    let output = try FileHandle(forWritingTo: outputFile)
    defer { try? output.close() }

    #expect(throws: BootSetArchiveCopyRejection.archiveChanged) {
      try copyBootSetArchiveFile(
        at: archiveFile.path, byteCount: admitted.staged.archiveBytes,
        configuration: admitted.staged.configuration,
        expectedBLAKE3: admitted.verification.archiveBLAKE3Digest,
        to: output, at: 0)
    }
  }

  /// The release-facing staging command is itself the integration boundary:
  /// given a verified boot-set file, it must install one complete sparse
  /// memory image whose boot block, copied archive, unwritten padding, event
  /// evidence and exact kernel extent all agree.
  @Test func stagingCommandInstallsAMeasuredSparseMemoryImage() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-stage-command-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveURL = directory.appendingPathComponent("boot-set.tira")
    let kernelURL = directory.appendingPathComponent("kernel.timg")
    let outputURL = directory.appendingPathComponent("memory.image")
    try Data(fixture.archive).write(to: archiveURL)
    try Data(fixture.kernel).write(to: kernelURL)

    let load: UInt64 = 0x100000
    let ramBytes: UInt64 = 0x4000000
    _ = try runImageToolSuccessfully("tarwin-image-stage", arguments: [
      "aarch64", kernelURL.path, outputURL.path,
      "--load", "0x100000", "--ram", "0x100000:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--boot-set", archiveURL.path, "--driver", bootDriverPath,
    ])

    let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
    let fileSize = try #require((attributes[.size] as? NSNumber)?.uint64Value)
    let input = try FileHandle(forReadingFrom: outputURL)
    defer { try? input.close() }
    let page = KernelImageArchitecture.aarch64.pageBytes
    let blockBytes = try stagedFileBytes(input, at: page, count: 4096)
    let info = try #require(decodedStagedBootInfo(blockBytes, at: load + page))
    let bootSetOffset = info.bootSet - load
    let copiedArchive = try stagedFileBytes(
      input, at: bootSetOffset, count: fixture.archive.count)
    let archiveEnd = bootSetOffset + UInt64(fixture.archive.count)
    let archivePageEnd = (archiveEnd + page - 1) & ~(page - 1)
    let paddingCount = Int(archivePageEnd - archiveEnd)
    var paddingIsZero = true
    if paddingCount != 0 {
      paddingIsZero = try stagedFileBytes(input, at: archiveEnd, count: paddingCount)
        .allSatisfy { $0 == 0 }
    }
    let logBytes = try stagedFileBytes(
      input, at: info.logAddress - load, count: Int(info.logSize))
    let configurationRange = Int(admitted.staged.configuration.lowerBound)..<Int(
      admitted.staged.configuration.upperBound)
    let configurationBytes = Array(fixture.archive[configurationRange])
    let archiveReference = try #require(
      fixture.archive.withUnsafeBytes { bootMeasurementSHA256($0) })
    let configurationReference = try #require(
      configurationBytes.withUnsafeBytes { bootMeasurementSHA256($0) })
    let replay = logBytes.withUnsafeBytes {
      replayColdFirmwarePCRs(
        $0, archive: archiveReference, configuration: configurationReference,
        dedicatedBanks: false)
    }
    let kernelExtent = try stagedKernelImageExtent(fixture.kernel, architecture: .aarch64)
    let expectedFileSize = info.kernelPhysical - load + kernelExtent

    #expect(
      info.bootSetSize == UInt64(fixture.archive.count)
        && copiedArchive == fixture.archive
        && paddingIsZero
        && replay != nil
        && fileSize == expectedFileSize
        && fileSize <= ramBytes)
  }

  /// The x64 release-facing command publishes the complete BO-037 firmware
  /// pair, not only an RSDP. Explicit machine-resident roots are carried into
  /// the block exactly, their shared backing page is reserved rather than
  /// usable, and the emitted block and map pass the ownership consumer.
  @Test func x64StagingCommandPublishesABackedExplicitUEFIPair() throws {
    let kernel = try stagingX64KernelImage()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-stage-x64-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let kernelURL = directory.appendingPathComponent("kernel.timg")
    let outputURL = directory.appendingPathComponent("memory.image")
    try Data(kernel).write(to: kernelURL)

    let load: UInt64 = 0x100000
    _ = try runImageToolSuccessfully("tarwin-image-stage", arguments: [
      "x64", kernelURL.path, outputURL.path,
      "--load", "0x100000", "--ram", "0x0:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--firmware-table", "0x1000", "--uefi-system-table", "0x1040",
    ])

    let input = try FileHandle(forReadingFrom: outputURL)
    defer { try? input.close() }
    let page = KernelImageArchitecture.x64.pageBytes
    let blockBytes = try stagedFileBytes(input, at: page, count: 4096)
    let info = try #require(decodedStagedBootInfo(blockBytes, at: load + page))
    let mapBytes = try stagedFileBytes(
      input, at: info.mapAddress - load, count: Int(info.mapCount) * 32)
    let entries = try #require(decodedStagedMemoryMapEntries(mapBytes))
    let backingCoversRSDP = entries.contains { entry in
      entry.kind == 1 && entry.base <= info.rsdp && info.rsdp + 36 <= entry.base + entry.bytes
    }
    let backingCoversUEFI = entries.contains { entry in
      entry.kind == 1 && entry.base <= info.uefiTable
        && info.uefiTable + 120 <= entry.base + entry.bytes
    }
    let backingIsNotUsable = !entries.contains { entry in
      entry.kind == 0 && entry.base < 0x2000 && 0x1000 < entry.base + entry.bytes
    }
    var admitted = false
    blockBytes.withUnsafeBytes { blockRaw in
      mapBytes.withUnsafeBytes { mapRaw in
        if case .success = admitHandoffOwnership(
          block: blockRaw, at: load + page,
          map: mapRaw, at: info.mapAddress)
        { admitted = true }
      }
    }

    #expect(
      info.rsdp == 0x1000 && info.uefiTable == 0x1040
        && backingCoversRSDP && backingCoversUEFI && backingIsNotUsable && admitted)
  }

  /// `--machine-entry` is an rv64 firmware-contract option, not a benign
  /// architecture-local spelling the other staging modes may ignore.
  @Test func stagingCommandRejectsMachineEntryOutsideRV64() throws {
    for architecture in ["aarch64", "x64"] {
      let result = try runImageToolProcess("tarwin-image-stage", arguments: [
        architecture, "kernel.timg", "memory.image",
        "--load", "0x100000", "--ram", "0x0:0x4000000", "--machine-entry",
      ])
      #expect(result.exitStatus != 0)
      #expect(result.stderr.contains("--machine-entry is for rv64"))
    }
  }

  /// The machine-mode stand-in assembles device addresses as complete rv64
  /// constants and keeps the SRST type split exact: shutdown is the SiFive
  /// finisher's power-down command, while cold and warm reboot reach its
  /// reset command. A CLINT or test finisher above the signed 32-bit
  /// LUI/ADDI range remains exact firmware data rather than an assembler
  /// precondition.
  @Test func machineEntryFirmwareCarriesFullWidthDevicesAndExactResetCommands() throws {
    func addiParts(_ word: UInt32) -> (rd: UInt32, rs: UInt32, imm: Int32)? {
      guard word & 0x7f == 0x13, (word >> 12) & 7 == 0 else { return nil }
      var imm = Int32(word >> 20)
      if imm & 0x800 != 0 { imm |= ~0xfff }
      return ((word >> 7) & 31, (word >> 15) & 31, imm)
    }
    func slliParts(_ word: UInt32) -> (rd: UInt32, rs: UInt32, shift: UInt32)? {
      guard word & 0x7f == 0x13, (word >> 12) & 7 == 1, word >> 26 == 0 else { return nil }
      return ((word >> 7) & 31, (word >> 15) & 31, (word >> 20) & 0x3f)
    }
    func constantInStream(_ words: [UInt32], at start: Int) -> (register: UInt32, value: UInt64)? {
      guard let first = addiParts(words[start]), first.rs == 0, first.imm >= 0,
        first.imm < 16
      else { return nil }
      var value = UInt64(first.imm)
      var at = start + 1
      for _ in 0..<5 {
        guard at < words.count, let shift = slliParts(words[at]), shift.rd == first.rd,
          shift.rs == first.rd, shift.shift == 12
        else { return nil }
        at += 1
        value <<= 12
        var chunk: UInt64 = 0
        var pieces = 0
        while pieces < 3, at < words.count, let add = addiParts(words[at]),
          add.rd == first.rd, add.rs == first.rd, add.imm >= 0
        {
          chunk += UInt64(add.imm)
          pieces += 1
          at += 1
        }
        guard chunk < 4096 else { return nil }
        value = value &+ chunk
      }
      return (first.rd, value)
    }
    func constant32InStream(_ words: [UInt32], at start: Int) -> (register: UInt32, value: UInt32)? {
      guard start + 1 < words.count, words[start] & 0x7f == 0x37,
        let add = addiParts(words[start + 1])
      else { return nil }
      let register = (words[start] >> 7) & 31
      guard add.rd == register, add.rs == register else { return nil }
      let upper = Int32(bitPattern: (words[start] >> 12) << 12)
      return (register, UInt32(bitPattern: upper &+ add.imm))
    }

    let kernel = try stagingRV64KernelImage()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-stage-machine-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let kernelURL = directory.appendingPathComponent("kernel.timg")
    let outputURL = directory.appendingPathComponent("memory.image")
    try Data(kernel).write(to: kernelURL)
    let clint: UInt64 = 0x1_0000_0000
    let reset: UInt64 = 0xffff_8000_0000_0000

    _ = try runImageToolSuccessfully("tarwin-image-stage", arguments: [
      "rv64", kernelURL.path, outputURL.path,
      "--load", "0x100000", "--ram", "0x1000:0x4000000",
      "--seed", String(repeating: "ff", count: 64), "--machine-entry",
      "--machine-clint", "0x" + String(clint, radix: 16),
      "--machine-reset", "0x" + String(reset, radix: 16),
    ])

    let input = try FileHandle(forReadingFrom: outputURL)
    defer { try? input.close() }
    let entryBytes = try stagedFileBytes(input, at: 0, count: 3072)
    var words: [UInt32] = []
    for index in stride(from: 0, to: entryBytes.count, by: 4) {
      var word: UInt32 = 0
      for byte in 0..<4 { word |= UInt32(entryBytes[index + byte]) << UInt32(byte * 8) }
      words.append(word)
    }
    func streamContains64(_ value: UInt64) -> Bool {
      let low = UInt32(truncatingIfNeeded: value)
      let high = UInt32(truncatingIfNeeded: value >> 32)
      for index in words.indices.dropLast() where words[index] == low && words[index + 1] == high {
        return true
      }
      return false
    }
    var constants: [UInt32: [UInt64]] = [:]
    for index in words.indices.dropLast(16) {
      if let constant = constantInStream(words, at: index) {
        constants[constant.register, default: []].append(constant.value)
      }
    }
    // The SRST tail is the exact six-word type split:
    //   li a1,0x5555; beqz a0,+12; li a1,0x7777; sw a1,0(t0)
    // Each 16-bit command's `li` is its LUI/ADDI pair. Type zero powers
    // down and either nonzero valid type resets. The
    // branch word is BEQ x10,x0 with displacement twelve; the store word is
    // SW x11,0(x5). Those architectural scratch choices are part of this
    // exact stand-in.
    let branchToFinisherWrite = UInt32(10) << 15 | UInt32(6) << 8 | 0x63
    let storeFinisherCommand = UInt32(11) << 20 | UInt32(5) << 15 | UInt32(2) << 12 | 0x23
    var exactResetTail = false
    var constants32: [UInt32: [UInt32]] = [:]
    for index in words.indices.dropLast(5) {
      if let constant = constant32InStream(words, at: index) {
        constants32[constant.register, default: []].append(constant.value)
      }
      if let powerDownCommand = constant32InStream(words, at: index),
        powerDownCommand == (11, 0x5555),
        words[index + 2] == branchToFinisherWrite,
        let resetCommand = constant32InStream(words, at: index + 3),
        resetCommand == (11, 0x7777),
        words[index + 5] == storeFinisherCommand
      {
        exactResetTail = true
      }
    }

    // The IPI, remote-fence and timer stand-in is visible in the artifact
    // rather than only in the assembler that produced it: the probe constants
    // are EIDs `sPI`, `RFNC` and `TIME`; slot bytes 48, 49 and 50 are the
    // per-hart firmware marks; MSIP delivery is a word store through the
    // CLINT base; and both the running-hart trap path and the stopped-hart
    // wake path consume the marks. The full-width machine-software and
    // machine-timer cause constants distinguish those interrupts from a
    // supervisor ECALL before mepc is advanced.
    let setInterruptBit = UInt32(0x344) << 20 | UInt32(6) << 15 | UInt32(2) << 12 | 0x73
    let clearInterruptBit = UInt32(0x344) << 20 | UInt32(6) << 15 | UInt32(3) << 12 | 0x73
    let loadSoftwareBit = UInt32(2) << 20 | UInt32(6) << 7 | 0x13
    let loadTimerBit = UInt32(0x20) << 20 | UInt32(6) << 7 | 0x13
    let storeTimerCompareInfinity = UInt32(6) << 20 | UInt32(13) << 15 | UInt32(3) << 12 | 0x23
    let runningTimerEnables = UInt32(0x88) << 20 | UInt32(6) << 7 | 0x13
    let readMachineTime = UInt32(13) << 15 | UInt32(3) << 12 | UInt32(5) << 7 | 0x3
    // bgeu t0,a0 is the unsigned present/past-or-future decision. Its
    // twelve-byte displacement skips exactly the future-only pending-bit
    // clear and lands on the shared successful return sequence.
    let timeCompareBranch = UInt32(10) << 20 | UInt32(5) << 15 | UInt32(7) << 12 | UInt32(6) << 8 | 0x63
    func containsAdjacentPair(_ first: UInt32, _ second: UInt32) -> Bool {
      for index in words.indices.dropLast() where words[index] == first && words[index + 1] == second {
        return true
      }
      return false
    }
    let storeIpiMark = UInt32(1) << 25 | UInt32(10) << 20 | UInt32(6) << 15
      | UInt32(16) << 7 | 0x23
    let storeFenceMark = UInt32(1) << 25 | UInt32(10) << 20 | UInt32(6) << 15
      | UInt32(17) << 7 | 0x23
    let storeAddressFenceMark = UInt32(1) << 25 | UInt32(10) << 20 | UInt32(6) << 15
      | UInt32(18) << 7 | 0x23
    let writeMachineSoftware = UInt32(10) << 20 | UInt32(6) << 15 | UInt32(2) << 12 | 0x23
    let loadIpiMark = UInt32(48) << 20 | UInt32(5) << 15 | UInt32(4) << 12
      | UInt32(6) << 7 | 0x03
    let loadFenceMark = UInt32(49) << 20 | UInt32(5) << 15 | UInt32(4) << 12
      | UInt32(6) << 7 | 0x03
    let loadAddressFenceMark = UInt32(50) << 20 | UInt32(5) << 15 | UInt32(4) << 12
      | UInt32(6) << 7 | 0x03

    // Full-width machine input addresses are data evidence: immediate
    // generation must never make a valid high CLINT or finisher address outgrow
    // the fixed firmware page. The machine-software and machine-timer causes
    // remain constant immediate streams because they are fixed architecture,
    // not staging input.
    #expect(streamContains64(clint) && streamContains64(reset))
    // The RAM bounds HSM compares against are data beside those device
    // addresses, including their nonzero start and exclusive end.
    #expect(streamContains64(0x1000) && streamContains64(0x400_1000))
    #expect(constants[13]?.contains(0x8000_0000_0000_0003) == true)
    #expect(constants[13]?.contains(0x8000_0000_0000_0007) == true)
    #expect(constants32[6]?.contains(0x73_5049) == true)
    #expect(constants32[6]?.contains(0x5246_4e43) == true)
    #expect(constants32[6]?.contains(0x5449_4d45) == true)
    // BASE is complete rather than probe-only: the implementation identity
    // is the stand-in's implementation-specific `TSBI` word and the three
    // machine identities are read from their real M-mode CSRs into a1.
    func machineIdentityRead(_ csr: UInt32) -> UInt32 {
      csr << 20 | UInt32(2) << 12 | UInt32(11) << 7 | 0x73
    }
    #expect(constants32[11]?.contains(0x5453_4249) == true)
    #expect(words.contains(machineIdentityRead(0xf11)))
    #expect(words.contains(machineIdentityRead(0xf12)))
    #expect(words.contains(machineIdentityRead(0xf13)))
    #expect(containsAdjacentPair(loadSoftwareBit, setInterruptBit))
    #expect(words.contains(storeIpiMark) && words.contains(storeFenceMark))
    #expect(words.contains(storeAddressFenceMark))
    #expect(words.contains(writeMachineSoftware))
    #expect(words.contains(loadIpiMark) && words.contains(loadFenceMark))
    #expect(words.contains(loadAddressFenceMark))
    // FENCE.I and the whole-address-space SFENCE.VMA used for both SBI
    // SFENCE forms are exact architectural words in the artifact. RFENCE
    // dispatch admits function identifiers zero through two with one
    // unsigned BGEU a6,t1 bound; the hypervisor-only HFENCE functions keep
    // the extension's unsupported answer.
    #expect(words.contains(0x100f) && words.contains(0x1200_0073))
    #expect(
      words.contains {
        $0 & 0x7f == 0x63 && ($0 >> 12) & 7 == 7 && ($0 >> 15) & 31 == 16
          && ($0 >> 20) & 31 == 6
      })
    // The enlarged firmware puts its supervisor entry beyond one signed
    // twelve-bit PC correction. The handoff register adjustment therefore
    // begins with an exact full negative immediate rather than trapping in
    // the staging assembler.
    #expect(words.contains(0x800 << 20 | UInt32(11) << 15 | UInt32(11) << 7 | 0x13))
    // TIME is also exact machine evidence: reset retires unknown comparator
    // state, a running hart enables MTIE beside MSIE, expiry retires the
    // level-sensitive comparator by storing the infinitely-future deadline
    // before publishing STIP, and set_timer reads MTIME so only a future
    // replacement clears the older supervisor pending bit.
    #expect(words.contains(runningTimerEnables))
    #expect(words.filter { $0 == storeTimerCompareInfinity }.count >= 4)
    #expect(containsAdjacentPair(loadTimerBit, setInterruptBit))
    #expect(containsAdjacentPair(loadTimerBit, clearInterruptBit))
    #expect(containsAdjacentPair(readMachineTime, timeCompareBranch))
    // HSM suspend is also instruction evidence, not only a dispatch constant:
    // both default states arm every local wake bit in mie, explicitly demand
    // one of those bits in mip after WFI because WFI may be a NOP, and the
    // firmware contains their two independent wait loops. Bit seven is MTIE,
    // so a hardware timer rather than only firmware IPI delivery can end the
    // suspended wait.
    let wakeEnables = UInt32(0x2aa) << 20 | UInt32(6) << 7 | 0x13
    let readPending = UInt32(0x344) << 20 | UInt32(2) << 12 | UInt32(6) << 7 | 0x73
    let waitForInterrupt = UInt32(0x1050_0073)
    #expect(words.filter { $0 == wakeEnables }.count == 2)
    #expect(words.filter { $0 == readPending }.count == 2)
    #expect(words.filter { $0 == waitForInterrupt }.count >= 4)
    // HSM's invalid-address answer exists beside invalid-parameter input:
    // start and non-retentive resume addresses are physical-memory evidence,
    // not opaque register bits the stand-in blindly jumps to.
    let invalidAddress = UInt32(0xffb) << 20 | UInt32(10) << 7 | 0x13
    #expect(words.contains(invalidAddress))
    // Simultaneous hart_start calls are one atomic ownership transition, not
    // two racing operand writers. The acquire LR, ownership SC and ordered
    // publication swap operate on a3 through the slot address in t1, with the
    // delivery fences separating message memory from its interrupt edge.
    #expect(words.contains(0x1403_36af))
    #expect(words.contains(0x18d3_36af))
    #expect(words.contains(0x0ed3_36af))
    #expect(words.contains(0x0330_000f) && words.contains(0x0220_000f))
    #expect(exactResetTail)
  }

  /// End-of-RAM reservations are integer input validation, not arithmetic
  /// that may wrap until the framebuffer appears to fit inside one page.
  @Test func stagingCommandRejectsWrappedEndOfRamReservationArithmetic() throws {
    let result = try runImageToolProcess("tarwin-image-stage", arguments: [
      "x64", "kernel.timg", "memory.image",
      "--load", "0x1000", "--ram", "0x0:0xfffffffffffff000",
      "--panic-record", "0xffffffffffffe000", "--debug-console",
    ])
    #expect(result.exitStatus != 0)
    #expect(result.stderr.contains("--debug-console and --panic-record do not fit inside --ram"))
  }

  /// The RAM option's contract is containment of the load address, not only
  /// a lower bound somewhere before it.
  @Test func stagingCommandRejectsRamThatDoesNotContainLoad() throws {
    let result = try runImageToolProcess("tarwin-image-stage", arguments: [
      "x64", "kernel.timg", "memory.image",
      "--load", "0x2000", "--ram", "0x0:0x1000",
    ])
    #expect(result.exitStatus != 0)
    #expect(result.stderr.contains("--ram needs <start>:<bytes> containing --load"))
  }

  /// Signed staging is the production artifact boundary rather than a debug
  /// convenience: the detached archive proof, the kernel member's own proof,
  /// their common enrolled signer and every non-kernel native-image proof all
  /// authenticate before the memory image exists, while one changed signature
  /// byte refuses staging without leaving an output artifact.
  @Test func stagingCommandAuthenticatesSignedBootSetAndRefusesTamperedProof() throws {
    let fixture = try stagingSignedBootSet()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-stage-signed-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func write(_ bytes: [UInt8], _ name: String) throws -> String {
      let url = directory.appendingPathComponent(name)
      try Data(bytes).write(to: url)
      return url.path
    }
    let archive = try write(fixture.archive, "boot-set.tira")
    let kernel = try write(fixture.kernel, "kernel.timg")
    let envelope = try write(fixture.envelope, "boot-set.tsg1")
    let root = try write(fixture.root, "root.der")
    let revocations = try write(fixture.revocations, "revocations.trv1")
    let output = directory.appendingPathComponent("memory.image").path

    _ = try runImageToolSuccessfully("tarwin-image-stage", arguments: [
      "aarch64", kernel, output,
      "--load", "0x100000", "--ram", "0x100000:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--boot-set", archive, "--driver", bootDriverPath,
      "--signature", envelope, "--enrolled-root", "release=\(root)",
      "--revocations", revocations, "--at", String(testChainValidAt),
    ])
    #expect(FileManager.default.fileExists(atPath: output))

    var tampered = fixture.envelope
    tampered[tampered.count - 1] ^= 1
    let tamperedEnvelope = try write(tampered, "tampered.tsg1")
    let refusedOutput = directory.appendingPathComponent("refused.image").path
    let result = try runImageToolProcess("tarwin-image-stage", arguments: [
      "aarch64", kernel, refusedOutput,
      "--load", "0x100000", "--ram", "0x100000:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--boot-set", archive, "--driver", bootDriverPath,
      "--signature", tamperedEnvelope, "--enrolled-root", "release=\(root)",
      "--revocations", revocations, "--at", String(testChainValidAt),
    ])
    #expect(result.exitStatus != 0)
    #expect(!result.stderr.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: refusedOutput))
  }

  /// The staged log is not a label-only artifact: the kernel consumer's own
  /// replay proves the exact archive and canonical configuration digests in
  /// PCR order over the bytes the handoff copies.
  @Test func measuredBootEventLogReplaysTheExactBootSetMeasurements() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let archiveDigest = try #require(stagedTestSHA256(fixture.archive, chunkBytes: 17))
    let configurationRange = Int(admitted.staged.configuration.lowerBound)..<Int(
      admitted.staged.configuration.upperBound)
    let configurationBytes = Array(fixture.archive[configurationRange])
    let configurationDigest = try #require(stagedTestSHA256(configurationBytes, chunkBytes: 7))
    let archiveReference = try #require(
      fixture.archive.withUnsafeBytes { bootMeasurementSHA256($0) })
    let configurationReference = try #require(
      configurationBytes.withUnsafeBytes { bootMeasurementSHA256($0) })
    let log = try #require(
      stagedBootEventLog(
        archiveDigest: archiveDigest, configurationDigest: configurationDigest))

    let replay = log.withUnsafeBytes {
      replayColdFirmwarePCRs(
        $0, archive: archiveReference, configuration: configurationReference,
        dedicatedBanks: false)
    }
    #expect(replay != nil && log.count == Int(socBootEventLogBytes(developerMode: false)))
  }

  /// Explicitly staged developer mode is measured exactly once behind the
  /// configuration, so its handoff evidence differs from a normal boot in
  /// the same way tarboot's TPM boot does.
  @Test func developerModeBootEventLogRecordsItsMeasuredStatement() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let archiveDigest = try #require(stagedTestSHA256(fixture.archive, chunkBytes: 64))
    let configurationRange = Int(admitted.staged.configuration.lowerBound)..<Int(
      admitted.staged.configuration.upperBound)
    let configurationDigest = try #require(
      stagedTestSHA256(Array(fixture.archive[configurationRange]), chunkBytes: 3))
    let log = try #require(
      stagedBootEventLog(
        archiveDigest: archiveDigest, configurationDigest: configurationDigest,
        developerMode: true))

    let developerMode = log.withUnsafeBytes { eventLogDeveloperMode($0) }
    #expect(
      developerMode == true && log.count == Int(socBootEventLogBytes(developerMode: true)))
  }

  /// The staging layout owns the archive's whole final page, keeps optional
  /// firmware evidence disjoint behind it and only then places x64's tables.
  @Test func handoffLayoutOwnsWholeArtifactPagesInOrder() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let bootSetBytes = page + 1
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .x64, pageBytes: page, bootSetBytes: bootSetBytes,
        eventLogBytes: 200, deviceTreeBytes: 100, dedicatedFirmwareStandin: true))

    #expect(layout.bootSetReservedBytes % page == 0)
    #expect(layout.bootSetReservedBytes >= bootSetBytes)
    #expect(layout.bootSetReservedBytes - bootSetBytes < page)
    let standin = try #require(layout.firmwareStandinOffset)
    #expect(standin == layout.bootSetOffset + layout.bootSetReservedBytes)
    #expect(layout.eventLogOffset == standin + page)
    #expect(layout.eventLogReservedBytes == page)
    #expect(layout.deviceTreeOffset == layout.eventLogOffset + page)
    #expect(layout.deviceTreeReservedBytes % page == 0)
    #expect(layout.deviceTreeReservedBytes >= 100)
    #expect(layout.deviceTreeReservedBytes - 100 < page)
    let tables = try #require(layout.architectureTableOffset)
    #expect(tables == layout.deviceTreeOffset + layout.deviceTreeReservedBytes)
    #expect(layout.bytes == tables + stagedX64IdentityTablePages * page)
    #expect(layout.pages * page == layout.bytes)
  }

  /// An empty boot set remains exactly one page when real firmware evidence
  /// means no separate compatibility stand-in page has to be laid out.
  @Test func emptyBootSetWithoutAStandinKeepsTheCompactLayout() throws {
    let page = KernelImageArchitecture.aarch64.pageBytes
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .aarch64, pageBytes: page, bootSetBytes: page,
        eventLogBytes: 0, deviceTreeBytes: 40, dedicatedFirmwareStandin: false))

    #expect(layout.bootSetReservedBytes == page)
    #expect(layout.firmwareStandinOffset == nil)
    #expect(layout.eventLogReservedBytes == 0)
    #expect(layout.deviceTreeOffset == layout.bootSetOffset + page)
    #expect(layout.architectureTableOffset == nil)
  }

  /// A copied device tree is firmware backing owned as reserved memory. The
  /// exact serialized block and map pass tarboot's ownership admission rather
  /// than merely having the shape the staging writer intended.
  @Test func copiedDeviceTreeBackingIsReservedAndTheHandoffAdmits() throws {
    let fixture = try stagedHandoffFixture(
      deviceTreeBytes: 40, dedicatedFirmwareStandin: false, rootKind: .copiedDeviceTree)
    let root = fixture.info.deviceTree
    let backing = fixture.memoryMap.entries.first { entry in
      entry.kind == 1 && entry.base <= root && root + 40 <= entry.base + entry.bytes
    }
    var admitted = false
    if case .success = admitStagedHandoffOwnership(
      block: fixture.block, at: fixture.blockAddress,
      memoryMap: fixture.memoryMap, at: fixture.mapAddress)
    { admitted = true }

    #expect(backing != nil && admitted)
  }

  /// A machine-resident table outside the flat image still needs ownership:
  /// its page backing is carved out of usable memory, never silently left for
  /// the kernel allocator, and the resulting handoff admits.
  @Test func residentFirmwareTableBackingIsCarvedFromUsableMemoryAndAdmits() throws {
    let page = KernelImageArchitecture.rv64.pageBytes
    let load: UInt64 = 0x10_0000
    // With no copied tree, event log or stand-in the layout is four pages:
    // entry, block, map and boot set. The kernel follows it and this aligned
    // but not page-aligned root is one page beyond the kernel reservation,
    // inside the otherwise usable tail.
    let externalBase = load + 6 * page + 8
    let backingBase = externalBase & ~(page - 1)
    let backingEnd = backingBase + page
    let root = try #require(
      StagedFirmwareTableRoot(base: externalBase, structuralBytes: 40, alignment: 8))
    let fixture = try stagedHandoffFixture(
      deviceTreeBytes: 0, dedicatedFirmwareStandin: false, rootKind: .external,
      externalFirmwareTable: root)
    let backingCovers = fixture.memoryMap.entries.contains { entry in
      entry.kind == 1 && entry.base <= externalBase
        && externalBase + 40 <= entry.base + entry.bytes
    }
    let usableOverlaps = fixture.memoryMap.entries.contains { entry in
      entry.kind == 0 && entry.base < backingEnd && backingBase < entry.base + entry.bytes
    }
    var admitted = false
    if case .success = admitStagedHandoffOwnership(
      block: fixture.block, at: fixture.blockAddress,
      memoryMap: fixture.memoryMap, at: fixture.mapAddress)
    { admitted = true }

    #expect(backingCovers && !usableOverlaps && admitted)
  }

  /// Reserved backing is not ownership arithmetic that can absorb another
  /// handoff object: a resident table overlapping the kernel reservation has
  /// no representable memory map at all.
  @Test func residentFirmwareTableBackingCannotShareTheKernelReservation() throws {
    let architecture = KernelImageArchitecture.rv64
    let page = architecture.pageBytes
    let load: UInt64 = 0x10_0000
    let layout = try #require(
      StagedHandoffLayout(
        architecture: architecture, pageBytes: page, bootSetBytes: page,
        eventLogBytes: 0, deviceTreeBytes: 0, dedicatedFirmwareStandin: false))
    let kernelBase = load + layout.bytes
    let root = try #require(
      StagedFirmwareTableRoot(base: kernelBase, structuralBytes: 40, alignment: 8))

    #expect(
      StagedHandoffMemoryMap(
        ramStart: load, ramEnd: kernelBase + 8 * page, load: load, layout: layout,
        kernelBase: kernelBase, kernelBytes: page, pageBytes: page,
        externalFirmwareTable: root)
        == nil)
  }

  /// The compatibility zeroed firmware stand-in is reserved backing rather
  /// than boot information, so even that bring-up artifact cannot be handed
  /// to the allocator or confused with the TBIB/map ownership extent.
  @Test func compatibilityFirmwareStandinIsReservedBackingAndAdmits() throws {
    let fixture = try stagedHandoffFixture(
      deviceTreeBytes: 0, dedicatedFirmwareStandin: true, rootKind: .standin)
    let standin = try #require(fixture.layout.firmwareStandinOffset)
    let entry = fixture.memoryMap.entries.first { $0.base == fixture.load + standin }
    var admitted = false
    if case .success = admitStagedHandoffOwnership(
      block: fixture.block, at: fixture.blockAddress,
      memoryMap: fixture.memoryMap, at: fixture.mapAddress)
    { admitted = true }

    #expect(entry?.kind == 1 && admitted)
  }

  /// The x64 compatibility stand-in is not half a UEFI handoff: the RSDP and
  /// fixed system-table prefixes are disjoint aligned objects in backed
  /// reserved memory, and the exact serialized handoff admits.
  @Test func x64CompatibilityStandinPublishesABackedUEFIPair() throws {
    let fixture = try stagedX64UEFIFixture(dedicatedFirmwareStandin: true)
    let standin = try #require(fixture.layout.firmwareStandinOffset) + fixture.load
    let info = fixture.info
    let backingCoversRSDP = fixture.memoryMap.entries.contains { entry in
      entry.kind == 1 && entry.base <= info.rsdp && info.rsdp + 36 <= entry.base + entry.bytes
    }
    let backingCoversUEFI = fixture.memoryMap.entries.contains { entry in
      entry.kind == 1 && entry.base <= info.uefiTable
        && info.uefiTable + 120 <= entry.base + entry.bytes
    }
    var admitted = false
    if case .success = admitStagedHandoffOwnership(
      block: fixture.block, at: fixture.blockAddress,
      memoryMap: fixture.memoryMap, at: fixture.mapAddress)
    { admitted = true }

    #expect(
      info.rsdp == standin && info.uefiTable == standin + 64
        && info.rsdp % 16 == 0 && info.uefiTable % 8 == 0
        && info.rsdp + 36 <= info.uefiTable
        && backingCoversRSDP && backingCoversUEFI && admitted)
  }

  /// Machine-resident RSDP and UEFI roots may share one backing page when
  /// their structural prefixes are disjoint. The memory map merges that page
  /// into one reserved ownership extent without leaving it usable, and both
  /// table prefixes still admit through tarboot's ownership proof.
  @Test func residentUEFIPairSharesMergedBackingAndAdmits() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let load: UInt64 = 0x10_0000
    let probeLayout = try #require(
      StagedHandoffLayout(
        architecture: .x64, pageBytes: page, bootSetBytes: page,
        eventLogBytes: 0, deviceTreeBytes: 0, dedicatedFirmwareStandin: false))
    let backingBase = load + probeLayout.bytes + 2 * page
    let rsdp = try #require(
      StagedFirmwareTableRoot(base: backingBase, structuralBytes: 36, alignment: 16))
    let uefi = try #require(
      StagedFirmwareTableRoot(base: backingBase + 64, structuralBytes: 120, alignment: 8))
    let fixture = try stagedX64UEFIFixture(
      dedicatedFirmwareStandin: false,
      externalFirmwareTable: rsdp, externalUEFISystemTable: uefi)
    let backingEntries = fixture.memoryMap.entries.filter { entry in
      entry.kind == 1 && entry.base <= backingBase && backingBase + page <= entry.base + entry.bytes
    }
    let usableOverlaps = fixture.memoryMap.entries.contains { entry in
      entry.kind == 0 && entry.base < backingBase + page && backingBase < entry.base + entry.bytes
    }
    var admitted = false
    if case .success = admitStagedHandoffOwnership(
      block: fixture.block, at: fixture.blockAddress,
      memoryMap: fixture.memoryMap, at: fixture.mapAddress)
    { admitted = true }

    #expect(
      fixture.info.rsdp == backingBase && fixture.info.uefiTable == backingBase + 64
        && backingEntries.count == 1 && !usableOverlaps && admitted)
  }

  /// Shared backing never erases structural ownership: overlapping RSDP and
  /// UEFI prefixes have no representable staged memory map rather than being
  /// handed to later validators as ambiguous firmware evidence.
  @Test func overlappingResidentUEFIPrefixesHaveNoMemoryMap() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let load: UInt64 = 0x10_0000
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .x64, pageBytes: page, bootSetBytes: page,
        eventLogBytes: 0, deviceTreeBytes: 0, dedicatedFirmwareStandin: false))
    let kernelBase = load + layout.bytes
    let base = kernelBase + 2 * page
    let rsdp = try #require(
      StagedFirmwareTableRoot(base: base, structuralBytes: 36, alignment: 16))
    let overlappingUEFI = try #require(
      StagedFirmwareTableRoot(base: base + 16, structuralBytes: 120, alignment: 8))

    #expect(
      StagedHandoffMemoryMap(
        ramStart: load, ramEnd: kernelBase + 8 * page, load: load, layout: layout,
        kernelBase: kernelBase, kernelBytes: page, pageBytes: page,
        externalFirmwareTable: rsdp, externalUEFISystemTable: overlappingUEFI)
        == nil)
  }

  /// The x64 transition map is exact: entered bytes translate to themselves,
  /// while memory outside them has no translation even when a coarse 2 MiB
  /// page would have rounded it in. A fully covered aligned 2 MiB run still
  /// uses one large page.
  @Test func x64IdentityTablesMapOnlyTheEnteredExtents() throws {
    let tableBase: UInt64 = 0x40_0000
    let handoff: Range<UInt64> = 0x10_0000..<0x10_3000
    let kernel: Range<UInt64> = 0x20_0000..<0x40_0000
    let tables = try #require(
      StagedX64IdentityTables(tableBase: tableBase, handoff: handoff, kernel: kernel))
    let addressMask: UInt64 = 0x000f_ffff_ffff_f000

    func entry(at physical: UInt64, index: UInt64) -> UInt64 {
      let at = Int(physical - tableBase + index * 8)
      var value: UInt64 = 0
      for byte in 0..<8 { value |= UInt64(tables.bytes[at + byte]) << (byte * 8) }
      return value
    }
    func translate(_ address: UInt64) -> UInt64? {
      let root = entry(at: tableBase, index: address >> 39 & 511)
      guard root & 1 != 0 else { return nil }
      let pointers = entry(at: root & addressMask, index: address >> 30 & 511)
      guard pointers & 1 != 0 else { return nil }
      let directory = entry(at: pointers & addressMask, index: address >> 21 & 511)
      guard directory & 1 != 0 else { return nil }
      if directory & 0x80 != 0 {
        return (directory & 0x000f_ffff_ffe0_0000) + (address & 0x1f_ffff)
      }
      let small = entry(at: directory & addressMask, index: address >> 12 & 511)
      guard small & 1 != 0 else { return nil }
      return (small & addressMask) + (address & 0xfff)
    }

    #expect(translate(handoff.lowerBound) == handoff.lowerBound)
    #expect(translate(handoff.upperBound - 1) == handoff.upperBound - 1)
    #expect(translate(handoff.upperBound) == nil)
    #expect(translate(handoff.upperBound + 4096) == nil)
    #expect(translate(kernel.lowerBound) == kernel.lowerBound)
    #expect(translate(kernel.upperBound - 1) == kernel.upperBound - 1)
    #expect(translate(kernel.upperBound) == nil)
  }

  /// Firmware backing is part of suitable-memory evidence before the uniform
  /// physical draw: positions whose kernel extent would cross that backing are
  /// not in the rank space at all, and overlapping backing inputs are unioned
  /// rather than subtracted twice.
  @Test func physicalPositionsExcludeFirmwareBackingBeforeTheDraw() throws {
    let geometry = try #require(
      KernelImagePlacementGeometry(architecture: .x64, bytes: 3 * 4096, alignment: 4096))
    let backing: Range<UInt64> = 0x4000..<0x5000
    let positions = try #require(
      StagedKernelPhysicalPositionSet(
        in: 0x1000..<0xA000, geometry: geometry, excluding: [backing]))

    var seen = Set<UInt64>()
    for rank in 0..<positions.positions {
      let base = try #require(positions.base(rank: rank))
      #expect(seen.insert(base).inserted)
      #expect(base + geometry.bytes <= backing.lowerBound || base >= backing.upperBound)
      #expect(base % geometry.alignment == 0)
    }
    #expect(positions.base(rank: positions.positions) == nil)

    let splitBacking: [Range<UInt64>] = [0x3000..<0x5000, 0x4800..<0x6000]
    let unionBacking: [Range<UInt64>] = [0x3000..<0x6000]
    let split = try #require(
      StagedKernelPhysicalPositionSet(
        in: 0x1000..<0xA000, geometry: geometry, excluding: splitBacking))
    let union = try #require(
      StagedKernelPhysicalPositionSet(
        in: 0x1000..<0xA000, geometry: geometry, excluding: unionBacking))
    #expect(split.positions == union.positions)
    for rank in 0..<union.positions {
      #expect(split.base(rank: rank) == union.base(rank: rank))
    }
  }

  /// The firmware backing normalizer admits independently named roots whose
  /// rounded pages adjoin or overlap, while refusing overlap of the structural
  /// prefixes themselves. That normalization is behavior the memory map and
  /// placement inventory share rather than two ownership rules.
  @Test func firmwareBackingNormalizationMergesPagesButNotTableBytes() throws {
    let first = try #require(
      StagedFirmwareTableRoot(base: 0x1040, structuralBytes: 36, alignment: 16))
    let adjacentBacking = try #require(
      StagedFirmwareTableRoot(base: 0x2000, structuralBytes: 120, alignment: 8))
    let spans = try #require(
      stagedFirmwareBackingSpans(pageBytes: 4096, roots: [first, adjacentBacking]))
    let expected: [Range<UInt64>] = [0x1000..<0x3000]
    #expect(spans == expected)

    let overlappingPrefix = try #require(
      StagedFirmwareTableRoot(base: 0x1050, structuralBytes: 120, alignment: 8))
    #expect(stagedFirmwareBackingSpans(pageBytes: 4096, roots: [first, overlappingPrefix]) == nil)
  }

  /// Two disjoint extents can each cross a 2 MiB boundary without covering a
  /// whole aligned block. The reserved table extent still covers the four
  /// edge page tables their exact small-page map needs.
  @Test func x64IdentityTablesCoverTheWorstEdgeTableShape() throws {
    let first: Range<UInt64> = 0x10_0000..<0x38_0000
    let second: Range<UInt64> = 0x4010_0000..<0x4038_0000
    let tables = try #require(
      StagedX64IdentityTables(tableBase: 0x40_0000, handoff: first, kernel: second))

    func hasPresentEntry(page: UInt64) -> Bool {
      let at = Int(page * 4096)
      for index in 0..<512 {
        var value: UInt64 = 0
        for byte in 0..<8 { value |= UInt64(tables.bytes[at + index * 8 + byte]) << (byte * 8) }
        if value & 1 != 0 { return true }
      }
      return false
    }
    #expect((6..<10).allSatisfy { hasPresentEntry(page: UInt64($0)) })
  }
}
