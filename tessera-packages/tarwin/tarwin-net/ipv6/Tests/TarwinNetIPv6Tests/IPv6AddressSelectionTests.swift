import XCTest

@testable import TarwinNetIPv6

/// RFC 6724 policy-table behavior and destination/source pair ordering.
final class IPv6AddressSelectionTests: XCTestCase {
  private func v6(_ high: UInt64, _ low: UInt64) -> NetAddress {
    NetAddress(v6High: high, low: low)
  }

  private func source(
    _ high: UInt64, _ low: UInt64, prefix: UInt8 = 64, preferred: Bool = true,
    home: Bool = false, careOf: Bool = false
  ) -> IPv6SourceCandidate {
    IPv6SourceCandidate(
      address: v6(high, low), prefixLength: prefix, preferred: preferred,
      home: home, careOf: careOf)!
  }

  private func pair(
    destination: NetAddress, source: IPv6SourceCandidate, transition: Bool? = nil
  ) -> IPv6DestinationCandidate {
    IPv6DestinationCandidate(
      destination: destination, source: source, usesTransition: transition)!
  }

  private func row(
    _ high: UInt64, _ low: UInt64, _ length: UInt8, precedence: UInt8, label: UInt8
  ) -> IPv6AddressPolicyRow {
    IPv6AddressPolicyRow(
      base: v6(high, low), length: length, precedence: precedence, label: label)!
  }

  func testPolicyTableUsesLongestMatchAndExactPrefixReplacement() {
    var words = [UInt64](
      repeating: 0, count: IPv6AddressPolicyTable.storageWords(capacity: 3)!)
    words.withUnsafeMutableBufferPointer { storage in
      let table = IPv6AddressPolicyTable(formatting: storage, capacity: 3)!
      XCTAssertTrue(table.insert(row(0, 0, 0, precedence: 10, label: 1)))
      XCTAssertTrue(
        table.insert(row(0x2001_0db8_0000_0000, 0, 32, precedence: 20, label: 2)))
      XCTAssertTrue(
        table.insert(row(0x2001_0db8_0000_0000, 0, 48, precedence: 30, label: 3)))

      // Host bits are canonicalized away in the prefix key, and the longest
      // row wins even when it was inserted after the covering row.
      XCTAssertEqual(
        table.facts(for: v6(0x2001_0db8_0000_0000, 9)),
        IPv6AddressPolicyFacts(precedence: 30, label: 3))
      XCTAssertEqual(
        table.facts(for: v6(0x2001_0db8_ffff_0000, 9)),
        IPv6AddressPolicyFacts(precedence: 20, label: 2))

      XCTAssertTrue(
        table.insert(row(0x2001_0db8_0000_0000, 0, 48, precedence: 35, label: 4)))
      XCTAssertEqual(table.count, 3)
      XCTAssertEqual(
        table.facts(for: v6(0x2001_0db8_0000_0000, 9)),
        IPv6AddressPolicyFacts(precedence: 35, label: 4))

      XCTAssertFalse(
        table.insert(row(0x2001_0db9_0000_0000, 0, 32, precedence: 1, label: 1)))
      XCTAssertEqual(table.count, 3)
      XCTAssertTrue(
        table.remove(prefix: IPv6Prefix(base: v6(0x2001_0db8_0000_0000, 0), length: 48)!))
      XCTAssertEqual(
        table.facts(for: v6(0x2001_0db8_0000_0000, 9)),
        IPv6AddressPolicyFacts(precedence: 20, label: 2))
      XCTAssertNotNil(IPv6AddressPolicyTable(attaching: storage))
    }
  }

  func testPolicyTableMovesRowsInLookupOrderAndLooksUpIPv4AsMapped() {
    var smallWords = [UInt64](
      repeating: 0, count: IPv6AddressPolicyTable.storageWords(capacity: 2)!)
    var largeWords = [UInt64](
      repeating: 0, count: IPv6AddressPolicyTable.storageWords(capacity: 4)!)
    smallWords.withUnsafeMutableBufferPointer { smallStorage in
      largeWords.withUnsafeMutableBufferPointer { largeStorage in
        let small = IPv6AddressPolicyTable(formatting: smallStorage, capacity: 2)!
        let large = IPv6AddressPolicyTable(formatting: largeStorage, capacity: 4)!
        XCTAssertTrue(small.insert(row(0, 0, 0, precedence: 1, label: 9)))
        XCTAssertTrue(
          small.insert(row(0, 0xffff_0000_0000, 96, precedence: 70, label: 4)))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        var lengths: [UInt8] = []
        large.forEach { lengths.append($0.prefix.length) }
        XCTAssertEqual(lengths, [96, 0])
        XCTAssertEqual(
          large.facts(for: NetAddress(v4: 0xc000_0202)),
          IPv6AddressPolicyFacts(precedence: 70, label: 4))
      }
    }
  }

  func testDefaultPolicyOrdersIPv6BeforeIPv4InDualStackDestinationSelection() {
    let ipv6Destination = v6(0x2001_0db8_0000_0000, 9)
    let ipv4Destination = NetAddress(v4: 0xc000_0202).v4Mapped!
    let ipv6 = pair(
      destination: ipv6Destination,
      source: source(0x2001_0db8_0000_0000, 1))
    let ipv4 = pair(
      destination: ipv4Destination,
      source: source(0, 0xffff_c000_0201, prefix: 96))
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [ipv4, ipv6]), ipv6)
  }

  func testDestinationSelectionAppliesScopeDeprecationMobilityAndReversal() {
    let linkDestination = v6(0xfe80_0000_0000_0000, 9)
    let globalDestination = v6(0x2001_0db8_0000_0000, 9)
    let linkPair = pair(
      destination: linkDestination,
      source: source(0xfe80_0000_0000_0000, 1))
    let mismatchedScope = pair(
      destination: globalDestination,
      source: source(0xfe80_0000_0000_0000, 1))
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [mismatchedScope, linkPair]), linkPair)

    let deprecated = pair(
      destination: globalDestination,
      source: source(0x2001_0db8_0000_0000, 2, preferred: false))
    let preferred = pair(
      destination: globalDestination,
      source: source(0x2001_0db8_0000_0000, 3))
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [deprecated, preferred]), preferred)

    let home = pair(
      destination: globalDestination,
      source: source(0x2001_0db8_0000_0000, 4, home: true))
    let careOf = pair(
      destination: globalDestination,
      source: source(0x2001_0db8_0000_0000, 5, careOf: true))
    XCTAssertEqual(IPv6DestinationSelection.choose(candidates: [careOf, home]), home)
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [careOf, home], preferHome: false), careOf)
  }

  func testCustomPolicyControlsLabelsAndPrecedence() {
    var words = [UInt64](
      repeating: 0, count: IPv6AddressPolicyTable.storageWords(capacity: 3)!)
    words.withUnsafeMutableBufferPointer { storage in
      let table = IPv6AddressPolicyTable(formatting: storage, capacity: 3)!
      XCTAssertTrue(table.insert(row(0, 0, 0, precedence: 10, label: 1)))
      XCTAssertTrue(
        table.insert(row(0, 0xffff_0000_0000, 96, precedence: 60, label: 4)))
      XCTAssertTrue(
        table.insert(row(0x2001_0db8_0000_0000, 0, 32, precedence: 40, label: 1)))

      let v6Destination = v6(0x2001_0db8_0000_0000, 9)
      let v4Destination = NetAddress(v4: 0xc000_0202).v4Mapped!
      let v6Pair = pair(
        destination: v6Destination,
        source: source(0x2001_0db8_0000_0000, 1))
      let v4Pair = pair(
        destination: v4Destination,
        source: source(0, 0xffff_c000_0201, prefix: 96))
      XCTAssertEqual(
        IPv6DestinationSelection.choose(candidates: [v6Pair, v4Pair], policy: table),
        v4Pair)
    }
  }

  func testNativeTransportScopeAndLongestPrefixBreakRemainingTies() {
    let destination = v6(0x2001_0db8_0000_0000, 9)
    let native = pair(
      destination: destination, source: source(0x2001_0db8_0000_0000, 1), transition: false)
    let transition = pair(
      destination: destination, source: source(0x2001_0db8_0000_0000, 1), transition: true)
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [transition, native]), native)

    let linkDestination = v6(0xfe80_0000_0000_0000, 9)
    let link = pair(
      destination: linkDestination,
      source: source(0xfe80_0000_0000_0000, 1),
      transition: false)
    let global = pair(
      destination: destination,
      source: source(0x2001_0db8_0000_0000, 1),
      transition: false)
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [global, link]), link)

    let closeDestination = v6(0x2001_0db8_1234_5678, 9)
    let broad = pair(
      destination: closeDestination,
      source: source(0x2001_0db8_1234_5678, 1, prefix: 64),
      transition: false)
    let exact = pair(
      destination: closeDestination,
      source: source(0x2001_0db8_1234_5678, 2, prefix: 128),
      transition: false)
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [broad, exact]), exact)
    XCTAssertEqual(
      IPv6DestinationSelection.choose(candidates: [exact, exact]), exact)
  }

  func testSourceSelectionConsumesCustomPolicyLabels() {
    var words = [UInt64](
      repeating: 0, count: IPv6AddressPolicyTable.storageWords(capacity: 2)!)
    words.withUnsafeMutableBufferPointer { storage in
      let table = IPv6AddressPolicyTable(formatting: storage, capacity: 2)!
      XCTAssertTrue(table.insert(row(0, 0, 0, precedence: 1, label: 7)))
      XCTAssertTrue(
        table.insert(row(0x2001_0db8_0000_0000, 0, 32, precedence: 2, label: 8)))
      let destination = v6(0x2001_0db8_0000_0000, 9)
      let matching = source(0x2001_0db8_0000_0000, 1)
      let other = source(0x2001_0db8_0000_0001, 1)
      XCTAssertEqual(
        IPv6SourceSelection.choose(
          destination: destination, candidates: [other, matching], policy: table),
        matching)
    }
  }
}
