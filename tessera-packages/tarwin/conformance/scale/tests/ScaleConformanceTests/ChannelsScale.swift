import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance over §32's channel populations: the
// maximum 65,536-message queue sustained full, payload and message FIFO
// exact at capacity, and circular-buffer reuse correct over hundreds of
// thousands of wraparounds. Host component evidence; the on-target
// acceptance keys still require execution on Tarwin.

private final class QueueFixture {
  let lengthsCount: Int
  let byteCount: Int
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var src: HandleTable
  var dst: HandleTable
  var queue: ChannelQueue

  init(lengthsCount: Int, byteCount: Int) {
    self.lengthsCount = lengthsCount
    self.byteCount = byteCount
    lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: lengthsCount)
    lengths.initialize(repeating: ChannelSize())
    payload = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
    grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: lengthsCount * 64)
    src = HandleTable(storage: sendCells, salt: 31)!
    dst = HandleTable(storage: receiveCells, salt: 32)!
    queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)!
  }

  var queueCount: Int { queue.count }
  var queueWritable: Bool { queue.writable }
  var queueReadable: Bool { queue.readable }

  func write(_ bytes: [UInt8]) -> ChannelStatus {
    bytes.withUnsafeBytes { b in
      [UInt64]().withUnsafeBufferPointer { n in
        queue.write(b, names: n, from: &src, invalidate: { _ in }) { _ in }
      }
    }
  }

  func read(_ byteCapacity: Int) -> (ChannelStatus, [UInt8], Int) {
    var data = [UInt8](repeating: 0, count: byteCapacity)
    var size = ChannelSize()
    var noNames = [UInt64]()
    let status = data.withUnsafeMutableBytes { b in
      noNames.withUnsafeMutableBufferPointer { n in
        queue.read(into: b, names: n, to: &dst, size: &size)
      }
    }
    return (status, Array(data.prefix(size.bytes)), size.bytes)
  }

  func teardown() {
    queue.closeReceiver { _ in }
    src.drain { _ in }
    dst.drain { _ in }
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }
}

private func sequencedMessage(_ sequence: UInt64, size: Int) -> [UInt8] {
  var message = [UInt8](repeating: 0, count: size)
  for byte in 0..<8 {
    message[byte] = UInt8(truncatingIfNeeded: sequence >> (byte * 8))
  }
  for byte in 8..<size {
    message[byte] = UInt8(truncatingIfNeeded: sequence &+ UInt64(byte))
  }
  return message
}

private func sequenceOf(_ message: [UInt8]) -> UInt64 {
  var sequence: UInt64 = 0
  for byte in 0..<8 {
    sequence |= UInt64(message[byte]) << (byte * 8)
  }
  return sequence
}

@Test func maximumChannelQueueSustainsItsFullPopulationInOrder() {
  // The full §32 configuration: 65,536 messages of 64 bytes fill exactly the
  // 4 MiB payload bound and the maximum message count at once.
  let fixture = QueueFixture(lengthsCount: 65_536, byteCount: 4 * 1024 * 1024)
  var written = 0
  while written < 65_536 {
    let status = fixture.write(sequencedMessage(UInt64(written), size: 64))
    guard status == .ok else { break }
    written += 1
  }
  #expect(written == 65_536)
  #expect(fixture.queueCount == 65_536)
  #expect(!fixture.queueWritable)
  // A full queue refuses the next write without losing what it holds.
  #expect(fixture.write(sequencedMessage(65_536, size: 64)) != .ok)

  var readBack = 0
  while readBack < 65_536 {
    let (status, data, byteCount) = fixture.read(64)
    guard status == .ok else { break }
    #expect(byteCount == 64)
    #expect(sequenceOf(data) == UInt64(readBack))
    // The payload scrambling bytes after the sequence header must survive.
    if data.count == 64 {
      #expect(data[63] == UInt8(truncatingIfNeeded: UInt64(readBack) &+ 63))
    }
    readBack += 1
  }
  #expect(readBack == 65_536)
  #expect(fixture.queueCount == 0)
  fixture.teardown()
}

@Test func channelWraparoundChurnStaysExactOverHundredsOfThousandsOfMessages() {
  let fixture = QueueFixture(lengthsCount: 1_024, byteCount: 1_024 * 64)
  // Keep the queue half full while messages stream through it: every
  // circular position is reused hundreds of times, and sequence order must
  // survive every wraparound.
  var nextWrite: UInt64 = 0
  var nextRead: UInt64 = 0
  for _ in 0..<512 {
    #expect(fixture.write(sequencedMessage(nextWrite, size: 64)) == .ok)
    nextWrite += 1
  }
  let iterations = 200_000
  var failures = 0
  for _ in 0..<iterations {
    let (status, data, _) = fixture.read(64)
    if status != .ok || sequenceOf(data) != nextRead { failures += 1 }
    nextRead += 1
    if fixture.write(sequencedMessage(nextWrite, size: 64)) != .ok { failures += 1 }
    nextWrite += 1
  }
  #expect(failures == 0)
  #expect(fixture.queueCount == 512)
  // Drain the remainder: the tail must be the exact continuation.
  var tail = 0
  while fixture.queueReadable {
    let (status, data, _) = fixture.read(64)
    guard status == .ok else { break }
    #expect(sequenceOf(data) == nextRead)
    nextRead += 1
    tail += 1
  }
  #expect(tail == 512)
  #expect(nextRead == nextWrite)
  fixture.teardown()
}

@Test func variedSizeMessagesFillAndDrainAtScaleWithoutFramingErrors() {
  // The payload budget must hold every byte of the population under test:
  // 8,192 messages of up to 256 bytes plus the queue's framing is inside the
  // 4 MiB maximum queue payload of §32.
  let fixture = QueueFixture(lengthsCount: 8_192, byteCount: 4 * 1024 * 1024)
  // Message sizes cycle through 8…256 bytes in strides; the queue's
  // per-message length framing must return every one exactly.
  var written = 0
  var sizes = [Int]()
  while written < 8_192 {
    let size = 8 + (written % 32) * 8
    guard fixture.write(sequencedMessage(UInt64(written), size: size)) == .ok else { break }
    sizes.append(size)
    written += 1
  }
  #expect(written == 8_192)
  for index in 0..<sizes.count {
    let (status, data, byteCount) = fixture.read(256)
    #expect(status == .ok)
    #expect(byteCount == sizes[index])
    if byteCount == sizes[index] {
      #expect(sequenceOf(data) == UInt64(index))
    }
  }
  #expect(fixture.queueCount == 0)
  fixture.teardown()
}

@Test func maximumSizeChannelMessagesFillThePayloadBudgetExactly() {
  // §32's 65,536-byte message maximum is transport behavior, not only an
  // admission predicate: 64 such messages exactly consume the 4 MiB queue
  // payload budget, every byte framed and returned as its own message.
  let messageSize = 65_536
  let messageCount = 64
  let fixture = QueueFixture(lengthsCount: messageCount, byteCount: 4 * 1024 * 1024)
  var written = 0
  while written < messageCount {
    let status = fixture.write(sequencedMessage(UInt64(written), size: messageSize))
    guard status == .ok else { break }
    written += 1
  }
  #expect(written == messageCount)
  #expect(fixture.queueCount == messageCount)
  #expect(!fixture.queueWritable)

  // One byte beyond the message maximum is out of range and moves nothing,
  // even when the queue is also full.
  let countBeforeRefusal = fixture.queueCount
  #expect(fixture.write(sequencedMessage(999, size: messageSize + 1)) == .outOfRange)
  #expect(fixture.queueCount == countBeforeRefusal)

  var readBack = 0
  var payloadFailures = 0
  while readBack < messageCount {
    let (status, data, byteCount) = fixture.read(messageSize)
    if status != .ok || byteCount != messageSize { payloadFailures += 1 }
    if data.count == messageSize {
      if sequenceOf(data) != UInt64(readBack) { payloadFailures += 1 }
      if data[8] != UInt8(truncatingIfNeeded: UInt64(readBack) &+ 8) { payloadFailures += 1 }
      if data[messageSize / 2] != UInt8(truncatingIfNeeded: UInt64(readBack) &+ UInt64(messageSize / 2)) {
        payloadFailures += 1
      }
      if data[messageSize - 1] != UInt8(truncatingIfNeeded: UInt64(readBack) &+ UInt64(messageSize - 1)) {
        payloadFailures += 1
      }
    }
    readBack += 1
  }
  #expect(payloadFailures == 0)
  #expect(fixture.queueCount == 0)
  fixture.teardown()
}

@Test func defaultChannelQueueSustainsItsConfiguredPopulation() {
  // The composition's default 1,024-message queue is a real population of
  // the same fixed-capacity transport: fill it exactly, probe the refusal,
  // and drain it in order.
  let messageCount = ChannelQueue.defaultMessages
  let fixture = QueueFixture(lengthsCount: messageCount, byteCount: messageCount * 32)
  var written = 0
  while written < messageCount {
    guard fixture.write(sequencedMessage(UInt64(written), size: 32)) == .ok else { break }
    written += 1
  }
  #expect(written == messageCount)
  #expect(fixture.queueCount == messageCount)
  #expect(fixture.write(sequencedMessage(UInt64(messageCount), size: 32)) == .shouldWait)
  var readBack = 0
  var orderFailures = 0
  while fixture.queueReadable {
    let (status, data, byteCount) = fixture.read(32)
    if status != .ok || byteCount != 32 || sequenceOf(data) != UInt64(readBack) {
      orderFailures += 1
    }
    readBack += 1
  }
  #expect(orderFailures == 0)
  #expect(readBack == messageCount)
  fixture.teardown()
}
