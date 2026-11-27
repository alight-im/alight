import TarwinMM
import Testing

@Test func addressSpaceRightsFixedReservationsAndGuards() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8192)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          pageCapacity: 2, pageSize: 4096),
          let data = memory.create(kind: .anonymous, pages: 1),
          let code = memory.create(kind: .code, pages: 1)
        else {
          Issue.record("objects")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 4)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            guard let space = UserAddressSpace(
              mappings: mappings, reservations: reservations, architecture: .x64, userBits: 47)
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
              executeRight: false, guardBefore: 4096, guardAfter: 4096)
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
              executeRight: false)
            #expect(overlappingFixed == nil)
            let unsealedRX = space.map(
              space: memory, object: code, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: ordinary + 8 * 4096, protection: .readExecute,
              executeRight: true)
            #expect(unsealedRX == nil)
            let sealed = memory.seal(code)
            #expect(sealed)
            let sealedRX = space.map(
              space: memory, object: code, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: ordinary + 8 * 4096, protection: .readExecute,
              executeRight: true)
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
