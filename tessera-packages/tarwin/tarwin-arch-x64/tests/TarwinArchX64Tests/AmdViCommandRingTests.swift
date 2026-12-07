import Foundation
import Testing

@testable import TarwinArchX64

@Test func amdViCommandRingPublishesExactRecordsAndPreservesTheEmptySlot() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else {
    Issue.record("valid one-page ring was rejected")
    return
  }
  var cursor = X64AmdViCommandRingCursor(ring: ring)
  #expect(cursor.capacityEntries == 256)
  #expect(cursor.byteCapacity == 4096)
  #expect(cursor.freeRecords == 255)
  #expect(cursor.nextWritableRecordOffset == 0)
  #expect(!cursor.isFull)

  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
  allocation.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  defer { allocation.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: allocation, count: 4096)
  guard let completion = X64AmdViCommand.completionWait(store: 0x1122_3344_5566_7788, at: 0x30_0000)
  else {
    Issue.record("a valid completion-wait command was rejected")
    return
  }
  #expect(completion.writeImage(into: storage, at: 0))
  #expect(cursor.publishWrittenRecord() == 16)
  #expect(cursor.freeRecords == 254)
  guard let written = x64ReadAmdViLogRecord(from: UnsafeRawBufferPointer(storage), at: 0)
  else {
    Issue.record("a complete published command image could not be read")
    return
  }
  #expect(written.low == completion.low)
  #expect(written.high == completion.high)

  var finalTail: UInt64?
  while let offset = cursor.nextWritableRecordOffset {
    #expect(X64AmdViCommand.invalidateAll.writeImage(into: storage, at: offset))
    finalTail = cursor.publishWrittenRecord()
  }
  #expect(finalTail == 4080)
  #expect(cursor.isFull)
  #expect(cursor.nextWritableRecordOffset == nil)
  #expect(cursor.publishWrittenRecord() == nil)

  // Hardware consuming only the first command reopens exactly the final
  // sentinel-adjacent position at 4080, not the position hardware still owns.
  #expect(cursor.observeHead(16) == 1)
  #expect(cursor.nextWritableRecordOffset == 4080)
  #expect(X64AmdViCommand.invalidateAll.writeImage(into: storage, at: 4080))
  #expect(cursor.publishWrittenRecord() == 0)
  #expect(cursor.isFull)

  // Hardware catching up to tail zero is the unambiguous empty state.
  #expect(cursor.observeHead(0) == 255)
  #expect(cursor.nextWritableRecordOffset == 0)
}

@Test func amdViCommandRingRejectsMalformedHeadsWithoutLaunderingProducerState() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else { return }
  var cursor = X64AmdViCommandRingCursor(ring: ring)
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
  defer { allocation.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: allocation, count: 16)
  #expect(X64AmdViCommand.invalidateAll.writeImage(into: storage, at: 0))
  #expect(cursor.publishWrittenRecord() == 16)
  #expect(cursor.observeHead(16) == 255)
  let stateBeforeFault = cursor

  #expect(cursor.observeHead(1) == nil)
  #expect(cursor.observeHead(4096) == nil)
  #expect(cursor.observeHead(.max) == nil)
  #expect(cursor == stateBeforeFault)
  #expect(cursor.observedHeadOffset == 16)
  #expect(cursor.freeRecords == 255)
  #expect(cursor.nextWritableRecordOffset == 16)
}

@Test func amdViCommandRingPublicationCostDoesNotGrowWithCommandHistory() {
  guard let ring = X64AmdViRingBase(physical: 0x20_0000, lengthCode: 8) else { return }
  var cursor = X64AmdViCommandRingCursor(ring: ring)
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
  allocation.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  defer { allocation.deallocate() }
  let storage = UnsafeMutableRawBufferPointer(start: allocation, count: 4096)

  func rounds(_ count: Int) {
    var remaining = count
    while remaining != 0 {
      if cursor.isFull {
        _ = cursor.observeHead(cursor.softwareTailOffset)
      }
      guard let offset = cursor.nextWritableRecordOffset else { continue }
      _ = X64AmdViCommand.invalidateAll.writeImage(into: storage, at: offset)
      _ = cursor.publishWrittenRecord()
      remaining -= 1
    }
  }

  rounds(4096)
  let early = ContinuousClock().measure { rounds(2048) }
  rounds(131072)
  let late = ContinuousClock().measure { rounds(2048) }
  #expect(late < early * 8 + .milliseconds(5))
}
