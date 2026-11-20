@testable import TarwinMM
import Testing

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

            // A single decommitted hole anywhere in the extent blocks promotion.
            let decommitted = memory.decommit(object, pageRange: 300..<301)
            let promotedWithHole = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
            let recommitted = memory.commit(object, pageRange: 300..<301)
            let promotedAfterRecommit = user.largePagePromotion(
              space: memory, address: largeBase + 4096, kind: .x64Page2MiB)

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
            // aligned nor consecutive.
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
            #expect(decommitted)
            #expect(!promotedWithHole)
            #expect(recommitted)
            #expect(promotedAfterRecommit)
            #expect(reservedSmall)
            #expect(small == smallBase)
            #expect(!promotedInSmallMapping)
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
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2 * 513)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 513)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 513 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 513 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 513, pageSize: 4096),
          let blocker = memory.create(kind: .anonymous, pages: 1),
          let object = memory.create(kind: .anonymous, pages: 512)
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
            // Frames 1...512 are consecutive, but a 512-frame large extent must
            // begin at a multiple of 512 frames (2 MiB in physical memory).
            let blockerCommitted = memory.commit(blocker, pageRange: 0..<1)
            let committed = memory.commit(object, pageRange: 0..<512)
            let largeBase = UInt64(1) << 32
            let reserved = user.reserve(base: largeBase, size: 2 * 1024 * 1024)
            let mapped = user.map(
              space: memory, object: object, objectOffset: 0, size: 2 * 1024 * 1024,
              fixedBase: largeBase, dynamicBase: largeBase, protection: .readWrite,
              writeRight: true, executeRight: false)
            let promoted = user.largePagePromotion(
              space: memory, address: largeBase, kind: .x64Page2MiB)
            #expect(blockerCommitted)
            #expect(committed)
            #expect(reserved)
            #expect(mapped == largeBase)
            #expect(!promoted)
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
            let base = UInt64(1) << 43
            // No mappings: both totals are zero even with a live reservation.
            let reservedArena = space.reserve(base: base, size: 64 * 4096)
            #expect(reservedArena)
            let empty = space.mappedAndResidentBytes(objects: memory)
            #expect(empty.mapped == 0 && empty.resident == 0)
            // Two mappings: one fully committed, one demand-zero. Guards own
            // no object bytes and never enter the mapped total.
            let first = space.map(
              space: memory, object: committedObject, objectOffset: 0, size: 2 * 4096,
              fixedBase: base, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false, guardBefore: 4096, guardAfter: 4096)
            #expect(first == base)
            let second = space.map(
              space: memory, object: lazyObject, objectOffset: 0, size: 4096,
              fixedBase: base + 4 * 4096, dynamicBase: 0, protection: .readWrite,
              writeRight: true, executeRight: false)
            #expect(second == base + 4 * 4096)
            let both = space.mappedAndResidentBytes(objects: memory)
            #expect(both.mapped == 3 * 4096)
            #expect(both.resident == 2 * 4096)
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
            let unmappedHead = space.unmap(base: base)
            #expect(unmappedHead)
            let afterUnmap = space.mappedAndResidentBytes(objects: memory)
            #expect(afterUnmap.mapped == 2 * 4096)
            #expect(afterUnmap.resident == 4096)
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
