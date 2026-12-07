import TarwinTrace
import Testing

@testable import PerfettoExport

private final class KernelUserExportBox {
  let storage: UnsafeMutableRawBufferPointer
  var export: PerfettoKernelUserTraceRing
  var allocator: PerfettoTrackAllocator
  let capacity: UInt64

  init?(rings: UInt64 = 1, capacity: UInt64 = 64, threadCapacity: Int = 8, counterCapacity: Int = 8) {
    guard let bytes = KernelUserTraceRingLayout.regionBytes(rings: rings, capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    func put(_ offset: Int, _ value: UInt64, _ count: Int) {
      for index in 0..<count {
        storage.storeBytes(of: UInt8((value >> UInt64(index * 8)) & 255), toByteOffset: offset + index, as: UInt8.self)
      }
    }
    put(0, UInt64(KernelUserTraceRingLayout.magic), 4)
    put(4, UInt64(KernelUserTraceRingLayout.version), 2)
    put(6, rings, 2)
    put(8, capacity, 4)
    put(12, KernelUserTraceRingLayout.slotBytes, 4)
    guard let allocator = PerfettoTrackAllocator(firstTrack: 3, counterCapacity: counterCapacity),
      let threads = PerfettoKernelUserTraceThreads(capacity: threadCapacity),
      let export = PerfettoKernelUserTraceRing(mapping: storage, ring: 0, threads: threads)
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.export = export
    self.allocator = allocator
    self.capacity = capacity
  }

  deinit { storage.deallocate() }

  private var ringBase: UnsafeMutableRawPointer { storage.baseAddress! + 4096 }

  func write(
    event: UInt64, process: UInt64 = 111, thread: UInt64 = 222,
    monotonic: UInt64 = 44, kind: UserTraceKind = .instant, value: UInt64 = 0
  ) {
    let slot = event & (capacity - 1)
    let slotBase = ringBase + Int(4096 + slot * KernelUserTraceRingLayout.slotBytes)
    for index in 0..<8 {
      slotBase.storeBytes(of: UInt8((process >> UInt64(index * 8)) & 255), toByteOffset: index, as: UInt8.self)
      slotBase.storeBytes(of: UInt8((thread >> UInt64(index * 8)) & 255), toByteOffset: 8 + index, as: UInt8.self)
    }
    let record = slotBase + Int(KernelUserTraceRingLayout.attributionBytes)
    let encoded = encodeUserTraceRecord(
      monotonic, kind, value, 0, 3, { UInt8(97 + Int($0)) },
      4, { UInt8(110 + Int($0)) }, 0, { _ in 0 },
      { offset, byte in record.storeBytes(of: byte, toByteOffset: Int(offset), as: UInt8.self) })
    precondition(encoded)
    let head = event + 1
    for index in 0..<8 {
      ringBase.storeBytes(of: UInt8((head >> UInt64(index * 8)) & 255), toByteOffset: 64 + index, as: UInt8.self)
    }
  }

  func writeLost(_ count: UInt64) {
    for index in 0..<8 {
      ringBase.storeBytes(of: UInt8((count >> UInt64(index * 8)) & 255), toByteOffset: 192 + index, as: UInt8.self)
    }
  }

  func tail() -> UInt64 {
    var tail: UInt64 = 0
    for index in 0..<8 {
      tail |= UInt64(ringBase.load(fromByteOffset: 128 + index, as: UInt8.self)) << UInt64(index * 8)
    }
    return tail
  }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    export.step(allocator: &allocator, sink: sink)
  }
}

@Test func fallbackUserTraceExportsAttributedEventsOnInternedThreadTrack() throws {
  let box = try #require(KernelUserExportBox())
  box.write(event: 0, process: 111, thread: 222, monotonic: 99)
  var packets: [[UInt8]] = []
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  #expect(packets.count == 2)
  #expect(packets[0] == perfettoTrack(3, "fallback thread 222", false))
  #expect(packets[1] == perfettoEvent(
    3, 99, .instant, "abc", "nopq", 0,
    annotations: [("process", 111), ("thread", 222)]))
  #expect(box.export.consumed == 1 && box.tail() == 1)
}

@Test func fallbackThreadAndCounterDeclarationsFollowOutputAcceptanceExactly() throws {
  let box = try #require(KernelUserExportBox())
  box.write(event: 0, monotonic: 1, kind: .counter, value: 9)

  // Refusing the thread declaration interns nothing observably and consumes no event.
  #expect(box.step { _ in false } == .backpressure)
  #expect(box.export.consumed == 0 && box.tail() == 0)

  // Accept the thread declaration, refuse the counter declaration. The retry
  // must not repeat the accepted thread declaration but must offer the
  // counter declaration again.
  var calls = 0
  #expect(box.step { _ in calls += 1; return calls == 1 } == .backpressure)
  var retry: [[UInt8]] = []
  #expect(box.step { packet in
    guard retry.isEmpty else { return false }
    retry.append(packet)
    return true
  } == .backpressure)
  #expect(retry == [perfettoTrack(4, "abc/nopq", true)])
  #expect(box.export.consumed == 0 && box.tail() == 0)

  var finalPackets: [[UInt8]] = []
  #expect(box.step { packet in finalPackets.append(packet); return true } == .progress)
  #expect(finalPackets == [perfettoEvent(
    4, 1, .counter, "abc", "nopq", 9,
    annotations: [("process", 111), ("thread", 222)])])
  #expect(box.export.consumed == 1 && box.tail() == 1)
}

@Test func fallbackExportBoundedThreadTableAndMalformedAttributionFailClosed() throws {
  let box = try #require(KernelUserExportBox(threadCapacity: 0))
  box.write(event: 0)
  #expect(box.step { _ in true } == .invalid)
  #expect(box.export.consumed == 0 && box.tail() == 0)

  let corrupt = try #require(KernelUserExportBox())
  corrupt.write(event: 0, process: 0, thread: 222)
  #expect(corrupt.step { _ in true } == .invalid)
  #expect(corrupt.export.consumed == 0 && corrupt.tail() == 0)
}

@Test func fallbackLossEvidenceIsExportedBeforeNewEvents() throws {
  let box = try #require(KernelUserExportBox())
  box.writeLost(2)
  var packets: [[UInt8]] = []
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  #expect(packets == [perfettoLossMarker()])
  box.write(event: 0)
  #expect(box.step { packet in packets.append(packet); return true } == .progress)
  #expect(packets.count == 3)
}

@Test func fallbackRingTimestampRegressionIsMalformedEvidence() throws {
  let box = try #require(KernelUserExportBox())
  box.write(event: 0, monotonic: 10)
  #expect(box.step { _ in true } == .progress)
  box.write(event: 1, monotonic: 9)
  #expect(box.step { _ in true } == .invalid)
  #expect(box.export.consumed == 1 && box.tail() == 1)
}
