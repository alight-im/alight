import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class BlockPort: QueueTestRAM, BlockHost {
  let ram = GuestAperture(base: 0, length: 16_384)

  override init() {
    super.init()
    bytes = Array(repeating: 0, count: 16_384)
  }

  var pinned = false
  var pinQueues: [Int] = []
  var resetCount = 0
  var master = false
  var readAnswer: BlockReadAnswer = .failed
  var writeAnswer: BlockIoAnswer = .failed
  var flushAnswer: BlockIoAnswer = .failed
  var rangeAnswer: BlockIoAnswer = .failed
  var reads: [(UInt64, UInt64)] = []
  var writeOffsets: [UInt64] = []
  var writeCount = 0
  var flushes = 0
  var ranges: [(BlockOperation, [BlockRange])] = []
  var waiting: [(Int, Bool)] = []
  var line = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinQueues.append(queue)
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 {
    #expect(pinned)
    return bytes[Int(address)]
  }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    #expect(pinned)
    bytes.replaceSubrange(Int(address)..<(Int(address) + contents.count), with: contents)
  }
  func readBlocks(offset: UInt64, length: UInt64) -> BlockReadAnswer {
    #expect(pinned)
    reads.append((offset, length))
    return readAnswer
  }
  func writeBlocks(offset: UInt64, bytes payload: [UInt8]) -> BlockIoAnswer {
    #expect(pinned)
    writeCount += 1
    guard writeAnswer == .completed else { return writeAnswer }
    writeOffsets.append(offset)
    bytes.replaceSubrange(4096..<(4096 + payload.count), with: payload)
    return .completed
  }
  func flushBlocks() -> BlockIoAnswer {
    #expect(pinned)
    flushes += 1
    return flushAnswer
  }
  func applyBlockRanges(operation: BlockOperation, ranges value: [BlockRange]) -> BlockIoAnswer {
    #expect(pinned)
    guard rangeAnswer == .completed else { return rangeAnswer }
    ranges.append((operation, value))
    return .completed
  }
  func schedule(queue: Int, waiting: Bool) {
    self.waiting.append((queue, waiting))
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func blockBacking(
  capacity: UInt64 = 16, readOnly: Bool = false, flush: Bool = true,
  discard: Bool = true, zero: Bool = true
) -> BlockFeatures {
  BlockFeatures(
    capacity: capacity, readOnly: readOnly, flush: flush, discard: discard, zero: zero,
    maxRanges: 8, maxSectors: 32, unmapZeroes: true)
}

private func requestHeader(_ type: UInt64, _ sector: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 16)
  for index in 0..<4 { bytes[index] = UInt8(truncatingIfNeeded: type >> (index * 8)) }
  for index in 0..<8 { bytes[8 + index] = UInt8(truncatingIfNeeded: sector >> (index * 8)) }
  return bytes
}

private func writeBytes(_ host: BlockPort, _ at: Int, _ bytes: [UInt8]) {
  for (index, byte) in bytes.enumerated() { host.bytes[at + index] = byte }
}

@Test func virtioBlockReadBuffersExactlyAndPublishesStatusLast() {
  let host = BlockPort()
  writeBytes(host, 1024, requestHeader(0, 0))
  host.readAnswer = .data(Array(repeating: 0xa5, count: 512))
  let segments = [
    Segment(address: 1024, length: 16, writable: false),
    Segment(address: 2048, length: 513, writable: true),
  ]
  #expect(
    VirtioBlock.transfer(
      segments: segments, host: host, backing: blockBacking(),
      acceptedFeatures: (1 << 9) | (1 << 13) | (1 << 14)) == .complete(513))
  #expect(host.reads.count == 1)
  #expect(host.reads[0].0 == 0 && host.reads[0].1 == 512)
  #expect(host.bytes[2048] == 0xa5 && host.bytes[2559] == 0xa5 && host.bytes[2560] == 0)

  host.readAnswer = .wait
  let before = host.reads.count
  #expect(
    VirtioBlock.transfer(
      segments: segments, host: host, backing: blockBacking(), acceptedFeatures: 0)
      == .waitForHost)
  #expect(host.reads.count == before + 1)
  #expect(host.bytes[2560] == 0)
}

@Test func virtioBlockWriteAndFlushUseAtomicHostBackpressure() {
  let host = BlockPort()
  writeBytes(host, 1024, requestHeader(1, 1))
  writeBytes(host, 1040, Array(repeating: 77, count: 512))
  let writeChain = [
    Segment(address: 1024, length: 528, writable: false),
    Segment(address: 2048, length: 1, writable: true),
  ]
  host.writeAnswer = .wait
  #expect(
    VirtioBlock.transfer(
      segments: writeChain, host: host, backing: blockBacking(), acceptedFeatures: 0)
      == .waitForHost)
  #expect(host.writeCount == 1 && host.writeOffsets.isEmpty)
  host.writeAnswer = .completed
  #expect(
    VirtioBlock.transfer(
      segments: writeChain, host: host, backing: blockBacking(), acceptedFeatures: 0)
      == .complete(1))
  #expect(host.writeCount == 2 && host.writeOffsets == [512])
  #expect(host.bytes[4096] == 77 && host.bytes[4607] == 77 && host.bytes[2048] == 0)

  writeBytes(host, 1024, requestHeader(4, 0))
  let flushChain = [
    Segment(address: 1024, length: 16, writable: false),
    Segment(address: 2048, length: 1, writable: true),
  ]
  host.flushAnswer = .completed
  #expect(
    VirtioBlock.transfer(
      segments: flushChain, host: host, backing: blockBacking(), acceptedFeatures: 0)
      == .complete(1))
  #expect(host.flushes == 0)
  #expect(host.bytes[2048] == 2)
  #expect(
    VirtioBlock.transfer(
      segments: flushChain, host: host, backing: blockBacking(), acceptedFeatures: 1 << 9)
      == .complete(1))
  #expect(host.flushes == 1)
  #expect(host.bytes[2048] == 0)
}

@Test func virtioBlockDiscardValidatesEveryRangeBeforeHostEffects() throws {
  let host = BlockPort()
  var command = requestHeader(11, 0)
  for _ in 0..<32 { command.append(0) }
  // First range valid; second exceeds the capacity. Neither may be applied.
  command[16] = 0
  command[24] = 1
  command[32] = 16
  command[40] = 1
  writeBytes(host, 1024, command)
  let segments = [
    Segment(address: 1024, length: 48, writable: false),
    Segment(address: 2048, length: 1, writable: true),
  ]
  host.rangeAnswer = .completed
  #expect(
    VirtioBlock.transfer(
      segments: segments, host: host, backing: blockBacking(),
      acceptedFeatures: (1 << 13) | (1 << 14)) == .complete(1))
  #expect(host.ranges.isEmpty && host.bytes[2048] == 1)

  var valid = requestHeader(11, 0)
  for _ in 0..<16 { valid.append(0) }
  valid[24] = 1
  writeBytes(host, 1024, valid)
  #expect(
    VirtioBlock.transfer(
      segments: [Segment(address: 1024, length: 32, writable: false), segments[1]], host: host, backing: blockBacking(),
      acceptedFeatures: 1 << 13) == .complete(1))
  try #require(host.ranges.count == 1)
  #expect(host.ranges[0].0 == .discard)
  #expect(host.ranges[0].1.count == 1)
  #expect(host.ranges[0].1[0].offset == 0 && host.ranges[0].1[0].length == 512)
  #expect(host.bytes[2048] == 0)
}

/// The request shape the device tells its driver (`size_max`, `seg_max`)
/// is the shape it serves: a read of as many data segments as it allows,
/// each as long as it allows, beside the header and the status byte, is
/// answered whole; one more data segment, or a segment one byte longer, is
/// a request the driver was told not to make.
@Test func virtioBlockServesTheLargestRequestItsConfigurationAllows() throws {
  let host = BlockPort()
  host.bytes = Array(repeating: 0, count: 1 << 17)
  let sectors: UInt64 = 1 << 16
  let device = try #require(
    VirtioBlock(
      queueSize: 8, queues: 1, vectors: 2, backing: blockBacking(capacity: sectors), host: host))
  let segmentBytes = try #require(device.function.read(256 + 8, 4))
  let segmentCount = Int(try #require(device.function.read(256 + 12, 4)))
  try #require(segmentBytes % 512 == 0 && UInt64(segmentCount) * segmentBytes <= sectors * 512)
  try #require(4096 + Int(segmentBytes) + 1 < host.bytes.count)

  writeBytes(host, 1024, requestHeader(0, 0))
  let header = Segment(address: 1024, length: 16, writable: false)
  // The data segments share guest memory: only their number and length
  // matter here.
  let data = Segment(address: 4096, length: segmentBytes, writable: true)
  let status = Segment(address: 2048, length: 1, writable: true)
  func read(_ segments: [Segment]) -> QueueTransfer {
    var total: UInt64 = 0
    for segment in segments where segment.writable { total += segment.length }
    host.readAnswer = .data(Array(repeating: 0x6b, count: Int(total - 1)))
    host.bytes[2048] = 0xff
    return VirtioBlock.transfer(
      segments: segments, host: host, backing: blockBacking(capacity: sectors),
      acceptedFeatures: 0)
  }
  let largest = [header] + Array(repeating: data, count: segmentCount) + [status]
  #expect(read(largest) == .complete(UInt64(segmentCount) * segmentBytes + 1))
  #expect(host.bytes[2048] == 0 && host.bytes[4096] == 0x6b)
  #expect(host.reads.last?.1 == UInt64(segmentCount) * segmentBytes)

  let reads = host.reads.count
  #expect(read([header] + Array(repeating: data, count: segmentCount + 1) + [status]) == .invalid)
  let long = Segment(address: 4096, length: segmentBytes + 512, writable: true)
  #expect(read([header, long, status]) == .invalid)
  #expect(host.reads.count == reads)

  // A write of the same shape is taken whole.
  writeBytes(host, 1024, requestHeader(1, 0))
  host.writeAnswer = .completed
  host.bytes[2048] = 0xff
  // The port copies what was written into its memory.
  host.bytes += Array(repeating: 0, count: segmentCount * Int(segmentBytes))
  let source = Segment(address: 4096, length: segmentBytes, writable: false)
  let writes = host.writeCount
  #expect(
    VirtioBlock.transfer(
      segments: [header] + Array(repeating: source, count: segmentCount) + [status], host: host,
      backing: blockBacking(capacity: sectors), acceptedFeatures: 0) == .complete(1))
  #expect(host.bytes[2048] == 0 && host.writeCount == writes + 1)
}

@Test func virtioBlockPublishesCapacityMultiqueueAndWriteZeroesConfiguration() throws {
  let host = BlockPort()
  let backing = blockBacking(capacity: 1234)
  let device = try #require(
    VirtioBlock(queueSize: 8, queues: 3, vectors: 8, backing: backing, host: host))
  #expect(device.queueCount == 3)
  #expect(device.function.read(256, 8) == 1234)
  #expect(device.function.read(256 + 8, 4) == VirtioBlock.segmentBytes)
  #expect(device.function.read(256 + 12, 4) == UInt64(VirtioBlock.segmentLimit))
  #expect(device.function.read(256 + 20, 4) == 4096)
  #expect(device.function.read(256 + 34, 2) == 3)
  #expect(device.function.read(256 + 36, 4) == 32)
  #expect(device.function.read(256 + 40, 4) == 8)
  #expect(device.function.read(256 + 44, 4) == 8)
  #expect(device.function.read(256 + 48, 4) == 32)
  #expect(device.function.read(256 + 52, 4) == 8)
  #expect(device.function.read(256 + 56, 1) == 1)
  #expect(device.function.read(256 + 57, 1) == 0)
  #expect(device.function.read(256 + 58, 1) == 0)
  #expect(device.function.read(256 + 59, 1) == 0)
  #expect(!device.function.write(256 + 32, 1, 1))
}

@Test func virtioBlockMultiqueueRequiresNegotiatedFeature() throws {
  let host = BlockPort()
  let device = try #require(
    VirtioBlock(queueSize: 4, queues: 2, vectors: 8, backing: blockBacking(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // Every offered low feature except MQ (bit 12).
  try #require(put(8, 4, 0) && put(12, 4, 0x6246))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 1))
  try #require(put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  #expect(!put(28, 2, 1))
  #expect(host.pinQueues.isEmpty)
}

@Test func virtioBlockPciServicesIndirectChainsAndEventIndexInterrupts() throws {
  let host = BlockPort()
  let device = try #require(
    VirtioBlock(queueSize: 4, queues: 1, vectors: 8, backing: blockBacking(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // This driver needs neither device-specific feature, but does use both
  // split-ring mechanics the transport offers.
  try #require(put(8, 4, 0) && put(12, 4, (1 << 28) | (1 << 29)))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0])

  func descriptor(
    _ at: UInt64, address: UInt64, length: UInt64, flags: UInt64, next: UInt64 = 0
  ) {
    host.put(at, address, 8)
    host.put(at + 8, length, 4)
    host.put(at + 12, flags, 2)
    host.put(at + 14, next, 2)
  }
  writeBytes(host, 1024, requestHeader(0, 0))
  writeBytes(host, 1536, requestHeader(0, 1))
  // Each chain is one normal header descriptor followed by one indirect
  // reference. WRITE on the first reference is ignored as virtio reserves it.
  descriptor(0, address: 1024, length: 16, flags: 1, next: 1)
  descriptor(16, address: 512, length: 16, flags: 4 | 2)
  descriptor(32, address: 1536, length: 16, flags: 1, next: 3)
  descriptor(48, address: 528, length: 16, flags: 4)
  descriptor(512, address: 2048, length: 513, flags: 2)
  descriptor(528, address: 4096, length: 513, flags: 2)
  host.put(68, 0, 2)
  host.put(70, 2, 2)
  host.put(66, 1, 2)

  host.readAnswer = .data(Array(repeating: 0xa5, count: 512))
  #expect(put(4096, 2, 0))
  #expect(host.reads.count == 1 && host.reads[0].0 == 0 && host.reads[0].1 == 512)
  #expect(host.bytes[2048] == 0xa5 && host.bytes[2559] == 0xa5)
  #expect(host.bytes[2560] == 0)
  #expect(host.load16Acquire(130) == 1)
  #expect(vword(host.bytes, 132, 4) == 0 && vword(host.bytes, 136, 4) == 513)
  #expect(host.load16Acquire(164) == 1)
  // The driver's initial used-event index is zero, so this first publication
  // asserts the legacy interrupt line. Reading ISR clears it again.
  #expect(host.line)
  #expect(bridge.read(address: base + 64, width: 1) == 1 && !host.line)

  host.readAnswer = .data(Array(repeating: 0x5a, count: 512))
  host.put(66, 2, 2)
  host.put(76, 2, 2)
  #expect(put(4096, 2, 0))
  #expect(host.reads.count == 2 && host.reads[1].0 == 512 && host.reads[1].1 == 512)
  #expect(host.bytes[4096] == 0x5a && host.bytes[4607] == 0x5a)
  #expect(host.bytes[4608] == 0)
  #expect(host.load16Acquire(130) == 2)
  #expect(vword(host.bytes, 140, 4) == 2 && vword(host.bytes, 144, 4) == 513)
  #expect(host.load16Acquire(164) == 2)
  // used-event two asks the device to stay silent until a completion is
  // placed at used-ring position two; this one is placed at position one.
  #expect(!host.line)
}

@Test func virtioBlockQueueRetriesAWriteWithoutASecondKick() throws {
  let host = BlockPort()
  let device = try #require(
    VirtioBlock(queueSize: 4, queues: 1, vectors: 8, backing: blockBacking(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // One queue: accept the block-size/flush/discard/write-zeroes low bits and VERSION_1.
  try #require(put(8, 4, 0) && put(12, 4, 0x6246))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0])

  var command = requestHeader(1, 1)
  command.append(contentsOf: Array(repeating: 99, count: 512))
  writeBytes(host, 1024, command)
  host.put(0, 1024, 8)
  host.put(8, 16, 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1040, 8)
  host.put(24, 512, 4)
  host.put(28, 1, 2)
  host.put(30, 2, 2)
  host.put(32, 2048, 8)
  host.put(40, 1, 4)
  host.put(44, 2, 2)
  host.put(66, 1, 1)

  host.writeAnswer = .wait
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 0 && host.waiting[0].1)
  #expect(host.load16Acquire(130) == 0 && host.writeOffsets.isEmpty)

  // The descriptor head is still uncompleted, so a malicious or racing driver
  // may overwrite both the request bytes and descriptor table. Retrying after
  // definite pre-operation backpressure must still be the write snapshot the
  // image already refused, not a reinterpretation of the mutated memory.
  var mutated = requestHeader(4, 0)
  mutated.append(contentsOf: Array(repeating: 55, count: 512))
  writeBytes(host, 1024, mutated)
  host.put(16, 100_000, 8)
  host.writeAnswer = .completed
  #expect(device.resume(queue: 0))
  #expect(host.writeOffsets == [512] && host.bytes[4096] == 99 && host.bytes[4607] == 99)
  #expect(host.bytes[2048] == 0)
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 1)
}

@Test func virtioBlockQueueResetCancelsARetainedWriteAndPermitsReenable() throws {
  let host = BlockPort()
  let device = try #require(
    VirtioBlock(queueSize: 4, queues: 1, vectors: 8, backing: blockBacking(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // The block low feature bits with VERSION_1 and VIRTIO_F_RING_RESET.
  try #require(put(8, 4, 0) && put(12, 4, 0x6246))
  try #require(put(8, 4, 1) && put(12, 4, 0x101))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0])

  // A posted write waits on definite image backpressure; neither ring moves.
  var command = requestHeader(1, 1)
  command.append(contentsOf: Array(repeating: 99, count: 512))
  writeBytes(host, 1024, command)
  host.put(0, 1024, 8)
  host.put(8, 16, 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1040, 8)
  host.put(24, 512, 4)
  host.put(28, 1, 2)
  host.put(30, 2, 2)
  host.put(32, 2048, 8)
  host.put(40, 1, 4)
  host.put(44, 2, 2)
  host.put(66, 1, 1)
  host.writeAnswer = .wait
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 0 && host.waiting[0].1)
  #expect(host.load16Acquire(130) == 0 && host.writeOffsets.isEmpty)

  // Resetting the queue completes synchronously and cancels the retained
  // command: readiness afterwards cannot complete the old epoch's write,
  // publish used state or consume the backing image.
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(bridge.read(address: base + 58, width: 2) == 0)
  host.writeAnswer = .completed
  #expect(!device.resume(queue: 0))
  #expect(host.writeOffsets.isEmpty)
  #expect(host.load16Acquire(130) == 0)

  // The driver configures the new epoch as during initial discovery, posts
  // the write again and is served exactly once from the first kick.
  try #require(put(24, 2, 4))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  #expect(host.pinQueues == [0, 0])
  #expect(put(4096, 2, 0))
  #expect(host.writeOffsets == [512] && host.bytes[4096] == 99 && host.bytes[4607] == 99)
  #expect(host.bytes[2048] == 0)
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 1)
}

private func blockTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func blockScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule for §24.3 virtio-blk: a fixed-size request costs
/// proportionally to its own bytes, not to the number of requests the device
/// has already processed. Noise-resistant batch minima must not grow across the run.
@Test func virtioBlockTransferCostDoesNotGrowWithProcessedCommands() {
  let host = BlockPort()
  writeBytes(host, 1024, requestHeader(1, 1))
  writeBytes(host, 1040, Array(repeating: 55, count: 512))
  let segments = [
    Segment(address: 1024, length: 528, writable: false),
    Segment(address: 2048, length: 1, writable: true),
  ]
  host.writeAnswer = .completed
  var times: [UInt64] = []
  var completed = 0
  var start = blockTimerNanoseconds()
  for iteration in 0..<6_000 {
    if VirtioBlock.transfer(
      segments: segments, host: host, backing: blockBacking(), acceptedFeatures: 0)
      == .complete(1)
    { completed += 1 }
    if (iteration + 1) % 500 == 0 {
      let end = blockTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 6_000)
  print("virtio-blk transfer batch times (ns per 500): \(times)")
  #expect(blockScaleBatchesAreConstant(times, floor: 500_000))
}
