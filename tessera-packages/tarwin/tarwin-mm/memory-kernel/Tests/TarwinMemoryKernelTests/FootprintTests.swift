import Foundation
import TarwinABI
import TarwinMM
import TarwinObject
import TarwinSyscall
import XCTest

@testable import TarwinMemoryKernel

/// The stored memory footprint of each address space (Tarwin section
/// 13.13): after every operation it is what a walk over every page the
/// address space maps (`UserAddressSpace.processFootprint`) finds.
final class FootprintTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  /// The complete footprint the memory space keeps for `client`'s address
  /// space: object memory plus the page tables charged to the process.
  private func total(_ host: Host, _ client: Client) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    return host.memory.pointee.serialized { host.memory.pointee.footprintBytes(ofAddressSpace: map) }
      ?? nil
  }

  /// The object-memory terms of `client`'s footprint. These are the terms
  /// `walked` reconstructs by visiting mappings; the translation-table term
  /// is exercised separately because the walk's `kernelBytes` input is the
  /// composition's means of adding it.
  private func stored(_ host: Host, _ client: Client) -> UInt64? {
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map),
      let total = total(host, client)
    else { return nil }
    let tables = host.translations.tableBytes(slot: slot)
    let objectMemory = total.subtractingReportingOverflow(tables)
    return objectMemory.overflow ? nil : objectMemory.partialValue
  }

  /// The footprint a walk over every mapped page of `client` finds.
  private func walked(_ host: Host, _ client: Client) -> UInt64? {
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map)
    else { return nil }
    let slots = UnsafeMutableBufferPointer<CompressedFootprintSlot>.allocate(capacity: 64)
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 64)
    slots.initialize(repeating: CompressedFootprintSlot())
    buckets.initialize(repeating: -1)
    defer {
      slots.deallocate()
      buckets.deallocate()
    }
    var set = CompressedFootprintSet(slots: slots, buckets: buckets)!
    let found: ProcessFootprint?? = host.memory.pointee.serialized {
      host.memory.pointee.withAddressSpace(slot) {
        $0.processFootprint(
          objects: host.composition.pointee.objects, compressedDeduplication: &set, gpuBytes: 0,
          kernelBytes: 0)
      }
    }
    guard let footprint = found ?? nil else { return nil }
    return footprint.residentPrivateBytes + footprint.compressedStoredBytes
  }

  private func agree(
    _ host: Host, _ clients: Client..., file: StaticString = #filePath, line: UInt = #line
  ) {
    for client in clients {
      let kept = stored(host, client)
      XCTAssertNotNil(kept, file: file, line: line)
      XCTAssertEqual(kept, walked(host, client), file: file, line: line)
    }
  }

  func testPageTablesAreChargedAndTheirChangesAreReported() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map)
    else { return XCTFail("the process has no address space") }
    let rootTables = host.translations.tableBytes(slot: slot)
    XCTAssertGreaterThan(rootTables, 0)
    XCTAssertEqual(total(host, client), rootTables)

    // The attachment itself is a footprint change: the first Memory call
    // carries the process's initial page-table charge to the machine.
    let object = client.create(pages: 1).first
    XCTAssertEqual(host.reportedFootprint(client.process), rootTables)

    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    let faultTables = host.translations.tableBytes(slot: slot)
    XCTAssertGreaterThan(faultTables, rootTables)
    XCTAssertEqual(total(host, client), faultTables + page)
    var told: [UInt64: UInt64] = [:]
    host.memory.pointee.takeFootprintChanges { _, name, bytes in told[name] = bytes }
    XCTAssertEqual(told[map], total(host, client))

    // Removing the last translation empties the intermediate tables. The
    // footprint falls by both the resident page and the table storage the
    // revocation returned, rather than keeping the high-water mark.
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    let emptyTables = host.translations.tableBytes(slot: slot)
    XCTAssertLessThan(emptyTables, faultTables)
    XCTAssertEqual(total(host, client), emptyTables)
    XCTAssertEqual(host.reportedFootprint(client.process), emptyTables)
  }

  func testAPageCountsOnceItHasAFrame() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 4).first
    XCTAssertEqual(client.map(object, pages: 4, at: base).status, 0)
    // Mapped and untouched: nothing is resident.
    XCTAssertEqual(stored(host, client), 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    let one = stored(host, client) ?? 0
    XCTAssertGreaterThan(one, 0)
    XCTAssertEqual(host.fault(client.process, base + 2 * page, .write), .resume)
    XCTAssertEqual(stored(host, client), 2 * one)
    // A second fault on a page that has its frame adds nothing.
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertEqual(stored(host, client), 2 * one)
    agree(host, client)
  }

  func testMappingAnObjectChargesWhatItAlreadyHolds() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 4).first
    XCTAssertEqual(client.write(object, [1]), 0)
    XCTAssertEqual(client.write(object, offset: 3 * page, [2]), 0)
    // Pages nobody maps are in nobody's footprint.
    XCTAssertEqual(stored(host, client), 0)
    XCTAssertEqual(client.map(object, pages: 4, at: base).status, 0)
    let both = stored(host, client) ?? 0
    XCTAssertGreaterThan(both, 0)
    agree(host, client)
    // Unmapping one of the two pages that hold a frame leaves the other.
    XCTAssertEqual(client.unmap(base + 3 * page, pages: 1), 0)
    XCTAssertEqual(stored(host, client), both / 2)
    agree(host, client)
    // Unmapping pages without frames changes nothing.
    XCTAssertEqual(client.unmap(base + page, pages: 2), 0)
    XCTAssertEqual(stored(host, client), both / 2)
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    XCTAssertEqual(stored(host, client), 0)
  }

  func testAPageMappedTwiceInOneProcessCountsOnce() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.write(object, [1]), 0)
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    let once = stored(host, client) ?? 0
    XCTAssertGreaterThan(once, 0)
    let again = client.map(object, pages: 1, at: base + 16 * page)
    XCTAssertEqual(again.status, 0)
    XCTAssertEqual(stored(host, client), once)
    agree(host, client)
    // A page that gets its frame while mapped twice counts once as well.
    XCTAssertEqual(host.fault(client.process, base + page, .write), .resume)
    XCTAssertEqual(stored(host, client), 2 * once)
    // The page stays charged while either mapping remains.
    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    XCTAssertEqual(stored(host, client), 2 * once)
    XCTAssertEqual(client.unmap(again.first, pages: 1), 0)
    XCTAssertEqual(stored(host, client), once)
    agree(host, client)
  }

  func testAPageMappedThroughAnObjectAndASliceOfItCountsOnce() {
    let host = Host()
    var client = Client(host)
    var other = Client(host)
    let object = client.create(pages: 4).first
    XCTAssertEqual(client.write(object, offset: page, [1]), 0)
    let slice = client.memory.call(TarwinCall.memorySlice, [object, page, 2 * page, 0])
    XCTAssertEqual(slice.status, 0)
    XCTAssertEqual(client.map(object, pages: 4, at: base).status, 0)
    let once = stored(host, client) ?? 0
    XCTAssertGreaterThan(once, 0)
    XCTAssertEqual(client.map(slice.first, pages: 2, at: base + 16 * page).status, 0)
    XCTAssertEqual(stored(host, client), once)
    // Another process that maps only the slice is charged for its pages.
    let sent = other.receive(slice.first, from: &client)
    XCTAssertEqual(other.map(sent, pages: 2, at: base).status, 0)
    XCTAssertEqual(stored(host, other), once)
    // A page of the object that gets its frame through the slice is
    // charged to every address space that maps it, once each.
    XCTAssertEqual(host.fault(other.process, base + page, .write), .resume)
    XCTAssertEqual(stored(host, other), 2 * once)
    XCTAssertEqual(stored(host, client), 2 * once)
    agree(host, client, other)
    XCTAssertEqual(client.unmap(base, pages: 4), 0)
    XCTAssertEqual(stored(host, client), 2 * once)
    XCTAssertEqual(client.unmap(base + 16 * page, pages: 2), 0)
    XCTAssertEqual(stored(host, client), 0)
    agree(host, client, other)
  }

  func testAFrameTwoObjectsShareIsNobodysPrivateMemory() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    let whole = stored(host, first) ?? 0
    XCTAssertGreaterThan(whole, 0)
    // A private mapping shares the frame until one side writes.
    XCTAssertEqual(
      second.map(shared, pages: 1, at: base, options: MemoryCallConstants.mapPrivate).status, 0)
    XCTAssertEqual(stored(host, first), 0)
    XCTAssertEqual(stored(host, second), 0)
    agree(host, first, second)
    XCTAssertEqual(host.fault(second.process, base, .write), .resume)
    // Each side holds a frame of its own now.
    XCTAssertEqual(stored(host, first), whole)
    XCTAssertEqual(stored(host, second), whole)
    agree(host, first, second)
    XCTAssertEqual(second.unmap(base, pages: 1), 0)
    host.tick()
    XCTAssertEqual(stored(host, second), 0)
    XCTAssertEqual(stored(host, first), whole)
    agree(host, first, second)
  }

  func testACompressedPageCountsAtItsStoredSize() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    let resident = stored(host, client) ?? 0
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
    // A page of one word compresses: the process is charged less, not
    // nothing.
    let compressed = stored(host, client) ?? 0
    XCTAssertGreaterThan(compressed, 0)
    XCTAssertLessThan(compressed, resident)
    agree(host, client)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertEqual(stored(host, client), resident)
    agree(host, client)
  }

  func testDecommittingAPageTakesItOutOfEveryFootprint() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(second.map(shared, pages: 1, at: base).status, 0)
    XCTAssertGreaterThan(stored(host, first) ?? 0, 0)
    XCTAssertEqual(stored(host, first), stored(host, second))
    XCTAssertEqual(first.memory.call(TarwinCall.memoryDecommit, [base, page]).status, 0)
    XCTAssertEqual(stored(host, first), 0)
    XCTAssertEqual(stored(host, second), 0)
    agree(host, first, second)
  }

  func testTheMachineIsToldEachFootprintThatChanged() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 2).first
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 2, at: base).status, 0)
    XCTAssertEqual(host.reportedFootprint(first.process), total(host, first))
    XCTAssertGreaterThan(host.reportedFootprint(first.process) ?? 0, 0)
    // Receiving the object was the second process's first Memory call, so
    // it also carried that process's initial page-table charge.
    XCTAssertEqual(host.reportedFootprint(second.process), total(host, second))
    // A fault changes the footprint outside a call; whoever asks next
    // carries the change to the machine.
    XCTAssertEqual(host.fault(first.process, base + page, .write), .resume)
    var told: [UInt64: UInt64] = [:]
    host.memory.pointee.takeFootprintChanges { _, map, bytes in told[map] = bytes }
    XCTAssertEqual(told.count, 1)
    XCTAssertEqual(first.process.pointee.initialMap.flatMap { told[$0] }, total(host, first))
    // Nothing changed since: nothing is reported twice.
    host.memory.pointee.takeFootprintChanges { _, _, _ in XCTFail("an unchanged footprint was reported") }
    _ = second.create(pages: 1)
    XCTAssertEqual(host.reportedFootprint(second.process), total(host, second))
  }

  func testAnEndedProcesssFootprintGoesWithItsMappings() {
    let host = Host()
    var staying = Client(host)
    var gone = Client(host)
    let object = staying.create(pages: 2).first
    let shared = gone.receive(object, from: &staying)
    XCTAssertEqual(staying.write(object, [5]), 0)
    XCTAssertEqual(staying.map(object, pages: 2, at: base).status, 0)
    XCTAssertEqual(gone.map(shared, pages: 2, at: base).status, 0)
    let own = gone.create(pages: 1).first
    XCTAssertEqual(gone.map(own, pages: 1, at: base + 16 * page).status, 0)
    XCTAssertEqual(host.fault(gone.process, base + 16 * page, .write), .resume)
    let before = stored(host, staying)
    XCTAssertGreaterThan(stored(host, gone) ?? 0, before ?? 0)
    let map = gone.process.pointee.initialMap ?? 0
    gone.exit()
    host.tick()
    var last: UInt64? = nil
    host.memory.pointee.takeFootprintChanges { _, name, bytes in if name == map { last = bytes } }
    // The address space is gone, and so is its name.
    XCTAssertNil(stored(host, gone))
    XCTAssertEqual(stored(host, staying), before)
    agree(host, staying)
    // A process created in its place starts from nothing.
    let next = Client(host)
    XCTAssertEqual(stored(host, next), 0)
    XCTAssertNil(last.flatMap { $0 == 0 ? nil : $0 })
  }

  /// Compresses the one page of `client`'s mapping at `base`.
  private func compress(_ host: Host, _ client: Client) -> Bool {
    for _ in 0..<8 where host.translation(client.process, base) != nil {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
    invalidateDevice: { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }),
        step != .exhausted
      else { return false }
    }
    return host.translation(client.process, base) == nil
  }

  func testACompressedPageACopyStillSharesIsChargedThroughEachObject() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard compress(host, client) else { return XCTFail("the page was not compressed") }
    let one = stored(host, client) ?? 0
    XCTAssertGreaterThan(one, 0)
    // A private copy of the object holds the same compressed block until
    // either side is written (decision MM-223).
    let copy = client.map(object, pages: 1, at: base + 16 * page, options: MemoryCallConstants.mapPrivate)
    XCTAssertEqual(copy.status, 0)
    XCTAssertEqual(stored(host, client), 2 * one)
    XCTAssertEqual(client.unmap(copy.first, pages: 1), 0)
    host.tick()
    XCTAssertEqual(stored(host, client), one)
    agree(host, client)
  }

  /// Every kind of change, in an order nobody chose: the stored footprint
  /// of every process is the walked one after each step.
  func testTheStoredFootprintIsTheWalkedOneAfterEveryStep() {
    var generator = SplitMix(state: 0x7A11_0C0D)
    for round in 0..<8 {
      // The walk charges a compressed block two copies still share once
      // for the process, the stored footprint through each object (decision
      // MM-223): a round either compresses pages or makes copies.
      let copies = round % 2 == 0
      let host = Host(
        objects: 24, pages: 48, pagesPerObject: 4, processes: 3, shares: 128, mappingsPerSpace: 32,
        tableFrames: 256)
      var clients = [Client(host, handles: 64), Client(host, handles: 64), Client(host, handles: 64)]
      // Each process's handles, and the base and page count of its mappings.
      var names: [[UInt64]] = [[], [], []]
      var mapped: [[(base: UInt64, pages: UInt64)]] = [[], [], []]
      var next: [UInt64] = [base, base, base]
      for step in 0..<400 {
        let who = Int(generator.next() % 3)
        switch generator.next() % 10 {
        case 0:
          let made = clients[who].create(pages: 1 + generator.next() % 4)
          if made.status == 0 { names[who].append(made.first) }
        case 1 where !names[who].isEmpty:
          let name = names[who][Int(generator.next() % UInt64(names[who].count))]
          _ = clients[who].write(name, offset: (generator.next() % 4) * page, [generator.next()])
        case 2, 3:
          guard !names[who].isEmpty else { break }
          let name = names[who][Int(generator.next() % UInt64(names[who].count))]
          let from = generator.next() % 2
          let count = 1 + generator.next() % 2
          let options =
            copies && generator.next() % 4 == 0 ? MemoryCallConstants.mapPrivate : 0
          let made = clients[who].map(name, from: from, pages: count, at: next[who], options: options)
          if made.status == 0 {
            mapped[who].append((made.first, count))
            next[who] = made.first + 8 * page
          }
        case 4, 5:
          guard !mapped[who].isEmpty else { break }
          let at = mapped[who][Int(generator.next() % UInt64(mapped[who].count))]
          _ = host.fault(
            clients[who].process, at.base + (generator.next() % at.pages) * page,
            generator.next() % 2 == 0 ? .write : .read)
        case 6:
          guard !mapped[who].isEmpty else { break }
          let index = Int(generator.next() % UInt64(mapped[who].count))
          let at = mapped[who][index]
          // Sometimes the whole mapping, sometimes its first page.
          let count = generator.next() % 2 == 0 ? at.pages : 1
          if clients[who].unmap(at.base, pages: count) == 0 {
            if count == at.pages {
              mapped[who].remove(at: index)
            } else {
              mapped[who][index] = (at.base + page, at.pages - 1)
            }
          }
        case 7:
          guard !names[who].isEmpty else { break }
          let name = names[who][Int(generator.next() % UInt64(names[who].count))]
          let other = (who + 1 + Int(generator.next() % 2)) % 3
          if generator.next() % 2 == 0 {
            var sender = clients[who]
            let sent = clients[other].receive(name, from: &sender)
            if sent != 0 { names[other].append(sent) }
          } else {
            let slice = clients[who].memory.call(
              TarwinCall.memorySlice, [name, 0, page, copies ? generator.next() % 2 : 0])
            if slice.status == 0 { names[who].append(slice.first) }
          }
        case 8 where !copies:
          _ = host.memory.pointee.reclaimStep(
            device: .laptop, coldThreshold: .max, translations: host.translations,
    invalidateDevice: { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    })
        case 9:
          if generator.next() % 2 == 0, !mapped[who].isEmpty {
            let at = mapped[who][Int(generator.next() % UInt64(mapped[who].count))]
            _ = clients[who].memory.call(TarwinCall.memoryDecommit, [at.base, page])
          } else if !names[who].isEmpty {
            let index = Int(generator.next() % UInt64(names[who].count))
            clients[who].close(names[who].remove(at: index))
            host.tick()
          }
        default: break
        }
        for client in clients {
          let kept = stored(host, client)
          guard kept != nil, kept == walked(host, client) else {
            return XCTFail(
              "round \(round), step \(step): stored \(String(describing: kept)), walked "
                + "\(String(describing: walked(host, client)))")
          }
        }
      }
    }
  }
}

/// A fixed sequence, so a failure is the same failure on every run.
struct SplitMix {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
    return z ^ z >> 31
  }
}
