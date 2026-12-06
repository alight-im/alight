import Testing

@testable import TarwinArchX64

private func queuedIotlbParity(
  granularity: X64IotlbGranularity, domain: UInt16, maxDomain: UInt16,
  iova: UInt64, addressMask: UInt64
) -> Bool {
  let queued = x64VtdQueuedIotlbInvalidation(
    granularity: granularity, domain: domain, maxDomain: maxDomain,
    iova: iova, addressMask: addressMask)
  let register = x64IotlbInvalidation(
    granularity: granularity, domain: domain, maxDomain: maxDomain,
    iova: iova, addressMask: addressMask)
  return (queued != nil) == (register != nil)
}

@Test func queuedContextInvalidationSelectsExactlyOneScope() throws {
  let source = try #require(X64VtdSourceID(bus: 4, device: 3, function: 0))
  let global = try #require(x64VtdQueuedContextInvalidation(
    granularity: .global, domain: 0, maxDomain: 255))
  #expect(global.low & 0xf == 1)
  #expect(global.high == 0)

  let domain = try #require(x64VtdQueuedContextInvalidation(
    granularity: .domainSelective, domain: 9, maxDomain: 15))
  #expect((domain.low >> 16) & 0xffff == 9)
  #expect((domain.low >> 4) & 3 == 2)

  let device = try #require(x64VtdQueuedContextInvalidation(
    granularity: .deviceSelective, domain: 9, maxDomain: 15,
    source: source, functionMask: 0))
  #expect((device.low >> 4) & 3 == 3)
  #expect((device.low >> 32) & 0xffff == UInt64(source.rawValue))
  #expect((device.low >> 48) & 3 == 0)

  // A nonzero mask canonically covers a power-of-two-aligned function run;
  // low source bits are not silently ignored.
  let maskedBase = try #require(X64VtdSourceID(bus: 4, device: 3, function: 2))
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .deviceSelective, domain: 9, maxDomain: 15,
    source: maskedBase, functionMask: 1) != nil)
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .deviceSelective, domain: 9, maxDomain: 15,
    source: X64VtdSourceID(rawValue: maskedBase.rawValue | 1), functionMask: 1) == nil)

  #expect(x64VtdQueuedContextInvalidation(
    granularity: .domainSelective, domain: 16, maxDomain: 15) == nil)
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .domainSelective, domain: 0, maxDomain: 15) == nil)
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .global, domain: 1, maxDomain: 15) == nil)
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .domainSelective, domain: 1, maxDomain: 15,
    source: source) == nil)
  #expect(x64VtdQueuedContextInvalidation(
    granularity: .deviceSelective, domain: 1, maxDomain: 15,
    source: source, functionMask: 4) == nil)
}

@Test func queuedIotlbValidationParityWithRegisterFormAcrossScale() {
  var agreements = 0
  for domain: UInt16 in [0, 1, 7, 255, 256] {
    for mask: UInt64 in [0, 1, 3, 8, 9] {
      for page: UInt64 in [0x1000, 0x2000, 0x100000, UInt64(1) << 38] {
        #expect(queuedIotlbParity(
          granularity: .pageSelective, domain: domain, maxDomain: 255,
          iova: page << UInt64(mask), addressMask: mask))
        agreements += 1
      }
    }
  }
  #expect(agreements == 100)
  #expect(queuedIotlbParity(
    granularity: .global, domain: 0, maxDomain: 255, iova: 0, addressMask: 0))
  #expect(queuedIotlbParity(
    granularity: .domainSelective, domain: 1, maxDomain: 255, iova: 0, addressMask: 0))
  // Invalid inputs also agree: both interfaces refuse before machine access.
  #expect(queuedIotlbParity(
    granularity: .domainSelective, domain: 0, maxDomain: 255, iova: 0, addressMask: 0))
}

@Test func queuedIotlbDescriptorCarriesExactDrainDomainAndAddressCoverage() throws {
  let domain = try #require(x64VtdQueuedIotlbInvalidation(
    granularity: .domainSelective, domain: 0x123, maxDomain: 0x1ff))
  #expect(domain.low & 0xf == 2)
  #expect((domain.low >> 4) & 3 == 2)
  #expect(domain.low & (1 << 6) != 0)
  #expect(domain.low & (1 << 7) != 0)
  #expect((domain.low >> 16) & 0xffff == 0x123)
  #expect(domain.high == 0)

  let page = try #require(x64VtdQueuedIotlbInvalidation(
    granularity: .pageSelective, domain: 0x123, maxDomain: 0x1ff,
    iova: 0x400000, addressMask: 2))
  #expect((page.low >> 4) & 3 == 3)
  #expect((page.low >> 16) & 0xffff == 0x123)
  #expect(page.high & ~UInt64(0xfff) == 0x400000)
  #expect(page.high & 0x3f == 2)
  #expect(page.high & (1 << 6) == 0)

  // Coverage that would cross the legacy 39-bit aperture is refused rather
  // than clipped into a lie about what was invalidated.
  #expect(x64VtdQueuedIotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 1,
    iova: (UInt64(1) << 39) - 4096, addressMask: 1) == nil)
  #expect(x64VtdQueuedIotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 1,
    iova: 0x400000, addressMask: 1) != nil)
  #expect(x64VtdQueuedIotlbInvalidation(
    granularity: .pageSelective, domain: 1, maxDomain: 1,
    iova: 0x401000, addressMask: 2) == nil)
}

@Test func invalidationQueueCursorKeepsOneSlotEmptyAndPublishesInOrder() throws {
  var cursor = try #require(X64VtdInvalidationQueueCursor(
    capacity: 256, wideDescriptors: false))
  #expect(cursor.freeEntries == 255)
  #expect(cursor.isEmpty)

  guard let first = cursor.reserve(100) else {
    Issue.record("first reservation")
    return
  }
  #expect(first.firstIndex == 0 && first.firstCount == 100 && !first.wraps)
  #expect(cursor.reserved == 100)
  #expect(cursor.hardwareDrained)
  let firstTail = cursor.commit()
  #expect(firstTail == 1600)
  #expect(cursor.outstanding == 100)
  #expect(cursor.reserved == 0)
  #expect(!cursor.hardwareDrained)

  guard let second = cursor.reserve(155) else {
    Issue.record("second reservation")
    return
  }
  #expect(second.firstIndex == 100 && second.firstCount == 155)
  #expect(cursor.freeEntries == 0)
  let refusedWhenFull = cursor.reserve(1)
  #expect(refusedWhenFull == nil)
  let secondTail = cursor.commit()
  #expect(secondTail == 4080)
  #expect(cursor.outstanding == 255)

  // A byte-inconsistent or out-of-capacity head is malformed machine
  // evidence and leaves every occupancy fact unchanged.
  let misalignedHead = cursor.consumeHead(1)
  let outOfCapacityHead = cursor.consumeHead(4096)
  #expect(misalignedHead == nil)
  #expect(outOfCapacityHead == nil)
  #expect(cursor.outstanding == 255)
  let firstCompletion = cursor.consumeHead(1600)
  #expect(firstCompletion == 100)
  #expect(cursor.outstanding == 155)
  let secondCompletion = cursor.consumeHead(4080)
  #expect(secondCompletion == 155)
  #expect(cursor.hardwareDrained)
}

@Test func invalidationQueueCursorWrapsWithoutLosingOrder() throws {
  var cursor = try #require(X64VtdInvalidationQueueCursor(
    capacity: 256, wideDescriptors: false))
  let initialReservation = cursor.reserve(250)
  #expect(initialReservation != nil)
  let initialTail = cursor.commit()
  #expect(initialTail != nil)
  let initialCompletion = cursor.consumeHead(200 * 16)
  #expect(initialCompletion == 200)

  // Fifty committed positions remain, so only 204 further positions are
  // free. A batch crossing the physical end is split in ring order.
  guard let wrapped = cursor.reserve(204) else {
    Issue.record("wrapped reservation")
    return
  }
  #expect(wrapped.firstIndex == 250)
  #expect(wrapped.firstCount == 6)
  #expect(wrapped.secondIndex == 0)
  #expect(wrapped.secondCount == 198)
  #expect(wrapped.count == 204)
  #expect(wrapped.wraps)
  #expect(cursor.freeEntries == 1)
  let wrappedTail = cursor.commit()
  #expect(wrappedTail == 198 * 16)
  #expect(cursor.outstanding == 254)

  let wrappedCompletion = cursor.consumeHead(198 * 16)
  #expect(wrappedCompletion == 254)
  #expect(cursor.hardwareDrained)
  #expect(cursor.freeEntries == 255)
}

@Test func invalidationQueueCursorDiscardCannotWithdrawCommittedWork() throws {
  var cursor = try #require(X64VtdInvalidationQueueCursor(
    capacity: 256, wideDescriptors: false))
  let committedReservation = cursor.reserve(10)
  #expect(committedReservation != nil)
  let committedTail = cursor.commit()
  #expect(committedTail != nil)
  let uncommittedReservation = cursor.reserve(20)
  #expect(uncommittedReservation != nil)
  #expect(cursor.nextWriteIndex == 30)
  cursor.discardReserved()
  #expect(cursor.reserved == 0)
  #expect(cursor.outstanding == 10)
  #expect(cursor.nextWriteIndex == 10)
  let replacementReservation = cursor.reserve(20)
  #expect(replacementReservation?.firstIndex == 10)
}

@Test func invalidationQueueCursorStaysBoundedUnderContinuousUse() throws {
  var cursor = try #require(X64VtdInvalidationQueueCursor(
    capacity: 256, wideDescriptors: false))
  var batches = 0
  while batches < 20000 {
    let room = min(cursor.freeEntries, 7)
    if room != 0 {
      let batch = cursor.reserve(room)
      #expect(batch?.count == room)
      let tail = cursor.commit()
      #expect(tail != nil)
    } else {
      let head = UInt64(cursor.committedTail) * 16
      let completed = cursor.outstanding
      let consumed = cursor.consumeHead(head)
      #expect(consumed == completed)
    }
    batches += 1
  }
  #expect(batches == 20000)
  #expect(cursor.occupiedEntries < cursor.capacity)
}

@Test func invalidationQueueDescriptorsSerializeAcrossAWrappedBatch() throws {
  var cursor = try #require(X64VtdInvalidationQueueCursor(
    capacity: 256, wideDescriptors: false))
  let almostFullReservation = cursor.reserve(254)
  #expect(almostFullReservation != nil)
  let almostFullTail = cursor.commit()
  #expect(almostFullTail != nil)
  let almostFullCompletion = cursor.consumeHead(250 * 16)
  #expect(almostFullCompletion == 250)
  guard let positions = cursor.reserve(10) else {
    Issue.record("serialization reservation")
    return
  }
  #expect(positions.firstIndex == 254)
  #expect(positions.firstCount == 2)
  #expect(positions.secondCount == 8)

  let ring = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { ring.deallocate() }
  ring.initializeMemory(as: UInt8.self, repeating: 0)
  let descriptor = X64VtdQueuedInvalidationDescriptor.allInterruptEntries

  for offset: UInt32 in 0..<positions.firstCount {
    #expect(x64WriteQueuedInvalidationDescriptor(
      into: ring, descriptor: descriptor,
      index: positions.firstIndex + offset, capacity: cursor.capacity))
  }
  for offset: UInt32 in 0..<positions.secondCount {
    #expect(x64WriteQueuedInvalidationDescriptor(
      into: ring, descriptor: descriptor,
      index: positions.secondIndex + offset, capacity: cursor.capacity))
  }

  // Every reserved position has the descriptor and the holes around the
  // wrapped runs remain untouched.
  for index: UInt32 in [254, 255, 0, 7] {
    #expect(ring.load(fromByteOffset: Int(index) * 16, as: UInt64.self) == descriptor.low)
  }
  #expect(ring.load(fromByteOffset: 8 * 16, as: UInt64.self) == 0)
  #expect(ring.load(fromByteOffset: 253 * 16, as: UInt64.self) == 0)
}
