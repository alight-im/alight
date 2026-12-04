import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func serviceRingNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class KernelTraceServiceRig {
  let box: TestRings
  var service: KernelTraceServiceRing

  init?(capacity: UInt64 = 64) {
    guard let box = TestRings(cpus: 1, capacity: capacity),
      let region = box.region(0),
      let service = KernelTraceServiceRing(mapping: region)
    else { return nil }
    self.box = box
    self.service = service
  }

  func emit(monotonic: UInt64) -> KernelTraceEmitResult {
    box.emit(.contextSwitch, cpu: 0, at: { monotonic }) {
      .contextSwitch(previousThread: monotonic, nextThread: monotonic + 1)
    }
  }

  func step(accept: Bool = true) -> (result: KernelTraceDrainResult, record: TraceRecord?) {
    var record: TraceRecord?
    let result = service.step { candidate in
      if accept { record = candidate }
      return accept
    }
    return (result, record)
  }

  func tail() -> UInt64 { service.view.tail() }
  func head() -> UInt64 { service.view.head() }
  func consumed() -> UInt64 { service.drain.consumed }
}

private final class KernelLogServiceRig {
  let box: TestLog
  var service: KernelLogServiceRing

  init?(capacity: UInt64 = 64) {
    guard let box = TestLog(capacity: capacity),
      let service = KernelLogServiceRing(mapping: box.log.ringRegion)
    else { return nil }
    self.box = box
    self.service = service
  }

  func write(_ text: String, monotonic: UInt64) -> KernelLogWriteResult {
    box.write(.boot, .info, cpu: 0, at: { monotonic }, text)
  }

  func step(accept: Bool = true) -> (result: KernelLogDrainResult, monotonic: UInt64, text: String?) {
    var monotonic: UInt64 = 0
    var text: String?
    let result = service.step { entry in
      if accept {
        monotonic = entry.monotonicNanos
        let bytes = (0..<Int(entry.length)).map { entry.bytes[$0] }
        text = String(decoding: bytes, as: UTF8.self)
      }
      return accept
    }
    return (result, monotonic, text)
  }

  func tail() -> UInt64 { service.view.tail() }
  func consumed() -> UInt64 { service.drain.consumed }
}

@Test func kernelTraceServiceRingConsumesReleasesAndThenReportsEmpty() throws {
  let rig = try #require(KernelTraceServiceRig())
  #expect(rig.box.enable(.contextSwitch))
  #expect(rig.emit(monotonic: 100) == .stored)

  let first = rig.step()
  #expect(first.result == .progress)
  let record = try #require(first.record)
  #expect(record.kind == .contextSwitch)
  #expect(record.monotonicNanos == 100)
  #expect(record.subject == 101)
  #expect(record.value == 100)
  #expect(rig.tail() == 1)
  #expect(rig.consumed() == 1)
  #expect(rig.step().result == .empty)
}

@Test func kernelTraceServiceRingBackpressureAndMalformedEvidenceDoNotReleaseTheTail() throws {
  let rig = try #require(KernelTraceServiceRig())
  #expect(rig.box.enable(.contextSwitch))
  #expect(rig.emit(monotonic: 200) == .stored)

  #expect(rig.step(accept: false).result == .backpressure)
  #expect(rig.tail() == 0 && rig.consumed() == 0)
  #expect(rig.step().result == .progress)
  #expect(rig.tail() == 1)

  #expect(rig.emit(monotonic: 201) == .stored)
  guard let region = rig.box.region(0) else {
    Issue.record("missing kernel trace ring region")
    return
  }
  let slot = (rig.head() - 1) & 63
  region[Int(KernelTraceRingLayout.recordsOffset + slot * KernelTraceWireLayout.recordBytes)] = 0
  #expect(rig.step().result == .invalid)
  #expect(rig.tail() == 1 && rig.consumed() == 1)
}

@Test func replacementKernelTraceServiceRingResumesAtTheSharedTail() throws {
  let rig = try #require(KernelTraceServiceRig())
  #expect(rig.box.enable(.contextSwitch))
  #expect(rig.emit(monotonic: 300) == .stored)
  #expect(rig.step().result == .progress)
  #expect(rig.emit(monotonic: 301) == .stored)

  guard let region = rig.box.region(0),
    var replacement = KernelTraceServiceRing(mapping: region)
  else {
    Issue.record("replacement kernel trace service ring did not initialize")
    return
  }
  var monotonic: UInt64 = 0
  let result = replacement.step { record in
    monotonic = record.monotonicNanos
    return true
  }
  #expect(result == .progress)
  #expect(monotonic == 301)
  #expect(replacement.view.tail() == 2)
  #expect(replacement.step { _ in true } == .empty)
}

@Test func unattendedKernelTraceServiceRingStartsAtTheNewestRetainedRecord() throws {
  let rig = try #require(KernelTraceServiceRig())
  #expect(rig.box.enable(.contextSwitch))
  #expect(rig.box.unattended(true))
  for index in 0..<68 as Range<UInt64> {
    #expect(rig.emit(monotonic: index) == .stored)
  }

  guard let region = rig.box.region(0),
    var replacement = KernelTraceServiceRing(mapping: region)
  else {
    Issue.record("unattended kernel trace service ring did not initialize")
    return
  }
  var first: UInt64 = 0
  #expect(replacement.step { record in
    first = record.monotonicNanos
    return true
  } == .progress)
  #expect(first == 4)
  #expect(replacement.view.tail() == 5)
}

@Test func kernelLogServiceRingConsumesBackpressuresAndResumesAtTheSharedTail() throws {
  let rig = try #require(KernelLogServiceRig())
  #expect(rig.write("first", monotonic: 400) == .stored)
  #expect(rig.step(accept: false).result == .backpressure)
  #expect(rig.tail() == 0 && rig.consumed() == 0)

  let first = rig.step()
  #expect(first.result == .progress)
  #expect(first.monotonic == 400)
  #expect(first.text == "first")
  #expect(rig.tail() == 1)

  #expect(rig.write("second", monotonic: 401) == .stored)
  guard var replacement = KernelLogServiceRing(mapping: rig.box.log.ringRegion) else {
    Issue.record("replacement kernel log service ring did not initialize")
    return
  }
  var monotonic: UInt64 = 0
  var text = ""
  let result = replacement.step { entry in
    monotonic = entry.monotonicNanos
    let bytes = (0..<Int(entry.length)).map { entry.bytes[$0] }
    text = String(decoding: bytes, as: UTF8.self)
    return true
  }
  #expect(result == .progress)
  #expect(monotonic == 401)
  #expect(text == "second")
  #expect(replacement.view.tail() == 2)
  #expect(replacement.step { _ in true } == .empty)
}

/// Scale benchmark for the composed kernel-trace service end. A step copies
/// and validates one fixed 32-byte record and publishes one tail; it must not
/// scan prior records or cost more because the ring is large or has carried a
/// long history.
@Test func kernelTraceServiceStepCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let rig = try #require(KernelTraceServiceRig(capacity: capacity))
    #expect(rig.box.enable(.contextSwitch))
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      #expect(rig.emit(monotonic: tick) == .stored)
      #expect(rig.step().result == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        tick &+= 1
        #expect(rig.emit(monotonic: tick) == .stored)
      }
      let start = serviceRingNanoseconds()
      while rig.step().result == .progress { drained += 1 }
      best = min(best, serviceRingNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("kernel trace service step: 64-record ring \(small) ns/record; 65,536-record ring after 20,000 records \(large) ns/record")
  #expect(large <= small * 8 + 20_000)
}

/// Scale benchmark for the composed kernel-log service end. A step validates
/// one fixed 288-byte record and publishes one tail; it must not scan prior
/// entries or cost more because the ring is large or has carried a long
/// history.
@Test func kernelLogServiceStepCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let rig = try #require(KernelLogServiceRig(capacity: capacity))
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      #expect(rig.write("log", monotonic: tick) == .stored)
      #expect(rig.step().result == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        tick &+= 1
        #expect(rig.write("log", monotonic: tick) == .stored)
      }
      let start = serviceRingNanoseconds()
      while rig.step().result == .progress { drained += 1 }
      best = min(best, serviceRingNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print("kernel log service step: 64-record ring \(small) ns/record; 65,536-record ring after 20,000 records \(large) ns/record")
  #expect(large <= small * 8 + 20_000)
}
