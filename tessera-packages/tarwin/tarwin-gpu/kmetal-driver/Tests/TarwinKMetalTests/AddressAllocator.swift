import TarwinKMetal
import XCTest

private func withAllocator(
  base: UInt64 = 0x4000_0000_0000, bytes: UInt64 = 1 << 30, granule: UInt64 = 0x1000,
  capacity: Int = 64, _ body: (inout KMetalAddressAllocator) -> Void
) {
  var slots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity)
  slots.withUnsafeMutableBufferPointer { slots in
    guard
      var allocator = KMetalAddressAllocator(
        base: base, bytes: bytes, granuleBytes: granule, slots: slots)
    else { return XCTFail("allocator refused") }
    body(&allocator)
  }
}

/// A deterministic sequence for the churn tests.
private struct Sequence {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 24
  }
}

/// The driver's allocator of a GPU address space (Tarwin.md section 22.1
/// rule 3).
final class KMetalAddressAllocatorTests: XCTestCase {
  func testASpaceThatIsNotWholeGranulesOrWrapsIsRefused() {
    var slots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 4)
    slots.withUnsafeMutableBufferPointer { slots in
      func made(_ base: UInt64, _ bytes: UInt64, _ granule: UInt64) -> Bool {
        KMetalAddressAllocator(base: base, bytes: bytes, granuleBytes: granule, slots: slots)
          != nil
      }
      XCTAssertTrue(made(0x10000, 0x10000, 0x1000))
      XCTAssertFalse(made(0x10800, 0x10000, 0x1000))
      XCTAssertFalse(made(0x10000, 0x10800, 0x1000))
      XCTAssertFalse(made(0x10000, 0, 0x1000))
      XCTAssertFalse(made(0x10000, 0x10000, 0x1800))
      XCTAssertFalse(made(0x10000, 0x10000, 0))
      XCTAssertFalse(made(UInt64.max - 0xfff, 0x2000, 0x1000))
      XCTAssertFalse(
        KMetalAddressAllocator(
          base: 0x10000, bytes: 0x10000, granuleBytes: 0x1000,
          slots: UnsafeMutableBufferPointer(rebasing: slots[0..<0])) != nil)
    }
  }

  func testLiveAllocationsLieInTheSpaceAndShareNoAddress() {
    withAllocator(bytes: 0x10_0000) { allocator in
      var held: [(UInt64, UInt64)] = []
      for request: UInt64 in [1, 0x1000, 0x1001, 0x7fff, 0x2_0000, 0x333] {
        guard let address = allocator.allocate(bytes: request) else { return XCTFail() }
        let size = allocator.bytes(at: address) ?? 0
        XCTAssertGreaterThanOrEqual(size, request)
        XCTAssertEqual(size % allocator.granuleBytes, 0)
        XCTAssertEqual(address % allocator.granuleBytes, 0)
        XCTAssertGreaterThanOrEqual(address, allocator.base)
        XCTAssertLessThanOrEqual(address + size, allocator.base + allocator.bytes)
        for (other, otherSize) in held {
          XCTAssertTrue(address + size <= other || other + otherSize <= address)
        }
        held.append((address, size))
      }
      XCTAssertEqual(allocator.count, held.count)
      XCTAssertNil(allocator.allocate(bytes: 0))
      // Only the address an allocation begins at names it.
      XCTAssertNil(allocator.bytes(at: held[4].0 + 0x1000))
      XCTAssertFalse(allocator.free(held[4].0 + 0x1000) { true })
    }
  }

  func testAnAddressIsReusedOnlyAfterItsTranslationIsGone() {
    withAllocator(bytes: 0x4000) { allocator in
      guard let first = allocator.allocate(bytes: 0x2000),
        let second = allocator.allocate(bytes: 0x2000)
      else { return XCTFail() }
      // The space is full.
      XCTAssertNil(allocator.allocate(bytes: 0x1000))
      // The device may still translate the range: it stays allocated.
      XCTAssertFalse(allocator.free(first) { false })
      XCTAssertEqual(allocator.bytes(at: first), 0x2000)
      XCTAssertNil(allocator.allocate(bytes: 0x1000))
      XCTAssertTrue(allocator.free(first) { true })
      XCTAssertNil(allocator.bytes(at: first))
      XCTAssertFalse(allocator.free(first) { true })
      XCTAssertEqual(allocator.allocate(bytes: 0x2000), first)
      XCTAssertTrue(allocator.free(second) { true })
      XCTAssertTrue(allocator.free(first) { true })
      XCTAssertTrue(allocator.isEmpty)
      // Everything given back: the whole space is one free range again.
      XCTAssertEqual(allocator.allocate(bytes: 0x4000), allocator.base)
    }
  }

  func testARangeIsValidOnlyInsideOneLiveAllocation() {
    withAllocator(bytes: 0x10_0000) { allocator in
      guard let first = allocator.allocate(bytes: 0x3000),
        let second = allocator.allocate(bytes: 0x2000),
        let third = allocator.allocate(bytes: 0x1000)
      else { return XCTFail() }
      XCTAssertEqual(allocator.allocation(holding: first, bytes: 0x3000), first)
      XCTAssertEqual(allocator.allocation(holding: first + 0x2fff, bytes: 1), first)
      XCTAssertEqual(allocator.allocation(holding: second + 0x800, bytes: 0x1800), second)
      // Adjacent allocations are still two: a range across both is refused.
      XCTAssertNil(allocator.allocation(holding: first + 0x2000, bytes: 0x1001))
      XCTAssertNil(allocator.allocation(holding: first, bytes: 0))
      XCTAssertNil(allocator.allocation(holding: third, bytes: 0x1001))
      XCTAssertNil(allocator.allocation(holding: third + 0x1000, bytes: 1))
      XCTAssertNil(allocator.allocation(holding: allocator.base - 1, bytes: 1))
      XCTAssertNil(allocator.allocation(holding: third, bytes: UInt64.max))
      XCTAssertNil(allocator.allocation(holding: UInt64.max, bytes: 2))
      // A freed range validates nothing, its neighbors still do.
      XCTAssertTrue(allocator.free(second) { true })
      XCTAssertNil(allocator.allocation(holding: second, bytes: 1))
      XCTAssertNil(allocator.allocation(holding: second + 0x1fff, bytes: 1))
      XCTAssertEqual(allocator.allocation(holding: third, bytes: 0x1000), third)
      XCTAssertEqual(allocator.allocation(holding: first + 0x2fff, bytes: 1), first)
    }
  }

  func testARequestLargerThanEveryFreeRangeOrWithNoSlotLeftIsRefused() {
    withAllocator(bytes: 0x8000, capacity: 3) { allocator in
      XCTAssertNil(allocator.allocate(bytes: 0x8001))
      guard let low = allocator.allocate(bytes: 0x3000),
        let middle = allocator.allocate(bytes: 0x2000),
        let high = allocator.allocate(bytes: 0x3000)
      else { return XCTFail() }
      XCTAssertTrue(allocator.free(middle) { true })
      // 0x2000 are free, in one range; no larger request fits, and the
      // range is found again whole.
      XCTAssertNil(allocator.allocate(bytes: 0x2001))
      XCTAssertEqual(allocator.allocate(bytes: 0x2000), middle)
      XCTAssertTrue(allocator.free(low) { true })
      XCTAssertTrue(allocator.free(high) { true })
      // Three slots: a fourth allocation has no record.
      XCTAssertNotNil(allocator.allocate(bytes: 0x1000))
      XCTAssertNotNil(allocator.allocate(bytes: 0x1000))
      XCTAssertNil(allocator.allocate(bytes: 0x1000))
    }
  }

  /// Against a sorted list of the held ranges: every answer is the lowest
  /// free range that holds the request, and a refusal means none does.
  func testPlacementAgreesWithASortedListUnderChurn() {
    let space: UInt64 = 1 << 24
    withAllocator(bytes: space, capacity: 600) { allocator in
      var held: [(base: UInt64, bytes: UInt64)] = []
      var sequence = Sequence(state: 0x5eed)
      func expected(_ size: UInt64) -> UInt64? {
        var cursor = allocator.base
        for range in held {
          if range.base - cursor >= size { return cursor }
          cursor = range.base + range.bytes
        }
        return allocator.base + space - cursor >= size ? cursor : nil
      }
      for round in 0..<8000 {
        let roll = sequence.next()
        if held.count < 500, roll % 5 < 3 || held.count < 50 {
          let request = 1 + sequence.next() % (round % 97 == 0 ? 0x10_0000 : 0x1_2000)
          let size = (request + 0xfff) & ~0xfff
          let want = held.count < 600 ? expected(size) : nil
          let got = allocator.allocate(bytes: request)
          XCTAssertEqual(got, want, "round \(round)")
          if let got {
            let at = held.firstIndex { $0.base > got } ?? held.count
            held.insert((got, size), at: at)
          }
        } else if !held.isEmpty {
          let victim = Int(sequence.next() % UInt64(held.count))
          XCTAssertEqual(allocator.bytes(at: held[victim].base), held[victim].bytes)
          // A probe anywhere in the space resolves as the list says.
          let probe = allocator.base + sequence.next() % space
          let length = 1 + sequence.next() % 0x3000
          let holder = held.last { $0.base <= probe }
          let want = holder.flatMap { probe + length <= $0.base + $0.bytes ? $0.base : nil }
          XCTAssertEqual(allocator.allocation(holding: probe, bytes: length), want)
          XCTAssertTrue(allocator.free(held[victim].base) { true })
          held.remove(at: victim)
        }
        XCTAssertEqual(allocator.count, held.count)
      }
      for range in held { XCTAssertTrue(allocator.free(range.base) { true }) }
      XCTAssertEqual(allocator.allocate(bytes: space), allocator.base)
    }
  }
}

/// A GPU address is allocated for every buffer and texture of every client
/// and validated for every command that names one; none of allocating,
/// freeing and validating may cost more with the number of live
/// allocations of the space or with its history.
final class KMetalAddressAllocatorBenchmarkTests: XCTestCase {
  private func cost(live: Int) -> Double {
    var result = 0.0
    withAllocator(bytes: 1 << 44, capacity: live + 8) { allocator in
      var held: [UInt64] = []
      var sequence = Sequence(state: 77)
      for _ in 0..<live {
        guard let address = allocator.allocate(bytes: 0x1000 + sequence.next() % 0x8000)
        else { return XCTFail() }
        held.append(address)
      }
      // Free every other range so that the free ranges are many and small.
      for index in stride(from: 0, to: live, by: 2) {
        guard allocator.free(held[index], invalidated: { true }) else { return XCTFail() }
      }
      var best = UInt64.max
      for _ in 0..<5 {
        let clock = ContinuousClock()
        let start = clock.now
        for index in stride(from: 1, to: live, by: 2).prefix(2000) {
          guard allocator.free(held[index], invalidated: { true }),
            let address = allocator.allocate(bytes: 0x1000 + sequence.next() % 0x8000)
          else { return XCTFail() }
          held[index] = address
          guard allocator.allocation(holding: address + 0x800, bytes: 0x800) == address
          else { return XCTFail() }
        }
        let elapsed = clock.now - start
        best = min(
          best,
          UInt64(elapsed.components.seconds) * 1_000_000_000
            + UInt64(elapsed.components.attoseconds / 1_000_000_000))
      }
      result = Double(best) / 2000
    }
    return result
  }

  func testAllocateAndFreeDoNotGrowWithLiveAllocations() {
    let small = cost(live: 4096)
    let large = cost(live: 262_144)
    print("kmetal address free+allocate+validate: \(small) ns at 4,096 live, \(large) ns at 262,144 live")
    // 64 times the allocations: a scan would cost 64 times as much, the
    // tree a few levels more.
    XCTAssertLessThan(large, small * 6 + 200)
  }
}
