import LibTesseraNative
import TarwinTrace
import Testing

// Section 28.3's owner transport for performance samples (OB-136). The
// producer and ring memory are the trace package's kernel-side
// implementation; the consumer is LibTessera's. These tests hold the two to
// one canonical byte contract, including circular representation, exact
// validation, loss visibility, backpressure and replacement consumers.

/// Kernel-backed sample-ring storage and its noncopyable producer, hidden
/// behind class forwarding methods because test macros cannot capture a
/// noncopyable value.
private final class KernelSampleRing {
  let storage: UnsafeMutableRawBufferPointer
  let memory: TarwinTrace.PerformanceSampleRingMemory
  private var producer: TarwinTrace.PerformanceSampleRingProducer

  init?(capacity: UInt64) {
    guard let bytes = TarwinTrace.PerformanceSampleRingLayout.regionBytes(capacity: capacity)
    else { return nil }
    storage = .allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0xee)
    guard let memory = TarwinTrace.PerformanceSampleRingMemory(
      region: storage, capacity: capacity)
    else {
      storage.deallocate()
      return nil
    }
    self.memory = memory
    producer = TarwinTrace.PerformanceSampleRingProducer(memory: memory)
  }

  deinit { storage.deallocate() }

  var producedBytes: UInt64 { producer.producedBytes }

  func publish(_ record: [UInt8], cpu: UInt64 = 0) -> TarwinTrace.PerformanceSampleRingWriteResult {
    producer.publishRecord(cpu: cpu, length: UInt64(record.count)) { record[Int($0)] }
  }

  var serviceView: TarwinTrace.PerformanceSampleRingView? {
    TarwinTrace.PerformanceSampleRingView(mapping: storage)
  }
}

/// The kernel-side reference drain for the same byte evidence, forwarded for
/// direct behavioral parity with LibTessera's independent implementation.
private final class KernelServiceSampleRing {
  private var service: TarwinTrace.PerformanceSampleServiceRing

  init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let service = TarwinTrace.PerformanceSampleServiceRing(mapping: mapping)
    else { return nil }
    self.service = service
  }

  var consumed: UInt64 { service.drain.consumed }

  func step(
    sink: (UInt64, (UInt64) -> UInt8) -> Bool
  ) -> TarwinTrace.PerformanceSampleDrainResult {
    service.step(sink: sink)
  }
}

/// LibTessera's noncopyable reading end, forwarded through a class for the
/// same test-macro reason.
private final class OwnerSampleRing {
  private var reader: PerformanceSampleRingReader

  init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let reader = PerformanceSampleRingReader(mapping: mapping) else { return nil }
    self.reader = reader
  }

  var capacity: UInt64 { reader.capacity }
  var consumed: UInt64 { reader.consumed }
  var isValid: Bool { reader.isValid }
  var lost: UInt64 { reader.lost }
  var unreadBytes: UInt64 { reader.unreadBytes }
  func head() -> UInt64 { reader.head() }

  func step(sink: (UInt64, (UInt64) -> UInt8) -> Bool) -> PerformanceSampleRingStep {
    reader.step(sink: sink)
  }

  func next(into out: UnsafeMutableRawBufferPointer) -> PerformanceSampleRingStep {
    reader.next(into: out)
  }
}

private func sample(
  time: UInt64, target: UInt64 = 44, frameCount: Int = 3, shadowCount: Int = 1
) -> [UInt8] {
  kernelSampleRecord(
    time: time, target: target, backend: 1, sampledPC: 0x4000 + time * 16,
    frames: (0..<frameCount).map { 0x8000 + UInt64($0) * 16 + time },
    shadows: (0..<shadowCount).map { 0x90_0000 + UInt64($0) * 16 + time })
}

private func maximumSample(time: UInt64) -> [UInt8] {
  kernelSampleRecord(
    time: time, target: 44, backend: 1, sampledPC: 0,
    frames: (0..<128).map { 0x1000 + UInt64($0) * 16 },
    shadows: (0..<128).map { 0x80_0000 + UInt64($0) * 16 })
}

@Suite struct PerformanceSampleRingTests {
  @Test func readerAcceptsExactlyTheCanonicalRingGeometryTheKernelWrites() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let libBytes = try #require(
      LibTesseraNative.PerformanceSampleRingLayout.regionBytes(capacity: 4096))
    #expect(
      libBytes
        == TarwinTrace.PerformanceSampleRingLayout.regionBytes(capacity: 4096))
    #expect(LibTesseraNative.PerformanceSampleRingLayout.capacity(of: UnsafeRawBufferPointer(box.storage)) == 4096)
    #expect(PerformanceSample.recordBytes == Int(TarwinTrace.PerformanceSampleLayout.recordBytes))

    // The canonical self-describing bytes: magic, version, maximum record
    // size, capacity and the upper zero word.
    #expect(
      Array(box.storage[0..<16])
        == [0x54, 0x50, 0x53, 0x52, 1, 0, 0x18, 0x08, 0, 0x10, 0, 0, 0, 0, 0, 0])
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    #expect(owner.capacity == 4096 && owner.consumed == 0 && owner.unreadBytes == 0)
    #expect(owner.lost == 0 && owner.isValid)

    // Every header byte is transport evidence. A short mapping, a misaligned
    // one and a capacity outside the fixed geometry are all refused.
    for offset in 0..<16 {
      let saved = box.storage[offset]
      box.storage[offset] = saved ^ 0x80
      #expect(OwnerSampleRing(mapping: box.storage) == nil, "header byte \(offset)")
      box.storage[offset] = saved
    }
    #expect(OwnerSampleRing(mapping: box.storage) != nil)
    let short = UnsafeMutableRawBufferPointer(rebasing: box.storage[0..<box.storage.count - 1])
    #expect(OwnerSampleRing(mapping: short) == nil)
    let extra = UnsafeMutableRawBufferPointer.allocate(byteCount: box.storage.count + 1, alignment: 4096)
    defer { extra.deallocate() }
    extra.initializeMemory(as: UInt8.self, repeating: 0)
    extra.baseAddress!.copyMemory(from: box.storage.baseAddress!, byteCount: box.storage.count)
    let misaligned = UnsafeMutableRawBufferPointer(rebasing: extra[1...])
    #expect(OwnerSampleRing(mapping: misaligned) == nil)
    for capacity in [0, 2048, 4097, 131_072] as [UInt64] {
      #expect(LibTesseraNative.PerformanceSampleRingLayout.regionBytes(capacity: capacity) == nil)
    }
  }

  @Test func tightlyPackedRecordsCrossTheCircularBoundaryAndDecodeAsSamples() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    var output = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
    var crossed = false
    for index in 0..<UInt64(520) {
      let record = sample(
        time: 1_000 + index, frameCount: Int(index % 5), shadowCount: Int(index % 3))
      let start = box.producedBytes & 4095
      if start + UInt64(record.count) > 4096 { crossed = true }
      #expect(box.publish(record) == .stored)
      let step = output.withUnsafeMutableBytes { owner.next(into: $0) }
      #expect(step == .record)
      #expect(Array(output[0..<record.count]) == record)
      let decoded = try output.withUnsafeBytes { bytes in
        try #require(PerformanceSample(UnsafeRawBufferPointer(rebasing: bytes[0..<record.count])))
      }
      #expect(decoded.time == 1_000 + index && decoded.target == 44)
      #expect(owner.consumed == box.producedBytes)
    }
    #expect(crossed)
    #expect(owner.unreadBytes == 0)
    #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .empty)
  }

  @Test func theOwnerReaderAgreesWithTheKernelServiceDrainRecordForRecord() throws {
    let kernelBox = try #require(KernelSampleRing(capacity: 4096))
    let ownerBox = try #require(KernelSampleRing(capacity: 4096))
    let kernelDrain = try #require(KernelServiceSampleRing(mapping: kernelBox.storage))
    let ownerDrain = try #require(OwnerSampleRing(mapping: ownerBox.storage))
    for index in 0..<UInt64(180) {
      let record = sample(
        time: 5_000 + index, frameCount: Int((index + 1) % 6),
        shadowCount: Int((index / 2) % 4))
      #expect(kernelBox.publish(record) == .stored)
      #expect(ownerBox.publish(record) == .stored)

      var kernelRecord = [UInt8]()
      let kernelStep = kernelDrain.step { length, byte in
        kernelRecord = (0..<length).map { byte($0) }
        return true
      }
      var ownerRecord = [UInt8]()
      let ownerStep = ownerDrain.step { length, byte in
        ownerRecord = (0..<length).map { byte($0) }
        return true
      }
      #expect(kernelStep == .progress && ownerStep == .record)
      #expect(kernelRecord == ownerRecord && ownerRecord == record)
      #expect(kernelDrain.consumed == ownerDrain.consumed)
    }
    #expect(kernelDrain.step { _, _ in true } == .empty)
    #expect(ownerDrain.step { _, _ in true } == .empty)
  }

  @Test func backpressureRetriesIdenticalEvidenceBeforeTheSharedTailMoves() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let record = sample(time: 90, frameCount: 2, shadowCount: 1)
    #expect(box.publish(record) == .stored)
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    let kernelView = try #require(box.serviceView)
    var delivered = false
    #expect(
      owner.step { _, _ in
        delivered = true
        return false
      } == .backpressure)
    // The sink saw the stable record even though it refused delivery.
    #expect(delivered)
    #expect(owner.consumed == 0 && kernelView.tail() == 0)
    #expect(owner.unreadBytes == UInt64(record.count))

    var short = [UInt8](repeating: 0, count: record.count - 1)
    #expect(short.withUnsafeMutableBytes { owner.next(into: $0) } == .backpressure)
    #expect(owner.consumed == 0 && kernelView.tail() == 0)

    var output = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
    #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .record)
    #expect(Array(output[0..<record.count]) == record)
    #expect(owner.consumed == UInt64(record.count))
    #expect(kernelView.tail() == UInt64(record.count))
    #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .empty)
  }

  @Test func malformedSharedSampleBytesAreNeitherDeliveredNorSkipped() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let record = sample(time: 91, frameCount: 1, shadowCount: 0)
    #expect(box.publish(record) == .stored)
    // Corrupt a reserved header byte after publication. The reader validates
    // shared evidence itself rather than trusting the producer's earlier check.
    box.storage[Int(LibTesseraNative.PerformanceSampleRingLayout.recordsOffset + 2)] = 1
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    var delivered = false
    #expect(
      owner.step { _, _ in
        delivered = true
        return true
      } == .invalid)
    #expect(!delivered && owner.consumed == 0 && !owner.isValid)
    #expect(owner.step { _, _ in true } == .invalid)
    #expect(try #require(box.serviceView).tail() == 0)
  }

  @Test func aFullRingReportsLossAndRecoversAfterOwnerConsumption() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let first = maximumSample(time: 10)
    let second = maximumSample(time: 11)
    #expect(first.count == PerformanceSample.recordBytes)
    #expect(box.publish(first) == .stored)
    #expect(box.publish(second) == .full)
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    #expect(owner.lost == 1 && owner.unreadBytes == UInt64(first.count))

    var output = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
    #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .record)
    #expect(Array(output[0..<first.count]) == first)
    #expect(box.publish(second) == .stored)
    #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .record)
    #expect(Array(output[0..<second.count]) == second)
    let decoded = try output.withUnsafeBytes { bytes in
      try #require(PerformanceSample(UnsafeRawBufferPointer(rebasing: bytes[0..<second.count])))
    }
    #expect(decoded.time == 11 && decoded.frameCount == 128 && decoded.shadowCount == 128)
    #expect(owner.lost == 1)
  }

  @Test func aReplacementOwnerBeginsAtTheReleasedTail() throws {
    let box = try #require(KernelSampleRing(capacity: 4096))
    let first = sample(time: 20, frameCount: 1, shadowCount: 0)
    let second = sample(time: 21, frameCount: 2, shadowCount: 1)
    #expect(box.publish(first) == .stored)
    #expect(box.publish(second) == .stored)
    var output = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
    do {
      let firstOwner = try #require(OwnerSampleRing(mapping: box.storage))
      #expect(output.withUnsafeMutableBytes { firstOwner.next(into: $0) } == .record)
      #expect(Array(output[0..<first.count]) == first)
    }

    let replacement = try #require(OwnerSampleRing(mapping: box.storage))
    #expect(replacement.consumed == UInt64(first.count))
    #expect(replacement.unreadBytes == UInt64(second.count))
    output.replaceSubrange(0..<output.count, with: repeatElement(0, count: output.count))
    #expect(output.withUnsafeMutableBytes { replacement.next(into: $0) } == .record)
    #expect(Array(output[0..<second.count]) == second)
    #expect(output.withUnsafeMutableBytes { replacement.next(into: $0) } == .empty)
  }

  @Test func theReaderSustainsAWrappedLongHistoryAtTheLargestCapacity() throws {
    let box = try #require(KernelSampleRing(capacity: 65_536))
    let owner = try #require(OwnerSampleRing(mapping: box.storage))
    var output = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
    var checksum: UInt64 = 0
    for index in 0..<UInt64(8_192) {
      let record = sample(
        time: index + 1, frameCount: Int(index % 7), shadowCount: Int((index / 3) % 4))
      #expect(box.publish(record) == .stored)
      #expect(output.withUnsafeMutableBytes { owner.next(into: $0) } == .record)
      let decoded = try output.withUnsafeBytes { bytes in
        try #require(PerformanceSample(UnsafeRawBufferPointer(rebasing: bytes[0..<record.count])))
      }
      checksum &+= decoded.time &+ UInt64(decoded.frameCount) &+ UInt64(decoded.shadowCount)
    }
    // Eight thousand tightly packed records are several circular lifetimes of
    // even the largest ring, while capacity itself changes no per-record work.
    #expect(box.producedBytes > 65_536 * 3)
    #expect(owner.consumed == box.producedBytes && owner.unreadBytes == 0)
    #expect(owner.lost == 0 && checksum != 0)
  }
}
