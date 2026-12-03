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

/// Section 25.2 "Protected data": code-signing state and entitlement records
/// are kept in tables whose every change goes through the gated writer.
final class ProtectedRecordTablesTests: XCTestCase {
  private func links(_ count: Int) -> UnsafeMutableBufferPointer<UInt32> {
    let links = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count)
    addTeardownBlock { links.deallocate() }
    return links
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
    let outside = CodeSigningReference(slot: 2, generation: 1)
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
    guard let free = (0..<4).first(where: { $0 != Int(a.slot) && $0 != Int(b.slot) }) else {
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
    // Slot 0 has named every image it can; slot 1 holds words of no layout.
    pages.words[6] = UInt64.max
    pages.words[CodeSigningRecord.wordCount + 7] = 1
    let only = try reference(name(&table, 1, &writer, pages))
    XCTAssertEqual(only.slot, 2)
    XCTAssertEqual(name(&table, 2, &writer, pages), .full)
    XCTAssertEqual(pages.words[6], UInt64.max)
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
    pages.words[3] |= mask(.hypervisor)
    XCTAssertEqual(table.effective(slot: slot, owner: 5, pages: pages).mask, 0)
    XCTAssertFalse(table.granted(.networkClient, slot: slot, owner: 5, pages: pages))
  }
}
