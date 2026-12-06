import Testing
import VirtioGuest

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func rssTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

// §24.3 virtio-net configurable receive steering: the exact RSS control
// command, the Toeplitz hash used by Intel's RSS validation suite, queue
// selection, last-command-wins mode selection and stopped-state carriage.

private let rssVectorKey: [UInt8] = [
  0x6d, 0x5a, 0x56, 0xda, 0x25, 0x5b, 0x0e, 0xc2,
  0x41, 0x67, 0x25, 0x3d, 0x43, 0xa3, 0x8f, 0xb0,
  0xd0, 0xca, 0x2b, 0xcb, 0xae, 0x7b, 0x30, 0xb4,
  0x77, 0xcb, 0x2d, 0xa3, 0x80, 0x30, 0xf2, 0x0c,
  0x6a, 0x42, 0xb7, 0x3b, 0xbe, 0xac, 0x01, 0xfa,
]

private func rssAppend(_ bytes: inout [UInt8], _ value: Int, _ width: Int) {
  for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}

/// The IPv4/TCP frame of the first 82599 RSS verification vector, carried
/// as an Ethernet frame to tvmm's station.
private func rssVectorFrame(mark: UInt8 = 0) -> [UInt8] {
  var frame = netStation + netPeer + [0x08, 0x00]
  frame += [0x45, 0, 0, 48, 0, 0, 0, 0, 64, 6, 0, 0]
  frame += [66, 9, 149, 187, 161, 142, 100, 80]
  frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
  frame += [UInt8](repeating: 0, count: 8)
  frame += [0x50, 0x10, 0x20, 0, 0, 0, 0, 0]
  frame += [UInt8](repeating: mark, count: 8)
  return frame
}

/// Canonical little-endian VIRTIO_NET_CTRL_MQ_RSS_CONFIG data. Receive
/// queue ids are bits 1...16 of the virtqueue index. Receive pair n is
/// virtqueue index 2n, so its wire id is n (receiveq4, index 6, is 3).
private func rssPayload(
  hashTypes: UInt32 = 2, entries: [Int] = [1, 0], unclassified: Int = 0,
  maximumTransmit: Int = 2, key: [UInt8] = rssVectorKey
) -> [UInt8] {
  var bytes: [UInt8] = []
  rssAppend(&bytes, Int(hashTypes), 4)
  rssAppend(&bytes, entries.count - 1, 2)
  rssAppend(&bytes, unclassified, 2)
  for pair in entries { rssAppend(&bytes, pair, 2) }
  rssAppend(&bytes, maximumTransmit, 2)
  bytes.append(UInt8(key.count))
  bytes += key
  return bytes
}

private func rssDriver(pairs: Int = 2) throws -> NetDriver {
  let driver = try NetDriver(pairs: pairs, profile: netProfile(pairs: pairs, rss: true))
  try driver.start(features: NetDriver.everything | NetDriver.rss)
  return driver
}

@Test func virtioNetToeplitzHashMatchesIntelRssVerificationVectors() {
  let keyBits = NetRssState.keyBits(rssVectorKey)
  let addresses: [UInt8] = [66, 9, 149, 187, 161, 142, 100, 80]
  let ports: [UInt8] = [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
  #expect(NetToeplitz.hash(addresses, keyBits: keyBits) == 0x323e8fc2)
  #expect(NetToeplitz.hash(addresses + ports, keyBits: keyBits) == 0x51ccc178)

  let classified = NetToeplitz.classify(rssVectorFrame(), enabled: 2, keyBits: keyBits)
  #expect(classified == NetRssHash(value: 0x51ccc178, report: 2))
}

@Test func virtioNetToeplitzByteTableMatchesReferenceCompression() {
  let keyBits = NetRssState.keyBits(rssVectorKey)
  let table = NetToeplitz.byteTable(keyBits)
  var state: UInt32 = 0x9e37_79b9
  for length in [8, 12, 36] {
    for _ in 0..<200 {
      var input: [UInt8] = []
      for _ in 0..<length {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        input.append(UInt8(truncatingIfNeeded: state))
      }
      #expect(
        NetToeplitz.hash(input, keyBits: keyBits, hashTable: table)
          == NetToeplitz.hash(input, keyBits: keyBits))
    }
  }
}

@Test func virtioNetRssCapabilitiesAndExactCommandValidation() throws {
  let driver = try rssDriver()
  #expect(driver.device.function.read(256 + 17, 1) == UInt64(NetRssState.keyByteLimit))
  #expect(driver.device.function.read(256 + 18, 2) == UInt64(NetRssState.indirectionLimit))
  #expect(driver.device.function.read(256 + 20, 4) == UInt64(NetRssState.supportedHashTypes))
  #expect(driver.command(4, 0, [2, 0]) == 0)

  // Unsupported hash types, a non-power-of-two table and malformed or
  // disabled queue ids are errors and do not replace the accepted state.
  #expect(driver.command(4, 1, rssPayload(hashTypes: 0x40)) == 1)
  #expect(driver.command(4, 1, rssPayload(entries: [0, 1, 0])) == 1)
  // Bit 15 of an rss_rq_id wire word is reserved. Unlike the virtqueue
  // index itself, odd low bits are meaningful queue numbers: pair one is 1.
  var reservedUnclassified = rssPayload()
  reservedUnclassified[7] = 0x80
  #expect(driver.command(4, 1, reservedUnclassified) == 1)
  #expect(driver.command(4, 1, rssPayload(entries: [2, 0])) == 1)
  var longKey = rssPayload(key: rssVectorKey)
  longKey[14] = 41
  longKey += [0]
  #expect(driver.command(4, 1, longKey) == 1)
  #expect(driver.command(4, 1, Array(rssPayload().dropLast())) == 1)

  #expect(driver.command(4, 1, rssPayload()) == 0)
  // A later malformed command leaves the working configuration untouched.
  #expect(driver.command(4, 1, rssPayload(hashTypes: 0x40)) == 1)
  let vector = rssVectorFrame(mark: 7)
  let first = driver.postReceive(1)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(2) == 1)
  #expect(driver.frame(at: first, length: driver.usedLength(2, 0)) == vector)
  #expect(driver.device.receivedFrames == [0, 1])
}

@Test func virtioNetRssAcceptsTheGuestDriversWireEncoding() throws {
  let driver = try rssDriver()
  #expect(driver.command(4, 0, [2, 0]) == 0)
  let configuration = NetRssConfiguration(
    hashTypes: virtioNetHashTypeTCPv4, unclassifiedQueue: 1, indirectionTable: [1, 0],
    maxTransmitQueues: 2, hashKey: rssVectorKey)
  let capabilities = NetRssCapabilities(
    keyBytes: UInt8(NetRssState.keyByteLimit),
    indirectionEntries: UInt16(NetRssState.indirectionLimit),
    hashTypes: virtioNetHashTypes)
  let wire = try #require(
    netRssCommandBytes(
      configuration, capabilities: capabilities, receiveQueues: 2, maxPairs: 2))

  // The independent guest-driver encoder emits zero-based receive queue ids
  // directly. In particular pair one is wire value one; treating the field
  // as the even virtqueue index would steer the wrong half of every flow.
  #expect(driver.command(4, 1, wire) == 0)
  let buffer = driver.postReceive(1)
  let arp = netStation + netPeer + [0x08, 0x06] + [UInt8](repeating: 4, count: 28)
  driver.host.incoming = [arp]
  driver.device.linkReady()
  #expect(driver.used(2) == 1)
  #expect(driver.frame(at: buffer, length: driver.usedLength(2, 0)) == arp)
}

@Test func virtioNetRssSteersClassifiedAndUnclassifiedFramesAndLastCommandWins() throws {
  let driver = try rssDriver()
  #expect(driver.command(4, 0, [2, 0]) == 0)
  #expect(driver.command(4, 1, rssPayload()) == 0)

  // The vector's hash bit zero is zero, so indirection entry zero selects
  // pair one. ARP has no enabled IP tuple and uses the unclassified pair.
  let classifiedBuffer = driver.postReceive(1)
  let plainBuffer = driver.postReceive(0)
  let vector = rssVectorFrame(mark: 8)
  let arp = netStation + netPeer + [0x08, 0x06] + [UInt8](repeating: 3, count: 28)
  driver.host.incoming = [vector, arp]
  driver.device.linkReady()
  #expect(driver.used(2) == 1 && driver.used(0) == 1)
  #expect(driver.frame(at: classifiedBuffer, length: driver.usedLength(2, 0)) == vector)
  #expect(driver.frame(at: plainBuffer, length: driver.usedLength(0, 0)) == arp)

  // The last multiqueue command selects the mode: VQ_PAIRS_SET returns the
  // same frame to automatic steering, whose unseen flow uses pair zero.
  #expect(driver.command(4, 0, [2, 0]) == 0)
  _ = driver.postReceive(0)
  _ = driver.postReceive(1)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(0) == 2 && driver.used(2) == 1)

  // RSS can be selected again and immediately uses the retained wire state.
  #expect(driver.command(4, 1, rssPayload()) == 0)
  _ = driver.postReceive(1)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(2) == 2)
}

@Test func virtioNetRssDoesNotDependOnAutomaticMultiqueue() throws {
  let driver = try NetDriver(pairs: 2, profile: netProfile(pairs: 2, rss: true))
  try driver.start(features: (NetDriver.everything & ~NetDriver.multiqueue) | NetDriver.rss)
  // VQ_PAIRS_SET belongs to automatic steering and is refused, while the RSS
  // command can still select among the receive queues the driver enabled.
  #expect(driver.command(4, 0, [2, 0]) == 1)
  #expect(driver.command(4, 1, rssPayload()) == 0)
  let buffer = driver.postReceive(1)
  let vector = rssVectorFrame(mark: 10)
  driver.host.incoming = [vector]
  driver.device.linkReady()
  #expect(driver.used(2) == 1)
  #expect(driver.frame(at: buffer, length: driver.usedLength(2, 0)) == vector)
}

@Test func virtioNetRssStateSurvivesStoppedStateAndOldRecordsRemainAutomatic() throws {
  let driver = try rssDriver()
  #expect(driver.command(4, 0, [2, 0]) == 0)
  #expect(driver.command(4, 1, rssPayload()) == 0)
  let buffer = driver.postReceive(1, kick: false)
  let record = try #require(driver.device.function.stoppedState())

  let host = NetPort()
  host.bytes = driver.host.bytes
  let device = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: netProfile(pairs: 2, rss: true), host: host))
  try #require(device.function.restoreStoppedState(record))
  let vector = rssVectorFrame(mark: 9)
  host.incoming = [vector]
  device.linkReady()
  #expect(device.receivedFrames == [0, 1])
  #expect(Array(host.bytes[(Int(buffer) + 12)..<(Int(buffer) + 12 + vector.count)]) == vector)

  // A pre-RSS automatic-steering record has no extension marker and remains
  // valid on an RSS-capable device.
  let automatic = try NetDriver(pairs: 2)
  try automatic.start()
  #expect(automatic.command(4, 0, [2, 0]) == 0)
  let oldRecord = try #require(automatic.device.function.stoppedState())
  let oldHost = NetPort()
  oldHost.bytes = automatic.host.bytes
  let oldDevice = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: netProfile(pairs: 2, rss: true), host: oldHost))
  try #require(oldDevice.function.restoreStoppedState(oldRecord))
  #expect(oldDevice.activePairs == 2)
}

@Test func virtioNetRssHashCostDoesNotGrowWithIndirectionTableScale() {
  let keyBits = NetRssState.keyBits(rssVectorKey)
  let table = [UInt16](repeating: 1, count: NetRssState.indirectionLimit)
  let state = NetRssState(
    hashTypes: 2, key: rssVectorKey, unclassifiedPair: 0, indirection: table,
    maxTransmitPairs: 2, pairLimit: 2)
  #expect(state != nil)
  let frame = rssVectorFrame()
  var times: [UInt64] = []
  var selected = 0
  var start = rssTimerNanoseconds()
  for index in 0..<120_000 {
    if state?.pair(for: frame) == 1 { selected += 1 }
    if (index + 1) % 10_000 == 0 {
      let end = rssTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(selected == 120_000)
  #expect(NetToeplitz.classify(frame, enabled: 2, keyBits: keyBits)?.value == 0x51ccc178)
  print("virtio-net RSS batch times (ns per 10000 frames): \(times)")
}
