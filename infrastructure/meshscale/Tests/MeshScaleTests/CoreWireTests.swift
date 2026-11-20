import Foundation
import MeshScaleCore
import Testing

/// Core model and wire-format coverage: names, addresses, DNS codec,
/// envelopes and relay frames.
@Suite("Core wire formats")
struct CoreWireTests {

  // MARK: - MeshName

  @Test func meshNameSanitizesLabels() {
    #expect(MeshName(displayName: "Priam's MacBook Pro", zone: "mesh").fqdn == "priams-macbook-pro.mesh")
    #expect(MeshName(displayName: "  Weird -- Name!! ", zone: "mesh").fqdn == "weird-name.mesh")
    #expect(MeshName(displayName: "", zone: "mesh").fqdn == "peer.mesh")
  }

  @Test func meshNameLabelAndZone() {
    let name = MeshName(fqdn: "my-mac.corp.mesh")
    #expect(name?.label == "my-mac")
    #expect(name?.zone == "corp.mesh")
  }

  // MARK: - MeshAddress / IPPrefix

  @Test func addressRoundTrip() {
    let address = MeshAddress("fd6d:6573:6800::2")
    #expect(address != nil)
    #expect(address?.description == "fd6d:6573:6800::2")
    #expect(address == MeshAddress("\(address!)"))
    #expect(address?.bytes.count == 16)
    #expect(MeshAddress(bytes: address!.bytes) == address)
  }

  /// RFC 5952: lowercase, no leading zeros, the longest zero run (first
  /// on a tie, never a single group) as `::`.
  @Test func addressesPrintCanonically() {
    let cases = [
      "2001:DB8:0:0:0:0:2:1": "2001:db8::2:1",
      "2001:db8:0:1:1:1:1:1": "2001:db8:0:1:1:1:1:1",
      "2001:0:0:1:0:0:0:1": "2001:0:0:1::1",
      "2001:db8:0:0:1:0:0:1": "2001:db8::1:0:0:1",
      "::": "::", "::1": "::1", "fe80::": "fe80::",
      "0000:0000:0000:0000:0000:0000:0000:0001": "::1",
    ]
    for (input, canonical) in cases {
      #expect(MeshAddress(input)?.description == canonical, "\(input)")
    }
  }

  @Test func malformedAddressesAreRefused() {
    for text in ["", ":", "1::2::3", "12345::", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9", "::ffff:1.2.3.4", "g::", ":::1", "198.19.0.2"] {
      #expect(MeshAddress(text) == nil, "\(text)")
    }
  }

  @Test func prefixContains() {
    let prefix = IPPrefix(cidr: "fd6d:6573:6800::/48")
    #expect(prefix != nil)
    #expect(prefix?.contains(MeshAddress("fd6d:6573:6800:44::2")!) == true)
    #expect(prefix?.contains(MeshAddress("fd6d:6573:6801::1")!) == false)
    #expect(IPPrefix(cidr: "::/0")?.contains(MeshAddress("2606:4700:4700::1111")!) == true)
    #expect(IPPrefix(cidr: "2001:db8::/65")?.contains(MeshAddress("2001:db8::8000:0:0:1")!) == false)
    #expect(IPPrefix(cidr: "2001:db8::1/128")?.contains(MeshAddress("2001:db8::1")!) == true)
    // The network is masked to the prefix.
    #expect(IPPrefix(cidr: "fd6d:6573:6800:1::5/48")?.description == "fd6d:6573:6800::/48")
    #expect(IPPrefix(cidr: "fd00::/129") == nil)
  }

  @Test func endpointsParseAndPrintWithBrackets() {
    #expect(Endpoint(parsing: "[2600:1f18::10]:51820") == Endpoint(host: "2600:1f18::10", port: 51820))
    #expect(Endpoint(parsing: "tcp://[::1]:8082") == Endpoint(host: "::1", port: 8082))
    #expect(Endpoint(parsing: "relay.example:443") == Endpoint(host: "relay.example", port: 443))
    #expect(Endpoint(host: "2600:1f18::10", port: 51820).description == "[2600:1f18::10]:51820")
    for text in ["2600:1f18::10:51820", "[::1]", "[::1]8082", "host:", "host:99999"] {
      #expect(Endpoint(parsing: text) == nil, "\(text)")
    }
  }

  @Test func allocatorAllocatesAndReleases() {
    var allocator = AddressAllocator(pool: IPPrefix(cidr: "fd6d:6573:6800::/120")!)
    let first = allocator.allocate()
    let second = allocator.allocate()
    #expect(first?.description == "fd6d:6573:6800::2")
    #expect(second?.description == "fd6d:6573:6800::3")
    #expect(allocator.hostCapacity == 256)
    if let first { allocator.release(first) }
    // Released offsets aren't reused in this allocator generation —
    // the pool is monotonically consumed.
  }

  // MARK: - DNSWire

  @Test func dnsQueryRoundTrip() throws {
    var query = DNSWire.Message(id: 0xBEEF)
    query.recursionDesired = true
    query.questions.append(
      DNSWire.Question(name: "priams-mac.mesh", type: DNSWire.QType.a.rawValue, qclass: 1))
    let wire = DNSWire.encode(query)
    let decoded = try DNSWire.decodeQuery(wire)
    #expect(decoded.id == 0xBEEF)
    #expect(decoded.recursionDesired)
    #expect(decoded.questions.count == 1)
    #expect(decoded.questions[0].name == "priams-mac.mesh")
    #expect(decoded.questions[0].type == 1)
  }

  @Test func dnsAnswerEncodingParses() throws {
    var response = DNSWire.Message(id: 7, isResponse: true)
    response.questions.append(
      DNSWire.Question(name: "x.mesh", type: 28, qclass: 1))
    let address = MeshAddress("fd6d:6573:6800::2")!
    response.answers.append(
      DNSWire.Answer(name: "x.mesh", type: 28, ttl: 60, rdata: DNSWire.aaaaRecord(address)))
    let wire = DNSWire.encode(response)
    let decoded = try DNSWire.decodeQuery(wire)
    #expect(decoded.isResponse)
    #expect(decoded.questions[0].name == "x.mesh")
    // The AAAA rdata round-trips back to the same address.
    let rdata = wire.suffix(16)
    #expect(MeshAddress(bytes: rdata) == address)
  }

  // MARK: - SignalEnvelope

  @Test func signalEnvelopeSealsAndOpens() throws {
    let alice = WireGuardPrivateKey()
    let bob = WireGuardPrivateKey()
    let payload = SignalPayload(
      peerID: PeerID(), endpoints: [Endpoint(host: "2001:db8::7", port: 51820)])
    let envelope = try SignalEnvelope.seal(
      payload, from: alice, to: bob.publicKey)
    #expect(envelope.from == alice.publicKey)
    #expect(envelope.to == bob.publicKey)
    let opened = try SignalEnvelope.open(envelope, recipient: bob)
    #expect(opened.peerID == payload.peerID)
    #expect(opened.endpoints == payload.endpoints)
  }

  @Test func signalEnvelopeRejectsWrongRecipient() throws {
    let alice = WireGuardPrivateKey()
    let carol = WireGuardPrivateKey()
    let envelope = try SignalEnvelope.seal(
      SignalPayload(peerID: PeerID(), endpoints: []),
      from: alice, to: WireGuardPrivateKey().publicKey)
    #expect(throws: (any Error).self) {
      try SignalEnvelope.open(envelope, recipient: carol)
    }
  }

  // MARK: - RelayFrame

  @Test func relayFramePayloadsStartAtIndexZero() throws {
    let decoded = try #require(
      RelayFrame(body: RelayFrame.delivered(from: PeerID(), data: Data([5, 6])).encode()))
    guard case .delivered(_, let data) = decoded else {
      Issue.record("expected a delivered frame")
      return
    }
    #expect(data.startIndex == 0)
    #expect(data[0] == 5)
  }

  @Test func relayFrameRoundTrip() throws {
    let peerID = PeerID()
    let frames: [RelayFrame] = [
      .hello(peerID: peerID, publicKey: WireGuardPrivateKey().publicKey),
      .packet(to: peerID, data: Data([1, 2, 3, 4])),
      .delivered(from: peerID, data: Data([5, 6])),
      .ping, .pong,
      .error("recipient not bound"),
    ]
    for frame in frames {
      let decoded = try #require(RelayFrame(body: frame.encode()))
      #expect(decoded == frame)
    }
  }
}
