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

  init?(
    cpus: UInt64 = 2, capacity: UInt64 = 64, userCapacity: Int = 4, counterCapacity: Int = 8,
    sampleCapacity: Int = 0
  ) {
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
      userCapacity: userCapacity, counterCapacity: counterCapacity, sampleCapacity: sampleCapacity),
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
  func announceWaiting() { evidence.announceWaiting() }
  func attachUserTrace(
    mapping: UnsafeMutableRawBufferPointer, label: String
  ) -> PerfettoTraceEvidenceUserToken? {
    evidence.attachUserTrace(mapping: mapping, label: label)
  }
  func detachUserTrace(_ token: PerfettoTraceEvidenceUserToken) -> Bool {
    evidence.detachUserTrace(token)
  }
  func attachUserTraceThread(
    mapping: UnsafeMutableRawBufferPointer, thread: UInt64
  ) -> PerfettoTraceEvidenceUserToken? {
    evidence.attachUserTraceThread(mapping: mapping, thread: thread)
  }
  func userToken(thread: UInt64) -> PerfettoTraceEvidenceUserToken? {
    evidence.userToken(thread: thread)
  }
  func attachPerformanceSample(
    mapping: UnsafeMutableRawBufferPointer, label: String
  ) -> PerfettoTraceEvidenceSampleToken? {
    evidence.attachPerformanceSample(mapping: mapping, label: label)
  }
  func detachPerformanceSample(_ token: PerfettoTraceEvidenceSampleToken) -> Bool {
    evidence.detachPerformanceSample(token)
  }
  var logTrack: UInt64 { evidence.logTrack }
  var activeUserCount: Int { evidence.activeUserCount }
  var malformedUserDetachments: UInt64 { evidence.malformedUserDetachments }
  var activeSampleCount: Int { evidence.activeSampleCount }
  var logConsumed: UInt64 { evidence.logConsumed }
  var kernelTraceConsumed: UInt64 { evidence.kernelTraceConsumed }
  func track(cpu: UInt64) -> UInt64? { evidence.track(cpu: cpu) }
  func userTrack(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    evidence.userTrack(token)
  }
  func userConsumed(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    evidence.userConsumed(token)
  }
  func sampleTrack(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    evidence.sampleTrack(token)
  }
  func sampleConsumed(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    evidence.sampleConsumed(token)
  }
  func sampleLost(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    evidence.sampleLost(token)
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

@Test func traceEvidenceCanonicalThreadAssociationIsUniqueIndexedAndReusableAfterDetach() throws {
  let box = try #require(TraceEvidenceBox())
  let ring = try #require(TraceEvidenceUserRing(thread: 45))
  let duplicateRing = try #require(TraceEvidenceUserRing(thread: 45))

  #expect(box.attachUserTraceThread(mapping: ring.storage, thread: 0) == nil)
  let token = try #require(box.attachUserTraceThread(mapping: ring.storage, thread: 45))
  #expect(token.thread == 45)
  #expect(box.userToken(thread: 45) == token)
  // Neither another copy of the same ring nor a distinct mapping may split one
  // thread's execution evidence across two active export tracks.
  #expect(box.attachUserTraceThread(mapping: ring.storage, thread: 45) == nil)
  #expect(box.attachUserTraceThread(mapping: duplicateRing.storage, thread: 45) == nil)
  #expect(box.activeUserCount == 2)

  #expect(box.detachUserTrace(token))
  #expect(box.userToken(thread: 45) == nil)
  let reattached = try #require(box.attachUserTraceThread(mapping: ring.storage, thread: 45))
  #expect(reattached.thread == 45)
  #expect(reattached != token)
  #expect(box.userToken(thread: 45) == reattached)
}

@Test func canonicalUserThreadAssociationAnnotatesEveryExportedEvent() throws {
  let box = try #require(TraceEvidenceBox())
  let ring = try #require(TraceEvidenceUserRing(thread: 45))
  let token = try #require(box.attachUserTraceThread(mapping: ring.storage, thread: 45))
  #expect(ring.produce(monotonic: 77) == .stored)

  var packets: [[UInt8]] = []
  #expect(
    box.step { packet in
      packets.append(packet)
      return true
    } == .progress)
  let track = try #require(box.userTrack(token))
  #expect(packets.count == 2)
  #expect(packets[0] == perfettoTrack(track, "thread 45", false))
  #expect(
    packets[1] == perfettoEvent(
      track, 77, .instant, "abc", "nopq", 0, annotations: [("thread", 45)]))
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

/// One canonical performance-sample record for fan-in tests. The chain has
/// one frame so every record has the same small tightly packed length.
private func traceEvidenceSample(
  time: UInt64, target: UInt64 = 44, frame: UInt64 = 0x1000
) -> (bytes: [UInt8], length: UInt64)? {
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  var stepped = false
  let length = writePerformanceSample(
    time, target, backend: .intelPEBS, firstFrame: 1,
    frameStep: { _ in
      guard !stepped else { return nil }
      stepped = true
      return (next: 0, pc: frame)
    },
    shadowPC: { _ in nil },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  guard length != 0 else { return nil }
  return (bytes, length)
}

/// Canonical sample-ring storage plus its producer, hidden behind class
/// forwarding methods because test macros cannot capture a noncopyable value.
private final class TraceEvidenceSampleRing {
  let storage: UnsafeMutableRawBufferPointer
  private var producer: PerformanceSampleRingProducer

  init?(capacity: UInt64 = 4096) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity) else {
      return nil
    }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard let memory = PerformanceSampleRingMemory(region: storage, capacity: capacity)
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    producer = PerformanceSampleRingProducer(memory: memory)
  }

  deinit { storage.deallocate() }

  func publish(_ sample: (bytes: [UInt8], length: UInt64)) -> PerformanceSampleRingWriteResult {
    producer.publishRecord(cpu: 0, length: sample.length) { sample.bytes[Int($0)] }
  }
}

@Test func traceEvidenceExportsPerformanceSamplesAsFairPeersInOneTrackNamespace() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: 2))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  let sampleToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
  #expect(box.activeSampleCount == 1)

  let sample = try #require(traceEvidenceSample(time: 90))
  #expect(sampleRing.publish(sample) == .stored)
  #expect(box.user.produce(monotonic: 80) == .stored)

  var steps: [(result: DrainResult, packets: [[UInt8]])] = []
  for _ in 0..<2 {
    var packets: [[UInt8]] = []
    let result = box.step { packet in
      packets.append(packet)
      return true
    }
    steps.append((result, packets))
  }
  #expect(steps.map(\.result) == [.progress, .progress])
  #expect(steps.map { $0.packets.count } == [2, 2])

  let userTrack = try #require(box.userTrack(box.userToken))
  let sampleTrack = try #require(box.sampleTrack(sampleToken))
  #expect(sampleTrack != userTrack)
  #expect(sampleTrack != box.logTrack)
  #expect(sampleTrack != box.track(cpu: 0))
  #expect(steps[0].packets[0] == perfettoTrack(userTrack, "thread 44", false))
  #expect(steps[1].packets[0] == perfettoTrack(sampleTrack, "session 44", false))
  #expect(
    steps[1].packets[1]
      == perfettoPerformanceSamplePacket(
        track: sampleTrack, length: sample.length, byte: { sample.bytes[Int($0)] })?.packet)
  #expect(box.sampleConsumed(sampleToken) == sample.length)
  #expect(box.drainOne() == .empty)
}

@Test func traceEvidenceAnnounceWaitingCoversEveryKernelBackedSource() throws {
  let box = try #require(TraceEvidenceBox(cpus: 2, capacity: 64, sampleCapacity: 1))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  _ = try #require(box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))

  box.announceWaiting()
  let logView = try #require(KernelLogRingView(mapping: box.log.ringRegion))
  #expect(logView.waiting)
  for region in box.traceRegions {
    let view = try #require(KernelTraceRingView(mapping: region))
    #expect(view.waiting)
  }
  let sampleView = try #require(PerformanceSampleRingView(mapping: sampleRing.storage))
  #expect(sampleView.waiting)

  // Writable per-thread rings cannot participate: their producers never enter
  // the kernel and therefore cannot consume or wake through a kernel-backed word.
  #expect(box.user.produce() == .stored)
  #expect(logView.waiting && sampleView.waiting)
}

/// Coordinated sleep preparation must cost with the number of active
/// kernel-backed sources, never with empty fixed attachment capacity.
@Test func traceEvidenceAnnounceWaitingCostDoesNotScanReservedSlots() throws {
  func cost(userSlots: Int, sampleSlots: Int) throws -> Double {
    let box = try #require(
      TraceEvidenceBox(
        cpus: 1, capacity: 64, userCapacity: userSlots, sampleCapacity: sampleSlots))
    let sampleRing = try #require(TraceEvidenceSampleRing())
    _ = try #require(
      box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
    box.announceWaiting()

    let batch = 128
    var best = UInt64.max
    for _ in 0..<4 {
      let start = traceEvidenceNanoseconds()
      for _ in 0..<batch { box.announceWaiting() }
      best = min(best, traceEvidenceNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let fewReserved = try cost(userSlots: 2, sampleSlots: 1)
  let manyReserved = try cost(userSlots: 128, sampleSlots: 128)
  print(
    "trace evidence announce waiting: few reserved \(fewReserved) ns; many reserved \(manyReserved) ns")
  #expect(manyReserved <= fewReserved * 8 + 20_000)
}

@Test func traceEvidenceSampleDetachmentRevokesTokensAndReattachmentResumesAtByteTail() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: 1))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  let firstToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
  // One fixed slot is occupied, and the same bytes cannot enter the fan-in as
  // a second sample or as a user ring.
  let otherRing = try #require(TraceEvidenceSampleRing())
  #expect(box.attachPerformanceSample(mapping: otherRing.storage, label: "full") == nil)
  #expect(box.attachUserTrace(mapping: sampleRing.storage, label: "not user") == nil)

  let first = try #require(traceEvidenceSample(time: 100))
  #expect(sampleRing.publish(first) == .stored)
  #expect(box.drainOne() == .progress)
  #expect(box.sampleConsumed(firstToken) == first.length)
  #expect(box.detachPerformanceSample(firstToken))
  #expect(!box.detachPerformanceSample(firstToken))
  #expect(box.sampleTrack(firstToken) == nil)
  #expect(box.activeSampleCount == 0)

  let secondToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44 replacement"))
  #expect(secondToken != firstToken)
  #expect(box.activeSampleCount == 1)
  // Reattachment is a replacement consumer of the canonical ring and resumes
  // at its published byte tail rather than replaying accepted evidence.
  #expect(box.drainOne() == .empty)
  let second = try #require(traceEvidenceSample(time: 101, frame: 0x2000))
  #expect(sampleRing.publish(second) == .stored)
  #expect(box.drainOne() == .progress)
  #expect(box.sampleConsumed(secondToken) == first.length + second.length)
  #expect(box.sampleConsumed(firstToken) == nil)
}

@Test func traceEvidenceSampleBackpressureKeepsTheFairCursorAndByteEvidence() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: 1))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  let sampleToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
  let sample = try #require(traceEvidenceSample(time: 120))
  #expect(sampleRing.publish(sample) == .stored)

  #expect(box.step { _ in false } == .backpressure)
  #expect(box.sampleConsumed(sampleToken) == 0)

  // While the sample is stalled, later user evidence must not overtake it:
  // the same sample source is retried first, with no duplicate declaration.
  #expect(box.user.produce(monotonic: 110) == .stored)
  var declarationOnly: [[UInt8]] = []
  #expect(
    box.step { packet in
      guard declarationOnly.isEmpty else { return false }
      declarationOnly.append(packet)
      return true
    } == .backpressure)
  let sampleTrack = try #require(box.sampleTrack(sampleToken))
  #expect(declarationOnly == [perfettoTrack(sampleTrack, "session 44", false)])
  #expect(box.sampleConsumed(sampleToken) == 0)

  var output: [[UInt8]] = []
  #expect(
    box.step { packet in
      output.append(packet)
      return true
    } == .progress)
  #expect(output.count == 1)
  #expect(
    output[0]
      == perfettoPerformanceSamplePacket(
        track: sampleTrack, length: sample.length, byte: { sample.bytes[Int($0)] })?.packet)
  #expect(box.sampleConsumed(sampleToken) == sample.length)
}

@Test func traceEvidenceMalformedSampleEvidenceFailsClosedWithoutDetachment() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: 1))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  let sampleToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
  let sample = try #require(traceEvidenceSample(time: 130))
  #expect(sampleRing.publish(sample) == .stored)
  // Damage the frame PC in shared memory after publication. Unlike a writable
  // user trace ring, this kernel-backed transport is fail-closed input.
  sampleRing.storage[Int(PerformanceSampleRingLayout.recordsOffset + 24)] = 0
  sampleRing.storage[Int(PerformanceSampleRingLayout.recordsOffset + 25)] = 0

  var output: [[UInt8]] = []
  #expect(
    box.step { packet in
      output.append(packet)
      return true
    } == .invalid)
  #expect(output.isEmpty)
  #expect(box.activeSampleCount == 1)
  #expect(box.sampleConsumed(sampleToken) == 0)

  // The failure neither detaches the ring nor lets later user evidence pass
  // it in the unified output stream.
  #expect(box.user.produce(monotonic: 125) == .stored)
  #expect(box.step { _ in true } == .invalid)
  #expect(box.activeSampleCount == 1)
}

@Test func traceEvidenceExportsSampleRingLossBeforeQueuedSampleEvidence() throws {
  let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: 1))
  let sampleRing = try #require(TraceEvidenceSampleRing())
  let sampleToken = try #require(
    box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
  let frames = (0..<128).map { UInt64(0x1000 + $0 * 0x10) }
  let shadows = (0..<128).map { UInt64(0x8200 + $0 * 0x10) }
  var frameIndex = 0
  var bytes = [UInt8](repeating: 0, count: Int(PerformanceSampleLayout.recordBytes))
  let length = writePerformanceSample(
    140, 44, backend: .intelPEBS, firstFrame: 1,
    frameStep: { _ in
      guard frameIndex < frames.count else { return nil }
      let pc = frames[frameIndex]
      frameIndex += 1
      return (next: frameIndex < frames.count ? 1 : 0, pc: pc)
    },
    shadowPC: { index in
      index < shadows.count ? shadows[Int(index)] : nil
    },
    capacity: UInt64(bytes.count),
    write: {
      bytes[Int($0)] = $1
      return true
    })
  #expect(length == PerformanceSampleLayout.recordBytes)
  let sample = (bytes: bytes, length: length)
  #expect(sampleRing.publish(sample) == .stored)
  #expect(sampleRing.publish(sample) == .full)

  #expect(box.step { _ in false } == .backpressure)
  #expect(box.sampleConsumed(sampleToken) == 0)
  var markers: [[UInt8]] = []
  #expect(
    box.step { packet in
      markers.append(packet)
      return true
    } == .progress)
  #expect(markers == [perfettoLossMarker()])
  #expect(box.sampleConsumed(sampleToken) == 0)
  #expect(box.sampleLost(sampleToken) == 1)

  // Loss acceptance does not consume or reorder the stored sample behind it.
  #expect(box.drainOne() == .progress)
  #expect(box.sampleConsumed(sampleToken) == sample.length)
}

/// Scale benchmark for sample rings inside the unified fan-in: empty fixed
/// sample slots must cost nothing, and export must remain flat in the number
/// of samples already exported through the same stream.
@Test func traceEvidenceSampleStepCostDoesNotGrowWithSlotCapacityOrHistory() throws {
  func cost(sampleCapacity: Int, history: Int) throws -> Double {
    let box = try #require(
      TraceEvidenceBox(cpus: 1, capacity: 64, sampleCapacity: sampleCapacity))
    let sampleRing = try #require(TraceEvidenceSampleRing())
    let token = try #require(
      box.attachPerformanceSample(mapping: sampleRing.storage, label: "session 44"))
    var monotonic: UInt64 = 1
    for _ in 0..<history {
      let sample = try #require(traceEvidenceSample(time: monotonic))
      #expect(sampleRing.publish(sample) == .stored)
      #expect(box.drainOne() == .progress)
      monotonic += 1
    }

    let batch = 64
    var best = UInt64.max
    for _ in 0..<5 {
      var batchBytes: UInt64 = 0
      for _ in 0..<batch {
        let sample = try #require(traceEvidenceSample(time: monotonic))
        batchBytes += sample.length
        #expect(sampleRing.publish(sample) == .stored)
        monotonic += 1
      }
      let firstConsumed = try #require(box.sampleConsumed(token))
      var calls = 0
      let start = traceEvidenceNanoseconds()
      while box.sampleConsumed(token) != firstConsumed + batchBytes {
        #expect(box.step { _ in true } == .progress)
        calls += 1
      }
      best = min(best, traceEvidenceNanoseconds() - start)
      #expect(calls == batch)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(sampleCapacity: 1, history: 0)
  let large = try cost(sampleCapacity: 4096, history: 5_000)
  print(
    "trace evidence sample step: one slot \(small) ns; 4096 slots after 5,000 samples \(large) ns")
  // The attached ring's packet emission allocates in this host test, so the
  // absolute noise allowance is generous; scanning empty slots or exported
  // history would diverge by orders of magnitude at these dimensions.
  #expect(large <= small * 8 + 4_000)
}

/// Scale benchmark for canonical thread associations. Association lookup,
/// duplicate refusal and replacement must use indexed state: neither the
/// service's reserved user-slot capacity nor a long detach/replacement
/// history may make the operation scan slots.
@Test func userThreadAssociationCostDoesNotGrowWithCapacityOrReplacementHistory() throws {
  func cost(userCapacity: Int, history: Int) throws -> Double {
    let box = try #require(TraceEvidenceBox(cpus: 1, capacity: 64, userCapacity: userCapacity))
    let ring = try #require(TraceEvidenceUserRing(thread: 45))
    for _ in 0..<history {
      let token = box.attachUserTraceThread(mapping: ring.storage, thread: 45)!
      #expect(box.detachUserTrace(token))
    }

    let batch = 256
    var best = UInt64.max
    for _ in 0..<5 {
      let start = traceEvidenceNanoseconds()
      for _ in 0..<batch {
        let token = box.attachUserTraceThread(mapping: ring.storage, thread: 45)!
        if box.userToken(thread: 45) != token { Issue.record("association lookup missed") }
        if !box.detachUserTrace(token) { Issue.record("association detach refused") }
      }
      best = min(best, traceEvidenceNanoseconds() - start)
    }
    return Double(best) / Double(batch)
  }

  let small = try cost(userCapacity: 4, history: 0)
  let large = try cost(userCapacity: 4096, history: 5_000)
  print(
    "user thread association: 4 slots \(small) ns; 4096 slots after 5,000 replacements \(large) ns")
  // Hash-table and token bookkeeping dominate this host measurement. The
  // allowance still rejects a scan of empty slots or replacement generations.
  #expect(large <= small * 8 + 2_000)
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
