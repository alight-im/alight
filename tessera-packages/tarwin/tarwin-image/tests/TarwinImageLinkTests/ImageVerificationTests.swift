import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinLoader
import Testing

// Verification of the artifacts the producer tools write, through the exact
// consumer inspections the loader applies (decision IM-060): unsigned images
// are admitted by the unsigned-artifact inspection only, signed images only
// when their whole hybrid proof verifies, and the report's note contents are
// the metadata the link was given.

private let verificationTrain = KernelImageVersion(year: 26, month: 11, week: 1)

private func verifyKernelImage(
  architecture: KernelImageArchitecture = .aarch64, slots: Int = 64,
  role: ImageRole = .kernel, entitlements: [UInt8] = [91, 93], tlsDataBytes: Int = 0,
  extraSection: (name: String, flags: UInt64)? = nil, extraSectionAddress: UInt64? = nil,
  extraSectionContent: [UInt8]? = nil,
  metadataSections: [(name: String, content: [UInt8])] = [], tirImportContent: [UInt8]? = nil,
  code: [UInt8]? = nil, executablePageCount: UInt64 = 1
) throws -> [UInt8] {
  var link = StaticLink(architecture: architecture)
  link.relocatedSlots = slots
  link.executablePageCount = executablePageCount
  link.tlsDataBytes = tlsDataBytes
  link.code = code
  link.extraSection = extraSection
  link.extraSectionAddress = extraSectionAddress
  link.extraSectionContent = extraSectionContent
  link.metadataSections = metadataSections
  link.tirImportContent = tirImportContent
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: verificationTrain, tirVersion: verificationTrain,
    expiryTrain: verificationTrain)!
  metadata.role = role
  metadata.entitlements = entitlements
  return try linkKernelImage(link.bytes(), architecture: architecture, metadata: metadata).bytes
}

/// Derive the same reservation geometry through tarboot's consumer-side
/// load cursor. Verification tests compare behavior across that boundary
/// instead of restating layout constants that a legitimate link may change.
private func tarbootMeasuredLoadGeometry(
  _ image: [UInt8], architecture: KernelImageArchitecture
) -> (bytes: UInt64, alignment: UInt64)? {
  image.withUnsafeBytes { raw in
    var scratch = BootBlake3Scratch()
    guard
      let inspected = Tarboot.inspectUnsignedELF(
        raw, target: architecture.machine, addressLimit: kernelImageByteLimit,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true,
        scratch: &scratch),
      var cursor = Tarboot.ImageLoadCursor(
        inspected, file: raw, addressLimit: kernelImageByteLimit)
    else { return nil }
    var end: UInt64 = 0
    var alignment = architecture.pageBytes
    while let segment = cursor.next() {
      guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else { return nil }
      end = max(end, segment.virtualAddress + segment.memoryBytes)
      alignment = max(alignment, segment.alignment)
    }
    let page = architecture.pageBytes
    guard end != 0, end <= UInt64.max - (page - 1) else { return nil }
    return ((end + page - 1) & ~(page - 1), alignment)
  }
}

private func finalizationTestEvidence(seed: UInt32 = 0x1000_0001) -> LoaderFinalizationEvidence {
  func cv(_ base: UInt32) -> BlakeCv {
    BlakeCv(
      w0: base, w1: base &+ 1, w2: base &+ 2, w3: base &+ 3,
      w4: base &+ 4, w5: base &+ 5, w6: base &+ 6, w7: base &+ 7)
  }
  return LoaderFinalizationEvidence(tvisaInput: cv(seed), libtirrtBuild: cv(seed &+ 0x40))
}

private func signedKernelImage() throws -> [UInt8] {
  let unsigned = try verifyKernelImage()
  let prepared = try prepareImageSignature(
    unsigned, architecture: .aarch64, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

/// Restamp note 7 of an unsigned test image as the kernel role and recompute
/// note 1 honestly. This constructs cross-role bytes for validation tests;
/// it never treats the producer's original role as evidence.
private func restampUnsignedImage(
  _ image: [UInt8], mutate: (inout [UInt8], Int, Int) -> Void
) -> [UInt8]? {
  func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
  func u32(_ at: Int) -> Int {
    var value = 0
    for index in 0..<4 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  func u64(_ at: Int) -> Int {
    var value = 0
    for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  guard image.count >= 64 else { return nil }
  let programsAt = u64(32)
  let programCount = u16(56)
  var noteProgram: Int?
  for index in 0..<programCount {
    let at = programsAt + index * 56
    guard at + 56 <= image.count else { return nil }
    if u32(at) == 4 { noteProgram = at }
  }
  guard let noteProgram else { return nil }
  let notesAt = u64(noteProgram + 8)
  let notesEnd = notesAt + u64(noteProgram + 32)
  guard notesAt >= 0, notesEnd <= image.count else { return nil }
  var position = notesAt
  var buildIDAt: Int?
  var profileAt: Int?
  while position < notesEnd {
    guard position + 12 <= notesEnd else { return nil }
    let nameBytes = u32(position)
    let descriptorBytes = u32(position + 4)
    let type = u32(position + 8)
    let descriptorAt = position + 12 + ((nameBytes + 3) & ~3)
    guard descriptorAt + descriptorBytes <= notesEnd else { return nil }
    if type == 1 { buildIDAt = descriptorAt }
    if type == 7 { profileAt = descriptorAt }
    position = descriptorAt + ((descriptorBytes + 3) & ~3)
  }
  guard position == notesEnd, let buildIDAt, let profileAt,
    buildIDAt + 32 <= image.count, profileAt + 2 <= image.count
  else { return nil }
  var output = image
  mutate(&output, buildIDAt, profileAt)
  for index in 0..<32 { output[buildIDAt + index] = 0 }
  var scratch = [BlakeCv](
    repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
  let root = output.withUnsafeBytes { bytes in
    scratch.withUnsafeMutableBufferPointer { buffer in
      unsignedBuildID(bytes, descriptor: buildIDAt..<(buildIDAt + 32), scratch: buffer)
    }
  }
  guard let root else { return nil }
  for (wordIndex, word) in [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    .enumerated()
  {
    for byte in 0..<4 {
      output[buildIDAt + wordIndex * 4 + byte] = UInt8(truncatingIfNeeded: word >> (byte * 8))
    }
  }
  return output
}

/// Restamp note 7 of an unsigned test image as the kernel role and recompute
/// note 1 honestly. This constructs cross-role bytes for validation tests;
/// it never treats the producer's original role as evidence.
private func restampAsKernelRole(_ image: [UInt8]) -> [UInt8]? {
  restampUnsignedImage(image) { output, _, profileAt in
    output[profileAt] = 3
    output[profileAt + 1] = 4
  }
}

private func verificationPut16(_ value: UInt16, into bytes: inout [UInt8], at: Int) {
  for index in 0..<2 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func verificationPut32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
  for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func verificationPut64(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

/// Two valid typed entries for one architecture and the canonical initializer
/// table naming them in `(priority, function index)` order.
private func verificationInitializerInput(
  _ architecture: KernelImageArchitecture = .x64
) -> (code: [UInt8], table: [UInt8]) {
  let tag0: UInt32 = 0x0001_2222
  let tag1: UInt32 = 0x0003_4444
  var code = [UInt8](repeating: 0, count: 256)
  for (entry, tag) in [(16, tag0), (32, tag1)] {
    verificationPut32(tag, into: &code, at: entry - 4)
    switch architecture {
    case .aarch64:
      verificationPut32(0xd503_245f, into: &code, at: entry)
    case .x64:
      code[entry - 5] = 0xb8
      verificationPut32(0xfa1e_0ff3, into: &code, at: entry)
    case .rv64:
      verificationPut32(tag << 12 | 0x17, into: &code, at: entry)
    }
  }
  var table: [UInt8] = [0x54, 0x49, 0x4e, 0x49, 1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0]
  for (entry, tag, priority, function) in [
    (16, tag0, UInt16(3), UInt32(9)), (32, tag1, UInt16(4), UInt32(2)),
  ] {
    let at = table.count
    table += [UInt8](repeating: 0, count: 20)
    verificationPut64(architecture.pageBytes + UInt64(entry), into: &table, at: at)
    verificationPut32(tag, into: &table, at: at + 8)
    verificationPut16(priority, into: &table, at: at + 12)
    verificationPut32(function, into: &table, at: at + 16)
  }
  return (code, table)
}

/// A large valid initializer table whose entries use the same typed-entry
/// wire contract as the two-entry fixture. Keeping one priority with strictly
/// ascending function indexes exercises the canonical ordering rule at scale
/// rather than treating scale as a differently shaped format.
private func verificationInitializerScaleInput(
  _ architecture: KernelImageArchitecture, entries: Int
) -> (code: [UInt8], table: [UInt8]) {
  var code = [UInt8](repeating: 0, count: entries * 16 + 16)
  var table: [UInt8] = [0x54, 0x49, 0x4e, 0x49, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  verificationPut32(UInt32(entries), into: &table, at: 8)
  for index in 0..<entries {
    let entry = 16 + index * 16
    let tag = UInt32(index + 1)
    verificationPut32(tag, into: &code, at: entry - 4)
    switch architecture {
    case .aarch64:
      verificationPut32(0xd503_245f, into: &code, at: entry)
    case .x64:
      code[entry - 5] = 0xb8
      verificationPut32(0xfa1e_0ff3, into: &code, at: entry)
    case .rv64:
      verificationPut32(tag << 12 | 0x17, into: &code, at: entry)
    }
    let at = table.count
    table += [UInt8](repeating: 0, count: 20)
    verificationPut64(architecture.pageBytes + UInt64(entry), into: &table, at: at)
    verificationPut32(tag, into: &table, at: at + 8)
    verificationPut16(1, into: &table, at: at + 12)
    verificationPut32(UInt32(index + 1), into: &table, at: at + 16)
  }
  return (code, table)
}

private func initializerTableOffset(in image: [UInt8], table: [UInt8]) -> Int? {
  guard table.count >= 16, image.count >= table.count else { return nil }
  for offset in 0...(image.count - table.count) {
    if Array(image[offset..<(offset + table.count)]) == table { return offset }
  }
  return nil
}

private struct VerificationDynamicSymbol {
  var name: UInt32
  var kind: UInt8
  var section: UInt16
  var value: UInt64
  var size: UInt64
}

private func verificationDynamicStrings(_ names: [String]) -> (bytes: [UInt8], offsets: [UInt32]) {
  var bytes: [UInt8] = [0]
  var offsets: [UInt32] = []
  for name in names {
    offsets.append(UInt32(bytes.count))
    bytes += Array(name.utf8) + [0]
  }
  return (bytes, offsets)
}

private func verificationDynamicSymbolTable(_ symbols: [VerificationDynamicSymbol]) -> [UInt8] {
  var table = [UInt8](repeating: 0, count: 24)
  for symbol in symbols {
    let at = table.count
    table += [UInt8](repeating: 0, count: 24)
    verificationPut32(symbol.name, into: &table, at: at)
    table[at + 4] = symbol.kind
    verificationPut16(symbol.section, into: &table, at: at + 6)
    verificationPut64(symbol.value, into: &table, at: at + 8)
    verificationPut64(symbol.size, into: &table, at: at + 16)
  }
  return table
}

/// A framework image whose export pair uses one valid typed function entry
/// and one process-wide read-only object. Larger counts repeat those same
/// valid targets under distinct names, so scale evidence is the same wire
/// contract rather than a special fixture.
private func verificationExportImage(
  _ architecture: KernelImageArchitecture, exports: Int = 2,
  role: ImageRole = .systemFramework
) throws -> [UInt8] {
  var link = StaticLink(architecture: architecture)
  link.relocatedSlots = 64
  link.code = verificationInitializerInput(architecture).code
  let names = (0..<exports).map { "export\($0)" }
  let strings = verificationDynamicStrings(names)
  let symbols = (0..<exports).map { index in
    if index == 0 {
      VerificationDynamicSymbol(
        name: strings.offsets[index], kind: 0x12, section: 1,
        value: link.codeAt + 16, size: 16)
    } else {
      VerificationDynamicSymbol(
        name: strings.offsets[index], kind: 0x11, section: 2,
        value: link.readOnlyAt + 8, size: 8)
    }
  }
  link.dynamicStringBytes = strings.bytes
  link.dynamicSymbolBytes = verificationDynamicSymbolTable(symbols)
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: verificationTrain, tirVersion: verificationTrain,
    expiryTrain: verificationTrain)!
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: architecture, metadata: metadata).bytes
}

/// File offset of one named ELF section header in a test artifact, or nil
/// when the section table or name is absent. This is test inspection only;
/// validation under test performs its own bounded decode.
private func verificationSectionHeaderAt(_ image: [UInt8], named wanted: String) -> Int? {
  func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
  func u32(_ at: Int) -> Int {
    var value = 0
    for index in 0..<4 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  func u64(_ at: Int) -> Int {
    var value = 0
    for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  guard image.count >= 64 else { return nil }
  let sectionsAt = u64(40)
  let count = u16(60)
  let strings = u16(62)
  guard sectionsAt != 0, count > 0, strings < count,
    sectionsAt + count * 64 <= image.count
  else { return nil }
  let stringHeader = sectionsAt + strings * 64
  let namesAt = u64(stringHeader + 24)
  let namesCount = u64(stringHeader + 32)
  guard namesAt + namesCount <= image.count else { return nil }
  let wantedBytes = Array(wanted.utf8)
  for index in 1..<count {
    let header = sectionsAt + index * 64
    let nameAt = u32(header)
    guard nameAt + wantedBytes.count < namesCount else { continue }
    let start = namesAt + nameAt
    if Array(image[start..<(start + wantedBytes.count)]) == wantedBytes,
      image[start + wantedBytes.count] == 0
    {
      return header
    }
  }
  return nil
}

/// File byte extent of one named section in a test artifact, using only the
/// ELF header already found by `verificationSectionHeaderAt`.
private func verificationSectionBytesExtent(_ image: [UInt8], named wanted: String) -> Range<Int>? {
  func u64(_ at: Int) -> Int {
    var value = 0
    for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  guard let header = verificationSectionHeaderAt(image, named: wanted) else { return nil }
  let offset = u64(header + 24)
  let size = u64(header + 32)
  guard offset >= 0, size >= 0, offset + size <= image.count else { return nil }
  return offset..<(offset + size)
}

/// Valid executable bytes and the `.tirtrap` table naming them for one
/// architecture. Entries are spaced sixteen bytes apart so the scale form is
/// only a larger instance of the same wire shape, never a special fixture.
private func verificationTrapInput(
  _ architecture: KernelImageArchitecture, entries: Int = 2, firstCode: UInt16 = 1
) -> (code: [UInt8], table: [UInt8]) {
  var code = [UInt8](repeating: 0, count: max(256, entries * 16 + 16))
  var table: [UInt8] = [0, 0, 0, 0]
  verificationPut32(UInt32(entries), into: &table, at: 0)
  let codeBase = architecture.pageBytes
  for index in 0..<entries {
    let instructionAt = index * 16 + 16
    let trapCode = firstCode &+ UInt16(index)
    let tableOffset: UInt64
    switch architecture {
    case .aarch64:
      verificationPut32(
        0xd420_0000 | (UInt32(trapCode) << 5), into: &code, at: instructionAt)
      tableOffset = codeBase + UInt64(instructionAt)
    case .x64:
      code[instructionAt] = 0x0f
      code[instructionAt + 1] = 0xb9
      code[instructionAt + 2] = 0x80
      verificationPut32(UInt32(trapCode), into: &code, at: instructionAt + 3)
      tableOffset = codeBase + UInt64(instructionAt)
    case .rv64:
      if trapCode < 2048 {
        verificationPut32(
          UInt32(trapCode) << 20 | 0x293, into: &code, at: instructionAt)
        verificationPut32(0x0010_0073, into: &code, at: instructionAt + 4)
        tableOffset = codeBase + UInt64(instructionAt + 4)
      } else {
        let value = UInt32(trapCode)
        let high = (value + 0x800) >> 12
        let low = value &- (high << 12)
        verificationPut32(high << 12 | 0x2b7, into: &code, at: instructionAt)
        verificationPut32(
          (low & 0xfff) << 20 | 5 << 15 | 0x29b, into: &code, at: instructionAt + 4)
        verificationPut32(0x0010_0073, into: &code, at: instructionAt + 8)
        tableOffset = codeBase + UInt64(instructionAt + 8)
      }
    }
    let at = table.count
    table += [UInt8](repeating: 0, count: 8)
    verificationPut32(UInt32(tableOffset), into: &table, at: at)
    verificationPut16(trapCode, into: &table, at: at + 4)
  }
  return (code, table)
}

private func verifyTrapImage(
  architecture: KernelImageArchitecture, entries: Int = 2, firstCode: UInt16 = 1,
  role: ImageRole = .systemExecutable
) throws -> (image: [UInt8], table: [UInt8]) {
  let input = verificationTrapInput(architecture, entries: entries, firstCode: firstCode)
  let page = architecture.pageBytes
  let executablePageCount = (UInt64(input.code.count) + page - 1) / page
  var geometry = StaticLink(architecture: architecture)
  geometry.executablePageCount = executablePageCount
  let image = try verifyKernelImage(
    architecture: architecture, role: role,
    extraSection: (".tirtrap", 2),
    extraSectionAddress: geometry.readOnlyAt + 128,
    extraSectionContent: input.table,
    code: input.code, executablePageCount: executablePageCount)
  return (image, input.table)
}

/// The shared fixture pair, laid out for the default aarch64 link input
/// `verifyUnwindImage` uses. Fixed-width encodings make the measurement pair
/// the same length as the final pair whose absolute frame addresses it
/// carries.
private func verificationUnwindPair(fdeCount: Int = 1) -> (frame: [UInt8], header: [UInt8]) {
  let page = KernelImageArchitecture.aarch64.pageBytes
  let measuring = linkTestUnwindPair(fdeCount: fdeCount, frameAddress: 0, executableStart: 0)
  let headerAt = 2 * page + 128
  let frameAt = headerAt + UInt64(measuring.header.count)
  return linkTestUnwindPair(
    fdeCount: fdeCount, frameAddress: frameAt, executableStart: page + 16)
}

/// The LSDA-referencing fixture laid out for `verifyUnwindImage`. The frame
/// length is fixed-width, so the target address is exact even though it is
/// embedded before the final bytes are emitted.
private func verificationLSDAUnwindPair() -> (
  frame: [UInt8], header: [UInt8], lsda: [UInt8]
) {
  let page = KernelImageArchitecture.aarch64.pageBytes
  let measuring = linkTestLSDAUnwindPair(frameAddress: 0, executableStart: 0, lsdaTarget: 0)
  let headerAt = 2 * page + 128
  let frameAt = headerAt + UInt64(measuring.header.count)
  let lsdaAt = frameAt + UInt64(measuring.frame.count)
  let pair = linkTestLSDAUnwindPair(
    frameAddress: frameAt, executableStart: page + 16, lsdaTarget: lsdaAt)
  return (pair.frame, pair.header, linkTestEmptyLSDA())
}

/// The personality-reference fixture laid out for `verifyUnwindImage`.
private func verificationPersonalityUnwindPair(personalityTarget: UInt64? = nil) -> (
  frame: [UInt8], header: [UInt8]
) {
  let page = KernelImageArchitecture.aarch64.pageBytes
  let measuring = linkTestPersonalityUnwindPair(
    frameAddress: 0, executableStart: 0, personalityTarget: 0)
  let headerAt = 2 * page + 128
  let frameAt = headerAt + UInt64(measuring.header.count)
  return linkTestPersonalityUnwindPair(
    frameAddress: frameAt, executableStart: page + 16,
    personalityTarget: personalityTarget ?? page + 16)
}

/// Link an unsigned system executable carrying the paired allocated unwind
/// sections in read-only input content.
private func verifyUnwindImage(
  frame: [UInt8], header: [UInt8], omitHeader: Bool = false, omitFrame: Bool = false,
  lsda: [UInt8]? = nil
) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  let headerAt = link.readOnlyAt + UInt64(link.readOnlyBytes)
  let frameAt = headerAt + UInt64(header.count)
  if !omitHeader {
    link.additionalAllocatedSections.append(
      .init(name: ".eh_frame_hdr", type: 1, flags: 2, address: headerAt, content: header))
  }
  if !omitFrame {
    link.additionalAllocatedSections.append(
      .init(name: ".eh_frame", type: 1, flags: 2, address: frameAt, content: frame))
  }
  if let lsda {
    link.additionalAllocatedSections.append(
      .init(
        name: ".tirlsda", type: 1, flags: 2,
        address: frameAt + UInt64(frame.count), content: lsda))
  }
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: verificationTrain, tirVersion: verificationTrain,
    expiryTrain: verificationTrain)!
  metadata.role = .systemExecutable
  metadata.entitlements = [91, 93]
  return try linkKernelImage(link.bytes(), architecture: .aarch64, metadata: metadata).bytes
}

@Suite struct ImageVerificationTests {
  /// A linked unsigned kernel image verifies as an unsigned artifact, and
  /// the report carries the link's own trains, target, feature set and
  /// empty entitlement array.
  @Test func unsignedKernelImageVerifiesWithItsMetadata() throws {
    let image = try verifyKernelImage()
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(
      !verification.signed && verification.hasLoaderRecords && verification.loadSegments >= 2
        && verification.signedLinkageWriteCount == nil
        && verification.buildID.count == 32 && verification.entitlementCount == 0
        && verification.entitlementBytes == [91, 93]
        && verification.buildTrain == verificationTrain
        && verification.tirVersion == verificationTrain
        && verification.expiryTrain == verificationTrain
        && verification.target == "aarch64.base" && verification.featureCount > 1
        && verification.scalableVectors == .fixed(vscale: 1)
        && verification.profile == 3 && verification.kind == 4
        && verification.entry != 0 && verification.trapEntryCount == 0)
  }

  /// The program-header census accounts for every header the linked kernel
  /// carries, split into the exact load protection classes and the RELRO and
  /// note descriptions of the Tessera profile.
  @Test func segmentCensusAccountsForEveryKernelProgramHeader() throws {
    let verification = try verifyImageArtifact(verifyKernelImage(), architecture: .aarch64)
    let census = verification.segmentCensus
    #expect(
      census.programHeaders == 6 && census.loads == verification.loadSegments
        && census.readExecuteLoads == 1 && census.readOnlyLoads == 1
        && census.readWriteLoads == 2 && census.otherProtectionLoads == 0
        && census.tlsDescriptions == 0 && census.relroDescriptions == 1
        && census.noteDescriptions == 1 && census.otherHeaders == 0)
  }

  /// Verification reports the exact measured reservation geometry: the
  /// complete zero-based image extent rounded to the target page, and the
  /// strictest load alignment. The empty first page and inter-segment gaps
  /// are part of that extent because placement reserves one contiguous image.
  @Test func verificationReportsMeasuredKernelPlacementGeometry() throws {
    let image = try verifyKernelImage()
    let expected = try #require(tarbootMeasuredLoadGeometry(image, architecture: .aarch64))
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    let geometry = try verifyKernelImagePlacementGeometry(image, architecture: .aarch64)
    #expect(
      verification.imageExtentBytes == expected.bytes
        && verification.strictestLoadAlignment == expected.alignment
        && geometry.bytes == expected.bytes
        && geometry.alignment == expected.alignment)
  }

  /// A stricter PT_LOAD alignment is authenticated image evidence, not a
  /// consumer hint. The reported geometry carries it into the same placement
  /// type the boot-options draw and kernel handoff validator use.
  @Test func placementGeometryCarriesTheStrictestLoadAlignment() throws {
    let image = try verifyKernelImage()
    func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
    func u64(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
      return value
    }
    let firstLoad = u64(32) + 48
    let stricter = KernelImageArchitecture.aarch64.pageBytes * 2
    let mutated = try #require(
      restampUnsignedImage(image) { output, _, _ in
        for byte in 0..<8 {
          output[firstLoad + byte] = UInt8(truncatingIfNeeded: stricter >> (byte * 8))
        }
      })
    let geometry = try verifyKernelImagePlacementGeometry(mutated, architecture: .aarch64)
    let expected = try #require(tarbootMeasuredLoadGeometry(mutated, architecture: .aarch64))
    #expect(
      u16(56) > 0 && geometry.alignment == stricter
        && geometry.bytes == expected.bytes && expected.alignment == stricter)
  }

  /// The kernel inventory rejection is not limited to TLS: unwind machinery
  /// valid in another role remains foreign when note 7 is honestly restamped
  /// as the kernel role.
  @Test func kernelRoleRejectsUnwindMachineryEvenWithAnHonestBuildID() throws {
    let pair = verificationUnwindPair()
    let executable = try verifyUnwindImage(frame: pair.frame, header: pair.header)
    let restamped = try #require(restampAsKernelRole(executable))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
  }

  /// Native binding storage is allocated RELRO machinery of other boot-set
  /// roles. It is outside IM-002's kernel inventory even when note 7 is
  /// honestly restamped and the build identifier recomputed.
  @Test func kernelRoleRejectsNativeBindingStorageEvenWithAnHonestBuildID() throws {
    let driver = try verifyKernelImage(
      role: .driver, tirImportContent: [UInt8](repeating: 0, count: 16))
    let restamped = try #require(restampAsKernelRole(driver))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
  }

  /// A TLS template is its own PT_TLS description, never a second load of
  /// the same bytes; the writable template's PT_LOAD remains the only load
  /// counted for it.
  @Test func tlsDescriptionIsCensusedBesideItsLoad() throws {
    let image = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let verification = try verifyImageArtifact(image, architecture: .aarch64, role: .driver)
    let census = verification.segmentCensus
    #expect(
      census.programHeaders == 8 && census.loads == verification.loadSegments
        && census.readWriteLoads == 3 && census.tlsDescriptions == 1
        && census.relroDescriptions == 1 && census.noteDescriptions == 1)
  }

  /// A driver image honestly restamped as a kernel is still not kernel
  /// evidence when it carries TLS machinery. Verification applies the kernel
  /// role's section 7.5 narrowing itself instead of trusting note 7.
  @Test func kernelRoleRejectsTLSMachineryEvenWithAnHonestBuildID() throws {
    let driver = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let restamped = try #require(restampAsKernelRole(driver))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
    let asDriver = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let verification = try verifyImageArtifact(asDriver, architecture: .aarch64, role: .driver)
    #expect(verification.segmentCensus.tlsDescriptions == 1)
  }

  /// A signed image verifies only through the proof path: the report says
  /// signed, and verification is evidence of the whole hybrid proof, not of
  /// structure alone.
  @Test func signedKernelImageVerifiesAsSigned() throws {
    let image = try signedKernelImage()
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(
      verification.signed && verification.target == "aarch64.base"
        && verification.signedLinkageWriteCount != nil)
  }

  /// Flipping one byte of a signed image's loaded content invalidates the
  /// recomputed build identifier: the structure still parses, so the
  /// evidence is the signature proof, never a malformed-image collapse.
  @Test func alteredSignedContentIsASignatureProofFailure() throws {
    var image = try signedKernelImage()
    // Corrupt one byte deep inside the first load segment's file extent:
    // signed content whose value the structure never parses, so the evidence
    // is the recomputed identifier's mismatch, never a malformed image.
    func u64at(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
      return value
    }
    func u16at(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
    let programsAt = u64at(32)
    var corrupt: Int?
    for index in 0..<u16at(56) where corrupt == nil {
      let at = programsAt + index * 56
      if image[at] == 1, image[at + 1] == 0, image[at + 2] == 0, image[at + 3] == 0 {
        corrupt = u64at(at + 8) + u64at(at + 32) * 3 / 4
      }
    }
    let at = try #require(corrupt)
    image[at] ^= 1
    #expect(throws: ImageVerificationRejection.signatureProofInvalid) {
      try verifyImageArtifact(image, architecture: .aarch64)
    }
  }

  /// A tampered signature value is the same proof failure: no consumer could
  /// ever admit the artifact, and verification says exactly that.
  @Test func tamperedSignatureIsASignatureProofFailure() throws {
    var image = try signedKernelImage()
    image[image.count - 16] ^= 1
    #expect(throws: ImageVerificationRejection.signatureProofInvalid) {
      try verifyImageArtifact(image, architecture: .aarch64)
    }
  }

  /// Bytes that are neither a valid unsigned artifact nor a structurally
  /// valid signed image are not an image of the architecture at all.
  @Test func foreignBytesAreNotAnImage() throws {
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(
        [UInt8](repeating: 0x5a, count: 4096), architecture: .aarch64)
    }
    let image = try verifyKernelImage()
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(image, architecture: .x64)
    }
  }

  /// Verification can require the role the artifact must be: an image
  /// linked as a driver verifies as a driver but is exact refusal evidence
  /// when the kernel role is required.
  @Test func noteSevenMustBeTheRequiredRole() throws {
    let driver = try verifyKernelImage(role: .driver)
    let asDriver = try verifyImageArtifact(driver, architecture: .aarch64, role: .driver)
    #expect(asDriver.profile == 2 && asDriver.kind == 3)
    #expect(throws: ImageVerificationRejection.roleMismatch(profile: 2, kind: 3)) {
      try verifyImageArtifact(driver, architecture: .aarch64, role: .kernel)
    }
  }

  /// The format's complete app/system profile matrix converts and verifies
  /// through the same boundary as the boot-set roles. Framework and plug-in
  /// kinds drop the static link's unused entry; executable kinds retain and
  /// prove the startup ABI entry.
  @Test func completeApplicationAndSystemRoleMatrixVerifies() throws {
    let cases: [(ImageRole, UInt8, UInt8, Bool)] = [
      (.applicationExecutable, 0, 0, true),
      (.applicationFramework, 0, 1, false),
      (.applicationPlugin, 0, 2, false),
      (.systemExecutable, 1, 0, true),
      (.systemFramework, 1, 1, false),
      (.systemPlugin, 1, 2, false),
    ]
    for (role, profile, kind, hasEntry) in cases {
      let image = try verifyKernelImage(role: role)
      let verification = try verifyImageArtifact(image, architecture: .aarch64, role: role)
      #expect(
        verification.profile == profile && verification.kind == kind
          && (verification.entry != 0) == hasEntry)
    }
  }

  /// An application executable is process-entry evidence just like a system
  /// executable: conversion refuses a corrupt startup pad rather than emitting
  /// an artifact that would fail only when the process loader entered it.
  @Test func applicationExecutableRequiresTheProcessStartPad() throws {
    let link = StaticLink(architecture: .aarch64)
    var code = link.bytes()
    // Corrupt the input entry instruction. The linker must not hide behind
    // the fact that the application role was absent from the boot-set matrix.
    code[64 + Int(link.entryOffset)] ^= 0xff
    var metadata = KernelImageMetadata.baseline(
      .aarch64, buildTrain: verificationTrain, tirVersion: verificationTrain,
      expiryTrain: verificationTrain)!
    metadata.role = .applicationExecutable
    #expect(throws: KernelLinkError.rejectedByLoader) {
      try linkKernelImage(code, architecture: .aarch64, metadata: metadata)
    }
  }

  /// Finalization enlarges an unsigned artifact with note 6, recomputes the
  /// build identifier over exactly those bytes, and leaves the result
  /// self-describing: verification discovers finalization from the signed
  /// note inventory rather than a caller-supplied mode.
  @Test func finalizedKernelImageVerifiesWithItsEvidence() throws {
    let evidence = finalizationTestEvidence()
    let original = try verifyKernelImage()
    let originalVerification = try verifyImageArtifact(original, architecture: .aarch64)
    #expect(!originalVerification.finalized && originalVerification.finalizerTVISAHash == nil)

    let finalized = try finalizeNativeImage(
      original, architecture: .aarch64, evidence: evidence)
    let verification = try verifyImageArtifact(
      finalized, architecture: .aarch64, finalizationEvidence: evidence)
    #expect(
      verification.finalized && verification.buildID != originalVerification.buildID
        && verification.finalizerTVISAHash?.count == 32
        && verification.finalizerBuildHash?.count == 32
        && verification.target == originalVerification.target
        && verification.entry == originalVerification.entry)
    #expect(throws: ImageVerificationRejection.finalizationEvidenceWithoutNote) {
      try verifyImageArtifact(
        original, architecture: .aarch64, finalizationEvidence: evidence)
    }
    #expect(throws: ImageVerificationRejection.finalizationEvidenceMismatch) {
      try verifyImageArtifact(
        finalized, architecture: .aarch64,
        finalizationEvidence: finalizationTestEvidence(seed: 0x2000_0001))
    }
  }

  /// A signed finalized image remains proof evidence: the signature covers
  /// note 6 and the recomputed identifier, while verification still reports
  /// the finalizer hashes from the authenticated bytes.
  @Test func signedFinalizedKernelImageVerifiesAsSignedAndFinalized() throws {
    let evidence = finalizationTestEvidence()
    let finalized = try finalizeNativeImage(
      verifyKernelImage(), architecture: .aarch64, evidence: evidence)
    let prepared = try prepareImageSignature(
      finalized, architecture: .aarch64, chain: testChain().chain)
    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    let verification = try verifyImageArtifact(
      signed, architecture: .aarch64, finalizationEvidence: evidence)
    #expect(
      verification.signed && verification.finalized
        && verification.finalizerTVISAHash != nil && verification.finalizerBuildHash != nil)
  }

  /// Finalization is ordered before signing and is not repeatable: applying
  /// it to its own output or to signed bytes is exact refusal evidence.
  @Test func finalizationRejectsRepeatAndSignedInputs() throws {
    let evidence = finalizationTestEvidence()
    let finalized = try finalizeNativeImage(
      verifyKernelImage(), architecture: .aarch64, evidence: evidence)
    #expect(throws: NativeImageFinalizationRejection.alreadyFinalized) {
      try finalizeNativeImage(finalized, architecture: .aarch64, evidence: evidence)
    }
    #expect(throws: NativeImageFinalizationRejection.signedImage) {
      try finalizeNativeImage(signedKernelImage(), architecture: .aarch64, evidence: evidence)
    }
  }

  /// Entitlement reporting counts the canonical array's entries exactly,
  /// including names carrying escaped or punctuation units.
  @Test func entitlementCountReadsTheCanonicalArray() throws {
    let entitlements = Array(
      "[\"com.example.alpha\",\"com.example.beta,gamma\",\"com.example.delta\\\\x\"]"
        .utf8)
    let image = try verifyKernelImage(entitlements: entitlements)
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(
      verification.entitlementCount == 3 && verification.entitlementBytes == entitlements)
  }

  /// Independent verification validates `.tirinit` to the loader's typed-entry
  /// depth and reports the invocation count instead of merely carrying the
  /// section as opaque metadata.
  @Test(arguments: [KernelImageArchitecture.aarch64, .x64, .rv64])
  func validInitializerTableIsValidatedAndReported(_ architecture: KernelImageArchitecture) throws {
    let input = verificationInitializerInput(architecture)
    let image = try verifyKernelImage(
      architecture: architecture, role: .systemExecutable,
      metadataSections: [(".tirinit", input.table)], code: input.code)
    let verification = try verifyImageArtifact(
      image, architecture: architecture, role: .systemExecutable)
    #expect(verification.initializerCount == 2)

    // Parity with the execution consumer: the table independent verification
    // accepts is exactly the plan TarwinLoader exposes for invocation, in the
    // same canonical order and with the same typed-entry identities.
    let prepared = try prepareImageSignature(
      image, architecture: architecture, role: .systemExecutable,
      chain: testChain().chain)
    let plan = prepared.bytes.withUnsafeBytes { raw -> ImageInitializerPlan? in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: architecture.machine, addressLimit: .max,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true)
      else { return nil }
      return inspectImageInitializers(
        inspected, file: raw, machine: architecture.machine, context: .loadingThread)
    }
    var running = try #require(plan)
    #expect(running.count == 2 && running.sealForExecution())
    let firstNext = running.next()
    let secondNext = running.next()
    let first = try #require(firstNext)
    let second = try #require(secondNext)
    let exhausted = running.next() == nil
    #expect(
      first.priority == 3 && first.functionIndex == 9
        && second.priority == 4 && second.functionIndex == 2
        && exhausted)
  }

  /// Initializer validation is linear evidence over the signed table and
  /// typed entries, not a startup-only convenience scan. Revalidating one
  /// artifact avoids measuring producer work while still proving the verifier
  /// boundary at table sizes release images can realistically carry.
  @Test func initializerValidationIsBoundedAtScale() throws {
    let input = verificationInitializerScaleInput(.aarch64, entries: 2048)
    let executablePages =
      (UInt64(input.code.count) + KernelImageArchitecture.aarch64.pageBytes - 1)
      / KernelImageArchitecture.aarch64.pageBytes
    let image = try verifyKernelImage(
      architecture: .aarch64, role: .systemExecutable,
      metadataSections: [(".tirinit", input.table)], code: input.code,
      executablePageCount: executablePages)
    var validatedPasses = 0
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100 {
        if (try? verifyImageArtifact(
          image, architecture: .aarch64, role: .systemExecutable))?.initializerCount == 2048
        {
          validatedPasses += 1
        }
      }
    }
    print("native-image initializer validation: 100 passes over 2048 entries in \(elapsed)")
    #expect(validatedPasses == 100)
  }

  /// Independent verification validates the native export pair to the pinned
  /// export index's depth: function exports are typed landing pads, object
  /// exports name process-wide storage, names are unique, and the report
  /// carries the validated export count rather than treating `.dynsym` as
  /// opaque metadata.
  @Test(arguments: [KernelImageArchitecture.aarch64, .x64, .rv64])
  func validNativeExportsAreValidatedAndReported(_ architecture: KernelImageArchitecture) throws {
    let image = try verificationExportImage(architecture)
    let verification = try verifyImageArtifact(
      image, architecture: architecture, role: .systemFramework)
    #expect(verification.exportCount == 2)

    // Parity with the execution consumer: the same artifact can be pinned as
    // an ImageExportIndex, and its first export resolves to the same typed
    // function entry independent verification proved.
    let prepared = try prepareImageSignature(
      image, architecture: architecture, role: .systemFramework, chain: testChain().chain)
    let consumer = prepared.bytes.withUnsafeBytes {
      raw -> (count: Int, address: UInt64, tag: UInt32)? in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: architecture.machine, addressLimit: .max,
          finalized: false, requiresEntry: false, requiresLoaderRecords: true),
        let need = imageExportRequirement(inspected, file: raw)
      else { return nil }
      var records = [ImageExportRecord](repeating: ImageExportRecord(), count: need.exports)
      var names = [UInt8](repeating: 0, count: need.nameBytes)
      var metadata = [UInt8](repeating: 0, count: need.metadataBytes)
      return records.withUnsafeMutableBufferPointer { recordStorage in
        names.withUnsafeMutableBytes { nameStorage in
          metadata.withUnsafeMutableBytes { metadataStorage in
            guard
              let index = ImageExportIndex(
                inspected, file: raw, machine: architecture.machine,
                storage: ImageExportStorage(
                  records: recordStorage, names: nameStorage, metadata: metadataStorage))
            else { return nil }
            let found = Array("export0".utf8).withUnsafeBytes { index.find($0) }
            guard let found, found.kind == .function else { return nil }
            return (index.count, found.address, found.typeTag)
          }
        }
      }
    }
    let proven = try #require(consumer)
    #expect(
      proven.count == 2 && proven.address == architecture.pageBytes + 16
        && proven.tag == 0x0001_2222)
  }

  /// An honestly restamped artifact cannot weaken a function export into an
  /// untyped or mistyped code address. The byte mutated here is the exact
  /// type-tag immediate the export consumer would read while pinning its
  /// index, so this is behavioral evidence rather than metadata corruption.
  @Test func untypedFunctionExportsRejectTheArtifact() throws {
    let image = try verificationExportImage(.x64)
    let tagByteAt = Int(KernelImageArchitecture.x64.pageBytes) + 16 - 4
    let artifact = try #require(
      restampUnsignedImage(image) { output, _, _ in
        verificationPut32(0xfa1e_0ff3, into: &output, at: tagByteAt)
      })
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(artifact, architecture: .x64, role: .systemFramework)
    }
  }

  /// The export index admits one export per exact name. Reusing the first
  /// name for the second symbol, then honestly recomputing the build
  /// identifier, must therefore invalidate the artifact even though every
  /// target remains in image storage.
  @Test func duplicateNativeExportNamesRejectTheArtifact() throws {
    let image = try verificationExportImage(.x64)
    let symbolsAt = try #require(verificationSectionBytesExtent(image, named: ".dynsym"))
    let artifact = try #require(
      restampUnsignedImage(image) { output, _, _ in
        for byte in 0..<4 {
          output[symbolsAt.lowerBound + 48 + byte] = output[symbolsAt.lowerBound + 24 + byte]
        }
      })
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(artifact, architecture: .x64, role: .systemFramework)
    }
  }

  /// Object exports have process-wide storage, not arbitrary image-relative
  /// integers. Moving the object value outside its named read-only section
  /// invalidates the artifact even though the symbol remains defined and the
  /// build identifier is honestly recomputed.
  @Test func objectExportsOutsideProcessDataRejectTheArtifact() throws {
    let image = try verificationExportImage(.aarch64)
    let symbolsAt = try #require(verificationSectionBytesExtent(image, named: ".dynsym"))
    let artifact = try #require(
      restampUnsignedImage(image) { output, _, _ in
        verificationPut64(0, into: &output, at: symbolsAt.lowerBound + 48 + 8)
      })
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(artifact, architecture: .aarch64, role: .systemFramework)
    }
  }

  /// The kernel has no native export interface. An executable image that is
  /// valid in its own role becomes malformed kernel evidence when note 7 is
  /// honestly restamped while `.dynsym` remains; the fixture has a kernel
  /// entry, so this does not pass merely because frameworks lack one.
  @Test func kernelRoleRejectsANativeExportPair() throws {
    let executable = try verificationExportImage(.aarch64, role: .systemExecutable)
    let executableVerification = try verifyImageArtifact(
      executable, architecture: .aarch64, role: .systemExecutable)
    #expect(executableVerification.exportCount == 2)
    let kernel = try #require(restampAsKernelRole(executable))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(kernel, architecture: .aarch64, role: .kernel)
    }
  }

  /// Validation remains sorted-order work over a large export surface: a
  /// 2,048-export framework verifies repeatedly with the exact reported count
  /// instead of quadratic pairwise duplicate detection or consumer-only
  /// discovery at process start.
  @Test func exportValidationHandlesAThousandExportTable() throws {
    let image = try verificationExportImage(.aarch64, exports: 2048)
    var validatedPasses = 0
    let started = ContinuousClock.now
    for _ in 0..<20 {
      if (try? verifyImageArtifact(
        image, architecture: .aarch64, role: .systemFramework))?.exportCount == 2048
      {
        validatedPasses += 1
      }
    }
    let elapsed = ContinuousClock.now - started
    print("native-image export validation: 20 passes over 2048 exports in \(elapsed)")
    #expect(validatedPasses == 20)
  }

  /// Independent verification validates `.tirtrap` to the execution
  /// consumer's exact instruction depth and reports the registered entry
  /// count instead of carrying trap metadata as opaque read-only bytes.
  @Test(arguments: [KernelImageArchitecture.aarch64, .x64, .rv64])
  func validTrapTableIsValidatedAndReported(_ architecture: KernelImageArchitecture) throws {
    let fixture = try verifyTrapImage(architecture: architecture)
    let verification = try verifyImageArtifact(
      fixture.image, architecture: architecture, role: .systemExecutable)
    #expect(verification.trapEntryCount == 2)

    // Parity with the execution consumer: the same artifact produces an
    // ImageTrapCursor with the same validated entries when signed bytes are
    // prepared for registration. Artifact verification is therefore proving
    // the table the loader will register, not a second format beside it.
    let prepared = try prepareImageSignature(
      fixture.image, architecture: architecture, role: .systemExecutable,
      chain: testChain().chain)
    let consumerCount = prepared.bytes.withUnsafeBytes { raw -> Int? in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: architecture.machine, addressLimit: .max,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true)
      else { return nil }
      var scratch = [UInt8](repeating: 0, count: 1)
      return scratch.withUnsafeMutableBytes { storage in
        inspectImageExceptionTables(
          inspected, file: raw, machine: architecture.machine, scratch: storage)?.trap?.count
      }
    }
    #expect(consumerCount == 2)
  }

  /// `.tirtrap` is not unwind or native-binding machinery: the kernel role
  /// keeps its own trap-site table as read-only image content, while the same
  /// verifier still excludes the sections IM-057 makes kernel-foreign.
  @Test func kernelRoleKeepsAValidTrapTable() throws {
    let fixture = try verifyTrapImage(architecture: .aarch64, role: .kernel)
    let verification = try verifyImageArtifact(
      fixture.image, architecture: .aarch64, role: .kernel)
    #expect(verification.trapEntryCount == 2)
  }

  /// rv64 trap codes at or above 2048 use the architecture's three-instruction
  /// immediate form rather than the short form; both forms are exact encoding
  /// evidence, not size classes invented by verification.
  @Test func rv64LargeTrapCodeEncodingIsValidated() throws {
    let fixture = try verifyTrapImage(architecture: .rv64, entries: 1, firstCode: 2048)
    let verification = try verifyImageArtifact(
      fixture.image, architecture: .rv64, role: .systemExecutable)
    #expect(verification.trapEntryCount == 1)
  }

  /// Mutating ordering, zero padding or one target byte invalidates the
  /// artifact even when note 1 is honestly recomputed. These are not report
  /// degradations: a malformed trap table is not native-image evidence.
  @Test func malformedTrapTablesRejectTheArtifact() throws {
    let fixture = try verifyTrapImage(architecture: .x64)
    let tableAt = try #require(initializerTableOffset(in: fixture.image, table: fixture.table))

    let unordered = try #require(
      restampUnsignedImage(fixture.image) { output, _, _ in
        let first = output[tableAt + 4]
        let second = output[tableAt + 12]
        output[tableAt + 4] = second
        output[tableAt + 12] = first
      })
    let nonzeroPadding = try #require(
      restampUnsignedImage(fixture.image) { output, _, _ in
        output[tableAt + 4 + 6] = 1
      })
    let wrongInstruction = try #require(
      restampUnsignedImage(fixture.image) { output, _, _ in
        output[Int(KernelImageArchitecture.x64.pageBytes) + 16] ^= 1
      })
    let sectionAt = try #require(verificationSectionHeaderAt(fixture.image, named: ".tirtrap"))
    let truncated = try #require(
      restampUnsignedImage(fixture.image) { output, _, _ in
        verificationPut64(UInt64(fixture.table.count - 1), into: &output, at: sectionAt + 32)
      })
    let nonLoaded = try #require(
      restampUnsignedImage(fixture.image) { output, _, _ in
        verificationPut64(0, into: &output, at: sectionAt + 8)
      })
    for artifact in [unordered, nonzeroPadding, wrongInstruction, truncated, nonLoaded] {
      #expect(throws: ImageVerificationRejection.notAnImage) {
        try verifyImageArtifact(artifact, architecture: .x64, role: .systemExecutable)
      }
    }
  }

  /// Validation remains one pass over a large canonical table: thousands of
  /// entries validate as entries, with no truncation of the wire count and
  /// no separate scale-specific fixture shape.
  @Test func trapValidationHandlesAThousandEntryTable() throws {
    let fixture = try verifyTrapImage(architecture: .aarch64, entries: 2048)
    var validatedPasses = 0
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100 {
        if let count = try? verifyImageArtifact(
          fixture.image, architecture: .aarch64, role: .systemExecutable).trapEntryCount,
          count == 2048
        {
          validatedPasses += 1
        }
      }
    }
    print("native-image trap validation: 100 passes over 2048 entries in \(elapsed)")
    let verification = try verifyImageArtifact(
      fixture.image, architecture: .aarch64, role: .systemExecutable)
    #expect(validatedPasses == 100 && verification.trapEntryCount == 2048)
  }

  /// A paired unwind index and frame section are valid executable-role image
  /// content only as one structure. Verification proves their read-only
  /// placement, record framing, CIE linkage, executable coverage and exact
  /// search-target membership before reporting the image.
  @Test func validPairedUnwindTablesPassSemanticVerification() throws {
    let pair = verificationUnwindPair()
    let image = try verifyUnwindImage(frame: pair.frame, header: pair.header)
    #expect(throws: Never.self) {
      try verifyImageArtifact(image, architecture: .aarch64, role: .systemExecutable)
    }

    // Parity with the registration consumer: the same artifact's frame index
    // is accepted for execution registration after signing. The independent
    // pass therefore proves the format the loader consumes rather than a
    // shallow producer-side substitute.
    let prepared = try prepareImageSignature(
      image, architecture: .aarch64, role: .systemExecutable,
      chain: testChain().chain)
    let consumerAccepts = prepared.bytes.withUnsafeBytes { raw -> Bool in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: KernelImageArchitecture.aarch64.machine, addressLimit: .max,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true),
        let scratchBytes = imageExceptionFrameScratchByteCount(inspected, file: raw)
      else { return false }
      var scratch = [UInt8](repeating: 0, count: scratchBytes)
      return scratch.withUnsafeMutableBytes { storage in
        inspectImageExceptionTables(
          inspected, file: raw, machine: KernelImageArchitecture.aarch64.machine,
          scratch: storage) != nil
      }
    }
    #expect(consumerAccepts)
  }

  /// An L-augmented FDE is accepted only when its exact language-specific
  /// target names a well-formed `.tirlsda` table carried as read-only image
  /// content. The producer rejects the missing section before signature
  /// evidence can be manufactured around a dangling runtime reference.
  @Test func referencedLSDATablesPassSemanticVerification() throws {
    let fixture = verificationLSDAUnwindPair()
    let image = try verifyUnwindImage(
      frame: fixture.frame, header: fixture.header, lsda: fixture.lsda)
    #expect(throws: Never.self) {
      try verifyImageArtifact(image, architecture: .aarch64, role: .systemExecutable)
    }
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try verifyUnwindImage(frame: fixture.frame, header: fixture.header)
    }
  }

  /// The LSDA reference is semantic evidence, not section-name carriage:
  /// corrupting the one referenced table header invalidates the link even
  /// though the section remains present, allocated and read-only.
  @Test func malformedReferencedLSDARejectsTheLink() throws {
    let fixture = verificationLSDAUnwindPair()
    var malformed = fixture.lsda
    malformed[0] = 2
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try verifyUnwindImage(
        frame: fixture.frame, header: fixture.header, lsda: malformed)
    }
  }

  /// A personality routine is executable evidence. Its exact augmented
  /// pointer is accepted when it names the image's executable content and is
  /// refused when it names the unmapped zero image address.
  @Test func personalityTargetsAreExecutableEvidence() throws {
    let valid = verificationPersonalityUnwindPair()
    #expect(throws: Never.self) {
      _ = try verifyUnwindImage(frame: valid.frame, header: valid.header)
    }
    let invalid = verificationPersonalityUnwindPair(personalityTarget: 0)
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try verifyUnwindImage(frame: invalid.frame, header: invalid.header)
    }
  }

  /// Half a pair is not an optional unwind table, and malformed framing,
  /// linkage, executable coverage or exact search-target membership
  /// invalidates the artifact even when note 1 is honestly recomputed after
  /// the mutation.
  @Test func malformedUnwindTablesRejectTheArtifact() throws {
    let pair = verificationUnwindPair(fdeCount: 2)
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try verifyUnwindImage(frame: pair.frame, header: pair.header, omitHeader: true)
    }
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try verifyUnwindImage(frame: pair.frame, header: pair.header, omitFrame: true)
    }

    let original = try verifyUnwindImage(frame: pair.frame, header: pair.header)
    func u64(_ image: [UInt8], _ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
      return value
    }
    let frameHeader = try #require(verificationSectionHeaderAt(original, named: ".eh_frame"))
    let frameAt = u64(original, frameHeader + 24)
    let headerHeader = try #require(verificationSectionHeaderAt(original, named: ".eh_frame_hdr"))
    let headerAt = u64(original, headerHeader + 24)
    let executableStart = Int(KernelImageArchitecture.aarch64.pageBytes) + 16

    let badCIEVersion = try #require(
      restampUnsignedImage(original) { output, _, _ in
        output[frameAt + 8] = 2
      })
    let truncatedCIESkeleton = try #require(
      restampUnsignedImage(original) { output, _, _ in
        output[frameAt + 9] = 0x7a
        output[frameAt + 12] = 1
      })
    let danglingFDE = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(1, into: &output, at: frameAt + 22)
      })
    let unsortedKeys = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(UInt32(executableStart + 1), into: &output, at: headerAt + 16)
      })
    let overlongCount = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(3, into: &output, at: headerAt + 12)
      })
    let outsideExecutable = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(0, into: &output, at: frameAt + 26)
        verificationPut32(0, into: &output, at: frameAt + 30)
      })
    let wrongHeaderTarget = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(UInt32(frameAt + 19), into: &output, at: headerAt + 20)
      })
    let missingSignedAugmentation = try #require(
      restampUnsignedImage(original) { output, _, _ in
        output[frameAt + 11] = 0
      })
    let undefinedFDEEncoding = try #require(
      restampUnsignedImage(original) { output, _, _ in
        output[frameAt + 17] = 0xff
      })
    let invalidCFI = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(25, into: &output, at: frameAt + 18)
        output[frameAt + 43] = 0xff
      })
    // Both rows still decode and both targets still name real FDE starts,
    // but they are the same start: the second validated frame record is not
    // reachable through the binary-search index and is not unwind evidence.
    let duplicateIndexTarget = try #require(
      restampUnsignedImage(original) { output, _, _ in
        for byte in 0..<4 { output[headerAt + 28 + byte] = output[headerAt + 20 + byte] }
      })
    // Shrinking the header to one well-formed row leaves the second FDE out
    // of the index even though every remaining target is valid. The trailing
    // bytes stay inert load padding because the section's own extent shrank.
    let incompleteIndex = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(1, into: &output, at: headerAt + 12)
        let size = u64(output, headerHeader + 32)
        verificationPut64(UInt64(size - 8), into: &output, at: headerHeader + 32)
      })
    for artifact in [
      badCIEVersion, truncatedCIESkeleton, danglingFDE, unsortedKeys, overlongCount,
      outsideExecutable, wrongHeaderTarget, missingSignedAugmentation, undefinedFDEEncoding,
      invalidCFI, duplicateIndexTarget, incompleteIndex,
    ] {
      #expect(throws: ImageVerificationRejection.notAnImage) {
        try verifyImageArtifact(artifact, architecture: .aarch64, role: .systemExecutable)
      }
    }
  }

  /// Semantic unwind validation stays one pass over a large frame section:
  /// thousands of linked records and search entries validate repeatedly as
  /// the same artifact shape, with logarithmic record lookup and no quadratic
  /// rescan of CIE evidence.
  @Test func unwindValidationHandlesAThousandRecordTable() throws {
    let pair = verificationUnwindPair(fdeCount: 2048)
    let image = try verifyUnwindImage(frame: pair.frame, header: pair.header)
    var validatedPasses = 0
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100 {
        if (try? verifyImageArtifact(
          image, architecture: .aarch64, role: .systemExecutable)) != nil
        {
          validatedPasses += 1
        }
      }
    }
    print("native-image unwind validation: 100 passes over 2048 FDEs in \(elapsed)")
    #expect(validatedPasses == 100)
  }

  /// Mutating canonical ordering or the type tag a record names invalidates
  /// the artifact even when note 1 is honestly recomputed for those bytes.
  @Test func malformedInitializerTablesRejectTheArtifact() throws {
    let input = verificationInitializerInput()
    let original = try verifyKernelImage(
      architecture: .x64, role: .systemExecutable,
      metadataSections: [(".tirinit", input.table)], code: input.code)
    let tableAt = try #require(initializerTableOffset(in: original, table: input.table))

    let unordered = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut16(4, into: &output, at: tableAt + 16 + 12)
        verificationPut16(3, into: &output, at: tableAt + 16 + 20 + 12)
      })
    let wrongTag = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut32(0x0005_6666, into: &output, at: tableAt + 16 + 8)
      })
    let sectionHeaderAt = try #require(verificationSectionHeaderAt(original, named: ".tirinit"))
    let nonzeroImageAddress = try #require(
      restampUnsignedImage(original) { output, _, _ in
        verificationPut64(1, into: &output, at: sectionHeaderAt + 16)
      })
    for artifact in [unordered, wrongTag, nonzeroImageAddress] {
      #expect(throws: ImageVerificationRejection.notAnImage) {
        try verifyImageArtifact(artifact, architecture: .x64, role: .systemExecutable)
      }
    }

    // Metadata table bytes cannot also be ELF control bytes or loaded image
    // bytes. Re-stamp the section offset honestly so these mutations exercise
    // ownership, not a corrupt build identifier.
    func u16(_ at: Int) -> Int { Int(original[at]) | Int(original[at + 1]) << 8 }
    func u32(_ at: Int) -> Int {
      var value = 0
      for index in 0..<4 { value |= Int(original[at + index]) << (index * 8) }
      return value
    }
    func u64(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(original[at + index]) << (index * 8) }
      return value
    }
    let sectionAt = try #require(verificationSectionHeaderAt(original, named: ".tirinit"))
    let sectionsAt = u64(40)
    let programsAt = u64(32)
    var firstLoadAt: Int?
    for index in 0..<u16(56) {
      let program = programsAt + index * 56
      if u32(program) == 1 {
        firstLoadAt = u64(program + 8)
        break
      }
    }
    let loadAt = try #require(firstLoadAt)
    let stringHeader = sectionsAt + u16(62) * 64
    let namesAt = u64(stringHeader + 24)
    for target in [32, programsAt, sectionsAt, namesAt, loadAt] {
      let overlapping = try #require(
        restampUnsignedImage(original) { output, _, _ in
          verificationPut64(UInt64(target), into: &output, at: sectionAt + 24)
        })
      #expect(throws: ImageVerificationRejection.notAnImage) {
        try verifyImageArtifact(overlapping, architecture: .x64, role: .systemExecutable)
      }
    }
  }
}
