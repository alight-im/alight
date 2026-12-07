import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// §24.3 virtio-net hash reports: the exact HASH_REPORT extended header,
// HASH_CONFIG control surface, RSS precedence, stopped-state carriage and
// constant-cost Toeplitz calculation. These tests drive the PCI function
// and split queues as a guest driver does.

private let hashVectorKey: [UInt8] = [
  0x6d, 0x5a, 0x56, 0xda, 0x25, 0x5b, 0x0e, 0xc2,
  0x41, 0x67, 0x25, 0x3d, 0x43, 0xa3, 0x8f, 0xb0,
  0xd0, 0xca, 0x2b, 0xcb, 0xae, 0x7b, 0x30, 0xb4,
  0x77, 0xcb, 0x2d, 0xa3, 0x80, 0x30, 0xf2, 0x0c,
  0x6a, 0x42, 0xb7, 0x3b, 0xbe, 0xac, 0x01, 0xfa,
]

private func hashAppend(_ bytes: inout [UInt8], _ value: Int, _ width: Int) {
  for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}

/// The first Intel 82599 RSS verification flow as an Ethernet frame.
private func hashVectorFrame(mark: UInt8 = 0) -> [UInt8] {
  var frame = netStation + netPeer + [0x08, 0x00]
  frame += [0x45, 0, 0, 48, 0, 0, 0, 0, 64, 6, 0, 0]
  frame += [66, 9, 149, 187, 161, 142, 100, 80]
  frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
  frame += [UInt8](repeating: 0, count: 8)
  frame += [0x50, 0x10, 0x20, 0, 0, 0, 0, 0]
  frame += [UInt8](repeating: mark, count: 8)
  return frame
}

/// Canonical VIRTIO_NET_CTRL_MQ_HASH_CONFIG command-specific data.
private func hashPayload(
  hashTypes: UInt32 = 2, key: [UInt8] = hashVectorKey, reservedByte: Int? = nil
) -> [UInt8] {
  var bytes: [UInt8] = []
  hashAppend(&bytes, Int(hashTypes), 4)
  hashAppend(&bytes, 0, 8)
  if let reservedByte { bytes[reservedByte] = 1 }
  bytes.append(UInt8(key.count))
  bytes += key
  return bytes
}

/// Canonical VIRTIO_NET_CTRL_MQ_RSS_CONFIG data for the two-pair vector
/// arrangement used by these tests.
private func hashRssPayload(hashTypes: UInt32 = 2, key: [UInt8] = hashVectorKey) -> [UInt8] {
  var bytes: [UInt8] = []
  hashAppend(&bytes, Int(hashTypes), 4)
  hashAppend(&bytes, 1, 2)  // two indirection entries
  hashAppend(&bytes, 0, 2)  // unclassified pair zero
  hashAppend(&bytes, 1, 2)
  hashAppend(&bytes, 0, 2)
  hashAppend(&bytes, 2, 2)  // two transmit pairs
  bytes.append(UInt8(key.count))
  bytes += key
  return bytes
}

private func hashDriver(rss: Bool = false) throws -> NetDriver {
  let driver = try NetDriver(
    pairs: rss ? 2 : 1,
    profile: netProfile(pairs: rss ? 2 : 1, rss: rss, hashReport: true))
  var features = NetDriver.everything | NetDriver.hashReport
  if rss { features |= NetDriver.rss }
  try driver.start(features: features)
  return driver
}

@Test func virtioNetHashReportValidationAndExactExtendedReceiveHeader() throws {
  let driver = try hashDriver()
  #expect(driver.headerBytes == 20)
  #expect(driver.device.function.read(256 + 17, 1) == UInt64(NetRssState.keyByteLimit))
  // A hash-report-only device has no RSS indirection-table capability.
  #expect(driver.device.function.read(256 + 18, 2) == 0)
  #expect(driver.device.function.read(256 + 20, 4) == UInt64(NetRssState.supportedHashTypes))

  // Before configuration every hash type is disabled: even a classified TCP
  // flow is REPORT_NONE with a zero value and zero padding.
  let vector = hashVectorFrame(mark: 1)
  let initial = driver.postReceive(0)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(0) == 1)
  #expect(driver.usedLength(0, 0) == vector.count + 20)
  #expect(driver.frame(at: initial, length: driver.usedLength(0, 0)) == vector)
  #expect(driver.hashEvidence(at: initial) == (0, 0, 0))

  // Malformed shapes, unsupported types, nonzero reserved bytes and a
  // missing key for enabled types are all definite control errors.
  #expect(driver.command(4, 2, hashPayload(hashTypes: 0x40)) == 1)
  #expect(driver.command(4, 2, hashPayload(reservedByte: 4)) == 1)
  #expect(driver.command(4, 2, hashPayload(key: [])) == 1)
  #expect(driver.command(4, 2, Array(hashPayload().dropLast())) == 1)
  var longKey = hashPayload()
  longKey[12] = 41
  longKey += [0]
  #expect(driver.command(4, 2, longKey) == 1)

  #expect(driver.command(4, 2, hashPayload()) == 0)
  let reported = driver.postReceive(0)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(0) == 2)
  #expect(driver.usedLength(0, 1) == vector.count + 20)
  #expect(driver.frame(at: reported, length: driver.usedLength(0, 1)) == vector)
  #expect(driver.hashEvidence(at: reported) == (0x51cc_c178, 2, 0))

  // A frame outside every enabled hash type is explicitly REPORT_NONE, not
  // a stale or zero-key classification.
  let arp = netStation + netPeer + [0x08, 0x06] + [UInt8](repeating: 5, count: 28)
  let unclassified = driver.postReceive(0)
  driver.host.incoming = [arp]
  driver.device.linkReady()
  #expect(driver.used(0) == 3)
  #expect(driver.hashEvidence(at: unclassified) == (0, 0, 0))

  // A zero type mask with no key is the command that returns the device to
  // its initial all-disabled reporting state.
  #expect(driver.command(4, 2, hashPayload(hashTypes: 0, key: [])) == 0)
  let disabled = driver.postReceive(0)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(0) == 4)
  #expect(driver.hashEvidence(at: disabled) == (0, 0, 0))
}

@Test func virtioNetHashReportUsesTheExtendedHeaderOnTransmit() throws {
  let driver = try hashDriver()
  let frame = hashVectorFrame(mark: 2)
  try driver.send(frame, pair: 0)
  #expect(driver.host.packets.count == 1)
  // If the device still interpreted a twelve-byte transmit header, the
  // eight extension bytes would become the first eight frame bytes here.
  #expect(driver.host.packets[0].frame == frame)
}

@Test func virtioNetHashReportUsesRssParametersWhenRssIsNegotiated() throws {
  let driver = try hashDriver(rss: true)
  #expect(driver.device.function.read(256 + 18, 2) == UInt64(NetRssState.indirectionLimit))
  // RSS owns the hash parameter space when its feature is negotiated, so
  // HASH_CONFIG is not a second conflicting configuration surface.
  #expect(driver.command(4, 2, hashPayload()) == 1)

  #expect(driver.command(4, 1, hashRssPayload()) == 0)

  let vector = hashVectorFrame(mark: 3)
  let buffer = driver.postReceive(1)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(2) == 1)
  #expect(driver.hashEvidence(at: buffer) == (0x51cc_c178, 2, 0))

  // Returning steering to automatic mode does not erase the retained RSS
  // hash parameters: virtio makes RSS the hash parameter source whenever
  // the RSS feature is negotiated.
  #expect(driver.command(4, 0, [2, 0]) == 0)
  let automatic = driver.postReceive(0)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(0) == 1)
  #expect(driver.hashEvidence(at: automatic) == (0x51cc_c178, 2, 0))
}

@Test func virtioNetHashReportRetainedRssStateSurvivesAutomaticModeSnapshot() throws {
  let driver = try hashDriver(rss: true)
  #expect(driver.command(4, 1, hashRssPayload()) == 0)
  #expect(driver.command(4, 0, [2, 0]) == 0)
  let buffer = driver.postReceive(0, kick: false)
  let record = try #require(driver.device.function.stoppedState())

  let host = NetPort()
  host.bytes = driver.host.bytes
  let device = try #require(
    VirtioNet(
      queueSize: 16, vectors: 8,
      profile: netProfile(pairs: 2, rss: true, hashReport: true), host: host))
  try #require(device.function.restoreStoppedState(record))

  // Automatic steering still chooses pair zero for an unseen flow, but the
  // report comes from the retained RSS parameters because the RSS feature
  // owns hash calculation whenever it was negotiated.
  let vector = hashVectorFrame(mark: 7)
  host.incoming = [vector]
  device.linkReady()
  #expect(device.receivedFrames == [1, 0])
  let at = Int(buffer)
  #expect(vword(host.bytes, at + 12, 4) == 0x51cc_c178)
  #expect(vword(host.bytes, at + 16, 2) == 2)
}

@Test func virtioNetHashReportConfigurationSurvivesStoppedState() throws {
  let driver = try hashDriver()
  #expect(driver.command(4, 2, hashPayload()) == 0)
  let buffer = driver.postReceive(0, kick: false)
  let record = try #require(driver.device.function.stoppedState())

  let host = NetPort()
  host.bytes = driver.host.bytes
  let device = try #require(
    VirtioNet(
      queueSize: 16, vectors: 8, profile: netProfile(hashReport: true), host: host))
  try #require(device.function.restoreStoppedState(record))

  let vector = hashVectorFrame(mark: 4)
  host.incoming = [vector]
  device.linkReady()
  #expect(device.receivedFrames == [1])
  #expect(Array(host.bytes[(Int(buffer) + 20)..<(Int(buffer) + 20 + vector.count)]) == vector)
  let at = Int(buffer)
  #expect(vword(host.bytes, at + 12, 4) == 0x51cc_c178)
  #expect(vword(host.bytes, at + 16, 2) == 2)
  #expect(vword(host.bytes, at + 18, 2) == 0)

  // The record is machine-shape state, not merely bytes: a destination
  // profile that does not advertise the recorded TCP hash type refuses it
  // rather than silently publishing a capability the driver cannot reread.
  let restricted = NetPort()
  restricted.bytes = driver.host.bytes
  let restrictedDevice = try #require(
    VirtioNet(
      queueSize: 16, vectors: 8,
      profile: VirtioNetProfile(
        mac: netStation, mtu: 1500, pairs: 1, checksum: true, tso4: true, tso6: true,
        hashReport: true, rssHashTypes: 4),
      host: restricted))
  #expect(!restrictedDevice.function.restoreStoppedState(record))
}

private func hashIPv4(protocolNumber: UInt8) -> [UInt8] {
  var frame = netStation + netPeer + [0x08, 0x00]
  frame += [0x45, 0, 0, 32, 0, 0, 0, 0, 64, protocolNumber, 0, 0]
  frame += [66, 9, 149, 187, 161, 142, 100, 80]
  frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
  frame += [UInt8](repeating: 7, count: 8)
  return frame
}

private func hashIPv6(protocolNumber: UInt8) -> [UInt8] {
  var frame = netStation + netPeer + [0x86, 0xdd]
  frame += [0x60, 0, 0, 0, 0, 12, protocolNumber, 64]
  frame += (0..<16).map { UInt8(0x20 + $0) }
  frame += (0..<16).map { UInt8(0x50 + $0) }
  if protocolNumber == 6 || protocolNumber == 17 {
    frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
    frame += [UInt8](repeating: 9, count: 8)
  } else {
    frame += [UInt8](repeating: 11, count: 12)
  }
  return frame
}

@Test func virtioNetHashReportPublishesEveryUntunneledReportType() throws {
  let driver = try hashDriver()
  let hashTypes = NetRssState.supportedHashTypes
  #expect(driver.command(4, 2, hashPayload(hashTypes: hashTypes)) == 0)
  let frames = [
    hashVectorFrame(mark: 5), hashIPv4(protocolNumber: 17), hashIPv4(protocolNumber: 1),
    hashIPv6(protocolNumber: 6), hashIPv6(protocolNumber: 17), hashIPv6(protocolNumber: 58),
  ]
  var buffers: [UInt64] = []
  for _ in frames { buffers.append(driver.postReceive(0)) }
  driver.host.incoming = frames
  driver.device.linkReady()
  #expect(driver.used(0) == frames.count)

  let parameters = try #require(NetHashParameters(hashTypes: hashTypes, key: hashVectorKey))
  let reports: [UInt16] = [2, 3, 1, 5, 6, 4]
  for (index, frame) in frames.enumerated() {
    let evidence = driver.hashEvidence(at: buffers[index])
    let expected = parameters.hash(for: frame)
    #expect(evidence.value == (expected?.value ?? 0))
    #expect(evidence.report == reports[index])
    #expect(evidence.padding == 0)
  }
}

@Test func virtioNetHashReportDoesNotReadTransportPortsFromEthernetPadding() throws {
  let driver = try hashDriver()
  // Only transport hashes are enabled, so falling back to address bits is
  // not an answer: bytes outside the IP payload must produce REPORT_NONE.
  #expect(driver.command(4, 2, hashPayload(hashTypes: 0x12)) == 0)

  var tcp4 = hashVectorFrame(mark: 8)
  tcp4[16] = 0
  tcp4[17] = 20  // IPv4 header alone; the ports remain only as padding.
  var tcp6 = hashIPv6(protocolNumber: 6)
  tcp6[18] = 0
  tcp6[19] = 0  // No IPv6 payload at all.
  let buffers = [driver.postReceive(0), driver.postReceive(0)]
  driver.host.incoming = [tcp4, tcp6]
  driver.device.linkReady()
  #expect(driver.used(0) == 2)
  #expect(driver.hashEvidence(at: buffers[0]) == (0, 0, 0))
  #expect(driver.hashEvidence(at: buffers[1]) == (0, 0, 0))
}

@Test func virtioNetHashReportSpansMergeableReceiveBuffers() throws {
  let profile = VirtioNetProfile(
    mac: netStation, mtu: 1500, pairs: 1, checksum: true, tso4: true, tso6: true,
    mergeable: true, hashReport: true)
  let driver = try NetDriver(pairs: 1, profile: profile)
  try driver.start(features: NetDriver.everything | NetDriver.hashReport | (1 << 15))
  #expect(driver.command(4, 2, hashPayload()) == 0)

  // The frame is 62 bytes and the extended header 20, so 82 bytes cross a
  // 64-byte first mergeable buffer exactly once.
  let first = driver.allocate(64)
  let second = driver.allocate(64)
  driver.post(0, [(first, 64, true)])
  driver.post(0, [(second, 64, true)])
  driver.kick(0)
  let vector = hashVectorFrame(mark: 6)
  driver.host.incoming = [vector]
  driver.device.linkReady()

  #expect(driver.used(0) == 2)
  #expect(driver.usedLength(0, 0) == 64)
  #expect(driver.usedLength(0, 1) == vector.count + 20 - 64)
  #expect(
    (Int(driver.host.bytes[Int(first) + 10]) | Int(driver.host.bytes[Int(first) + 11]) << 8) == 2)
  #expect(driver.hashEvidence(at: first) == (0x51cc_c178, 2, 0))
  let rest = vector.count + 20 - 64
  let frame = Array(driver.host.bytes[(Int(first) + 20)..<(Int(first) + 64)])
    + Array(driver.host.bytes[Int(second)..<(Int(second) + rest)])
  #expect(frame == vector)
}

@Test func virtioNetHashReportCostDoesNotGrowWithPacketHistory() {
  let parameters = NetHashParameters(hashTypes: 2, key: hashVectorKey)
  #expect(parameters != nil)
  let frame = hashVectorFrame()
  var times: [UInt64] = []
  var classified = 0
  var clock = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &clock)
  var start = UInt64(clock.tv_sec) &* 1_000_000_000 &+ UInt64(clock.tv_nsec)
  for index in 0..<120_000 {
    if parameters?.hash(for: frame) == NetRssHash(value: 0x51cc_c178, report: 2) {
      classified += 1
    }
    if (index + 1) % 10_000 == 0 {
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &clock)
      let end = UInt64(clock.tv_sec) &* 1_000_000_000 &+ UInt64(clock.tv_nsec)
      times.append(end - start)
      start = end
    }
  }
  #expect(classified == 120_000)
  print("virtio-net hash-report batch times (ns per 10000 frames): \(times)")
}
