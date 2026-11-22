import Foundation
import Testing

@testable import GuestHeap

// The heap is one process-wide instance, as it is in the guest, so these
// tests run one at a time.
@Suite(.serialized) struct GuestHeapTests {
  private func withHeap(bytes: Int, _ body: (UInt, UInt) -> Void) {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
    defer { memory.deallocate() }
    let base = UInt(bitPattern: memory)
    guestHeapInstall(base: base, end: base + UInt(bytes))
    body(base, base + UInt(bytes))
  }

  @Test func blocksAreAlignedDisjointInsideTheRangeAndKeepTheirContents() {
    withHeap(bytes: 1 << 20) { base, end in
      var generator = SystemRandomNumberGenerator()
      var live: [(address: UInt, size: UInt, fill: UInt8)] = []
      for round in 0..<4000 {
        if live.count > 64 || (round % 3 == 2 && !live.isEmpty) {
          let victim = live.remove(at: Int.random(in: 0..<live.count, using: &generator))
          let bytes = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(bitPattern: victim.address), count: Int(victim.size))
          #expect(bytes.allSatisfy { $0 == victim.fill })
          guestHeapRelease(victim.address)
          continue
        }
        let size = UInt.random(in: 1...2048, using: &generator)
        let alignment = UInt(1) << UInt.random(in: 0...12, using: &generator)
        let address = guestHeapAllocate(size: size, alignment: alignment)
        guard address != 0 else { continue }
        #expect(address % alignment == 0)
        #expect(address >= base && address + size <= end)
        for other in live {
          #expect(address + size <= other.address || other.address + other.size <= address)
        }
        let fill = UInt8(truncatingIfNeeded: round)
        UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(bitPattern: address), count: Int(size)
        ).initializeMemory(as: UInt8.self, repeating: fill)
        live.append((address, size, fill))
      }
      for block in live { guestHeapRelease(block.address) }
      #expect(guestHeapLive().blocks == 0)
      #expect(guestHeapLive().bytes == 0)
    }
  }

  @Test func releasedNeighboursCoalesceSoTheWholeRangeIsUsableAgain() {
    withHeap(bytes: 1 << 20) { _, _ in
      // The largest single block the empty heap serves.
      var whole: UInt = 1 << 20
      while whole > 0 {
        let address = guestHeapAllocate(size: whole, alignment: 16)
        if address != 0 {
          guestHeapRelease(address)
          break
        }
        whole -= 16
      }
      #expect(whole > (1 << 20) - 4096)
      // Fragment the range completely, then free in an interleaved order.
      var blocks: [UInt] = []
      while true {
        let address = guestHeapAllocate(size: 200, alignment: 16)
        if address == 0 { break }
        blocks.append(address)
      }
      #expect(guestHeapAllocate(size: whole, alignment: 16) == 0)
      for index in stride(from: 0, to: blocks.count, by: 2) { guestHeapRelease(blocks[index]) }
      #expect(guestHeapAllocate(size: 4096, alignment: 16) == 0)
      for index in stride(from: 1, to: blocks.count, by: 2) { guestHeapRelease(blocks[index]) }
      let again = guestHeapAllocate(size: whole, alignment: 16)
      #expect(again != 0)
      if again != 0 { guestHeapRelease(again) }
      #expect(guestHeapLive().blocks == 0)
    }
  }

  @Test func exhaustionIsRefusedWithoutDisturbingLiveBlocks() {
    withHeap(bytes: 64 * 1024) { _, _ in
      let kept = guestHeapAllocate(size: 1024, alignment: 64)
      #expect(kept != 0)
      let before = guestHeapLive()
      #expect(guestHeapAllocate(size: 1 << 20, alignment: 16) == 0)
      #expect(GuestHeapTests.equal(guestHeapLive(), before))
      guestHeapRelease(kept)
    }
  }

  // The cases allocate and free in stack order with a handful of long-lived
  // blocks. That pattern must not cost more as the heap or the number of
  // live blocks grows: the same churn is timed with 1,000 and with 100,000
  // long-lived blocks behind it.
  @Test func churnCostDoesNotGrowWithTheNumberOfLiveBlocks() {
    func churn(liveBlocks: Int) -> Double {
      var seconds = 0.0
      withHeap(bytes: 256 << 20) { _, _ in
        var held: [UInt] = []
        held.reserveCapacity(liveBlocks)
        for _ in 0..<liveBlocks { held.append(guestHeapAllocate(size: 64, alignment: 16)) }
        #expect(!held.contains(0))
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<200_000 {
          let first = guestHeapAllocate(size: 4096, alignment: 16)
          let second = guestHeapAllocate(size: 128, alignment: 64)
          guestHeapRelease(second)
          guestHeapRelease(first)
        }
        let elapsed = clock.now - start
        seconds =
          Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        for address in held { guestHeapRelease(address) }
      }
      return seconds
    }
    _ = churn(liveBlocks: 1000)
    let small = churn(liveBlocks: 1000)
    let large = churn(liveBlocks: 100_000)
    print("guest heap churn: \(small * 1e9 / 400_000) ns/op with 1,000 live blocks, \(large * 1e9 / 400_000) ns/op with 100,000")
    #expect(large < small * 8 + 0.05)
  }
}

extension GuestHeapTests {
  fileprivate static func equal(_ a: (blocks: UInt, bytes: UInt), _ b: (blocks: UInt, bytes: UInt)) -> Bool {
    a.blocks == b.blocks && a.bytes == b.bytes
  }
}
