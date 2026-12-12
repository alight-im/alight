import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free interface forms (decision NET-049): the inline
/// registration and name, and the address list in owner-supplied words,
/// checked against a plain model.
final class InterfaceAddressListTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withList<R>(limit: Int, _ body: (InterfaceAddressList) -> R) -> R {
    var words = [UInt64](
      repeating: .max, count: InterfaceAddressList.storageWords(limit: limit)!)
    return words.withUnsafeMutableBufferPointer {
      body(InterfaceAddressList(formatting: $0, limit: limit)!)
    }
  }

  private func v4(_ last: UInt32) -> NetAddress { NetAddress(v4: 0x0a00_0000 | last) }
  private func v6(_ last: UInt64) -> NetAddress {
    NetAddress(v6High: 0x2001_0db8_0000_0000, low: last)
  }

  private func contents(_ list: InterfaceAddressList) -> [InterfaceAddress] {
    (0..<list.count).map { list[$0] }
  }

  func testStorageIsRefusedOutsideTheBoundOrWhenShort() {
    XCTAssertNil(InterfaceAddressList.storageWords(limit: 0))
    XCTAssertNil(InterfaceAddressList.storageWords(limit: InterfaceAddressList.limitBound + 1))
    let needed = InterfaceAddressList.storageWords(limit: 4)!
    var short = [UInt64](repeating: 0, count: needed - 1)
    short.withUnsafeMutableBufferPointer {
      XCTAssertNil(InterfaceAddressList(formatting: $0, limit: 4))
    }
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      // Unformatted words are not a list.
      XCTAssertNil(InterfaceAddressList(attaching: storage))
      let list = InterfaceAddressList(formatting: storage, limit: 4)!
      XCTAssertTrue(list.assign(InterfaceAddress(address: v4(1), prefixLength: 24)!, at: 0))
      // A second view of the same words sees the same list.
      let again = InterfaceAddressList(attaching: storage)!
      XCTAssertEqual(again.count, 1)
      XCTAssertEqual(again[0].address, v4(1))
      // A header claiming more addresses than the limit is refused.
      storage[0] = 5
      XCTAssertNil(InterfaceAddressList(attaching: storage))
    }
  }

  func testRecordsKeepFamilyPrefixAndLifetimes() {
    withList(limit: 4) { list in
      let a = InterfaceAddress(
        address: v6(7), prefixLength: 64, validUntil: 900, preferredUntil: 0)!
      let b = InterfaceAddress(address: v4(9), prefixLength: 32, validUntil: 0)!
      let c = InterfaceAddress(address: v4(10), prefixLength: 0, preferredUntil: 77)!
      XCTAssertTrue(list.assign(a, at: 0))
      // A deadline of zero is a deadline, not "none": b is already expired
      // when c arrives and is reclaimed.
      XCTAssertTrue(list.assign(b, at: 0))
      XCTAssertEqual(contents(list), [a, b])
      XCTAssertTrue(list.assign(c, at: 0))
      XCTAssertEqual(contents(list), [a, c])
      // a is valid but was never preferred.
      XCTAssertNil(list.sourceAddress(family: .v6, at: 0))
      XCTAssertEqual(list.sourceAddress(family: .v4, at: 76), v4(10))
      XCTAssertNil(list.sourceAddress(family: .v4, at: 77))
    }
  }

  func testAnAddressTooLongForItsFamilyIsRefused() {
    XCTAssertNil(InterfaceAddress(address: v4(1), prefixLength: 33))
    XCTAssertNotNil(InterfaceAddress(address: v6(1), prefixLength: 128))
    XCTAssertNil(InterfaceAddress(address: v6(1), prefixLength: 129))
    XCTAssertNil(
      InterfaceAddress(address: v4(1), prefixLength: 8, validUntil: 5, preferredUntil: 6))
    XCTAssertNil(InterfaceAddress(address: v4(1), prefixLength: 24, temporary: true))
  }

  func testIpv6SourceSelectionPrefersTemporaryAddress() {
    withList(limit: 2) { list in
      let stable = InterfaceAddress(address: v6(1), prefixLength: 64)!
      let temporary = InterfaceAddress(address: v6(2), prefixLength: 64, temporary: true)!
      XCTAssertTrue(list.assign(stable, at: 0))
      XCTAssertTrue(list.assign(temporary, at: 0))
      XCTAssertEqual(list[1], temporary)
      XCTAssertEqual(list.sourceAddress(family: .v6, at: 0), v6(2))
    }
  }

  func testRandomAssignmentsMatchAModel() {
    var random = SystemRandomNumberGenerator()
    for limit in [1, 2, 5, InterfaceAddressList.limitBound] {
      var words = [UInt64](
        repeating: 0, count: InterfaceAddressList.storageWords(limit: limit)!)
      var model: [InterfaceAddress] = []
      var now: UInt64 = 0
      for step in 0..<4_000 {
        now += UInt64.random(in: 0...3, using: &random)
        let pick = UInt64.random(in: 0..<UInt64(limit + 3), using: &random)
        let address = Bool.random(using: &random) ? v4(UInt32(pick)) : v6(pick)
        words.withUnsafeMutableBufferPointer { storage in
          let list = InterfaceAddressList(attaching: storage)
            ?? InterfaceAddressList(formatting: storage, limit: limit)!
          switch Int.random(in: 0..<5, using: &random) {
          case 0, 1, 2:
            let valid: UInt64? =
              Bool.random(using: &random) ? now + UInt64.random(in: 0...40, using: &random) : nil
            let preferred: UInt64? =
              Bool.random(using: &random)
              ? min(valid ?? .max, now + UInt64.random(in: 0...20, using: &random)) : nil
            let entry = InterfaceAddress(
              address: address, prefixLength: UInt8.random(in: 0...32, using: &random),
              validUntil: valid, preferredUntil: preferred)!
            model.removeAll { !$0.valid(at: now) }
            var expected = true
            if let i = model.firstIndex(where: { $0.address == address }) {
              model[i] = entry
            } else if model.count < limit {
              model.append(entry)
            } else {
              expected = false
            }
            XCTAssertEqual(list.assign(entry, at: now), expected, "step \(step)")
          case 3:
            model.removeAll { $0.address == address }
            list.unassign(address)
          default:
            for family in [IpFamily.v4, .v6] {
              XCTAssertEqual(
                list.sourceAddress(family: family, at: now),
                model.first {
                  $0.family == family && $0.valid(at: now) && $0.preferred(at: now)
                }?.address, "step \(step)")
            }
          }
          XCTAssertEqual(contents(list), model, "step \(step)")
        }
        // Dense: nothing is left behind after the live records, so equal
        // lists are equal words.
        let live = 2 + model.count * 5
        XCTAssertTrue(words[live...].allSatisfy { $0 == 0 }, "step \(step)")
      }
    }
  }

  func testNameHoldsUtf8UpToItsLimit() {
    let longest = [UInt8](repeating: UInt8(ascii: "n"), count: InterfaceName.limit)
    XCTAssertEqual(InterfaceName(longest)?.bytes, longest)
    XCTAssertNil(InterfaceName(longest + [UInt8(ascii: "n")]))
    XCTAssertNil(InterfaceName([0xc3]))  // truncated sequence
    XCTAssertNil(InterfaceName([0xed, 0xa0, 0x80]))  // surrogate
    let name = Array("réseau0".utf8)
    let value = InterfaceName(name)!
    XCTAssertEqual(value.count, name.count)
    XCTAssertEqual(value.bytes, name)
    XCTAssertEqual(value, InterfaceName(name))
    XCTAssertNotEqual(value, InterfaceName(Array("réseau1".utf8)))
    // A prefix is another name, not the same one.
    XCTAssertNotEqual(InterfaceName(Array("en".utf8)), InterfaceName(Array("en\u{0}".utf8)))
    name.withPacketBytes { XCTAssertTrue(value.equals($0)) }
    Array(name.dropLast()).withPacketBytes { XCTAssertFalse(value.equals($0)) }
    XCTAssertTrue(InterfaceName().isEmpty)
    XCTAssertEqual(InterfaceName(), InterfaceName([]))
  }

  func testRegistrationFormatsStagingOnlyForItsOwnShape() {
    let key = RssKey((0..<40).map { UInt8($0) })!
    let station = LinkAddress(0x0200_0000_0001)
    let three = InterfaceRegistration(
      index: 1, kind: .hardware, hardwareAddress: station, mtuRange: 68...9000, queueCount: 3,
      rssKey: key, indirectionCount: 4)!
    let table = [0, 1, 2, 0]
    var words = [UInt64](
      repeating: 0,
      count: RssLanes.storageWords(capacity: 8, queueCount: 3, indirectionCount: 4)!)
    words.withUnsafeMutableBufferPointer { storage in
      table.withUnsafeBufferPointer { indirection in
        XCTAssertNotNil(three.rssLanes(formatting: storage, indirection: indirection, capacity: 8))
        // Not the table the driver registered.
        XCTAssertNil(three.rssLanes(formatting: storage, capacity: 8))
        XCTAssertNil(
          three.rssLanes(
            formatting: storage, indirection: UnsafeBufferPointer(rebasing: indirection[..<2]),
            capacity: 8))
      }
      let unkeyed = InterfaceRegistration(
        index: 1, kind: .hardware, hardwareAddress: station, mtuRange: 68...9000,
        queueCount: 2)!
      XCTAssertNil(unkeyed.rssLanes(formatting: storage, capacity: 8))
      let loopback = InterfaceRegistration(
        index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0)!
      XCTAssertNil(loopback.rssLanes(formatting: storage, capacity: 8))
    }
    // The registration's address bound is one a list can be formatted with.
    XCTAssertNil(
      InterfaceRegistration(
        index: 1, kind: .hardware, hardwareAddress: station, mtuRange: 68...9000,
        queueCount: 1, addressLimit: InterfaceAddressList.limitBound + 1))
    XCTAssertNil(
      InterfaceRegistration(
        index: 0, kind: .loopback, mtuRange: 68...65535, queueCount: 0, indirectionCount: 1))
  }

  /// Nanoseconds for one refresh, one source selection and one
  /// unassign/assign pair on a list holding `held` addresses.
  private func round(held: Int, rounds: Int) -> Double {
    var failures = 0
    var elapsed: UInt64 = 0
    withList(limit: InterfaceAddressList.limitBound) { list in
      for i in 0..<held {
        // Only the last one is preferred, so selection passes every record.
        let entry = InterfaceAddress(
          address: v6(UInt64(i)), prefixLength: 64, preferredUntil: i == held - 1 ? nil : 0)!
        if !list.assign(entry, at: 0) { failures += 1 }
      }
      let last = InterfaceAddress(address: v6(UInt64(held - 1)), prefixLength: 64)!
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let now = UInt64(round)
        if !list.assign(last, at: now) { failures += 1 }
        if list.sourceAddress(family: .v6, at: now) != last.address { failures += 1 }
        list.unassign(last.address)
        if !list.assign(last, at: now) { failures += 1 }
      }
      elapsed = Self.nanoseconds() - start
    }
    XCTAssertEqual(failures, 0)
    return Double(elapsed) / Double(rounds)
  }

  func testAddressCostIsBoundedByTheListBound() {
    _ = round(held: 1, rounds: 2_000)
    let one = round(held: 1, rounds: 20_000)
    let full = round(held: InterfaceAddressList.limitBound, rounds: 20_000)
    print(
      "interface address list: \(one) ns per round with 1 address, \(full) ns with "
        + "\(InterfaceAddressList.limitBound)")
    // The list never holds more than its bound, so the worst round costs a
    // fixed multiple of the smallest one.
    XCTAssertLessThanOrEqual(
      full, one * Double(InterfaceAddressList.limitBound) * 8 + 1_000,
      "a full list cost \(full) ns per round against \(one) ns for one address")
  }
}
