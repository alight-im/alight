import TarwinMM
import Testing

// Section 14.3: "On CPUs with MTE, the kernel heap is tagged with random
// tags, retagged on free, and checked synchronously." The heap stores each
// tag on the memory through `MemoryTagPlatform`; this model keeps the tags
// the heap stored and decides an access the way the processor does: every
// granule the access touches must carry the pointer's tag, and an untagged
// address is not checked.
private final class TaggedMemoryModel {
  private var granules: [UInt: UInt8] = [:]
  private(set) var stores = 0
  private var draws: [UInt8]
  private var next = 0

  init(draws: [UInt8]) { self.draws = draws }

  func draw() -> UInt8 {
    defer { next += 1 }
    return draws[next % draws.count]
  }

  func store(_ address: UInt, _ length: UInt, _ tag: UInt8) {
    stores += 1
    precondition(address % HeapTags.granuleBytes == 0 && length % HeapTags.granuleBytes == 0 && length > 0)
    precondition(address == HeapTags.untag(address) && tag < 16)
    var granule = address
    while granule < address + length {
      granules[granule] = tag
      granule += HeapTags.granuleBytes
    }
  }

  func accessAllowed(_ pointer: UnsafeMutableRawPointer, offset: UInt = 0, length: UInt) -> Bool {
    let presented = UInt(bitPattern: pointer)
    let address = HeapTags.untag(presented) &+ offset
    if presented == HeapTags.untag(presented) { return true }
    var granule = address & ~(HeapTags.granuleBytes - 1)
    while granule < address + length {
      if (granules[granule] ?? 0) != HeapTags.tagOf(presented) { return false }
      granule += HeapTags.granuleBytes
    }
    return true
  }

  var platform: MemoryTagPlatform { MemoryTagPlatform(draw: draw, store: store) }
}

private func untagged(_ pointer: UnsafeMutableRawPointer) -> UInt {
  HeapTags.untag(UInt(bitPattern: pointer))
}

@Test func aTaggedSlotsMemoryCarriesItsTagAndAFreedPointerFaultsAtOnce() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  let model = TaggedMemoryModel(draws: [5, 6, 9, 11])
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var heap = HeapArena(storage: raw, metadata: meta, policy: .synchronousMTE, tags: model.platform),
      heap.provision(typeID: 77, sizeClass: 32, slots: 2),
      let first = heap.allocate(size: 20, alignment: 16, typeID: 77),
      let second = heap.allocate(size: 20, alignment: 16, typeID: 77)
    else {
      Issue.record("tagged heap setup")
      return
    }
    // Each pointer reaches its own slot, the whole of it, and not the other.
    #expect(model.accessAllowed(first, length: 32) && model.accessAllowed(second, length: 32))
    let reach = untagged(second) &- untagged(first)
    #expect(!model.accessAllowed(first, offset: reach, length: 1))
    #expect(!model.accessAllowed(second, offset: 0 &- reach, length: 1))
    // An access running off the end of the slot into its neighbour faults.
    if untagged(first) < untagged(second) {
      #expect(!model.accessAllowed(first, offset: 24, length: 16))
    }

    // Freed: the pointer faults on use before the slot is given out again.
    let released = heap.free(first)
    #expect(released && !model.accessAllowed(first, length: 1))
    #expect(model.accessAllowed(second, length: 32))

    guard let again = heap.allocate(size: 20, alignment: 16, typeID: 77) else {
      Issue.record("tagged reuse")
      return
    }
    #expect(untagged(again) == untagged(first))
    #expect(model.accessAllowed(again, length: 32) && !model.accessAllowed(first, length: 1))
    // One store when a slot is first given out and one per free: a reused
    // slot already carries its tag.
    #expect(model.stores == 3)
  }
}

@Test func aSlotFirstIssuedThroughThePerCPUCacheIsTaggedInMemory() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var objectStorage = [UInt](repeating: 0, count: 2)
  let model = TaggedMemoryModel(draws: [3, 12, 7, 1])
  slabs.withUnsafeMutableBufferPointer { meta in
    lineStorage.withUnsafeMutableBufferPointer { lines in
      objectStorage.withUnsafeMutableBufferPointer { objects in
        guard var arena = HeapArena(storage: raw, metadata: meta, policy: .synchronousMTE, tags: model.platform),
          var cache = PerCPUCaches(
            lines: lines, objects: objects, cpuCount: 1, linesPerCPU: 1, capacityPerLine: 2),
          arena.provision(typeID: 77, sizeClass: 32, slots: 2),
          let first = arena.allocateCached(size: 20, alignment: 16, typeID: 77, cpu: 0, cache: &cache),
          let second = arena.allocateCached(size: 20, alignment: 16, typeID: 77, cpu: 0, cache: &cache)
        else {
          Issue.record("tagged cache setup")
          return
        }
        #expect(untagged(first) != untagged(second))
        #expect(model.accessAllowed(first, length: 32) && model.accessAllowed(second, length: 32))
        let released = arena.free(first)
        #expect(released && !model.accessAllowed(first, length: 1))
        guard let again = arena.allocateCached(size: 20, alignment: 16, typeID: 77, cpu: 0, cache: &cache)
        else {
          Issue.record("tagged cache reuse")
          return
        }
        #expect(untagged(again) == untagged(first))
        #expect(model.accessAllowed(again, length: 32) && !model.accessAllowed(first, length: 1))
      }
    }
  }
}

@Test func aLargeTaggedPayloadCarriesItsTagAndAFreedPointerFaultsAtOnce() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 160 * 1024, alignment: 4096)
  defer { memory.deallocate() }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 1)
  let model = TaggedMemoryModel(draws: [4, 4, 6])
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let raw = UnsafeMutableRawBufferPointer(start: memory, count: 160 * 1024)
    guard var large = LargeObjectAllocator(
        memory: raw, slots: slots, pageSize: 4096, policy: .synchronousMTE, tags: model.platform),
      let first = large.allocate(size: 65537, alignment: 4096, typeID: 91)
    else {
      Issue.record("tagged large setup")
      return
    }
    // The payload is tagged to the end of its last page; the guard before it
    // is not.
    #expect(model.accessAllowed(first, length: 65537))
    #expect(model.accessAllowed(first, offset: 68 * 1024 - 16, length: 16))
    #expect(!model.accessAllowed(first, offset: 0 &- 16, length: 16))
    let released = large.free(first)
    #expect(released && !model.accessAllowed(first, length: 1))
    guard let again = large.allocate(size: 65537, alignment: 4096, typeID: 91) else {
      Issue.record("tagged large reuse")
      return
    }
    #expect(untagged(again) == untagged(first))
    #expect(model.accessAllowed(again, length: 65537) && !model.accessAllowed(first, length: 1))
    #expect(model.stores == 2)
  }
}

@Test func noAllocationCarriesTheTagOfAnUntaggedAddressOrTheTagItReplaces() {
  // The tag an untagged address carries is 15 in the kernel half and 0 in
  // the user half; a pointer with it would be as unchecked as the heap's own
  // accesses are.
  let halves: [UInt] = [0xffff_8000_1234_0000, 0x0000_0000_1234_0000]
  for address in halves {
    let reserved = HeapTags.tagOf(HeapTags.untag(address))
    for random in UInt8.min...UInt8.max {
      let first = HeapTags.allocationTag(at: address, random: random, replacing: nil)
      #expect(first < 16 && first != reserved)
      if random & 15 != reserved { #expect(first == random & 15) }
      for old in UInt8(0)..<16 {
        let next = HeapTags.allocationTag(at: address, random: random, replacing: old)
        #expect(next < 16 && next != reserved && next != old)
        if random & 15 != reserved && random & 15 != old { #expect(next == random & 15) }
      }
    }
  }

  // Through the heap: whatever the platform draws, the pointer handed out is
  // never an unchecked one, and a free never keeps the tag.
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  let reserved = HeapTags.tagOf(HeapTags.untag(UInt(bitPattern: memory)))
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  let model = TaggedMemoryModel(draws: [reserved, reserved ^ 1, reserved, reserved ^ 1, reserved ^ 1])
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var heap = HeapArena(storage: raw, metadata: meta, policy: .synchronousMTE, tags: model.platform),
      heap.provision(typeID: 5, sizeClass: 16, slots: 1)
    else {
      Issue.record("tagged heap setup")
      return
    }
    var previous: UnsafeMutableRawPointer?
    for _ in 0..<5 {
      guard let object = heap.allocate(size: 16, alignment: 16, typeID: 5) else {
        Issue.record("tagged allocation")
        return
      }
      #expect(UInt(bitPattern: object) != untagged(object))
      #expect(model.accessAllowed(object, length: 16))
      if let previous { #expect(!model.accessAllowed(previous, length: 1)) }
      previous = object
      let released = heap.free(object)
      #expect(released)
    }
  }
}

@Test func aTaggedHeapWithoutThePlatformIsRefused() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 8192)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  slabs.withUnsafeMutableBufferPointer { meta in
    let refused = HeapArena(storage: raw, metadata: meta, policy: .synchronousMTE) == nil
    #expect(refused)
  }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 1)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let refused = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096, policy: .synchronousMTE) == nil
    #expect(refused)
  }
}
