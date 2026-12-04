import XCTest

@testable import TarwinNetIPv6

/// One IPv4 fragment of datagram `id` from 192.0.2.`host`.
private func piece(
  id: UInt16, host: UInt8 = 1, offset: Int, more: Bool, _ payload: [UInt8]
) -> [UInt8] {
  var f: [UInt8] = [0x45, 0, 0, 0, 0, 0, 0, 0, 64, 17, 0, 0, 192, 0, 2, host, 192, 0, 2, 200]
  f += payload
  putWord(&f, 2, UInt32(f.count))
  putWord(&f, 4, UInt32(id))
  putWord(&f, 6, UInt32((offset / 8) | (more ? 0x2000 : 0)))
  putWord(&f, 10, 0xffff ^ sumBytes(f, 0, 20, 0))
  return f
}

private func body(_ count: Int, seed: UInt8 = 0) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
}

/// `IpReassembly` over storage the test owns.
private final class Cache {
  let words: UnsafeMutableBufferPointer<UInt64>
  let out: UnsafeMutableRawBufferPointer
  let core: IpReassembly
  var datagram: [UInt8] = []

  init(maxDatagrams: Int = 4, maxBytes: Int = 1_048_576, room: Int = IpReassembly.largestDatagram) {
    words = .allocate(capacity: IpReassembly.storageWords(maxDatagrams: maxDatagrams)!)
    out = .allocate(byteCount: room, alignment: 8)
    core = IpReassembly(
      formatting: words, maxDatagrams: maxDatagrams, maxBytes: maxBytes, key: (7, 9))!
  }
  deinit {
    words.deallocate()
    out.deallocate()
  }

  func input(_ packet: [UInt8], at now: UInt64 = 0, room: Int? = nil) -> IpFragmentVerdict {
    var writer = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: out[0..<(room ?? out.count)]))
    let verdict = packet.withPacketBytes { core.input($0, at: now, into: &writer) }
    datagram = Array(writer.written.base)
    return verdict
  }
}

final class IpFragmentCoreTests: XCTestCase {
  func testAnyArrivalOrderProducesTheSameDatagram() {
    let payload = body(203)
    let cuts = [0, 40, 48, 120, 168, 203]
    let pieces = (0..<5).map {
      piece(id: 5, offset: cuts[$0], more: $0 < 4, Array(payload[cuts[$0]..<cuts[$0 + 1]]))
    }
    var whole: [UInt8]?
    // Every rotation of two different base orders.
    for base in [[0, 1, 2, 3, 4], [4, 2, 0, 3, 1]] {
      for shift in 0..<5 {
        let cache = Cache()
        var verdicts: [IpFragmentVerdict] = []
        for i in 0..<5 { verdicts.append(cache.input(pieces[base[(i + shift) % 5]])) }
        XCTAssertEqual(verdicts, [.fragment, .fragment, .fragment, .fragment, .complete])
        XCTAssertEqual(Array(cache.datagram[20...]), payload)
        XCTAssertEqual(sumBytes(cache.datagram, 0, 20, 0), 0xffff)
        XCTAssertEqual(whole ?? cache.datagram, cache.datagram)
        whole = cache.datagram
        XCTAssertEqual(cache.core.datagrams, 0)
        XCTAssertEqual(cache.core.bytesStored, 0)
      }
    }
  }

  func testOnlyAnExactRepeatOfOneHeldFragmentIsTolerated() {
    let payload = body(96)
    func held() -> Cache {
      let cache = Cache()
      XCTAssertEqual(cache.input(piece(id: 1, offset: 16, more: true, Array(payload[16..<32]))), .fragment)
      XCTAssertEqual(cache.input(piece(id: 1, offset: 32, more: true, Array(payload[32..<48]))), .fragment)
      XCTAssertEqual(cache.input(piece(id: 1, offset: 80, more: false, Array(payload[80..<91]))), .fragment)
      return cache
    }
    // Exact repeats, of a middle fragment and of the last one.
    var cache = held()
    XCTAssertEqual(cache.input(piece(id: 1, offset: 32, more: true, Array(payload[32..<48]))), .fragment)
    XCTAssertEqual(cache.input(piece(id: 1, offset: 80, more: false, Array(payload[80..<91]))), .fragment)
    XCTAssertEqual(cache.core.bytesStored, 43)
    // The same bytes cut differently: two fragments as one, one as a half,
    // a tail of one, the last one shorter, the last one marked not last.
    let different: [[UInt8]] = [
      piece(id: 1, offset: 16, more: true, Array(payload[16..<48])),
      piece(id: 1, offset: 16, more: true, Array(payload[16..<24])),
      piece(id: 1, offset: 24, more: true, Array(payload[24..<32])),
      piece(id: 1, offset: 80, more: false, Array(payload[80..<89])),
      piece(id: 1, offset: 80, more: true, Array(payload[80..<88])),
      piece(id: 1, offset: 8, more: true, Array(payload[8..<24])),
    ]
    for packet in different {
      cache = held()
      XCTAssertEqual(cache.input(packet), .invalid)
      XCTAssertEqual(cache.core.datagrams, 0)
      XCTAssertEqual(cache.core.bytesStored, 0)
    }
    // The same range with other bytes.
    cache = held()
    XCTAssertEqual(cache.input(piece(id: 1, offset: 32, more: true, body(16, seed: 3))), .invalid)
    XCTAssertEqual(cache.core.datagrams, 0)
  }

  func testAnEndThatContradictsHeldBytesDiscardsTheDatagram() {
    let payload = body(64)
    // A last fragment that ends before bytes already held.
    var cache = Cache()
    XCTAssertEqual(cache.input(piece(id: 2, offset: 40, more: true, Array(payload[40..<48]))), .fragment)
    XCTAssertEqual(cache.input(piece(id: 2, offset: 16, more: false, Array(payload[16..<24]))), .invalid)
    XCTAssertEqual(cache.core.datagrams, 0)
    // A fragment past the end the last fragment set, and a second end.
    for late in [
      piece(id: 2, offset: 40, more: true, Array(payload[40..<48])),
      piece(id: 2, offset: 8, more: false, Array(payload[8..<12])),
    ] {
      cache = Cache()
      XCTAssertEqual(cache.input(piece(id: 2, offset: 16, more: false, Array(payload[16..<24]))), .fragment)
      XCTAssertEqual(cache.input(late), .invalid)
      XCTAssertEqual(cache.core.datagrams, 0)
    }
  }

  func testARefusedFragmentChangesNothing() {
    let payload = body(48)
    let first = piece(id: 3, offset: 0, more: true, Array(payload[0..<24]))
    let last = piece(id: 3, offset: 24, more: false, Array(payload[24..<48]))
    // No room for the completed datagram: refused, then accepted with room.
    var cache = Cache()
    XCTAssertEqual(cache.input(first), .fragment)
    XCTAssertEqual(cache.input(last, room: 67), .full)
    XCTAssertEqual(cache.datagram, [])
    XCTAssertEqual(cache.core.bytesStored, 24)
    XCTAssertEqual(cache.input(last, room: 68), .complete)
    XCTAssertEqual(Array(cache.datagram[20...]), payload)
    // Over the byte bound: the refused last fragment did not set an end,
    // so a later fragment beyond it is still welcome once there is room.
    cache = Cache(maxBytes: 32)
    XCTAssertEqual(cache.input(last), .fragment)
    XCTAssertEqual(cache.input(piece(id: 4, offset: 8, more: false, body(16))), .full)
    XCTAssertEqual(cache.core.datagrams, 1)
    XCTAssertEqual(cache.input(first), .complete, "a fragment that completes is taken past the bound")
    XCTAssertEqual(cache.input(piece(id: 4, offset: 24, more: true, body(8))), .fragment)
    XCTAssertEqual(cache.input(piece(id: 4, offset: 8, more: false, body(16))), .invalid)
  }

  func testDatagramsAreKeptApartAndExpireOldestFirst() {
    let cache = Cache(maxDatagrams: 3)
    let timeout = cache.core.timeout
    for (i, id) in [UInt16(10), 11, 12].enumerated() {
      XCTAssertEqual(
        cache.input(piece(id: id, offset: 8, more: false, body(8, seed: UInt8(id))), at: UInt64(i)),
        .fragment)
    }
    XCTAssertEqual(cache.input(piece(id: 13, offset: 8, more: false, body(8))), .full)
    // Same identification from another source is another datagram.
    XCTAssertEqual(cache.input(piece(id: 10, host: 9, offset: 8, more: false, body(8))), .full)
    XCTAssertEqual(cache.core.expire(at: timeout + 1), 2)
    XCTAssertEqual(cache.core.datagrams, 1)
    XCTAssertEqual(cache.input(piece(id: 12, offset: 0, more: true, body(8)), at: timeout + 1), .complete)
    XCTAssertEqual(Array(cache.datagram[20...]), body(8) + body(8, seed: 12))
    // The freed records are reused.
    XCTAssertEqual(cache.input(piece(id: 10, offset: 0, more: true, body(8)), at: timeout + 1), .fragment)
    XCTAssertEqual(cache.input(piece(id: 10, offset: 8, more: false, body(8, seed: 1)), at: timeout + 1), .complete)
    XCTAssertEqual(Array(cache.datagram[20...]), body(8) + body(8, seed: 1))
  }

  func testRefusesBoundsOutsideItsLimits() {
    XCTAssertNil(IpReassembly.storageWords(maxDatagrams: 0))
    XCTAssertNil(IpReassembly.storageWords(maxDatagrams: IpReassembly.datagramLimit + 1))
    let count = IpReassembly.storageWords(maxDatagrams: 2)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    defer { words.deallocate() }
    XCTAssertNil(IpReassembly(formatting: words, maxDatagrams: 3, key: (0, 0)))
    XCTAssertNil(IpReassembly(formatting: words, maxDatagrams: 2, maxBytes: 0, key: (0, 0)))
    XCTAssertNil(IpReassembly(formatting: words, maxDatagrams: 2, timeout: 0, key: (0, 0)))
    XCTAssertNotNil(IpReassembly(formatting: words, maxDatagrams: 2, key: (0, 0)))
  }
}

final class IpFragmentCoreBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  /// A fragment costs the same whether its datagram holds a few fragments
  /// or thousands, and whether the cache holds one datagram or its limit.
  func testFragmentCostDoesNotGrowWithFragmentsOrDatagramsHeld() {
    let rounds = 2_000
    // `others` datagrams in progress, and `parts` fragments already held by
    // the datagram measured; then `rounds` fragments are added to it.
    func measure(others: Int, parts: Int) -> UInt64 {
      let cache = Cache(maxDatagrams: IpReassembly.datagramLimit, maxBytes: IpReassembly.byteLimit)
      for i in 0..<others {
        XCTAssertEqual(
          cache.input(piece(id: UInt16(i), host: 7, offset: 8, more: true, body(8))), .fragment)
      }
      // Every other unit, so no two fragments are adjacent.
      let packets = (0..<parts + rounds).map {
        piece(id: 1, offset: 16 + $0 * 16, more: true, body(8, seed: UInt8(truncatingIfNeeded: $0)))
      }
      for packet in packets[..<parts] { XCTAssertEqual(cache.input(packet), .fragment) }
      var best = UInt64.max
      var verdicts = 0
      let start = Self.nanoseconds()
      for packet in packets[parts...] where cache.input(packet) == .fragment { verdicts += 1 }
      best = min(best, Self.nanoseconds() - start)
      XCTAssertEqual(verdicts, rounds)
      XCTAssertEqual(cache.core.bytesStored, (others + parts + rounds) * 8)
      return best
    }
    var small = UInt64.max, parts = UInt64.max, datagrams = UInt64.max
    for _ in 0..<5 {
      small = min(small, measure(others: 0, parts: 0))
      parts = min(parts, measure(others: 0, parts: 2_000))
      datagrams = min(datagrams, measure(others: IpReassembly.datagramLimit - 1, parts: 0))
    }
    print(
      "ip-reassembly small=\(small)ns parts=\(parts)ns datagrams=\(datagrams)ns "
        + "per-fragment=\(small / UInt64(rounds))ns")
    XCTAssertLessThanOrEqual(parts, small * 6)
    XCTAssertLessThanOrEqual(datagrams, small * 6)
  }
}
