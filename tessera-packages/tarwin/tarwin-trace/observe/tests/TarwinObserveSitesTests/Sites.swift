import TarwinBlock
import TarwinBlockWire
import TarwinFsWire
import TarwinObserve
import TarwinObserveSites
import TarwinPower
import TRFS
import TarwinProbe
import TarwinSched
import TarwinTrace
import Testing

private final class Platform: KernelObserverPlatform, @unchecked Sendable {
  var clock: UInt64 = 100
  var entered: [[UInt64]] = []
  func monotonicNanos() -> UInt64 {
    clock += 1
    return clock
  }
  func retiredInstructions() -> UInt64 { 0 }
  func enterProbe(image: UInt64, context: borrowing ProbeContext) -> UInt64 {
    entered.append(context.withLanes { Array($0) })
    return 0
  }
  func redirectEndpointLive(_ endpoint: UInt64) -> Bool { false }
}

private final class Kernel {
  let platform = Platform()
  let traceStorage: UnsafeMutableRawBufferPointer
  let hookStorage: UnsafeMutableRawBufferPointer
  var observer: KernelObserver<Platform>

  init?(cpus: UInt64 = 4) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: 64),
      let hookBytes = KernelObserver<Platform>.hookStorageBytes(additionalPoints: 0)
    else { return nil }
    traceStorage = .allocate(byteCount: Int(traceBytes), alignment: 4096)
    hookStorage = .allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
    guard
      let observer = KernelObserver(
        platform: platform, cpus: cpus, ringCapacity: 64, traceStorage: traceStorage,
        hookStorage: hookStorage)
    else {
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }
    self.observer = observer
    for kind in [TraceKind.contextSwitch, .wake, .block, .power] {
      _ = self.observer.trace.gate.set(kind, enabled: true)
    }
  }

  deinit {
    traceStorage.deallocate()
    hookStorage.deallocate()
  }

  func arm(_ identifier: UInt64) -> Bool {
    guard let point = observer.point(identifier) else { return false }
    return point.pointee.claim(image: 5) && point.pointee.arm(image: 5, worstCaseCost: 100)
  }

  func records(cpu: UInt64) -> [TraceRecord] {
    guard let region = observer.trace.ringRegion(cpu: cpu),
      let view = KernelTraceRingView(mapping: region)
    else { return [] }
    var found: [TraceRecord] = []
    var tail: UInt64 = 0
    while tail < view.head() {
      let slot = tail & (view.capacity - 1)
      guard let record = parseKernelTraceRecord({ view.copyByte(slot, $0) ?? 0xFF }) else { break }
      found.append(record)
      tail += 1
    }
    return found
  }

  func events(cpu: UInt64) -> [KernelEvent] { records(cpu: cpu).compactMap { KernelEvent($0) } }
}

@Test func schedulerEventsReachTheRingOfTheirCPUAndTheSchedulerProbes() throws {
  let kernel = try #require(Kernel())
  #expect(kernel.arm(kernel.observer.hooks.scheduler))
  kernel.observer.schedulerEvent(.wakeUp(cpu: 2, thread: 9, at: 1_000))
  kernel.observer.schedulerEvent(
    .contextSwitch(cpu: 2, from: 0, fromRunnable: false, to: 9, charging: 9, at: 1_040))
  kernel.observer.schedulerEvent(.migration(thread: 9, from: 2, to: 3, at: 1_100))
  kernel.observer.schedulerEvent(
    .contextSwitch(cpu: 3, from: 0, fromRunnable: false, to: 9, charging: 9, at: 1_120))
  #expect(
    kernel.events(cpu: 2) == [
      .wakeUp(thread: 9, wakerThread: 0), .contextSwitch(previousThread: 0, nextThread: 9),
    ])
  // The scheduler's instants are kept, so latency is the distance between
  // the wake-up and the switch.
  #expect(kernel.records(cpu: 2).map(\.monotonicNanos) == [1_000, 1_040])
  #expect(kernel.events(cpu: 3) == [.contextSwitch(previousThread: 0, nextThread: 9)])
  #expect(
    kernel.platform.entered == [
      [ProbeSchedulerEvent.wakeUp.rawValue, 9, 2, 2, 2],
      [ProbeSchedulerEvent.contextSwitch.rawValue, 9, 2, 2, 2],
      [ProbeSchedulerEvent.migration.rawValue, 9, 3, 2, 3],
      [ProbeSchedulerEvent.contextSwitch.rawValue, 9, 3, 3, 3],
    ])
}

@Test func everyBlockOperationIsTracedUnderItsOwnNameAtRequestAndCompletion() throws {
  let operations: [(BlockOp, KernelBlockOperation)] = [
    (.read, .read), (.write, .write), (.flush, .flush), (.fua, .forcedWrite),
    (.discard, .discard), (.zero, .writeZeroes), (.zone, .zone), (.atomic, .atomicWrite),
  ]
  // The trace names stay distinct: no two block operations collapse into one.
  #expect(Set(operations.map { $0.1.rawValue }).count == operations.count)
  let kernel = try #require(Kernel())
  #expect(kernel.arm(kernel.observer.hooks.block))
  var expected = [KernelEvent]()
  var lanes = [[UInt64]]()
  for (index, (operation, name)) in operations.enumerated() {
    let id = UInt64(500 + index)
    let command = BlockCommand(
      op: operation, lba: 4_096 + UInt64(index), blocks: 16, qos: .utility, queue: 1)
    let ticket = BlockTicket(command: command, id: id, state: .issued, replay: false)
    kernel.observer.blockEvent(.request(ticket, queue: 1, epoch: 3), device: 77, cpu: 1)
    kernel.observer.blockEvent(
      .completion(ticket, queue: 1, epoch: 3, status: .media), device: 77, cpu: 1)
    expected.append(.block(device: 77, request: id, operation: name, phase: .request))
    expected.append(.block(device: 77, request: id, operation: name, phase: .completion))
    let quality = UInt64(IoQos.utility.rawValue)
    lanes.append([ProbeIOEvent.request.rawValue, 77, id, 4_096 + UInt64(index), 16, quality, 0])
    lanes.append([
      ProbeIOEvent.completion.rawValue, 77, id, 4_096 + UInt64(index), 16, quality,
      UInt64(BlockStatus.media.rawValue),
    ])
  }
  #expect(kernel.events(cpu: 1) == expected)
  #expect(kernel.platform.entered == lanes)
}

@Test func aSystemPowerChangeIsTracedAndReadsBackAsTheSameChange() throws {
  let kernel = try #require(Kernel())
  let changes = [
    PowerStateEvent(boot: 10, from: .running, to: .suspendToIdle, phase: .none, cause: .request),
    PowerStateEvent(
      boot: 20, from: .suspendToIdle, to: .running, phase: .none, cause: .wakeInterrupt),
    PowerStateEvent(
      boot: 30, from: .running, to: .connectedStandby, phase: .idle, cause: .request),
    PowerStateEvent(
      boot: 40, from: .connectedStandby, to: .connectedStandby, phase: .maintenance,
      cause: .wakeTimer),
    PowerStateEvent(
      boot: 50, from: .connectedStandby, to: .running, phase: .none, cause: .policyChange),
    PowerStateEvent(boot: 60, from: .running, to: .off, phase: .none, cause: .request),
  ]
  for change in changes { kernel.observer.powerEvent(change, cpu: 0) }
  var read = [PowerStateEvent?]()
  for (index, event) in kernel.events(cpu: 0).enumerated() {
    guard case .powerState(let domain, let previous, let next) = event else {
      Issue.record("not a power record")
      continue
    }
    // The whole system is power domain zero.
    #expect(domain == 0)
    read.append(PowerTraceWords.event(previous: previous, next: next, boot: changes[index].boot))
  }
  #expect(read == changes)
  // Words no system power change produces are not read as one.
  #expect(PowerTraceWords.event(previous: 9, next: 0, boot: 0) == nil)
  #expect(PowerTraceWords.event(previous: 0, next: 9, boot: 0) == nil)
  #expect(PowerTraceWords.event(previous: 0, next: 1 << 24, boot: 0) == nil)
  #expect(PowerTraceWords.event(previous: 1 << 8, next: 0, boot: 0) == nil)
}

@Test func fileRequestsAndCompletionsReachTheFileProbesAndNoTraceRing() throws {
  let kernel = try #require(Kernel())
  #expect(kernel.arm(kernel.observer.hooks.file))
  let read = FsRecord(
    op: .read, id: 900, node: 41, other: 0, offset: 4_096, input: 0, output: 7, inputBytes: 0,
    outputBytes: 512)
  let remove = FsRecord(
    op: .remove, id: 901, node: 42, other: 0, offset: 0, input: 8, output: 0, inputBytes: 12,
    outputBytes: 0)
  kernel.observer.fileEvent(.request(volume: 6, epoch: 2, read), cpu: 1)
  kernel.observer.fileEvent(.request(volume: 6, epoch: 2, remove), cpu: 1)
  kernel.observer.fileEvent(
    .completion(volume: 6, epoch: 2, read, status: .ok, produced: 512), cpu: 2)
  kernel.observer.fileEvent(
    .completion(volume: 6, epoch: 2, remove, status: .denied, produced: 0), cpu: 2)
  let readOp = UInt64(FsOp.read.rawValue)
  let removeOp = UInt64(FsOp.remove.rawValue)
  #expect(
    kernel.platform.entered == [
      [ProbeIOEvent.request.rawValue, 6, 41, 900, readOp, 0],
      [ProbeIOEvent.request.rawValue, 6, 42, 901, removeOp, 0],
      [ProbeIOEvent.completion.rawValue, 6, 41, 900, readOp, UInt64(FsStatus.ok.rawValue)],
      [ProbeIOEvent.completion.rawValue, 6, 42, 901, removeOp, UInt64(FsStatus.denied.rawValue)],
    ])
  for cpu in 0..<4 as Range<UInt64> { #expect(kernel.records(cpu: cpu).isEmpty) }
}
