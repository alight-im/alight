import TarwinSecurity
import XCTest

/// Section 25.2 "Protected data" and 25.2.1: code-signing state, entitlement
/// records and rights of resources change only through the gated writer,
/// which judges each write from the protected page's own contents.
final class ProtectedRecordsTests: XCTestCase {
  /// A protected page: readable directly, writable only through the alias
  /// the gate opens.
  private final class Page {
    var words: [UInt64]
    var aliasOpen = false
    var events: [String] = []
    var failStoreAfter: Int?
    var stores = 0
    init(_ count: Int) { words = [UInt64](repeating: 0, count: count) }
    func load(_ index: Int) -> UInt64 { words[index] }
    func store(_ index: Int, _ value: UInt64) -> Bool {
      guard aliasOpen else { return false }
      if let limit = failStoreAfter, stores >= limit { return false }
      stores += 1
      events.append("store\(index)")
      words[index] = value
      return true
    }
  }

  private func code(
    _ page: Page, _ writer: inout GatedWriter, _ record: CodeSigningRecord
  ) -> GatedWriteOutcome {
    writer.writeCodeSigningRecord(
      record, load: page.load,
      maskInterrupts: { page.events.append("mask") },
      openAlias: { page.aliasOpen = true; page.events.append("open"); return true },
      store: page.store,
      closeAlias: { page.aliasOpen = false; page.events.append("close"); return true },
      unmaskInterrupts: { page.events.append("unmask") })
  }

  private func entitlement(
    _ page: Page, _ writer: inout GatedWriter, _ record: EntitlementRecord
  ) -> GatedWriteOutcome {
    writer.writeEntitlementRecord(
      record, load: page.load, maskInterrupts: {},
      openAlias: { page.aliasOpen = true; return true }, store: page.store,
      closeAlias: { page.aliasOpen = false; return true }, unmaskInterrupts: {})
  }

  private func resource(
    _ page: Page, _ writer: inout GatedWriter, _ record: ResourceRightsRecord, slot: Int,
    _ layout: ResourceRightsDirectoryLayout
  ) -> GatedWriteOutcome {
    writer.writeResourceRightsRecord(
      record, slot: slot, layout: layout, load: page.load, maskInterrupts: {},
      openAlias: { page.aliasOpen = true; return true }, store: page.store,
      closeAlias: { page.aliasOpen = false; return true }, unmaskInterrupts: {})
  }

  private let imageA = CodeSigningIdentity(1, 2, 3, 4)
  private let imageB = CodeSigningIdentity(5, 6, 7, 8)

  private func loaded(_ page: Page, _ writer: inout GatedWriter) throws -> CodeSigningRecord {
    let record = try XCTUnwrap(
      CodeSigningRecord(load: page.load)?.naming(
        source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    XCTAssertEqual(code(page, &writer, record), .written)
    return record
  }

  // MARK: Code-signing state

  func testImageLifecycleIsStoredAndReadBack() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try loaded(page, &writer)
    XCTAssertEqual(CodeSigningRecord(load: page.load), loading)
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageA, generation: loading.generation, load: page.load))

    XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .written)
    XCTAssertTrue(codeSigningRecordPermitsExecution(
      identity: imageA, generation: loading.generation, load: page.load))
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageB, generation: loading.generation, load: page.load))

    XCTAssertEqual(code(page, &writer, loading.inState(.invalid)), .written)
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageA, generation: loading.generation, load: page.load))
    XCTAssertEqual(CodeSigningRecord(load: page.load)?.state, .invalid)
  }

  func testPublicationAndWithdrawalWriteTheDefiningWordAtTheEdges() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))

    page.events = []
    XCTAssertEqual(code(page, &writer, loading), .written)
    XCTAssertEqual(
      page.events.filter { $0.hasPrefix("store") },
      ["store7", "store6", "store5", "store4", "store3", "store2", "store1", "store0"])

    page.events = []
    XCTAssertEqual(code(page, &writer, loading.emptied), .written)
    XCTAssertEqual(
      page.events.filter { $0.hasPrefix("store") },
      ["store0", "store1", "store2", "store3", "store4", "store5", "store6", "store7"])
  }

  func testExecutionReadRejectsAReferenceTornAcrossReinstallation() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    XCTAssertEqual(code(page, &writer, loading), .written)
    XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .written)
    let before = page.words

    XCTAssertEqual(code(page, &writer, loading.emptied), .written)
    let withdrawn = page.words
    let reloaded = try XCTUnwrap(CodeSigningRecord(load: page.load)?.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    XCTAssertEqual(reloaded.generation, loading.generation + 1)
    XCTAssertEqual(code(page, &writer, reloaded), .written)
    XCTAssertEqual(code(page, &writer, reloaded.inState(.executable)), .written)
    let reinstalled = page.words

    // Script the dangerous interleaving without relying on thread timing:
    // the first pass accepts the old executable defining word and the old
    // generation preserved by withdrawal, then the reinstalled generation
    // becomes visible before validation. The reference must not authorize
    // merely because both incarnations name the same image bytes.
    var pass = 0
    let tornLoad: (Int) -> UInt64 = { index in
      if index == 0 { pass += 1 }
      if pass == 1 {
        return index == 6 ? withdrawn[index] : before[index]
      }
      return reinstalled[index]
    }
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageA, generation: loading.generation, load: tornLoad))
    XCTAssertGreaterThanOrEqual(pass, 3)
  }

  func testExecutionReadFailsClosedWhenTheIncarnationNeverStabilizes() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let first = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    XCTAssertEqual(code(page, &writer, first), .written)
    XCTAssertEqual(code(page, &writer, first.inState(.executable)), .written)
    let firstWords = page.words

    XCTAssertEqual(code(page, &writer, first.emptied), .written)
    let second = try XCTUnwrap(CodeSigningRecord(load: page.load)?.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    XCTAssertEqual(code(page, &writer, second), .written)
    XCTAssertEqual(code(page, &writer, second.inState(.executable)), .written)
    let secondWords = page.words

    // Every validation pass sees the other live generation. The reader must
    // stop at its bounded attempt count rather than spinning or answering
    // from either side of a mutation it cannot order.
    var decodes = 0
    let alternatingLoad: (Int) -> UInt64 = { index in
      if index == 0 { decodes += 1 }
      return decodes & 1 == 1 ? firstWords[index] : secondWords[index]
    }
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageA, generation: first.generation, load: alternatingLoad))
    XCTAssertEqual(decodes, 8, "four first decodes and four validation decodes")
  }

  func testInvalidImageNeverBecomesExecutableAgain() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try loaded(page, &writer)
    XCTAssertEqual(code(page, &writer, loading.inState(.invalid)), .written)
    let before = page.words
    for state in [CodeSigningRecordState.executable, .loading, .invalid] {
      page.events = []
      XCTAssertEqual(code(page, &writer, loading.inState(state)), .invalid)
      XCTAssertEqual(page.events, ["mask", "open", "close", "unmask"])
    }
    XCTAssertEqual(page.words, before)
    // Unloading is the only way out, and the slot's next image is another
    // generation: a stale reference does not execute it.
    XCTAssertEqual(code(page, &writer, loading.emptied), .written)
    let next = try loaded(page, &writer)
    XCTAssertNotEqual(next.generation, loading.generation)
    XCTAssertEqual(code(page, &writer, next.inState(.executable)), .written)
    XCTAssertFalse(codeSigningRecordPermitsExecution(
      identity: imageA, generation: loading.generation, load: page.load))
    XCTAssertTrue(codeSigningRecordPermitsExecution(
      identity: imageA, generation: next.generation, load: page.load))
  }

  func testEmptySlotCannotBecomeExecutableDirectly() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .sealedCompileCode, identity: imageA, canonicalByteCount: 4096, train: 1))
    XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .invalid)
    XCTAssertEqual(code(page, &writer, loading.inState(.invalid)), .invalid)
    XCTAssertEqual(page.words, [UInt64](repeating: 0, count: 8))
    XCTAssertEqual(code(page, &writer, CodeSigningRecord.unused), .invalid, "nothing to unload")
  }

  func testLiveRecordCannotComeToNameAnotherImage() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try loaded(page, &writer)
    let before = page.words
    // Built against a made-up idea of the slot: same generation, other image.
    let other = try XCTUnwrap(loading.emptied.naming(
      source: .verifiedImage, identity: imageB, canonicalByteCount: 0x9000, train: 26))
    let rewound = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageB, canonicalByteCount: 0x9000, train: 26))
    let otherSize = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x8000, train: 26))
    let otherTrain = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 27))
    let otherSource = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .sealedCompileCode, identity: imageA, canonicalByteCount: 0x9000, train: 26))
    for record in [other, rewound, otherSize, otherTrain, otherSource] {
      XCTAssertEqual(code(page, &writer, record), .invalid)
      XCTAssertEqual(code(page, &writer, record.inState(.executable)), .invalid)
    }
    XCTAssertEqual(page.words, before)
  }

  func testNamingRefusesImagesWithoutIdentityAndOccupiedSlots() throws {
    XCTAssertNil(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: CodeSigningIdentity(0, 0, 0, 0),
      canonicalByteCount: 1, train: 1))
    XCTAssertNil(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 0, train: 1))
    let live = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: imageA, canonicalByteCount: 1, train: 1))
    XCTAssertNil(live.naming(
      source: .verifiedImage, identity: imageB, canonicalByteCount: 1, train: 1))
  }

  func testCorruptWordsGrantNothingAndOnlyAcceptTheClear() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    let loading = try loaded(page, &writer)
    XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .written)
    let good = page.words
    // Every single-bit corruption of the reserved fields and the state byte
    // either still decodes to this same image or stops granting execution.
    for word in [0, 7] {
      for bit in 0..<64 {
        page.words = good
        page.words[word] ^= 1 << UInt64(bit)
        let stillSame = CodeSigningRecord(load: page.load) == loading.inState(.executable)
        XCTAssertFalse(stillSame)
        if CodeSigningRecord(load: page.load) == nil {
          XCTAssertFalse(codeSigningRecordPermitsExecution(
            identity: imageA, generation: loading.generation, load: page.load))
          XCTAssertEqual(code(page, &writer, loading.inState(.invalid)), .invalid)
          XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .invalid)
        }
      }
    }
    page.words = good
    page.words[7] = 9
    XCTAssertEqual(code(page, &writer, loading.emptied), .written)
    XCTAssertEqual(CodeSigningRecord(load: page.load), loading.emptied)
  }

  func testInterruptedStoresNeverLeaveAnExecutableRecord() throws {
    // Whatever prefix of a store sequence reaches the page, the slot grants
    // execution only if the whole intended record is there.
    for limit in 0..<CodeSigningRecord.wordCount {
      let page = Page(CodeSigningRecord.wordCount)
      var writer = GatedWriter()
      page.failStoreAfter = limit
      let naming = try XCTUnwrap(CodeSigningRecord.unused.naming(
        source: .verifiedImage, identity: imageA, canonicalByteCount: 0x9000, train: 26))
      XCTAssertEqual(code(page, &writer, naming), .writeFailed)
      XCTAssertNotEqual(CodeSigningRecord(load: page.load)?.state, .loading)
      XCTAssertNotEqual(CodeSigningRecord(load: page.load)?.state, .executable)
    }
    for limit in 0..<CodeSigningRecord.wordCount {
      let page = Page(CodeSigningRecord.wordCount)
      var writer = GatedWriter()
      let loading = try loaded(page, &writer)
      XCTAssertEqual(code(page, &writer, loading.inState(.executable)), .written)
      page.stores = 0
      page.failStoreAfter = limit
      let before = page.words
      XCTAssertEqual(code(page, &writer, loading.emptied), .writeFailed)
      // Either nothing reached the page, or the image no longer executes.
      XCTAssertEqual(
        codeSigningRecordPermitsExecution(
          identity: imageA, generation: loading.generation, load: page.load),
        page.words == before)
    }
  }

  func testStoresHappenOnlyInsideTheGateWindow() throws {
    let page = Page(CodeSigningRecord.wordCount)
    var writer = GatedWriter()
    _ = try loaded(page, &writer)
    XCTAssertEqual(page.events.first, "mask")
    XCTAssertEqual(page.events[1], "open")
    XCTAssertEqual(Array(page.events.suffix(2)), ["close", "unmask"])
    XCTAssertEqual(page.events.filter { $0.hasPrefix("store") }.count, page.events.count - 4)
    XCTAssertFalse(page.aliasOpen)
  }

  // MARK: Entitlements

  func testEntitlementRecordOnlyNarrows() throws {
    let page = Page(EntitlementRecord.wordCount)
    var writer = GatedWriter()
    XCTAssertNil(EntitlementRecord(owner: 7, signedMask: 0b0011, jobCeiling: 0b0110, effective: 0b0011))
    XCTAssertNil(EntitlementRecord(owner: 0, signedMask: 0, jobCeiling: 0, effective: 0))
    let start = try XCTUnwrap(
      EntitlementRecord(owner: 7, signedMask: 0b0111, jobCeiling: 0b0110, effective: 0b0110))
    XCTAssertEqual(entitlement(page, &writer, start), .written)
    XCTAssertEqual(EntitlementRecord(load: page.load), start)

    let narrowed = try XCTUnwrap(
      EntitlementRecord(owner: 7, signedMask: 0b0111, jobCeiling: 0b0010, effective: 0b0010))
    XCTAssertEqual(entitlement(page, &writer, narrowed), .written)
    let before = page.words
    let refused = [
      start,  // widens back
      try XCTUnwrap(EntitlementRecord(owner: 8, signedMask: 0b0111, jobCeiling: 0b0010, effective: 0b0010)),
      try XCTUnwrap(EntitlementRecord(owner: 7, signedMask: 0b1111, jobCeiling: 0b0010, effective: 0b0010)),
      try XCTUnwrap(EntitlementRecord(owner: 7, signedMask: 0b0111, jobCeiling: 0b0011, effective: 0b0010)),
      narrowed,  // changes nothing
    ]
    for record in refused {
      XCTAssertEqual(entitlement(page, &writer, record), .invalid)
    }
    XCTAssertEqual(page.words, before)
    XCTAssertEqual(entitlement(page, &writer, .unused), .written)
    XCTAssertEqual(page.words, [0, 0, 0, 0])
    XCTAssertEqual(entitlement(page, &writer, .unused), .invalid)
  }

  func testCorruptEntitlementWordsGrantNothing() throws {
    let page = Page(EntitlementRecord.wordCount)
    var writer = GatedWriter()
    // Effective bits outside signed ∩ ceiling: the record does not decode.
    page.words = [7, 0b0001, 0b0001, 0b0011]
    XCTAssertNil(EntitlementRecord(load: page.load))
    let any = try XCTUnwrap(
      EntitlementRecord(owner: 7, signedMask: 1, jobCeiling: 1, effective: 1))
    XCTAssertEqual(entitlement(page, &writer, any), .invalid)
    XCTAssertEqual(entitlement(page, &writer, .unused), .written)
    page.words = [0, 0, 0, 1]
    XCTAssertNil(EntitlementRecord(load: page.load))
  }

  func testInterruptedEntitlementStoreNeverWidens() throws {
    let start = try XCTUnwrap(
      EntitlementRecord(owner: 7, signedMask: 0b0111, jobCeiling: 0b0110, effective: 0b0110))
    let narrowed = try XCTUnwrap(
      EntitlementRecord(owner: 7, signedMask: 0b0111, jobCeiling: 0b0010, effective: 0b0010))
    for limit in 0..<EntitlementRecord.wordCount {
      let page = Page(EntitlementRecord.wordCount)
      var writer = GatedWriter()
      XCTAssertEqual(entitlement(page, &writer, start), .written)
      page.stores = 0
      page.failStoreAfter = limit
      XCTAssertEqual(entitlement(page, &writer, narrowed), .writeFailed)
      let now = try XCTUnwrap(EntitlementRecord(load: page.load))
      XCTAssertEqual(now.effective & ~start.effective, 0)
      XCTAssertEqual(now.effective & ~now.jobCeiling, 0)
    }
    for limit in 0..<EntitlementRecord.wordCount {
      let page = Page(EntitlementRecord.wordCount)
      var writer = GatedWriter()
      page.failStoreAfter = limit
      XCTAssertEqual(entitlement(page, &writer, start), .writeFailed)
      XCTAssertEqual(page.words[0], 0, "a half-made record has no owner")
    }
  }

  // MARK: Rights of resources

  private func directory(slots: Int = 4) throws -> (Page, ResourceRightsDirectoryLayout) {
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: slots, kindCount: UInt32(slots), maximumRights: 0b11))
    return (Page(layout.wordCount), layout)
  }

  /// Logical resource kind zero is backing record one; backing record zero
  /// stays empty as the sacrificial target of a mispredicted masked index.
  func testResourceDirectoryBackingRecordZeroIsReserved() throws {
    let (page, layout) = try directory(slots: 4)
    XCTAssertEqual(try XCTUnwrap(layout.firstWord(ofSlot: 0)), 1 + ResourceRightsDirectoryLayout.recordWordCount)
    for word in 1..<(1 + ResourceRightsDirectoryLayout.recordWordCount) {
      XCTAssertEqual(page.load(word), 0)
    }
    XCTAssertEqual(layout.wordCount, 1 + 5 * ResourceRightsDirectoryLayout.recordWordCount)
  }

  func testResourcesAreMadeOnlyBeforeTheSeal() throws {
    let (page, layout) = try directory()
    var writer = GatedWriter()
    let root = try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 0, rights: 0b11))
    let power = try XCTUnwrap(ResourceRightsRecord(object: 101, kind: 1, rights: 0b01))
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .written)
    XCTAssertEqual(
      ResourceRightsRecord(first: try XCTUnwrap(layout.firstWord(ofSlot: 0)), load: page.load),
      root)

    let seal: (inout GatedWriter) -> GatedWriteOutcome = { writer in
      writer.sealResourceDirectory(
        load: page.load, maskInterrupts: {}, openAlias: { page.aliasOpen = true; return true },
        store: page.store, closeAlias: { page.aliasOpen = false; return true },
        unmaskInterrupts: {})
    }
    XCTAssertEqual(seal(&writer), .written)
    XCTAssertEqual(seal(&writer), .invalid)
    let before = page.words
    XCTAssertEqual(resource(page, &writer, power, slot: 1, layout), .invalid)
    XCTAssertEqual(page.words, before)
    // Existing authorities still narrow and die after the seal.
    let narrowed = try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 0, rights: 0b01))
    XCTAssertEqual(resource(page, &writer, narrowed, slot: 0, layout), .written)
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .invalid)
    XCTAssertEqual(resource(page, &writer, .unused, slot: 0, layout), .written)
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .invalid)
  }

  func testResourceRecordInvariants() throws {
    let (page, layout) = try directory()
    var writer = GatedWriter()
    let root = try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 0, rights: 0b01))
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .written)
    let before = page.words
    let refused: [(ResourceRightsRecord, Int)] = [
      (try XCTUnwrap(ResourceRightsRecord(object: 101, kind: 0, rights: 0b01)), 1),  // second of a kind
      (try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 1, rights: 0b01)), 1),  // same object twice
      (try XCTUnwrap(ResourceRightsRecord(object: 102, kind: 4, rights: 0b01)), 2),  // undefined kind
      (try XCTUnwrap(ResourceRightsRecord(object: 102, kind: 2, rights: 0b111)), 2),  // beyond maximum
      (try XCTUnwrap(ResourceRightsRecord(object: 102, kind: 2, rights: 0b01)), 4),  // no such slot
      (try XCTUnwrap(ResourceRightsRecord(object: 102, kind: 2, rights: 0b01)), -1),
      (try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 0, rights: 0b11)), 0),  // widens
      (try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 2, rights: 0b01)), 0),  // changes kind
      (try XCTUnwrap(ResourceRightsRecord(object: 103, kind: 0, rights: 0b01)), 0),  // changes object
      (.unused, 1),  // nothing to clear
    ]
    for (record, slot) in refused {
      XCTAssertEqual(resource(page, &writer, record, slot: slot, layout), .invalid)
    }
    XCTAssertEqual(page.words, before)
    XCTAssertNil(ResourceRightsRecord(object: 0, kind: 1, rights: 1))
  }

  func testCorruptNeighbourBlocksMinting() throws {
    let (page, layout) = try directory()
    var writer = GatedWriter()
    page.words[try XCTUnwrap(layout.firstWord(ofSlot: 3)) + 3] = 1
    let root = try XCTUnwrap(ResourceRightsRecord(object: 100, kind: 0, rights: 0b01))
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .invalid)
    XCTAssertEqual(resource(page, &writer, .unused, slot: 3, layout), .written)
    XCTAssertEqual(resource(page, &writer, root, slot: 0, layout), .written)
  }

  // MARK: Scale

  /// A write to one record costs the same whether the system holds a few
  /// records or a great many: validation reads only the record written.
  func testBenchmarkRecordWriteCostDoesNotGrowWithRecordCount() throws {
    func lifecycleNanoseconds(slots: Int) throws -> UInt64 {
      let page = Page(slots * CodeSigningRecord.wordCount)
      var writer = GatedWriter()
      // Fill every slot so that the table really is this large.
      func run(_ slot: Int) throws {
        let base = slot * CodeSigningRecord.wordCount
        let load: (Int) -> UInt64 = { page.words[base + $0] }
        let store: (Int, UInt64) -> Bool = { page.words[base + $0] = $1; return true }
        func put(_ record: CodeSigningRecord) {
          let outcome = writer.writeCodeSigningRecord(
            record, load: load, maskInterrupts: {}, openAlias: { true }, store: store,
            closeAlias: { true }, unmaskInterrupts: {})
          XCTAssertEqual(outcome, .written)
        }
        let naming = try XCTUnwrap(CodeSigningRecord(load: load)?.naming(
          source: .verifiedImage, identity: CodeSigningIdentity(UInt64(slot) + 1, 2, 3, 4),
          canonicalByteCount: 4096, train: 26))
        put(naming)
        put(naming.inState(.executable))
        XCTAssertTrue(codeSigningRecordPermitsExecution(
          identity: naming.identity, generation: naming.generation, load: load))
        put(naming.inState(.invalid))
        put(naming.emptied)
      }
      for slot in 0..<slots { try run(slot) }
      let rounds = 2_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        for round in 0..<rounds { try run((round &* 7919) % slots) }
        best = min(best, (DispatchTime.now().uptimeNanoseconds - start) / UInt64(rounds))
      }
      return best
    }
    let small = try lifecycleNanoseconds(slots: 16)
    let large = try lifecycleNanoseconds(slots: 200_000)
    print("protected code-signing record lifecycle: \(small) ns at 16 slots, \(large) ns at 200000 slots")
    XCTAssertLessThan(large, small * 4 + 2_000)
  }
}
