import TarwinTrace
import Testing

@testable import PerfettoExport

private final class KernelEvidenceBox {
  let traceStorage: UnsafeMutableRawBufferPointer
  let logStorage: UnsafeMutableRawBufferPointer
  let rings: KernelTraceRings
  let log: KernelLog
  let traceRegions: [UnsafeMutableRawBufferPointer]
  let logRegion: UnsafeMutableRawBufferPointer
  var evidence: PerfettoKernelEvidence

  init?(cpus: UInt64 = 2, capacity: UInt64 = 64) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      let logBytes = KernelLog.storageBytes(capacity: capacity)
    else { return nil }
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 4096)
    let logStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(logBytes), alignment: 4096)
    guard let rings = KernelTraceRings(storage: traceStorage, cpus: cpus, capacity: capacity),
      let log = KernelLog(
        storage: logStorage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace))
    else {
      traceStorage.deallocate()
      logStorage.deallocate()
      return nil
    }
    var traceRegions: [UnsafeMutableRawBufferPointer] = []
    var cpu: UInt64 = 0
    while cpu < cpus {
      guard let region = rings.ringRegion(cpu: cpu) else {
        traceStorage.deallocate()
        logStorage.deallocate()
        return nil
      }
      traceRegions.append(region)
      cpu += 1
    }
    guard let evidence = PerfettoKernelEvidence(
      logMapping: log.ringRegion, traceMappings: traceRegions)
    else {
      traceStorage.deallocate()
      logStorage.deallocate()
      return nil
    }
    let logRingRegion = log.ringRegion
    self.traceStorage = traceStorage
    self.logStorage = logStorage
    self.rings = rings
    self.log = log
    self.traceRegions = traceRegions
    logRegion = logRingRegion
    self.evidence = evidence
  }

  deinit {
    traceStorage.deallocate()
    logStorage.deallocate()
  }

  func enable(_ kind: TraceKind) -> Bool { rings.gate.set(kind, enabled: true) }

  func emit(
    _ kind: TraceKind, cpu: UInt64, at monotonic: UInt64, event: KernelEvent
  ) -> KernelTraceEmitResult {
    rings.emit(kind, cpu: cpu, at: { monotonic }, event: { event })
  }

  func write(_ message: StaticString, monotonic: UInt64) -> KernelLogWriteResult {
    log.log(.boot, .error, cpu: 0, at: { monotonic }, message)
  }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult { evidence.step(sink: sink) }
  func drainOne() -> DrainResult { evidence.step { _ in true } }
  func track(cpu: UInt64) -> UInt64? { evidence.track(cpu: cpu) }

  func evidenceCompositionIsRefused(
    traceMappings: [UnsafeMutableRawBufferPointer]
  ) -> Bool {
    guard let evidence = PerfettoKernelEvidence(
      logMapping: logRegion, traceMappings: traceMappings)
    else { return true }
    _ = evidence.logTrack
    return false
  }
}

@Test func kernelEvidenceExportsTheLogAndEveryCpuFairly() throws {
  let box = try #require(KernelEvidenceBox())
  #expect(box.enable(.contextSwitch))
  #expect(box.enable(.wake))
  #expect(box.write("boot set accepted", monotonic: 12) == .stored)
  let firstSwitch = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  let secondSwitch = KernelEvent.contextSwitch(previousThread: 9, nextThread: 11)
  let wake = KernelEvent.wakeUp(thread: 11, wakerThread: 9)
  #expect(box.emit(.contextSwitch, cpu: 0, at: 20, event: firstSwitch) == .stored)
  #expect(box.emit(.contextSwitch, cpu: 0, at: 22, event: secondSwitch) == .stored)
  #expect(box.emit(.wake, cpu: 1, at: 21, event: wake) == .stored)

  var steps: [(result: DrainResult, packets: [[UInt8]])] = []
  for _ in 0..<4 {
    var packets: [[UInt8]] = []
    let result = box.step { packet in
      packets.append(packet)
      return true
    }
    steps.append((result, packets))
  }
  #expect(steps.map(\.result) == [.progress, .progress, .progress, .progress])
  #expect(steps.map(\.packets.count) == [2, 2, 2, 1])
  #expect(
    steps[0].packets.last == perfettoEvent(
      box.evidence.logTrack, 12, .instant, "tessera.kernel.boot", "error", 0,
      annotations: [("category", 0), ("level", 5), ("truncated", 0)],
      textAnnotations: [("message", "boot set accepted")]))

  let cpu0 = try #require(box.track(cpu: 0))
  let cpu1 = try #require(box.track(cpu: 1))
  let firstFields = kernelEventDescription(firstSwitch)
  #expect(
    steps[1].packets.last == perfettoEvent(
      cpu0, 20, .instant, "kernel", firstFields.0, 0, annotations: firstFields.1))
  let wakeFields = kernelEventDescription(wake)
  #expect(
    steps[2].packets.last == perfettoEvent(
      cpu1, 21, .instant, "kernel", wakeFields.0, 0, annotations: wakeFields.1))
  let secondFields = kernelEventDescription(secondSwitch)
  #expect(
    steps[3].packets.last == perfettoEvent(
      cpu0, 22, .instant, "kernel", secondFields.0, 0, annotations: secondFields.1))
  #expect(box.evidence.logConsumed == 1 && box.evidence.traceConsumed == 3)
  #expect(box.drainOne() == .empty)
}

@Test func kernelEvidencePropagatesOutputBackpressureBeforeAnyTailMoves() throws {
  let box = try #require(KernelEvidenceBox())
  #expect(box.write("boot failure", monotonic: 30) == .stored)

  var sinkRan = false
  let waiting = box.step { _ in
    sinkRan = true
    return false
  }
  #expect(waiting == .backpressure)
  #expect(sinkRan)
  #expect(box.evidence.logConsumed == 0 && box.evidence.traceConsumed == 0)

  var packets: [[UInt8]] = []
  let accepted = box.step { packet in
    packets.append(packet)
    return true
  }
  #expect(accepted == .progress)
  #expect(packets.count == 2)
  #expect(box.evidence.logConsumed == 1)
}

@Test func kernelEvidenceStopsAtMalformedSharedEvidenceInsteadOfReachingLaterRings() throws {
  let box = try #require(KernelEvidenceBox())
  #expect(box.enable(.contextSwitch))
  let event = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  #expect(box.emit(.contextSwitch, cpu: 1, at: 40, event: event) == .stored)

  // The ring's next record is structurally present but no longer canonical:
  // its wire version byte is not one. The scan reaches the log and CPU 0 as
  // empty, then must stop here rather than skip the corrupt CPU for later work.
  box.traceRegions[1][Int(KernelTraceRingLayout.recordsOffset)] = 2
  var sinkRan = false
  let result = box.step { _ in
    sinkRan = true
    return true
  }
  #expect(result == .invalid)
  #expect(!sinkRan)
  #expect(box.evidence.logConsumed == 0 && box.evidence.traceConsumed == 0)
}

@Test func kernelEvidenceRefusesMissingOrDuplicatedCpuEvidence() throws {
  let box = try #require(KernelEvidenceBox())
  #expect(box.evidenceCompositionIsRefused(traceMappings: []))
  #expect(
    box.evidenceCompositionIsRefused(traceMappings: [box.traceRegions[0], box.traceRegions[0]]))
}
