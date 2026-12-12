import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// How a link's advertised prefixes become addresses: stable opaque
/// identifiers (RFC 7217) and temporary addresses (RFC 8981).
final class AddressGenerationTests: XCTestCase {
  private let mac: [UInt8] = [0x52, 0x54, 0, 0, 0, 1]
  private let routerMac: [UInt8] = [0x52, 0x56, 0, 0, 0, 2]
  private let local: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 15]
  private let router: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
  private let prefixA: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 1]
  private let prefixB: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 2]
  private var link: NeighborInterface { .init(mac: mac, address: local)! }

  private func be32(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
  }
  /// A router advertisement offering each prefix for autoconfiguration.
  private func advertisement(_ offers: [(prefix: [UInt8], valid: UInt32, preferred: UInt32)])
    -> [UInt8]
  {
    let allNodes: [UInt8] = [0xff, 2] + [UInt8](repeating: 0, count: 13) + [1]
    var body: [UInt8] = [134, 0, 0, 0, 64, 0, 0x07, 0x08, 0, 0, 0, 0, 0, 0, 0, 0]
    body += [1, 1] + routerMac
    for offer in offers {
      body += [3, 4, 64, 0xc0] + be32(offer.valid) + be32(offer.preferred) + [0, 0, 0, 0]
      body += offer.prefix + [UInt8](repeating: 0, count: 8)
    }
    var frame: [UInt8] = [0x33, 0x33, 0, 0, 0, 1] + routerMac + [0x86, 0xdd]
    frame += [0x60, 0, 0, 0, UInt8(body.count >> 8), UInt8(body.count & 0xff), 58, 255]
    frame += router + allNodes + body
    putWord(&frame, 56, 65535 ^ ndSum(frame, body.count))
    return frame
  }
  /// Stands in for the host's SHA-256: the generation only needs a
  /// function that spreads its whole input over the output.
  private let digest: ([UInt8]) -> [UInt8] = { bytes in
    var out: [UInt8] = []
    for lane in 0..<4 {
      var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(lane)
      for byte in bytes { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
      h ^= h >> 29
      h = h &* 0xbf58_476d_1ce4_e5b9
      h ^= h >> 32
      out += (0..<8).map { UInt8(truncatingIfNeeded: h >> (UInt64($0) * 8)) }
    }
    return out
  }
  private func opaque(
    interface: [UInt8] = [1], network: [UInt8] = [], secret: [UInt8] = [7, 7, 7],
    temporary: AddressGeneration.Temporary? = nil
  ) -> AddressGeneration {
    .opaque(
      interface: interface, network: network, secret: secret, sha256: digest,
      temporary: temporary)
  }
  private func discovery(_ generation: AddressGeneration) -> RouterDiscovery {
    RouterDiscovery(link: link, generation: generation)!
  }
  private func feed(_ frame: [UInt8], _ state: inout RouterDiscovery, _ now: UInt64) {
    XCTAssertTrue(state.receiveAdvertisement(frame, at: now) { _, _ in true })
  }
  /// The stable address a host with this generation takes for a prefix.
  private func stable(_ generation: AddressGeneration, _ prefix: [UInt8]) -> [UInt8]? {
    var state = discovery(generation)
    feed(advertisement([(prefix, 86_400, 14_400)]), &state, 0)
    return state.configured(at: 0).first { !$0.temporary }?.address
  }
  /// Counter-based random source: every draw differs.
  private func counter(_ seed: UInt64 = 0x9e37_79b9_7f4a_7c15) -> () -> UInt64 {
    var state = seed
    return {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state
    }
  }
  /// Answer the next duplicate-detection probe as a host that already has
  /// the address. Returns the address that was refused.
  private func refuse(_ state: inout RouterDiscovery, at now: UInt64) -> [UInt8]? {
    var probe: [UInt8] = []
    guard state.probeTentative(at: now, send: { probe = $0; return true }) else { return nil }
    let target = Array(probe[62..<78])
    let peer = NeighborInterface(mac: [2, 0, 0, 0, 0, 9], address: target)!
    guard let defense = peer.reply(probe), state.observeConflict(defense, at: now) else {
      return nil
    }
    return target
  }

  func testStableAddressIsTheSameEveryTimeAndDiffersByPrefixInterfaceNetworkAndSecret() {
    guard let first = stable(opaque(), prefixA) else { return XCTFail("no address") }
    XCTAssertEqual(Array(first[0..<8]), prefixA)
    XCTAssertEqual(stable(opaque(), prefixA), first)
    var identifiers: Set<[UInt8]> = [Array(first[8...])]
    for other in [
      stable(opaque(), prefixB), stable(opaque(interface: [2]), prefixA),
      stable(opaque(network: [0x61]), prefixA), stable(opaque(secret: [7, 7, 8]), prefixA),
    ] {
      guard let other else { return XCTFail("no address") }
      XCTAssertTrue(identifiers.insert(Array(other[8...])).inserted)
    }
    // Nothing of the hardware address shows.
    let eui: [UInt8] = [mac[0] ^ 2, mac[1], mac[2], 0xff, 0xfe, mac[3], mac[4], mac[5]]
    XCTAssertFalse(identifiers.contains(eui))
  }

  func testARefusedStableAddressIsReplacedByTheNextAttemptAFixedNumberOfTimes() {
    var state = discovery(opaque())
    feed(advertisement([(prefixA, 86_400, 14_400)]), &state, 0)
    var refused: Set<[UInt8]> = []
    var now: UInt64 = 1
    while let address = refuse(&state, at: now) {
      XCTAssertTrue(refused.insert(address).inserted, "the same address was tried twice")
      now += 2
      XCTAssertLessThan(refused.count, 20)
    }
    XCTAssertGreaterThan(refused.count, 1)
    // Every attempt was refused: nothing usable is left and advertisements
    // do not start it over.
    feed(advertisement([(prefixA, 86_400, 14_400)]), &state, now)
    XCTAssertTrue(state.configured(at: now + 5).allSatisfy { $0.use == .duplicate })
    XCTAssertFalse(state.probeTentative(at: now + 5) { _ in true })

    // A host refused once settles on its second attempt, and so does any
    // other host with the same inputs.
    var again = discovery(opaque())
    feed(advertisement([(prefixA, 86_400, 14_400)]), &again, 0)
    let firstTry = refuse(&again, at: 1)
    XCTAssertTrue(again.probeTentative(at: 2) { _ in true })
    let settled = again.configured(at: 4).filter { $0.use == .preferred }.map(\.address)
    XCTAssertEqual(settled.count, 1)
    XCTAssertNotEqual(settled.first, firstTry)
    XCTAssertTrue(refused.contains(settled[0]))
  }

  func testAFixedIdentifierIsNotRetriedAfterARefusal() {
    var state = RouterDiscovery(link: link, identifier: [0, 0, 0, 0, 0, 0, 2, 15])!
    feed(advertisement([(prefixA, 86_400, 14_400)]), &state, 0)
    XCTAssertNotNil(refuse(&state, at: 1))
    XCTAssertEqual(state.configured(at: 3).map(\.use), [.duplicate])
  }

  func testReservedIdentifiersAreNeverConfigured() {
    for reserved: [UInt8] in [
      [0, 0, 0, 0, 0, 0, 0, 0], [0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x80],
      [0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe], [0x02, 0, 0x5e, 0xff, 0xfe, 0, 0x52, 0x12],
    ] {
      var state = discovery(AddressGeneration(stable: { _, _ in reserved }))
      feed(advertisement([(prefixA, 86_400, 14_400)]), &state, 0)
      XCTAssertTrue(state.configured(at: 0).isEmpty)
    }
  }

  func testEachPrefixGetsAStableAndATemporaryAddressThatDiffer() {
    var state = discovery(opaque(temporary: .init(random: counter())))
    feed(advertisement([(prefixA, 86_400, 14_400), (prefixB, 86_400, 14_400)]), &state, 0)
    let made = state.configured(at: 0)
    XCTAssertEqual(made.count, 4)
    for prefix in [prefixA, prefixB] {
      let own = made.filter { Array($0.address[0..<8]) == prefix }
      XCTAssertEqual(own.map(\.temporary).sorted { !$0 && $1 }, [false, true])
      XCTAssertNotEqual(own[0].address, own[1].address)
    }
    let temporary = made.filter(\.temporary).map { Array($0.address[8...]) }
    XCTAssertNotEqual(temporary[0], temporary[1])
    // Another boot draws other temporary addresses and the same stable ones.
    var other = discovery(opaque(temporary: .init(random: counter(42))))
    feed(advertisement([(prefixA, 86_400, 14_400), (prefixB, 86_400, 14_400)]), &other, 0)
    let remade = other.configured(at: 0)
    XCTAssertEqual(remade.filter { !$0.temporary }, made.filter { !$0.temporary })
    XCTAssertTrue(Set(remade.filter(\.temporary).map(\.address)).isDisjoint(
      with: made.filter(\.temporary).map(\.address)))
  }

  func testATemporaryAddressIsReplacedBeforeItStopsBeingPreferredAndThenExpires() {
    let policy = AddressGeneration.Temporary(
      random: counter(), preferredSeconds: 1_000, validSeconds: 2_000, desyncSeconds: 0)
    var state = discovery(opaque(temporary: policy))
    let frame = advertisement([(prefixA, 86_400, 14_400)])
    feed(frame, &state, 0)
    guard let first = state.configured(at: 0).first(where: \.temporary)?.address else {
      return XCTFail("no temporary address")
    }
    guard let review = state.nextReview else { return XCTFail("nothing scheduled") }
    XCTAssertLessThan(review, 1_000)
    // Before the review nothing changes, however often the router speaks.
    feed(frame, &state, review - 1)
    XCTAssertEqual(state.configured(at: review - 1).filter(\.temporary).map(\.address), [first])
    // At the review a successor appears while the first is still preferred.
    var probes = 0
    while state.probeTentative(at: review, send: { _ in true }) { probes += 1 }
    let both = state.configured(at: review).filter(\.temporary)
    XCTAssertEqual(both.count, 2)
    XCTAssertEqual(both.first?.address, first)
    XCTAssertEqual(state.configured(at: review + 1).first { $0.address == first }?.use, .preferred)
    guard let second = both.last?.address else { return }
    XCTAssertNotEqual(second, first)
    // The successor is usable before the first is deprecated.
    XCTAssertEqual(state.configured(at: 999).first { $0.address == second }?.use, .preferred)
    XCTAssertEqual(state.configured(at: 1_000).first { $0.address == first }?.use, .deprecated)
    // A router that keeps advertising cannot keep the first one alive.
    feed(frame, &state, 1_500)
    feed(frame, &state, 1_999)
    XCTAssertNotNil(state.configured(at: 1_999).first { $0.address == first })
    XCTAssertNil(state.configured(at: 2_000).first { $0.address == first })
    // The stable address is untouched throughout.
    XCTAssertEqual(state.configured(at: 2_000).filter { !$0.temporary }.map(\.use), [.preferred])
  }

  func testTemporaryAddressesNeverOutliveThePrefix() {
    let policy = AddressGeneration.Temporary(random: counter(), desyncSeconds: 0)
    var state = discovery(opaque(temporary: policy))
    feed(advertisement([(prefixA, 600, 300)]), &state, 0)
    while state.probeTentative(at: 1, send: { _ in true }) {}
    XCTAssertEqual(state.configured(at: 299).filter(\.temporary).map(\.use), [.preferred])
    XCTAssertEqual(state.configured(at: 300).filter(\.temporary).map(\.use), [.deprecated])
    XCTAssertTrue(state.configured(at: 600).isEmpty)
  }

  func testAPrefixAboutToBeDeprecatedGetsNoTemporaryAddress() {
    var state = discovery(opaque(temporary: .init(random: counter())))
    feed(advertisement([(prefixA, 600, 3)]), &state, 0)
    XCTAssertEqual(state.configured(at: 0).map(\.temporary), [false])
    XCTAssertNil(state.nextReview)
  }

  func testDesynchronizationShortensPreferredTimeWithinItsBound() {
    var ends: Set<UInt64> = []
    for seed in 1...12 {
      let policy = AddressGeneration.Temporary(
        random: counter(UInt64(seed)), preferredSeconds: 1_000, validSeconds: 2_000,
        desyncSeconds: 200)
      var state = discovery(opaque(temporary: policy))
      feed(advertisement([(prefixA, 86_400, 14_400)]), &state, 0)
      while state.probeTentative(at: 0, send: { _ in true }) {}
      guard let address = state.configured(at: 0).first(where: \.temporary)?.address else {
        return XCTFail("no temporary address")
      }
      XCTAssertEqual(state.configured(at: 799).first { $0.address == address }?.use, .preferred)
      XCTAssertEqual(state.configured(at: 1_000).first { $0.address == address }?.use, .deprecated)
      // Find where it stopped being preferred.
      var probe = discovery(opaque(temporary: AddressGeneration.Temporary(
        random: counter(UInt64(seed)), preferredSeconds: 1_000, validSeconds: 2_000,
        desyncSeconds: 200)))
      feed(advertisement([(prefixA, 86_400, 14_400)]), &probe, 0)
      while probe.probeTentative(at: 0, send: { _ in true }) {}
      var at: UInt64 = 800
      while probe.configured(at: at).first(where: { $0.address == address })?.use == .preferred {
        at += 1
      }
      ends.insert(at)
    }
    XCTAssertGreaterThan(ends.count, 1, "every host deprecates at the same moment")
  }

  func testARefusedTemporaryAddressIsRedrawnAFixedNumberOfTimes() {
    var state = discovery(
      AddressGeneration(
        stable: { _, _ in [9, 9, 9, 9, 9, 9, 9, 9] }, temporary: .init(random: counter())))
    feed(advertisement([(prefixA, 86_400, 14_400)]), &state, 0)
    // Let the stable address through, refuse every temporary one.
    var now: UInt64 = 1
    var refused: Set<[UInt8]> = []
    var rounds = 0
    while rounds < 40 {
      rounds += 1
      var probe: [UInt8] = []
      guard state.probeTentative(at: now, send: { probe = $0; return true }) else { break }
      let target = Array(probe[62..<78])
      if Array(target[8...]) != [9, 9, 9, 9, 9, 9, 9, 9] {
        let peer = NeighborInterface(mac: [2, 0, 0, 0, 0, 9], address: target)!
        XCTAssertTrue(state.observeConflict(peer.reply(probe)!, at: now))
        XCTAssertTrue(refused.insert(target).inserted)
      }
      now += 2
    }
    XCTAssertGreaterThan(refused.count, 1)
    XCTAssertLessThan(rounds, 40, "temporary addresses are redrawn without end")
    feed(advertisement([(prefixA, 86_400, 14_400)]), &state, now)
    let left = state.configured(at: now + 5)
    XCTAssertEqual(left.filter { $0.use == .preferred }.map(\.temporary), [false])
    XCTAssertTrue(left.filter(\.temporary).allSatisfy { $0.use == .duplicate })
  }

  func testTheRuntimeWakesToReplaceATemporaryAddress() {
    let policy = AddressGeneration.Temporary(
      random: counter(), preferredSeconds: 100, validSeconds: 200, desyncSeconds: 0)
    let runtime = NdRuntime(interface: link, generation: opaque(temporary: policy))!
    XCTAssertTrue(runtime.inputFrame(advertisement([(prefixA, 86_400, 14_400)]), at: 0) { _ in true })
    var now: UInt64 = 0
    var wakes = 0
    // Follow the runtime's own deadlines only.
    while runtime.configured(at: now).filter(\.temporary).count < 2, wakes < 50 {
      guard let next = runtime.service(at: now, emit: { _ in true }) else {
        return XCTFail("no wake while a temporary address is ageing")
      }
      XCTAssertGreaterThan(next, now)
      now = next
      wakes += 1
    }
    XCTAssertLessThan(wakes, 50)
    XCTAssertLessThan(now, 100_000_000_000)
    let temporary = runtime.configured(at: now).filter(\.temporary)
    XCTAssertEqual(temporary.count, 2)
    XCTAssertEqual(temporary.first?.use, .preferred)
  }

  /// Making addresses on an advertisement costs the same whether the link
  /// has advertised one prefix before or as many as the table holds.
  func testAdvertisementCostIsBoundedByTheTableNotByHistory() {
    func measure(prefixes: Int) -> Duration {
      var state = RouterDiscovery(
        link: link, generation: opaque(temporary: .init(random: counter())), capacity: 64)!
      var at = 0
      while at < prefixes {
        let batch = (at..<min(at + 8, prefixes)).map {
          (prefix: prefixA.dropLast() + [UInt8($0)], valid: UInt32(86_400), preferred: UInt32(14_400))
        }
        feed(advertisement(batch.map { (Array($0.prefix), $0.valid, $0.preferred) }), &state, 0)
        at += 8
      }
      let frame = advertisement([(prefixA.dropLast() + [0], 86_400, 14_400)])
      var best = Duration.seconds(1)
      for round in 0..<10 {
        let start = ContinuousClock.now
        for i in 0..<200 { feed(frame, &state, UInt64(round * 200 + i)) }
        best = min(best, ContinuousClock.now - start)
      }
      return best
    }
    let few = measure(prefixes: 1)
    let many = measure(prefixes: 32)
    print("address generation: 200 advertisements \(few) with 1 prefix, \(many) with a full table")
    XCTAssertLessThanOrEqual(many, few * 40 + .milliseconds(2))
  }
}
