import TarwinTrace
import Testing

@testable import PerfettoExport

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func traceEvidenceNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func teCat(_ i: UInt64) -> UInt8 { UInt8(97 + Int(i)) }
private func teName(_ i: UInt64) -> UInt8 { UInt8(110 + Int(i)) }
private func teArg(_ i: UInt64) -> UInt8 { UInt8(1 + Int(i)) }

private final class TraceEvidenceUserRing {
  let storage: UnsafeMutableRawBufferPointer
  let threadID: UInt64
  var thread: UserTraceThreadRing

  init?(capacity: UInt64 = 64, thread: UInt64 = 44) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard let threadRing = UserTraceThreadRing(region: storage, capacity: capacity, thread: thread)
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    threadID = thread
    self.thread = threadRing
  }

  deinit { storage.deallocate() }

  func produce(
    monotonic: UInt64 = 99, kind: UserTraceKind = .instant, value: UInt64 = 0,
    argsBytes: UInt64 = 0
  ) -> UserTraceWriteResult {
    thread.write(
      enabled: true, currentThread: threadID, { monotonic }, kind, value, 0,
      3, teCat, 4, teName, argsBytes, teArg)
  }
}

private final class TraceEvidenceBox {
  let traceStorage: UnsafeMutableRawBufferPointer
  let logStorage: UnsafeMutableRawBufferPointer
  let rings: KernelTraceRings
  let log: KernelLog
  let traceRegions: [UnsafeMutableRawBufferPointer]
  let user: TraceEvidenceUserRing
  var evidence: PerfettoTraceEvidence
  let userToken: PerfettoTraceEvidenceUserToken

  init?(cpus: UInt64 = 2, capacity: UInt64 = 64, userCapacity: Int = 4, counterCapacity: Int = 8) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      let logBytes = KernelLog.storageBytes(capacity: capacity)
    else { return nil }
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 4096)
    let logStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(logBytes), alignment: 4096)
    guard let rings = KernelTraceRings(storage: traceStorage, cpus: cpus, capacity: capacity),
      let log = KernelLog(
        storage: logStorage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace)),
      let user = TraceEvidenceUserRing(capacity: capacity)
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
    guard var evidence = PerfettoTraceEvidence(
      logMapping: log.ringRegion, traceMappings: traceRegions,
      userCapacity: userCapacity, counterCapacity: counterCapacity),
      let userToken = evidence.attachUserTrace(mapping: user.storage, label: "thread 44")
    else {
      traceStorage.deallocate()
      logStorage.deallocate()
      return nil
    }
    self.traceStorage = traceStorage
    self.logStorage = logStorage
    self.rings = rings
    self.log = log
    self.traceRegions = traceRegions
    self.user = user
    self.evidence = evidence
    self.userToken = userToken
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
  func attachUserTrace(
    mapping: UnsafeMutableRawBufferPointer, label: String
  ) -> PerfettoTraceEvidenceUserToken? {
    evidence.attachUserTrace(mapping: mapping, label: label)
  }
  func detachUserTrace(_ token: PerfettoTraceEvidenceUserToken) -> Bool {
    evidence.detachUserTrace(token)
  }
  var logTrack: UInt64 { evidence.logTrack }
  var activeUserCount: Int { evidence.activeUserCount }
  var malformedUserDetachments: UInt64 { evidence.malformedUserDetachments }
  var logConsumed: UInt64 { evidence.logConsumed }
  var kernelTraceConsumed: UInt64 { evidence.kernelTraceConsumed }
  func track(cpu: UInt64) -> UInt64? { evidence.track(cpu: cpu) }
  func userTrack(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    evidence.userTrack(token)
  }
  func userConsumed(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    evidence.userConsumed(token)
  }
}

@Test func traceEvidenceExportsKernelAndUserFromOneTrackNamespaceFairly() throws {
  let box = try #require(TraceEvidenceBox())
  #expect(box.enable(.contextSwitch))
  #expect(box.write("boot set accepted", monotonic: 12) == .stored)
  let switchEvent = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  #expect(box.emit(.contextSwitch, cpu: 0, at: 20, event: switchEvent) == .stored)
  #expect(box.user.produce(monotonic: 15, kind: .counter, value: 44) == .stored)

  var steps: [(result: DrainResult, packets: [[UInt8]])] = []
  for _ in 0..<3 {
    var packets: [[UInt8]] = []
    let result = box.step { packet in
      packets.append(packet)
      return true
    }
    steps.append((result, packets))
  }
  #expect(steps.map(\.result) == [.progress, .progress, .progress])
  // Kernel log first, then the user ring as its peer, then the kernel source's
  // next internal CPU ring. The user counter needs its own declaration too.
  #expect(steps.map(\.packets.count) == [2, 3, 2])

  let logTrack = box.logTrack
  let cpu0 = try #require(box.track(cpu: 0))
  let cpu1 = try #require(box.track(cpu: 1))
  let userTrack = try #require(box.userTrack(box.userToken))
  #expect(Set([logTrack, cpu0, cpu1, userTrack]).count == 4)
  #expect(steps[0].packets[0] == perfettoTrack(logTrack, "kernel log", false))
  #expect(steps[1].packets[0] == perfettoTrack(userTrack, "thread 44", false))
  #expect(steps[1].packets[1] != steps[1].packets[0])
  #expect(steps[2].packets[0] == perfettoTrack(cpu0, "kernel cpu 0", false))

  let fields = kernelEventDescription(switchEvent)
  #expect(
    steps[2].packets.last == perfettoEvent(
      cpu0, 20, .instant, "kernel", fields.0, 0, annotations: fields.1))
  #expect(box.logConsumed == 1 && box.kernelTraceConsumed == 1)
  #expect(box.userConsumed(box.userToken) == 1)
  #expect(box.drainOne() == .empty)
}

@Test func traceEvidenceDetachmentRevokesTokensAndReattachmentResumesAtTheTail() throws {
  let box = try #require(TraceEvidenceBox())
  #expect(box.user.produce(monotonic: 30) == .stored)
  #expect(box.drainOne() == .progress)
  #expect(box.userConsumed(box.userToken) == 1)

  let oldToken = box.userToken
  #expect(box.detachUserTrace(oldToken))
  #expect(!box.detachUserTrace(oldToken))
  #expect(box.userTrack(oldToken) == nil)
  #expect(box.activeUserCount == 0)

  let reattached = try #require(box.attachUserTrace(mapping: box.user.storage, label: "thread 44"))
  #expect(reattached != oldToken)
  #expect(box.activeUserCount == 1)
  #expect(box.attachUserTrace(mapping: box.user.storage, label: "duplicate") == nil)
  // Reattachment is a replacement consumer of the same canonical ring: it
  // resumes at the published tail rather than replaying the accepted record.
  #expect(box.drainOne() == .empty)
  #expect(box.user.produce(monotonic: 31) == .stored)
  #expect(box.drainOne() == .progress)
  // `consumed` is the ring's absolute consumer cursor: one old record was
  // already taken, and the replacement advanced exactly one new record.
  #expect(box.userConsumed(reattached) == 2)
}

@Test func traceEvidenceRoundRobinsAcrossAChangingUserPopulation() throws {
  let box = try #require(TraceEvidenceBox())
  let secondRing = try #require(TraceEvidenceUserRing(thread: 45))
  let thirdRing = try #require(TraceEvidenceUserRing(thread: 46))
  let second = try #require(box.attachUserTrace(mapping: secondRing.storage, label: "thread 45"))
  let third = try #require(box.attachUserTrace(mapping: thirdRing.storage, label: "thread 46"))

  #expect(box.user.produce(monotonic: 10) == .stored)
  #expect(secondRing.produce(monotonic: 11) == .stored)
  #expect(thirdRing.produce(monotonic: 12) == .stored)

  var packets: [[[UInt8]]] = []
  for _ in 0..<3 {
    var stepPackets: [[UInt8]] = []
    #expect(box.step { packet in stepPackets.append(packet); return true } == .progress)
    packets.append(stepPackets)
  }
  #expect(packets.map(\.count) == [2, 2, 2])
  let firstTrack = try #require(box.userTrack(box.userToken))
  let secondTrack = try #require(box.userTrack(second))
  let thirdTrack = try #require(box.userTrack(third))
  #expect(packets[0][0] == perfettoTrack(firstTrack, "thread 44", false))
  #expect(packets[1][0] == perfettoTrack(secondTrack, "thread 45", false))
  #expect(packets[2][0] == perfettoTrack(thirdTrack, "thread 46", false))

  // Detach the middle source after the cursor has passed it. The remaining
  // slots stay dense in the fair order without moving or reusing any track.
  #expect(box.detachUserTrace(second))
  #expect(box.activeUserCount == 2)
  #expect(box.user.produce(monotonic: 13) == .stored)
  #expect(thirdRing.produce(monotonic: 14) == .stored)
  #expect(box.drainOne() == .progress)
  #expect(box.drainOne() == .progress)
  #expect(box.userConsumed(box.userToken) == 2)
  #expect(box.userConsumed(second) == nil)
  #expect(box.userConsumed(third) == 2)
  #expect(box.drainOne() == .empty)
}

@Test func traceEvidenceMalformedUserEvidenceIsMarkedAndDetachedWithoutHidingKernelWork() throws {
  let box = try #require(TraceEvidenceBox())
  #expect(box.enable(.contextSwitch))
  let first = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  #expect(box.emit(.contextSwitch, cpu: 0, at: 20, event: first) == .stored)
  #expect(box.drainOne() == .progress)
  #expect(box.kernelTraceConsumed == 1)

  // The fair cursor is now the user ring. Corrupt that ring's next record. A
  // writable user producer must not poison kernel evidence or every other
  // thread, but the loss is still output evidence: first backpressure retains
  // the ring and retries the same marker, and only acceptance detaches it.
  #expect(box.user.produce(monotonic: 21) == .stored)
  box.user.storage[Int(UserTraceRingLayout.recordsOffset) + 1] = 255
  let second = KernelEvent.contextSwitch(previousThread: 9, nextThread: 11)
  #expect(box.emit(.contextSwitch, cpu: 0, at: 22, event: second) == .stored)

  var refusedCalls = 0
  #expect(
    box.step { _ in
      refusedCalls += 1
      return false
    } == .backpressure)
  #expect(refusedCalls == 1)
  #expect(box.activeUserCount == 1)
  #expect(box.malformedUserDetachments == 0)

  var lossPackets: [[UInt8]] = []
  #expect(
    box.step { packet in
      lossPackets.append(packet)
      return true
    } == .progress)
  #expect(lossPackets == [perfettoLossMarker()])
  #expect(box.activeUserCount == 0)
  #expect(box.malformedUserDetachments == 1)
  #expect(box.userTrack(box.userToken) == nil)
  #expect(box.userConsumed(box.userToken) == nil)

  // The marker is the only evidence dropped: the later kernel record remains
  // behind the detached user source in the same fair export stream.
  #expect(box.drainOne() == .progress)
  #expect(box.kernelTraceConsumed == 2)
}

@Test func traceEvidenceCounterDeclarationBackpressureKeepsTheUserCursor() throws {
  let box = try #require(TraceEvidenceBox())
  #expect(box.user.produce(monotonic: 1, kind: .counter, value: 44) == .stored)

  var firstCalls = 0
  #expect(
    box.step { _ in
      firstCalls += 1
      return firstCalls == 1
    } == .backpressure)
  #expect(box.userConsumed(box.userToken) == 0)

  // Retry starts with the counter descriptor, not with a duplicate thread
  // descriptor and not with an undeclared counter event.
  var secondPackets: [[UInt8]] = []
  #expect(
    box.step { packet in
      guard secondPackets.isEmpty else { return false }
      secondPackets.append(packet)
      return true
    } == .backpressure)
  #expect(secondPackets.count == 1)
  let userTrack = try #require(box.userTrack(box.userToken))
  #expect(secondPackets[0] != perfettoTrack(userTrack, "thread 44", false))

  var thirdPackets: [[UInt8]] = []
  #expect(box.step { packet in thirdPackets.append(packet); return true } == .progress)
  #expect(thirdPackets.count == 1)
  #expect(box.userConsumed(box.userToken) == 1)
}

@Test func traceEvidenceExportsKernelRingLossBeforeQueuedEvidence() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64))
  #expect(box.enable(.contextSwitch))
  let event = KernelEvent.contextSwitch(previousThread: 4, nextThread: 9)
  for index in 0...64 {
    #expect(
      box.emit(.contextSwitch, cpu: 0, at: UInt64(20 + index), event: event)
        == (index == 64 ? .full : .stored))
    #expect(
      box.write("boot set accepted", monotonic: UInt64(20 + index))
        == (index == 64 ? .full : .stored))
  }

  // Both kernel rings counted one full-ring loss. Output refusal retries the
  // first marker without consuming a record or converting the loss into silence.
  #expect(box.step { _ in false } == .backpressure)
  #expect(box.logConsumed == 0 && box.kernelTraceConsumed == 0)
  var markers: [[UInt8]] = []
  for _ in 0..<2 {
    #expect(
      box.step { packet in
        markers.append(packet)
        return true
      } == .progress)
  }
  #expect(markers == [perfettoLossMarker(), perfettoLossMarker()])
  #expect(box.logConsumed == 0 && box.kernelTraceConsumed == 0)

  // Once each ring's increase is reported its ordinary evidence follows; the
  // marker does not consume, skip or reorder the queued records behind it.
  #expect(box.drainOne() == .progress)
  #expect(box.drainOne() == .progress)
  #expect(box.logConsumed == 1)
  #expect(box.kernelTraceConsumed == 1)
}

@Test func traceEvidenceExportsUserProducerLossWithoutConsumingRingEvidence() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64))
  for index in 0...64 {
    #expect(box.user.produce(monotonic: UInt64(30 + index)) == (index == 64 ? .full : .stored))
  }

  var refused = 0
  #expect(
    box.step { _ in
      refused += 1
      return false
    } == .backpressure)
  #expect(refused == 1)
  #expect(box.activeUserCount == 1)
  #expect(box.userConsumed(box.userToken) == 0)

  var output: [[UInt8]] = []
  #expect(
    box.step { packet in
      output.append(packet)
      return true
    } == .progress)
  #expect(output == [perfettoLossMarker()])
  #expect(box.activeUserCount == 1)
  #expect(box.userConsumed(box.userToken) == 0)

  // The accepted marker is not repeated, and the events that did fit in the
  // ring remain behind it for ordinary ordered export.
  #expect(box.drainOne() == .progress)
  #expect(box.userConsumed(box.userToken) == 1)
}

/// Scale benchmark for the unified fan-in. Empty fixed slots must cost nothing:
/// only the kernel source and the dense active user-ring list participate in a
/// step, however many detached or never-used slots the service reserved.
@Test func traceEvidenceStepCostDoesNotGrowWithUserSlotCapacityOrHistory() throws {
  func cost(userCapacity: Int, history: Int) throws -> Double {
    let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 1024, userCapacity: userCapacity))
    var monotonic: UInt64 = 1
    for _ in 0..<history {
      #expect(box.user.produce(monotonic: monotonic) == .stored)
      monotonic += 1
      #expect(box.drainOne() == .progress)
    }
    let batch = 512
    var best = UInt64.max
    for _ in 0..<5 {
      for _ in 0..<batch {
        #expect(box.user.produce(monotonic: monotonic) == .stored)
        monotonic += 1
      }
      let firstConsumed = try #require(box.userConsumed(box.userToken))
      var calls = 0
      let start = traceEvidenceNanoseconds()
      while box.userConsumed(box.userToken) != firstConsumed + UInt64(batch) {
        #expect(box.step { _ in true } == .progress)
        calls += 1
      }
      best = min(best, traceEvidenceNanoseconds() - start)
      #expect(calls <= batch * 2)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(userCapacity: 4, history: 0)
  let large = try cost(userCapacity: 4096, history: 20_000)
  print("trace evidence step: 4 user slots \(small) ns; 4096 after 20,000 records \(large) ns")
  // Shared test machines run this unoptimized. The allowance still rejects a
  // scan of detached slots or exported history, both of which diverge by
  // orders of magnitude at 4,096 slots and 20,000 records.
  #expect(large <= small * 8 + 2_000)
}
