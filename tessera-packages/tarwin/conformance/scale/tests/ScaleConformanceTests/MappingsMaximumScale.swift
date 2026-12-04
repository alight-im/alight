import TarwinMM
import Testing

// Tarwin §34 massive-scale conformance over §32's maximum mapping
// population: the full 1,048,576 mappings of one process sustained at once,
// lookup exact across the population, unmap/remap reuse correct, refusal at
// the exact boundary clean. Host component evidence; the on-target
// acceptance keys still require execution on Tarwin.

private func withMaximumMemoryObject<T>(
  _ body: (borrowing MemoryObjectSpace, MemoryObjectHandle) -> T
) -> T {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  return objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard
          let memory = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("memory object setup refused")
          fatalError("memory object setup refused")
        }
        return body(memory, object)
      }
    }
  }
}

@Test func maximumMappingPopulationSustainedInOneSpace() {
  // §32's mappings-per-process maximum: 1,048,576 live mappings in one user
  // address space at once.
  let mappingCount = 1_048_576
  withMaximumMemoryObject { memory, object in
    var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 4)
    var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: mappingCount)
    reservationSlots.withUnsafeMutableBufferPointer { reservations in
      mappingSlots.withUnsafeMutableBufferPointer { mappings in
        var addressIndex = UserAddressSpaceIndex()
        guard
          let space = UserAddressSpace(
            mappings: mappings, reservations: reservations, index: &addressIndex,
            architecture: .x64, userBits: 47)
        else {
          Issue.record("address space setup refused")
          return
        }
        // One page per mapping, packed from 2^42 upward: the whole
        // population spans 4 GiB inside the 47-bit user region.
        let dynamicBase = UInt64(1) << 42
        var mapped = 0
        for i in 0..<mappingCount {
          guard
            space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: dynamicBase + UInt64(i) * 4096,
              protection: .readWrite, writeRight: true, executeRight: false) != nil
          else { break }
          mapped += 1
        }
        #expect(mapped == mappingCount)
        // Full: the next mapping is refused even at a free address, without
        // disturbing the population.
        let overflow = space.map(
          space: memory, object: object, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: dynamicBase + UInt64(mappingCount) * 4096,
          protection: .readWrite, writeRight: true, executeRight: false)
        #expect(overflow == nil)
        // Lookup is exact across the whole population: sample every 4,097th
        // mapping plus the first and last.
        var resolved = 0
        var samples = 0
        var index = 0
        while index < mappingCount {
          if space.lookup(dynamicBase + UInt64(index) * 4096, write: true, execute: false) != nil {
            resolved += 1
          }
          samples += 1
          index += 4_097
        }
        #expect(resolved == samples)
        #expect(space.lookup(dynamicBase, write: true, execute: false) != nil)
        #expect(
          space.lookup(
            dynamicBase + UInt64(mappingCount - 1) * 4096, write: true, execute: false) != nil)
        // A read-only lookup against a read-write mapping still resolves,
        // and an execute lookup does not.
        #expect(space.lookup(dynamicBase, write: false, execute: false) != nil)
        #expect(space.lookup(dynamicBase, write: false, execute: true) == nil)
        // Unmap every fourth mapping: survivors resolve, vacated bases do
        // not, and the space accepts exactly the vacated count back.
        var vacated = [UInt64]()
        vacated.reserveCapacity(mappingCount / 4)
        for i in stride(from: 0, to: mappingCount, by: 4) {
          let base = dynamicBase + UInt64(i) * 4096
          let wasUnmapped = space.unmap(base: base)
          #expect(wasUnmapped)
          vacated.append(base)
        }
        var survivorsResolve = 0
        var survivorSamples = 0
        for i in stride(from: 2, to: 8_192, by: 4) {
          if space.lookup(dynamicBase + UInt64(i) * 4096, write: true, execute: false) != nil {
            survivorsResolve += 1
          }
          survivorSamples += 1
        }
        #expect(survivorsResolve == survivorSamples)
        for base in vacated.prefix(256) {
          #expect(space.lookup(base, write: true, execute: false) == nil)
        }
        var remapped = 0
        for base in vacated {
          guard
            space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: base,
              protection: .readWrite, writeRight: true, executeRight: false) != nil
          else { break }
          remapped += 1
        }
        #expect(remapped == vacated.count)
        // Full again: refusal is clean at the exact boundary.
        let overflowAgain = space.map(
          space: memory, object: object, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: dynamicBase + UInt64(mappingCount) * 4096,
          protection: .readWrite, writeRight: true, executeRight: false)
        #expect(overflowAgain == nil)
      }
    }
  }
}
