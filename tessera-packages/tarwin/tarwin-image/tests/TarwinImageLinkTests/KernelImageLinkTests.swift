import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinLoader
import Testing

private let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]

private func metadata(_ architecture: KernelImageArchitecture) -> KernelImageMetadata {
  let train = KernelImageVersion(year: 26, month: 11, week: 1)
  return KernelImageMetadata.baseline(
    architecture, buildTrain: train, tirVersion: train, expiryTrain: train)!
}

private func link(_ input: StaticLink) throws -> LinkedKernelImage {
  try linkKernelImage(
    input.bytes(), architecture: input.architecture, metadata: metadata(input.architecture))
}

private func word(_ memory: [UInt8], _ at: UInt64) -> UInt64 {
  (0..<8).reduce(0) { $0 | UInt64(memory[Int(at) + $1]) << ($1 * 8) }
}

private func programHeaders(_ image: [UInt8]) -> [(type: UInt32, flags: UInt32)] {
  let count = Int(image[56]) | Int(image[57]) << 8
  return (0..<count).map { index in
    let at = 64 + index * 56
    func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(image[at + $1]) << ($1 * 8) } }
    return (u32(at), u32(at + 4))
  }
}

private struct ProgramHeaderFields: Equatable {
  var type: UInt32
  var flags: UInt32
  var offset: UInt64
  var address: UInt64
  var fileBytes: UInt64
  var memoryBytes: UInt64
  var alignment: UInt64
}

private func detailedProgramHeaders(_ image: [UInt8]) -> [ProgramHeaderFields] {
  func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(image[at + $1]) << ($1 * 8) } }
  func u64(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(image[at + $1]) << ($1 * 8) } }
  let count = Int(image[56]) | Int(image[57]) << 8
  return (0..<count).map { index in
    let at = 64 + index * 56
    return ProgramHeaderFields(
      type: u32(at), flags: u32(at + 4), offset: u64(at + 8), address: u64(at + 16),
      fileBytes: u64(at + 32), memoryBytes: u64(at + 40), alignment: u64(at + 48))
  }
}

/// Install the image the way tarboot does and return the placed memory.
private func bootInstall(
  _ image: LinkedKernelImage, bytes: [UInt8]? = nil, architecture: KernelImageArchitecture,
  virtualBase: UInt64, physicalBase: UInt64
) -> (memory: [UInt8], entry: UInt64)? {
  var memory = [UInt8](repeating: 0xa5, count: Int(image.layout.extents.imageEnd))
  var entry: UInt64?
  (bytes ?? image.bytes).withUnsafeBytes { file in
    var scratch = BootBlake3Scratch()
    guard
      let inspected = Tarboot.inspectUnsignedELF(
        file, target: architecture.machine, addressLimit: kernelImageByteLimit, finalized: false,
        requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch)
    else { return }
    memory.withUnsafeMutableBytes { target in
      entry = Tarboot.installKernelImage(
        inspected, file: file, memory: target, virtualBase: virtualBase,
        physicalBase: physicalBase)
    }
  }
  guard let entry else { return nil }
  return (memory, entry)
}

/// The kernel-side loader's view: an unsigned kernel-profile artifact for
/// the unmodified baseline target.
private func loaderAccepts(_ image: [UInt8], _ architecture: KernelImageArchitecture) -> Bool {
  let machine: UInt16 = architecture.machine
  return image.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
    let wanted: Int? = TarwinLoader.unsignedInspectionScratchCount(
      raw, machine: machine, addressLimit: kernelImageByteLimit, finalized: false,
      requiresEntry: true)
    guard let count = wanted else { return false }
    let scratch = UnsafeMutableBufferPointer<TarwinLoader.BlakeCv>.allocate(capacity: count)
    defer { scratch.deallocate() }
    scratch.initialize(
      repeating: TarwinLoader.BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
    let inspected: TarwinLoader.UnsignedArtifact? = TarwinLoader.inspectUnsignedArtifact(
      raw, machine: machine, addressLimit: kernelImageByteLimit, finalized: false,
      requiresEntry: true, scratch: scratch)
    guard let artifact = inspected, let profile = artifact.notes.profile,
      let target = artifact.notes.target
    else { return false }
    let targetBytes = UnsafeRawBufferPointer(rebasing: raw[target])
    return raw[profile.lowerBound] == 3 && raw[profile.lowerBound + 1] == 4
      && TarwinLoader.matchesW0Baseline(targetBytes, machine: machine)
  }
}

private struct LinkTestInitializer {
  var entry: UInt64
  var tag: UInt32
  var priority: UInt16
  var functionIndex: UInt32
}

private func put16(_ value: UInt16, into bytes: inout [UInt8], at: Int) {
  for index in 0..<2 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func put32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
  for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func put64(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

/// Code containing the exact typed-entry prologues initializer records name.
private func initializerCode(_ architecture: KernelImageArchitecture, tags: [UInt32]) -> [UInt8] {
  var code = [UInt8](repeating: 0, count: max(256, (tags.count + 2) * 16))
  for (index, tag) in tags.enumerated() {
    let entry = (index + 1) * 16
    put32(tag, into: &code, at: entry - 4)
    switch architecture {
    case .x64:
      code[entry - 5] = 0xb8
      put32(0xfa1e_0ff3, into: &code, at: entry)
    case .aarch64:
      put32(0xd503_245f, into: &code, at: entry)
    case .rv64:
      put32(tag << 12 | 0x17, into: &code, at: entry)
    }
  }
  return code
}

private func initializerTable(_ records: [LinkTestInitializer]) -> [UInt8] {
  var table: [UInt8] = [0x54, 0x49, 0x4e, 0x49, 1, 0, 0, 0]
  table += (0..<4).map { UInt8(truncatingIfNeeded: UInt32(records.count) >> ($0 * 8)) }
  table += [0, 0, 0, 0]
  for record in records {
    let at = table.count
    table += [UInt8](repeating: 0, count: 20)
    put64(record.entry, into: &table, at: at)
    put32(record.tag, into: &table, at: at + 8)
    put16(record.priority, into: &table, at: at + 12)
    put32(record.functionIndex, into: &table, at: at + 16)
  }
  return table
}

private struct LinkTestDynamicSymbol {
  var name: UInt32
  var kind: UInt8
  var section: UInt16
  var value: UInt64
  var size: UInt64
}

private func dynamicStrings(_ names: [String]) -> (bytes: [UInt8], offsets: [UInt32]) {
  var bytes: [UInt8] = [0]
  var offsets: [UInt32] = []
  for name in names {
    offsets.append(UInt32(bytes.count))
    bytes += Array(name.utf8) + [0]
  }
  return (bytes, offsets)
}

private func dynamicSymbolTable(_ symbols: [LinkTestDynamicSymbol]) -> [UInt8] {
  var table = [UInt8](repeating: 0, count: 24)
  for symbol in symbols {
    let at = table.count
    table += [UInt8](repeating: 0, count: 24)
    put32(symbol.name, into: &table, at: at)
    table[at + 4] = symbol.kind
    put16(symbol.section, into: &table, at: at + 6)
    put64(symbol.value, into: &table, at: at + 8)
    put64(symbol.size, into: &table, at: at + 16)
  }
  return table
}

private struct ELFSectionHeaderFields {
  var index: Int
  var type: UInt32
  var flags: UInt64
  var address: UInt64
  var offset: UInt64
  var size: UInt64
  var link: UInt32
  var info: UInt32
  var alignment: UInt64
  var entrySize: UInt64
}

/// Read one section header from an ELF64 image by exact section name.
private func sectionHeader(_ image: [UInt8], named wanted: String) -> ELFSectionHeaderFields? {
  func u16(_ at: Int) -> UInt16 { UInt16(image[at]) | UInt16(image[at + 1]) << 8 }
  func u32(_ at: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(image[at + $1]) << ($1 * 8) }
  }
  func u64(_ at: Int) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(image[at + $1]) << ($1 * 8) }
  }
  let tableAt = Int(u64(40))
  let count = Int(u16(60))
  let namesIndex = Int(u16(62))
  guard count > 0, namesIndex < count, tableAt <= image.count,
    count <= (image.count - tableAt) / 64
  else { return nil }
  let namesHeader = tableAt + namesIndex * 64
  let namesAt = Int(u64(namesHeader + 24))
  let namesCount = Int(u64(namesHeader + 32))
  guard namesAt <= image.count, namesCount <= image.count - namesAt else { return nil }
  let wantedBytes = Array(wanted.utf8)
  for index in 1..<count {
    let at = tableAt + index * 64
    let nameOffset = Int(u32(at))
    guard nameOffset < namesCount else { continue }
    let start = namesAt + nameOffset
    var end = start
    while end < namesAt + namesCount && image[end] != 0 { end += 1 }
    guard end < namesAt + namesCount, Array(image[start..<end]) == wantedBytes else { continue }
    return ELFSectionHeaderFields(
      index: index, type: u32(at + 4), flags: u64(at + 8), address: u64(at + 16),
      offset: u64(at + 24), size: u64(at + 32),
      link: u32(at + 40), info: u32(at + 44), alignment: u64(at + 48), entrySize: u64(at + 56))
  }
  return nil
}

private func inputWithInitializers(
  _ architecture: KernelImageArchitecture, table: [UInt8], tags: [UInt32]
) -> StaticLink {
  var input = StaticLink(architecture: architecture)
  input.code = initializerCode(architecture, tags: tags)
  input.extraSection = (".tirinit", 0)
  input.extraSectionAddress = 0
  input.extraSectionContent = table
  return input
}

private func wireLE(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func wireText(_ string: String) -> [UInt8] {
  wireLE(UInt64(string.utf8.count), 2) + Array(string.utf8)
}

/// Serialize the input `.tirload` evidence of a static link. Its relative
/// table is normally empty: tarwin-image-link is the single producer of that
/// table from `.rela.dyn`.
private func tld1Directory(_ tables: [(bytes: [UInt8], count: UInt32)]) -> [UInt8] {
  var position = 16 + 16 * tables.count
  let total = position + tables.reduce(0) { $0 + $1.bytes.count }
  var out = Array("TLD1".utf8)
  out += wireLE(UInt64(tables.count == 9 ? 2 : 1), 2) + wireLE(UInt64(tables.count), 2)
  out += wireLE(UInt64(total), 4) + wireLE(0, 4)
  for table in tables {
    out += wireLE(UInt64(position), 4) + wireLE(UInt64(table.bytes.count), 4)
    out += wireLE(UInt64(table.count), 4) + wireLE(0, 4)
    position += table.bytes.count
  }
  for table in tables { out += table.bytes }
  return out
}

/// Read one section's exact bytes from an ELF64 image, for comparing the
/// producer's metadata with what the consumer's section inventory sees.
private func sectionBytes(_ image: [UInt8], named wanted: String) -> [UInt8]? {
  func u16(_ at: Int) -> UInt16 { UInt16(image[at]) | UInt16(image[at + 1]) << 8 }
  func u32(_ at: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(image[at + $1]) << ($1 * 8) }
  }
  func u64(_ at: Int) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(image[at + $1]) << ($1 * 8) }
  }
  guard image.count >= 64 else { return nil }
  let tableAt = Int(u64(40))
  let count = Int(u16(60))
  let namesIndex = Int(u16(62))
  guard tableAt >= 0, count > 0, namesIndex < count,
    tableAt <= image.count, count <= (image.count - tableAt) / 64
  else { return nil }
  let namesHeader = tableAt + namesIndex * 64
  let namesAt = Int(u64(namesHeader + 24))
  let namesCount = Int(u64(namesHeader + 32))
  guard namesAt >= 0, namesCount >= 0, namesAt <= image.count, namesCount <= image.count - namesAt
  else { return nil }
  let namesEnd = namesAt + namesCount
  let wantedBytes = Array(wanted.utf8)
  for index in 1..<count {
    let at = tableAt + index * 64
    let nameOffset = Int(u32(at))
    guard nameOffset < namesCount else { continue }
    let start = namesAt + nameOffset
    var end = start
    while end < namesEnd && image[end] != 0 { end += 1 }
    guard end < namesEnd, Array(image[start..<end]) == wantedBytes else { continue }
    let offset = Int(u64(at + 24))
    let size = Int(u64(at + 32))
    guard offset >= 0, size >= 0, offset <= image.count, size <= image.count - offset
    else { return nil }
    return Array(image[offset..<(offset + size)])
  }
  return nil
}

/// Link the native-binding fixture as the framework role that is permitted
/// non-relative loader records.
private func linkNativeBindingInput(_ input: StaticLink) throws -> LinkedKernelImage {
  var described = metadata(input.architecture)
  described.role = .systemFramework
  return try linkKernelImage(
    input.bytes(), architecture: input.architecture, metadata: described)
}

/// A static x64 framework link carrying exact input evidence for one data
/// import, one runtime entry, one dispatch set, one feature byte and one
/// dispatch data field. The input `.tirload` names the same image RVAs the
/// converter preserves, so no evidence is inferred from names. The field can
/// arrive either as an already formed input TLD1 v2 table or as the source
/// DISPATCH64 relocation a static linker leaves for image conversion.
private func nativeBindingInput(
  relativeRecords: Bool = false, inputDispatchFields: Bool = true,
  sourceDispatchFixups: Bool = false
) -> StaticLink {
  var input = StaticLink(architecture: .x64)
  let tag: UInt32 = 0x1234
  input.code = initializerCode(.x64, tags: [tag, tag])

  var importContent = [UInt8](repeating: 0, count: 16 + 3 * 8)
  put32(1, into: &importContent, at: 4)
  put32(1, into: &importContent, at: 8)
  put32(1, into: &importContent, at: 12)
  input.tirImportContent = importContent
  input.tirFeatureContent = [0]

  let fallback = input.codeAt + 16
  var relocated = [UInt8](repeating: 0xee, count: input.relocatedSlots * 8)
  put64(fallback, into: &relocated, at: 8)
  input.relocatedContent = relocated

  let runtimeSlot = input.tirImportAt + 16
  let dispatchSlot = runtimeSlot + 8
  let dataImportSlot = dispatchSlot + 8
  let dispatchField = input.relocatedAt + 8

  var imports = wireLE(dataImportSlot, 8) + [1, 1] + [UInt8](repeating: 0, count: 16)
  imports += wireLE(0, 4) + wireText("framework") + wireText("object")
  var dispatch = wireLE(dispatchSlot, 8) + wireLE(UInt64(tag), 4) + wireLE(2, 2)
  dispatch += wireLE(input.codeAt + 32, 8) + wireLE(1, 2) + wireText("avx2")
  dispatch += wireLE(fallback, 8) + wireLE(0, 2)
  let relativeBytes = relativeRecords ? wireLE(input.relocatedAt, 8) : []
  var tables: [(bytes: [UInt8], count: UInt32)] = [
    (relativeBytes, relativeRecords ? 1 : 0),
    ([], 0),
    (imports, 1),
    (wireLE(runtimeSlot, 8) + wireLE(0x50, 2), 1),
    (dispatch, 1),
    ([], 0),
    (wireLE(0, 4), 1),
    (wireLE(input.tirFeatureAt, 8) + wireText("avx2"), 1),
  ]
  if inputDispatchFields {
    tables.append((wireLE(dispatchField, 8) + wireLE(dispatchSlot, 8), 1))
  }
  input.metadataSections = [(".tirload", tld1Directory(tables))]
  if sourceDispatchFixups {
    input.relocations = input.effectiveRelocations + [
      StaticLink.Relocation(
        offset: dispatchField, type: tarwinSourceDispatch64RelocationType, symbol: 7,
        addend: 0)
    ]
  }
  return input
}

/// A minimal non-kernel input carrying one TLS-offset record. When
/// `relroSlot` is true the destination is an otherwise unrelocated word of
/// `.data.rel.ro`; when false it is a word of plain `.data`, which remains a
/// writable file-backed destination but is not RELRO at the same image
/// displacement. The consumer artifact inspection admits both shapes because
/// its wire proof is not the complete linkage contract; signed-artifact
/// verification must distinguish them through the production linkage proof.
private func tlsLoaderRecordInput(relroSlot: Bool, relocatedSlots: Int = 600) -> StaticLink {
  var input = StaticLink(architecture: .x64)
  input.relocatedSlots = relocatedSlots
  input.tlsDataBytes = 16
  let slot = relroSlot ? input.relocatedAt + 3 * 8 : input.dataAt + 15 * 8
  let dynamicRelocations = input.effectiveRelocations.filter { $0.offset != slot }
  input.relocations = dynamicRelocations
  let empty: (bytes: [UInt8], count: UInt32) = ([], 0)
  input.metadataSections = [
    (
      ".tirload",
      tld1Directory([
        empty,
        empty,
        empty,
        empty,
        empty,
        (wireLE(slot, 8) + wireLE(0, 8), 1),
        (wireLE(0, 4), 1),
        empty,
      ])
    )
  ]
  return input
}

/// Link and honestly sign one system-framework fixture. The signature is
/// produced only after the unsigned artifact passes its consumer inspection,
/// so a later verification refusal is evidence of the deeper executable
/// linkage contract rather than a malformed signature envelope.
private func signedNativeBindingFixture(_ input: StaticLink) throws -> [UInt8] {
  let unsigned = try linkNativeBindingInput(input).bytes
  let prepared = try prepareImageSignature(
    unsigned, architecture: .x64, role: .systemFramework, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

@Suite struct KernelImageLinkTests {
  /// The early images of a boot set (section 6.3) link like the kernel and
  /// are what tarboot's inspection reads them as: the role's profile and
  /// kind, and no entry point for a framework.
  @Test(arguments: architectures)
  func earlyImageRolesAreLinkedAsTheirProfile(_ architecture: KernelImageArchitecture) throws {
    let roles: [(ImageRole, [UInt8])] = [
      (.systemExecutable, [1, 0]), (.systemFramework, [1, 1]), (.driver, [2, 3]),
    ]
    for (role, expected) in roles {
      var described = metadata(architecture)
      described.role = role
      let input = StaticLink(architecture: architecture)
      let image = try linkKernelImage(
        input.bytes(), architecture: architecture, metadata: described)
      let hasEntry = role != .systemFramework
      #expect((image.layout.entry != 0) == hasEntry)
      var scratch = BootBlake3Scratch()
      let profile = image.bytes.withUnsafeBytes { raw -> [UInt8]? in
        guard
          let inspected = inspectUnsignedELF(
            raw, target: architecture.machine, addressLimit: UInt64.max, finalized: false,
            requiresEntry: hasEntry, requiresLoaderRecords: true, scratch: &scratch),
          let range = inspected.notes.profile
        else { return nil }
        return Array(raw[range])
      }
      #expect(profile == expected)
      // A framework is not an image something can be entered at.
      if !hasEntry {
        let enterable = image.bytes.withUnsafeBytes { raw in
          inspectUnsignedELF(
            raw, target: architecture.machine, addressLimit: UInt64.max, finalized: false,
            requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch) != nil
        }
        #expect(!enterable)
      }
    }
  }

  /// Native binding evidence is carried exactly into TLD1 v2 while the input
  /// evidence section itself is consumed. The emitted image keeps the RELRO
  /// `.tirimport` and `.tirfeat` placement the runtime resolver will write.
  @Test func nativeBindingRecordsAreCarriedIntoVersion2LoaderRecords() throws {
    let input = nativeBindingInput()
    let inputRecords = input.metadataSections[0].content
    let image = try linkNativeBindingInput(input)
    let outputRecords = try #require(sectionBytes(image.bytes, named: ".tirload"))
    let outputImport = try #require(sectionBytes(image.bytes, named: ".tirimport"))
    let outputFeatures = try #require(sectionBytes(image.bytes, named: ".tirfeat"))
    let importHeader = try #require(sectionHeader(image.bytes, named: ".tirimport"))
    let featureHeader = try #require(sectionHeader(image.bytes, named: ".tirfeat"))
    let inputDirectory = inputRecords.withUnsafeBytes { raw in
      TarwinLoader.inspectLoaderRecords(raw, addressLimit: UInt64.max)
    }
    let recordsMatch = outputRecords.withUnsafeBytes { raw -> Bool in
      guard let inputDirectory,
        let outputDirectory = TarwinLoader.inspectLoaderRecords(raw, addressLimit: UInt64.max),
        outputRecords[4] == 2, outputRecords[6] == 9,
        outputDirectory[.relative].count != 0,
        outputDirectory[.dispatchFields].count == 1
      else { return false }
      for kind in [
        TarwinLoader.LoaderTableKind.authenticated, .imports, .runtime, .dispatch, .tls, .gpu,
        .features, .dispatchFields,
      ]
      where Array(inputRecords[inputDirectory[kind].bytes])
        != Array(outputRecords[outputDirectory[kind].bytes])
      {
        return false
      }
      return true
    }
    let relro = detailedProgramHeaders(image.bytes).contains { program in
      program.type == 0x6474_e552 && program.address <= importHeader.address
        && featureHeader.address + UInt64(outputFeatures.count) <= program.address + program.memoryBytes
    }
    #expect(
      recordsMatch && outputImport == (input.tirImportContent ?? [])
        && outputFeatures == (input.tirFeatureContent ?? []) && relro)
  }

  /// Signed artifact verification does not stop at the wire shape of TLD1.
  /// It composes the production linkage proof over the same immutable bytes:
  /// the RELRO TLS slot validates and the report carries the decoded write
  /// set's size as evidence rather than a boolean hidden inside acceptance.
  @Test func signedArtifactLinkageWriteSetIsValidated() throws {
    let image = try signedNativeBindingFixture(tlsLoaderRecordInput(relroSlot: true))
    let verification = try verifyImageArtifact(
      image, architecture: .x64, role: .systemFramework)
    let writes = try #require(verification.signedLinkageWriteCount)
    #expect(writes > 0)
  }

  /// A TLS relocation slot in plain writable data passes the unsigned wire
  /// inspection because it is file-backed writable memory. It is still not a
  /// valid executable artifact: IMAGE-WIRE requires the same displacement to
  /// be RELRO after relocation sealing. Honest signatures cannot launder the
  /// malformed write contract into verified evidence.
  @Test func signedArtifactWithNonRELROTLSWriteIsRefused() throws {
    let image = try signedNativeBindingFixture(tlsLoaderRecordInput(relroSlot: false))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(image, architecture: .x64, role: .systemFramework)
    }
  }

  /// The reservation used for linkage validation is the process loader's
  /// placement requirement, not merely the largest ELF virtual end. A signed
  /// image whose zero-fill extent cannot fit the section 13.9 process image
  /// window has no valid reservation in which its write set could execute;
  /// verification refuses it even though the file itself is small and its
  /// signature is honest.
  @Test func signedArtifactBeyondTheProcessImageWindowIsRefused() throws {
    var input = StaticLink(architecture: .x64)
    input.zeroFillBytes = UInt64(imageWindow.count) + input.page
    let image = try signedNativeBindingFixture(input)
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(image, architecture: .x64, role: .systemFramework)
    }
  }

  /// Scale evidence for the verification half of linkage validation: many
  /// decoded relative destinations plus the non-relative TLS record are
  /// revalidated on every independent artifact verification, without caching
  /// the first artifact's result.
  @Test func signedLinkageValidationScalesWithTheWriteSet() throws {
    let image = try signedNativeBindingFixture(
      tlsLoaderRecordInput(relroSlot: true, relocatedSlots: 4096))
    let started = ContinuousClock.now
    var verified = 0
    for _ in 0..<20 {
      if try verifyImageArtifact(image, architecture: .x64, role: .systemFramework)
        .signedLinkageWriteCount != nil
      {
        verified += 1
      }
    }
    print("native-image linkage validation: 20 passes over a 4096-slot image in \(ContinuousClock.now - started)")
    #expect(verified == 20)
  }

  /// A static linker's zero-addend DISPATCH64 source fixup is not copied as
  /// an ELF relocation or rewritten in place: the converter binds it through
  /// the immutable fallback word and emits exactly the TLD1 v2 field record
  /// the runtime resolver consumes.
  @Test func sourceDispatchFixupsBecomeVersion2FieldRecords() throws {
    let input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    let image = try linkNativeBindingInput(input)
    let outputRecords = try #require(sectionBytes(image.bytes, named: ".tirload"))
    let relocated = try #require(sectionBytes(image.bytes, named: ".data.rel.ro"))
    let expectedFields = wireLE(input.relocatedAt + 8, 8) + wireLE(input.tirImportAt + 24, 8)
    let fieldsMatch = outputRecords.withUnsafeBytes { raw -> Bool in
      guard outputRecords[4] == 2, outputRecords[6] == 9,
        let directory = TarwinLoader.inspectLoaderRecords(raw, addressLimit: UInt64.max),
        directory[.dispatchFields].count == 1
      else { return false }
      return Array(outputRecords[directory[.dispatchFields].bytes]) == expectedFields
    }
    #expect(fieldsMatch && word(relocated, 8) == input.codeAt + 16)
  }

  /// Multiple fields of one dispatch set are independent DISPATCH64 fixups.
  /// The output table is canonical field order even when the static linker's
  /// relocation list names a later field first; sharing the set's slot is the
  /// intended many-field case, not duplicate authority.
  @Test func unorderedSharedDispatchSourceFieldsAreCanonicalized() throws {
    var input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    var content = input.relocatedContent ?? []
    put64(input.codeAt + 16, into: &content, at: 40)
    input.relocatedContent = content
    var relocations = input.effectiveRelocations
    let first = relocations.removeLast()
    relocations.append(
      StaticLink.Relocation(
        offset: input.relocatedAt + 40, type: tarwinSourceDispatch64RelocationType,
        symbol: 8, addend: 0))
    relocations.append(first)
    input.relocations = relocations

    let image = try linkNativeBindingInput(input)
    let outputRecords = try #require(sectionBytes(image.bytes, named: ".tirload"))
    let slot = wireLE(input.tirImportAt + 24, 8)
    let expected = wireLE(input.relocatedAt + 8, 8) + slot
      + wireLE(input.relocatedAt + 40, 8) + slot
    let fieldsMatch = outputRecords.withUnsafeBytes { raw -> Bool in
      guard let directory = TarwinLoader.inspectLoaderRecords(raw, addressLimit: UInt64.max),
        directory[.dispatchFields].count == 2
      else { return false }
      return Array(outputRecords[directory[.dispatchFields].bytes]) == expected
    }
    #expect(fieldsMatch)
  }

  /// The source relocation carries no numeric binding operand of its own.
  /// A nonzero addend cannot be silently ignored because it would be a second
  /// binding authority beside the immutable fallback word.
  @Test func dispatchSourceFixupWithAnAddendIsRefused() {
    var input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    var relocations = input.effectiveRelocations
    relocations[relocations.count - 1].addend = 8
    input.relocations = relocations
    #expect(throws: KernelLinkError.self) { try linkNativeBindingInput(input) }
  }

  /// The source fixup has no explicit tag, so its only binding evidence is
  /// the field's original fallback word. A word naming another candidate is
  /// not authority to choose or infer a dispatch set.
  @Test func dispatchSourceFixupWithAForeignWordIsRefused() {
    var input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    var content = input.relocatedContent ?? []
    put64(input.codeAt + 32, into: &content, at: 8)
    input.relocatedContent = content
    #expect(throws: KernelLinkError.self) { try linkNativeBindingInput(input) }
  }

  /// Already formed TLD1 field records and source fixups describe the same
  /// authority. The converter refuses their combination rather than merging
  /// two potentially divergent sources into one signed table.
  @Test func competingDispatchFieldAuthoritiesAreRefused() {
    let input = nativeBindingInput(inputDispatchFields: true, sourceDispatchFixups: true)
    #expect(throws: KernelLinkError.self) { try linkNativeBindingInput(input) }
  }

  /// DISPATCH64 fields are RELRO data of `.data.rel.ro`, not ordinary
  /// writable storage. Moving the same fixup into `.data` is refused rather
  /// than relocated into a section the runtime contract does not permit.
  @Test func dispatchSourceFixupOutsideRelocatedReadOnlyDataIsRefused() {
    var input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    var relocations = input.effectiveRelocations
    relocations[relocations.count - 1].offset = input.dataAt
    input.relocations = relocations
    #expect(throws: KernelLinkError.self) { try linkNativeBindingInput(input) }
  }

  /// Kernel-profile images retain the section 7.5 relative-only rule, and
  /// the native-binding sections a source dispatch fixup needs are themselves
  /// outside IM-002's kernel inventory. The producer fails that foreign
  /// section evidence before it can treat the binding fixup as kernel data.
  @Test func kernelDispatchSourceFixupIsRefused() {
    let input = nativeBindingInput(inputDispatchFields: false, sourceDispatchFixups: true)
    #expect(throws: KernelLinkError.foreignSection(".tirimport")) {
      try link(input)
    }
  }

  /// `.tirimport` is exclusively the resolver's write area. A relocation into
  /// even one slot must not leave the image converter, regardless of the
  /// otherwise valid input records that name that slot.
  @Test func relocationIntoNativeImportSlotsIsRefused() {
    var input = nativeBindingInput()
    var relocations = input.effectiveRelocations
    relocations.append(
      .init(offset: input.tirImportAt + 16, type: input.relativeType, addend: input.readOnlyAt))
    input.relocations = relocations
    #expect(throws: KernelLinkError.rejectedByLoader) { try linkNativeBindingInput(input) }
  }

  /// A TLD1 v2 data field and a RELR slot are two relocation authorities for
  /// one storage word. The producer's final consumer proof rejects their
  /// overlap even when each record is otherwise valid alone.
  @Test func relocationOverlappingDispatchFieldIsRefused() {
    var input = nativeBindingInput()
    var relocations = input.effectiveRelocations
    relocations.append(
      .init(offset: input.relocatedAt + 8, type: input.relativeType, addend: input.readOnlyAt))
    input.relocations = relocations
    #expect(throws: KernelLinkError.rejectedByLoader) { try linkNativeBindingInput(input) }
  }

  /// The input records are evidence only. If a static link already claims
  /// relative-relocation authority, the converter refuses it rather than
  /// merging two sources for one relocation table.
  @Test func inputRelativeLoaderRecordsAreRefused() {
    let input = nativeBindingInput(relativeRecords: true)
    #expect(throws: KernelLinkError.self) { try linkNativeBindingInput(input) }
  }

  /// A framework's exported RIDL members survive the conversion as TVISA's
  /// native dynamic symbol table. The producer unloads the ELF container,
  /// retargets every section index to the image it emits, and keeps both
  /// function and data-object exports distinct exactly as LD-065 requires.
  @Test(arguments: architectures)
  func frameworkDynamicExportsAreCarriedAsNonLoadedMetadata(
    _ architecture: KernelImageArchitecture
  ) throws {
    var input = StaticLink(architecture: architecture)
    input.code = initializerCode(architecture, tags: [0x0001_2222])
    let strings = dynamicStrings(["exportedFunction", "exportedObject"])
    input.dynamicStringBytes = strings.bytes
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x12, section: 1,
        value: input.codeAt + 16, size: 16),
      LinkTestDynamicSymbol(
        name: strings.offsets[1], kind: 0x11, section: 2,
        value: input.readOnlyAt + 8, size: 8),
    ])
    var described = metadata(architecture)
    described.role = .systemFramework
    let image = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: described)

    let symbolHeader = try #require(sectionHeader(image.bytes, named: ".dynsym"))
    let stringHeader = try #require(sectionHeader(image.bytes, named: ".dynstr"))
    let textHeader = try #require(sectionHeader(image.bytes, named: ".text"))
    let rodataHeader = try #require(sectionHeader(image.bytes, named: ".rodata"))
    #expect(symbolHeader.type == 11 && symbolHeader.flags == 0 && symbolHeader.address == 0)
    #expect(symbolHeader.link == UInt32(stringHeader.index) && symbolHeader.info == 1)
    #expect(symbolHeader.alignment == 8 && symbolHeader.entrySize == 24)
    #expect(stringHeader.type == 3 && stringHeader.flags == 0 && stringHeader.address == 0)
    let symbols = try #require(sectionBytes(image.bytes, named: ".dynsym"))
    #expect(symbols.count == 72)
    #expect(sectionBytes(image.bytes, named: ".dynstr") == strings.bytes)
    #expect(UInt16(symbols[24 + 6]) | UInt16(symbols[24 + 7]) << 8 == UInt16(textHeader.index))
    #expect(UInt16(symbols[48 + 6]) | UInt16(symbols[48 + 7]) << 8 == UInt16(rodataHeader.index))
  }

  /// Non-loaded native metadata is signed artifact evidence, never memory:
  /// the converter carries the exact bytes in TVISA inventory order and the
  /// output's own consumer proof admits them.
  @Test func nativeNonLoadedMetadataIsCarriedExactly() throws {
    var input = StaticLink(architecture: .x64)
    input.metadataSections = [
      (".tirdeps", [1, 2, 3]),
      (".tirbridge", [4, 5]),
      (".tirrt", [6, 7, 8, 9]),
    ]
    var described = metadata(.x64)
    described.role = .systemFramework
    let image = try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
    for (name, bytes) in input.metadataSections {
      let header = try #require(sectionHeader(image.bytes, named: name))
      #expect(header.type == 1 && header.flags == 0 && header.address == 0)
      #expect(sectionBytes(image.bytes, named: name) == bytes)
    }
    let deps = try #require(sectionHeader(image.bytes, named: ".tirdeps"))
    let bridge = try #require(sectionHeader(image.bytes, named: ".tirbridge"))
    let runtime = try #require(sectionHeader(image.bytes, named: ".tirrt"))
    #expect(deps.index < bridge.index && bridge.index < runtime.index)
  }

  /// The export container is a pair: a string table without its symbol table
  /// cannot be silently dropped as if no export contract existed.
  @Test func dynamicStringsWithoutSymbolsRefuseTheLink() {
    var input = StaticLink(architecture: .x64)
    input.dynamicStringBytes = [0]
    var described = metadata(.x64)
    described.role = .systemFramework
    #expect(throws: KernelLinkError.metadata("the native dynamic symbol table is malformed")) {
      try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
    }
  }

  /// Empty input dynamic tables carry no export contract at all. They remain
  /// linker apparatus the conversion drops, whether the role exports or not.
  @Test func emptyDynamicTablesAreDropped() throws {
    var input = StaticLink(architecture: .x64)
    input.dynamicSymbolBytes = []
    input.dynamicStringBytes = []
    var described = metadata(.x64)
    described.role = .systemFramework
    let image = try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
    #expect(sectionBytes(image.bytes, named: ".dynsym") == nil)
    #expect(sectionBytes(image.bytes, named: ".dynstr") == nil)
  }

  /// A null-only input table is how an ordinary link spells "no exports":
  /// its string table may be exactly the empty-string byte, and the output
  /// simply omits the optional pair.
  @Test func nullOnlyDynamicTableIsDropped() throws {
    var input = StaticLink(architecture: .aarch64)
    input.dynamicSymbolBytes = dynamicSymbolTable([])
    input.dynamicStringBytes = [0]
    var described = metadata(.aarch64)
    described.role = .systemFramework
    let image = try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: described)
    #expect(sectionBytes(image.bytes, named: ".dynsym") == nil)
    #expect(sectionBytes(image.bytes, named: ".dynstr") == nil)
  }

  /// The kernel has no native export interface; its input dynamic table is
  /// still the dynamic-loader apparatus IM-001 removes.
  @Test func kernelDynamicSymbolsAreNotCarried() throws {
    var input = StaticLink(architecture: .aarch64)
    let strings = dynamicStrings(["kernelExport"])
    input.dynamicStringBytes = strings.bytes
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x12, section: 1,
        value: input.codeAt + 16, size: 16),
    ])
    let image = try link(input)
    #expect(sectionBytes(image.bytes, named: ".dynsym") == nil)
    #expect(sectionBytes(image.bytes, named: ".dynstr") == nil)
  }

  /// An undefined or otherwise non-exportable input symbol cannot silently
  /// vanish from a framework contract: the producer refuses the link.
  @Test func undefinedDynamicSymbolsRefuseNonKernelLinks() {
    var input = StaticLink(architecture: .x64)
    let strings = dynamicStrings(["missing"])
    input.dynamicStringBytes = strings.bytes
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x12, section: 0,
        value: 0, size: 0),
    ])
    var described = metadata(.x64)
    described.role = .systemFramework
    #expect(throws: KernelLinkError.metadata(".dynsym contains a symbol this image cannot export")) {
      try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
    }
  }

  /// The producer is the first consumer of the export contract it emits. A
  /// function export whose target is aligned code but not the exact typed
  /// landing pad the pinned export index will read never leaves the linker.
  @Test func untypedFunctionDynamicExportsNeverLeaveTheLinker() {
    var input = StaticLink(architecture: .x64)
    let strings = dynamicStrings(["notTyped"])
    input.dynamicStringBytes = strings.bytes
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x12, section: 1,
        value: input.codeAt + 16, size: 16),
    ])
    var described = metadata(.x64)
    described.role = .systemFramework
    #expect(throws: KernelLinkError.rejectedByLoader) {
      try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
    }
  }

  /// Export lookup is one exact name per export. Duplicate names are not a
  /// malformed input detail to drop or repair: the output would not admit the
  /// pinned index, so conversion fails closed.
  @Test func duplicateDynamicExportNamesNeverLeaveTheLinker() {
    var input = StaticLink(architecture: .aarch64)
    input.code = initializerCode(.aarch64, tags: [0x0001_2222])
    let strings = dynamicStrings(["same", "same"])
    input.dynamicStringBytes = strings.bytes
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x12, section: 1,
        value: input.codeAt + 16, size: 16),
      LinkTestDynamicSymbol(
        name: strings.offsets[1], kind: 0x12, section: 1,
        value: input.codeAt + 16, size: 16),
    ])
    var described = metadata(.aarch64)
    described.role = .systemFramework
    #expect(throws: KernelLinkError.rejectedByLoader) {
      try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: described)
    }
  }

  /// TLS has a thread-block address, not one process-wide address, so it is
  /// not an exportable data object even though the image may carry a template.
  @Test func tlsDynamicExportsAreRefused() {
    var input = StaticLink(architecture: .rv64)
    input.tlsDataBytes = 16
    let strings = dynamicStrings(["threadLocal"])
    input.dynamicStringBytes = strings.bytes
    let tlsStart = (input.zeroFillAt + input.zeroFillBytes + input.page - 1) / input.page * input.page
    input.dynamicSymbolBytes = dynamicSymbolTable([
      LinkTestDynamicSymbol(
        name: strings.offsets[0], kind: 0x11, section: 6,
        value: tlsStart, size: 8),
    ])
    var described = metadata(.rv64)
    described.role = .systemFramework
    #expect(throws: KernelLinkError.metadata(".dynsym contains a symbol this image cannot export")) {
      try linkKernelImage(input.bytes(), architecture: .rv64, metadata: described)
    }
  }

  /// Non-kernel boot-set images may carry static TLS (Tarwin section 7.1):
  /// `.tdata` and `.tbss` become one contiguous PT_TLS template inside one
  /// writable, nonexecutable load, with the initializer bytes at the same
  /// file and image displacement. Independent verification accepts that exact
  /// template shape.
  @Test(arguments: architectures)
  func nonKernelImageCarriesASingularTLSTemplate(_ architecture: KernelImageArchitecture) throws {
    var described = metadata(architecture)
    described.role = .driver
    var input = StaticLink(architecture: architecture)
    input.tlsDataBytes = 19
    input.tlsZeroFillBytes = 73
    input.tlsAlignment = 16
    let tlsStart = (input.zeroFillAt + input.zeroFillBytes + input.page - 1) / input.page * input.page
    var relocations = input.effectiveRelocations
    relocations.append(
      .init(offset: tlsStart, type: input.relativeType, addend: input.readOnlyAt + 8))
    input.relocations = relocations
    let image = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: described)
    let programs = detailedProgramHeaders(image.bytes)
    let tlsHeaders = programs.filter { $0.type == 7 }
    #expect(tlsHeaders.count == 1)
    let tls = try #require(tlsHeaders.first)
    let zeroStart = (tlsStart + UInt64(input.tlsDataBytes) + input.tlsAlignment - 1)
      / input.tlsAlignment * input.tlsAlignment
    let memoryBytes = zeroStart + input.tlsZeroFillBytes - tlsStart
    #expect(tls.flags == 4)
    #expect(tls.offset == tlsStart && tls.address == tlsStart)
    #expect(tls.fileBytes == UInt64(input.tlsDataBytes))
    #expect(tls.memoryBytes == memoryBytes)
    #expect(tls.alignment == input.tlsAlignment)
    let containing = programs.filter { program in
      guard program.type == 1, tls.offset >= program.offset, tls.address >= program.address
      else { return false }
      let fileDisplacement = tls.offset - program.offset
      let memoryDisplacement = tls.address - program.address
      return fileDisplacement == memoryDisplacement
        && fileDisplacement + tls.fileBytes <= program.fileBytes
        && memoryDisplacement + tls.memoryBytes <= program.memoryBytes
    }
    #expect(containing.count == 1)
    #expect(containing.first?.flags == 6)
    let initializer = (8..<input.tlsDataBytes).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 9) }
    #expect(word(image.bytes, tlsStart) == input.readOnlyAt + 8)
    #expect(
      Array(image.bytes[Int(tlsStart) + 8..<Int(tlsStart) + input.tlsDataBytes]) == initializer)
    let verification = try verifyImageArtifact(
      image.bytes, architecture: architecture, role: .driver)
    #expect(verification.profile == 2 && verification.kind == 3)
  }

  /// Section 7.5 still forbids loader-applied TLS state in the kernel image:
  /// TLS sections are foreign there even though the other boot-set roles may
  /// carry them.
  @Test(arguments: architectures)
  func kernelImageRefusesTLS(_ architecture: KernelImageArchitecture) {
    var input = StaticLink(architecture: architecture)
    input.tlsDataBytes = 16
    #expect(throws: KernelLinkError.foreignSection(".tdata")) {
      try link(input)
    }
  }

  /// IM-002's kernel inventory has no native binding storage: allocated
  /// `.tirimport` input is foreign to the kernel even though drivers and
  /// frameworks use it inside RELRO.
  @Test func kernelImageRefusesNativeBindingStorage() {
    var input = StaticLink(architecture: .aarch64)
    input.tirImportContent = [UInt8](repeating: 0, count: 16)
    #expect(throws: KernelLinkError.foreignSection(".tirimport")) {
      try link(input)
    }
  }

  /// A malformed TLS section alignment cannot become a valid PT_TLS program
  /// header, so the producer refuses it rather than letting a later consumer
  /// find ambiguous template geometry.
  @Test func tlsAlignmentMustBeAPowerOfTwo() {
    var input = StaticLink(architecture: .aarch64)
    input.tlsDataBytes = 16
    input.tlsAlignment = 3
    var described = metadata(.aarch64)
    described.role = .driver
    #expect(throws: KernelLinkError.layout("TLS section .tdata alignment is not a power of two")) {
      try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: described)
    }
  }

  @Test(arguments: architectures)
  func producedImageIsAcceptedAndRelocatedByTarboot(_ architecture: KernelImageArchitecture)
    throws
  {
    let input = StaticLink(architecture: architecture)
    let image = try link(input)
    let base = try #require(kernelImagePosition(architecture, index: 0x2_5a5a))
    let physical: UInt64 = 0x4000_0000
    let placed = try #require(
      bootInstall(image, architecture: architecture, virtualBase: base, physicalBase: physical))
    #expect(placed.entry == physical + image.layout.entry)
    // Every relocated slot holds its link-time target slid by the base.
    for relocation in input.effectiveRelocations {
      #expect(word(placed.memory, relocation.offset) == base &+ relocation.addend)
    }
    // Slots without a relocation keep their link-time bytes.
    #expect(word(placed.memory, input.relocatedAt + 8) == 0xeeee_eeee_eeee_eeee)
    // Code and read-only bytes are the link's, and zero-fill is zero.
    let source = input.bytes()
    #expect(placed.memory[Int(input.codeAt)] == 1)
    #expect(source.count > 0)
    #expect(word(placed.memory, input.zeroFillAt + 64) == 0)
    #expect(image.layout.relativeRelocationCount == input.effectiveRelocations.count)
  }

  @Test(arguments: architectures)
  func imageCarriesNoDynamicLoadingApparatusAndNoWritableCode(
    _ architecture: KernelImageArchitecture
  ) throws {
    let image = try link(StaticLink(architecture: architecture))
    let programs = programHeaders(image.bytes)
    #expect(!programs.contains { $0.type == 2 || $0.type == 3 })
    #expect(!programs.contains { $0.type == 1 && $0.flags & 3 == 3 })
    #expect(programs.contains { $0.type == 1 && $0.flags & 1 == 1 })
    #expect(programs.contains { $0.type == 0x6474_e552 })
  }

  @Test(arguments: architectures)
  func loaderAcceptsTheImageAsAnUnsignedKernelArtifact(_ architecture: KernelImageArchitecture)
    throws
  {
    let image = try link(StaticLink(architecture: architecture))
    let accepted = loaderAccepts(image.bytes, architecture)
    #expect(accepted)
  }

  @Test func anyChangedByteInvalidatesTheBuildIdentifier() throws {
    let image = try link(StaticLink(architecture: .x64))
    var tampered = image.bytes
    tampered[Int(KernelImageArchitecture.x64.pageBytes) + 3] ^= 0x40
    #expect(
      bootInstall(
        image, bytes: tampered, architecture: .x64, virtualBase: kernelImagePosition(.x64, index: 1)!,
        physicalBase: 0x20_0000) == nil)
  }

  @Test func linkingIsDeterministic() throws {
    let first = try link(StaticLink(architecture: .aarch64))
    let second = try link(StaticLink(architecture: .aarch64))
    #expect(first.bytes == second.bytes)
    var other = StaticLink(architecture: .aarch64)
    other.codeBytes += 16
    #expect(try link(other).buildID != first.buildID)
  }

  @Test(arguments: architectures)
  func nonRelativeRelocationIsRefused(_ architecture: KernelImageArchitecture) {
    var input = StaticLink(architecture: architecture)
    // An absolute or GOT-style relocation against a symbol.
    input.relocations = [
      .init(offset: input.relocatedAt, type: input.relativeType, addend: input.codeAt),
      .init(offset: input.relocatedAt + 8, type: 1, symbol: 1, addend: 0),
    ]
    #expect(throws: KernelLinkError.nonRelativeRelocation(type: 1, offset: input.relocatedAt + 8)) {
      try link(input)
    }
    // A relative type that names a symbol is not a relative relocation.
    input.relocations = [
      .init(offset: input.relocatedAt, type: input.relativeType, symbol: 2, addend: 0)
    ]
    #expect(throws: KernelLinkError.self) { try link(input) }
  }

  @Test func relocationOfCodeOrReadOnlyDataIsRefused() throws {
    var input = StaticLink(architecture: .x64)
    input.relocations = [.init(offset: input.codeAt + 8, type: 8, addend: input.codeAt)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [.init(offset: input.readOnlyAt, type: 8, addend: input.codeAt)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    // Zero-fill memory has no file word to relocate.
    input.relocations = [.init(offset: input.zeroFillAt, type: 8, addend: input.codeAt)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [.init(offset: input.dataAt + 4, type: 8, addend: input.codeAt)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [
      .init(offset: input.dataAt, type: 8, addend: input.codeAt),
      .init(offset: input.dataAt, type: 8, addend: input.codeAt + 8),
    ]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: 1 << 40)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    // The header page is outside the mapped image; the image-end boundary
    // is not. Both facts come through the relocation contract, not the
    // layout of this fixture.
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: 0)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: input.codeAt - 1)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    // The fixture intentionally leaves an unmapped page between the
    // relocated read-only load and writable data.
    let relocatedEnd = input.relocatedAt + UInt64(input.relocatedSlots * 8)
    let gap = (relocatedEnd + input.page - 1) / input.page * input.page
    try #require(gap < input.dataAt)
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: gap)]
    #expect(throws: KernelLinkError.self) { try link(input) }
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: input.codeAt)]
    let end = try link(input).layout.extents.imageEnd
    input.relocations = [.init(offset: input.dataAt, type: 8, addend: end)]
    #expect(throws: Never.self) { try link(input) }
  }

  @Test func positionDependentOrForeignInputIsRefused() {
    var fixed = StaticLink(architecture: .rv64)
    fixed.kind = 2
    #expect(throws: KernelLinkError.self) { try link(fixed) }
    // Wrong machine for the requested architecture.
    #expect(throws: KernelLinkError.self) {
      try linkKernelImage(
        StaticLink(architecture: .x64).bytes(), architecture: .aarch64,
        metadata: metadata(.aarch64))
    }
    var foreign = StaticLink(architecture: .rv64)
    foreign.extraSection = (".got.plt", 3)
    #expect(throws: KernelLinkError.foreignSection(".got.plt")) { try link(foreign) }
    var threadLocal = StaticLink(architecture: .rv64)
    threadLocal.extraSection = (".tdata", 0x403)
    #expect(throws: KernelLinkError.foreignSection(".tdata")) { try link(threadLocal) }
    // Writable and executable code.
    var writableCode = StaticLink(architecture: .rv64)
    writableCode.codeFlags = 7
    #expect(throws: KernelLinkError.self) { try link(writableCode) }
    var badEntry = StaticLink(architecture: .rv64)
    badEntry.entryOffset = 3 * badEntry.page
    #expect(throws: KernelLinkError.self) { try link(badEntry) }
    #expect(throws: KernelLinkError.self) {
      try linkKernelImage([1, 2, 3], architecture: .x64, metadata: metadata(.x64))
    }
  }

  /// §8.1 rule 4: unwinding does not exist in the kernel, so a kernel image
  /// carrying unwind tables is not a kernel image. The other boot-set roles
  /// keep the TVISA unwind inventory.
  @Test func kernelImagesCarryNoUnwindTables() throws {
    for section in [".eh_frame", ".eh_frame_hdr", ".tirlsda"] {
      var input = StaticLink(architecture: .x64)
      input.extraSection = (section, 2)
      input.extraSectionAddress = input.readOnlyAt + UInt64(input.readOnlyBytes)
      #expect(throws: KernelLinkError.foreignSection(section)) { try link(input) }
    }

    var pairInput = StaticLink(architecture: .x64)
    let measuring = linkTestUnwindPair(frameAddress: 0, executableStart: 0)
    let headerAt = pairInput.readOnlyAt + UInt64(pairInput.readOnlyBytes)
    let frameAt = headerAt + UInt64(measuring.header.count)
    let pair = linkTestUnwindPair(
      frameAddress: frameAt, executableStart: pairInput.codeAt + 16)
    pairInput.additionalAllocatedSections = [
      .init(name: ".eh_frame_hdr", type: 1, flags: 2, address: headerAt, content: pair.header),
      .init(
        name: ".eh_frame", type: 1, flags: 2,
        address: headerAt + UInt64(pair.header.count), content: pair.frame),
    ]
    var system = metadata(.x64)
    system.role = .systemExecutable
    _ = try linkKernelImage(pairInput.bytes(), architecture: .x64, metadata: system)

    var lsdaInput = StaticLink(architecture: .x64)
    lsdaInput.extraSection = (".tirlsda", 2)
    lsdaInput.extraSectionAddress = lsdaInput.readOnlyAt + UInt64(lsdaInput.readOnlyBytes)
    _ = try linkKernelImage(lsdaInput.bytes(), architecture: .x64, metadata: system)
  }

  /// Conversion cannot carry a binary-search index that leaves one validated
  /// frame record unreachable. Duplicating the first row's valid FDE target
  /// keeps every row decodable and every target exact, but covers only one of
  /// two frame records; the producer must refuse it before signature evidence
  /// can make that partial index immutable.
  @Test func conversionRejectsAnIncompleteUnwindIndex() throws {
    var input = StaticLink(architecture: .x64)
    let measuring = linkTestUnwindPair(fdeCount: 2, frameAddress: 0, executableStart: 0)
    let headerAt = input.readOnlyAt + UInt64(input.readOnlyBytes)
    let frameAt = headerAt + UInt64(measuring.header.count)
    var pair = linkTestUnwindPair(
      fdeCount: 2, frameAddress: frameAt, executableStart: input.codeAt + 16)
    input.additionalAllocatedSections = [
      .init(name: ".eh_frame_hdr", type: 1, flags: 2, address: headerAt, content: pair.header),
      .init(name: ".eh_frame", type: 1, flags: 2, address: frameAt, content: pair.frame),
    ]
    var system = metadata(.x64)
    system.role = .systemExecutable
    #expect(throws: Never.self) {
      _ = try linkKernelImage(input.bytes(), architecture: .x64, metadata: system)
    }

    for byte in 0..<4 { pair.header[28 + byte] = pair.header[20 + byte] }
    input.additionalAllocatedSections[0].content = pair.header
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try linkKernelImage(input.bytes(), architecture: .x64, metadata: system)
    }
  }

  /// Conversion is the first registration-side consumer of `.tirtrap`: a
  /// valid table links and verifies, while a malformed target cannot leave
  /// the producer merely because the bytes are read-only image content.
  @Test func conversionValidatesTheTrapTableItCarries() throws {
    func put32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    func put16(_ value: UInt16, into bytes: inout [UInt8], at: Int) {
      bytes[at] = UInt8(value & 0xff)
      bytes[at + 1] = UInt8(value >> 8)
    }
    var input = StaticLink(architecture: .x64)
    var code = [UInt8](repeating: 0, count: 256)
    code[16] = 0x0f
    code[17] = 0xb9
    code[18] = 0x80
    put32(7, into: &code, at: 19)
    input.code = code
    var table = [UInt8](repeating: 0, count: 12)
    put32(1, into: &table, at: 0)
    put32(UInt32(input.page + 16), into: &table, at: 4)
    put16(7, into: &table, at: 8)
    input.extraSection = (".tirtrap", 2)
    input.extraSectionAddress = input.readOnlyAt + UInt64(input.readOnlyBytes)
    input.extraSectionContent = table
    var system = metadata(.x64)
    system.role = .systemExecutable
    let image = try linkKernelImage(input.bytes(), architecture: .x64, metadata: system)
    let verification = try verifyImageArtifact(
      image.bytes, architecture: .x64, role: .systemExecutable)
    #expect(verification.trapEntryCount == 1)

    table[10] = 1
    input.extraSectionContent = table
    #expect(throws: KernelLinkError.rejectedByLoader) {
      _ = try linkKernelImage(input.bytes(), architecture: .x64, metadata: system)
    }
  }

  /// TVISA's unwind inventory includes the language-specific data area beside
  /// the frame sections. Conversion keeps it as authenticated read-only image
  /// content at its exact RVA for roles whose runtimes unwind.
  @Test func systemImagesKeepTheLSDAInReadOnlyImageContent() throws {
    var input = StaticLink(architecture: .x64)
    let bytes: [UInt8] = [0x1b, 0xff, 0x03, 0x42, 0x99]
    input.extraSection = (".tirlsda", 2)
    input.extraSectionType = 1
    input.extraSectionContent = bytes
    input.extraSectionAddress = input.readOnlyAt + UInt64(input.readOnlyBytes)
    var system = metadata(.x64)
    system.role = .systemExecutable
    let image = try linkKernelImage(input.bytes(), architecture: .x64, metadata: system)
    let header = try #require(sectionHeader(image.bytes, named: ".tirlsda"))
    let lsdaAddress = try #require(input.extraSectionAddress)
    #expect(header.type == 1 && header.flags == 2)
    #expect(header.address == lsdaAddress)
    #expect(header.offset == header.address && header.size == UInt64(bytes.count))
    #expect(Array(image.bytes[Int(header.offset)..<Int(header.offset + header.size)]) == bytes)
    #expect(throws: Never.self) {
      try verifyImageArtifact(image.bytes, architecture: .x64, role: .systemExecutable)
    }
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(image.bytes, architecture: .x64, role: .kernel)
    }

    for flags in [UInt64(3), 6] {
      var writableOrExecutable = input
      writableOrExecutable.extraSection = (".tirlsda", flags)
      #expect(throws: KernelLinkError.foreignSection(".tirlsda")) {
        var system = metadata(.x64)
        system.role = .systemExecutable
        _ = try linkKernelImage(
          writableOrExecutable.bytes(), architecture: .x64, metadata: system)
      }
    }
    var wrongType = input
    wrongType.extraSectionType = 3
    #expect(throws: KernelLinkError.foreignSection(".tirlsda")) {
      var system = metadata(.x64)
      system.role = .systemExecutable
      _ = try linkKernelImage(wrongType.bytes(), architecture: .x64, metadata: system)
    }
  }

  /// §13.14: with landing pads required, a code pointer in relocated data is
  /// admitted only where an indirect branch may land.
  @Test(arguments: architectures)
  func codePointersMustNameLandingPads(_ architecture: KernelImageArchitecture) throws {
    func le(_ word: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    let pads: [UInt32]
    let plain: UInt32
    switch architecture {
    case .x64:
      pads = [0xfa1e_0ff3]
      plain = 0x9090_9090
    case .aarch64:
      pads = [0xd503_245f, 0xd503_249f, 0xd503_24df, 0xd503_233f]
      plain = 0xd503_201f
    case .rv64:
      pads = [0x0000_0017, 0x0012_3017]
      // auipc ra: the same opcode with a real destination is no landing pad.
      plain = 0x0000_0097
    }
    // Sixteen-byte functions: a pad or a plain instruction first.
    var input = StaticLink(architecture: architecture)
    var code: [UInt8] = []
    for pad in pads { code += le(pad) + le(plain) + le(plain) + le(plain) }
    let plainAt = input.codeAt + UInt64(code.count)
    code += le(plain) + le(plain) + le(plain) + le(plain)
    input.code = code
    var good: [StaticLink.Relocation] = pads.indices.map {
      .init(
        offset: input.relocatedAt + UInt64($0 * 8), type: input.relativeType,
        addend: input.codeAt + UInt64($0 * 16))
    }
    // Pointers to data are not branch targets.
    good.append(
      .init(offset: input.dataAt, type: input.relativeType, addend: input.readOnlyAt + 8))
    input.relocations = good
    let meta = metadata(architecture)
    _ = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: meta, requireLandingPads: true)

    for target in [plainAt, input.codeAt + 4, input.codeAt + 2, input.codeAt + UInt64(code.count) - 2] {
      let slot = input.dataAt + 8
      input.relocations = good + [.init(offset: slot, type: input.relativeType, addend: target)]
      #expect(throws: KernelLinkError.missingLandingPad(target: target, slot: slot)) {
        try linkKernelImage(
          input.bytes(), architecture: architecture, metadata: meta, requireLandingPads: true)
      }
      // An address declared never branched to is excused, and only it.
      _ = try linkKernelImage(
        input.bytes(), architecture: architecture, metadata: meta, requireLandingPads: true,
        nonBranchTargets: [target])
      #expect(throws: KernelLinkError.missingLandingPad(target: target, slot: slot)) {
        try linkKernelImage(
          input.bytes(), architecture: architecture, metadata: meta, requireLandingPads: true,
          nonBranchTargets: [target + 16])
      }
      // The same link is a valid image when the proof is not asked for.
      _ = try linkKernelImage(input.bytes(), architecture: architecture, metadata: meta)
    }
  }

  @Test(arguments: architectures)
  func imageInstallsAtEveryKindOfPosition(_ architecture: KernelImageArchitecture) throws {
    let image = try link(StaticLink(architecture: architecture))
    for index in [0, 1, kernelImagePositionCount / 2, kernelImagePositionCount - 1] {
      let base = try #require(kernelImagePosition(architecture, index: index))
      #expect(
        bootInstall(image, architecture: architecture, virtualBase: base, physicalBase: 1 << 30)
          != nil)
    }
  }

  @Test func trainMetadataIsProducerCheckedAgainstLoaderAdmission() throws {
    let input = StaticLink(architecture: .aarch64)
    func links(_ metadata: KernelImageMetadata) -> Bool {
      do {
        _ = try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: metadata)
        return true
      } catch {
        return false
      }
    }

    var invalidCalendar = metadata(.aarch64)
    invalidCalendar.buildTrain = KernelImageVersion(year: 26, month: 13, week: 1)
    #expect(!links(invalidCalendar))

    var wrongKernelTIR = metadata(.aarch64)
    wrongKernelTIR.tirVersion = KernelImageVersion(year: 26, month: 11, week: 2)
    #expect(!links(wrongKernelTIR))

    for role in [ImageRole.systemExecutable, .driver] {
      var beyondWindow = metadata(.aarch64)
      beyondWindow.role = role
      beyondWindow.expiryTrain = KernelImageVersion(year: 99, month: 1, week: 1)
      #expect(!links(beyondWindow))
    }
  }

  /// A boot-set image's `.tirinit` is signed metadata, not memory: the
  /// linker carries its exact canonical bytes outside every PT_LOAD and the
  /// loader reads the same invocation order after the image is prepared for
  /// signing.
  @Test(arguments: architectures)
  func initializerTablesAreCarriedAndReadableAfterSigning(_ architecture: KernelImageArchitecture) throws {
    let tags: [UInt32] = [0x0001_2222, 0x0003_4444]
    var input = StaticLink(architecture: architecture)
    input.code = initializerCode(architecture, tags: tags)
    let records = [
      LinkTestInitializer(
        entry: input.codeAt + 16, tag: tags[0], priority: 3, functionIndex: 9),
      LinkTestInitializer(
        entry: input.codeAt + 32, tag: tags[1], priority: 4, functionIndex: 2),
    ]
    let table = initializerTable(records)
    input.extraSection = (".tirinit", 0)
    input.extraSectionAddress = 0
    input.extraSectionContent = table
    var described = metadata(architecture)
    described.role = .systemExecutable
    let image = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: described)
    #expect(sectionBytes(image.bytes, named: ".tirinit") == table)

    let prepared = try prepareImageSignature(
      image.bytes, architecture: architecture, role: .systemExecutable,
      chain: testChain().chain)
    let plan = prepared.bytes.withUnsafeBytes { raw -> ImageInitializerPlan? in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: architecture.machine, addressLimit: kernelImageByteLimit,
          finalized: false, requiresEntry: true, requiresLoaderRecords: true)
      else { return nil }
      return inspectImageInitializers(
        inspected, file: raw, machine: architecture.machine, context: .loadingThread)
    }
    var running = try #require(plan)
    #expect(running.count == records.count)
    let sealed = running.sealForExecution()
    #expect(sealed)
    for record in records {
      let next = running.next()
      #expect(
        next
          == ImageInitializerRecord(
            imageOffset: record.entry, typeTag: record.tag,
            priority: record.priority, functionIndex: record.functionIndex))
    }
    let end = running.next()
    #expect(end == nil)
  }

  /// The consumer never sorts or repairs an initializer table, so malformed
  /// framing, noncanonical ordering and records that do not name their exact
  /// typed native entries never leave the producer.
  @Test func malformedInitializerTablesNeverLeaveTheLinker() throws {
    let tags: [UInt32] = [0x0001_2222, 0x0003_4444]
    let probe = StaticLink(architecture: .x64)
    let entries = [probe.codeAt + 16, probe.codeAt + 32]
    let ordered = [
      LinkTestInitializer(entry: entries[0], tag: tags[0], priority: 3, functionIndex: 9),
      LinkTestInitializer(entry: entries[1], tag: tags[1], priority: 4, functionIndex: 2),
    ]
    let valid = initializerTable(ordered)
    var badMagic = valid
    badMagic[0] = 0
    var badReserved = valid
    badReserved[14] = 1
    var badCount = valid
    put32(0, into: &badCount, at: 8)
    let unordered = initializerTable([
      LinkTestInitializer(entry: entries[1], tag: tags[1], priority: 4, functionIndex: 2),
      LinkTestInitializer(entry: entries[0], tag: tags[0], priority: 3, functionIndex: 9),
    ])
    let duplicated = initializerTable([
      ordered[0],
      LinkTestInitializer(entry: entries[1], tag: tags[1], priority: 3, functionIndex: 9),
    ])
    let zeroTag = initializerTable([
      LinkTestInitializer(entry: entries[0], tag: 0, priority: 3, functionIndex: 9)
    ])
    let unaligned = initializerTable([
      LinkTestInitializer(entry: entries[0] + 1, tag: tags[0], priority: 3, functionIndex: 9)
    ])
    var inputs = [badMagic, badReserved, badCount, unordered, duplicated, zeroTag, unaligned, Array(valid.dropLast())]
      .map { inputWithInitializers(.x64, table: $0, tags: tags) }
    // A structurally canonical table is still not evidence when the code's
    // typed entries do not carry the tags it names.
    inputs.append(inputWithInitializers(.x64, table: valid, tags: [0x0005_6666, tags[1]]))
    // `.tirinit` is signed metadata, not an allocated input section.
    var allocated = inputWithInitializers(.x64, table: valid, tags: tags)
    allocated.extraSection = (".tirinit", 2)
    inputs.append(allocated)

    for input in inputs {
      var described = metadata(.x64)
      described.role = .systemExecutable
      #expect(throws: KernelLinkError.self) {
        try linkKernelImage(input.bytes(), architecture: .x64, metadata: described)
      }
    }
  }

  /// Note 3 is the image's own entitlement grant: the exact canonical bytes
  /// the producer was given are what the consumer's inspection reads back,
  /// for every architecture.
  @Test(arguments: architectures)
  func entitledImagesCarryTheirExactCanonicalNote3(_ architecture: KernelImageArchitecture) throws {
    let entitlements = Array(#"["com.tarwin.driver.virtio-blk","com.tarwin.test.alpha"]"#.utf8)
    var described = metadata(architecture)
    described.role = .driver
    described.entitlements = entitlements
    let input = StaticLink(architecture: architecture)
    let image = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: described)
    let note = image.bytes.withUnsafeBytes { raw -> [UInt8]? in
      var scratch = BootBlake3Scratch()
      guard
        let inspected = inspectUnsignedELF(
          raw, target: architecture.machine, addressLimit: UInt64.max, finalized: false,
          requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch),
        let range = inspected.notes.entitlements
      else { return nil }
      return Array(raw[range])
    }
    #expect(note == entitlements)
  }

  /// Entitlements change nothing the kernel's own boot path does: an image
  /// carrying note 3 is still placed, relocated and entered exactly as one
  /// without it.
  @Test(arguments: architectures)
  func entitledKernelImagesInstallExactlyAsUnentitledOnes(_ architecture: KernelImageArchitecture) throws {
    var described = metadata(architecture)
    described.entitlements = Array(#"["com.tarwin.test.alpha"]"#.utf8)
    let input = StaticLink(architecture: architecture)
    let image = try linkKernelImage(
      input.bytes(), architecture: architecture, metadata: described)
    let base = try #require(kernelImagePosition(architecture, index: 0x2_5a5a))
    let placed = try #require(
      bootInstall(image, architecture: architecture, virtualBase: base, physicalBase: 0x4000_0000))
    #expect(placed.entry == 0x4000_0000 + image.layout.entry)
    for relocation in input.effectiveRelocations {
      #expect(word(placed.memory, relocation.offset) == base &+ relocation.addend)
    }
  }

  /// An entitlement array that is not the one canonical spelling — unordered,
  /// duplicated, unterminated, whitespace-bearing or merely not an array —
  /// is not a grant any consumer can read exactly, so it never leaves the
  /// linker. The empty array, the kernel's own spelling, links.
  @Test func noncanonicalEntitlementsNeverLeaveTheLinker() throws {
    let input = StaticLink(architecture: .aarch64)
    for spelling in [
      "[\"b\",\"a\"]",
      "[\"a\",\"a\"]",
      "[\"a\",]",
      "[\"a\"",
      "\"a\"",
      "[]x",
      "[\"a\" ,\"b\"]",
      "",
    ] {
      var described = metadata(.aarch64)
      described.entitlements = Array(spelling.utf8)
      #expect(throws: KernelLinkError.self) {
        try linkKernelImage(input.bytes(), architecture: .aarch64, metadata: described)
      }
    }
  }

  @Test func onlyTheKernelRoleBorrowsTheKernelLatticeCeiling() throws {
    var input = StaticLink(architecture: .x64)
    input.zeroFillBytes = kernelImageByteLimit

    #expect(throws: KernelLinkError.layout("image exceeds the kernel limit")) {
      try link(input)
    }

    var system = metadata(.x64)
    system.role = .systemExecutable
    let linked = try linkKernelImage(
      input.bytes(), architecture: .x64, metadata: system)
    #expect(linked.layout.extents.imageEnd > kernelImageByteLimit)
    let verified = try verifyImageArtifact(
      linked.bytes, architecture: .x64, role: .systemExecutable)
    #expect(!verified.signed)
  }

  @Test func linkingScalesLinearlyWithRelocationCount() throws {
    // Benchmark: a kernel-sized relocation load (half a million slots).
    var input = StaticLink(architecture: .x64)
    input.relocatedSlots = 500_000
    let bytes = input.bytes()
    let clock = ContinuousClock()
    var image: LinkedKernelImage?
    let elapsed = try clock.measure {
      image = try linkKernelImage(bytes, architecture: .x64, metadata: metadata(.x64))
    }
    #expect(image?.layout.relativeRelocationCount == 250_016)
    print("linkKernelImage: 250016 relocations, \(bytes.count) input bytes in \(elapsed)")
  }
}
