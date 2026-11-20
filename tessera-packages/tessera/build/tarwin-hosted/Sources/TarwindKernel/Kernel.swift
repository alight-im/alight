import Foundation
import TarwinABI
import TarwinArchHosted
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSched
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTaskTransport
import TarwinTime
import TRFSHosted
import TarwinNet
import TarwinNetHosted
import TarwinMM
import TarwinMMHosted

final class KernelState: @unchecked Sendable {
  let lock = NSLock()
  let arena = Arena()
  let config: TarwindConfig
  let host: any TarwindHost
  let devices: HostDeviceRegistry
  let clock = HostClock()
  let events: HostEventQueue
  let source = KoidSource()
  private let addressWaitStorage = WaitStorage()
  private let objectWaitStorage = WaitStorage()
  var waits: UnsafeMutablePointer<AddressQueue> { addressWaitStorage.queue }
  var objectWaits: UnsafeMutablePointer<AddressQueue> { objectWaitStorage.queue }
  func queue(for pending: PendingCall) -> UnsafeMutablePointer<AddressQueue> {
    pending.object == nil ? waits : objectWaits
  }
  let clocks: SystemClocks
  let page: UnsafeMutableRawBufferPointer
  let writer: UnsafeMutablePointer<TimePageWriter>
  let timers: UnsafeMutablePointer<OneShotTimers>
  /// Shared table of live timer objects (TarwinIPCObservers lane machinery).
  /// The clock of each object is a decision record keyed by koid; in the
  /// hosted harness Monotonic and Boottime never diverge because there is no
  /// suspend, so one fire clock serves both honestly.
  let timerTable: UnsafeMutablePointer<TarwinIPCObservers.TimerTable>
  var timerClocks: [UInt64: UInt64] = [:]
  /// Async object-signal waiters, one small FIFO per observed object, vended
  /// lazily by the lane registry (TarwinIPCObservers). Rearm events are
  /// deferred here because re-evaluation takes port locks and must not run
  /// inside the withQueue scope that produced the event.
  let signalRegistry: UnsafeMutablePointer<TarwinIPCObservers.SignalRegistry>
  var pendingRearms: [(UInt64, TarwinIPC.PortOperation)] = []
  var pendingObserverCancels: [(UInt64, UInt64, TarwinIPC.PortOperation)] = []
  var pendingSignalNotifications: [UInt64] = []
  /// (port koid, object koid, operation) — observers disarmed by a closing
  /// destination port, deferred out of the close's queue scope.
  var pendingPortDisarms: [(UInt64, UInt64, TarwinIPC.PortOperation)] = []
  var schedulerHeart: SchedulerHeart<HostedSchedulerMachine>
  let waitPropagation: WaitPropagation
  var memoryPressure: HostMemoryPressure?
  var pendingHostPressureLevel: HostPressureLevel?
  var hostPressureLevel: HostPressureLevel = .normal
  let jetsamLedger: UnsafeMutablePointer<JetsamEventLedger>
  /// Internal composition seam for the future lifecycle service. Tests may
  /// observe it; the per-process state remains the kernel-owned record.
  var pressureNoticeSink: ((UInt64, HostPressureLevel) -> Void)?
  /// Test-only termination observer. Production nil uses process termination.
  var pressureTerminationHandler: ((HostedJetsamEvent, TarwindProcessID) -> Void)?
  var worker: HostThread?
  var tick: HostEventToken?
  var exceptionService: HostExceptionPort?
  var exceptionPorts: [TarwindProcessID: HostExceptionPort] = [:]
  var hostedProcessWatches: [HostEventToken: HostedProcessWatch] = [:]
  var processes: [TarwindProcessID: KernelProcess] = [:]
  var processObjects: [UInt64: TarwindProcessID] = [:]
  let rootJobHeader: UnsafeMutablePointer<ObjectHeader>
  let jobTree: UnsafeMutablePointer<JobTree>
  var eventObjects: [UInt64: UnsafeMutablePointer<EventEndpoints>] = [:]
  var channelObjects: [UInt64: UnsafeMutablePointer<ChannelPair>] = [:]
  var portObjects: [UInt64: UnsafeMutablePointer<PortObject>] = [:]
  var threadObjects: [UInt64: HostedThreadRegistration] = [:]
  /// Owning process per minted memory kernel object, for retirement. The
  /// composition binding table holds the object identity; this holds the
  /// ownership the lane composition deliberately does not know.
  var memoryOwners: [UInt64: TarwindProcessID] = [:]
  let memoryComposition: MemoryComposition
  let networkWorker: NetWorker
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var pending: [TarwindContinuationID: PendingCall] = [:]
  var completions: [TarwindContinuationID: CallResult] = [:]
  var usedSlots: Set<Int> = []
  var retired: [UnsafePointer<ObjectHeader>] = []
  var stopped = false
  let hooks: TarwindLaunchHooks?
  var dataVolume: HostedTrfsDisk?
  var systemVolume: HostedTrfsDisk?
  var sharedFolders: [String: SharedFolder] = [:]
  var sockets: [UInt64: TarwindSocket] = [:]
  var socketEvents: [HostEventToken: (TarwindSocket, UInt32)] = [:]
  var nextProcess: UInt64 = 0
  var nextContinuation: UInt64 = 0
  let workerKey = DispatchKey(qos: SchedClass.normal, readySince: 0, virtualStart: 0,
    virtualDeadline: 0, classVirtualTime: 0, absoluteDeadline: 0, remainingBudget: 0, threadId: 1)

  init(config: TarwindConfig, host: any TarwindHost, devices: HostDeviceRegistry,
    hooks: TarwindLaunchHooks? = nil) throws {
    self.hooks = hooks
    self.config = config; self.host = host
    self.devices = devices
    events = try HostEventQueue()
    host.bootStage("time")
    clocks = SystemClocks(frequency: 1_000_000_000, counter: clock.absoluteNanos())!
    page = arena.raw(count: 4096, alignment: 4096)
    writer = arena.store(TimePageWriter(freshPage: page)!)
    guard writer.pointee.publish(clocks) else { throw TarwindError.unavailable }
    timers = arena.store(OneShotTimers(storage: arena.initialized(TimerSlot(), count: 64),
      identity: 1, domain: .monotonic, wakesSystem: false)!)
    timerTable = arena.store(TarwinIPCObservers.TimerTable(
      storage: arena.initialized(TarwinIPCObservers.TimerSlot(), count: 64)))
    signalRegistry = arena.store(TarwinIPCObservers.SignalRegistry(
      entries: arena.initialized(TarwinIPCObservers.ObserverSlot(), count: 64 * 8),
      index: arena.initialized(TarwinIPCObservers.SignalRegistry.Entry(), count: 64),
      observers: arena.uninitialized(TarwinIPCObservers.SignalObservers.self, count: 64))!)
    networkWorker = NetWorker(capacity: 1024, interface: 1, epoch: 1) {
      (UInt32.random(in: UInt32.min...UInt32.max), nil)
    }
    schedulerHeart = SchedulerHeart(now: 0, identity: 1, machine: HostedSchedulerMachine())
    waitPropagation = WaitPropagation(
      storage: arena.initialized(WaitPropagationSlot(), count: 256))
    host.bootStage("objects")
    guard let rootJob = ObjectHeader(
      source: source, ownerJob: 0, kind: TarwinKind.job,
      maximumRights: TarwinRights.defaultCreated)
    else { throw TarwindError.unavailable }
    rootJobHeader = arena.store(consume rootJob)
    headers.append(rootJobHeader)
    let rootLimits = JobLimits(
      processes: 64, threadsPerProcess: 256, handlesPerProcess: 256,
      footprint: 1 << 30, cpuShare: 1_000, maxQos: 5, jetsamBand: 6,
      ioRank: 255, entitlements: .max, denials: 0, killOnClose: false)
    guard let tree = JobTree(
      jobs: arena.initialized(JobNode(), count: 64),
      members: arena.initialized(JobMember(), count: 64),
      root: rootJobHeader.pointee, limits: rootLimits)
    else { throw TarwindError.unavailable }
    jobTree = arena.store(consume tree)
    host.bootStage("memory")
    let objectCapacity = KernelState.memoryObjectCapacity
    let pageCapacity = KernelState.memoryObjectPageCapacity
    let pageSize = Int(KernelState.memoryPageSize)
    let memoryPages = KernelState.memorySpacePages
    guard let space = MemoryObjectSpace(
      objects: arena.uninitialized(MemoryObjectRecord.self, count: objectCapacity),
      entries: arena.uninitialized(MemoryObjectPage.self, count: objectCapacity * pageCapacity),
      pages: arena.uninitialized(MemoryPageSlot.self, count: memoryPages),
      bytes: arena.raw(count: memoryPages * pageSize, alignment: pageSize),
      pageCapacity: pageCapacity, pageSize: pageSize)
    else { throw TarwindError.unavailable }
    memoryComposition = MemoryComposition(
      objects: consume space,
      bindings: arena.uninitialized(MemoryComposition.Binding.self, count: KernelState.memoryBindingCapacity),
      internalObjects: arena.uninitialized(
        MemoryComposition.InternalObject.self, count: KernelState.memoryBindingCapacity))
    jetsamLedger = arena.store(JetsamEventLedger(
      entries: arena.initialized(JetsamEvent(), count: 64)))
    host.bootStage("syscalls")
    host.bootStage("storage")
    dataVolume = try openDataVolume(path: config.diskPath)
    systemVolume = try openSystemVolume(config: config, host: host)
    host.bootStage("network")
  }

  func now() -> SystemTime { clocks.read(counter: clock.absoluteNanos())! }

  func start() throws {
    host.bootStage("scheduler")
    memoryPressure = HostMemoryPressure { [weak self] level in
      self?.noteHostPressure(level)
    }
    networkWorker.signalSink = { [weak self] koid, bits in
      guard let self, let header = headers.first(where: { $0.pointee.koid == koid }) else { return }
      _ = header.pointee.updateSignals(clear: 7, set: bits & 7)
      notify(UnsafePointer(header))
    }
    exceptionService = try HostExceptionPort(sink: ExceptionSink(state: self, process: nil))
    tick = try events.registerTimer(deadlineNanos: clock.absoluteNanos() + 1_000_000,
      repeatingNanos: 1_000_000)
    worker = try HostCPU().startWorker(name: "tarwind.kernel", qos: hostedSchedulingPolicy(workerKey)) { [weak self] in
      self?.run()
    }
    if let worker { try applyHostedSchedulingChange(workerKey, to: worker) }
    host.bootStage("ready")
    host.ready()
  }

  func run() {
    while !lock.withLock({ stopped }) {
      do {
        let delivered = try events.wait(timeoutNanos: 10_000_000)
        lock.withLock {
          guard !stopped else { return }
          for event in delivered {
            if hostedProcessWatches[event.token] != nil {
              hostedProcessWatches[event.token]?.exitObserved = true
            } else {
              networkReady(event)
            }
          }
          serviceHostedProcessExits()
          serviceNetwork()
          serviceTimers()
          serviceMemoryPressure()
        }
      } catch {
        host.console("hosted event service failed: \(error)")
        lock.withLock { stopped = true }
      }
    }
  }

  /// Drive the serialized native endpoint worker. Until a real driver bridge
  /// exists, frames emitted on its loopback generation are reinjected here;
  /// bounded iterations prevent one noisy tuple from monopolizing the kernel.
  func serviceNetwork() {
    guard !stopped else { return }
    let time = now().monotonic
    for _ in 0..<16 {
      networkWorker.runPass(at: time)
      let frames = networkWorker.drainDriver()
      if frames.isEmpty { break }
      for frame in frames { _ = networkWorker.pump.publishLoopback(frame.bytes) }
    }
  }

  func serviceTimers() {
    guard !stopped else { return }
    let time = now()
    while let cookie = timers.pointee.takeDue(at: time) {
      let id = TarwindContinuationID(value: cookie)
      if let wait = pending[id] {
        _ = queue(for: wait).pointee.finish(wait.ticket, reason: .timeout, change: { changed($0) })
      }
    }
    var ports = KernelSignalPorts(state: self)
    timerTable.pointee.fireDue(time.monotonic, ports: &ports)
    _ = schedulerHeart.dispatch(now: time.monotonic)
    drainRearmEvents()
    drainRetired()
  }

  func createProcess(name: String) -> TarwindProcessID {
    lock.withLock {
      guard !stopped, processes.count < 64, nextProcess < UInt64.max else {
        return TarwindProcessID(value: 0)
      }
      nextProcess += 1
      let id = TarwindProcessID(value: nextProcess)
      guard let header = ObjectHeader(
        source: source, ownerJob: jobTree.pointee.root.id, kind: TarwinKind.process,
        maximumRights: TarwinRights.defaultCreated)
      else { return TarwindProcessID(value: 0) }
      let stored = arena.store(consume header)
      guard let process = KernelProcess(
        name: name, arena: arena, salt: UInt8(truncatingIfNeeded: nextProcess),
        processHeader: stored, job: jobTree.pointee.root, tree: jobTree.pointee)
      else {
        if stored.pointee.release() == .destroy { retired.append(UnsafePointer(stored)) }
        return TarwindProcessID(value: 0)
      }
      headers.append(stored)
      processes[id] = process
      processObjects[stored.pointee.koid] = id
      return id
    }
  }

  private func waitClass(_ thread: UInt64) -> UInt8? {
    guard let registration = threadObjects[thread], !registration.terminated else { return nil }
    return hostedBaseSchedulingClass(registration.qos)
  }

  /// Recompute every live donation target after one edge change. The graph is
  /// transitive, so refreshing only the immediate owner can leave a chain stale.
  func refreshWaitPropagation() {
    let time = now().monotonic
    for thread in threadObjects.keys {
      guard let base = waitClass(thread) else { continue }
      _ = waitPropagation.reclassify(waiter: thread, to: base)
      let inherited = waitPropagation.propagatedClass(for: thread, baseClass: base)
      _ = schedulerHeart.propagateQoS(
        thread, to: inherited == base ? nil : inherited, now: time)
    }
  }

  func beginWaitPropagation(waiter: UInt64, owner: UInt64) {
    guard owner != 0, let waiterClass = waitClass(waiter), let ownerClass = waitClass(owner)
    else { return }
    _ = waitPropagation.begin(
      .waitOnAddress, waiter: waiter, owner: owner, waiterClass: waiterClass,
      ownerClass: ownerClass)
    refreshWaitPropagation()
  }

  func endWaitPropagation(waiter: UInt64, owner: UInt64) {
    guard owner != 0 else { return }
    _ = waitPropagation.end(.waitOnAddress, waiter: waiter, owner: owner)
    refreshWaitPropagation()
  }

  func changed(_ event: AddressChange) {
    if case .move(let ticket, _, _, let oldOwner, let newOwner) = event,
      let wait = pending.values.first(where: { $0.ticket == ticket })
    {
      if newOwner != 0 {
        beginWaitPropagation(waiter: wait.threadID, owner: newOwner)
      } else if oldOwner != 0 {
        endWaitPropagation(waiter: wait.threadID, owner: oldOwner)
      }
      return
    }
    guard case .ready(let ticket, _, let owner, let reason) = event,
      let wait = pending.values.first(where: { $0.ticket == ticket }) else { return }
    endWaitPropagation(waiter: wait.threadID, owner: owner)
    pending.removeValue(forKey: wait.id)
    if let timer = wait.timer { _ = timers.pointee.cancel(timer) }
    if wait.isPortWait {
      completions[wait.id] = completePortWait(wait, reason: reason)
    } else if wait.isSleep {
      // Thread.sleep completes Ok at its deadline — the timeout IS the wake —
      // and Cancelled only when the thread is killed out from under it.
      completions[wait.id] = reason == .timeout
        ? CallResult()
        : CallResult(status: syscallStatus(26, 1))
    } else {
      let result = waitCallCompletion(reason)
      completions[wait.id] = CallResult(status: result.status, first: UInt64(wait.object?.pointee.signals ?? 0))
    }
    if let object = wait.object, object.pointee.release() == .destroy { retired.append(object) }
    usedSlots.remove(ticket.slot)
    if wait.threadID != 0 { _ = schedulerHeart.wake(wait.threadID, now: now().monotonic) }
  }

  func notify(_ object: UnsafePointer<ObjectHeader>) {
    let matches = pending.values.filter {
      !$0.isPortWait && $0.object == object && object.pointee.signals & $0.mask != 0
    }
    for wait in matches {
      _ = objectWaits.pointee.finish(wait.ticket, reason: .woken, change: { changed($0) })
    }
    var ports = KernelSignalPorts(state: self)
    signalRegistry.pointee.changed(object.pointee.koid, at: now().monotonic, ports: &ports)
  }

  /// Replay deferred rearm events outside every port scope: each re-evaluates
  /// one repeating observer after its MORE packet was consumed.
  func drainRearmEvents() {
    while !pendingSignalNotifications.isEmpty || !pendingObserverCancels.isEmpty
      || !pendingRearms.isEmpty || !pendingPortDisarms.isEmpty
    {
      while !pendingSignalNotifications.isEmpty {
        let koid = pendingSignalNotifications.removeFirst()
        if let header = headers.first(where: { $0.pointee.koid == koid }) {
          notify(UnsafePointer(header))
        }
      }
      while !pendingPortDisarms.isEmpty {
        let (port, source, op) = pendingPortDisarms.removeFirst()
        signalRegistry.pointee.portClosed(source, op: op, port: port)
      }
      while !pendingObserverCancels.isEmpty {
        let (port, source, op) = pendingObserverCancels.removeFirst()
        var ports = KernelSignalPorts(state: self)
        signalRegistry.pointee.cancelled(source, op: op, port: port, at: now().monotonic, ports: &ports)
      }
      while !pendingRearms.isEmpty {
      let (portKoid, op) = pendingRearms.removeFirst()
      guard let port = portObjects[portKoid] else { continue }
      var notifications = KernelPortNotifications(state: self)
      let source = port.pointee.withQueue(notify: { notifications.portEvent($0) }) {
        $0.source(of: op)
      }
      guard let koid = source else { continue }
      var ports = KernelSignalPorts(state: self)
      signalRegistry.pointee.consumed(koid, op: op, port: portKoid, at: now().monotonic, ports: &ports)
      }
    }
  }

  func invalidate(_ name: UInt64, process: TarwindProcessID) {
    let matches = pending.values.filter { $0.process == process && $0.name == name }
    for wait in matches {
      _ = queue(for: wait).pointee.finish(wait.ticket, reason: .cancelled, change: { changed($0) })
    }
  }

  func drainRetired() {
    while !retired.isEmpty {
      let object = retired.removeLast()
      var observerPorts = KernelSignalPorts(state: self)
      signalRegistry.pointee.destroy(object.pointee.koid, at: now().monotonic, ports: &observerPorts)
      if let event = eventObjects[object.pointee.koid] {
        event.pointee.destroy(object, notify: { notify($0) })
      }
      if let pair = channelObjects[object.pointee.koid], let end = pair.pointee.end(of: object) {
        pair.pointee.close(end, retire: { retired.append($0) }, notify: { notify($0) })
      }
      if object.pointee.kind == TarwinKind.endpoint {
        networkWorker.destroyEndpoint(koid: object.pointee.koid)
      }
      if let port = portObjects.removeValue(forKey: object.pointee.koid) {
        let portKoid = object.pointee.koid
        port.pointee.withQueue(notify: { _ in }) {
          $0.close(disarmSignal: { source, op in
            pendingPortDisarms.append((portKoid, source, op))
          })
        }
      }
      if object.pointee.kind == TarwinKind.timer {
        var ports = KernelSignalPorts(state: self)
        timerTable.pointee.unregister(object.pointee.koid, at: now().monotonic, ports: &ports)
        timerClocks.removeValue(forKey: object.pointee.koid)
      }
      if object.pointee.kind == TarwinKind.memory {
        retireMemoryObject(koid: object.pointee.koid)
      }
      let deadThreads = threadObjects.filter {
        $0.value.header.pointee.koid == object.pointee.koid
      }.map { $0.key }
      for thread in deadThreads { threadObjects.removeValue(forKey: thread) }
    }
    drainRearmEvents()
  }

  /// Complete a safe-thread-exit transition while the kernel lock is already
  /// held. The hosted task first stops the machine thread; only then are the
  /// scheduler slot, termination signal and kernel-owned object reference
  /// released. User handles keep the object alive for inspection.
  @discardableResult
  func exitThread(_ thread: UInt64, code: Int64) -> Bool {
    completeThreadExit(thread, code: code) { process, registration in
      guard let hosted = process.hosted else { return true }
      let termination = hosted.terminateThreadAndMeasure(
        threadID: thread,
        enroll: { sites, threads in self.hooks?.enroll(registration.process, sites, threads) },
        recordCpuTime: { registration.finalCpuTime = $0 })
      switch termination {
      case .success:
        return true
      case .failure(let error):
        self.host.console("unable to stop thread \(thread): \(error)")
      }
      self.failHostedProcess(registration.process, reason: "thread termination failed") {
        hosted.task.requestTermination()
      }
      return false
    }
  }

  /// Retire kernel state only after the machine stop succeeds.
  func completeThreadExit(
    _ thread: UInt64, code: Int64,
    stop: (KernelProcess, HostedThreadRegistration) -> Bool
  ) -> Bool {
    guard thread != 0, let registration = threadObjects[thread], !registration.terminated,
      let process = processes[registration.process]
    else { return false }
    guard process.hosted?.faultPending != true else { return false }
    guard stop(process, registration) else { return false }
    // Capture accounting and cancel the stopped thread's waits before
    // removing its scheduler slot. Cancellation can wake that slot.
    if process.hosted == nil, let service = schedulerHeart.serviceTime(thread, now: now().monotonic) {
      registration.finalCpuTime = service
    }
    let waits = pending.values.filter { $0.process == registration.process && $0.threadID == thread }
    for wait in waits {
      guard queue(for: wait).pointee.finish(
        wait.ticket, reason: .cancelled, change: { changed($0) })
      else {
        host.console("unable to cancel wait for thread \(thread)")
        stopped = true
        return false
      }
    }
    guard schedulerHeart.remove(thread, now: now().monotonic) != nil else {
      host.console("unable to retire scheduling context \(thread)")
      stopped = true
      return false
    }
    guard process.execution.pointee.stopped(
      thread, code: code, tree: jobTree.pointee,
      notify: { notify($0) }, retire: { retired.append($0) })
    else {
      host.console("unable to retire lifecycle thread \(thread)")
      stopped = true
      return false
    }
    registration.terminated = true
    registration.exitCode = code
    synchronizeFootprint(process)
    cleanupProcessIfReady(registration.process)
    return true
  }

  func fault(process: TarwindProcessID, kind: HostException.Kind, code: UInt64, address: UInt64, pc: UInt64) {
    let stoppedTask = lock.withLock { () -> Bool in
      guard !stopped, let record = processes[process] else { return false }
      guard let hosted = record.hosted else { return true }
      hosted.faultPending = true
      captureHostedFinalCpu(process, hosted: hosted)
      switch hosted.task.requestTermination() {
      case .success:
        hosted.exitState = .terminationRequested
        return true
      case .failure(let error):
        host.console("unable to terminate faulted process \(process.value): \(error)")
        stopped = true
        return false
      }
    }
    if stoppedTask { completeFault(process: process, kind: kind, code: code, address: address, pc: pc) }
  }

  func prepareFault(process: TarwindProcessID) {
    lock.withLock {
      guard let hosted = processes[process]?.hosted else { return }
      hosted.faultPending = true
      captureHostedFinalCpu(process, hosted: hosted)
    }
  }

  func hostTaskTerminationFinished(
    process: TarwindProcessID, kind: HostException.Kind, code: UInt64,
    address: UInt64, pc: UInt64, status: Int32
  ) {
    guard status == 0 else {
      lock.withLock {
        host.console("unable to terminate faulted process \(process.value): \(status)")
        stopped = true
      }
      return
    }
    completeFault(process: process, kind: kind, code: code, address: address, pc: pc)
  }

  func completeFault(
    process: TarwindProcessID, kind: HostException.Kind, code: UInt64, address: UInt64, pc: UInt64
  ) {
    let removed = lock.withLock { () -> Bool in
      guard let record = processes[process] else { return false }
      record.hosted?.faultPending = false
      _ = record.execution.pointee.requestExit(
        TaskExit(.crashed, code: Int64(bitPattern: code)), tree: jobTree.pointee, stop: { _ in })
      guard cancelProcessWaits(process) else { return false }
      let exitCode = record.execution.pointee.exit?.code ?? Int64(bitPattern: code)
      // The machine task has already been stopped as a unit.
      // Account every joined logical thread stopped; individual machine-thread
      // teardown is neither possible nor required before task termination.
      let crashedThreads = threadObjects.filter { $0.value.process == process }.map { ($0.key, $0.value) }
      for (thread, registration) in crashedThreads where !registration.terminated {
        if record.hosted == nil, let service = schedulerHeart.serviceTime(thread, now: now().monotonic) {
          registration.finalCpuTime = service
        }
        guard schedulerHeart.remove(thread, now: now().monotonic) != nil else {
          host.console("unable to retire scheduling context \(thread) for process \(process.value)")
          stopped = true
          return false
        }
        guard record.execution.pointee.stopped(
          thread, code: exitCode, tree: jobTree.pointee,
          notify: { notify($0) }, retire: { retired.append($0) })
        else {
          host.console("unable to retire lifecycle thread \(thread) for process \(process.value)")
          stopped = true
          return false
        }
        registration.terminated = true
        registration.exitCode = exitCode
      }
      synchronizeFootprint(record)
      cleanupProcessIfReady(process, terminateHosted: false)
      drainRetired()
      return processes[process] == nil
    }
    if removed {
      host.console("process \(process.value) exception \(kind) code=\(code) address=\(address) pc=\(pc); terminated")
    }
  }

  func shutdown() {
    let (thread, tasks): (HostThread?, [SpawnedTask]) = lock.withLock {
      stopped = true
      memoryPressure = nil
      pendingHostPressureLevel = nil
      var found: [ObjectIdentifier: SpawnedTask] = [:]
      for watch in hostedProcessWatches.values {
        found[ObjectIdentifier(watch.task)] = watch.task
      }
      for process in processes.values {
        if let task = process.hosted?.task { found[ObjectIdentifier(task)] = task }
      }
      let thread = worker; worker = nil
      return (thread, Array(found.values))
    }

    var allReaped = true
    for task in tasks {
      if case .failure(let error) = task.terminateUnresponsive() {
        host.console("unable to stop and reap task \(task.pid) during shutdown: \(error)")
        allReaped = false
      }
    }
    guard allReaped else {
      thread?.waitUntilFinished()
      return
    }
    lock.withLock {
      for socket in Array(sockets.values) { closeSocket(socket) }
      for folder in sharedFolders.values { folder.stop() }
      sharedFolders.removeAll()
      for wait in Array(pending.values) {
        if !queue(for: wait).pointee.finish(wait.ticket, reason: .cancelled, change: { changed($0) }) {
          host.console("unable to cancel wait for process \(wait.process.value) during shutdown")
        }
      }
      for process in processes.values {
        process.network.policy.removeApp(process.networkAppID)
        process.networkDecisions.removeAll()
        _ = process.withHandlesWriter { table in table.drain(retire: { retired.append($0) }) }
      }
      processes.removeAll()
      drainRetired()
      exceptionPorts.removeAll(); exceptionService = nil
      for token in hostedProcessWatches.keys {
        if case .failure(let error) = Result(catching: { try events.cancel(token) }) {
          host.console("unable to cancel process exit watch during shutdown: \(error)")
        }
      }
      hostedProcessWatches.removeAll()
      _ = dataVolume?.device.flush()
      dataVolume = nil; systemVolume = nil
      if let tick {
        if case .failure(let error) = Result(catching: { try events.cancel(tick) }) {
          host.console("unable to cancel timer during shutdown: \(error)")
        }
        self.tick = nil
      }
    }
    thread?.waitUntilFinished()
  }

}

final class ExceptionSink: HostExceptionSink, @unchecked Sendable {
  weak var state: KernelState?
  let process: TarwindProcessID?
  let pager: (@Sendable (TarwindProcessID, HostException) throws -> HostExceptionDisposition?)?
  init(state: KernelState, process: TarwindProcessID?,
    pager: (@Sendable (TarwindProcessID, HostException) throws -> HostExceptionDisposition?)? = nil) {
    self.state = state; self.process = process; self.pager = pager
  }
  func handle(_ exception: HostException) -> HostExceptionDisposition {
    if let process {
      guard let state, !state.lock.withLock({ state.stopped }) else { return .terminate }
      if let pager {
        switch Result(catching: { try pager(process, exception) }) {
        case .success(let disposition):
          if let disposition, case .resume = disposition { return disposition }
        case .failure(let error):
          state.host.console("pager failed for process \(process.value): \(error)")
        }
      }
    } else {
      state?.host.console("unbound host exception \(exception.kind) pc=\(exception.pc)")
    }
    return .terminate
  }

  func taskWillTerminate(_ exception: HostException) {
    if let process { state?.prepareFault(process: process) }
  }

  func taskTerminationFinished(_ exception: HostException, status: Int32) {
    guard let process, let state else { return }
    if exception.kind == .unknown {
      state.host.console("unrecognized host exception \(exception.rawKind) for process \(process.value)")
    }
    if exception.handlingError != 0 {
      state.host.console("unable to handle exception for process \(process.value): \(exception.handlingError)")
    }
    state.hostTaskTerminationFinished(process: process, kind: exception.kind, code: exception.code,
      address: exception.faultAddress, pc: exception.pc, status: status)
  }
}
