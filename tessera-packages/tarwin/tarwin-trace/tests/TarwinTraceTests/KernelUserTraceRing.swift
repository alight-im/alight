import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func kernelUserTraceBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class TestKernelUserTraceDirectory {
  let storage: RingStorage
  let view: KernelUserTraceRingView
  var service: KernelUserTraceServiceRing

  init?(rings: UInt64 = 2, capacity: UInt64 = 64, ring: UInt64 = 0) {
    guard let bytes = KernelUserTraceRingLayout.regionBytes(rings: rings, capacity: capacity),
      let ringBytes = KernelUserTraceRingLayout.ringBytes(capacity: capacity)
    else { return nil }
    let storage = RingStorage(bytes: bytes, fill: 0)
    func put(_ offset: Int, _ value: UInt64, _ bytes: Int) {
      for index in 0..<bytes {
        storage.buffer[offset + index] = UInt8((value >> UInt64(index * 8)) & 255)
      }
    }
    put(0, UInt64(KernelUserTraceRingLayout.magic), 4)
    put(4, UInt64(KernelUserTraceRingLayout.version), 2)
    put(6, rings, 2)
    put(8, capacity, 4)
    put(12, KernelUserTraceRingLayout.slotBytes, 4)
    guard let view = KernelUserTraceRingView(mapping: storage.buffer),
      let service = KernelUserTraceServiceRing(mapping: storage.buffer, ring: ring),
      ringBytes == view.capacity * KernelUserTraceRingLayout.slotBytes + 4096
        || ringBytes > view.capacity * KernelUserTraceRingLayout.slotBytes
    else { return nil }
    self.storage = storage
    self.view = view
    self.service = service
  }

  private func ringBase(_ ring: UInt64 = 0) -> UnsafeMutableRawPointer {
    storage.buffer.baseAddress! + Int(4096 + ring * ((4096 + view.capacity * 272 + 4095) / 4096) * 4096)
  }

  func write(
    ring: UInt64 = 0, event: UInt64 = 0, process: UInt64 = 100, thread: UInt64 = 200,
    monotonic: UInt64 = 900, kind: UserTraceKind = .counter, value: UInt64 = 7
  ) {
    let slot = event & (view.capacity - 1)
    let slotBase = ringBase(ring) + Int(4096 + slot * 272)
    for index in 0..<8 {
      slotBase.storeBytes(
        of: UInt8((process >> UInt64(index * 8)) & 255), toByteOffset: index, as: UInt8.self)
      slotBase.storeBytes(
        of: UInt8((thread >> UInt64(index * 8)) & 255), toByteOffset: 8 + index, as: UInt8.self)
    }
    let record = slotBase + 16
    let encoded = encodeUserTraceRecord(
      monotonic, kind, value, 0, 3, { UInt8(97 + Int($0)) },
      4, { UInt8(110 + Int($0)) }, 0, { _ in 0 },
      { offset, byte in record.storeBytes(of: byte, toByteOffset: Int(offset), as: UInt8.self) })
    precondition(encoded)
    ringWord(ringBase(ring), KernelUserTraceRingLayout.headOffset).pointee.store(
      event + 1, ordering: .releasing)
  }

  func take(accept: Bool = true) -> (result: UserTraceDrainResult, slot: KernelUserTraceSlot?) {
    var taken: KernelUserTraceSlot?
    let result = service.step { _, slot in
      if accept { taken = slot }
      return accept
    }
    return (result, taken)
  }
}

@Test func kernelUserTraceDirectoryHasCanonicalGeometryAndWaitingState() throws {
  #expect(KernelUserTraceRingLayout.regionBytes(rings: 0, capacity: 64) == nil)
  #expect(KernelUserTraceRingLayout.regionBytes(rings: 1, capacity: 63) == nil)
  #expect(KernelUserTraceRingLayout.regionBytes(rings: 4097, capacity: 64) == nil)
  let bytes = try #require(KernelUserTraceRingLayout.regionBytes(rings: 2, capacity: 64))
  let ringBytes = try #require(KernelUserTraceRingLayout.ringBytes(capacity: 64))
  #expect(bytes == 4096 + 2 * ringBytes)
  #expect(ringBytes % 4096 == 0)

  let box = try #require(TestKernelUserTraceDirectory())
  #expect(box.view.rings == 2 && box.view.capacity == 64)
  #expect(box.view.head(ring: 0) == 0 && box.view.tail(ring: 0) == 0)
  #expect(box.view.lost(ring: 0) == 0 && !box.view.waiting)
  box.view.announceWaiting()
  #expect(box.view.waiting)
  #expect(box.view.head(ring: 2) == nil && box.view.copyByte(ring: 2, slot: 0, index: 0) == nil)
}

@Test func fallbackSlotsCarryKernelAttributionAndValidateBeforeTailPublication() throws {
  let box = try #require(TestKernelUserTraceDirectory())
  box.write(process: 111, thread: 222, monotonic: 901)
  let first = box.take()
  #expect(first.result == .progress)
  let slot = try #require(first.slot)
  #expect(slot.process == 111 && slot.thread == 222)
  #expect(slot.record.header.kind == .counter && slot.record.header.monotonicNanos == 901)
  #expect(slot.record.header.value == 7)
  #expect(box.view.tail(ring: 0) == 1)

  box.write(event: 1, process: 112, thread: 223, monotonic: 902)
  let blocked = box.take(accept: false)
  #expect(blocked.result == .backpressure && blocked.slot == nil)
  #expect(box.view.tail(ring: 0) == 1)
  #expect(box.take().result == .progress)
  #expect(box.view.tail(ring: 0) == 2)

  // Attribution is kernel evidence: a zero object identity cannot be exported
  // as a real process or thread and must not be consumed.
  box.write(event: 2, process: 0, thread: 224, monotonic: 903)
  #expect(box.take().result == .invalid)
  #expect(box.view.tail(ring: 0) == 2)
}

@Test func fallbackDrainRejectsCorruptEvidenceAndResumesAtPublishedTail() throws {
  let box = try #require(TestKernelUserTraceDirectory())
  box.write(monotonic: 950)
  #expect(box.view.ringMappingBase(0) != nil)
  box.storage.buffer[Int(4096 + 4096 + 16)] = 0  // first ring, slot zero, record format byte
  #expect(box.take().result == .invalid)
  #expect(box.view.tail(ring: 0) == 0)

  // A torn or hostile head can never make the service skip or consume slots.
  box.storage.buffer[Int(4096 + 4096 + 16)] = 1
  ringWord(box.storage.buffer.baseAddress! + 4096, KernelUserTraceRingLayout.headOffset).pointee.store(
    box.view.capacity + 1, ordering: .releasing)
  #expect(box.take().result == .invalid)
  ringWord(box.storage.buffer.baseAddress! + 4096, KernelUserTraceRingLayout.headOffset).pointee.store(1, ordering: .releasing)
  #expect(box.take().result == .progress)
  #expect(box.view.tail(ring: 0) == 1)

  // A replacement service composition resumes at the already published tail.
  guard var replacement = KernelUserTraceServiceRing(mapping: box.storage.buffer, ring: 0) else {
    Issue.record("fallback service did not resume")
    return
  }
  box.write(event: 1, monotonic: 951)
  var monotonic: UInt64 = 0
  #expect(replacement.step { _, slot in
    monotonic = slot.record.header.monotonicNanos
    return true
  } == .progress)
  #expect(monotonic == 951 && box.view.tail(ring: 0) == 2)
}

@Test func fallbackDrainCostIsConstantAcrossWrappedHistoryAndCapacity() throws {
  for capacity in [UInt64(64), UInt64(1024)] {
    let box = try #require(TestKernelUserTraceDirectory(capacity: capacity))
    var cursor: UInt64 = 0
    // Wrap twice while draining, then measure the same bounded operation. The
    // assertion is behavioral scale evidence: every one of many historical
    // positions is consumed exactly once and no scan is needed to do so.
    while cursor < capacity * 2 {
      if cursor >= capacity { #expect(box.take().result == .progress) }
      box.write(event: cursor, monotonic: cursor)
      cursor += 1
    }
    var accepted: UInt64 = 0
    while accepted < capacity {
      #expect(box.take().result == .progress)
      accepted += 1
    }
    #expect(box.view.tail(ring: 0) == cursor)
    box.write(event: cursor, monotonic: cursor)
    #expect(box.take().result == .progress)
  }
}

/// Scale benchmark for the service drain of a kernel-produced fallback user
/// ring. A step copies and validates one fixed 272-byte attributed slot and
/// publishes one tail. Neither the capacity nor the number of events already
/// carried by the ring may make that step scan or slow down.
@Test func kernelUserTraceFallbackDrainCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(TestKernelUserTraceDirectory(capacity: capacity))
    var produced: UInt64 = 0
    for _ in 0..<history {
      box.write(event: produced, monotonic: produced)
      #expect(box.take().result == .progress)
      produced += 1
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        box.write(event: produced, monotonic: produced)
        produced += 1
      }
      let start = kernelUserTraceBenchmarkNanoseconds()
      while box.take().result == .progress { drained += 1 }
      best = min(best, kernelUserTraceBenchmarkNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("kernel fallback user trace drain: 64-slot ring \(small) ns/event; 65,536-slot ring after 20,000 events \(large) ns/event")
  // Both paths copy the same fixed attributed slot and perform the same two
  // cursor operations. The shared-machine allowance distinguishes a scan of
  // ring capacity or export history from noise in an unoptimized test build.
  #expect(large <= small * 8 + 20_000)
}

private final class TestKernelUserTraceProducerBox {
  let storage: RingStorage
  let memory: KernelUserTraceRingMemory
  let view: KernelUserTraceRingView
  private var producer: KernelUserTraceRingProducer
  var service: KernelUserTraceServiceRing

  init?(rings: UInt64 = 2, capacity: UInt64 = 64, ring: UInt64 = 0) {
    guard let bytes = KernelUserTraceRingLayout.regionBytes(rings: rings, capacity: capacity)
    else { return nil }
    let storage = RingStorage(bytes: bytes, fill: 0xA5)
    guard let memory = KernelUserTraceRingMemory(
      region: storage.buffer, rings: rings, capacity: capacity),
      let view = KernelUserTraceRingView(mapping: storage.buffer),
      let producer = KernelUserTraceRingProducer(memory: memory, ring: ring),
      let service = KernelUserTraceServiceRing(mapping: storage.buffer, ring: ring)
    else { return nil }
    self.storage = storage
    self.memory = memory
    self.view = view
    self.producer = producer
    self.service = service
  }

  func write(
    enabled: Bool = true, process: UInt64 = 100, thread: UInt64 = 200,
    cpu: UInt64 = 0, monotonic: UInt64 = 900,
    kind: UserTraceKind = .counter, value: UInt64 = 7
  ) -> KernelUserTraceRingWrite {
    producer.write(
      enabled: enabled, process: process, thread: thread, cpu: cpu, { monotonic }, kind,
      value, 0, 3, { UInt8(97 + Int($0)) }, 4, { UInt8(110 + Int($0)) }, 0, { _ in 0 })
  }

  func take(accept: Bool = true) -> (result: UserTraceDrainResult, slot: KernelUserTraceSlot?) {
    var taken: KernelUserTraceSlot?
    let result = service.step { _, slot in
      if accept { taken = slot }
      return accept
    }
    return (result, taken)
  }
}

@Test func kernelUserTraceMemoryInitializesAndProducerPublishesCanonicalAttributedEvents() throws {
  let box = try #require(TestKernelUserTraceProducerBox())
  #expect(box.view.rings == 2 && box.view.capacity == 64)
  #expect(box.view.head(ring: 0) == 0 && box.view.tail(ring: 0) == 0)
  #expect(box.view.lost(ring: 0) == 0 && !box.view.waiting)

  let first = box.write(process: 111, thread: 222, monotonic: 901)
  #expect(first.result == .stored && !first.wakeReader)
  #expect(box.view.head(ring: 0) == 1)
  let taken = box.take()
  #expect(taken.result == .progress)
  let slot = try #require(taken.slot)
  #expect(slot.process == 111 && slot.thread == 222)
  #expect(slot.record.header.kind == .counter && slot.record.header.monotonicNanos == 901)
  #expect(slot.record.header.value == 7)

  box.view.announceWaiting()
  let waking = box.write(process: 112, thread: 223, monotonic: 902)
  #expect(waking.result == .stored && waking.wakeReader)
  #expect(!box.view.waiting)
  let notWaking = box.write(process: 113, thread: 224, monotonic: 903)
  #expect(notWaking.result == .stored && !notWaking.wakeReader)
  #expect(box.take().result == .progress)
  #expect(box.take().result == .progress)
}

@Test func kernelUserTraceProducerCountsOnlyTransportLossAndRecoversAfterConsumption() throws {
  let box = try #require(TestKernelUserTraceProducerBox(capacity: 64))
  #expect(box.write(enabled: false).result == .disabled)
  #expect(box.write(process: 0).result == .invalid)
  #expect(box.write(cpu: 1).result == .invalid)
  #expect(box.view.head(ring: 0) == 0 && box.view.lost(ring: 0) == 0)

  var produced: UInt64 = 0
  while produced < 64 {
    #expect(box.write(monotonic: produced).result == .stored)
    produced += 1
  }
  #expect(box.write(monotonic: produced).result == .full)
  #expect(box.view.lost(ring: 0) == 1)
  #expect(box.view.head(ring: 0) == 64)

  #expect(box.take().result == .progress)
  #expect(box.write(monotonic: produced + 1).result == .stored)
  #expect(box.view.lost(ring: 0) == 1)
  while box.take().result == .progress {}
  #expect(box.view.tail(ring: 0) == box.view.head(ring: 0))
}

@Test func kernelUserTraceFallbackDirectoryWakesTheReaderExactlyOnceAcrossRings() throws {
  let box = try #require(TestKernelUserTraceProducerBox(rings: 2, capacity: 64, ring: 0))
  guard var second = KernelUserTraceRingProducer(memory: box.memory, ring: 1) else {
    Issue.record("second fallback producer did not initialize")
    return
  }
  box.view.announceWaiting()
  #expect(box.write(monotonic: 1000).wakeReader)
  let secondWrite = second.write(
    enabled: true, process: 300, thread: 400, cpu: 1, { 1001 }, .instant,
    0, 0, 3, { UInt8(97 + Int($0)) }, 4, { UInt8(110 + Int($0)) }, 0, { _ in 0 })
  #expect(secondWrite.result == .stored && !secondWrite.wakeReader)
  #expect(box.view.head(ring: 0) == 1 && box.view.head(ring: 1) == 1)

  guard var secondService = KernelUserTraceServiceRing(mapping: box.storage.buffer, ring: 1)
  else {
    Issue.record("second fallback service did not initialize")
    return
  }
  var thread: UInt64 = 0
  #expect(secondService.step { _, slot in
    thread = slot.thread
    return true
  } == .progress)
  #expect(thread == 400)
}

/// Scale benchmark for kernel fallback publication. Each write serializes one
/// fixed attributed slot, validates the exact shared bytes once and releases
/// one head. Ring capacity and already transported history must not add a scan
/// or otherwise change that bounded cost.
@Test func kernelUserTraceProducerCostDoesNotGrowWithCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(TestKernelUserTraceProducerBox(rings: 1, capacity: capacity))
    var clock: UInt64 = 1
    for _ in 0..<history {
      #expect(box.write(monotonic: clock).result == .stored)
      clock += 1
      #expect(box.take().result == .progress)
    }
    let batch = 64
    var best = UInt64.max
    for _ in 0..<4 {
      let start = kernelUserTraceBenchmarkNanoseconds()
      for _ in 0..<batch {
        #expect(box.write(monotonic: clock).result == .stored)
        clock += 1
      }
      best = min(best, kernelUserTraceBenchmarkNanoseconds() - start)
      var drained = 0
      while box.take().result == .progress { drained += 1 }
      #expect(drained == batch)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("kernel fallback user trace producer: 64 slots \(small) ns/event; 65,536 slots after 20,000 events \(large) ns/event")
  #expect(large <= small * 8 + 20_000)
}
