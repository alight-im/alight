import TarwinSecurity
import XCTest

/// The protected pages of a record table: read directly, written only while
/// the gate holds the alias open over the page of the record being stored.
final class RecordTablePages: ProtectedRecordPages {
  var words: [UInt64]
  var openRecord: Int?
  var gateFails = false
  var masked = 0
  /// Stores made outside an open alias, or outside the record it covers.
  var strayStores = 0
  init(_ count: Int) { words = [UInt64](repeating: 0, count: count) }
  func load(_ index: Int) -> UInt64 { words[index] }
  func maskInterrupts() -> Int {
    masked += 1
    return masked
  }
  func openAlias(forWord index: Int) -> Bool {
    guard !gateFails else { return false }
    openRecord = index
    return true
  }
  func store(_ index: Int, _ value: UInt64) -> Bool {
    guard let first = openRecord, masked > 0, index >= first, index < first + 8 else {
      strayStores += 1
      return false
    }
    words[index] = value
    return true
  }
  func closeAlias() -> Bool {
    openRecord = nil
    return true
  }
  func unmaskInterrupts(_ state: Int) { masked -= 1 }
}

/// Protected table pages whose reads follow a scripted withdrawal and
/// replacement. The gate methods are unused by read-only lookups.
private final class ScriptedRecordTablePages: ProtectedRecordPages {
  var ownerReads = 0
  let firstOwner: UInt64
  let replacementOwner: UInt64
  let replacementMasks: [UInt64]
  let slot: Int

  init(
    slot: Int, firstOwner: UInt64, replacementOwner: UInt64, replacementMasks: [UInt64]
  ) {
    self.slot = slot
    self.firstOwner = firstOwner
    self.replacementOwner = replacementOwner
    self.replacementMasks = replacementMasks
  }

  func load(_ index: Int) -> UInt64 {
    let first = slot * EntitlementRecord.wordCount
    let word = index - first
    if index == first { ownerReads += 1 }
    guard word >= 0, word < EntitlementRecord.wordCount else { return 0 }
    if ownerReads == 1 {
      return word == 0 ? firstOwner : replacementMasks[word - 1]
    }
    return word == 0 ? replacementOwner : replacementMasks[word - 1]
  }

  func maskInterrupts() -> Int { 0 }
  func openAlias(forWord index: Int) -> Bool { false }
  func store(_ index: Int, _ value: UInt64) -> Bool { false }
  func closeAlias() -> Bool { false }
  func unmaskInterrupts(_ state: Int) {}
}

/// Protected resource-directory reads scripted across a withdrawal and a
/// different object's record. Read-only lookups never use the gate methods.
private final class ScriptedResourceDirectoryPages: ProtectedRecordPages {
  var objectReads = 0
  let firstWord: Int
  let firstObject: UInt64
  let replacementObject: UInt64
  let kind: UInt64
  let rights: UInt64

  init(firstWord: Int, firstObject: UInt64, replacementObject: UInt64, kind: UInt64, rights: UInt64) {
    self.firstWord = firstWord
    self.firstObject = firstObject
    self.replacementObject = replacementObject
    self.kind = kind
    self.rights = rights
  }

  func load(_ index: Int) -> UInt64 {
    if index == firstWord { objectReads += 1 }
    switch index - firstWord {
    case 0: return objectReads == 1 ? firstObject : replacementObject
    case 1: return kind
    case 2: return rights
    case 3: return 0
    default: return 0
    }
  }

  func maskInterrupts() -> Int { 0 }
  func openAlias(forWord index: Int) -> Bool { false }
  func store(_ index: Int, _ value: UInt64) -> Bool { false }
  func closeAlias() -> Bool { false }
  func unmaskInterrupts(_ state: Int) {}
}

/// Section 25.2 "Protected data": code-signing state and entitlement records
/// are kept in tables whose every change goes through the gated writer.
final class ProtectedRecordTablesTests: XCTestCase {
  // The teardown closure runs once on the test thread after the table is
  // done with the storage, so sending the box to it cannot race.
  private struct LinkBox: @unchecked Sendable {
    let links: UnsafeMutableBufferPointer<UInt32>
  }

  private func links(_ count: Int) -> UnsafeMutableBufferPointer<UInt32> {
    let box = LinkBox(links: .allocate(capacity: count + 1))
    addTeardownBlock { box.links.deallocate() }
    return box.links
  }

  private func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

  private func name(
    _ table: inout ProtectedCodeSigningTable, _ n: UInt64, _ writer: inout GatedWriter,
    _ pages: RecordTablePages
  ) -> CodeSigningNaming {
    table.name(
      source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26,
      writer: &writer, pages: pages)
  }

  private func reference(_ naming: CodeSigningNaming) throws -> CodeSigningReference {
    guard case .named(let reference) = naming else {
      XCTFail("\(naming)")
      throw CancellationError()
    }
    return reference
  }

  // MARK: Code-signing table

  func testEachImageInstanceHasItsOwnStateFromNamingToUnload() throws {
    guard var table = ProtectedCodeSigningTable(links: links(3)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let a = try reference(name(&table, 1, &writer, pages))
    let b = try reference(name(&table, 2, &writer, pages))
    XCTAssertNotEqual(a.slot, b.slot)
    XCTAssertEqual(table.liveCount, 2)

    // Named is not executable; marking one image does not mark the other.
    XCTAssertFalse(table.permitsExecution(a, identity: identity(1), pages: pages))
    XCTAssertEqual(table.markExecutable(a, writer: &writer, pages: pages), .written)
    XCTAssertTrue(table.permitsExecution(a, identity: identity(1), pages: pages))
    XCTAssertFalse(table.permitsExecution(b, identity: identity(2), pages: pages))
    // A reference admits only the image it was made for.
    XCTAssertFalse(table.permitsExecution(a, identity: identity(2), pages: pages))

    XCTAssertEqual(table.invalidate(a, writer: &writer, pages: pages), .written)
    XCTAssertFalse(table.permitsExecution(a, identity: identity(1), pages: pages))
    XCTAssertEqual(table.markExecutable(a, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(table.record(a, pages: pages)?.state, .invalid)

    XCTAssertEqual(table.unload(a, writer: &writer, pages: pages), .written)
    XCTAssertNil(table.record(a, pages: pages))
    XCTAssertEqual(table.unload(a, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(table.liveCount, 1)
    XCTAssertEqual(pages.strayStores, 0)
    XCTAssertEqual(pages.masked, 0)
    XCTAssertNil(pages.openRecord)
  }

  func testAReusedSlotIsAnotherInstance() throws {
    guard var table = ProtectedCodeSigningTable(links: links(1)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let first = try reference(name(&table, 1, &writer, pages))
    XCTAssertEqual(table.markExecutable(first, writer: &writer, pages: pages), .written)
    XCTAssertEqual(name(&table, 2, &writer, pages), .full)
    XCTAssertEqual(table.unload(first, writer: &writer, pages: pages), .written)

    // The same image loaded again in the same slot.
    let second = try reference(name(&table, 1, &writer, pages))
    XCTAssertEqual(second.slot, first.slot)
    XCTAssertNotEqual(second, first)
    XCTAssertEqual(table.markExecutable(second, writer: &writer, pages: pages), .written)
    XCTAssertTrue(table.permitsExecution(second, identity: identity(1), pages: pages))
    // The old mapping's reference neither runs nor changes the new instance.
    XCTAssertFalse(table.permitsExecution(first, identity: identity(1), pages: pages))
    XCTAssertEqual(table.invalidate(first, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(table.unload(first, writer: &writer, pages: pages), .invalid)
    XCTAssertTrue(table.permitsExecution(second, identity: identity(1), pages: pages))
  }

  /// Backing slot zero stays empty as the sacrificial masked-index target;
  /// the first image instance is always in a later backing slot.
  func testCodeSigningSlotZeroIsReservedForSpeculationMasking() throws {
    guard var table = ProtectedCodeSigningTable(links: links(1)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let first = try reference(name(&table, 1, &writer, pages))
    XCTAssertNotEqual(first.slot, 0)
    XCTAssertEqual(table.markExecutable(first, writer: &writer, pages: pages), .written)
    XCTAssertEqual(table.unload(first, writer: &writer, pages: pages), .written)
    let second = try reference(name(&table, 2, &writer, pages))
    XCTAssertEqual(second.slot, first.slot)
    for word in 0..<CodeSigningRecord.wordCount { XCTAssertEqual(pages.words[word], 0) }
    XCTAssertEqual(table.capacity, 1)
  }

  func testNamingRefusesWhatIsNotAnImageAndAFailingGateNamesNothing() throws {
    guard var table = ProtectedCodeSigningTable(links: links(2)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    XCTAssertEqual(
      table.name(
        source: .verifiedImage, identity: CodeSigningIdentity(0, 0, 0, 0),
        canonicalByteCount: 0x4000, train: 26, writer: &writer, pages: pages), .invalidImage)
    XCTAssertEqual(
      table.name(
        source: .verifiedImage, identity: identity(1), canonicalByteCount: 0, train: 26,
        writer: &writer, pages: pages), .invalidImage)
    pages.gateFails = true
    XCTAssertEqual(name(&table, 1, &writer, pages), .refused(.aliasOpenFailed))
    XCTAssertEqual(table.liveCount, 0)
    XCTAssertEqual(pages.words, [UInt64](repeating: 0, count: pages.words.count))
    // The slot was not lost to the failed attempt.
    pages.gateFails = false
    _ = try reference(name(&table, 1, &writer, pages))
    _ = try reference(name(&table, 2, &writer, pages))
    XCTAssertEqual(name(&table, 3, &writer, pages), .full)
    // A reference outside the table names nothing.
    let outside = CodeSigningReference(slot: 3, generation: 1)
    XCTAssertNil(table.record(outside, pages: pages))
    XCTAssertEqual(table.markExecutable(outside, writer: &writer, pages: pages), .invalid)
  }

  func testACorruptedFreeChainNeverReplacesALiveImage() throws {
    let chain = links(4)
    guard var table = ProtectedCodeSigningTable(links: chain) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let a = try reference(name(&table, 1, &writer, pages))
    XCTAssertEqual(table.markExecutable(a, writer: &writer, pages: pages), .written)
    let b = try reference(name(&table, 2, &writer, pages))
    // A kernel write primitive (the chain is ordinary memory) points the
    // next free slot's link back at a live image, whose own link leads to
    // the other live image and from there beyond the table.
    guard let free = (1..<5).first(where: { $0 != Int(a.slot) && $0 != Int(b.slot) }) else {
      return XCTFail("no free slot")
    }
    chain[free] = a.slot + 1
    chain[Int(a.slot)] = b.slot + 1
    chain[Int(b.slot)] = 0xffff_fff0
    let c = try reference(name(&table, 3, &writer, pages))
    XCTAssertEqual(Int(c.slot), free)
    // The chain now leads through both live images: naming skips them and
    // then finds nothing, rather than replacing either or reading past the
    // table.
    XCTAssertEqual(name(&table, 4, &writer, pages), .full)
    XCTAssertEqual(table.record(b, pages: pages)?.identity, identity(2))
    XCTAssertTrue(table.permitsExecution(a, identity: identity(1), pages: pages))
    XCTAssertEqual(table.record(a, pages: pages)?.identity, identity(1))
    XCTAssertEqual(table.record(c, pages: pages)?.identity, identity(3))
    XCTAssertEqual(pages.strayStores, 0)
  }

  func testAnExhaustedOrUndecodableSlotIsNeverNamedAgain() throws {
    guard var table = ProtectedCodeSigningTable(links: links(3)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    // Backing slot zero is reserved. Backing slot 1 has named every image it
    // can; backing slot 2 holds words of no layout, leaving only backing slot 3.
    pages.words[CodeSigningRecord.wordCount + 6] = UInt64.max
    pages.words[2 * CodeSigningRecord.wordCount + 7] = 1
    let only = try reference(name(&table, 1, &writer, pages))
    XCTAssertEqual(only.slot, 3)
    XCTAssertEqual(name(&table, 2, &writer, pages), .full)
    XCTAssertEqual(pages.words[CodeSigningRecord.wordCount + 6], UInt64.max)
    XCTAssertFalse(
      table.permitsExecution(
        CodeSigningReference(slot: 1, generation: 0), identity: identity(1), pages: pages))
  }

  // MARK: Entitlement table

  private func slot(_ installation: EntitlementInstallation) throws -> UInt32 {
    guard case .installed(let slot) = installation else {
      XCTFail("\(installation)")
      throw CancellationError()
    }
    return slot
  }

  private func mask(_ entitlements: KernelEntitlement...) -> UInt64 {
    entitlements.reduce(0) { $0 | UInt64(1) << $1.rawValue }
  }

  func testAProcessHoldsItsSignedEntitlementsWithinItsJobCeiling() throws {
    guard var table = ProtectedEntitlementTable(links: links(2)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let signed = KernelEntitlements(mask: mask(.networkClient, .hypervisor, .realtimeScheduling))
    let ceiling = mask(.networkClient, .realtimeScheduling, .driver)
    let slot = try slot(
      table.install(owner: 71, signed: signed, jobCeiling: ceiling, writer: &writer, pages: pages))

    XCTAssertTrue(table.granted(.networkClient, slot: slot, owner: 71, pages: pages))
    XCTAssertTrue(table.granted(.realtimeScheduling, slot: slot, owner: 71, pages: pages))
    // Signed but above the ceiling; allowed by the ceiling but not signed.
    XCTAssertFalse(table.granted(.hypervisor, slot: slot, owner: 71, pages: pages))
    XCTAssertFalse(table.granted(.driver, slot: slot, owner: 71, pages: pages))
    // Another process, or another slot, reads nothing from this record.
    XCTAssertEqual(table.effective(slot: slot, owner: 72, pages: pages).mask, 0)
    XCTAssertEqual(table.effective(slot: slot ^ 1, owner: 71, pages: pages).mask, 0)
    XCTAssertEqual(table.effective(slot: 9, owner: 71, pages: pages).mask, 0)
    XCTAssertEqual(
      table.install(owner: 0, signed: signed, jobCeiling: ~0, writer: &writer, pages: pages),
      .invalidOwner)
  }

  func testEntitlementsOnlyNarrowAfterProcessStart() throws {
    guard var table = ProtectedEntitlementTable(links: links(1)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let signed = KernelEntitlements(mask: mask(.networkClient, .networkServer, .hypervisor))
    let slot = try slot(
      table.install(
        owner: 5, signed: signed, jobCeiling: mask(.networkClient, .networkServer),
        writer: &writer, pages: pages))

    // The job loses the server grant.
    XCTAssertEqual(
      table.narrow(
        slot: slot, owner: 5, jobCeiling: mask(.networkClient, .hypervisor), writer: &writer,
        pages: pages), .written)
    XCTAssertTrue(table.granted(.networkClient, slot: slot, owner: 5, pages: pages))
    XCTAssertFalse(table.granted(.networkServer, slot: slot, owner: 5, pages: pages))
    // A wider ceiling afterwards gives nothing back, and the hypervisor bit
    // the first ceiling excluded does not appear.
    XCTAssertEqual(
      table.narrow(slot: slot, owner: 5, jobCeiling: ~0, writer: &writer, pages: pages), .written)
    XCTAssertEqual(table.effective(slot: slot, owner: 5, pages: pages).mask, mask(.networkClient))
    // Only the owner narrows its record.
    XCTAssertEqual(
      table.narrow(slot: slot, owner: 6, jobCeiling: 0, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(table.effective(slot: slot, owner: 5, pages: pages).mask, mask(.networkClient))

    // A gate that cannot open leaves the record as it was.
    pages.gateFails = true
    XCTAssertEqual(
      table.narrow(slot: slot, owner: 5, jobCeiling: 0, writer: &writer, pages: pages),
      .aliasOpenFailed)
    XCTAssertTrue(table.granted(.networkClient, slot: slot, owner: 5, pages: pages))
    XCTAssertEqual(pages.strayStores, 0)
  }

  func testAnExitedProcessLeavesNothingForTheNextOwnerOfItsSlot() throws {
    guard var table = ProtectedEntitlementTable(links: links(1)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let all = KernelEntitlements(mask: mask(.networkClient, .hypervisor))
    let first = try slot(
      table.install(owner: 5, signed: all, jobCeiling: ~0, writer: &writer, pages: pages))
    XCTAssertEqual(
      table.install(owner: 6, signed: all, jobCeiling: ~0, writer: &writer, pages: pages), .full)
    XCTAssertEqual(table.remove(slot: first, owner: 6, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(table.remove(slot: first, owner: 5, writer: &writer, pages: pages), .written)
    XCTAssertEqual(table.liveCount, 0)

    let second = try slot(
      table.install(
        owner: 6, signed: KernelEntitlements(mask: 0), jobCeiling: ~0, writer: &writer,
        pages: pages))
    XCTAssertEqual(second, first)
    XCTAssertEqual(table.effective(slot: second, owner: 6, pages: pages).mask, 0)
    XCTAssertEqual(table.effective(slot: first, owner: 5, pages: pages).mask, 0)
    XCTAssertEqual(table.remove(slot: first, owner: 5, writer: &writer, pages: pages), .invalid)
  }

  func testATamperedRecordGrantsNothing() throws {
    guard var table = ProtectedEntitlementTable(links: links(1)) else { return XCTFail("no table") }
    let pages = RecordTablePages(table.wordCount)
    var writer = GatedWriter()
    let slot = try slot(
      table.install(
        owner: 5, signed: KernelEntitlements(mask: mask(.networkClient)), jobCeiling: ~0,
        writer: &writer, pages: pages))
    // An effective mask outside what was signed (a write that did not go
    // through the gate): the record no longer decodes and answers nothing.
    pages.words[Int(slot) * EntitlementRecord.wordCount + 3] |= mask(.hypervisor)
    XCTAssertEqual(table.effective(slot: slot, owner: 5, pages: pages).mask, 0)
    XCTAssertFalse(table.granted(.networkClient, slot: slot, owner: 5, pages: pages))
  }

  func testEntitlementReadRejectsOwnerMixedWithReplacementMasks() throws {
    guard let table = ProtectedEntitlementTable(links: links(3)) else {
      return XCTFail("no table")
    }
    // The first pass accepts owner 7 before withdrawal but copies the masks
    // owner 8 publishes after replacement. That hybrid is valid record
    // format yet never existed as one incarnation; validation rereads the
    // slot and the stable replacement means the dead owner has no mask.
    let pages = ScriptedRecordTablePages(
      slot: 1, firstOwner: 7, replacementOwner: 8, replacementMasks: [7, 7, 7])
    XCTAssertEqual(table.effective(slot: 1, owner: 7, pages: pages).mask, 0)
    XCTAssertGreaterThanOrEqual(pages.ownerReads, 3)
  }

  // MARK: Resource directory

  /// One protected page: any word of it may be stored while its alias is
  /// open and interrupts are masked.
  private final class DirectoryPage: ProtectedRecordPages {
    var words: [UInt64]
    var open = false
    var gateFails = false
    var masked = 0
    var strayStores = 0
    init(_ count: Int) { words = [UInt64](repeating: 0, count: count) }
    func load(_ index: Int) -> UInt64 { words[index] }
    func maskInterrupts() -> Int {
      masked += 1
      return masked
    }
    func openAlias(forWord index: Int) -> Bool {
      guard !gateFails else { return false }
      open = true
      return true
    }
    func store(_ index: Int, _ value: UInt64) -> Bool {
      guard open, masked > 0 else {
        strayStores += 1
        return false
      }
      words[index] = value
      return true
    }
    func closeAlias() -> Bool {
      open = false
      return true
    }
    func unmaskInterrupts(_ state: Int) { masked -= 1 }
  }

  private func directory(kinds: UInt32 = 4) throws -> (ProtectedResourceDirectory, DirectoryPage) {
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: Int(kinds), kindCount: kinds, maximumRights: 0b111))
    let directory = try XCTUnwrap(ProtectedResourceDirectory(layout: layout, pageWordCount: 512))
    return (directory, DirectoryPage(directory.wordCount))
  }

  /// Section 9.4: resources are created by the kernel at boot, one per kind,
  /// and none afterwards.
  func testResourceReadRejectsObjectMixedWithReplacementRecord() throws {
    let layout = try XCTUnwrap(ResourceRightsDirectoryLayout(
      slotCount: 2, kindCount: 1, maximumRights: 7))
    let directory = try XCTUnwrap(ProtectedResourceDirectory(
      layout: layout, pageWordCount: 512))
    let first = try XCTUnwrap(layout.firstWord(ofSlot: 0))
    // Object 11 is read before its withdrawal, while kind and rights come
    // from object 22's later record. Because both records use the same kind
    // and ceiling, that hybrid spells exactly the old record unless the
    // validation reread proves one incarnation.
    let pages = ScriptedResourceDirectoryPages(
      firstWord: first, firstObject: 11, replacementObject: 22, kind: 0, rights: 7)
    XCTAssertEqual(directory.rights(kind: 0, object: 11, pages: pages), 0)
    XCTAssertGreaterThanOrEqual(pages.objectReads, 3)
  }

  func testResourcesAreMadeOnlyAtBootAndOnePerKind() throws {
    let (directory, page) = try directory()
    var writer = GatedWriter()
    XCTAssertFalse(directory.isSealed(pages: page))
    XCTAssertEqual(
      directory.create(kind: 0, object: 100, rights: 0b011, writer: &writer, pages: page), .written)
    XCTAssertEqual(
      directory.create(kind: 1, object: 101, rights: 0b001, writer: &writer, pages: page), .written)
    // A second resource of a kind, one object under two kinds, a kind the
    // train does not define, rights beyond the maximum, no object.
    XCTAssertEqual(
      directory.create(kind: 0, object: 102, rights: 0b001, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(
      directory.create(kind: 2, object: 100, rights: 0b001, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(
      directory.create(kind: 4, object: 103, rights: 0b001, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(
      directory.create(kind: 2, object: 103, rights: 0b1111, writer: &writer, pages: page),
      .invalid)
    XCTAssertEqual(
      directory.create(kind: 2, object: 0, rights: 0b001, writer: &writer, pages: page), .invalid)

    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)
    XCTAssertTrue(directory.isSealed(pages: page))
    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .invalid)
    XCTAssertEqual(
      directory.create(kind: 2, object: 103, rights: 0b001, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(directory.rights(kind: 2, object: 103, pages: page), 0)
    XCTAssertEqual(directory.rights(kind: 0, object: 100, pages: page), 0b011)
    XCTAssertEqual(directory.rights(kind: 1, object: 101, pages: page), 0b001)
    XCTAssertEqual(page.strayStores, 0)
    XCTAssertEqual(page.masked, 0)
    XCTAssertFalse(page.open)
  }

  /// Boot-time resource creation reports why it did not happen: a policy
  /// refusal is never confused with a gate that could not store, and the
  /// object lookup a resource consumer uses fails closed on corrupt words.
  func testDetailedResourceCreationDistinguishesPolicyFromGateFailure() throws {
    let (directory, page) = try directory()
    var writer = GatedWriter()
    XCTAssertEqual(directory.object(kind: 0, pages: page), 0)
    XCTAssertEqual(
      directory.createDetailed(kind: 0, object: 100, rights: 0b001, writer: &writer, pages: page),
      .created)
    XCTAssertEqual(directory.object(kind: 0, pages: page), 100)
    XCTAssertEqual(
      directory.createDetailed(kind: 0, object: 102, rights: 0b001, writer: &writer, pages: page),
      .duplicate)
    XCTAssertEqual(
      directory.createDetailed(kind: 1, object: 100, rights: 0b001, writer: &writer, pages: page),
      .duplicate)
    XCTAssertEqual(
      directory.createDetailed(kind: 4, object: 103, rights: 0b001, writer: &writer, pages: page),
      .invalidInput)
    XCTAssertEqual(
      directory.createDetailed(kind: 1, object: 0, rights: 0b001, writer: &writer, pages: page),
      .invalidInput)
    XCTAssertEqual(
      directory.createDetailed(kind: 1, object: 103, rights: 0b1000, writer: &writer, pages: page),
      .invalidInput)

    page.gateFails = true
    XCTAssertEqual(
      directory.createDetailed(kind: 1, object: 103, rights: 0b001, writer: &writer, pages: page),
      .storeFailed(.aliasOpenFailed))
    XCTAssertEqual(directory.object(kind: 1, pages: page), 0)
    page.gateFails = false

    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)
    XCTAssertEqual(
      directory.createDetailed(kind: 1, object: 103, rights: 0b001, writer: &writer, pages: page),
      .sealed)

    // Corruption in any slot, even one this creation would not use, hides a
    // possible duplicate; corruption in a resource's own slot hides its
    // object. Both fail closed.
    let (damagedDirectory, damagedPage) = try self.directory()
    let unusedFirst = try XCTUnwrap(damagedDirectory.layout.firstWord(ofSlot: 3))
    damagedPage.words[unusedFirst + 3] = 1
    XCTAssertEqual(
      damagedDirectory.createDetailed(
        kind: 1, object: 103, rights: 0b001, writer: &writer, pages: damagedPage),
      .corruptDirectory)
    XCTAssertEqual(
      damagedDirectory.create(kind: 1, object: 103, rights: 0b001, writer: &writer, pages: damagedPage),
      .invalid)

    let first = try XCTUnwrap(directory.layout.firstWord(ofSlot: 0))
    page.words[first + 3] = 1
    XCTAssertEqual(directory.object(kind: 0, pages: page), 0)
  }

  /// A handle authorizes what it carries only when the directory grants all
  /// of it to exactly that object under that kind.
  func testAHandleAuthorizesOnlyWhatTheDirectoryGrantsItsObject() throws {
    let (directory, page) = try directory()
    var writer = GatedWriter()
    XCTAssertEqual(
      directory.create(kind: 0, object: 100, rights: 0b011, writer: &writer, pages: page), .written)
    XCTAssertEqual(
      directory.create(kind: 1, object: 101, rights: 0b001, writer: &writer, pages: page), .written)
    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)

    func permits(_ kind: UInt32, _ object: UInt64, _ carried: UInt64, _ required: UInt64) -> Bool {
      directory.permits(
        kind: kind, object: object, handleRights: carried, required: required, pages: page)
    }
    XCTAssertTrue(permits(0, 100, 0b011, 0b010))
    XCTAssertTrue(permits(0, 100, 0b001, 0b001))
    // The handle does not carry the right.
    XCTAssertFalse(permits(0, 100, 0b001, 0b010))
    // A forged handle carries more than the directory grants.
    XCTAssertFalse(permits(0, 100, 0b111, 0b001))
    XCTAssertFalse(permits(1, 101, 0b011, 0b010))
    // A handle to another object, or the right object under another kind.
    XCTAssertFalse(permits(0, 101, 0b001, 0b001))
    XCTAssertFalse(permits(1, 100, 0b001, 0b001))
    XCTAssertFalse(permits(0, 999, 0b001, 0b001))
    XCTAssertFalse(permits(0, 0, 0, 0))
    XCTAssertFalse(permits(2, 0, 0, 0))
    XCTAssertFalse(permits(9, 100, 0b001, 0b001))
  }

  func testResourceRightsOnlyNarrowAndADestroyedResourceAuthorizesNothing() throws {
    let (directory, page) = try directory()
    var writer = GatedWriter()
    XCTAssertEqual(
      directory.create(kind: 0, object: 100, rights: 0b011, writer: &writer, pages: page), .written)
    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)

    // Asking to keep more than is held removes nothing and adds nothing.
    XCTAssertEqual(
      directory.narrow(kind: 0, object: 100, to: 0b111, writer: &writer, pages: page), .written)
    XCTAssertEqual(directory.rights(kind: 0, object: 100, pages: page), 0b011)
    XCTAssertEqual(
      directory.narrow(kind: 0, object: 100, to: 0b101, writer: &writer, pages: page), .written)
    XCTAssertEqual(directory.rights(kind: 0, object: 100, pages: page), 0b001)
    XCTAssertFalse(
      directory.permits(kind: 0, object: 100, handleRights: 0b011, required: 0b010, pages: page))
    XCTAssertEqual(
      directory.narrow(kind: 0, object: 101, to: 0, writer: &writer, pages: page), .invalid)

    // The gate cannot open: the record stands.
    page.gateFails = true
    XCTAssertEqual(
      directory.destroy(kind: 0, object: 100, writer: &writer, pages: page), .aliasOpenFailed)
    XCTAssertEqual(directory.rights(kind: 0, object: 100, pages: page), 0b001)
    page.gateFails = false
    XCTAssertEqual(directory.destroy(kind: 0, object: 101, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(directory.destroy(kind: 0, object: 100, writer: &writer, pages: page), .written)
    XCTAssertFalse(
      directory.permits(kind: 0, object: 100, handleRights: 0b001, required: 0b001, pages: page))
    XCTAssertEqual(directory.destroy(kind: 0, object: 100, writer: &writer, pages: page), .invalid)
    // Sealed: nothing takes the destroyed resource's place.
    XCTAssertEqual(
      directory.create(kind: 0, object: 200, rights: 0b001, writer: &writer, pages: page), .invalid)
    XCTAssertEqual(page.strayStores, 0)
  }

  /// A kernel write primitive that reaches the directory's words directly
  /// produces words no rule accepts: they grant nothing.
  func testTamperedDirectoryWordsGrantNothing() throws {
    let (directory, page) = try directory()
    var writer = GatedWriter()
    XCTAssertEqual(
      directory.create(kind: 1, object: 101, rights: 0b001, writer: &writer, pages: page), .written)
    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)
    let first = try XCTUnwrap(directory.layout.firstWord(ofSlot: 1))
    page.words[first + 3] = 1
    XCTAssertEqual(directory.rights(kind: 1, object: 101, pages: page), 0)
    XCTAssertFalse(
      directory.permits(kind: 1, object: 101, handleRights: 0b001, required: 0b001, pages: page))
    page.words[first + 3] = 0
    // The record of another kind copied into this kind's slot.
    page.words[first + 1] = 2
    XCTAssertFalse(
      directory.permits(kind: 1, object: 101, handleRights: 0b001, required: 0b001, pages: page))
    XCTAssertFalse(
      directory.permits(kind: 2, object: 101, handleRights: 0b001, required: 0b001, pages: page))
  }

  /// The directory is one page and has a slot for every kind, or it is not
  /// made: a store never needs a second alias.
  func testADirectoryThatDoesNotFitOnePageOrLacksASlotIsRefused() throws {
    let fits = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 127, kindCount: 10, maximumRights: 1))
    let over = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 128, kindCount: 10, maximumRights: 1))
    let short = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 4, kindCount: 5, maximumRights: 1))
    XCTAssertNotNil(ProtectedResourceDirectory(layout: fits, pageWordCount: fits.wordCount))
    XCTAssertNil(ProtectedResourceDirectory(layout: over, pageWordCount: fits.wordCount))
    XCTAssertNil(ProtectedResourceDirectory(layout: short, pageWordCount: 512))
  }
}
