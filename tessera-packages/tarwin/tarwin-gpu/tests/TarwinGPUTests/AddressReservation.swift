import TarwinGPU
import TarwinObject
import XCTest

/// Runs `body` with a reservation table of `capacity` records for one process.
func withReservations(
  capacity: Int, pageBytes: UInt64 = 16384, granuleBytes: UInt64 = 1 << 21,
  _ body: (inout GpuAddressReservations, ProcessKey) -> Void
) {
  accounting { client, _, _, _, _, _ in
    let storage = UnsafeMutableBufferPointer<GpuAddressReservationRecord>.allocate(
      capacity: capacity)
    storage.initialize(repeating: GpuAddressReservationRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard
      var table = GpuAddressReservations(
        process: client.member, pageBytes: pageBytes, granuleBytes: granuleBytes,
        storage: storage)
    else { return XCTFail("table rejected") }
    body(&table, client.member)
  }
}

final class GpuAddressReservationTests: XCTestCase {
  private let region = gpuAddressReservationRegion
  private var positions: UInt64 { 1 << UInt64(gpuAddressReservationEntropyBits) }

  private struct Generator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      var word = state
      word ^= word >> 33
      word = word &* 0xff51_afd7_ed55_8ccd
      word ^= word >> 33
      return word
    }
  }

  func testEveryDrawnPositionIsDistinctAlignedAndInsideTheRegion() {
    withReservations(capacity: 1) { table, _ in
      let bytes = UInt64(1) << 32
      var seen = Set<UInt64>()
      var lowest = UInt64.max, highest = UInt64(0)
      // Every 4,099th of the 2^24 draws, plus both ends.
      var draws = Array(stride(from: UInt64(0), to: self.positions, by: 4099))
      draws.append(self.positions - 1)
      for draw in draws {
        guard let held = table.reserve(bytes: bytes, randomWord: draw) else {
          return XCTFail("draw \(draw) refused")
        }
        XCTAssertGreaterThanOrEqual(held.base, self.region.lowerBound)
        XCTAssertLessThanOrEqual(held.base + bytes, self.region.upperBound)
        XCTAssertEqual(held.base % table.granuleBytes, 0)
        XCTAssertTrue(seen.insert(held.base).inserted, "two draws share a position")
        lowest = min(lowest, held.base)
        highest = max(highest, held.base)
        XCTAssertTrue(table.release(held))
      }
      // The positions are spread over the region, not packed at its start.
      XCTAssertEqual(lowest, self.region.lowerBound)
      XCTAssertGreaterThan(
        highest - lowest, (self.region.upperBound - self.region.lowerBound - bytes) / 2)
    }
  }

  func testOnlyTheEntropyBitsOfTheWordChooseThePosition() {
    withReservations(capacity: 1) { table, _ in
      var generator = Generator(state: 7)
      for _ in 0..<64 {
        let word = generator.next()
        guard let first = table.reserve(bytes: 1 << 30, randomWord: word) else {
          return XCTFail()
        }
        XCTAssertTrue(table.release(first))
        guard
          let second = table.reserve(bytes: 1 << 30, randomWord: word & (self.positions - 1))
        else { return XCTFail() }
        XCTAssertTrue(table.release(second))
        XCTAssertEqual(first, second)
        guard let third = table.reserve(bytes: 1 << 30, randomWord: word ^ 1) else {
          return XCTFail()
        }
        XCTAssertTrue(table.release(third))
        XCTAssertNotEqual(first.base, third.base)
      }
    }
  }

  func testDrawsAreSpreadEvenlyOverThePositions() {
    withReservations(capacity: 1) { table, _ in
      let bytes = UInt64(1) << 30
      guard let low = table.reserve(bytes: bytes, randomWord: 0) else { return XCTFail() }
      XCTAssertTrue(table.release(low))
      guard let high = table.reserve(bytes: bytes, randomWord: self.positions - 1) else {
        return XCTFail()
      }
      XCTAssertTrue(table.release(high))
      let span = high.base - low.base + 1
      var buckets = [Int](repeating: 0, count: 16)
      var generator = Generator(state: 99)
      let draws = 16_000
      for _ in 0..<draws {
        guard let held = table.reserve(bytes: bytes, randomWord: generator.next()) else {
          return XCTFail()
        }
        buckets[Int((held.base - low.base) / (span / 16 + 1))] += 1
        XCTAssertTrue(table.release(held))
      }
      for bucket in buckets {
        XCTAssertGreaterThan(bucket, draws / 16 * 3 / 4)
        XCTAssertLessThan(bucket, draws / 16 * 5 / 4)
      }
    }
  }

  func testReservationsOfOneProcessNeverOverlap() {
    withReservations(capacity: 512) { table, _ in
      var generator = Generator(state: 3)
      var held: [GpuAddressReservation] = []
      // Sizes large enough that the region fills and draws land on taken
      // ranges: about 2^46 bytes over 512 records.
      for round in 0..<4_000 {
        let bytes = (generator.next() % 96 + 1) << 36
        if let reservation = table.reserve(bytes: bytes, randomWord: generator.next()) {
          XCTAssertGreaterThanOrEqual(reservation.base, self.region.lowerBound)
          XCTAssertLessThanOrEqual(reservation.base + bytes, self.region.upperBound)
          for other in held {
            XCTAssertFalse(
              reservation.base < other.base + other.bytes
                && other.base < reservation.base + reservation.bytes,
              "overlap in round \(round)")
          }
          held.append(reservation)
        }
        if held.count > 40 || (round % 3 == 0 && !held.isEmpty) {
          let victim = held.remove(at: Int(generator.next() % UInt64(held.count)))
          XCTAssertTrue(table.release(victim))
          XCTAssertFalse(table.holds(victim))
        }
        XCTAssertEqual(table.count, held.count)
      }
      for reservation in held { XCTAssertTrue(table.holds(reservation)) }
    }
  }

  /// Where the placement rule puts a request, worked out from a sorted list
  /// of the held ranges: the free range the drawn position falls in, then
  /// the next free range above it, then the first free range of the region.
  private func expectedBase(
    held: [GpuAddressReservation], bytes: UInt64, start: UInt64
  ) -> UInt64? {
    let sorted = held.sorted { $0.base < $1.base }
    var first = start
    for range in sorted where range.base <= start && start < range.base + range.bytes {
      first = range.base + range.bytes
    }
    let limit = sorted.first { $0.base > start }?.base ?? region.upperBound
    if first <= limit, bytes <= limit - first { return first }
    var free: [(start: UInt64, bytes: UInt64)] = []
    var cursor = region.lowerBound
    for range in sorted {
      free.append((cursor, range.base - cursor))
      cursor = range.base + range.bytes
    }
    free.append((cursor, region.upperBound - cursor))
    if let later = free.first(where: { $0.start > first && $0.bytes >= bytes }) {
      return later.start
    }
    return free.first { $0.bytes >= bytes }?.start
  }

  func testPlacementAgreesWithASortedListUnderChurn() {
    let granule = UInt64(1) << 21
    withReservations(capacity: 1_024, granuleBytes: granule) { table, _ in
      var generator = Generator(state: 11)
      var held: [GpuAddressReservation] = []
      let size = self.region.upperBound - self.region.lowerBound
      for round in 0..<6_000 {
        // Mostly small ranges, so hundreds are held at once and the tree is
        // deep; now and then one wide enough that draws land on held ranges.
        let wide = generator.next() % 8 == 0
        let bytes =
          wide ? (generator.next() % 64 + 1) << 36 : (generator.next() % 512 + 1) * granule
        let word = generator.next()
        let step = ((size - bytes) / (self.positions - 1)) & ~(granule - 1)
        let start = self.region.lowerBound + (word & (self.positions - 1)) * step
        let expected =
          held.count < 1_024 ? self.expectedBase(held: held, bytes: bytes, start: start) : nil
        let reservation = table.reserve(bytes: bytes, randomWord: word)
        XCTAssertEqual(reservation?.base, expected, "round \(round)")
        if let reservation { held.append(reservation) }
        // Grow to several hundred, then give back about as many as are taken.
        let shrinking = held.count > 700 || (round > 1_500 && round % 2 == 0)
        if shrinking, !held.isEmpty {
          let victim = held.remove(at: Int(generator.next() % UInt64(held.count)))
          XCTAssertTrue(table.release(victim))
          XCTAssertFalse(table.release(victim))
        }
        XCTAssertEqual(table.count, held.count)
      }
      for reservation in held { XCTAssertTrue(table.holds(reservation)) }
      // Everything given back, the whole region is one free range again.
      for reservation in held { XCTAssertTrue(table.release(reservation)) }
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(table.reserve(bytes: granule, randomWord: 0)?.base, self.region.lowerBound)
    }
  }

  func testATakenPositionGivesTheNextFreeRangeAndWrapsAtTheEnd() {
    withReservations(capacity: 8, granuleBytes: 16384) { table, _ in
      let bytes = UInt64(1) << 40
      let top = self.positions - 1
      guard let first = table.reserve(bytes: bytes, randomWord: top),
        let second = table.reserve(bytes: bytes, randomWord: top)
      else { return XCTFail() }
      // The highest position is taken and nothing is free above it, so the
      // second takes the first free range of the region.
      XCTAssertEqual(second.base, self.region.lowerBound)
      // A draw inside a held range gets the range that starts where it ends.
      guard let third = table.reserve(bytes: bytes, randomWord: 0) else { return XCTFail() }
      XCTAssertEqual(third.base, second.base + second.bytes)
      // A free range too short for the request is passed over.
      guard let fourth = table.reserve(bytes: bytes, randomWord: 0) else { return XCTFail() }
      XCTAssertEqual(fourth.base, third.base + third.bytes)
      XCTAssertTrue(table.release(third))
      guard let wide = table.reserve(bytes: 2 * bytes, randomWord: 0) else { return XCTFail() }
      XCTAssertEqual(wide.base, fourth.base + fourth.bytes)
      guard let exact = table.reserve(bytes: bytes, randomWord: 0) else { return XCTFail() }
      XCTAssertEqual(exact.base, third.base)
      XCTAssertTrue(table.holds(first))
    }
  }

  func testRequestsThatCannotBePlacedWithFullEntropyAreRefused() {
    withReservations(capacity: 4) { table, process in
      let size = self.region.upperBound - self.region.lowerBound
      XCTAssertNil(table.reserve(bytes: 0, randomWord: 1))
      XCTAssertNil(table.reserve(bytes: table.granuleBytes + 4096, randomWord: 1))
      // The whole region leaves one position, not 2^24.
      XCTAssertNil(table.reserve(bytes: size, randomWord: 1))
      XCTAssertNil(table.reserve(bytes: size + table.granuleBytes, randomWord: 1))
      guard let one = table.reserve(bytes: 1 << 44, randomWord: 0),
        table.reserve(bytes: 1 << 44, randomWord: 0) != nil,
        table.reserve(bytes: 1 << 44, randomWord: 0) != nil
      else { return XCTFail() }
      // Records are left, but no free range is long enough.
      XCTAssertNil(table.reserve(bytes: 1 << 44, randomWord: 5))
      guard let small = table.reserve(bytes: 1 << 30, randomWord: 5) else { return XCTFail() }
      // Free ranges are left, but no record.
      XCTAssertNil(table.reserve(bytes: 1 << 30, randomWord: 5))
      XCTAssertTrue(table.release(small))
      XCTAssertFalse(table.release(small))
      XCTAssertTrue(table.release(one))
      XCTAssertNotNil(table.reserve(bytes: 1 << 44, randomWord: 5))
      XCTAssertEqual(one.process, process)
      XCTAssertEqual(table.count, 3)
    }
  }

  func testAReservationIsTheGeometryOfAnAddressSpace() {
    withReservations(capacity: 1) { table, process in
      guard let held = table.reserve(bytes: 1 << 34, randomWord: 0x1234_5678),
        let geometry = held.geometry(pageBytes: 4096)
      else { return XCTFail() }
      XCTAssertTrue(geometry.contains(address: held.base, bytes: 4096))
      XCTAssertTrue(geometry.contains(address: held.base + held.bytes - 4096, bytes: 4096))
      XCTAssertFalse(geometry.contains(address: held.base + held.bytes, bytes: 4096))
      XCTAssertNil(held.geometry(pageBytes: 3 << 12))
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 1)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard
        let space = GpuAddressSpace(
          process: process, context: 1, device: 2, slotEpoch: 3, kind: .driverManaged,
          geometry: geometry, storage: storage)
      else { return XCTFail("space rejected") }
      XCTAssertEqual(space.geometry, geometry)
    }
  }

  func testTableRejectsGranulesThatCannotCarryTheEntropy() {
    accounting { client, _, _, _, _, _ in
      let storage = UnsafeMutableBufferPointer<GpuAddressReservationRecord>.allocate(capacity: 1)
      storage.initialize(repeating: GpuAddressReservationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      func made(_ page: UInt64, _ granule: UInt64) -> Bool {
        GpuAddressReservations(
          process: client.member, pageBytes: page, granuleBytes: granule, storage: storage)
          != nil
      }
      XCTAssertTrue(made(4096, 4096))
      XCTAssertTrue(made(16384, 16384))
      XCTAssertFalse(made(8192, 8192))
      XCTAssertFalse(made(16384, 4096))
      XCTAssertFalse(made(4096, 3 * 4096))
      // 2^24 positions a gigabyte apart do not fit the region.
      XCTAssertFalse(made(4096, 1 << 30))
    }
  }
}
