import TarwinMMHosted
import TarwinObject
import TarwinIPCChannels
import TarwinObjectCalls
import TarwinTaskTransport

extension KernelState {
  /// Ask a process to exit and stop every joined logical thread. Thread stop
  /// requests are collected while the lifecycle contract is mutated, then acted
  /// on without re-entering that contract.
  @discardableResult
  func requestProcessExit(_ process: TarwindProcessID, cause: TaskExit) -> Bool {
    guard let record = processes[process] else { return false }
    var stops: [UInt64] = []
    guard record.execution.pointee.requestExit(cause, tree: jobTree.pointee, stop: { stops.append($0) })
    else { return false }
    // A fault has already frozen the task. Its exception boundary owns the
    // host termination and will retire all threads after it completes.
    if record.hosted?.faultPending == true { return true }
    let code = record.execution.pointee.exit?.code ?? 0
    for thread in stops { exitThread(thread, code: code) }
    cleanupProcessIfReady(process)
    return true
  }


  /// Reconcile registered job objects at a serialized kernel boundary. A job
  /// registration holds one kernel reference, so ordinary object destruction
  /// cannot observe the last user handle by refcount alone. Queued IPC grants
  /// are still user reachability for this purpose; kernel references are not.
  /// Once no user handle remains, the close transition is one-way. Empty jobs
  /// are removed from the tree and their registration reference released.
  @discardableResult
  func reconcileJobLifetimes() -> Bool {
    var changed = false
    var terminate: [ProcessKey] = []
    for header in headers where header.pointee.kind == TarwinKind.job {
      guard let key = jobTree.pointee.key(ofKoid: header.pointee.koid), key != jobTree.pointee.root
      else { continue }
      let inHandleTable = processes.values.contains {
        $0.handleReader.containsObject(UnsafePointer(header))
      }
      var scannedPairs: [UnsafeMutablePointer<ChannelPair>] = []
      for pair in channelObjects.values where !scannedPairs.contains(pair) { scannedPairs.append(pair) }
      let inIPC = scannedPairs.contains { $0.pointee.containsObject(UnsafePointer(header)) }
      guard !inHandleTable && !inIPC else { continue }
      if jobTree.pointee.lastHandleClosed(key) {
        jobTree.pointee.visitMembers(of: key) { terminate.append($0) }
      }
      if jobTree.pointee.remove(key) {
        changed = true
        if header.pointee.release() == .destroy { retired.append(UnsafePointer(header)) }
      }
    }
    for member in terminate { stopProcessMember(member) }
    return changed
  }

  func stopProcessMember(_ member: ProcessKey) {
    guard let process = processObjects[member.id] else { return }
    _ = requestProcessExit(process, cause: TaskExit(.jobKilled, code: 0))
  }

  /// The lifecycle table is the sole handle namespace and the spec authority
  /// for thread count and process phase. When it reaches cleanup, publish
  /// TERMINATED once, detach job accounting and drop the kernel's
  /// process-object reference. User handles keep the object alive beyond this.
  func cleanupProcessIfReady(_ process: TarwindProcessID, terminateHosted: Bool = true) {
    guard let record = processes[process], record.execution.pointee.exit != nil,
      record.execution.pointee.threadCount == 0
    else { return }
    if let hosted = record.hosted {
      switch hosted.exitState {
      case .reaped:
        break
      case .terminationRequested:
        return
      case .running:
        guard terminateHosted else { return }
        hosted.exitState = .terminationRequested
        switch hosted.task.command(.terminate, timeout: 2_000) {
        case .success(let reply) where reply.status == 0:
          return
        case .success(let reply):
          failHostedProcess(process, reason: "host termination rejected: \(reply.status)") {
            hosted.task.requestTermination()
          }
        case .failure(let error):
          failHostedProcess(process, reason: "host termination transport failed: \(error)") {
            hosted.task.requestTermination()
          }
        }
        return
      }
    }
    guard record.execution.pointee.beginCleanup(
      invalidate: { invalidate($0, process: process) },
      retire: { retired.append($0) })
    else { return }
    guard record.execution.pointee.finishCleanup(
      tree: jobTree.pointee, notify: { notify($0) })
    else {
      host.console("unable to finish cleanup for process \(process.value)")
      stopped = true
      return
    }
    retireMemoryMappings(of: record)
    record.network.policy.removeApp(record.networkAppID)
    record.networkDecisions.removeAll()
    for socket in Array(sockets.values) where socket.process == process { closeSocket(socket) }
    exceptionPorts.removeValue(forKey: process)
    processObjects.removeValue(forKey: record.processHeader.pointee.koid)
    processes.removeValue(forKey: process)
    if record.processHeader.pointee.release() == .destroy {
      retired.append(UnsafePointer(record.processHeader))
    }
    // Losing this member can make a previously shared backing family private
    // to a survivor. Recharge survivors only after this process's handles,
    // mappings and job membership have all been removed.
    synchronizeAllFootprints()
  }

  /// A lost policy reply may follow a successful host mutation. Stop the
  /// whole task before retiring its logical threads, so no unaccounted policy
  /// can continue executing.
  func failHostedPolicyTransport(
    _ process: TarwindProcessID, error: TaskTransportError,
    terminate: () -> Result<Void, TaskTransportError>
  ) {
    failHostedProcess(process, reason: "scheduling transport failed: \(error)", terminate: terminate)
  }

  func failHostedProcess(
    _ process: TarwindProcessID, reason: String,
    terminate: () -> Result<Void, TaskTransportError>
  ) {
    guard let record = processes[process] else { return }
    host.console("process \(process.value) \(reason)")
    if let hosted = record.hosted, hosted.exitState != .reaped {
      captureHostedFinalCpu(process, hosted: hosted)
    }
    switch terminate() {
    case .failure(let terminationError):
      host.console("unable to terminate process \(process.value): \(terminationError)")
      stopped = true
      return
    case .success:
      if let hosted = record.hosted, hosted.exitState != .reaped {
        hosted.exitState = .terminationRequested
      }
      break
    }
    _ = record.execution.pointee.requestExit(
      TaskExit(.crashed, code: 0), tree: jobTree.pointee, stop: { _ in })
    guard cancelProcessWaits(process) else { return }
    let exitCode = record.execution.pointee.exit?.code ?? 0
    let threads = threadObjects.filter { $0.value.process == process }.map { ($0.key, $0.value) }
    for (thread, registration) in threads where !registration.terminated {
      if record.hosted == nil, let service = schedulerHeart.serviceTime(thread, now: now().monotonic) {
        registration.finalCpuTime = service
      }
      guard schedulerHeart.remove(thread, now: now().monotonic) != nil else {
        host.console("unable to retire scheduling context \(thread) for process \(process.value)")
        stopped = true
        return
      }
      guard record.execution.pointee.stopped(
        thread, code: exitCode, tree: jobTree.pointee,
        notify: { notify($0) }, retire: { retired.append($0) })
      else {
        host.console("unable to retire lifecycle thread \(thread) for process \(process.value)")
        stopped = true
        return
      }
      registration.terminated = true
      registration.exitCode = exitCode
    }
    synchronizeFootprint(record)
    cleanupProcessIfReady(process, terminateHosted: false)
  }

  func captureHostedFinalCpu(_ process: TarwindProcessID, hosted: HostedTaskInstance) {
    captureFinalCpuTime(process, suspend: { hosted.task.suspendForTermination() }) { thread in
      guard let resources = hosted.threads[thread] else { return .failure(.invalidMessage) }
      return hosted.task.threadCpuTime(kernelThreadID: resources.kernelThreadID)
    }
  }

  @discardableResult
  func cancelProcessWaits(_ process: TarwindProcessID) -> Bool {
    let waits = pending.values.filter { $0.process == process }
    for wait in waits {
      guard queue(for: wait).pointee.finish(
        wait.ticket, reason: .cancelled, change: { changed($0) })
      else {
        host.console("unable to cancel wait for process \(process.value)")
        stopped = true
        return false
      }
    }
    return true
  }

  /// A successful task suspension freezes every guest thread before sampling;
  /// failed samples remain unavailable rather than becoming wall-clock time.
  func captureFinalCpuTime(
    _ process: TarwindProcessID,
    suspend: () -> Result<Void, TaskTransportError>,
    sample: (UInt64) -> Result<UInt64, TaskTransportError>
  ) {
    switch suspend() {
    case .failure(let error):
      host.console("unable to suspend process \(process.value) for CPU accounting: \(error)")
      return
    case .success:
      break
    }
    for (thread, registration) in threadObjects
    where registration.process == process && !registration.terminated {
      switch sample(thread) {
      case .success(let cpuTime): registration.finalCpuTime = cpuTime
      case .failure(let error):
        host.console("unable to sample final CPU time for thread \(thread): \(error)")
      }
    }
  }

  /// Keep job memory accounting synchronized with the hosted address-space's
  /// exact charged footprint. Increases are quota-checked; decreases always
  /// succeed for a live member. When the exact footprint has already crossed
  /// the process's effective policy limit, §13.10.4 requires footprint jetsam
  /// rather than merely dropping the accounting update. A failure below that
  /// limit means parent-job accounting can no longer represent memory that
  /// exists; that is a kernel-consistency failure, not a successful resize.
  /// Memory-object backing is charged by live owner family in
  /// MemoryFootprint.swift; object length is never backing.
  func synchronizeFootprint(
    _ record: KernelProcess, memoryObjects: [TarwindProcessID: UInt64]? = nil,
    ipcBuffers: [TarwindProcessID: UInt64]? = nil,
    fixedMetadata: [TarwindProcessID: UInt64]? = nil
  ) {
    let exactFootprint = exactFootprint(
      of: record, memoryObjects: memoryObjects, ipcBuffers: ipcBuffers,
      fixedMetadata: fixedMetadata)
    guard !jobTree.pointee.resizeFootprint(
      record.execution.pointee.member, to: exactFootprint)
    else { return }
    let koid = record.processHeader.pointee.koid
    guard let process = processObjects[koid],
      let policy = jobTree.pointee.policy(record.execution.pointee.job)
    else {
      host.console("unable to resolve footprint policy for process object \(koid)")
      stopped = true
      return
    }
    let pressureProcess = HostedPressureProcess(
      id: koid, band: policy.jetsamBand, footprint: exactFootprint, limit: policy.footprint)
    guard HostedJetsam.enforceLimit(of: pressureProcess, terminate: { event in
      terminateForJetsam(event, processID: process, band: policy.jetsamBand)
    }) != .noAction else {
      host.console("unable to charge footprint \(exactFootprint) for process object \(koid)")
      stopped = true
      return
    }
  }
}

extension HostedTaskInstance {
  func setThreadsSuspended(_ suspended: Bool) -> Bool {
    var ok = true
    for thread in threads.keys {
      let status = command(suspended ? .suspendThread(id: thread) : .resumeThread(id: thread))
      ok = ok && status == 0
    }
    return ok
  }

}

extension CallContext: ExitingProcessContext {
  func withExitingCaller(
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> Bool
  ) -> Bool? {
    var stops: [UInt64] = []
    let accepted = body(&process.execution.pointee, state.jobTree.pointee) { stops.append($0) }
    if accepted {
      let code = process.execution.pointee.exit?.code ?? 0
      for thread in stops { state.exitThread(thread, code: code) }
      state.cleanupProcessIfReady(id)
    }
    return accepted
  }
}

extension CallContext: ProcessControlContext {
  func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> {
    switch process.handleReader.pinWithinEpoch(named, kind: TarwinKind.process, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let koid = grant.header.pointee.koid
      grant.drop { state.retired.append($0) }
      guard let targetID = state.processObjects[koid], let target = state.processes[targetID]
      else { return .invalidHandle }
      let before = target.execution.pointee.phase
      var stops: [UInt64] = []
      let value = body(&target.execution.pointee, state.jobTree.pointee) { stops.append($0) }
      let after = target.execution.pointee.phase
      if before != .suspended, after == .suspended, let hosted = target.hosted {
        _ = hosted.setThreadsSuspended(true)
      } else if before == .suspended, after != .suspended, let hosted = target.hosted {
        _ = hosted.setThreadsSuspended(false)
      }
      if !stops.isEmpty {
        let code = target.execution.pointee.exit?.code ?? 0
        for thread in stops { state.exitThread(thread, code: code) }
        state.cleanupProcessIfReady(targetID)
      }
      return .value(value)
    }
  }
}

extension CallContext: JobControlContext {
  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> {
    switch process.handleReader.pinWithinEpoch(named, kind: TarwinKind.job, need: need) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let koid = grant.header.pointee.koid
      grant.drop { state.retired.append($0) }
      guard let key = state.jobTree.pointee.key(ofKoid: koid) else { return .invalidHandle }
      var members: [ProcessKey] = []
      let value = process.withHandlesWriter { table in
        body(key, &state.jobTree.pointee, &table) { members.append($0) }
      }
      // A kick says only that the member's standing changed (its job was
      // killed, frozen, thawed or given a narrower policy): it ends here
      // only when the job tree says it is to terminate.
      for member in members where state.jobTree.pointee.returnGate(member) == .terminate {
        state.stopProcessMember(member)
      }
      return .value(value)
    }
  }

  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard state.headers.count < 1024,
      let header = ObjectHeader(
        source: state.source, ownerJob: ownerJob, kind: TarwinKind.job,
        maximumRights: TarwinRights.defaultCreated)
    else { return nil }
    let stored = state.arena.store(consume header)
    state.headers.append(stored)
    return UnsafePointer(stored)
  }

  func unmint(_ header: UnsafePointer<ObjectHeader>) {
    if let index = state.headers.firstIndex(where: { $0.pointee.koid == header.pointee.koid }) {
      state.headers.remove(at: index)
    }
    if header.pointee.release() == .destroy { state.retired.append(header) }
  }
}
