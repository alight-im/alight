import Foundation
import TarwinABI
import TarwinMM
@testable import TarwinMemoryKernel
import TarwinSyscall
import XCTest

/// Page faults and the translations they publish (Tarwin sections 13.5 and
/// 13.6), through the tables of each process: what a processor would load
/// through a translation is read from the frame the translation names.
final class TranslationTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func slice(_ client: inout Client, _ object: UInt64, pages: UInt64, snapshot: Bool)
    -> UInt64
  {
    let made = client.memory.call(
      TarwinCall.memorySlice, [object, 0, pages * page, snapshot ? 1 : 0])
    XCTAssertEqual(made.status, 0)
    return made.first
  }

  /// Store a word the way a processor that holds a writable translation
  /// does: straight into the frame.
  private func store(_ host: Host, _ leaf: TranslationLeaf, _ value: UInt64) {
    XCTAssertTrue(leaf.writable)
    host.frameBytes.storeBytes(
      of: value, toByteOffset: Int(leaf.physical - Host.frameBase), as: UInt64.self)
  }

  /// Set the table format's access bit on the leaf that translates
  /// `physical`, as hardware does when a processor uses that translation.
  private func markAccessed(_ host: Host, physical: UInt64) -> Bool {
    for offset in stride(from: 0, to: host.tableFrames.ram.count, by: 8) {
      var entry = host.tableFrames.ram.load(fromByteOffset: offset, as: UInt64.self)
      guard entry & 1 != 0, entry & ~UInt64(0xFFF) == physical else { continue }
      entry |= 0x200
      host.tableFrames.ram.storeBytes(of: entry, toByteOffset: offset, as: UInt64.self)
      return true
    }
    return false
  }

  /// Set the table format's dirty bit on the leaf that translates
  /// `physical`, as hardware does when a processor writes through it.
  private func markDirty(_ host: Host, physical: UInt64) -> Bool {
    for offset in stride(from: 0, to: host.tableFrames.ram.count, by: 8) {
      var entry = host.tableFrames.ram.load(fromByteOffset: offset, as: UInt64.self)
      guard entry & 1 != 0, entry & ~UInt64(0xFFF) == physical, entry & 0x800 != 0
      else { continue }
      entry |= 0x400
      host.tableFrames.ram.storeBytes(of: entry, toByteOffset: offset, as: UInt64.self)
      return true
    }
    return false
  }

  private func createAnonymousObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(kind: .anonymous, pages: pages)
    }
    return created ?? nil
  }

  private func mapObjectDirect(
    _ host: Host, _ client: Client, _ object: MemoryObjectHandle, at address: UInt64,
    protection: MemoryProtection, writeRight: Bool
  ) -> Bool {
    guard let name = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: name)
    else { return false }
    let placed: UInt64?? = host.memory.pointee.serialized {
      host.memory.pointee.withAddressSpace(slot) {
        $0.map(
          space: host.composition.pointee.objects, object: object, objectOffset: 0,
          size: Host.pageSize, fixedBase: nil, dynamicBase: address,
          protection: protection, writeRight: writeRight, executeRight: false)
      }
    }
    return (placed ?? nil) == address
  }

  func testDirtyTrackingKeepsResolutionCleanAndCollectsHardwareWriteEvidence() {
    let host = Host(dirtyTracking: true)
    let client = Client(host)
    guard let object = createAnonymousObject(host, pages: 1),
      mapObjectDirect(host, client, object, at: base, protection: .readWrite, writeRight: true)
    else {
      XCTFail("setup")
      return
    }
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let leaf = host.translation(client.process, base) else {
      XCTFail("the fault published nothing")
      return
    }
    // Exact write evidence means resolving the write fault is not itself
    // proof that the frame has been written.
    XCTAssertEqual(leaf.dirtyState, .clean)
    let dirtyBeforeWrite = host.memory.pointee.serialized {
      host.composition.pointee.objects.pageDebugState(object, page: 0)?.dirty
    } ?? nil
    XCTAssertEqual(dirtyBeforeWrite, false)

    XCTAssertTrue(markDirty(host, physical: leaf.physical))
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    let dirtyAfterScan = host.memory.pointee.serialized {
      host.composition.pointee.objects.pageDebugState(object, page: 0)?.dirty
    } ?? nil
    XCTAssertEqual(dirtyAfterScan, true)
    XCTAssertEqual(host.translation(client.process, base)?.dirtyState, .clean)
  }

  func testAccessAgingUsesHardwareEvidenceInPublishedTables() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    XCTAssertEqual(
      host.fault(
        client.process, base, .write,
        fileReadAhead: FileReadAheadContext(qos: .userInteractive, reservePages: 0)), .resume)
    XCTAssertEqual(host.fault(client.process, base + page, .write), .resume)

    // Publication is itself an access. The first composition-wide scan
    // collects and clears that evidence for both pages; one epoch then
    // leaves both at the same age.
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))
    XCTAssertTrue(
      host.memory.pointee.serialized { host.memory.pointee.memory.ageMemoryColdness() } == true)

    // Hardware then uses only the first page through the already-published
    // translation. The composition's scan must make that page hot again and
    // clear the evidence for the next epoch.
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the first page has no translation")
    }
    XCTAssertTrue(markAccessed(host, physical: leaf.physical))
    XCTAssertTrue(host.memory.pointee.collectMemoryAccesses(translations: host.translations))

    // Three epochs cool the untouched second page further than the used
    // first page, so coldest-page selection chooses the second page.
    for _ in 0..<3 {
      XCTAssertTrue(
        host.memory.pointee.serialized { host.memory.pointee.memory.ageMemoryColdness() } == true)
    }
    var candidatePage = -1
    _ = host.memory.pointee.serialized {
      if let candidate = host.memory.pointee.memory.objects.compressionCandidate(coldThreshold: 15) {
        candidatePage = candidate.page
      }
    }
    XCTAssertEqual(candidatePage, 1)
  }

  func testAFaultPublishesThePageTheObjectHolds() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.write(object, offset: page, [7]), 0)
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    // Nothing is published before the page is touched.
    XCTAssertNil(host.translation(client.process, base + page))
    XCTAssertEqual(host.fault(client.process, base + page + 24), .resume)
    guard let leaf = host.translation(client.process, base + page) else {
      return XCTFail("the fault published nothing")
    }
    XCTAssertEqual(host.load(leaf), 7)
    // Only the page that faulted.
    XCTAssertNil(host.translation(client.process, base))
  }

  func testAStoreThroughATranslationIsReadThroughTheHandle() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the fault published nothing")
    }
    store(host, leaf, 31)
    XCTAssertEqual(client.read(object, count: 1), [31])
  }

  func testAFaultNoMappingCoversIsNotResolved() {
    let host = Host()
    let client = Client(host)
    guard case .exception(let exception) = host.fault(client.process, base) else {
      return XCTFail("a fault outside every mapping was resolved")
    }
    XCTAssertEqual(exception.kind, .pageNotMapped)
    XCTAssertEqual(exception.address, base)
    // A user copy resumes at its fixup; nothing is delivered.
    guard case .copyFault = host.fault(client.process, base, origin: .kernelUserCopy) else {
      return XCTFail("a copy's fault was not returned to the copy")
    }
    // Kernel code outside a copy routine never touches user memory.
    XCTAssertEqual(
      host.fault(client.process, base, origin: .kernel),
      .kernelPanic(.userAddressOutsideCopy))
    XCTAssertNil(host.translation(client.process, base))
  }

  func testAProcessWithoutAnAddressSpaceFaults() {
    let host = Host()
    let client = Client(host, addressSpace: false)
    guard case .exception = host.fault(client.process, base) else {
      return XCTFail("a fault without an address space was resolved")
    }
  }

  func testAReadOnlyMappingIsNeverPublishedWritable() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, protection: Client.read, at: base).status, 0)
    guard case .exception(let exception) = host.fault(client.process, base, .write) else {
      return XCTFail("a write to a read-only mapping was resolved")
    }
    XCTAssertEqual(exception.kind, .permission)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, false)
  }

  func testUnmappingTakesTheTranslationFromTheTablesAndTheProcessors() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(host.fault(client.process, base + page), .resume)
    host.tableFrames.forgetInvalidations()
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    XCTAssertNil(host.translation(client.process, base))
    // The page beside it is still mapped and still published.
    XCTAssertNotNil(host.translation(client.process, base + page))
    // Every processor was told about the page that went.
    XCTAssertTrue(
      host.tableFrames.invalidations.contains {
        $0.base <= base && base + page <= $0.base + $0.size
      })
    // A later access faults, and is not resolved.
    guard case .exception = host.fault(client.process, base) else {
      return XCTFail("an unmapped page was published again")
    }
  }

  func testASnapshotIsNotChangedThroughATranslationPublishedBeforeIt() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.writable, true)
    let snapshot = slice(&client, object, pages: 1, snapshot: true)
    // The frame is shared now: no translation may write it.
    XCTAssertNotEqual(host.translation(client.process, base)?.writable, true)
    // The next store faults and gets a frame of its own.
    XCTAssertEqual(host.fault(client.process, base, .write, cause: .permission), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the write fault published nothing")
    }
    XCTAssertEqual(host.load(leaf), 5)
    store(host, leaf, 99)
    XCTAssertEqual(client.read(snapshot, count: 1), [5])
    XCTAssertEqual(client.read(object, count: 1), [99])
  }

  func testAPrivateMappingIsNotChangedThroughATranslationPublishedBeforeIt() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(first.process, base, .write), .resume)
    // Another process maps the object privately: it holds what the object
    // held then, whatever the first process stores afterwards.
    XCTAssertEqual(
      second.map(shared, pages: 1, at: base, options: MemoryCallConstants.mapPrivate).status, 0)
    XCTAssertNotEqual(host.translation(first.process, base)?.writable, true)
    XCTAssertEqual(host.fault(first.process, base, .write, cause: .permission), .resume)
    guard let leaf = host.translation(first.process, base) else {
      return XCTFail("the write fault published nothing")
    }
    store(host, leaf, 99)
    XCTAssertEqual(host.fault(second.process, base), .resume)
    XCTAssertEqual(host.translation(second.process, base).map(host.load), 5)
  }

  func testEveryMappingOfAnObjectSeesAWriteThatCopiedAFrame() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(second.map(shared, pages: 1, at: base + 16 * page).status, 0)
    _ = slice(&first, object, pages: 1, snapshot: true)
    // Both read the frame the object shares with its snapshot.
    XCTAssertEqual(host.fault(first.process, base), .resume)
    XCTAssertEqual(host.fault(second.process, base + 16 * page), .resume)
    // The first process writes: the object's page moves to a new frame.
    XCTAssertEqual(host.fault(first.process, base, .write, cause: .permission), .resume)
    guard let leaf = host.translation(first.process, base) else {
      return XCTFail("the write fault published nothing")
    }
    store(host, leaf, 99)
    // The second process may not go on reading the old one.
    if let stale = host.translation(second.process, base + 16 * page) {
      XCTAssertEqual(host.load(stale), 99)
    }
    XCTAssertEqual(host.fault(second.process, base + 16 * page), .resume)
    XCTAssertEqual(host.translation(second.process, base + 16 * page).map(host.load), 99)
  }

  func testAWriteThroughTheHandleIsSeenThroughEveryTranslation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let snapshot = slice(&client, object, pages: 1, snapshot: true)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(client.write(object, [77]), 0)
    if let stale = host.translation(client.process, base) {
      XCTAssertEqual(host.load(stale), 77)
    }
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(host.translation(client.process, base).map(host.load), 77)
    XCTAssertEqual(client.read(snapshot, count: 1), [5])
  }

  func testADeviceWritesTheFrameTheTranslationNamesAfterAPin() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let snapshot = slice(&client, object, pages: 1, snapshot: true)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let map = client.process.pointee.initialMap,
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return XCTFail("the mapping was not found") }
    // The pin gives the page a frame of its own, which the device writes.
    XCTAssertTrue(
      host.memory.pointee.pinObject(
        mapped.object, pageRange: mapped.page..<mapped.page + 1, translations: host.translations,
    invalidateDevice: { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }))
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the fault published nothing")
    }
    store(host, leaf, 99)
    XCTAssertEqual(client.read(object, count: 1), [99])
    XCTAssertEqual(client.read(snapshot, count: 1), [5])
    XCTAssertNil(host.memory.pointee.mappedPage(at: base + page, in: map))
  }

  func testDecommittingTakesThePageFromEveryAddressSpace() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(second.map(shared, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(first.process, base), .resume)
    XCTAssertEqual(host.fault(second.process, base), .resume)
    XCTAssertEqual(first.memory.call(TarwinCall.memoryDecommit, [base, page]).status, 0)
    XCTAssertNil(host.translation(first.process, base))
    XCTAssertNil(host.translation(second.process, base))
    // The page reads as zero from then on, in both.
    XCTAssertEqual(host.fault(second.process, base), .resume)
    XCTAssertEqual(host.translation(second.process, base).map(host.load), 0)
  }

  func testReclaimingAPageTakesItsTranslationsFirst() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    // Under pressure every page is a candidate, however recently used.
    var reclaimed = false
    for _ in 0..<8 where host.translation(client.process, base) != nil {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
    invalidateDevice: { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    })
      else { return XCTFail("the composition owns no backing") }
      if step == .exhausted { break }
      reclaimed = true
    }
    guard reclaimed else { return XCTFail("nothing was reclaimed") }
    // The frame was taken, so nothing may still translate to it.
    XCTAssertNil(host.translation(client.process, base))
    // The page comes back with what it held.
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(host.translation(client.process, base).map(host.load), 5)
  }

  func testAnEndedProcesssTablesGoBack() {
    let host = Host()
    let before = host.tableFrames.outstanding
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertGreaterThan(host.tableFrames.outstanding, before)
    host.tableFrames.forgetInvalidations()
    client.exit()
    host.tick()
    XCTAssertEqual(host.tableFrames.outstanding, before)
    XCTAssertEqual(host.detachedTables, 1)
    // No processor keeps anything of the address space, tables included.
    XCTAssertTrue(host.tableFrames.invalidations.contains { $0.tables && $0.base <= base })
    // The slot serves the next process, with tables of its own.
    var next = Client(host)
    let other = next.create(pages: 1).first
    XCTAssertEqual(next.map(other, pages: 1, at: base).status, 0)
    XCTAssertNil(host.translation(next.process, base))
    XCTAssertEqual(host.fault(next.process, base), .resume)
    XCTAssertNotNil(host.translation(next.process, base))
  }

  func testTablesThatRefuseEndTheFaultAndKeepTheMapping() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    host.tableFrames.refuseStores = true
    XCTAssertEqual(host.fault(client.process, base + 0, .write, cause: .permission), .tablesRefused)
    // A translation that cannot be taken out keeps its mapping: nothing
    // is released while a processor may still reach it.
    XCTAssertNotEqual(client.unmap(base, pages: 1), 0)
    host.tableFrames.refuseStores = false
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    XCTAssertNil(host.translation(client.process, base))
  }

  func testAKernelThatPublishesNothingResolvesNoFault() {
    let host = Host(publishes: false)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .tablesRefused)
    // Its calls work as before.
    XCTAssertEqual(client.write(object, [3]), 0)
    XCTAssertEqual(client.read(object, count: 1), [3])
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
  }

  /// §13.2 through the composition: the fault that completes an aligned,
  /// fully populated extent merges it into one large translation, a
  /// processor's loads and stores through it reach the frames the object
  /// holds, and unmapping part of it splits it back into base pages.
  func testACompletedExtentPublishesOneLargeTranslation() {
    let large = UInt64(2 * 1024 * 1024)
    let extentPages = Int(large / page)
    let host = Host(objects: 2, pages: extentPages + 8, pagesPerObject: extentPages, processes: 1)
    var client = Client(host)
    let object = client.create(pages: UInt64(extentPages)).first
    let hint = UInt64(0x800_0040_0000)
    let mapped = client.map(object, pages: UInt64(extentPages), at: hint)
    XCTAssertEqual(mapped.status, 0)
    let baseAddress = mapped.first
    XCTAssertEqual(baseAddress % large, 0, "the extent is not aligned for a large page")
    // Until the extent is fully populated every translation is a base page.
    for index in 0..<(extentPages - 1) {
      XCTAssertEqual(
        host.fault(client.process, baseAddress + UInt64(index) * page, .write), .resume,
        "fault of page \(index)")
    }
    XCTAssertEqual(
      host.translationLookup(client.process, baseAddress)?.size, page,
      "a page merged before the extent was complete")
    // The fault that populates the last page proves and merges the extent.
    XCTAssertEqual(
      host.fault(client.process, baseAddress + UInt64(extentPages - 1) * page, .write), .resume)
    for index in [0, extentPages / 2, extentPages - 1] {
      let found = host.translationLookup(client.process, baseAddress + UInt64(index) * page)
      XCTAssertEqual(found?.size, large, "page \(index) is not in the large translation")
    }
    // A store through the large translation is what the handle reads, at
    // either end of the extent.
    guard let firstLeaf = host.translation(client.process, baseAddress),
      let lastLeaf = host.translation(client.process, baseAddress + UInt64(extentPages - 1) * page)
    else { return XCTFail("the large translation does not resolve") }
    store(host, firstLeaf, 91)
    store(host, lastLeaf, 92)
    XCTAssertEqual(client.read(object, count: 1), [91])
    XCTAssertEqual(client.read(object, offset: UInt64(extentPages - 1) * page, count: 1), [92])
    // Unmapping one page of it splits it: the page is gone, its neighbour
    // is a base page again and still holds what was written.
    host.tableFrames.forgetInvalidations()
    let middle = baseAddress + UInt64(extentPages / 2) * page
    XCTAssertEqual(client.unmap(middle, pages: 1), 0)
    XCTAssertNil(host.translation(client.process, middle))
    guard let neighbour = host.translationLookup(client.process, middle - page) else {
      return XCTFail("the page beside the unmapped one does not resolve")
    }
    XCTAssertEqual(neighbour.size, page, "the large translation was not split")
    guard case .exception = host.fault(client.process, middle) else {
      return XCTFail("the unmapped page still resolves faults")
    }
    XCTAssertTrue(
      host.tableFrames.invalidations.contains {
        $0.base <= middle && middle + page <= $0.base + $0.size
      })
  }

  func testMemoryHealthEvacuationRevokesAndRepublishesTheReplacement() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let sourceLeaf = host.translation(client.process, base) else {
      return XCTFail("the mapped page has no source translation")
    }
    let sourceFrame = Int((sourceLeaf.physical - Host.frameBase) / Host.pageSize)

    guard
      let result = host.memory.pointee.evacuateResidentFrameForRetirement(
        sourceFrame, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        })
    else { return XCTFail("the composition cannot evacuate backing") }
    guard case .moved(let replacement, let owners) = result else {
      return XCTFail("evacuation did not move the frame")
    }
    XCTAssertEqual(owners, 1)
    XCTAssertNotEqual(replacement, sourceFrame)
    XCTAssertEqual(host.composition.pointee.objects.healthRetiredFrames(), 1)
    // Revocation precedes backing mutation: after the move no processor
    // translation can still name the retired frame. The next fault republishes
    // the replacement through the ordinary backing lookup, with bytes intact.
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let replacementLeaf = host.translation(client.process, base) else {
      return XCTFail("the replacement was not republished")
    }
    XCTAssertEqual(
      Int((replacementLeaf.physical - Host.frameBase) / Host.pageSize), replacement)
    XCTAssertEqual(host.load(replacementLeaf), 5)
  }

  func testUncorrectableMemoryErrorRetiresBackingAndTerminatesEveryMappingProcess() {
    let host = Host(processes: 6)
    var first = Client(host)
    var second = Client(host)
    var third = Client(host)
    var fourth = Client(host)
    var fifth = Client(host)
    let object = first.create(pages: 1).first
    let secondObject = second.receive(object, from: &first)
    let thirdObject = third.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(second.map(secondObject, pages: 1, at: base + 16 * page).status, 0)
    // A shared slice is another object-shaped window of the same backing;
    // mapping it is victim evidence too. Holding the original handle without
    // mapping it is not.
    let thirdSlice = slice(&third, thirdObject, pages: 1, snapshot: false)
    XCTAssertEqual(third.map(thirdSlice, pages: 1, at: base + 32 * page).status, 0)
    let fourthObject = fourth.receive(object, from: &first)
    XCTAssertEqual(fourth.read(fourthObject, count: 1)?.first, 5)
    let fifthObject = fifth.receive(object, from: &first)
    let fifthSnapshot = slice(&fifth, fifthObject, pages: 1, snapshot: true)
    XCTAssertEqual(fifth.map(fifthSnapshot, pages: 1, at: base + 48 * page).status, 0)
    XCTAssertEqual(host.fault(first.process, base), .resume)
    XCTAssertEqual(host.fault(second.process, base + 16 * page), .resume)
    XCTAssertEqual(host.fault(third.process, base + 32 * page), .resume)
    XCTAssertEqual(host.fault(fifth.process, base + 48 * page), .resume)
    guard let firstLeaf = host.translation(first.process, base),
      let secondLeaf = host.translation(second.process, base + 16 * page),
      let thirdLeaf = host.translation(third.process, base + 32 * page),
      let fifthLeaf = host.translation(fifth.process, base + 48 * page)
    else { return XCTFail("the shared mappings did not publish") }
    XCTAssertEqual(firstLeaf.physical, secondLeaf.physical)
    XCTAssertEqual(firstLeaf.physical, thirdLeaf.physical)
    XCTAssertEqual(firstLeaf.physical, fifthLeaf.physical)
    let sourceFrame = Int((firstLeaf.physical - Host.frameBase) / Host.pageSize)

    var victimStorage = [UInt64](repeating: 0, count: 6)
    var terminated: [(addressSpace: UInt64, physicalPage: UInt64)] = []
    var insufficientStorage = [UInt64]()
    let refusedForCapacity = insufficientStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.retireUncorrectableUserFrame(
        sourceFrame, physicalPage: firstLeaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { addressSpace, physicalPage in
          terminated.append((addressSpace, physicalPage))
          return true
        })
    }
    XCTAssertEqual(refusedForCapacity, .insufficientVictimStorage)
    XCTAssertNotNil(host.translation(first.process, base))
    XCTAssertTrue(terminated.isEmpty)
    let retirement = victimStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.retireUncorrectableUserFrame(
        sourceFrame, physicalPage: firstLeaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { addressSpace, physicalPage in
          terminated.append((addressSpace, physicalPage))
          return true
        })
    }
    guard case .retired(let owners, let victims)? = retirement else {
      return XCTFail("uncorrectable user frame was not retired")
    }
    XCTAssertEqual(owners, 2)
    XCTAssertEqual(victims, 4)
    XCTAssertEqual(terminated.count, 4)
    XCTAssertTrue(terminated.allSatisfy { $0.physicalPage == firstLeaf.physical })
    XCTAssertTrue(terminated.contains { $0.addressSpace == (first.process.pointee.initialMap ?? 0) })
    XCTAssertTrue(terminated.contains { $0.addressSpace == (second.process.pointee.initialMap ?? 0) })
    XCTAssertTrue(terminated.contains { $0.addressSpace == (third.process.pointee.initialMap ?? 0) })
    XCTAssertTrue(terminated.contains { $0.addressSpace == (fifth.process.pointee.initialMap ?? 0) })
    XCTAssertFalse(terminated.contains { $0.addressSpace == (fourth.process.pointee.initialMap ?? 0) })

    // Revocation is complete before termination and backing mutation: no
    // processor can keep reading the poisoned frame through either alias.
    XCTAssertNil(host.translation(first.process, base))
    XCTAssertNil(host.translation(second.process, base + 16 * page))
    XCTAssertEqual(host.composition.pointee.objects.healthRetiredFrames(), 1)
    XCTAssertNil(first.read(object, count: 1))
    guard case .exception = host.fault(first.process, base) else {
      return XCTFail("failed backing faulted in again")
    }
    guard case .exception = host.fault(second.process, base + 16 * page) else {
      return XCTFail("failed backing faulted in through the second process")
    }
    guard case .exception = host.fault(third.process, base + 32 * page) else {
      return XCTFail("failed backing faulted in through the shared slice")
    }
    guard case .exception = host.fault(fifth.process, base + 48 * page) else {
      return XCTFail("failed backing faulted in through the snapshot clone")
    }

    let repeatedTerminations = terminated.count
    let repeated = victimStorage.withUnsafeMutableBufferPointer { victims in
      host.memory.pointee.retireUncorrectableUserFrame(
        sourceFrame, physicalPage: firstLeaf.physical,
        victims: victims, translations: host.translations,
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        },
        terminateVictim: { addressSpace, physicalPage in
          terminated.append((addressSpace, physicalPage))
          return true
        })
    }
    XCTAssertEqual(repeated, .alreadyRetired)
    XCTAssertEqual(terminated.count, repeatedTerminations)
  }

}
