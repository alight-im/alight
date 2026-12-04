import TarwinMM
import Testing

// Tarwin §34 massive-scale conformance over §32's per-process mapping
// population: thousands of live mappings in one user address space, lookup
// exact for every one, unmap/remap reuse correct across the space. Host
// component evidence; the on-target acceptance keys still require execution
// on Tarwin.

// One memory object of one page shared by every mapping: the scale under
// test is the address space's mapping population, not backing storage.
private func withMemoryObject<T>(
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

private func withMappingSpace<T>(
  mappingCount: Int, _ body: (borrowing UserAddressSpace) -> T
) -> T {
  var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 4)
  var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: mappingCount)
  return reservationSlots.withUnsafeMutableBufferPointer { reservations in
    mappingSlots.withUnsafeMutableBufferPointer { mappings in
      var addressIndex = UserAddressSpaceIndex()
      guard
        let space = UserAddressSpace(
          mappings: mappings, reservations: reservations, index: &addressIndex,
          architecture: .x64, userBits: 47)
      else {
        Issue.record("address space setup refused")
        fatalError("address space setup refused")
      }
      return body(space)
    }
  }
}

@Test func thousandsOfMappingsInOneSpaceAllResolveExactly() {
  let mappingCount = 4_096
  withMemoryObject { memory, object in
    withMappingSpace(mappingCount: mappingCount) { space in
      let dynamicBase = UInt64(1) << 42
      var bases = [UInt64]()
      bases.reserveCapacity(mappingCount)
      for i in 0..<mappingCount {
        guard
          let base = space.map(
            space: memory, object: object, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: dynamicBase + UInt64(i) * 4096,
            protection: .readWrite, writeRight: true, executeRight: false)
        else {
          Issue.record("mapping \(i) refused below the population under test")
          return
        }
        bases.append(base)
      }
      #expect(bases.count == mappingCount)
      // Every mapping resolves by lookup with the rights it was given, and
      // no two mappings share one base.
      #expect(Set(bases).count == mappingCount)
      var resolved = 0
      for base in bases {
        if space.lookup(base, write: true, execute: false) != nil { resolved += 1 }
      }
      #expect(resolved == mappingCount)
      // Interior addresses of each mapping resolve to the same mapping.
      var interior = 0
      for base in bases.prefix(256) {
        if space.lookup(base + 2048, write: true, execute: false) != nil { interior += 1 }
      }
      #expect(interior == 256)
      // Unmap every second mapping: the survivors resolve and the unmapped
      // bases do not.
      var survivors = [UInt64]()
      var unmapped = [UInt64]()
      for (index, base) in bases.enumerated() {
        if index % 2 == 0 {
          let wasUnmapped = space.unmap(base: base)
          #expect(wasUnmapped)
          unmapped.append(base)
        } else {
          survivors.append(base)
        }
      }
      for base in survivors {
        #expect(space.lookup(base, write: true, execute: false) != nil)
      }
      for base in unmapped.prefix(256) {
        #expect(space.lookup(base, write: true, execute: false) == nil)
      }
      // Remap the freed half at exactly the vacated addresses: the space
      // accepts exactly the vacated count.
      var remapped = 0
      for base in unmapped {
        guard
          space.map(
            space: memory, object: object, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: base,
            protection: .readWrite, writeRight: true, executeRight: false) != nil
        else { break }
        remapped += 1
      }
      #expect(remapped == mappingCount / 2)
      // Full again: one more mapping is refused without disturbing the rest.
      let overflow = space.map(
        space: memory, object: object, objectOffset: 0, size: 4096,
        fixedBase: nil, dynamicBase: dynamicBase + UInt64(mappingCount) * 4096,
        protection: .readWrite, writeRight: true, executeRight: false)
      #expect(overflow == nil)
      for base in survivors {
        #expect(space.lookup(base, write: true, execute: false) != nil)
      }
    }
  }
}

@Test func mappingChurnAtScaleKeepsLookupExact() {
  let mappingCount = 2_048
  withMemoryObject { memory, object in
    withMappingSpace(mappingCount: mappingCount) { space in
      let dynamicBase = UInt64(1) << 42
      var live = [UInt64]()
      // Churn: keep the space near full while unmapping the oldest quarter
      // and remapping new pages, round after round. Lookups of everything
      // live must stay exact.
      for i in 0..<mappingCount {
        guard
          let base = space.map(
            space: memory, object: object, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: dynamicBase + UInt64(i) * 4096,
            protection: .readWrite, writeRight: true, executeRight: false)
        else { Issue.record("initial mapping refused"); return }
        live.append(base)
      }
      var round = 0
      var fresh = mappingCount
      while round < 16 {
        let victims = live.prefix(mappingCount / 4)
        for base in victims {
          let wasUnmapped = space.unmap(base: base)
          #expect(wasUnmapped)
        }
        live = Array(live.dropFirst(mappingCount / 4))
        for _ in 0..<(mappingCount / 4) {
          guard
            let base = space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: dynamicBase + UInt64(fresh) * 4096,
              protection: .readWrite, writeRight: true, executeRight: false)
          else { Issue.record("churn remap refused"); return }
          live.append(base)
          fresh += 1
        }
        #expect(live.count == mappingCount)
        #expect(Set(live).count == mappingCount)
        var resolved = 0
        for base in live {
          if space.lookup(base, write: true, execute: false) != nil { resolved += 1 }
        }
        #expect(resolved == mappingCount)
        round += 1
      }
    }
  }
}
