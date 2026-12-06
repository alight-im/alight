import Darwin
import Dispatch
import Foundation
import Synchronization
import TarwinABI
import TarwinArchHosted
import TarwinGateTransport
import TarwinHostedGate
import TarwinTaskTransport
import TarwindKernel

public enum HostedSystemCallGateError: Error, Equatable {
  case closed
  case invalidEndpoint
  case invalidProcess
  case duplicateProcess
  case duplicateGatePort
  case duplicateTask
  case mach(kern_return_t)
}

private struct ProcessGateRegistration {
  let process: TarwindProcessID
  /// Single-use registration generation. Exit and post-start validation edges
  /// carry it so a stale edge cannot remove a later registration that reused
  /// the same process or PID after the first one was withdrawn.
  let token: UInt64
  let dispatch: KernelGateDispatch
  let gatePort: mach_port_t
  let pid: pid_t
  let exitWatch: ProcessExitWatch
}

/// A process-exit edge owned by one registration. This is the transport's
/// lifecycle input: once the task process is gone its audited PID and gate
/// endpoint must never authorize another caller, even if the kernel has not
/// finished tearing down its own process record yet.
private final class ProcessExitWatch: @unchecked Sendable {
  private let source: DispatchSourceProcess

  init(pid: pid_t, queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
    source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
    source.setEventHandler(handler: handler)
  }

  /// The watch starts only after its registration is visible. Starting it in
  /// the initializer would let an already-exited process remove nothing and
  /// then be registered stale.
  func start() { source.resume() }

  deinit { source.cancel() }
}

/// One nonblocking wake edge for the gate worker. The message is deliberately
/// not a gate request: receiving it makes the port-set read fail validation,
/// after which the worker re-evaluates closure, registration and completions.
private final class GateWakePort {
  let receive: mach_port_t
  let send: mach_port_t

  init() throws {
    var receive: mach_port_t = 0
    var result = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &receive)
    guard result == KERN_SUCCESS else { throw HostedSystemCallGateError.mach(result) }
    do {
      result = mach_port_insert_right(
        mach_task_self_, receive, receive, UInt32(MACH_MSG_TYPE_MAKE_SEND))
      guard result == KERN_SUCCESS else { throw HostedSystemCallGateError.mach(result) }
    } catch {
      _ = mach_port_mod_refs(mach_task_self_, receive, MACH_PORT_RIGHT_RECEIVE, -1)
      throw error
    }
    self.receive = receive
    send = receive
  }

  func wake() {
    var header = mach_msg_header_t()
    header.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND)
    header.msgh_size = UInt32(MemoryLayout<mach_msg_header_t>.size)
    header.msgh_remote_port = send
    header.msgh_local_port = 0
    header.msgh_voucher_port = 0
    header.msgh_id = 0
    _ = withUnsafeMutablePointer(to: &header) {
      mach_msg($0, MACH_SEND_MSG | MACH_SEND_TIMEOUT, $0.pointee.msgh_size, 0, 0, 0, 0)
    }
  }

  deinit {
    _ = mach_port_deallocate(mach_task_self_, send)
    _ = mach_port_mod_refs(mach_task_self_, receive, MACH_PORT_RIGHT_RECEIVE, -1)
  }
}

private final class GateServerCore: @unchecked Sendable {
  private struct State {
    var closed = false
    var registrations: [TarwindProcessID: ProcessGateRegistration] = [:]
    var processesByPort: [mach_port_t: TarwindProcessID] = [:]
    var processesByPID: [pid_t: TarwindProcessID] = [:]
    var waitingProcesses: Set<TarwindProcessID> = []
    var nextRegistrationToken: UInt64 = 0
  }

  private let ports: GatePortSet
  private let wakePort: GateWakePort
  private let exitQueue = DispatchQueue(label: "tarwin.hosted-gate.process-exit")
  private let state = Mutex(State())
  private let stopped = DispatchGroup()
  private let completionWake = DispatchSemaphore(value: 0)
  private let runningWorkers = Mutex(0)
  let workerCount: Int

  init(workerCount: Int = ProcessInfo.processInfo.activeProcessorCount) throws {
    // The hosted gate is the machine boundary for every task. One worker is
    // correct for a uniprocessor host, but on a multiprocessor it would make
    // independent immediate calls queue behind each other even though no
    // blocked Tarwin thread retains a worker. Bound only the pathological
    // zero answer; the hardware's core count is the scale the protocol asks
    // for and all dispatch state is already serialized exactly.
    self.workerCount = max(1, workerCount)
    ports = try GatePortSet()
    wakePort = try GateWakePort()
    let inserted = ports.insert(wakePort.receive)
    guard inserted == KERN_SUCCESS else { throw HostedSystemCallGateError.mach(inserted) }
  }

  func start() {
    for _ in 0..<workerCount {
      stopped.enter()
      // These are long-lived blocking Mach receivers, not units of GCD work.
      // Detached host threads make the pool size exact instead of depending
      // on the global executor's willingness to overcommit blocked workers.
      Thread.detachNewThread {
        self.runningWorkers.withLock { $0 += 1 }
        defer {
          self.runningWorkers.withLock { $0 -= 1 }
          self.stopped.leave()
        }
        self.runLoop()
      }
    }
    stopped.enter()
    Thread.detachNewThread {
      defer { self.stopped.leave() }
      self.completionPumpLoop()
    }
  }

  var runningWorkerCount: Int {
    runningWorkers.withLock { $0 }
  }

  private var closed: Bool {
    state.withLock { $0.closed }
  }

  private var hasWaitingCalls: Bool {
    state.withLock { !$0.waitingProcesses.isEmpty }
  }

  private func runLoop() {
    while !closed {
      if case .success(let call) = ports.receive() {
        dispatch(call)
      }
    }
  }

  private func completionPumpLoop() {
    while !closed {
      if hasWaitingCalls {
        pumpReady()
        // While a continuation is outstanding the poll is the only hosted-kernel
        // completion edge currently available; one millisecond keeps timer and
        // object waits at the kernel tick's scale. This duty belongs to one
        // thread rather than every receiver, so scaling the request pool does
        // multiply neither host wakeups nor competing `completeReady` passes.
        _ = completionWake.wait(timeout: .now() + .milliseconds(1))
      } else {
        // An idle service sleeps rather than polling. A transition to waiting
        // and shutdown both signal this semaphore; the loop re-checks state
        // after either edge, so a spurious wakeup costs no correctness.
        _ = completionWake.wait(timeout: .distantFuture)
      }
    }
  }

  private func dispatch(_ call: ReceivedGateCall) {
    guard let registration = registration(forPort: call.gatePort) else {
      call.reply.cancel()
      return
    }
    let disposition = registration.dispatch.dispatch(call)
    if disposition == .blocked {
      let becameWaiting = state.withLock { state -> Bool in
        guard let current = state.registrations[registration.process],
          current.dispatch === registration.dispatch else { return false }
        let wasIdle = state.waitingProcesses.isEmpty
        state.waitingProcesses.insert(registration.process)
        return wasIdle
      }
      if becameWaiting { completionWake.signal() }
    } else if disposition == .replied, hasWaitingCalls {
      // A reply may itself be the event, signal or channel completion that
      // releases a continuation owned by another call. Poll that completion
      // edge immediately rather than hiding it behind the fallback tick; the
      // one-millisecond pump remains only for timer-driven completions whose
      // hosted kernel has no event edge yet.
      pumpReady()
    }
  }

  private func pumpReady() {
    let registrations = state.withLock { state -> [ProcessGateRegistration] in
      var registrations: [ProcessGateRegistration] = []
      for process in state.waitingProcesses {
        if let registration = state.registrations[process] { registrations.append(registration) }
      }
      return registrations
    }
    for registration in registrations {
      _ = registration.dispatch.completeReady()
      guard registration.dispatch.waitingCount == 0 else { continue }
      state.withLock { state in
        guard let current = state.registrations[registration.process],
          current.dispatch === registration.dispatch else { return }
        state.waitingProcesses.remove(registration.process)
      }
    }
  }

  private func registration(forPort port: mach_port_t) -> ProcessGateRegistration? {
    state.withLock {
      guard let process = $0.processesByPort[port] else { return nil }
      return $0.registrations[process]
    }
  }

  func registration(for process: TarwindProcessID) -> ProcessGateRegistration? {
    state.withLock { $0.registrations[process] }
  }

  func waitingCount(for process: TarwindProcessID) -> Int {
    state.withLock { $0.registrations[process]?.dispatch.waitingCount ?? 0 }
  }

  func contains(process: TarwindProcessID) -> Bool {
    state.withLock { $0.registrations[process] != nil }
  }

  func register(
    process: TarwindProcessID, gateReceive: mach_port_t, pid: pid_t,
    dispatch: KernelGateDispatch, onExit: @escaping @Sendable () -> Void
  ) throws {
    guard gateReceive != 0, pid != 0,
      kill(pid, 0) == 0 || errno != ESRCH
    else { throw HostedSystemCallGateError.invalidEndpoint }
    let inserted = ports.insert(gateReceive)
    guard inserted == KERN_SUCCESS else { throw HostedSystemCallGateError.mach(inserted) }
    var failure: HostedSystemCallGateError?
    state.withLock { state in
      guard !state.closed else {
        failure = .closed
        return
      }
      guard state.registrations[process] == nil else {
        failure = .duplicateProcess
        return
      }
      guard state.processesByPort[gateReceive] == nil else {
        failure = .duplicateGatePort
        return
      }
      guard state.processesByPID[pid] == nil else {
        failure = .duplicateTask
        return
      }
      state.nextRegistrationToken &+= 1
      let token = state.nextRegistrationToken
      let registration = ProcessGateRegistration(
        process: process, token: token, dispatch: dispatch, gatePort: gateReceive, pid: pid,
        exitWatch: ProcessExitWatch(pid: pid, queue: exitQueue) { [self] in
          processExited(process: process, token: token, notify: onExit)
        })
      state.registrations[process] = registration
      state.processesByPort[gateReceive] = process
      state.processesByPID[pid] = process
    }
    if let failure {
      _ = ports.remove(gateReceive)
      throw failure
    }
    let token = state.withLock { state -> UInt64? in
      guard let registration = state.registrations[process] else { return nil }
      registration.exitWatch.start()
      return registration.token
    }
    if let token {
      // Starting a kqueue process watch is not itself proof about an exit
      // that happened in the registration window. Re-check liveness after
      // the watch is active, and carry the registration token so this stale
      // edge can never remove a replacement registration.
      exitQueue.async { [self] in
        guard kill(pid, 0) != 0, errno == ESRCH else { return }
        processExited(process: process, token: token, notify: onExit)
      }
    }
    wakePort.wake()
  }

  /// Remove exactly the registration generation an exit edge belongs to.
  /// The removal and token comparison are one serialized step; only the
  /// winning edge runs the caller's post-removal notification. A late exit
  /// edge of an older generation cannot withdraw a live replacement merely
  /// because the process identity or PID was reused.
  private func processExited(
    process: TarwindProcessID, token: UInt64, notify: @Sendable () -> Void
  ) {
    let removed = state.withLock { state -> ProcessGateRegistration? in
      guard let registration = state.registrations[process], registration.token == token
      else { return nil }
      state.registrations.removeValue(forKey: process)
      state.processesByPort.removeValue(forKey: registration.gatePort)
      state.processesByPID.removeValue(forKey: registration.pid)
      state.waitingProcesses.remove(process)
      return registration
    }
    guard let removed else { return }
    _ = ports.remove(removed.gatePort)
    removed.dispatch.close()
    wakePort.wake()
    notify()
  }

  @discardableResult
  func remove(process: TarwindProcessID) -> Bool {
    let removed = state.withLock { state -> ProcessGateRegistration? in
      guard let registration = state.registrations.removeValue(forKey: process) else { return nil }
      state.processesByPort.removeValue(forKey: registration.gatePort)
      state.processesByPID.removeValue(forKey: registration.pid)
      state.waitingProcesses.remove(process)
      return registration
    }
    guard let removed else { return false }
    _ = ports.remove(removed.gatePort)
    removed.dispatch.close()
    wakePort.wake()
    return true
  }

  /// Closes every dispatcher and stops the worker pool. The answer is the
  /// process registrations this close owned, so the caller can remove their
  /// verified trap enrollments exactly once.
  @discardableResult
  func close() -> [TarwindProcessID] {
    let (processes, registrations) = state.withLock { state -> ([TarwindProcessID], [ProcessGateRegistration]) in
      guard !state.closed else { return ([], []) }
      state.closed = true
      let registrations = Array(state.registrations.values)
      let processes = Array(state.registrations.keys)
      state.registrations.removeAll()
      state.processesByPort.removeAll()
      state.processesByPID.removeAll()
      state.waitingProcesses.removeAll()
      return (processes, registrations)
    }
    for registration in registrations {
      _ = ports.remove(registration.gatePort)
      registration.dispatch.close()
    }
    // Every worker may be asleep in the port set. One wake message is one
    // edge, so shutdown publishes exactly as many as the pool can consume;
    // workers that never entered the receive exit on their next loop test.
    for _ in 0..<workerCount { wakePort.wake() }
    completionWake.signal()
    _ = stopped.wait(timeout: .now() + .seconds(2))
    return processes
  }
}

/// The complete hosted system-call gate composition for one Tarwind kernel:
/// verified image rewriting and trap enrollment, trap authorization at the
/// host exception boundary, exact single-use authorization of the following
/// Mach gate request, kernel dispatch, and nonblocking continuation replies.
///
/// The kernel itself remains transport-independent. This object is the macOS
/// hosted composition that joins those pieces without parking a host worker
/// for a blocked Tarwin thread.
public final class HostedSystemCallGate: @unchecked Sendable {
  public let kernel: Tarwind
  public let launchHooks: HostedKernelLaunchHooks
  private let server: GateServerCore

  public var hooks: TarwindLaunchHooks { launchHooks.hooks }

  /// The number of host workers receiving from the shared gate port set.
  /// This is scale evidence for the composition, not authority: every
  /// request is still admitted only through its per-process dispatcher.
  public var workerCount: Int { server.workerCount }

  /// The workers that have entered their receive loops. A healthy service
  /// reaches `workerCount` shortly after boot and falls back to zero during
  /// shutdown; callers use this as liveness evidence, never as authority.
  public var runningWorkerCount: Int { server.runningWorkerCount }

  public init(kernel: Tarwind, launchHooks: HostedKernelLaunchHooks) throws {
    self.kernel = kernel
    self.launchHooks = launchHooks
    server = try GateServerCore()
    server.start()
  }

  /// Boots a kernel with this gate's launch hooks already installed. This is
  /// the composition entry point new hosted systems use; the two-phase
  /// initializer remains for tests and launchers that must create the kernel
  /// themselves.
  public static func boot(
    _ config: TarwindConfig, host: any TarwindHost,
    devices: HostDeviceRegistry = HostDeviceRegistry()
  ) throws -> HostedSystemCallGate {
    let launchHooks = HostedKernelLaunchHooks()
    let kernel = try Tarwind.boot(config, host: host, devices: devices, hooks: launchHooks.hooks)
    return try HostedSystemCallGate(kernel: kernel, launchHooks: launchHooks)
  }

  deinit {
    close()
  }

  /// The pager half supplied to `makeExceptionSendRight` or
  /// `installExceptionPort`. It returns nil for every fault that is not a
  /// verified gate trap, preserving the kernel's ordinary fault path.
  public func pager()
    -> @Sendable (TarwindProcessID, HostException) throws -> HostExceptionDisposition?
  {
    { [weak self] process, exception in
      guard let self else { return nil }
      return self.authorizeTrap(process: process, exception: exception)
    }
  }

  /// Authorize one verified trap for exactly one following gate request and
  /// resume the veneer after its breakpoint. Registration in the gate server
  /// is required, so an enrolled image of a process without its task endpoint
  /// can never mint authority.
  public func authorizeTrap(
    process: TarwindProcessID, exception: HostException
  ) -> HostExceptionDisposition? {
    guard exception.kind == .breakpoint,
      let registration = server.registration(for: process),
      let authorization = launchHooks.hooks.authorizeTrap(process, exception)
    else { return nil }
    var arguments = CallRegisters()
    for index in 0..<8 { arguments[index] = authorization.arguments[index] }
    let request = GateRequest(
      threadID: authorization.threadID, number: authorization.number, arguments: arguments)
    guard registration.dispatch.authorizeTrap(request) else { return nil }
    var resumed = exception.state
    resumed.pc = authorization.resumePC
    return .resume(resumed)
  }

  /// Register the gate endpoint of an already spawned task. The receive right
  /// remains owned by `SpawnedTask`; the port-set membership is withdrawn when
  /// the process or gate is removed.
  public func register(process: TarwindProcessID, gateReceive: mach_port_t, pid: pid_t) throws {
    guard kernel.containsProcess(process) else { throw HostedSystemCallGateError.invalidProcess }
    let dispatch = KernelGateDispatch(
      gate: kernel.gate, process: process, port: gateReceive, pid: pid)
    try server.register(
      process: process, gateReceive: gateReceive, pid: pid, dispatch: dispatch,
      onExit: { [weak self] in self?.processDidExit(process) })
  }

  /// Attach a spawned task to the kernel and its system-call gate as one
  /// operation. Registration is prepared before kernel ownership transfers,
  /// so a failure cannot leave a live task that is attached but ungated.
  public func attach(process: TarwindProcessID, task: SpawnedTask) throws {
    try register(process: process, gateReceive: task.gateReceive, pid: task.pid)
    do {
      try kernel.attachHostedTask(process: process, task: task)
    } catch {
      _ = server.remove(process: process)
      throw error
    }
  }

  /// Make the process exception port, spawn the cooperating task host beneath
  /// it, and attach both kernel lifetime and gate dispatch. If either side
  /// fails before kernel ownership transfers the spawned task is terminated
  /// and reaped through its task capability.
  public func spawn(process: TarwindProcessID, executable: String) throws -> SpawnedTask {
    let exceptionSend = try kernel.makeExceptionSendRight(process: process, pager: pager())
    let task = try withExtendedLifetime(exceptionSend) {
      try TaskSpawner.spawn(executable: executable, exceptionPort: $0.rawName)
    }
    do {
      try attach(process: process, task: task)
    } catch {
      _ = task.terminateUnresponsive()
      throw error
    }
    return task
  }

  /// The post-removal half of an exit edge won inside the gate server. Trap
  /// enrollment is withdrawn exactly once for the registration generation the
  /// exit edge owned; a stale edge can no longer remove a replacement first.
  private func processDidExit(_ process: TarwindProcessID) {
    launchHooks.removeProcess(process)
  }

  /// Withdraw one process's gate dispatch and trap enrollment. The kernel owns
  /// process lifetime; this is the transport half, called when that lifetime
  /// ends or when the composition itself is shut down.
  public func removeProcess(_ process: TarwindProcessID) {
    if server.remove(process: process) {
      launchHooks.removeProcess(process)
    }
  }

  /// Diagnostic count of kernel continuations whose gate replies this
  /// process still owns. It is observational only; dispatch does not use it
  /// as authority.
  public func waitingCount(for process: TarwindProcessID) -> Int {
    server.waitingCount(for: process)
  }

  /// Whether the process's audited endpoint is still admitted to the gate.
  /// Process-exit edges remove this registration automatically; explicit
  /// removal remains available for launch failure and shutdown ordering.
  public func isRegistered(process: TarwindProcessID) -> Bool {
    server.contains(process: process)
  }

  public func close() {
    for process in server.close() {
      launchHooks.removeProcess(process)
    }
  }
}
