@testable import TarwinMM
import Testing

/// Pager whose cached frames are one physically contiguous, large-page-aligned
/// extent. It gives the memory manager real lease stability evidence rather
/// than a contiguity shortcut.
private struct ContiguousLargePagePager {
  let allocation: UnsafeMutableRawPointer
  let byteCount: Int
  var nextToken: UInt64 = 1
  var leases: [UInt64: UInt64] = [:]

  init(byteCount: Int, alignment: Int) {
    allocation = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
    self.byteCount = byteCount
  }

  mutating func pin(
    object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    guard object == 7, pageSize == 4096, offset % pageSize == 0,
      validBytes <= pageSize, offset + validBytes <= UInt64(byteCount)
    else { return FilePageLease(token: 0, physical: 0) }
    let token = nextToken
    nextToken += 1
    let physical = UInt64(UInt(bitPattern: allocation)) + offset
    leases[token] = physical
    return FilePageLease(token: token, physical: physical)
  }

  mutating func upgrade(_ token: UInt64) -> FilePageLease {
    guard let physical = leases[token] else { return FilePageLease(token: 0, physical: 0) }
    return FilePageLease(token: token, physical: physical)
  }

  mutating func unpin(_ token: UInt64, _ dirty: Bool) {
    _ = dirty
    leases.removeValue(forKey: token)
  }

  func deallocate() { allocation.deallocate() }
}

@Test func addressSpaceRightsFixedReservationsAndGuards() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8192)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 2, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1),
          let code = memory.create(kind: .code, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 4)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64, userBits: 47)
            else {
              Issue.record("space")
              return
            }
            let ordinary = UInt64(1) << 43
            let reserved = space.reserve(base: ordinary, size: 5 * 4096)
            #expect(reserved)
            let guardBeforeReservation = space.map(
              space: memory, object: data, objectOffset: 0, size: 4096,
              fixedBase: ordinary, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false, guardBefore: 4096)
            #expect(guardBeforeReservation == nil)
            let guardAfterReservation = space.map(
              space: memory, object: data, objectOffset: 0, size: 4096,
              fixedBase: ordinary + 4 * 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false, guardAfter: 4096)
            #expect(guardAfterReservation == nil)
            let fixed = space.map(
              space: memory, object: data, objectOffset: 0, size: 4096,
              fixedBase: ordinary + 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false, guardBefore: 4096, guardAfter: 4096)
            #expect(fixed == ordinary + 4096)
            let writeLookup = space.lookup(ordinary + 4096, write: true, execute: false)
            let guardLookup = space.lookup(ordinary, write: false, execute: false)
            let executeLookup = space.lookup(ordinary + 4096, write: false, execute: true)
            #expect(writeLookup != nil)
            #expect(guardLookup == nil)
            #expect(executeLookup == nil)
            let overlappingFixed = space.map(
              space: memory, object: data, objectOffset: 0, size: 4096,
              fixedBase: ordinary + 2 * 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(overlappingFixed == nil)
            let unsealedRX = space.map(
              space: memory, object: code, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: ordinary + 8 * 4096, protection: .readExecute,
              writeRight: true, executeRight: true)
            #expect(unsealedRX == nil)
            let sealed = memory.seal(code)
            #expect(sealed)
            let sealedRX = space.map(
              space: memory, object: code, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: ordinary + 8 * 4096, protection: .readExecute,
              writeRight: true, executeRight: true)
            #expect(sealedRX == ordinary + 8 * 4096)
            let busyUnreserve = space.unreserve(base: ordinary)
            #expect(!busyUnreserve)
            let unmapped = space.unmap(base: ordinary + 4096)
            #expect(unmapped)
            let unreserved = space.unreserve(base: ordinary)
            #expect(unreserved)
          }
        }
      }
    }
  }
}

@Test func drainMappingsVisitsOnlyActiveNodesAndRestoresExactCapacity() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("object space")
          return
        }

        let capacity = 1024
        let population = 128
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: capacity)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else {
              Issue.record("address space")
              return
            }

            // Many aliases of one object stress the distributed reverse-object
            // chain across the AVL teardown order. The provisioned table is
            // eight times the active population; drain must report only the
            // active nodes, not capacity.
            for round in 0..<2 {
              for ordinal in 0..<population {
                let mapped = space.map(
                  space: memory, object: object, objectOffset: 0, size: 4096,
                  fixedBase: nil, dynamicBase: (UInt64(1) << 40) + UInt64(ordinal) * 4096,
                  protection: .read, writeRight: false, executeRight: false)
                #expect(mapped != nil)
              }
              #expect(addressIndex.activeMappings == population)
              var visited: [(MemoryObjectHandle, UInt64)] = []
              space.drainMappings { object, size in
                visited.append((object, size))
              }
              #expect(visited.count == population)
              #expect(visited.allSatisfy { $0.0 == object && $0.1 == 4096 })
              #expect(addressIndex.lastDrainMappingVisits == population)
              #expect(addressIndex.activeMappings == 0)
              #expect(addressIndex.freeMappings == capacity)
              #expect(space.objectMappingProbeCount(object) == 0)
              let drainedObjectMapping = space.objectRangeIsMapped(object, offset: 0, length: 4096)
              #expect(!drainedObjectMapping)
              let drainedLookup = space.lookup(
                (UInt64(1) << 40) + 64 * 4096, write: false, execute: false)
              #expect(drainedLookup == nil)
              #expect(round >= 0)
            }
          }
        }
      }
    }
  }
}

@Test func userFaultCompositionRestoresAndPublishes() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 6)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 3)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 3 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 3, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        // Compressible uniform data, then compress the page out from under
        // the mapping: the fault must restore it transparently.
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x55 }
        let written = memory.write(
          data, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
        #expect(written)

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
        }
        for i in 0..<32 { keyMemory[i] = UInt8(i &+ 1) }
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let swapKey = BootSwapKey(key: keyBuffer) else {
          Issue.record("key")
          return
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 61, storage: poolStorage, slots: slotBuffer)
              else {
                Issue.record("pool")
                return
              }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              defer {
                scratchMemory.deallocate()
                secondScratchMemory.deallocate()
              }
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let secondScratch = UnsafeMutableBufferPointer(
                start: secondScratchMemory, count: 4096)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              var table = TestTable()
              let compressed = memory.compressPage(
                data, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
              #expect(compressed)

              var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 2)
              var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
              mappingSlots.withUnsafeMutableBufferPointer { mappings in
                reservationSlots.withUnsafeMutableBufferPointer { reservations in
                  var addressIndex = UserAddressSpaceIndex()
                  guard let user = UserAddressSpace(
                    mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64,
                    userBits: 47)
                  else {
                    Issue.record("user space")
                    return
                  }
                  let dynamicBase = UInt64(1) << 42
                  guard let base = user.map(
                    space: memory, object: data, objectOffset: 0, size: 4096,
                    fixedBase: nil, dynamicBase: dynamicBase, protection: .readWrite,
                    writeRight: true, executeRight: false)
                  else {
                    Issue.record("map")
                    return
                  }
                  let swapImage = [UInt8](repeating: 0, count: 4096)

                  // A write fault on the compressed page restores it and
                  // publishes writable; the object data survives.
                  let writeFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base, write: true, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  let backing = memory.faultBacking(data, page: 0)
                  #expect(writeFault == .mapWritable && backing == .resident)
                  let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
                  defer { outputMemory.deallocate() }
                  outputMemory[0] = 0
                  let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)
                  let readBack = memory.read(data, offset: 0, into: output)
                  #expect(readBack && outputMemory[0] == 0x55)

                  // A read fault publishes read-only.
                  let readFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base + 128, write: false, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  #expect(readFault == .mapReadOnly)
                  #expect(readFault.cachePolicy == .writeBack)

                  // Cache policy is a live object operation: later fault
                  // publication carries the object's current cache attribute
                  // rather than the policy in force when the mapping record
                  // was created.
                  let uncachedSet = memory.setCachePolicy(data, policy: .uncached)
                  let uncachedFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base, write: false, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  let combiningSet = memory.setCachePolicy(data, policy: .writeCombining)
                  let combiningFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base, write: false, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  #expect(uncachedSet && combiningSet)
                  #expect(uncachedFault.permission == .mapReadOnly)
                  #expect(uncachedFault.cachePolicy == .uncached)
                  #expect(combiningFault.permission == .mapReadOnly)
                  #expect(combiningFault.cachePolicy == .writeCombining)

                  // Unmapped addresses and protection violations are
                  // exceptions; execute faults on read-write data never
                  // publish anything.
                  let unmappedFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base + 8192, write: false, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  let executeFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base, write: false, execute: true,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  #expect(unmappedFault == .exception && executeFault == .exception)

                  guard let shared = memory.sliceShared(data, offset: 0, count: 1),
                    let sharedBase = user.map(
                      space: memory, object: shared, objectOffset: 0, size: 4096,
                      fixedBase: nil, dynamicBase: base + 4096, protection: .readWrite,
                      writeRight: true, executeRight: false)
                  else {
                    Issue.record("shared mapping")
                    return
                  }
                  let sealedWindow = memory.seal(shared)
                  let parentWriteFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: base, write: true, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  #expect(sealedWindow && parentWriteFault == .exception)
                  let sealed = memory.seal(data)
                  #expect(sealed)
                  let sealedWriteFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: sharedBase, write: true, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  let sealedReadFault = swapImage.withUnsafeBufferPointer { image in
                    user.resolveFault(
                      space: memory, address: sharedBase, write: false, execute: false,
                      frameScratch: scratch, compressedPool: &pool,
                      ledger: &ledger, key: swapKey,
                      swapInput: { _ in UnsafeRawBufferPointer(image) },
                      compressedScratch: secondScratch, nonceScratch: nonceScratch)
                  }
                  #expect(sealedWriteFault == .exception)
                  #expect(sealedReadFault.permission == .mapReadOnly)
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func pageSizeMismatchedSpacesNeverMap() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        // 4 KiB object space against a 16 KiB aarch64 address space: one
        // architecture has one page size, so mapping must fail closed. The
        // object extent is exactly 16 KiB, so alignment and extent checks
        // alone would pass; only the page-size consistency guard rejects it.
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 4, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 4)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let user = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .aarch64,
              userBits: 47)
            else {
              Issue.record("user space")
              return
            }
            let mapped = user.map(
              space: memory, object: data, objectOffset: 0, size: 16384,
              fixedBase: nil, dynamicBase: UInt64(1) << 42, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(mapped == nil)
            let destroyed = memory.destroy(data)
            #expect(destroyed)
          }
        }
      }
    }
  }
}

@Test func largePagePromotionRules() {
  let twoMiB = UInt64(2 * 1024 * 1024)
  #expect(canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: twoMiB,
    mappingSize: 2 * twoMiB, largeBase: twoMiB, populatedBytes: twoMiB,
    uniformPermissions: true))
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: twoMiB,
    mappingSize: 2 * twoMiB, largeBase: twoMiB + 4096, populatedBytes: twoMiB,
    uniformPermissions: true))
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: twoMiB,
    mappingSize: 2 * twoMiB, largeBase: twoMiB, populatedBytes: twoMiB - 4096,
    uniformPermissions: true))
  #expect(!canPromoteLargePage(
    architecture: .rv64, kind: .rv64Napot64KiB, mappingBase: 0,
    mappingSize: 65536, largeBase: 0, populatedBytes: 65536,
    uniformPermissions: false))
  #expect(largePageSize(.aarch64, kind: .aarch64Contiguous2MiB) == twoMiB)
  #expect(largePageSize(.rv64, kind: .rv64Napot64KiB) == 65536)
  // §13.2's 64 GiB aarch64 block is a direct-map form, not a transparent
  // user or file-cache promotion candidate. The smaller aarch64 block form
  // remains available when the ordinary population/containment proof passes.
  let directBlock = UInt64(64) * 1024 * 1024 * 1024
  #expect(!canPromoteLargePage(
    architecture: .aarch64, kind: .aarch64Direct64GiB, mappingBase: 0,
    mappingSize: directBlock, largeBase: 0, populatedBytes: directBlock,
    uniformPermissions: true))
  let block32MiB = UInt64(32) * 1024 * 1024
  #expect(canPromoteLargePage(
    architecture: .aarch64, kind: .aarch64Block32MiB, mappingBase: 0,
    mappingSize: block32MiB, largeBase: 0, populatedBytes: block32MiB,
    uniformPermissions: true))
  #expect(randomSlide(30, pageSize: 4096, random: 3) == 3 * 4096)
}

@Test func architectureTranslationWidthsAndKernelHighHalf() {
  #expect(validUserAddressWidth(.aarch64, userBits: 47))
  #expect(!validUserAddressWidth(.aarch64, userBits: 56))
  #expect(validUserAddressWidth(.x64, userBits: 47))
  #expect(validUserAddressWidth(.x64, userBits: 56))
  #expect(validUserAddressWidth(.rv64, userBits: 47))
  #expect(validUserAddressWidth(.rv64, userBits: 56))
  #expect(addressTranslationLevels(.aarch64, userBits: 47) == 4)
  #expect(addressTranslationLevels(.x64, userBits: 47) == 4)
  #expect(addressTranslationLevels(.x64, userBits: 56) == 5)
  #expect(addressTranslationLevels(.rv64, userBits: 56) == 5)
  #expect(addressTranslationLevels(.aarch64, userBits: 56) == nil)

  let kernel47 = UInt64(0) &- (UInt64(1) << 47)
  #expect(kernelAddressRangeContains(.x64, userBits: 47, address: kernel47, length: 4096))
  #expect(!kernelAddressRangeContains(.x64, userBits: 47, address: kernel47 - 4096, length: 4096))
  #expect(!kernelAddressRangeContains(
    .x64, userBits: 47, address: UInt64.max - 2048, length: 4096))
  #expect(!kernelAddressRangeContains(.aarch64, userBits: 56, address: kernel47, length: 4096))
}

@Test func fileCacheLargePagePromotionUsesPinnedLeasePhysicalContiguity() {
  let largeSize = 2 * 1024 * 1024
  let pagesInLarge = 512
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: pagesInLarge)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: pagesInLarge, pageSize: 4096),
          let file = memory.create(
            kind: .file, pages: pagesInLarge, fileObject: 7, fileSize: UInt64(largeSize))
        else {
          Issue.record("file object")
          return
        }
        var pager = ContiguousLargePagePager(byteCount: largeSize, alignment: largeSize)
        defer { pager.deallocate() }
        let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
          pager.pin(
            object: object, offset: offset, validBytes: validBytes, pageSize: pageSize,
            write: write)
        }
        let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
        let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 1)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
        let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer {
          keyMemory.deallocate()
          nonceMemory.deallocate()
          scratchMemory.deallocate()
          secondScratchMemory.deallocate()
        }
        for index in 0..<32 { keyMemory[index] = UInt8(index &+ 1) }
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let swapKey = BootSwapKey(key: keyBuffer) else {
          Issue.record("swap key")
          return
        }
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 93, storage: poolStorage, slots: compressedSlotBuffer)
              else {
                Issue.record("compressed pool")
                return
              }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let secondScratch = UnsafeMutableBufferPointer(
                start: secondScratchMemory, count: 4096)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              let swapImage = [UInt8](repeating: 0, count: 4096)
              let committed = swapImage.withUnsafeBufferPointer { image in
                memory.commit(
                  file, pageRange: 0..<pagesInLarge, frameScratch: scratch,
                  compressedPool: &pool, ledger: &ledger, key: swapKey,
                  swapInput: { _ in UnsafeRawBufferPointer(image) },
                  compressedScratch: secondScratch, nonceScratch: nonceScratch,
                  pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
              }
              #expect(committed)
              let firstFileBacking = memory.faultBacking(file, page: 0)
              let lastFileBacking = memory.faultBacking(file, page: pagesInLarge - 1)
              let leaseContiguous = memory.residentPhysicallyContiguous(
                file, pageRange: 0..<pagesInLarge)
              #expect(firstFileBacking == .resident)
              #expect(lastFileBacking == .resident)
              #expect(leaseContiguous)

              var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
              var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
              mappingSlots.withUnsafeMutableBufferPointer { mappings in
                reservationSlots.withUnsafeMutableBufferPointer { reservations in
                  var addressIndex = UserAddressSpaceIndex()
                  guard let user = UserAddressSpace(
                    mappings: mappings, reservations: reservations, index: &addressIndex,
                    architecture: .x64, userBits: 47)
                  else {
                    Issue.record("address space")
                    return
                  }
                  let largeBase = UInt64(1) << 32
                  let reserved = user.reserve(base: largeBase, size: UInt64(largeSize))
                  let mapped = user.map(
                    space: memory, object: file, objectOffset: 0, size: UInt64(largeSize),
                    fixedBase: largeBase, dynamicBase: largeBase, protection: .read,
                    writeRight: false, executeRight: false)
                  let proof = user.largePagePromotionProof(
                    space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
                  #expect(reserved)
                  #expect(mapped == largeBase)
                  #expect(proof != nil)
                  var translationStorage = [LargePageTranslationSlot](
                    repeating: LargePageTranslationSlot(), count: 1)
                  translationStorage.withUnsafeMutableBufferPointer { translationSlots in
                    var translations = LargePageTranslationTracker(slots: translationSlots)
                    var merged = false
                    if let proof {
                      merged = translations.promote(proof, architecture: .x64)
                    }
                    #expect(merged)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func largePagePromotionComposesPopulationAndMapping() {
  // x64: 2 MiB large page = 512 base pages of 4 KiB.
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 3 * 513)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 514)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 514 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 514 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 513, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 512),
          let blocker = memory.create(kind: .anonymous, pages: 1),
          let interloper = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 3)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let user = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else {
              Issue.record("space")
              return
            }
            let largeTranslationStorage = UnsafeMutablePointer<LargePageTranslationSlot>.allocate(
              capacity: 1)
            defer { largeTranslationStorage.deallocate() }
            var largeTranslations = LargePageTranslationTracker(
              slots: UnsafeMutableBufferPointer(start: largeTranslationStorage, count: 1))

            // Fully populated, exactly one aligned 2 MiB extent: promotion legal.
            // The object occupies aligned frames 0...511 first. The blocker takes
            // frame 512, and the interloper later takes frame zero while the
            // object's front page is decommitted, forcing recommit into frame
            // 513 and fragmenting the otherwise contiguous run.
            let committedAll = memory.commit(object, pageRange: 0..<512)
            let blockerCommitted = memory.commit(blocker, pageRange: 0..<1)
            let largeBase = UInt64(1) << 32
            // §13.4: fixed mappings are allowed only inside a reservation.
            let reservedLarge = user.reserve(base: largeBase, size: 2 * 1024 * 1024)
            let mapped = user.map(
              space: memory, object: object, objectOffset: 0, size: 2 * 1024 * 1024,
              fixedBase: largeBase, dynamicBase: largeBase, protection: .readWrite,
              writeRight: true, executeRight: false)
            let promotedWhenPopulated = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            let populatedProof = user.largePagePromotionProof(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            var mergedWhenPopulated = false
            if let populatedProof {
              mergedWhenPopulated = largeTranslations.promote(
                populatedProof, architecture: .x64)
            }

            // A single decommitted hole anywhere in the extent blocks promotion.
            // The architecture-side composition splits the active large
            // translation before that partial backing mutation can expose a hole.
            var splitBeforeDecommitVisits = 0
            let splitBeforeDecommit = largeTranslations.splitIntersecting(
              base: largeBase + 300 * 4096, length: 4096
            ) { _, _, _ in
              splitBeforeDecommitVisits += 1
            }
            let decommitted = memory.decommit(object, pageRange: 300..<301)
            let promotedWithHole = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            let recommitted = memory.commit(object, pageRange: 300..<301)
            let promotedAfterRecommit = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            let recommitProof = user.largePagePromotionProof(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            var mergedAfterRecommit = false
            if let recommitProof {
              mergedAfterRecommit = largeTranslations.promote(
                recommitProof, architecture: .x64)
            }

            // A one-page mapping can never hold a 2 MiB extent.
            let smallBase = (UInt64(1) << 32) + 4 * 1024 * 1024
            let reservedSmall = user.reserve(base: smallBase, size: 4096)
            let small = user.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: smallBase, dynamicBase: smallBase, protection: .readWrite,
              writeRight: true, executeRight: false)
            let promotedInSmallMapping = user.largePagePromotion(
              space: memory, address: smallBase, kind: .x64Page2MiB)

            // Decommitting logical page zero frees aligned frame zero. The interloper
            // takes it before recommit, so the object's replacement frame is
            // 513: every page is resident but the physical extent is neither
            // aligned nor consecutive. The active large translation is split
            // before this second partial decommit as well.
            var splitBeforeFrontDecommitVisits = 0
            let splitBeforeFrontDecommit = largeTranslations.splitIntersecting(
              base: largeBase, length: 4096
            ) { _, _, _ in
              splitBeforeFrontDecommitVisits += 1
            }
            let frontDecommitted = memory.decommit(object, pageRange: 0..<1)
            let interloperCommitted = memory.commit(interloper, pageRange: 0..<1)
            let frontRecommitted = memory.commit(object, pageRange: 0..<1)
            let promotedWhenPhysicallyFragmented = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)

            #expect(blockerCommitted)
            #expect(committedAll)
            #expect(reservedLarge)
            #expect(mapped == largeBase)
            #expect(promotedWhenPopulated)
            #expect(mergedWhenPopulated)
            #expect(splitBeforeDecommit == 1)
            #expect(splitBeforeDecommitVisits == 1)
            #expect(decommitted)
            #expect(!promotedWithHole)
            #expect(recommitted)
            #expect(promotedAfterRecommit)
            #expect(mergedAfterRecommit)
            #expect(reservedSmall)
            #expect(small == smallBase)
            #expect(!promotedInSmallMapping)
            #expect(splitBeforeFrontDecommit == 1)
            #expect(splitBeforeFrontDecommitVisits == 1)
            #expect(frontDecommitted)
            #expect(interloperCommitted)
            #expect(frontRecommitted)
            #expect(!promotedWhenPhysicallyFragmented)
          }
        }
      }
    }
  }
}

@Test func largePagePromotionRejectsContiguousButMisalignedPhysicalExtent() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 512)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 513)
  var memoryIndex = MemoryObjectSpaceIndex()
  // The contiguous reserve is frames 1...512: one run of 512 consecutive
  // frames that begins one frame past a 512-frame boundary.
  var reserveWords = [UInt64](repeating: 0, count: 9)
  for frame in 1...512 { reserveWords[frame / 64] |= UInt64(1) << UInt64(frame % 64) }
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 513 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        reserveWords.withUnsafeBufferPointer { reserve in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 513 * 4096)
          guard let memory = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex,
            pageCapacity: 512, pageSize: 4096, contiguousReserve: reserve),
            let object = memory.create(kind: .contiguous, pages: 512)
          else {
            Issue.record("objects")
            return
          }
          var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
          var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
          mappingSlots.withUnsafeMutableBufferPointer { mappings in
            reservationSlots.withUnsafeMutableBufferPointer { reservations in
              var addressIndex = UserAddressSpaceIndex()
              guard let user = UserAddressSpace(
                mappings: mappings, reservations: reservations, index: &addressIndex,
                architecture: .x64, userBits: 47)
              else {
                Issue.record("space")
                return
              }
              // Every page is resident and the frames are consecutive, but a
              // 512-frame large extent must begin at a multiple of 512 frames
              // (2 MiB in physical memory).
              let committed = memory.commit(object, pageRange: 0..<512)
              let resident = memory.committedBytes(object, pageRange: 0..<512)
              let largeBase = UInt64(1) << 32
              let reserved = user.reserve(base: largeBase, size: 2 * 1024 * 1024)
              let mapped = user.map(
                space: memory, object: object, objectOffset: 0, size: 2 * 1024 * 1024,
                fixedBase: largeBase, dynamicBase: largeBase, protection: .readWrite,
                writeRight: true, executeRight: false)
              let promoted = user.largePagePromotion(
                space: memory, address: largeBase, kind: .x64Page2MiB)
              #expect(committed)
              #expect(resident == 512 * 4096)
              #expect(reserved)
              #expect(mapped == largeBase)
              #expect(!promoted)
            }
          }
        }
      }
    }
  }
}

@Test func rangeUnmapSplitsProtectsAndQueries() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 16)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 32768, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 32768)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 8, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 8)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 8)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64, userBits: 47)
            else {
              Issue.record("space")
              return
            }
            let base = UInt64(1) << 43
            // One 8-page mapping; punch a 2-page hole out of the middle.
            let mapped = space.map(
              space: memory, object: data, objectOffset: 0, size: 8 * 4096,
              fixedBase: nil, dynamicBase: base, protection: .readWrite, writeRight: true, executeRight: false)
            #expect(mapped == base)
            let hole = space.unmapRange(base: base + 3 * 4096, size: 2 * 4096)
            #expect(hole)
            let inHole = space.queryMapping(base + 3 * 4096)
            #expect(inHole == nil)
            guard let head = space.queryMapping(base) else {
              Issue.record("head")
              return
            }
            #expect(head.base == base && head.size == 3 * 4096 && head.objectOffset == 0)
            guard let tail = space.queryMapping(base + 5 * 4096) else {
              Issue.record("tail")
              return
            }
            #expect(tail.base == base + 5 * 4096 && tail.size == 3 * 4096
              && tail.objectOffset == 5 * 4096)
            // Misaligned and zero-size unmaps are rejected; unmapped ranges
            // unmap successfully as no-ops.
            let misalignedUnmap = space.unmapRange(base: base + 1, size: 4096)
            let zeroUnmap = space.unmapRange(base: base, size: 0)
            let noopUnmap = space.unmapRange(base: base + 3 * 4096, size: 4096)
            #expect(!misalignedUnmap && !zeroUnmap && noopUnmap)
            // Protect the tail fragment read-only; the head keeps write.
            let narrowed = space.protectRange(
              base: base + 6 * 4096, size: 2 * 4096, protection: .read,
              space: memory)
            #expect(narrowed)
            let inner = space.queryMapping(base + 6 * 4096)
            #expect(inner?.protection == .read && inner?.size == 2 * 4096)
            let edge = space.queryMapping(base + 5 * 4096)
            #expect(edge?.protection == .readWrite && edge?.size == 4096)
            // Protect spanning a hole fails without partial mutation.
            let spanning = space.protectRange(
              base: base + 2 * 4096, size: 4 * 4096, protection: .read,
              space: memory)
            #expect(!spanning)
            let headAfter = space.queryMapping(base)
            #expect(headAfter?.protection == .readWrite && headAfter?.size == 3 * 4096)
            // Dynamic placement skips live mappings.
            guard let fit = space.firstFit(size: 4096, floor: base) else {
              Issue.record("fit")
              return
            }
            #expect(fit == base + 3 * 4096)
            #expect(space.queryReservation(base + 3 * 4096) == nil)
          }
        }
      }
    }
  }
}

@Test func spaceAccountingCountsPrivateResidentPagesOnce() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 12)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 4, pageSize: 4096),
          let committedObject = memory.create(kind: .anonymous, pages: 2),
          let lazyObject = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        let precommitted = memory.commit(committedObject, pageRange: 0..<2)
        #expect(precommitted)
        // Deliberately provision a much larger fixed table than the live
        // mapping count. Footprint accounting must visit active AVL nodes,
        // never this capacity's inactive slots.
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 128)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex, architecture: .x64, userBits: 47)
            else {
              Issue.record("space")
              return
            }
            let base = UInt64(1) << 43
            // No mappings: both totals are zero even with a live reservation.
            let reservedArena = space.reserve(base: base, size: 64 * 4096)
            #expect(reservedArena)
            let empty = space.mappedAndResidentBytes(objects: memory)
            #expect(empty.mapped == 0 && empty.resident == 0)
            #expect(addressIndex.lastFootprintMappingVisits == 0)
            // Two mappings: one fully committed, one demand-zero. Guards own
            // no object bytes and never enter the mapped total.
            // Fixed mappings must sit wholly inside the reservation including
            // their guard extents (MM-002): the guard below occupies the
            // reservation's first page, so the mapping base is one page in.
            let first = space.map(
              space: memory, object: committedObject, objectOffset: 0, size: 2 * 4096,
              fixedBase: base + 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false, guardBefore: 4096, guardAfter: 4096)
            #expect(first == base + 4096)
            let second = space.map(
              space: memory, object: lazyObject, objectOffset: 0, size: 4096,
              fixedBase: base + 4 * 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(second == base + 4 * 4096)
            let both = space.mappedAndResidentBytes(objects: memory)
            #expect(both.mapped == 3 * 4096)
            #expect(both.resident == 2 * 4096)
            #expect(addressIndex.lastFootprintMappingVisits == 4)
            // A second mapping of an already-counted object page adds virtual
            // bytes but no additional resident memory inside the same process.
            let partial = space.map(
              space: memory, object: committedObject, objectOffset: 4096, size: 4096,
              fixedBase: base + 6 * 4096, dynamicBase: 0, protection: .read,
              writeRight: true, executeRight: false)
            #expect(partial == base + 6 * 4096)
            let withPartial = space.mappedAndResidentBytes(objects: memory)
            #expect(withPartial.mapped == 4 * 4096)
            #expect(withPartial.resident == 2 * 4096)
            #expect(addressIndex.lastFootprintMappingVisits == 6)
            // Clone sharing makes both committed frames non-private. Destroying
            // the clone restores exclusive ownership without moving the bytes.
            guard let clone = memory.clone(committedObject) else {
              Issue.record("clone")
              return
            }
            let shared = space.mappedAndResidentBytes(objects: memory)
            #expect(shared.mapped == 4 * 4096)
            #expect(shared.resident == 0)
            let destroyedClone = memory.destroy(clone)
            #expect(destroyedClone)
            let exclusiveAgain = space.mappedAndResidentBytes(objects: memory)
            #expect(exclusiveAgain.resident == 2 * 4096)
            // Unmapping shrinks both totals exactly; the surviving duplicate
            // mapping still owns page one of the object window.
            let unmappedHead = space.unmap(base: base + 4096)
            #expect(unmappedHead)
            let afterUnmap = space.mappedAndResidentBytes(objects: memory)
            #expect(afterUnmap.mapped == 2 * 4096)
            #expect(afterUnmap.resident == 4096)
            #expect(addressIndex.lastFootprintMappingVisits == 4)
          }
        }
      }
    }
  }
}

@Test func processFootprintDeduplicatesCompressedBlocksAcrossClonesAndAliases() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 4)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 8)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 2, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 2)
        else {
          Issue.record("memory object space")
          return
        }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = UInt8(i & 3) }
        let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
        let wroteFirst = memory.write(object, offset: 0, from: input)
        let wroteSecond = memory.write(object, offset: 4096, from: input)
        #expect(wroteFirst)
        #expect(wroteSecond)

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { poolSlots in
            guard var pool = CompressedSegment(identity: 91, storage: poolStorage, slots: poolSlots)
            else {
              Issue.record("compressed pool")
              return
            }
            let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { scratchMemory.deallocate() }
            let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
            var table = TestTable()
            let compressedFirst = memory.compressPage(
              object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
            let compressedSecond = memory.compressPage(
              object, page: 1, tagged: false, scratch: scratch, pool: &pool, table: &table)
            #expect(compressedFirst)
            #expect(compressedSecond)
            guard let clone = memory.clone(object, compressedPool: &pool),
              let parentFirst = memory.compressedReference(object, page: 0),
              let parentSecond = memory.compressedReference(object, page: 1),
              let cloneFirst = memory.compressedReference(clone, page: 0),
              let cloneSecond = memory.compressedReference(clone, page: 1)
            else {
              Issue.record("compressed clone")
              return
            }
            #expect(parentFirst == cloneFirst)
            #expect(parentSecond == cloneSecond)
            #expect(parentFirst != parentSecond)

            var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 8)
            var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
            mappingSlots.withUnsafeMutableBufferPointer { mappings in
              reservationSlots.withUnsafeMutableBufferPointer { reservations in
                var addressIndex = UserAddressSpaceIndex()
                guard let addressSpace = UserAddressSpace(
                  mappings: mappings, reservations: reservations, index: &addressIndex,
                  architecture: .x64, userBits: 47)
                else {
                  Issue.record("address space")
                  return
                }
                let base = UInt64(1) << 43
                let reserved = addressSpace.reserve(base: base, size: 32 * 4096)
                #expect(reserved)
                let mappedParent = addressSpace.map(
                  space: memory, object: object, objectOffset: 0, size: 2 * 4096,
                  fixedBase: base, dynamicBase: 0, protection: .readWrite,
                  writeRight: true, executeRight: false)
                let mappedClone = addressSpace.map(
                  space: memory, object: clone, objectOffset: 0, size: 2 * 4096,
                  fixedBase: base + 4 * 4096, dynamicBase: 0, protection: .readWrite,
                  writeRight: true, executeRight: false)
                #expect(mappedParent == base)
                #expect(mappedClone == base + 4 * 4096)

                var dedupSlots = [CompressedFootprintSlot](repeating: CompressedFootprintSlot(), count: 8)
                var dedupBuckets = [Int](repeating: -1, count: 4)
                dedupSlots.withUnsafeMutableBufferPointer { slots in
                  dedupBuckets.withUnsafeMutableBufferPointer { buckets in
                    guard var deduplication = CompressedFootprintSet(slots: slots, buckets: buckets)
                    else {
                      Issue.record("deduplication set")
                      return
                    }
                    let expectedCompressed = parentFirst.storedBytes + parentSecond.storedBytes
                    guard let footprint = addressSpace.processFootprint(
                      objects: memory, compressedDeduplication: &deduplication,
                      gpuBytes: 128, kernelBytes: 64)
                    else {
                      Issue.record("process footprint")
                      return
                    }
                    #expect(footprint.mappedBytes == 4 * 4096)
                    #expect(footprint.residentPrivateBytes == 0)
                    #expect(footprint.compressedStoredBytes == expectedCompressed)
                    #expect(footprint.totalBytes == expectedCompressed + 192)
                    #expect(addressIndex.lastFootprintMappingVisits == 4)
                    #expect(deduplication.liveCount() == 0)
                    #expect(deduplication.lastClearVisits == 2)

                    // Repeating the query reuses the emptied set without a
                    // fixed-capacity reset scan: only the two live compressed
                    // identities of this pass are cleared.
                    let repeated = addressSpace.processFootprint(
                      objects: memory, compressedDeduplication: &deduplication,
                      gpuBytes: 0, kernelBytes: 0)
                    #expect(repeated != nil)
                    #expect(deduplication.lastClearVisits == 2)
                  }
                }

                var smallSlots = [CompressedFootprintSlot](repeating: CompressedFootprintSlot(), count: 1)
                var smallBuckets = [Int](repeating: -1, count: 4)
                smallSlots.withUnsafeMutableBufferPointer { slots in
                  smallBuckets.withUnsafeMutableBufferPointer { buckets in
                    guard var tooSmall = CompressedFootprintSet(slots: slots, buckets: buckets)
                    else {
                      Issue.record("small deduplication set")
                      return
                    }
                    let failed = addressSpace.processFootprint(
                      objects: memory, compressedDeduplication: &tooSmall,
                      gpuBytes: 0, kernelBytes: 0)
                    #expect(failed == nil)
                    #expect(tooSmall.liveCount() == 0)
                    #expect(tooSmall.lastClearVisits == 1)
                  }
                }
              }
            }
            let destroyedClone = memory.destroy(clone, compressedPool: &pool)
            let destroyedObject = memory.destroy(object, compressedPool: &pool)
            #expect(destroyedClone)
            #expect(destroyedObject)
          }
        }
      }
    }
  }
}

@Test func addressSpaceIndexStaysBalancedThroughRandomizedLifecycle() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("object space")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 768)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else {
              Issue.record("address space")
              return
            }
            let count = 768
            let firstBase = UInt64(1) << 43
            func base(_ index: Int) -> UInt64 {
              firstBase + UInt64(index * 3 * 4096)
            }
            var order = Array(0..<count)
            var random: UInt64 = 0x9e37_79b9_7f4a_7c15
            for index in stride(from: count - 1, through: 1, by: -1) {
              random ^= random << 13
              random ^= random >> 7
              random ^= random << 17
              let other = Int(random % UInt64(index + 1))
              order.swapAt(index, other)
            }

            for index in order {
              let mapped = space.map(
                space: memory, object: object, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base(index), protection: .readWrite,
                writeRight: true, executeRight: false)
              #expect(mapped == base(index))
            }
            #expect(addressIndex.activeMappings == count)
            #expect(addressIndex.freeMappings == 0)

            var maximumProbes = 0
            for index in 0..<count {
              let probes = space.lookupProbeCount(base(index) + 128)
              maximumProbes = max(maximumProbes, probes)
              #expect(space.lookup(base(index) + 128, write: true, execute: false) != nil)
            }
            // AVL height for 768 nodes is 11 or less. The bound here leaves
            // implementation slack while proving lookup is unrelated to the
            // former linear scan over every fixed record.
            #expect(maximumProbes <= 20)

            for (removalIndex, index) in order.enumerated() {
              let unmapped = space.unmap(base: base(index))
              #expect(unmapped)
              if removalIndex % 89 == 0, removalIndex + 1 < order.count {
                let survivor = order[removalIndex + 1]
                #expect(space.lookup(base(survivor), write: true, execute: false) != nil)
              }
              #expect(space.lookup(base(index), write: true, execute: false) == nil)
            }
            #expect(addressIndex.activeMappings == 0)
            #expect(addressIndex.freeMappings == count)
          }
        }
      }
    }
  }
}

@Test func objectRangeUsesReverseIndexAcrossSplitsAndScale() {
  let objectCount = 128
  let physicalPages = objectCount + 4
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: physicalPages)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: physicalPages * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: physicalPages * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 4, pageSize: 4096)
        else {
          Issue.record("object space")
          return
        }
        var handles = [MemoryObjectHandle]()
        guard let rootObject = memory.create(kind: .anonymous, pages: 4) else {
          Issue.record("root object")
          return
        }
        handles.append(rootObject)
        for _ in 1..<objectCount {
          guard let object = memory.create(kind: .anonymous, pages: 1) else {
            Issue.record("scaled object")
            return
          }
          handles.append(object)
        }

        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 192)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else {
              Issue.record("address space")
              return
            }
            let firstBase = UInt64(1) << 43
            func base(_ index: Int) -> UInt64 {
              firstBase + UInt64(index * 6 * 4096)
            }
            let rootMapped = space.map(
              space: memory, object: rootObject, objectOffset: 0, size: 4 * 4096,
              fixedBase: nil, dynamicBase: base(0), protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(rootMapped == base(0))
            for index in 1..<objectCount {
              let mapped = space.map(
                space: memory, object: handles[index], objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base(index), protection: .readWrite,
                writeRight: true, executeRight: false)
              #expect(mapped == base(index))
            }

            // Reverse lookup reaches the target object through its exact chain.
            // With one distributed bucket per mapping slot, even this scaled
            // collision chain remains a small constant rather than proportional
            // to the unrelated mappings in the fixed table.
            let target = handles[73]
            let targetMapped = space.objectRangeIsMapped(target, offset: 0, length: 4096)
            let targetOutsideMapped = space.objectRangeIsMapped(target, offset: 4096, length: 4096)
            let targetProbes = space.objectMappingProbeCount(target)
            #expect(targetMapped)
            #expect(!targetOutsideMapped)
            #expect(targetProbes <= 8)

            // Splitting an interior unmap links every surviving fragment into
            // the same object chain. The removed middle page is absent while
            // both edge fragments remain exact object-range evidence.
            let rootHeadInitially = space.objectRangeIsMapped(rootObject, offset: 0, length: 4096)
            let rootTailInitially = space.objectRangeIsMapped(rootObject, offset: 3 * 4096, length: 4096)
            #expect(rootHeadInitially)
            #expect(rootTailInitially)
            let middleUnmapped = space.unmapRange(base: base(0) + 4096, size: 4096)
            #expect(middleUnmapped)
            let rootHeadAfterSplit = space.objectRangeIsMapped(rootObject, offset: 0, length: 4096)
            let rootMiddleAfterSplit = space.objectRangeIsMapped(rootObject, offset: 4096, length: 4096)
            let rootTailHeadAfterSplit = space.objectRangeIsMapped(rootObject, offset: 2 * 4096, length: 4096)
            let rootTailAfterSplit = space.objectRangeIsMapped(rootObject, offset: 3 * 4096, length: 4096)
            #expect(rootHeadAfterSplit)
            #expect(!rootMiddleAfterSplit)
            #expect(rootTailHeadAfterSplit)
            #expect(rootTailAfterSplit)

            // Removal unlinks each fragment: after the head and tail are gone
            // no stale reverse-chain node can make the object look busy.
            let rootHeadUnmapped = space.unmap(base: base(0))
            #expect(rootHeadUnmapped)
            let rootHeadAfterUnmap = space.objectRangeIsMapped(rootObject, offset: 0, length: 4096)
            let rootTailAfterHeadUnmap = space.objectRangeIsMapped(rootObject, offset: 2 * 4096, length: 4096)
            #expect(!rootHeadAfterUnmap)
            #expect(rootTailAfterHeadUnmap)
            let rootTailUnmapped = space.unmapRange(base: base(0) + 2 * 4096, size: 2 * 4096)
            #expect(rootTailUnmapped)
            let rootTailAfterUnmap = space.objectRangeIsMapped(rootObject, offset: 2 * 4096, length: 4096)
            #expect(!rootTailAfterUnmap)
          }
        }
      }
    }
  }
}

@Test func failedPlacementDoesNotConsumeMappingCapacity() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("object space")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 2)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else {
              Issue.record("address space")
              return
            }
            let first = UInt64(1) << 42
            let second = first + 8192
            let initial = space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: first, protection: .readWrite,
              writeRight: true, executeRight: false)
            let collision = space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: first, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(initial == first)
            #expect(collision == nil)
            #expect(addressIndex.freeMappings == 1)
            // The replacement fits only while the collision returned its
            // candidate record to the free index.
            let replacement = space.map(
              space: memory, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: second, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(replacement == second)
            #expect(addressIndex.activeMappings == 2)
            #expect(addressIndex.freeMappings == 0)
          }
        }
      }
    }
  }
}

@Test func reservationIndexSplitsTrimsAndRekeysWithoutScanning() {
  let reservationCount = 512
  var mappingStorage = [MappingRecord](repeating: MappingRecord(), count: 1)
  var reservationStorage = [ReservationRecord](repeating: ReservationRecord(), count: reservationCount)
  mappingStorage.withUnsafeMutableBufferPointer { mappings in
    reservationStorage.withUnsafeMutableBufferPointer { reservations in
      var addressIndex = UserAddressSpaceIndex()
      guard let space = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: &addressIndex,
        architecture: .x64, userBits: 47)
      else {
        Issue.record("reservation index setup")
        return
      }
      let page: UInt64 = 4096
      let root = UInt64(1) << 43

      // A release wholly interior to one reservation splits it into a head
      // and tail. The released hole becomes reservable while both fragments
      // remain overlap-reserved under their exact bases.
      let spanningReserved = space.reserve(base: root, size: 10 * page)
      #expect(spanningReserved)
      let splitReleased = space.unmapAndReleaseRange(base: root + 3 * page, size: 4 * page)
      #expect(splitReleased)
      let holeReserved = space.reserve(base: root + 4 * page, size: 2 * page)
      #expect(holeReserved)
      let holeUnreserved = space.unreserve(base: root + 4 * page)
      #expect(holeUnreserved)
      let headOverlap = space.reserve(base: root + page, size: page)
      let tailOverlap = space.reserve(base: root + 8 * page, size: page)
      #expect(!headOverlap && !tailOverlap)
      let tailUnreserved = space.unreserve(base: root + 7 * page)
      #expect(tailUnreserved)
      let headUnreserved = space.unreserve(base: root)
      #expect(headUnreserved)

      // Partial-edge reservations trim in place, wholly covered reservations
      // disappear, and a partial tail is rekeyed to the release end.
      let first = root + 10 * page
      let second = root + 14 * page
      let third = root + 17 * page
      let firstReserved = space.reserve(base: first, size: 3 * page)
      let secondReserved = space.reserve(base: second, size: 2 * page)
      let thirdReserved = space.reserve(base: third, size: 3 * page)
      #expect(firstReserved && secondReserved && thirdReserved)
      let edgedRelease = space.unmapAndReleaseRange(base: first + 2 * page, size: 6 * page)
      #expect(edgedRelease)
      let secondHoleReserved = space.reserve(base: second, size: 2 * page)
      let firstOverlapReserved = space.reserve(base: first + page, size: page)
      let thirdOverlapReserved = space.reserve(base: third + 2 * page, size: page)
      #expect(secondHoleReserved && !firstOverlapReserved && !thirdOverlapReserved)
      let staleThirdUnreserved = space.unreserve(base: third)
      #expect(!staleThirdUnreserved)
      let firstFragmentUnreserved = space.unreserve(base: first)
      let secondHoleUnreserved = space.unreserve(base: second)
      let thirdRekeyedUnreserved = space.unreserve(base: third + page)
      #expect(firstFragmentUnreserved && secondHoleUnreserved && thirdRekeyedUnreserved)

      // At scale, exact containment is an AVL predecessor/lower-bound proof,
      // not a scan over unrelated reservations. The loose bounds allow hashless
      // tree depth plus both search paths while rejecting linear behavior.
      var probeTotal = 0
      var probeMaximum = 0
      for i in 0..<256 {
        let base = root + 0x1000_000 + UInt64(i) * 2 * page
        let scaledReserved = space.reserve(base: base, size: page)
        #expect(scaledReserved)
      }
      for i in 0..<256 {
        let base = root + 0x1000_000 + UInt64(i) * 2 * page
        let probes = space.reservationContainmentProbeCount(base: base, length: page)
        probeTotal += probes
        probeMaximum = max(probeMaximum, probes)
      }
      #expect(probeTotal < 256 * 24)
      #expect(probeMaximum < 64)
      #expect(addressIndex.activeReservations == 256)
    }
  }
}

/// Kernel-drawn placement (§13.9, MM-191) at scale: every reservation is
/// placed at the first gap at or above its own drawn point, so a space
/// already holding tens of thousands of them still places the next one
/// from its index, inside the ordinary mapping region and clear of the
/// others, and a draw that lands on a taken range moves past exactly it.
@Test func drawnPlacementStaysInItsRegionAndDisjointAtScale() {
  let count = 40_000
  let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 1)
  let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: count)
  let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
  index.initialize(to: UserAddressSpaceIndex())
  defer {
    mappings.deallocate()
    reservations.deallocate()
    index.deallocate()
  }
  guard var space = UserAddressSpace(
    mappings: mappings, reservations: reservations, index: index,
    architecture: .aarch64, userBits: 47)
  else {
    Issue.record("space")
    return
  }
  let page: UInt64 = 16384
  let size = 4 * page
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  var placed: [UInt64] = []
  placed.reserveCapacity(count)
  var repeated = 0
  for round in 0..<count {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    // Every eighth draw repeats an earlier one, so it lands on a taken range.
    let again = round % 8 == 7
    guard let slide = randomSlide(
        requiredRandomEntropy(.heapSpan), pageSize: page, random: state),
      let fit = space.firstFit(
        size: size,
        floor: again ? placed[round / 2] : ordinaryMappingRegionBase + slide,
        ceiling: ordinaryMappingRegionEnd)
    else {
      Issue.record("no fit in round \(round)")
      return
    }
    if again, fit == placed[round / 2] + size { repeated += 1 }
    guard space.reserve(base: fit, size: size) else {
      Issue.record("reserve in round \(round)")
      return
    }
    placed.append(fit)
  }
  placed.sort()
  var disjoint = true
  for i in 1..<placed.count where placed[i] < placed[i - 1] + size { disjoint = false }
  #expect(disjoint)
  #expect(placed.first! >= ordinaryMappingRegionBase)
  #expect(placed.last! + size <= ordinaryMappingRegionEnd)
  // A repeated draw is placed right after the range it met unless an
  // earlier repeat already took that gap.
  #expect(repeated > count / 16)
  // A search that may not leave the region finds nothing beyond its end.
  let beyond = space.firstFit(
    size: size, floor: ordinaryMappingRegionEnd - page, ceiling: ordinaryMappingRegionEnd)
  #expect(beyond == nil)
}

/// §32 "Mappings per process": an address space cannot be given room for more
/// mapping records than one process may hold.
@Test func anAddressSpaceCannotHoldMoreMappingsThanAProcessMay() {
  var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
  reservationSlots.withUnsafeMutableBufferPointer { reservations in
    for (count, admitted) in [(64, true), (maximumMappingsPerProcess + 1, false)] {
      // The refusal precedes any write to the records, so the oversized
      // storage is never touched.
      let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: count)
      defer { mappings.deallocate() }
      var index = UserAddressSpaceIndex()
      let made =
        UserAddressSpace(
          mappings: mappings, reservations: reservations, index: &index,
          architecture: .x64, userBits: 47) != nil
      #expect(made == admitted)
    }
  }
}

/// §32 "Mappings per process" filled to the exact limit. The limit is a
/// storage bound by design, so the evidence this adds over the admission
/// test is that a process can genuinely hold every one of the 1,048,576
/// mappings the section allows — insertion of ascending bases keeps the
/// lookup index balanced, exact-base lookup stays correct across the whole
/// population — and that the mapping one past the limit is the refusal the
/// section promises, rather than corruption or a wrong-base success.
@Test func aProcessHoldsExactlyTheMappingsTheLimitAllows() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 1, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        // The records are the process's whole mapping allowance. Heap
        // storage rather than a Swift array keeps the allocation exact;
        // either way this is the table the section 32 limit sizes.
        let mappingStorage = UnsafeMutableBufferPointer<MappingRecord>.allocate(
          capacity: maximumMappingsPerProcess)
        defer { mappingStorage.deallocate() }
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
        reservationSlots.withUnsafeMutableBufferPointer { reservations in
          var addressIndex = UserAddressSpaceIndex()
          guard let space = UserAddressSpace(
            mappings: mappingStorage, reservations: reservations, index: &addressIndex,
            architecture: .x64, userBits: 47)
          else {
            Issue.record("space")
            return
          }
          // Every mapping covers the same one-page object at its own
          // ascending dynamic base inside the ordinary mapping region:
          // object-relative correctness is not what this fill measures,
          // and one object keeps the object space out of the measurement.
          let firstBase = ordinaryMappingRegionBase
          var placed = 0
          var ascendingBases = true
          var exact = true
          for i in 0..<maximumMappingsPerProcess {
            let base = firstBase + UInt64(i) * 4096
            let mapped = space.map(
              space: memory, object: data, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: base, protection: .read,
              writeRight: false, executeRight: false)
            guard mapped != nil else { break }
            if mapped != base { exact = false }
            if i != 0, let previous = mapped, previous <= firstBase + UInt64(i - 1) * 4096 {
              ascendingBases = false
            }
            placed += 1
          }
          #expect(placed == maximumMappingsPerProcess)
          #expect(exact)
          #expect(ascendingBases)
          #expect(addressIndex.activeMappings == maximumMappingsPerProcess)
          #expect(addressIndex.freeMappings == 0)
          // The mapping one past the limit is resource-exhaustion refusal:
          // the address is free and valid in every other respect, so only
          // the section 32 bound can be what refuses it.
          let beyondLimit = space.map(
            space: memory, object: data, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: firstBase + UInt64(maximumMappingsPerProcess) * 4096,
            protection: .read, writeRight: false, executeRight: false)
          #expect(beyondLimit == nil)
          // Exact-base lookup across the whole population: the first, a
          // middle and the last mapping all resolve to the object their
          // record carries, at protection strength and nowhere else.
          let middle = maximumMappingsPerProcess / 2
          for i in [0, middle, maximumMappingsPerProcess - 1] {
            let base = firstBase + UInt64(i) * 4096
            let hit = space.lookup(base, write: false, execute: false)
            #expect(hit?.base == base)
            #expect(hit?.objectOffset == 0)
            #expect(hit?.protection == .read)
            // The interior byte of the page resolves into the same record.
            let interior = space.lookup(base + 2048, write: false, execute: false)
            #expect(interior?.base == base)
            // A write fault on the read-only mapping resolves to nothing.
            #expect(space.lookup(base, write: true, execute: false) == nil)
          }
          // The gap below the first mapping and the page one past the last
          // resolve to nothing even in a full tree.
          #expect(space.lookup(firstBase - 4096, write: false, execute: false) == nil)
          #expect(
            space.lookup(
              firstBase + UInt64(maximumMappingsPerProcess) * 4096,
              write: false, execute: false) == nil)
          // Removal returns exactly the one record; the freed slot admits
          // exactly one replacement before the limit binds again.
          let middleBase = firstBase + UInt64(middle) * 4096
          let middleUnmapped = space.unmap(base: middleBase)
          #expect(middleUnmapped)
          #expect(addressIndex.freeMappings == 1)
          #expect(space.lookup(middleBase, write: false, execute: false) == nil)
          let replacement = space.map(
            space: memory, object: data, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: middleBase, protection: .read,
            writeRight: false, executeRight: false)
          #expect(replacement == middleBase)
          #expect(addressIndex.freeMappings == 0)
          let stillRefused = space.map(
            space: memory, object: data, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: firstBase + UInt64(maximumMappingsPerProcess) * 4096,
            protection: .read, writeRight: false, executeRight: false)
          #expect(stillRefused == nil)
        }
      }
    }
  }
}
