import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import PerfettoExport

private func serviceExportNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class TraceExportBox {
  let storage: UnsafeMutableRawBufferPointer
  let rings: KernelTraceRings
  let region: UnsafeMutableRawBufferPointer
  let view: KernelTraceRingView
  var export: PerfettoKernelTraceRing

  init?(capacity: UInt64 = 64, track: UInt64 = 7) {
    guard let bytes = KernelTraceRings.storageBytes(cpus: 1, capacity: capacity) else {
      return nil
    }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard var allocator = PerfettoTrackAllocator(firstTrack: track, counterCapacity: 0),
      let rings = KernelTraceRings(storage: storage, cpus: 1, capacity: capacity),
      let region = rings.ringRegion(cpu: 0),
      let view = KernelTraceRingView(mapping: region)
    else {
      storage.deallocate()
      return nil
    }
    guard let export = PerfettoKernelTraceRing(
      mapping: region, allocator: &allocator, label: "kernel cpu 0")
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.rings = rings
    self.region = region
    self.view = view
    self.export = export
  }

  deinit { storage.deallocate() }

  func enable(_ kind: TraceKind) -> Bool { rings.gate.set(kind, enabled: true) }

  func emit(
    _ kind: TraceKind, at monotonic: UInt64, event: KernelEvent
  ) -> KernelTraceEmitResult {
    rings.emit(kind, cpu: 0, at: { monotonic }, event: { event })
  }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult { export.step(sink: sink) }
  func drainOne() -> DrainResult { export.step { _ in true } }
  func rejectOne() -> DrainResult { export.step { _ in false } }
  func declaredTrack() -> Bool { export.declared }
  func consumedCount() -> UInt64 { export.consumed }
  func declarationPacket() -> [UInt8] { export.declaration.packet }
  func trackUUID() -> UInt64 { export.declaration.uuid }
}

private final class LogExportBox {
  let storage: UnsafeMutableRawBufferPointer
  let log: KernelLog
  let region: UnsafeMutableRawBufferPointer
  let view: KernelLogRingView
  var export: PerfettoKernelLogRing

  init?(capacity: UInt64 = 64, track: UInt64 = 5) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard var allocator = PerfettoTrackAllocator(firstTrack: track, counterCapacity: 0),
      let log = KernelLog(
        storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace)),
      let view = KernelLogRingView(mapping: log.ringRegion)
    else {
      storage.deallocate()
      return nil
    }
    guard let export = PerfettoKernelLogRing(
      mapping: log.ringRegion, allocator: &allocator, label: "kernel log")
    else {
      storage.deallocate()
      return nil
    }
    let ringRegion = log.ringRegion
    self.storage = storage
    self.log = log
    self.region = ringRegion
    self.view = view
    self.export = export
  }

  deinit { storage.deallocate() }

  func write(
    _ message: StaticString, monotonic: UInt64, category: KernelCategory = .boot,
    level: KernelLogLevel = .error
  ) -> KernelLogWriteResult {
    log.log(category, level, cpu: 0, at: { monotonic }, message)
  }

  func writeBytes(
    _ bytes: [UInt8], monotonic: UInt64, category: KernelCategory = .boot,
    level: KernelLogLevel = .error
  ) -> KernelLogWriteResult {
    log.log(
      category, level, cpu: 0, at: { monotonic }, length: UInt64(bytes.count),
      byte: { bytes[Int($0)] })
  }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult { export.step(sink: sink) }
  func drainOne() -> DrainResult { export.step { _ in true } }
  func rejectOne() -> DrainResult { export.step { _ in false } }
  func declaredTrack() -> Bool { export.declared }
  func consumedCount() -> UInt64 { export.consumed }
  func declarationPacket() -> [UInt8] { export.declaration.packet }
  func trackUUID() -> UInt64 { export.declaration.uuid }
}

@Test func kernelTraceRingExportsDeclarationOnceAndOnlyAfterOutputIsAccepted() throws {
  let box = try #require(TraceExportBox())
  #expect(box.enable(.contextSwitch))
  let event = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  #expect(box.emit(.contextSwitch, at: 20, event: event) == .stored)

  var packets = [[UInt8]]()
  let waiting = box.step { _ in false }
  #expect(waiting == .backpressure)
  #expect(packets.isEmpty)
  #expect(!box.declaredTrack())
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)

  let first = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(first == .progress)
  #expect(box.declaredTrack())
  #expect(box.consumedCount() == 1 && box.view.tail() == 1)
  #expect(packets.count == 2)
  #expect(packets.first == box.declarationPacket())
  let (name, fields) = kernelEventDescription(event)
  #expect(
    packets.last == perfettoEvent(
      box.trackUUID(), 20, .instant, "kernel", name, 0, annotations: fields))

  #expect(box.emit(.contextSwitch, at: 21, event: event) == .stored)
  let second = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(second == .progress)
  #expect(packets.count == 3)
  #expect(
    packets.last == perfettoEvent(
      box.trackUUID(), 21, .instant, "kernel", name, 0, annotations: fields))
  let empty = box.drainOne()
  #expect(empty == .empty)
}

@Test func kernelTraceExportDoesNotRepeatDeclarationAcceptedBeforeEventBackpressure() throws {
  let box = try #require(TraceExportBox())
  #expect(box.enable(.contextSwitch))
  let event = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  #expect(box.emit(.contextSwitch, at: 24, event: event) == .stored)

  var calls = 0
  let blocked = box.step { _ in
    calls += 1
    return calls == 1
  }
  #expect(blocked == .backpressure)
  #expect(calls == 2)
  #expect(box.declaredTrack())
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)

  var packets = [[UInt8]]()
  let accepted = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(accepted == .progress)
  #expect(packets.count == 1)
  let (name, fields) = kernelEventDescription(event)
  #expect(
    packets.first == perfettoEvent(
      box.trackUUID(), 24, .instant, "kernel", name, 0, annotations: fields))
  #expect(box.consumedCount() == 1 && box.view.tail() == 1)
}

@Test func kernelTraceExportRejectsMalformedEventsWithoutConsumingThem() throws {
  let box = try #require(TraceExportBox())
  #expect(box.enable(.syscall))
  #expect(
    box.emit(
      .syscall, at: 30,
      event: .systemCall(thread: 8, number: 12, phase: .exit, status: 0)) == .stored)

  // The wire record is structurally canonical but no kernel event: its
  // system-call phase byte is zero. The shared ring is untrusted input, so
  // export validation happens after parsing too.
  let valueByte = Int(KernelTraceRingLayout.recordsOffset + 24)
  box.region[valueByte] = 0
  var sinkRan = false
  let result = box.step { _ in
    sinkRan = true
    return true
  }
  #expect(result == .invalid)
  #expect(!sinkRan)
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)
}

@Test func kernelTraceExportRejectsSharedTimestampRegression() throws {
  let box = try #require(TraceExportBox())
  #expect(box.enable(.interrupt))
  let event = KernelEvent.interrupt(number: 31, phase: .entry)
  #expect(box.emit(.interrupt, at: 40, event: event) == .stored)
  let drained = box.drainOne()
  #expect(drained == .progress)
  #expect(box.emit(.interrupt, at: 41, event: event) == .stored)

  // The producer clamps legitimate event times, but the service still treats
  // the shared memory as untrusted. This corruption rewinds the second slot.
  let secondSlot = KernelTraceRingLayout.recordsOffset + KernelTraceWireLayout.recordBytes
  for index in 0..<8 {
    box.region[Int(secondSlot + 8 + UInt64(index))] = index == 0 ? 20 : 0
  }
  let result = box.step { _ in true }
  #expect(result == .invalid)
  #expect(box.consumedCount() == 1 && box.view.tail() == 1)
}

@Test func kernelLogRingExportsBootEvidenceWithTextAndBackpressure() throws {
  let box = try #require(LogExportBox())
  #expect(box.write("boot set accepted", monotonic: 50) == .stored)

  var packets = [[UInt8]]()
  let rejected = box.rejectOne()
  #expect(rejected == .backpressure)
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)
  #expect(!box.declaredTrack())

  let result = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(result == .progress)
  #expect(box.consumedCount() == 1 && box.view.tail() == 1)
  #expect(packets.count == 2)
  #expect(packets.first == box.declarationPacket())
  #expect(
    packets.last == perfettoEvent(
      box.trackUUID(), 50, .instant, "tessera.kernel.boot", "error", 0,
      annotations: [("category", 0), ("level", 5), ("truncated", 0)],
      textAnnotations: [("message", "boot set accepted")]))
  let empty = box.drainOne()
  #expect(empty == .empty)
}

@Test func kernelLogExportDoesNotRepeatDeclarationAcceptedBeforeEventBackpressure() throws {
  let box = try #require(LogExportBox())
  #expect(box.write("boot set accepted", monotonic: 54) == .stored)

  var calls = 0
  let blocked = box.step { _ in
    calls += 1
    return calls == 1
  }
  #expect(blocked == .backpressure)
  #expect(calls == 2)
  #expect(box.declaredTrack())
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)

  var packets = [[UInt8]]()
  let accepted = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(accepted == .progress)
  #expect(packets.count == 1)
  #expect(
    packets.first == perfettoEvent(
      box.trackUUID(), 54, .instant, "tessera.kernel.boot", "error", 0,
      annotations: [("category", 0), ("level", 5), ("truncated", 0)],
      textAnnotations: [("message", "boot set accepted")]))
  #expect(box.consumedCount() == 1 && box.view.tail() == 1)
}

@Test func kernelLogExportKeepsNonUTF8MessageBytesLosslessly() throws {
  let box = try #require(LogExportBox())
  let bytes: [UInt8] = [0xff, 0x80, 65]
  #expect(box.writeBytes(bytes, monotonic: 60) == .stored)

  var packets = [[UInt8]]()
  let result = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(result == .progress)
  #expect(
    packets.last == perfettoEvent(
      box.trackUUID(), 60, .instant, "tessera.kernel.boot", "error", 0,
      annotations: [("category", 0), ("level", 5), ("truncated", 0)],
      textAnnotations: [("message hex", "ff8041")]))
}

@Test func kernelLogExportRejectsMalformedSharedRecordsWithoutConsumingThem() throws {
  let box = try #require(LogExportBox())
  #expect(box.write("boot failure", monotonic: 70) == .stored)
  box.region[Int(KernelLogRingLayout.recordsOffset + 6)] = 1

  var sinkRan = false
  let result = box.step { _ in
    sinkRan = true
    return true
  }
  #expect(result == .invalid)
  #expect(!sinkRan)
  #expect(box.consumedCount() == 0 && box.view.tail() == 0)
}

/// Scale benchmark for the composed kernel-trace export. A step validates one
/// fixed record and builds one packet; it must not scan prior records or cost
/// more because the ring is large or has carried a long history.
@Test func kernelTraceExportStepCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(TraceExportBox(capacity: capacity))
    #expect(box.enable(.contextSwitch))
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      #expect(
        box.emit(
          .contextSwitch, at: tick,
          event: .contextSwitch(previousThread: tick, nextThread: tick + 1)) == .stored)
      let drained = box.drainOne()
      #expect(drained == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        tick &+= 1
        #expect(
          box.emit(
            .contextSwitch, at: tick,
            event: .contextSwitch(previousThread: tick, nextThread: tick + 1)) == .stored)
      }
      let start = serviceExportNanoseconds()
      while box.drainOne() == .progress { drained += 1 }
      best = min(best, serviceExportNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print(
    "kernel trace export step: 64-record ring \(small) ns/record; "
      + "65,536-record ring after 20,000 records \(large) ns/record")
  #expect(large <= small * 8 + 20_000)
}

/// Scale benchmark for the composed kernel-log export. The fixed record is
/// larger than a trace record, but a step remains independent of capacity and
/// publication history.
@Test func kernelLogExportStepCostDoesNotGrowWithRingCapacityOrHistory() throws {
  func cost(capacity: UInt64, history: Int) throws -> Double {
    let box = try #require(LogExportBox(capacity: capacity))
    var tick: UInt64 = 0
    for _ in 0..<history {
      tick &+= 1
      #expect(box.write("log", monotonic: tick) == .stored)
      let drained = box.drainOne()
      #expect(drained == .progress)
    }
    let batch = min(1024, Int(capacity))
    var best = UInt64.max
    var drained = 0
    for _ in 0..<4 {
      for _ in 0..<batch {
        tick &+= 1
        #expect(box.write("log", monotonic: tick) == .stored)
      }
      let start = serviceExportNanoseconds()
      while box.drainOne() == .progress { drained += 1 }
      best = min(best, serviceExportNanoseconds() - start)
    }
    #expect(drained == batch * 4)
    return Double(best) / Double(batch)
  }

  let small = try cost(capacity: 64, history: 0)
  let large = try cost(capacity: 65_536, history: 20_000)
  print(
    "kernel log export step: 64-record ring \(small) ns/record; "
      + "65,536-record ring after 20,000 records \(large) ns/record")
  #expect(large <= small * 8 + 20_000)
}
