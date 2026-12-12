import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// What the polling space keeps for one CPU: the process object whose rings
/// the CPU polls, referenced for as long as the CPU is dedicated to it.
@safe
public struct RingPollHolder {
  fileprivate var process: UnsafePointer<ObjectHeader>? = nil
  fileprivate var koid: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The kernel's dedicated ring polling (Tarwin §10.5 rule 2): which CPU
/// polls which system service's port rings, over the ports of
/// `KernelPortSpace` and the processes of `KernelTaskSpace`.
///
/// Nothing is allocated: the directory's tables are the composition's, sized
/// at boot. Every ring port is enrolled under its owner when
/// `KernelPortContext.createRingPort` makes it and withdrawn when the port
/// space shuts it, so a grant covers the rings that exist and no operation
/// costs more as ports, processes or CPUs grow.
///
/// A grant holds one kernel reference to the process object (Tarwin §9.1),
/// so the handle table a polling turn locks is never recycled under the
/// CPU; the reference is dropped when the directory releases the CPU. A
/// pass holds a reference of its own while it runs.
///
/// Locks: the lock here is a leaf. Nothing is called and no other lock is
/// taken under it; `enroll` takes it under a handle table's lock and a
/// port's, and a pass never holds it across a ring turn.
@safe
public struct KernelPollSpace: ~Copyable, @unchecked Sendable {
  public let objects: UnsafePointer<KernelObjectSpace>
  public let tasks: UnsafePointer<KernelTaskSpace>
  public let ports: UnsafePointer<KernelPortSpace>
  private let directory: ChannelSlab<RingPollDirectory>
  private let holders: ChannelSlab<RingPollHolder>
  private let lock = KernelSpinLock()

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it, and may be uninitialized: `directory` holds
  /// one element, `holders` one per CPU (as many as `cpus`), `processes` one
  /// per process that owns a ring port or holds a CPU, and `portSlots` one
  /// per ring port. The three spaces outlive this one.
  // Invariant: The caller's promise above, taken once.
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, tasks: UnsafePointer<KernelTaskSpace>,
    ports: UnsafePointer<KernelPortSpace>,
    directory: UnsafeMutableBufferPointer<RingPollDirectory>,
    processes: UnsafeMutableBufferPointer<RingPollProcessSlot>,
    portSlots: UnsafeMutableBufferPointer<RingPollPortSlot>,
    cpus: UnsafeMutableBufferPointer<Int32>,
    holders: UnsafeMutableBufferPointer<RingPollHolder>
  ) {
    guard let slab = unsafe ChannelSlab(directory), slab.count == 1,
      let held = unsafe ChannelSlab(holders), held.count == cpus.count,
      let made = unsafe RingPollDirectory(processes: processes, ports: portSlots, cpus: cpus)
    else { return nil }
    slab.initialize(0, to: made)
    for cpu in 0..<held.count { held.initialize(cpu, to: RingPollHolder()) }
    unsafe self.objects = objects
    unsafe self.tasks = tasks
    unsafe self.ports = ports
    self.directory = slab
    self.holders = held
  }

  /// Ring ports enrolled, and CPUs dedicated to polling.
  public var portCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return directory[0].portCount
  }
  public var grantCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return directory[0].grantCount
  }
  /// The CPU that polls a process's rings, unless its grant is being revoked.
  public func pollingCPU(of process: UInt64) -> UInt32? {
    lock.lock()
    defer { lock.unlock() }
    return directory[0].pollingCPU(of: process)
  }
  /// Whether the port's rings are in the polled state.
  public func isPolled(port: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return directory[0].isPolled(port: port)
  }

  // Caller holds the lock. The reference of a CPU the directory no longer
  // gives to the process it was held for; the caller drops it unlocked.
  // Invariant: The stored header is the one retained when the grant was made.
  private func released(_ cpu: Int) -> UnsafePointer<ObjectHeader>? {
    guard cpu < holders.count, holders[cpu].koid != 0,
      directory[0].process(on: UInt32(cpu)) != holders[cpu].koid
    else { return nil }
    let held = unsafe holders[cpu].process
    holders[cpu] = RingPollHolder()
    return unsafe held
  }

  // Outside every lock: drop a reference the space held on a process.
  // Invariant: `held` is a process header this space retained, alive until
  // the release here; its call state is read before that release, and a
  // header whose last reference this was goes to its owner inside the read
  // epoch, which keeps its storage in place.
  func drop<M: CallMachine>(_ held: UnsafePointer<ObjectHeader>?, machine: M) {
    guard let held = unsafe held, let state = unsafe tasks.pointee.process(of: held) else { return }
    var calls = unsafe KernelCallContext(space: objects, process: state, machine: machine)
    calls.withRead { _, lifecycle in
      if unsafe held.pointee.release() == .destroy { unsafe lifecycle.retire(held) }
    }
  }

  /// Dedicate `cpu` to polling the rings of the process `header` is, when
  /// the Power policy allows it (system services only). The caller holds a
  /// reference to the header for the call.
  // Invariant: The caller's reference keeps the header alive; the one taken
  // here is stored with the grant.
  public func grant<M: CallMachine, P: RingPollingPolicy>(
    process header: UnsafePointer<ObjectHeader>, cpu: UInt32, policy: borrowing P, machine: M
  ) -> RingPollAdmission {
    guard unsafe tasks.pointee.process(of: header) != nil else { return .admitted(.invalid) }
    let koid = unsafe header.pointee.koid
    guard policy.allowsDedicatedPolling(process: koid, cpu: cpu) else { return .refused }
    lock.lock()
    var answer = directory[0].grant(process: koid, cpu: cpu)
    if answer == .granted {
      if unsafe header.pointee.retainIfLive() {
        unsafe holders[Int(cpu)].process = header
        holders[Int(cpu)].koid = koid
      } else {
        _ = directory[0].revoke(process: koid)
        answer = .invalid
      }
    }
    lock.unlock()
    return .admitted(answer)
  }

  /// Withdraw a process's polling CPU: the Power policy changed, or the
  /// process terminated (the kernel's `CallMachine.terminated`). While rings
  /// are still polled the CPU keeps running passes until each has had the
  /// turn that restores its notifications.
  public func revoke<M: CallMachine>(process: UInt64, machine: M) -> RingPollRevocation {
    lock.lock()
    let answer = directory[0].revoke(process: process)
    var held: UnsafePointer<ObjectHeader>? = nil
    // Invariant: the directory's slots are the pinned storage the
    // initializer was promised; a released CPU's header is referenced by
    // its grant while the lock is held.
    if case .released(let cpu) = answer { unsafe held = released(Int(cpu)) }
    lock.unlock()
    // Invariant: `held` is nil or a header whose reference the release
    // above transferred here.
    unsafe drop(held, machine: machine)
    return answer
  }

  /// `cpu` is to stop polling (it is going offline, or its class of work
  /// changed). As `revoke(process:)` for whichever process holds it.
  public func revoke<M: CallMachine>(cpu: UInt32, machine: M) -> RingPollRevocation {
    lock.lock()
    let process = directory[0].process(on: cpu)
    lock.unlock()
    guard let process else { return .notGranted }
    return revoke(process: process, machine: machine)
  }

  /// Record a ring port under its owner process. The caller may hold the
  /// owner's handle-table lock and the port's.
  public func enroll(port: UInt64, process: UInt64) -> RingPollEnrollment {
    lock.lock()
    defer { lock.unlock() }
    return directory[0].enroll(port: port, process: process)
  }

  /// A ring port was shut: it leaves the directory. Called with no handle
  /// table or port locked.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func withdraw<M: CallMachine>(port: UInt64, machine: M) -> RingPollWithdrawal {
    lock.lock()
    let answer = directory[0].withdraw(port: port)
    var held: UnsafePointer<ObjectHeader>? = nil
    // Invariant: the directory's slots are the pinned storage the
    // initializer was promised; a withdrawn CPU's header is referenced by
    // its grant while the lock is held.
    if case .withdrawn(let cpu?) = answer { unsafe held = released(Int(cpu)) }
    lock.unlock()
    // Invariant: `held` is nil or a header whose reference the release
    // above transferred here.
    unsafe drop(held, machine: machine)
    return answer
  }

  // The process a pass on `cpu` polls for, retained for the pass.
  // Invariant: A stored header is referenced by its grant while the lock is
  // held, so it can be retained here.
  fileprivate func begin(cpu: Int) -> UnsafePointer<ObjectHeader>? {
    guard cpu < holders.count else { return nil }
    lock.lock()
    defer { lock.unlock() }
    guard let held = unsafe holders[cpu].process, unsafe held.pointee.retainIfLive() else {
      return nil
    }
    return unsafe held
  }

  // One directory operation of a pass on `cpu`, and the grant's reference
  // when the operation released the CPU.
  fileprivate func step<R>(cpu: Int, _ body: (inout RingPollDirectory) -> R)
    -> (R, UnsafePointer<ObjectHeader>?)
  {
    lock.lock()
    let result = body(&directory[0])
    // Invariant: the directory's slots are the pinned storage the
    // initializer was promised; a released CPU's header is referenced by
    // its grant while the lock is held.
    let held = unsafe released(cpu)
    lock.unlock()
    // Invariant: the tuple carries `held` exactly as `released` handed it.
    return unsafe (result, held)
  }
}

/// A dedicated CPU's polling loop in the kernel (Tarwin §10.5 rule 2). The
/// CPU's kernel thread makes one of these and calls `pass` again and again
/// between its interrupt and preemption points; `.unassigned` sends it back
/// to the scheduler and `.quiet` lets it execute its relax hint first.
///
/// A turn runs as `Port.enter` runs one for a thread of the process: under
/// the process's handle-table lock and then the port's, with the operations
/// it consumes going to the machine's ring backend. The machine is the
/// polling thread's, so a backend sees the submitting process only through
/// the `process` every operation is handed. This poller is for a kernel
/// whose rings carry no channel operations of its own (`KernelPortContext`);
/// one with channels runs `KernelRingChannelPoller`.
@safe
public struct KernelRingPoller<M: PortCallMachine>: RingPollMachine {
  public typealias Work = CorePortRingWork<M.RingBackend>
  public let polling: UnsafePointer<KernelPollSpace>
  public let machine: M
  public let cpu: UInt32
  /// The most pending port closes one pass carries out before it returns.
  public let settleLimit: Int
  private var process: UnsafePointer<ObjectHeader>? = nil

  /// `polling` is pinned kernel storage that outlives the poller.
  // Invariant: The caller's promise above, taken once.
  public init(polling: UnsafePointer<KernelPollSpace>, cpu: UInt32, machine: M, settleLimit: Int = 64)
  {
    // Invariant: `polling` is pinned kernel storage that outlives the
    // poller; storing the pointer touches nothing.
    unsafe self.polling = polling
    self.cpu = cpu
    self.machine = machine
    self.settleLimit = settleLimit
  }

  // Invariant: `polling` is the pinned space the initializer was promised.
  public mutating func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R {
    let (result, held) = unsafe polling.pointee.step(cpu: Int(cpu), body)
    unsafe polling.pointee.drop(held, machine: machine)
    return result
  }

  // Invariant: The process header is one this pass retained (`begin`), so
  // its call state stays in place; the port's header is alive under the
  // port's lock.
  public mutating func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout Work, UInt64) -> RingPollTurn
  ) -> RingPollTurn? {
    let machine = self.machine
    let polling = unsafe self.polling
    if let held = unsafe self.process, unsafe held.pointee.koid != process {
      // The CPU was released and given to another service during this pass.
      unsafe self.process = nil
      unsafe polling.pointee.drop(held, machine: machine)
      unsafe self.process = polling.pointee.begin(cpu: Int(cpu))
    }
    guard let header = unsafe self.process, unsafe header.pointee.koid == process,
      let state = unsafe polling.pointee.tasks.pointee.process(of: header)
    else {
      // The grant this step was for is gone; the port is not. Nothing was
      // consumed, and the next pass follows the directory as it is then.
      return RingPollTurn(decision: .wouldSleep, consumed: 0)
    }
    return unsafe state.pointee.withTable(space: polling.pointee.objects, machine: machine) {
      table, _ -> RingPollTurn? in
      unsafe polling.pointee.ports.pointee.withPort(koid: port, cpu: machine.cpuSlot) {
        entry, header in
        var work = unsafe CorePortRingWork(
          backend: machine.ringBackend(
            KernelPortNotifications(
              objects: polling.pointee.objects, machine: machine, header: header)))
        return body(&entry, &table, &work, machine.monotonic())
      }
    }
  }

  /// One pass: up to `budget` ring turns, round robin over the rings of the
  /// process that holds this CPU, then the port closes the turns left
  /// pending. No lock is held between turns or on return.
  // Invariant: `polling` is the pinned space the initializer was promised.
  public mutating func pass(budget: UInt32) -> RingPollPass {
    guard let held = unsafe polling.pointee.begin(cpu: Int(cpu)) else { return .unassigned }
    unsafe process = held
    let result = ringPollPass(cpu: cpu, budget: budget, machine: &self)
    let last = unsafe process
    unsafe process = nil
    unsafe polling.pointee.drop(last, machine: machine)
    unsafe settlePorts(
      polling.pointee.ports, objects: polling.pointee.objects, machine: machine,
      limit: settleLimit, polling: polling)
    return result
  }
}

/// What a kernel with channels gives its dedicated polling CPUs (Tarwin
/// §10.5 rule 2, §16.1): the ring port context of a polled service, composed
/// on the polling thread.
public protocol RingPollChannels {
  associatedtype M: PortCallMachine
  associatedtype Space: ChannelCallNamespace
  associatedtype Memory: ChannelUserInput & ChannelUserOutput
  associatedtype Lifecycle: HandleRetirement
  associatedtype Transfers: ChannelPageTransfers
  /// The kernel-global asynchronous `Channel.call` routing these contexts
  /// join, or nil where the kernel has no asynchronous calls. The poller
  /// reads it once per pass so deadline expiration is independent of which
  /// process, if any, currently owns the CPU.
  var callRouting: KernelCallRouting? { get }

  /// The context `Port.enter` would have for a thread of the process
  /// `ports.calls.process` is, with the polling thread's machine: the same
  /// channel space, transfers, call routing and buffer-account charge the
  /// kernel gives that process's threads, and user memory that reaches the
  /// process's address space from the polling thread, which runs in none.
  func ringPorts(_ ports: KernelPortContext<M>)
    -> KernelRingPortContext<M, Space, Memory, Lifecycle, Transfers>
}

extension RingPollChannels {
  /// A ring-channel composition made before asynchronous-call routing was
  /// part of this protocol has none.
  public var callRouting: KernelCallRouting? { nil }
}

/// The machine-specific pieces of a production ring-channel polling
/// composition.
///
/// A conforming composition owns the decisions IPC cannot make for a
/// kernel: how the polling thread reaches the submitting process's user
/// memory, which copy-on-write transfer owner a channel operation uses and
/// which buffer account bears the service's queued bytes. Everything
/// structural — the pinned channel space, retirement routing and the
/// optional asynchronous `Channel.call` routing — is supplied once here and
/// composed for every ring turn by `KernelRingChannelComposition`.
///
/// The factory methods and buffer-account lookup run on the polling thread
/// before a turn locks the port. They therefore must use storage already
/// pinned for the composition; they may not allocate, take a lock the ring
/// turn would also take, or translate user memory eagerly. In particular the
/// memory value only has to be capable of capturing and writing the process's
/// ranges when the parked operation later runs; it is not a snapshot of the
/// address space.
public protocol KernelRingPollComposition {
  /// The machine the kernel's polling threads run. Channel polling can
  /// carry the asynchronous `Channel.call` records of a joined routing, so
  /// the machine must expose the call-deadline hook those records require
  /// even in a composition whose current routing is nil.
  associatedtype M: ChannelCallMachine
  /// User-memory access for the process whose rings are being polled.
  associatedtype Memory: ChannelUserInput & ChannelUserOutput
  /// The composition's copy-on-write transfer owner, or its copy-only
  /// refusal implementation when the kernel has no memory-manager transfer
  /// path.
  associatedtype Transfers: ChannelPageTransfers

  /// The kernel-wide pinned channel space ring operations use.
  var channels: UnsafePointer<KernelChannelSpace> { get }
  /// The kernel-wide asynchronous `Channel.call` routing, or nil in a
  /// composition without asynchronous calls. This is the same routing object
  /// threaded channel contexts receive; giving a different one here would
  /// split one transaction namespace in two.
  var routing: KernelCallRouting? { get }

  /// Construct one transfer-owner handle for channel operations of `calls`.
  ///
  /// The adapter calls this once for the channel namespace and once for the
  /// ring context because `ChannelPageTransfers` does not require a copyable
  /// owner. Both values must be handles to the same shared pinned owner
  /// state, not independent ownership of the same capture.
  func transfers(for calls: KernelCallContext<M>) -> Transfers

  /// Construct user-memory access for `process` as reached from a dedicated
  /// polling thread running `machine`.
  ///
  /// `process` is the pinned state of the ring owner and is referenced for
  /// the whole pass. Implementations normally carry an address-space or
  /// memory-manager handle in the returned value and resolve addresses only
  /// inside the channel input/output methods, where faulting and sleeping
  /// are allowed.
  func memory(
    for process: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> Memory

  /// The channel-buffer account of `process` (Tarwin §13.13), or zero when
  /// the kernel intentionally charges the operation to nobody. A polled
  /// service never enters the kernel, so nothing else can supply the stamp
  /// an ordinary thread's `KernelChannelContext` carries; returning zero for
  /// a user process makes its queued ring writes footprint-free and is a
  /// composition error, not a neutral default. Kernels whose process-state
  /// slots and buffer-account slots are the same use
  /// `KernelRingPollAccountTable` for this lookup.
  func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64
}

/// Production composition of `RingPollChannels` over a kernel's channel
/// space.
///
/// Before this adapter every kernel, and even the kernel test host, had to
/// duplicate the subtle polling-context wiring: make a `KernelChannelContext`
/// over the polling thread's machine, copy the call routing into both the
/// channel namespace and the ring context, retire channel-held references
/// through the process's handle-table writer, charge ring writes to the
/// service's buffer account and use shared transfer ownership in both
/// places. A mistake in any of those steps either sends asynchronous
/// replies to the backend rather than the transaction table, makes queued
/// bytes footprint-free or releases channel state outside the lifecycle
/// rules. The adapter makes the correct composition the reusable production
/// path while leaving machine-specific memory construction, transfer
/// construction and buffer-account selection to `KernelRingPollComposition`.
///
/// The adapter stores no turn state and allocates nothing. Its `ringPorts`
/// is constant-time in the number of channels, ports, processes and pending
/// operations.
@safe
public struct KernelRingChannelComposition<C: KernelRingPollComposition>: RingPollChannels {
  public typealias M = C.M
  public typealias Space = KernelChannelContext<C.M, C.Transfers>
  public typealias Memory = C.Memory
  public typealias Lifecycle = KernelRetirement<C.M>
  public typealias Transfers = C.Transfers

  /// The machine-specific composition values and factories.
  public let composition: C

  /// The kernel-global asynchronous-call routing the composition supplies.
  public var callRouting: KernelCallRouting? { composition.routing }

  /// Store the composition. Its pinned channel space and routing must remain
  /// the kernel-wide instances for the life of every poller using the
  /// adapter.
  @_semantics("tarwin.context.any")
  public init(composition: C) {
    self.composition = composition
  }

  /// Compose exactly the context `Port.enter` would use for the ring owner,
  /// but with the polling thread's machine and user-memory access.
  ///
  /// `KernelRingChannelPoller` calls this when a pass first pins a process
  /// and again whenever the CPU is reassigned. No locks are held here. The
  /// context is value state owned by that pass; channel and port storage all
  /// remain in their pinned spaces.
  // Invariant: `composition.channels` is the pinned kernel channel space the
  // composition promised, and both transfer-owner handles share pinned owner
  // state rather than duplicating ownership.
  @_semantics("tarwin.context.any")
  public func ringPorts(_ ports: KernelPortContext<M>)
    -> KernelRingPortContext<M, Space, Memory, Lifecycle, Transfers>
  {
    var channels = unsafe KernelChannelContext(
      calls: ports.calls, channels: composition.channels,
      transfers: composition.transfers(for: ports.calls))
    channels.routing = composition.routing
    channels.buffers = unsafe composition.bufferAccount(for: ports.calls.process)
    var context = KernelRingPortContext(
      ports: ports, space: channels,
      memory: unsafe composition.memory(for: ports.calls.process, machine: ports.calls.machine),
      lifecycle: channels.retirement(),
      transfers: composition.transfers(for: ports.calls))
    if let routing = composition.routing { context.join(routing) }
    return context
  }
}

/// A dedicated CPU's polling loop in a kernel whose rings carry channel
/// operations (Tarwin §10.5 rule 2, §16.1). As `KernelRingPoller`, and each
/// turn parks the `Channel.write`, `Channel.read` and joined `Channel.call`
/// records it consumes exactly as a `Port.enter` turn does
/// (`KernelRingChannelWork`). After the turn, with no lock held, the poller
/// carries out what is parked on the port (`KernelRingPortContext.drain`):
/// the operations the turn consumed and the replies of earlier calls, which
/// a service that never enters the kernel has no thread to carry out. Every
/// ring of the service has a turn in each round, so parked work never waits
/// longer than a round.
@safe
public struct KernelRingChannelPoller<C: RingPollChannels>: RingPollMachine {
  public typealias M = C.M
  public typealias Work = KernelRingChannelWork<M.RingBackend>
  public typealias Context = KernelRingPortContext<
    M, C.Space, C.Memory, C.Lifecycle, C.Transfers
  >
  public let polling: UnsafePointer<KernelPollSpace>
  public let machine: M
  public let channels: C
  public let cpu: UInt32
  /// The most pending port closes one pass carries out before it returns.
  public let settleLimit: Int
  private var process: UnsafePointer<ObjectHeader>? = nil
  // The context of the process `process` is, for as long as it is held.
  private var context: Context? = nil

  /// `polling` is pinned kernel storage that outlives the poller.
  // Invariant: The caller's promise above, taken once.
  public init(
    polling: UnsafePointer<KernelPollSpace>, cpu: UInt32, machine: M, channels: C,
    settleLimit: Int = 64
  ) {
    unsafe self.polling = polling
    self.cpu = cpu
    self.machine = machine
    self.channels = channels
    self.settleLimit = settleLimit
  }

  // Invariant: `polling` is the pinned space the initializer was promised.
  public mutating func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R {
    let (result, held) = unsafe polling.pointee.step(cpu: Int(cpu), body)
    unsafe polling.pointee.drop(held, machine: machine)
    return result
  }

  // Take the process this CPU polls for, retained, with its context.
  // Invariant: `polling` is the pinned space; a header `begin` returns is
  // retained, so its call state stays in place while it is held here.
  private mutating func hold() {
    unsafe process = polling.pointee.begin(cpu: Int(cpu))
    context = nil
    guard let header = unsafe process,
      let state = unsafe polling.pointee.tasks.pointee.process(of: header)
    else { return }
    context = unsafe channels.ringPorts(
      KernelPortContext(
        calls: KernelCallContext(space: polling.pointee.objects, process: state, machine: machine),
        ports: polling.pointee.ports, settleLimit: settleLimit, polling: polling))
  }

  // Invariant: `polling` is the pinned space; `held` is the reference
  // `hold` took.
  private mutating func letGo() {
    let held = unsafe process
    unsafe process = nil
    context = nil
    unsafe polling.pointee.drop(held, machine: machine)
  }

  // Invariant: The process header is one this pass retained (`hold`), so
  // its call state stays in place; the port's header is alive under the
  // port's lock.
  public mutating func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout Work, UInt64) -> RingPollTurn
  ) -> RingPollTurn? {
    let machine = self.machine
    let polling = unsafe self.polling
    if let held = unsafe self.process, unsafe held.pointee.koid != process {
      // The CPU was released and given to another service during this pass.
      letGo()
      hold()
    }
    guard let header = unsafe self.process, unsafe header.pointee.koid == process,
      let state = unsafe polling.pointee.tasks.pointee.process(of: header),
      self.context != nil
    else {
      // The grant this step was for is gone; the port is not. Nothing was
      // consumed, and the next pass follows the directory as it is then.
      return RingPollTurn(decision: .wouldSleep, consumed: 0)
    }
    let joinsCalls = self.context?.routing != nil
    var owed = false
    let turn = unsafe state.pointee.withTable(space: polling.pointee.objects, machine: machine) {
      table, _ -> RingPollTurn? in
      unsafe polling.pointee.ports.pointee.withPort(koid: port, cpu: machine.cpuSlot) {
        entry, header in
        var work = unsafe KernelRingChannelWork(
          core: CorePortRingWork(
            backend: machine.ringBackend(
              KernelPortNotifications(
                objects: polling.pointee.objects, machine: machine, header: header))),
          joinsCalls: joinsCalls)
        let turn = body(&entry, &table, &work, machine.monotonic())
        owed = entry.owesDeferredWork
        return turn
      }
    }
    if owed { self.context?.drain(port: port) }
    return turn
  }

  /// Begin one dedicated polling pass: retire due asynchronous-call
  /// deadlines, then take the process currently assigned to this CPU and
  /// compose its channel context. False means no process holds the CPU; in
  /// that case nothing is retained and the pass has the historic unassigned
  /// result without running close settlement.
  ///
  /// This edge is separate from the turn loop so a serialization wrapper can
  /// keep context construction outside the memory mutex while serializing
  /// each individual port turn through its own `withPolledPort`.
  // Invariant: `polling` is the pinned space the initializer was promised.
  public mutating func beginRingPollPass() -> Bool {
    // A continuously polling service may never enter `Port.wait` or
    // `Port.enter`, so every pass is also a bounded asynchronous-call timer
    // point. This is kernel-global work and does not depend on whether the
    // CPU currently has an assigned process; the scan is one atomic load
    // while no deadline is due.
    if let routing = channels.callRouting {
      _ = expireKernelCalls(routing, machine: machine)
    }
    hold()
    return unsafe process != nil
  }

  /// Finish a pass begun by `beginRingPollPass`: drop the retained process
  /// and carry out the bounded pending-port settlement of this polling
  /// context. The caller must have finished every turn first; settlement then
  /// runs with no port, channel or handle-table lock held.
  // Invariant: as for `beginRingPollPass`; `process` is nil or the reference
  // `hold` took for this pass.
  public mutating func finishRingPollPass() {
    letGo()
    unsafe settlePorts(
      polling.pointee.ports, objects: polling.pointee.objects, machine: machine,
      limit: settleLimit, polling: polling)
  }

  /// One pass: up to `budget` ring turns, round robin over the rings of the
  /// process that holds this CPU, each followed by the work parked on its
  /// port, then the port closes left pending. No lock is held between turns
  /// or on return. Carrying out a channel operation pins the service's
  /// memory, which may wait for a page.
  // Invariant: `polling` is the pinned space the initializer was promised.
  public mutating func pass(budget: UInt32) -> RingPollPass {
    guard beginRingPollPass() else { return .unassigned }
    let result = ringPollPass(cpu: cpu, budget: budget, machine: &self)
    finishRingPollPass()
    return result
  }
}

/// Carry out pending port closes and destructions and the cancellations owed
/// for closed handle names, at most `limit` of them. A ring port that is
/// shut leaves `polling`'s directory. The caller holds no handle-table or
/// port lock.
// Invariant: `ports`, `objects` and `polling` are pinned kernel storage. A
// notified header is a live port whose lock is held.
@_semantics("tarwin.context.any")
@discardableResult
func settlePorts<M: PortCallMachine>(
  _ ports: UnsafePointer<KernelPortSpace>, objects: UnsafePointer<KernelObjectSpace>, machine: M,
  limit: Int, polling: UnsafePointer<KernelPollSpace>?
) -> Int {
  guard unsafe ports.pointee.pendingCount != 0 else { return 0 }
  return unsafe ports.pointee.settle(
    limit: limit, cpu: machine.cpuSlot,
    disarm: { machine.disarmOperation(port: $0, source: $1, operation: $2) },
    notify: { header in
      var work = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
      unsafe work.portEvent(.readiness(header.pointee.koid, header.pointee.signals))
    },
    unpin: { machine.unpinPortRing($0) },
    cancel: {
      machine.cancelOperation(port: $0, source: $1, operation: $2)
      unsafe wakeForCancelledCall(objects, machine, port: $0, $2)
    },
    event: { header, event in
      var work = unsafe KernelPortNotifications(objects: objects, machine: machine, header: header)
      work.portEvent(event)
    },
    shut: { port in
      if let polling = unsafe polling { unsafe polling.pointee.withdraw(port: port, machine: machine) }
    })
}
