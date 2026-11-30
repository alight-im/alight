#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Foundation
import TarwinKernelCalls
import TarwinMMHosted
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinTaskCore
import TarwinTaskProtocol
import TarwinTaskTransport

struct HostedThreadResources {
  let region: UInt64
  let guardBytes: UInt64
  let mapAddress: UInt64
  let mapBytes: UInt64
  let kernelThreadID: UInt64
}

enum HostedThreadTerminationError: Error {
  case unknownThread(UInt64)
  case suspend(kern_return_t)
  case terminate(kern_return_t)
}

/// Live hosted task plus its kernel-tracked address space. The task host owns
/// XNU thread lifetimes; this object owns Tarwin layout, rollback and the
/// logical thread identities shared with the scheduler and trap registry.
final class HostedTaskInstance {
  enum ExitState {
    case running, terminationRequested, reaped
  }

  let task: SpawnedTask
  let mappings: HostedTaskCommandMappings
  let space: HostedAddressSpace
  var gateThreads: [UInt64: UInt64] = [:]
  var trapSites: [UInt64: UInt64] = [:]
  var threads: [UInt64: HostedThreadResources] = [:]
  var exitState: ExitState = .running
  var faultPending = false

  convenience init(task: SpawnedTask, onTransportFailure: @escaping (TaskTransportError) -> Void) throws {
    try self.init(
      task: task,
      mappings: HostedTaskCommandMappings(task: task, onTransportFailure: onTransportFailure))
  }

  /// Test harnesses can substitute the command exchange while preserving the
  /// same task/address-space ownership shape. Production uses the task seam above.
  init(task: SpawnedTask, mappings: HostedTaskCommandMappings) throws {
    self.task = task
    self.mappings = mappings
    space = try HostedAddressSpace(
      window: TaskWindow.base..<TaskGatePage.address, task: mappings)
  }

  private func chooseReservation(_ size: UInt64) -> UInt64? {
    let page = hostedPageSize
    guard size != 0, size % page == 0, size <= space.window.count64 else { return nil }
    let occupied = space.occupiedRanges
    var cursor = space.window.upperBound - size
    while cursor >= space.window.lowerBound {
      let range = cursor..<(cursor + size)
      guard let conflict = occupied.first(where: { $0.overlaps(range) }) else { return cursor }
      guard conflict.lowerBound >= space.window.lowerBound + size else { return nil }
      cursor = (conflict.lowerBound - size) & ~(page - 1)
    }
    return nil
  }

  func command(_ command: TaskCommand) -> kern_return_t {
    switch task.command(command, timeout: 2_000) {
    case .success(let reply): return reply.status
    case .failure(let error):
      if case .mach(let status) = error { return status }
      return KERN_FAILURE
    }
  }

  /// Install the guarded stack/TCB, create the host thread suspended, enroll
  /// its machine identity for trap decoding, then resume it. Every partial
  /// installation is rolled back in reverse order before the error escapes.
  func spawnThread(
    threadID: UInt64, entry: UInt64, argument: UInt64,
    stackSize: UInt64, guardSize: UInt64,
    schedulingPolicy: (kind: UInt32, periodNanos: UInt64, computationNanos: UInt64),
    enroll: ([UInt64: UInt64], [UInt64: UInt64]) -> Void,
    beforeResume: () -> ThreadSpawnOutcome?
  ) -> ThreadSpawnOutcome {
    guard let layout = ThreadSpawnLayout(isa: .aarch64, stackSize: stackSize, guardSize: guardSize),
      let reserved = layout.reservedBytes, let mapped = layout.mappedBytes,
      let region = chooseReservation(reserved),
      let contract = layout.contract(regionBase: region, entry: entry, argument: argument)
    else { return .invalidArgument }
    do {
      let memory = try HostedMemoryEntry.anonymous(size: mapped)
      let map = try HostedMapCommand(
        address: region + layout.userGuardBytes, size: mapped, entry: memory,
        protection: [.read, .write], copy: true)
      try space.reserveGuard(address: region, size: layout.userGuardBytes)
      do {
        try space.map(map, charged: true)
      } catch {
        try? space.unmap(address: region, size: layout.userGuardBytes)
        return .outOfMemory
      }
      func rollbackMapping() {
        try? space.unmap(address: map.address, size: map.size)
        try? space.unmap(address: region, size: layout.userGuardBytes)
      }
      let created = command(.createThread(
        id: threadID, entry: contract.entry, argument: contract.argument,
        stack: contract.stackPointer, tls: contract.tcb))
      guard created == KERN_SUCCESS else {
        rollbackMapping()
        return created == KERN_RESOURCE_SHORTAGE ? .quotaExceeded : .outOfMemory
      }
      var kernelThreadID: UInt64?
      switch task.threadIdentity(id: threadID, timeout: 2_000) {
      case .success(let identity):
        kernelThreadID = identity
        gateThreads[identity] = threadID
        enroll(trapSites, gateThreads)
      case .failure:
        break
      }
      guard let machineThread = kernelThreadID else {
        _ = command(.terminateThread(id: threadID))
        rollbackMapping()
        return .outOfMemory
      }
      threads[threadID] = HostedThreadResources(
        region: region, guardBytes: layout.userGuardBytes,
        mapAddress: map.address, mapBytes: map.size, kernelThreadID: machineThread)
      func rollbackCreated() {
        _ = command(.terminateThread(id: threadID))
        threads.removeValue(forKey: threadID)
        gateThreads.removeValue(forKey: machineThread)
        enroll(trapSites, gateThreads)
        rollbackMapping()
      }
      guard command(.setThreadPolicy(
        id: threadID, policy: schedulingPolicy.kind,
        periodNanos: schedulingPolicy.periodNanos,
        computationNanos: schedulingPolicy.computationNanos,
        constraintNanos: schedulingPolicy.periodNanos)) == KERN_SUCCESS
      else {
        rollbackCreated()
        return .outOfMemory
      }
      if let failure = beforeResume() {
        rollbackCreated()
        return failure
      }
      guard command(.resumeThread(id: threadID)) == KERN_SUCCESS else {
        rollbackCreated()
        return .outOfMemory
      }
      return .spawned(threadID)
    } catch {
      return .outOfMemory
    }
  }

  /// Stop a live thread and release the exact guarded reservation installed
  /// for it. Termination precedes unmapping; the gate registry is updated only
  /// after the task host has acknowledged destruction of the machine thread.
  func terminateThread(
    threadID: UInt64, enroll: ([UInt64: UInt64], [UInt64: UInt64]) -> Void
  ) -> Result<Void, any Error> {
    guard let resources = threads[threadID] else {
      return .failure(HostedThreadTerminationError.unknownThread(threadID))
    }
    _ = command(.suspendThread(id: threadID))
    return finishThreadTermination(threadID: threadID, resources: resources, enroll: enroll)
  }

  /// Suspend first so the final machine CPU sample cannot change during teardown.
  func terminateThreadAndMeasure(
    threadID: UInt64, enroll: ([UInt64: UInt64], [UInt64: UInt64]) -> Void,
    recordCpuTime: (UInt64) -> Void
  ) -> Result<Void, any Error> {
    guard let resources = threads[threadID] else {
      return .failure(HostedThreadTerminationError.unknownThread(threadID))
    }
    let status = command(.suspendThread(id: threadID))
    guard status == KERN_SUCCESS else {
      return .failure(HostedThreadTerminationError.suspend(status))
    }
    switch task.threadCpuTime(kernelThreadID: resources.kernelThreadID) {
    case .failure(let error): return .failure(error)
    case .success(let cpuTime):
      recordCpuTime(cpuTime)
      return finishThreadTermination(threadID: threadID, resources: resources, enroll: enroll)
    }
  }

  private func finishThreadTermination(
    threadID: UInt64, resources: HostedThreadResources,
    enroll: ([UInt64: UInt64], [UInt64: UInt64]) -> Void
  ) -> Result<Void, any Error> {
    let status = command(.terminateThread(id: threadID))
    guard status == KERN_SUCCESS else {
      return .failure(HostedThreadTerminationError.terminate(status))
    }
    threads.removeValue(forKey: threadID)
    gateThreads.removeValue(forKey: resources.kernelThreadID)
    enroll(trapSites, gateThreads)
    return Result {
      try space.unmap(address: resources.mapAddress, size: resources.mapBytes)
      try space.unmap(address: resources.region, size: resources.guardBytes)
    }
  }
}

private extension Range where Bound == UInt64 {
  var count64: UInt64 { upperBound - lowerBound }
}

extension CallContext: ThreadSpawnContext {
  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome {
    guard let hosted = process.hosted else { return .invalidArgument }
    guard qos <= 5 else { return .invalidArgument }
    if qos == 5, !process.hasRealtimeSchedulingGrant { return .notEntitled }
    // A Realtime QoS thread has no budget in ThreadOptions. Do not report it
    // as realtime while running it as interactive without an admitted policy.
    if qos == 5 { return .unsupported }
    guard let header = newHeader(kind: TarwinKind.thread, rights: TarwinRights.defaultCreated)
    else { return .outOfMemory }
    header.pointee.setDiagnosticName(name)
    let koid = header.pointee.koid
    var installedHandle: UInt64?
    if !detached {
      switch process.withHandlesWriter({ table in
        table.install(UnsafePointer(header), rights: TarwinRights.defaultCreated)
      }) {
      case .installed(let handle): installedHandle = handle
      case .invalidHandle, .accessDenied:
        dropCreator(header)
        return .invalidArgument
      case .limit:
        dropCreator(header)
        return .quotaExceeded
      }
    }
    func unwindObject() {
      if let handle = installedHandle {
        _ = process.withHandlesWriter { table in table.close(handle) { state.retired.append($0) } }
      }
      dropCreator(header)
    }

    // The logical thread identity IS the thread object's koid: ProcessExecution
    // joins, stops and looks threads up by header koid, Thread.id returns it,
    // and the scheduler, machine enrollment and registration table all key on
    // the same value. A separate counter would silently disconnect every one
    // of those paths from the object lane.
    let threadID = koid
    let taskPolicy: (kind: UInt32, periodNanos: UInt64, computationNanos: UInt64)
    switch hostedThreadSchedulingPolicy(qos, threadID: threadID) {
    case .interactive: taskPolicy = (0, 0, 0)
    case .realtime(let period, let computation): taskPolicy = (1, period, computation)
    case .default: taskPolicy = (2, 0, 0)
    case .background: taskPolicy = (3, 0, 0)
    case .userInitiated: taskPolicy = (4, 0, 0)
    case .utility: taskPolicy = (5, 0, 0)
    }
    guard let layout = ThreadSpawnLayout(isa: .aarch64, stackSize: stackSize, guardSize: guardSize),
      let mappedBytes = layout.mappedBytes
    else {
      unwindObject()
      return .invalidArgument
    }
    guard let executionValue = ThreadExecution(
      header: UnsafePointer(header), process: process.execution.pointee.member,
      job: process.execution.pointee.job)
    else {
      unwindObject()
      return .invalidArgument
    }
    let threadExecution = state.arena.store(consume executionValue)
    switch process.execution.pointee.join(
      threadExecution, qos: UInt8(qos), realtimeEntitled: process.hasRealtimeSchedulingGrant,
      tree: state.jobTree.pointee)
    {
    case .added: break
    case .invalid:
      unwindObject()
      return .invalidArgument
    case .denied:
      unwindObject()
      return .notEntitled
    case .quota, .noSpace:
      unwindObject()
      return .quotaExceeded
    }
    var lifecycleJoined = true
    var schedulerReady = false
    func unwindExecutionObject() {
      if schedulerReady { _ = state.schedulerHeart.remove(threadID, now: state.now().monotonic) }
      if lifecycleJoined {
        _ = process.execution.pointee.cancelJoin(threadID) { state.retired.append($0) }
        lifecycleJoined = false
      }
      state.synchronizeFootprint(process)
      unwindObject()
    }
    schedulerReady = state.schedulerHeart.create(id: threadID, qos: hostedBaseSchedulingClass(qos))
    guard schedulerReady,
      state.schedulerHeart.wake(threadID, now: state.now().monotonic) != nil
    else {
      unwindExecutionObject()
      return .quotaExceeded
    }
    let oldFootprint = state.exactFootprint(of: process)
    guard mappedBytes <= UInt64.max - oldFootprint,
      state.jobTree.pointee.resizeFootprint(
        process.execution.pointee.member, to: oldFootprint + mappedBytes)
    else {
      unwindExecutionObject()
      return .quotaExceeded
    }
    let outcome = hosted.spawnThread(
      threadID: threadID, entry: entry, argument: argument,
      stackSize: stackSize, guardSize: guardSize, schedulingPolicy: taskPolicy,
      enroll: { sites, threads in state.hooks?.enroll(id, sites, threads) },
      beforeResume: { nil })
    guard case .spawned = outcome else {
      unwindExecutionObject()
      return outcome
    }
    state.synchronizeFootprint(process)
    guard process.execution.pointee.start(threadID, tree: state.jobTree.pointee) else {
      let termination = hosted.terminateThread(threadID: threadID) { sites, threads in
        state.hooks?.enroll(id, sites, threads)
      }
      if case .failure(let error) = termination {
        state.host.console("unable to stop unstarted thread \(threadID): \(error)")
        state.stopped = true
        return .invalidArgument
      }
      unwindExecutionObject()
      return .invalidArgument
    }

    // ProcessExecution.join owns the kernel reference that keeps the thread
    // object alive until the machine thread has stopped. User handles only
    // borrow observer authority.
    let registration = HostedThreadRegistration(header: header, process: id)
    registration.qos = qos
    registration.processKoid = process.processHeader.pointee.koid
    state.threadObjects[threadID] = registration
    dropCreator(header)
    return .spawned(detached ? 0 : installedHandle ?? 0)
  }
}

extension CallContext: ThreadExitContext {
  func exitCurrentThread(code: Int64) {
    state.exitThread(threadID, code: code)
  }
}
