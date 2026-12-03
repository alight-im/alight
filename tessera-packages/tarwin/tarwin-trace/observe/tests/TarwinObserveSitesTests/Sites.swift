import TarwinABI
import TarwinBlock
import TarwinBlockWire
import TarwinFsWire
import TarwinObserve
import TarwinObserveSites
import TarwinPower
import TRFS
import TarwinProbe
import TarwinSched
import TarwinSyscall
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

/// A provider owning one Tarwin-only call of eight arguments and nothing
/// else; the tail of an x64 call arrives through the copy hook.
private struct ThreadCalls: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadCreate ? 8 : nil
  }
  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    for index in destination.indices { destination[index] = 60 + UInt64(index) }
    return true
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult(detail: 7, first: words[0] + words[7], second: 9)
  }
}

@Test func dispatchedSystemCallsReachTheCallersRingAndTheSystemCallProbes() throws {
  let kernel = try #require(Kernel())
  _ = kernel.observer.trace.gate.set(.syscall, enabled: true)
  #expect(kernel.arm(kernel.observer.hooks.systemCallEntry))
  #expect(kernel.arm(kernel.observer.hooks.systemCallExit))
  var provider = ThreadCalls()
  var scratch = [UInt64](repeating: 0, count: 8)
  var refusedStatus: UInt64 = 0
  withUnsafePointer(to: &kernel.observer) { observer in
    scratch.withUnsafeMutableBufferPointer { buffer in
      func trap(_ number: UInt64, cpu: UInt64) -> UInt64 {
        var site = KernelCallObserver(observer: observer, cpu: cpu, thread: 21)
        var frame = X64SyscallFrame()
        frame.rax = number
        (frame.rdi, frame.rsi, frame.rdx, frame.r10, frame.r8, frame.r9) = (
          10, 20, 30, 40, 50, 0x1_0000
        )
        frame.rcx = 0x1002
        let outcome = dispatchX64Syscall(
          frame: &frame, libraryCode: 0x1000..<0x2000, userRange: 0x1_0000..<0x2_0000,
          scratch: buffer, provider: &provider, observer: &site)
        #expect(outcome == .resumeUser)
        return frame.rax
      }
      // A Tarwin-only call, numbered above the public calls, that succeeds;
      // then a number nobody handles, which the dispatcher refuses.
      #expect(trap(TarwinCall.threadCreate, cpu: 1) == 0)
      refusedStatus = trap(TarwinCall.handleClose, cpu: 1)
    }
  }
  #expect(refusedStatus != 0)
  let create = try #require(UInt32(exactly: TarwinCall.threadCreate))
  let close = try #require(UInt32(exactly: TarwinCall.handleClose))
  #expect(
    kernel.events(cpu: 1) == [
      .systemCall(thread: 21, number: create, phase: .entry, status: 0),
      .systemCall(thread: 21, number: create, phase: .exit, status: 0),
      .systemCall(thread: 21, number: close, phase: .entry, status: 0),
      .systemCall(
        thread: 21, number: close, phase: .exit,
        status: UInt32(truncatingIfNeeded: refusedStatus)),
    ])
  // A probe reads the number, six arguments in the call's order (the sixth
  // from the tail, not the tail's address) and at exit the whole reply.
  #expect(
    kernel.platform.entered == [
      [TarwinCall.threadCreate, 10, 20, 30, 40, 50, 60],
      [TarwinCall.threadCreate, 10, 20, 30, 40, 50, 60, 0, 7, 72, 9],
      [TarwinCall.handleClose, 0, 0, 0, 0, 0, 0],
      [TarwinCall.handleClose, 0, 0, 0, 0, 0, 0, refusedStatus, 0, 0, 0],
    ])
}

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// A system call nobody observes pays the two class tests and the two hook
/// tests of its entry and exit and nothing that grows with the trace or the
/// number of calls made: a million dispatches, best thread-CPU time of
/// several batches, reported per call, with the ring left empty.
@Test func unobservedSystemCallDispatchBenchmark() throws {
  let kernel = try #require(Kernel())
  var provider = ThreadCalls()
  var scratch = [UInt64](repeating: 0, count: 8)
  let calls = 1_000_000
  var best = UInt64.max
  var resumed = 0
  withUnsafePointer(to: &kernel.observer) { observer in
    scratch.withUnsafeMutableBufferPointer { buffer in
      for _ in 0..<8 {
        let start = cpuNanoseconds()
        for index in 0..<calls {
          var site = KernelCallObserver(observer: observer, cpu: 1, thread: 21)
          var frame = X64SyscallFrame()
          frame.rax = TarwinCall.threadCreate
          frame.rdi = UInt64(index)
          frame.r9 = 0x1_0000
          frame.rcx = 0x1002
          if dispatchX64Syscall(
            frame: &frame, libraryCode: 0x1000..<0x2000, userRange: 0x1_0000..<0x2_0000,
            scratch: buffer, provider: &provider, observer: &site) == .resumeUser
          {
            resumed += 1
          }
        }
        best = min(best, cpuNanoseconds() - start)
      }
    }
  }
  print("unobserved system-call dispatch: \(Double(best) / Double(calls)) ns per call")
  #expect(resumed == 8 * calls)
  #expect(kernel.events(cpu: 1).isEmpty && kernel.platform.entered.isEmpty)
}
