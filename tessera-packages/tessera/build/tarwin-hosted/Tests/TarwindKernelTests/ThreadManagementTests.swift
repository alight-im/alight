import Foundation
import XCTest
import TarwinObject
import TarwinSched
import TarwinSyscall
@testable import TarwindKernel
#if os(Linux)
@testable import TarwinTaskTransport
#endif

/// Thread identity and management. The hosted machine-thread seam is macOS
/// bound, so these tests seed the kernel-side decision half of spawn — object,
/// lane join, scheduler admission, registration — exactly as spawn leaves it,
/// and exercise the management surface over that state. Machine teardown on
/// kill is verified on the macOS harness.
final class ThreadManagementTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
  }

  private func call(_ kernel: Tarwind, _ process: TarwindProcessID, _ thread: UInt64 = 0,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]), threadID: thread)
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  /// Replicates the decision half of spawn: the thread object, its handle,
  /// the lane join and start, the scheduler admission and the registration,
  /// all keyed on the object koid. Returns the thread identity and handle.
  private func seedThread(_ kernel: Tarwind, _ process: TarwindProcessID, qos: UInt32 = 2)
    -> (thread: UInt64, handle: UInt64)?
  {
    kernel.state.lock.withLock {
      let state = kernel.state
      guard let record = state.processes[process],
        let header = ObjectHeader(
          source: state.source, ownerJob: record.execution.pointee.job.id,
          kind: TarwinKind.thread, maximumRights: TarwinRights.defaultCreated)
      else { return nil }
      let stored = state.arena.store(consume header)
      state.headers.append(stored)
      let koid = stored.pointee.koid
      var installed: UInt64 = 0
      switch record.withHandlesWriter({ table in
        table.install(UnsafePointer(stored), rights: TarwinRights.defaultCreated)
      }) {
      case .installed(let handle): installed = handle
      default: return nil
      }
      guard let executionValue = ThreadExecution(
        header: UnsafePointer(stored), process: record.execution.pointee.member,
        job: record.execution.pointee.job)
      else { return nil }
      let threadExecution = state.arena.store(consume executionValue)
      guard case .added = record.execution.pointee.join(
        threadExecution, qos: UInt8(qos), realtimeEntitled: record.hasRealtimeSchedulingGrant,
        tree: state.jobTree.pointee)
      else { return nil }
      guard state.schedulerHeart.create(id: koid, qos: hostedBaseSchedulingClass(qos)),
        state.schedulerHeart.wake(koid, now: state.now().monotonic) != nil,
        record.execution.pointee.start(koid, tree: state.jobTree.pointee)
      else { return nil }
      let registration = HostedThreadRegistration(header: stored, process: process)
      registration.qos = qos
      state.threadObjects[koid] = registration
      return (koid, installed)
    }
  }

  private func setRealtimeGrant(_ kernel: Tarwind, _ process: TarwindProcessID, _ value: Bool) {
    kernel.state.lock.withLock { kernel.state.processes[process]?.hasRealtimeSchedulingGrant = value }
  }

  private func registration(_ kernel: Tarwind, _ thread: UInt64) -> HostedThreadRegistration? {
    kernel.state.lock.withLock { kernel.state.threadObjects[thread] }
  }

  func testThreadExecutionMetadataChargesExecutingProcessNotHandleFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-metadata-owner")
    let peer = kernel.createKernelProcess(name: "thread-metadata-peer")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let bytes = UInt64(MemoryLayout<ThreadExecution>.stride)
    var charges = kernel.state.lock.withLock { kernel.state.threadMetadataFootprints() }
    XCTAssertEqual(charges[process], bytes)
    XCTAssertNil(charges[peer])

    try kernel.state.lock.withLock {
      let state = kernel.state
      let source = try XCTUnwrap(state.processes[process])
      let target = try XCTUnwrap(state.processes[peer])
      let header = try XCTUnwrap(state.threadObjects[seeded.thread]?.header)
      guard case .found(let grant) = source.handleReader.pinWithinEpoch(
        seeded.handle, kind: TarwinKind.thread, need: TarwinRights.duplicate)
      else { return XCTFail("thread handle pin failed") }
      let result = target.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { state.retired.append($0) }
      guard case .installed = result else { return XCTFail("peer thread handle install failed") }
      state.synchronizeAllFootprints()
    }
    charges = kernel.state.lock.withLock { kernel.state.threadMetadataFootprints() }
    XCTAssertEqual(charges[process], bytes)
    XCTAssertNil(charges[peer])
  }


  func testSchedulerSlotMetadataChargesExecutingProcessAndReleasesAtExit() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "scheduler-slot-owner")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let peer = try XCTUnwrap(seedThread(kernel, process))
    let bytes = UInt64(BootstrapCPU.slotStorageBytes)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    var charges = kernel.state.lock.withLock { kernel.state.schedulerSlotMetadataFootprints() }
    XCTAssertEqual(charges[process], 2 * bytes, "each registered thread occupies one slot")

    XCTAssertEqual(call(kernel, process, peer.thread, TarwinCall.threadKill, [victim.handle]).status, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.schedulerSlotMetadataFootprints() }
    XCTAssertEqual(charges[process], bytes, "thread exit removes the scheduler slot charge")
  }

  func testThreadIdReturnsObjectKoid() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tid")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let result = call(kernel, process, 0, TarwinCall.threadId, [seeded.handle])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, seeded.thread)
    // The identity is the object koid: registration, scheduler and lane join
    // all key on the same value.
    XCTAssertNotNil(registration(kernel, seeded.thread))
  }

  func testThreadIdRejectsBadHandles() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tid-bad")
    _ = try XCTUnwrap(seedThread(kernel, process))
    // Unknown handle.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadId, [9999]).code, 2)
  }

  func testThreadCurrentInstallsOneCachedBorrowedHandle() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tcurrent")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let first = call(kernel, process, seeded.thread, TarwinCall.threadCurrent, [])
    XCTAssertEqual(first.status, 0)
    XCTAssertNotEqual(first.first, 0)
    // Repeated calls return the same cached borrowed name.
    let second = call(kernel, process, seeded.thread, TarwinCall.threadCurrent, [])
    XCTAssertEqual(second.first, first.first)
    // The borrowed handle carries Manage: it can drive management operations.
    let qos = call(kernel, process, seeded.thread, TarwinCall.threadSetQos, [first.first, 1])
    XCTAssertEqual(qos.status, 0)
    // Thread zero is the bootstrap context: no current thread exists.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadCurrent, []).code, 23)
  }

  func testSetQosAppliesAndDropsRealtime() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tqos")
    setRealtimeGrant(kernel, process, true)
    let seeded = try XCTUnwrap(seedThread(kernel, process, qos: 2))
    // Realtime admission first, then a plain setQos revocation: the policy
    // record clears and the base class applies.
    let rt = call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000, 100_000, 500_000])
    XCTAssertEqual(rt.status, 0)
    XCTAssertNotNil(registration(kernel, seeded.thread)?.realtimePolicy)
    let qos = call(kernel, process, 0, TarwinCall.threadSetQos, [seeded.handle, 1])
    XCTAssertEqual(qos.status, 0)
    let record = try XCTUnwrap(registration(kernel, seeded.thread))
    XCTAssertEqual(record.qos, 1)
    XCTAssertNil(record.realtimePolicy)
  }

  func testPolicyChangesDispatchBeforeReleasingKernelLock() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-dispatch")
    setRealtimeGrant(kernel, process, true)
    let normal = try XCTUnwrap(seedThread(kernel, process, qos: 2))
    let target = try XCTUnwrap(seedThread(kernel, process, qos: 0))

    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      let context = CallContext(state: state, process: record, id: process, threadID: 0, slot: 0)
      XCTAssertEqual(state.schedulerHeart.running, normal.thread)
      XCTAssertEqual(context.applyThread(named: target.handle, need: TarwinRights.manage,
        operation: .setQos(4)), .applied(.ok))
      XCTAssertEqual(state.schedulerHeart.running, target.thread)
      XCTAssertEqual(context.applyThread(named: target.handle, need: TarwinRights.manage,
        operation: .setQos(0)), .applied(.ok))
      XCTAssertEqual(state.schedulerHeart.running, normal.thread)
      XCTAssertEqual(context.applyThread(named: target.handle, need: TarwinRights.manage,
        operation: .setRealtime(period: 1_000_000_000, computation: 500_000_000,
          constraint: 500_000_000)), .applied(.ok))
      XCTAssertEqual(state.schedulerHeart.running, target.thread)
      XCTAssertEqual(context.applyThread(named: target.handle, need: TarwinRights.manage,
        operation: .setQos(0)), .applied(.ok))
      XCTAssertEqual(state.schedulerHeart.running, normal.thread)
    }
  }

  func testDefaultQosUsesDefaultStarvationBound() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "qos-bound")
    let background = try XCTUnwrap(seedThread(kernel, process, qos: 0))
    let interactive = try XCTUnwrap(seedThread(kernel, process, qos: 4))
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [background.handle, 2]).status, 0)

    kernel.state.lock.withLock {
      let state = kernel.state
      XCTAssertEqual(state.schedulerHeart.running, interactive.thread)
      _ = state.schedulerHeart.dispatch(now: state.now().monotonic + 100_000_000)
      XCTAssertEqual(state.schedulerHeart.running, background.thread)
    }
  }

  func testIndeterminateHostPolicyStopsAndRetiresProcessThreads() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-failure")
    let first = try XCTUnwrap(seedThread(kernel, process))
    let second = try XCTUnwrap(seedThread(kernel, process))
    let firstRecord = try XCTUnwrap(registration(kernel, first.thread))
    let secondRecord = try XCTUnwrap(registration(kernel, second.thread))
    kernel.state.lock.withLock {
      let state = kernel.state
      state.failHostedPolicyTransport(process, error: .unsupported) { .success(()) }
      XCTAssertTrue(firstRecord.terminated)
      XCTAssertTrue(secondRecord.terminated)
      XCTAssertNil(state.processes[process])
      XCTAssertNil(state.schedulerHeart.serviceTime(first.thread, now: state.now().monotonic))
      XCTAssertNil(state.schedulerHeart.serviceTime(second.thread, now: state.now().monotonic))
    }
  }

  func testFailedHostTerminationStopsKernel() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-failure-stop")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let record = try XCTUnwrap(registration(kernel, seeded.thread))
    kernel.state.lock.withLock {
      kernel.state.failHostedPolicyTransport(process, error: .unsupported) {
        .failure(.unsupported)
      }
      XCTAssertTrue(kernel.state.stopped)
      XCTAssertFalse(record.terminated)
    }
  }

  func testFinalCpuSamplingRequiresSuspensionAndPreservesPerThreadErrors() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "cpu-snapshot")
    let otherProcess = kernel.createKernelProcess(name: "cpu-other")
    let first = try XCTUnwrap(seedThread(kernel, process))
    let second = try XCTUnwrap(seedThread(kernel, process))
    let other = try XCTUnwrap(seedThread(kernel, otherProcess))
    let firstRecord = try XCTUnwrap(registration(kernel, first.thread))
    let secondRecord = try XCTUnwrap(registration(kernel, second.thread))
    let otherRecord = try XCTUnwrap(registration(kernel, other.thread))

    kernel.state.lock.withLock {
      let state = kernel.state
      var sampled: [UInt64] = []
      state.captureFinalCpuTime(process, suspend: { .failure(.unsupported) }) { thread in
        sampled.append(thread)
        return .success(1)
      }
      XCTAssertTrue(sampled.isEmpty)
      XCTAssertNil(firstRecord.finalCpuTime)
      XCTAssertNil(secondRecord.finalCpuTime)

      // A thread may already have been stopped and sampled before cleanup failed.
      secondRecord.finalCpuTime = 456_000
      state.captureFinalCpuTime(process, suspend: { .success(()) }) { thread in
        sampled.append(thread)
        return thread == first.thread ? .success(123_000) : .failure(.unsupported)
      }
      XCTAssertEqual(Set(sampled), Set([first.thread, second.thread]))
      XCTAssertEqual(firstRecord.finalCpuTime, 123_000)
      XCTAssertEqual(secondRecord.finalCpuTime, 456_000)
      XCTAssertNil(otherRecord.finalCpuTime)
    }
  }

  func testIndeterminateHostPolicyCancelsPendingThreadSleep() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-failure-wait")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    var registers = TarwinCallRegisters(
      number: TarwinCall.threadSleep, arguments: CallRegisters(.max),
      threadID: seeded.thread)
    guard case .blocked = kernel.gate.call(process: process, registers: &registers) else {
      return XCTFail("sleep did not block")
    }
    kernel.state.lock.withLock {
      let state = kernel.state
      XCTAssertEqual(state.pending.count, 1)
      state.failHostedPolicyTransport(process, error: .unsupported) { .success(()) }
      XCTAssertTrue(state.pending.isEmpty)
      XCTAssertNil(state.processes[process])
      XCTAssertNil(state.schedulerHeart.serviceTime(seeded.thread, now: state.now().monotonic))
    }
  }

  func testHostFailurePreservesRequestedExitCode() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-failure-exit")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))

    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      XCTAssertTrue(record.execution.pointee.requestExit(
        TaskExit(.killed, code: 37), tree: state.jobTree.pointee, stop: { _ in }))
      state.failHostedPolicyTransport(process, error: .unsupported) { .success(()) }
      XCTAssertNil(state.processes[process])
      XCTAssertTrue(registration.terminated)
      XCTAssertEqual(registration.exitCode, 37)
      XCTAssertFalse(state.stopped)
    }
  }

  func testHostFailureStopsWhenLifecycleThreadCannotRetire() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "policy-failure-inconsistent")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))

    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      XCTAssertTrue(record.execution.pointee.stopped(
        victim.thread, code: 0, tree: state.jobTree.pointee,
        notify: { state.notify($0) }, retire: { state.retired.append($0) }))
      state.failHostedPolicyTransport(process, error: .unsupported) { .success(()) }
      XCTAssertTrue(state.stopped)
      XCTAssertNotNil(state.processes[process])
      XCTAssertFalse(registration.terminated)
    }
  }

  func testFaultCancelsPendingThreadSleep() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "fault-wait")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    var registers = TarwinCallRegisters(
      number: TarwinCall.threadSleep, arguments: CallRegisters(.max), threadID: victim.thread)
    guard case .blocked(let continuation) = kernel.gate.call(process: process, registers: &registers)
    else { return XCTFail("sleep did not block") }

    kernel.injectException(process: process, kind: .badAccess)
    XCTAssertEqual(kernel.gate.completion(continuation)?.code, 26)
    XCTAssertFalse(kernel.gate.cancel(continuation))
    XCTAssertNil(kernel.state.lock.withLock { kernel.state.processes[process] })
  }

  func testInjectedFaultDoesNotRetireStoppedKernelState() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "fault-after-stop")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))
    kernel.state.lock.withLock { kernel.state.stopped = true }
    kernel.injectException(process: process, kind: .badAccess)
    kernel.state.lock.withLock {
      XCTAssertNotNil(kernel.state.processes[process])
      XCTAssertFalse(registration.terminated)
    }
  }

  func testFatalExceptionRetiresOnlyAfterHostTermination() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "fatal-order")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))
    var registers = TarwinCallRegisters(
      number: TarwinCall.threadSleep, arguments: CallRegisters(.max), threadID: victim.thread)
    guard case .blocked(let continuation) = kernel.gate.call(process: process, registers: &registers)
    else { return XCTFail("sleep did not block") }

    kernel.state.prepareFault(process: process)
    kernel.state.lock.withLock {
      XCTAssertNotNil(kernel.state.processes[process])
      XCTAssertFalse(registration.terminated)
      XCTAssertNotNil(kernel.state.pending[continuation])
    }
    kernel.state.hostTaskTerminationFinished(
      process: process, kind: .badAccess, code: 1, address: 0, pc: 0, status: 0)
    XCTAssertEqual(kernel.gate.completion(continuation)?.code, 26)
    XCTAssertTrue(kernel.state.lock.withLock { registration.terminated })
    XCTAssertNil(kernel.state.lock.withLock { kernel.state.processes[process] })
  }

  func testFatalExceptionFailedHostTerminationRetainsState() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "fatal-stop-failure")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))

    kernel.state.prepareFault(process: process)
    kernel.state.hostTaskTerminationFinished(
      process: process, kind: .badAccess, code: 1, address: 0, pc: 0, status: 5)
    kernel.state.lock.withLock {
      XCTAssertTrue(kernel.state.stopped)
      XCTAssertNotNil(kernel.state.processes[process])
      XCTAssertFalse(registration.terminated)
    }
  }

  #if os(Linux)
  func testFatalProcessCleanupWaitsForBothTerminationAndReaping() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    for reapFirst in [true, false] {
      let process = kernel.createKernelProcess(name: "fatal-reap-order")
      let victim = try XCTUnwrap(seedThread(kernel, process))
      var registers = TarwinCallRegisters(
        number: TarwinCall.threadSleep, arguments: CallRegisters(.max), threadID: victim.thread)
      guard case .blocked(let continuation) = kernel.gate.call(process: process, registers: &registers)
      else { return XCTFail("sleep did not block") }
      let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
      try kernel.state.lock.withLock {
        let record = try XCTUnwrap(kernel.state.processes[process])
        record.hosted = try HostedTaskInstance(task: task) { _ in }
      }
      kernel.state.prepareFault(process: process)
      if reapFirst {
        kernel.state.lock.withLock {
          kernel.state.hostedProcessReaped(process, task: task)
          XCTAssertNotNil(kernel.state.processes[process])
          XCTAssertNotNil(kernel.state.pending[continuation])
        }
      }
      kernel.state.hostTaskTerminationFinished(
        process: process, kind: .badAccess, code: 7, address: 0, pc: 0, status: 0)
      XCTAssertEqual(kernel.gate.completion(continuation)?.code, 26)
      if !reapFirst {
        kernel.state.lock.withLock {
          XCTAssertNotNil(kernel.state.processes[process])
          kernel.state.hostedProcessReaped(process, task: task)
        }
      }
      XCTAssertNil(kernel.state.lock.withLock { kernel.state.processes[process] })
    }
  }

  func testUnexpectedHostedExitCancelsWaitsAndRetiresThreads() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "unexpected-host-exit")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))
    var registers = TarwinCallRegisters(
      number: TarwinCall.threadSleep, arguments: CallRegisters(.max), threadID: victim.thread)
    guard case .blocked(let continuation) = kernel.gate.call(process: process, registers: &registers)
    else { return XCTFail("sleep did not block") }
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let record = try XCTUnwrap(kernel.state.processes[process])
      record.hosted = try HostedTaskInstance(task: task) { _ in }
      kernel.state.hostedProcessReaped(process, task: task)
      XCTAssertNil(kernel.state.processes[process])
      XCTAssertTrue(registration.terminated)
      XCTAssertNil(registration.finalCpuTime)
      XCTAssertFalse(kernel.state.stopped)
    }
    XCTAssertEqual(kernel.gate.completion(continuation)?.code, 26)
  }

  func testNormalHostedExitWaitsUntilReaped() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "normal-host-exit")
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      let hosted = try HostedTaskInstance(task: task) { _ in }
      hosted.exitState = .terminationRequested
      record.hosted = hosted
      XCTAssertTrue(record.execution.pointee.requestExit(
        TaskExit(.exited, code: 0), tree: state.jobTree.pointee, stop: { _ in }))
      state.cleanupProcessIfReady(process)
      XCTAssertNotNil(state.processes[process])
      state.hostedProcessReaped(process, task: task)
      XCTAssertNil(state.processes[process])
    }
  }

  func testProcessExitDuringFaultDefersThreadStopToExceptionBoundary() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "exit-during-fault")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      let hosted = try HostedTaskInstance(task: task) { _ in }
      hosted.faultPending = true
      record.hosted = hosted
      XCTAssertTrue(state.requestProcessExit(process, cause: TaskExit(.killed, code: 37)))
      XCTAssertFalse(state.exitThread(victim.thread, code: 0))
      XCTAssertFalse(registration.terminated)
      XCTAssertFalse(state.stopped)
      state.hostedProcessReaped(process, task: task)
      XCTAssertNotNil(state.processes[process])
    }
    kernel.state.hostTaskTerminationFinished(
      process: process, kind: .badAccess, code: 7, address: 0, pc: 0, status: 0)
    kernel.state.lock.withLock {
      XCTAssertNil(kernel.state.processes[process])
      XCTAssertTrue(registration.terminated)
      XCTAssertEqual(registration.exitCode, 37)
      XCTAssertFalse(kernel.state.stopped)
    }
  }

  func testShutdownRetainsStateWhenHostCannotBeStopped() throws {
    let kernel = try boot()
    let process = kernel.createKernelProcess(name: "shutdown-stop-failure")
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let record = try XCTUnwrap(kernel.state.processes[process])
      record.hosted = try HostedTaskInstance(task: task) { _ in }
    }
    kernel.shutdown()
    kernel.state.lock.withLock {
      XCTAssertTrue(kernel.state.stopped)
      XCTAssertNotNil(kernel.state.processes[process])
    }
  }

  func testHostedRealtimeIsRejectedWithoutMutatingPolicy() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "unsupported-hosted-realtime")
    setRealtimeGrant(kernel, process, true)
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let registration = try XCTUnwrap(registration(kernel, victim.thread))
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let record = try XCTUnwrap(kernel.state.processes[process])
      record.hosted = try HostedTaskInstance(task: task) { _ in }
    }
    let result = call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [victim.handle, 1_000_000, 500_000, 500_000])
    XCTAssertEqual(result.code, 10)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [victim.handle, 5]).code, 10)
    kernel.state.lock.withLock {
      XCTAssertEqual(registration.qos, 2)
      XCTAssertNil(registration.realtimePolicy)
      XCTAssertEqual(kernel.state.schedulerHeart.cpu.deadlineUsedPpb, 0)
      XCTAssertFalse(kernel.state.stopped)
      kernel.state.hostedProcessReaped(process, task: task)
    }
  }

  func testHostedRealtimeSpawnIsRejectedBeforeAllocatingThread() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "unsupported-realtime-spawn")
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      record.hosted = try HostedTaskInstance(task: task) { _ in }
      let context = CallContext(state: state, process: record, id: process, threadID: 0, slot: 0)
      let result = context.spawn(entry: 1, argument: 0, stackSize: 0, guardSize: 0,
        qos: 5, detached: false, name: UnsafeRawBufferPointer(start: nil, count: 0))
      guard case .notEntitled = result else { return XCTFail("missing entitlement was not rejected") }
    }
    setRealtimeGrant(kernel, process, true)
    try kernel.state.lock.withLock {
      let state = kernel.state
      let record = try XCTUnwrap(state.processes[process])
      let context = CallContext(state: state, process: record, id: process, threadID: 0, slot: 0)
      let result = context.spawn(entry: 1, argument: 0, stackSize: 0, guardSize: 0,
        qos: 5, detached: false, name: UnsafeRawBufferPointer(start: nil, count: 0))
      guard case .unsupported = result else { return XCTFail("unsupported realtime was not rejected") }
      XCTAssertEqual(record.execution.pointee.threadCount, 0)
      XCTAssertTrue(state.threadObjects.isEmpty)
      XCTAssertFalse(state.stopped)
      state.hostedProcessReaped(process, task: task)
    }
  }
  #endif

  func testSetQosRealtimeRequiresEntitlement() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tqos-rt")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    // No realtime grant on the target process: qos 5 refuses with notEntitled.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [seeded.handle, 5]).code, 5)
    // Wire shape: qos above 5 is a shape failure before semantic validation.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [seeded.handle, 6]).code, 1)
  }

  func testRealtimeQosRequiresAndPreservesReservation() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "qos-requires-reservation")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    setRealtimeGrant(kernel, process, true)
    let record = try XCTUnwrap(registration(kernel, seeded.thread))
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [seeded.handle, 5]).code, 10)
    XCTAssertEqual(record.qos, 2)
    XCTAssertNil(record.realtimePolicy)
    XCTAssertEqual(kernel.state.lock.withLock { kernel.state.schedulerHeart.cpu.deadlineUsedPpb }, 0)

    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000_000, 500_000_000, 500_000_000]).code, 0)
    let reserved = kernel.state.lock.withLock { kernel.state.schedulerHeart.cpu.deadlineUsedPpb }
    XCTAssertEqual(reserved, 500_000_000)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [seeded.handle, 5]).code, 0)
    XCTAssertEqual(record.qos, 5)
    XCTAssertEqual(record.realtimePolicy?.computation, 500_000_000)
    XCTAssertEqual(kernel.state.lock.withLock { kernel.state.schedulerHeart.cpu.deadlineUsedPpb }, reserved)
  }

  func testSetRealtimeAdmitsAndValidates() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "trt")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    // Entitlement gate first.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000, 100_000, 500_000]).code, 5)
    setRealtimeGrant(kernel, process, true)
    // Wire validation: computation must not exceed constraint nor constraint period.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000, 600_000, 500_000]).code, 1)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 400_000, 100_000, 500_000]).code, 1)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 0, 100_000, 500_000]).code, 1)
    let ok = call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000, 100_000, 500_000])
    XCTAssertEqual(ok.status, 0)
    let policy = registration(kernel, seeded.thread)?.realtimePolicy
    XCTAssertEqual(policy?.period, 1_000_000)
    XCTAssertEqual(policy?.computation, 100_000)
    XCTAssertEqual(policy?.constraint, 500_000)
  }

  func testRealtimePolicyRespectsJobQosCeiling() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "realtime-ceiling")
    setRealtimeGrant(kernel, process, true)
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let tightened = kernel.state.lock.withLock {
      let tree = kernel.state.jobTree
      guard var limits = tree.pointee.policy(tree.pointee.root) else { return false }
      limits.maxQos = 4
      return tree.pointee.tighten(tree.pointee.root, to: limits)
    }
    XCTAssertTrue(tightened)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetRealtime,
      [seeded.handle, 1_000_000, 100_000, 500_000]).code, 4)
    let record = try XCTUnwrap(registration(kernel, seeded.thread))
    XCTAssertEqual(record.qos, 2)
    XCTAssertNil(record.realtimePolicy)
    XCTAssertEqual(kernel.state.lock.withLock {
      kernel.state.schedulerHeart.cpu.deadlineUsedPpb
    }, 0)
  }

  func testManagementRejectsWrongRightsAndUnknownThreads() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tmgmt-bad")
    _ = try XCTUnwrap(seedThread(kernel, process))
    // Unknown handle.
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadKill, [9999]).code, 2)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadSetQos, [9999, 1]).code, 2)
  }

  func testThreadKillValidationAndReturn() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "tkill")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    _ = try XCTUnwrap(seedThread(kernel, process))
    // Success must retire the thread, not merely acknowledge the request.
    let result = call(kernel, process, 0, TarwinCall.threadKill, [seeded.handle])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(registration(kernel, seeded.thread)?.terminated, true)
    XCTAssertEqual(call(kernel, process, 0, TarwinCall.threadKill, [seeded.handle]).code, 23)
  }

  func testThreadKillCancelsItsPendingSleep() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "kill-sleep")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let peer = try XCTUnwrap(seedThread(kernel, process))
    var registers = TarwinCallRegisters(
      number: TarwinCall.threadSleep, arguments: CallRegisters(.max), threadID: victim.thread)
    guard case .blocked(let continuation) = kernel.gate.call(process: process, registers: &registers)
    else { return XCTFail("sleep did not block") }

    XCTAssertEqual(call(kernel, process, peer.thread, TarwinCall.threadKill, [victim.handle]).status, 0)
    XCTAssertEqual(kernel.gate.completion(continuation)?.code, 26)
    XCTAssertFalse(kernel.gate.cancel(continuation))
    XCTAssertEqual(registration(kernel, victim.thread)?.terminated, true)
    XCTAssertEqual(registration(kernel, peer.thread)?.terminated, false)
  }

  func testFailedThreadStopRetiresWholeTaskAfterTermination() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-stop-failure")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let peer = try XCTUnwrap(seedThread(kernel, process))
    let victimRecord = try XCTUnwrap(registration(kernel, victim.thread))
    let peerRecord = try XCTUnwrap(registration(kernel, peer.thread))

    kernel.state.lock.withLock {
      let state = kernel.state
      let result = state.completeThreadExit(victim.thread, code: 0) { _, record in
        XCTAssertFalse(record.terminated)
        XCTAssertNotNil(state.schedulerHeart.serviceTime(victim.thread, now: state.now().monotonic))
        state.failHostedProcess(process, reason: "thread termination failed") { .success(()) }
        return false
      }
      XCTAssertFalse(result)
      XCTAssertTrue(victimRecord.terminated)
      XCTAssertTrue(peerRecord.terminated)
      XCTAssertNil(state.processes[process])
      XCTAssertNil(state.schedulerHeart.serviceTime(victim.thread, now: state.now().monotonic))
      XCTAssertNil(state.schedulerHeart.serviceTime(peer.thread, now: state.now().monotonic))
    }
  }

  func testFailedThreadAndTaskStopStopsKernelWithoutRetiringState() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "thread-and-task-stop-failure")
    let victim = try XCTUnwrap(seedThread(kernel, process))
    let victimRecord = try XCTUnwrap(registration(kernel, victim.thread))

    kernel.state.lock.withLock {
      let state = kernel.state
      let result = state.completeThreadExit(victim.thread, code: 0) { _, _ in
        state.failHostedProcess(process, reason: "thread termination failed") {
          .failure(.unsupported)
        }
        return false
      }
      XCTAssertFalse(result)
      XCTAssertTrue(state.stopped)
      XCTAssertFalse(victimRecord.terminated)
      XCTAssertNotNil(state.processes[process])
      XCTAssertNotNil(state.schedulerHeart.serviceTime(victim.thread, now: state.now().monotonic))
    }
  }
}
