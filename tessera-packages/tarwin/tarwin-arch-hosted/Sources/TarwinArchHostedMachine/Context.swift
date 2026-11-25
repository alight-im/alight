/// A kernel thread's machine context. On hardware a context is saved
/// registers on a kernel stack; hosted it is a host thread parked on its
/// own stack. Switching hands the virtual CPU from the calling thread to
/// the target's thread and parks the caller, so exactly one context runs
/// on a CPU at a time, and a context may be resumed by a different CPU
/// than the one it last ran on.
public final class HostedMachineContext: @unchecked Sendable {
  enum State { case fresh, suspended, running, finished }

  let monitor = HostMonitor()
  var state: State
  /// Set by the context handing its CPU over; taken by this context's thread.
  var grantedCPU: HostedCPU?
  var grantedMachine: HostedMachine?
  private var cancelled = false
  private var thread: HostThreadHandle?
  /// The stack the context runs on; nil for a context adopted from a
  /// thread that already had one.
  public let stack: HostedKernelStack?
  /// The shadow stack beside it (section 8.3), selected while the context
  /// runs its entry and held by the context from creation until its entry
  /// returns.
  public let shadowStack: HostedShadowStack?

  /// Adopts the calling thread.
  init() {
    state = .running
    stack = nil
    shadowStack = nil
  }

  /// Creates a suspended context that runs `entry` on `stack` when first
  /// switched to. `entry` returns the context to run next; its own context
  /// is finished and can never be resumed. Nil when the host cannot create
  /// the thread or another context holds `shadowStack`.
  public init?(
    stack: HostedKernelStack, shadowStack: HostedShadowStack? = nil,
    entry: @escaping @Sendable () -> HostedMachineContext
  ) {
    if let shadowStack, !shadowStack.claim() { return nil }
    state = .fresh
    self.stack = stack
    self.shadowStack = shadowStack
    let gate = StartGate()
    self.gate = gate
    let buffer = stack.buffer
    thread = HostThreadHandle(stack: buffer) {
      // Until first resumed the thread holds only the gate, so dropping a
      // context that never ran ends its thread.
      gate.monitor.lock()
      while gate.context == nil, !gate.cancelled { gate.monitor.wait() }
      let context = gate.context
      gate.context = nil
      gate.monitor.unlock()
      guard let context else { return }
      context.takeGrant()
      // Claimed at creation; the thread's exit releases it.
      hostedThreadRecord().shadow = shadowStack
      let successor = entry()
      context.finish(into: successor)
    }
    guard thread != nil else {
      shadowStack?.release()
      return nil
    }
  }

  private final class StartGate: @unchecked Sendable {
    let monitor = HostMonitor()
    var context: HostedMachineContext?
    var cancelled = false
  }
  private var gate: StartGate?

  deinit {
    guard let gate, let thread, let stack else { return }
    gate.monitor.lock()
    gate.cancelled = true
    gate.monitor.broadcast()
    gate.monitor.unlock()
    // A context that never ran never took its shadow stack to its thread.
    if !started { shadowStack?.release() }
    guard !started || state == .finished else {
      // Dropped while suspended in the middle of its entry: the host thread
      // stays parked on the stack for good, so the stack must stay mapped.
      _ = Unmanaged.passUnretained(stack).retain()
      return
    }
    // The stack is unmapped only after the thread that runs on it ended.
    if thread.isCallingThread {
      // The last reference was dropped on the context's own thread.
      let reaper = HostThreadHandle(stack: nil) {
        thread.join()
        _ = stack
      }
      if reaper == nil { _ = Unmanaged.passUnretained(stack).retain() }
    } else {
      thread.join()
    }
  }

  /// True once the context's entry has returned.
  public var isFinished: Bool { monitor.withLock { state == .finished } }

  /// Waits for a finished context's host thread to end.
  public func join() { thread?.join() }

  /// Waits out the moment in which another CPU has given the context up
  /// but its thread has not parked yet. Returns at once for a context that
  /// is resumable or finished.
  func waitUntilResumable() {
    monitor.lock()
    while state == .running { monitor.wait() }
    monitor.unlock()
  }

  /// Marks a resumable context running. False when it is running or finished.
  func claim() -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    guard state == .fresh || state == .suspended else { return false }
    state = .running
    return true
  }

  /// Gives a claimed context its CPU and lets its thread go.
  func grant(_ cpu: HostedCPU, _ machine: HostedMachine) {
    monitor.lock()
    grantedCPU = cpu
    grantedMachine = machine
    monitor.broadcast()
    monitor.unlock()
    if let gate {
      gate.monitor.lock()
      if !gate.cancelled, thread != nil, !started {
        started = true
        gate.context = self
        gate.monitor.broadcast()
      }
      gate.monitor.unlock()
    }
  }
  private var started = false

  /// Parks the calling thread until this context is granted a CPU, then
  /// binds the thread to it.
  func takeGrant() {
    monitor.lock()
    while grantedCPU == nil { monitor.wait() }
    let cpu = grantedCPU
    let machine = grantedMachine
    grantedCPU = nil
    grantedMachine = nil
    monitor.unlock()
    let record = hostedThreadRecord()
    record.cpu = cpu
    record.machine = machine
    record.context = self
  }

  private func finish(into successor: HostedMachineContext) {
    let record = hostedThreadRecord()
    guard let cpu = record.cpu, let machine = record.machine else {
      fatalError("hosted context finished without a CPU")
    }
    guard successor !== self, successor.claim() else {
      fatalError("hosted context finished into a context that cannot be resumed")
    }
    monitor.lock()
    state = .finished
    monitor.broadcast()
    monitor.unlock()
    record.cpu = nil
    record.machine = nil
    record.context = nil
    record.shadow?.release()
    record.shadow = nil
    successor.grant(cpu, machine)
  }
}

extension HostedMachine {
  /// The context running on the calling CPU. A CPU thread that was not
  /// created as a context (the thread that brought the CPU online) is
  /// adopted as one, the CPU's boot context. Nil off the machine.
  public var currentContext: HostedMachineContext? {
    let record = hostedThreadRecord()
    guard record.machine === self, record.cpu != nil else { return nil }
    if let context = record.context { return context }
    let adopted = HostedMachineContext()
    record.context = adopted
    return adopted
  }

  /// Saves the calling context and resumes `target` on the calling CPU.
  /// Returns when some CPU switches back to the calling context, which may
  /// be a different CPU. The interrupt mask belongs to the CPU and is
  /// carried across unchanged, as a hardware switch leaves it. False,
  /// without switching, when the caller executes for no CPU of this
  /// machine, `target` is running, finished or the caller itself, or the
  /// caller is on its CPU's exception stack (section 8.3), which nothing
  /// may be parked on: such a switch is thread work (`requestThreadWork`).
  public func switchContext(to target: HostedMachineContext) -> Bool {
    let record = hostedThreadRecord()
    if let cpu = record.cpu, record.machine === self, cpu.exceptionStack.depth > 0 {
      // The exception stack is the CPU's, not the thread's: a context
      // parked on it would be overwritten by the CPU's next entry.
      cpu.exceptionStack.refusedSwitches &+= 1
      return false
    }
    guard let current = currentContext, let cpu = record.cpu, target !== current, target.claim()
    else { return false }
    // Suspended before the CPU is handed over: the target may switch
    // straight back, and must find this context resumable.
    current.monitor.lock()
    current.state = .suspended
    current.monitor.broadcast()
    current.monitor.unlock()
    record.cpu = nil
    record.machine = nil
    target.grant(cpu, self)
    current.takeGrant()
    return true
  }
}
