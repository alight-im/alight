@testable import TarwinMM
import Testing

private func entry(
  _ base: UInt64, _ length: UInt64, _ kind: PhysicalMemoryMapKind
) -> PhysicalMemoryMapEntry {
  PhysicalMemoryMapEntry(base: base, length: length, kind: kind)
}

private func withArenaBuffer(
  _ count: Int,
  _ body: (UnsafeMutableBufferPointer<PageArena>) -> Void
) {
  var storage = [PageArena](repeating: makeArena(0, pageSize: 4096, usable: 0), count: count)
  storage.withUnsafeMutableBufferPointer { buffer in
    body(buffer)
  }
}

@Test func physicalMemoryMapValidationIsOrderedDisjointTypedAndBounded() {
  let good = [
    entry(0, 4096, .usable),
    entry(4096, 4096, .reserved),
  ]
  good.withUnsafeBufferPointer { entries in
    #expect(validPhysicalMemoryMap(entries))
  }

  let overlapping = [
    entry(0, 8192, .usable),
    entry(4096, 4096, .reserved),
  ]
  overlapping.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }

  let unordered = [
    entry(8192, 4096, .reserved),
    entry(0, 4096, .usable),
  ]
  unordered.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }

  let zeroLength = [entry(0, 0, .usable)]
  zeroLength.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }

  let beyondLimit = [entry(physicalMemoryAddressLimit - 4096, 8192, .usable)]
  beyondLimit.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }
  let atLimit = [entry(physicalMemoryAddressLimit - 4096, 4096, .usable)]
  atLimit.withUnsafeBufferPointer { entries in
    #expect(validPhysicalMemoryMap(entries))
  }

  #expect(PhysicalMemoryMapEntry(base: 0, length: 4096, kindValue: 11) == nil)
  #expect(PhysicalMemoryMapEntry(base: 0, length: 4096, kindValue: 10) != nil)
}

@Test func physicalInventoryMergesUsableFragmentsWithoutCrossingExcludedMemory() {
  let map = [
    entry(4096, 3 * 4096, .usable),
    entry(4 * 4096, 4096, .reserved),
    entry(5 * 4096, 3 * 4096, .usable),
  ]
  map.withUnsafeBufferPointer { entries in
    withArenaBuffer(2) { arenas in
      guard let inventory = carvePhysicalMemoryArenas(
        entries, pageSize: 4096, into: arenas)
      else {
        Issue.record("inventory refused valid map")
        return
      }
      #expect(inventory.arenaCount == 1)
      #expect(inventory.usablePages == 6)
      #expect(inventory.usableBytes == 6 * 4096)
      #expect(arenas[0].base == 0)
      #expect(arenas[0].pageSize == 4096)
      let expected = (UInt64(0b111) << 1) | (UInt64(0b111) << 5)
      #expect(arenas[0].usable == expected)
      #expect(arenas[0].occupied == 0)
    }
  }
}

@Test func physicalInventoryUsesWholeArchitecturePagesAndSplitsLeafBitmaps() {
  // 16 KiB pages: the first usable byte at 8 KiB cannot make page zero
  // usable. The second extent crosses a 1 MiB buddy-leaf boundary and must
  // produce separate bitmaps in the two aligned leaves.
  let map = [
    entry(0x2000, 0x1e000, .usable),
    entry(0xf0000, 0x20000, .usable),
  ]
  map.withUnsafeBufferPointer { entries in
    withArenaBuffer(2) { arenas in
      guard let inventory = carvePhysicalMemoryArenas(
        entries, pageSize: 16384, into: arenas)
      else {
        Issue.record("16 KiB inventory refused valid map")
        return
      }
      #expect(inventory.arenaCount == 2)
      #expect(inventory.usablePages == 15)
      #expect(inventory.usableBytes == 15 * 16384)
      #expect(arenas[0].base == 0)
      #expect(arenas[0].usable == (UInt64(0x7f) << 1) | (UInt64(0xf) << 60))
      #expect(arenas[1].base == 0x100000)
      #expect(arenas[1].usable == 0xf)
    }
  }
}

@Test func physicalInventoryACPIReclaimableRequiresExplicitOwnershipEvidence() {
  let map = [
    entry(0, 4096, .usable),
    entry(4096, 4096, .acpiReclaimable),
    entry(8192, 4096, .usable),
  ]
  map.withUnsafeBufferPointer { entries in
    withArenaBuffer(1) { arenas in
      guard let excluded = carvePhysicalMemoryArenas(
        entries, pageSize: 4096, into: arenas, reclaimACPI: false)
      else {
        Issue.record("inventory without ACPI evidence")
        return
      }
      #expect(excluded.usablePages == 2)
      #expect(arenas[0].usable == 0b101)

      arenas[0] = makeArena(0, pageSize: 4096, usable: 0)
      guard let reclaimed = carvePhysicalMemoryArenas(
        entries, pageSize: 4096, into: arenas, reclaimACPI: true)
      else {
        Issue.record("inventory with ACPI evidence")
        return
      }
      #expect(reclaimed.usablePages == 3)
      #expect(arenas[0].usable == 0b111)
    }
  }
}

@Test func physicalInventoryCapacityFailurePublishesNoPartialLeaf() {
  let map = [
    entry(0, 64 * 4096, .usable),
    entry(64 * 4096, 64 * 4096, .usable),
  ]
  map.withUnsafeBufferPointer { entries in
    withArenaBuffer(1) { arenas in
      arenas[0] = makeArena(0x500000, pageSize: 4096, usable: 0x1234)
      let inventory = carvePhysicalMemoryArenas(entries, pageSize: 4096, into: arenas)
      #expect(inventory == nil)
      #expect(arenas[0].base == 0x500000)
      #expect(arenas[0].usable == 0x1234)
    }
  }
}

@Test func physicalInventoryScalesLinearlyAcrossManyValidatedEntries() {
  var map: [PhysicalMemoryMapEntry] = []
  map.reserveCapacity(2048)
  for i in 0..<2048 {
    let base = UInt64(i) * 4096
    map.append(entry(base, 4096, i % 2 == 0 ? .usable : .reserved))
  }
  map.withUnsafeBufferPointer { entries in
    withArenaBuffer(32) { arenas in
      guard let inventory = carvePhysicalMemoryArenas(
        entries, pageSize: 4096, into: arenas)
      else {
        Issue.record("scaled inventory")
        return
      }
      #expect(inventory.usablePages == 1024)
      #expect(inventory.arenaCount == 32)
      for leaf in 0..<32 {
        var expected: UInt64 = 0
        for page in 0..<64 where page % 2 == 0 {
          expected |= UInt64(1) << page
        }
        #expect(arenas[leaf].usable == expected)
      }
    }
  }
}

@Test func physicalInventoryFeedsPerCPUBuddyWithoutExposingExcludedPages() {
  let map = [
    entry(4096, 3 * 4096, .usable),
    entry(4 * 4096, 4096, .reserved),
    entry(5 * 4096, 3 * 4096, .usable),
  ]
  map.withUnsafeBufferPointer { entries in
    var arenaStorage = [PageArena](repeating: makeArena(0, pageSize: 4096, usable: 0), count: 1)
    var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 1)
    var headStorage = [Int](repeating: -1, count: 14)
    arenaStorage.withUnsafeMutableBufferPointer { arenas in
      guard let inventory = carvePhysicalMemoryArenas(entries, pageSize: 4096, into: arenas),
        inventory.arenaCount == 1
      else {
        Issue.record("inventory")
        return
      }
      assignmentStorage.withUnsafeMutableBufferPointer { assignments in
        headStorage.withUnsafeMutableBufferPointer { heads in
          guard var buddy = PerCPUBuddySet(
            arenas: arenas, assignments: assignments, listHeads: heads,
          cpuAvailability: buddyAvailability(1), cpuCount: 1)
          else {
            Issue.record("buddy setup")
            return
          }
          let assigned = buddy.assign(0, cpu: 0, use: .ordinary)
          #expect(assigned)
          let one = buddy.allocate(cpu: 0, order: 0)
          #expect(one.ok)
          #expect(one.address == 4096)
          let pair = buddy.allocate(cpu: 0, order: 1)
          #expect(pair.ok)
          #expect(pair.address == 8192)
          let pairFreed = buddy.free(address: pair.address, order: 1)
          let oneFreed = buddy.free(address: one.address, order: 0)
          #expect(pairFreed)
          #expect(oneFreed)
          // Page zero and the reserved page were never ownership of the
          // allocator, so forged frees of them must fail closed.
          let zeroFreed = buddy.free(address: 0, order: 0)
          let reservedFreed = buddy.free(address: 4 * 4096, order: 0)
          #expect(!zeroFreed)
          #expect(!reservedFreed)
        }
      }
    }
  }
}
