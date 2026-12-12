import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSchedKernel
import TarwinSync
import TarwinSyscall
import XCTest

/// The CPUs of a kernel with synchronous calls, on host threads. Each kernel
/// thread is a host thread bound to one CPU, and only the thread its CPU's
/// production scheduler state runs executes: the others wait for it to give
/// the CPU up, which it does where a kernel thread does (parking in
/// Service.receive, lending or returning a scheduling context, sleeping,
/// exiting). An idle CPU takes its interrupts (a wake, the service
/// notification, a timer) on whichever of its threads looks first.
final class ServiceRig: @unchecked Sendable {
  let host: Host
  let services: UnsafeMutablePointer<KernelServiceSpace<DirectSwitchCPUHandle<BootstrapCPU>>>
  let cpus: UnsafeMutablePointer<BootstrapCPU>
  let cpuCount: Int
  let areas: KernelServiceAreas
  /// The pinned control-page window `areas` strides through.
  let areaPages: UnsafeMutableRawBufferPointer
  private let graph: UnsafeMutablePointer<WaitPropagation>
  private let tables: UnsafeMutablePointer<KernelServiceTables>
  private var storage: [UnsafeMutableRawPointer] = []

  private let gate = NSCondition()
  /// The thread executing on each CPU, 0 for none.
  private var holder: [UInt64]
  private var cpuOf: [UInt64: Int] = [:]
  private enum Interrupt { case create(UInt64, UInt8), wake(UInt64) }
  private var interrupts: [[Interrupt]]
  private let flags = NSLock()
  private var work: [Bool]
  private var notifications: [UInt32] = []
  private let propagation = NSLock()
  private var base: [UInt64: UInt8] = [:]
  private var inherited: [UInt64: UInt8] = [:]
  /// The thread each CPU ran, in order, one entry per change.
  private var trace: [[UInt64]]
  /// The direct-operation deadline armed for a thread that left its CPU,
  /// and the terminal result produced when that exact deadline was driven.
  /// Both are gate-owned host-rig scheduler state, as `holder` is.
  private var directDeadlines: [UInt64: (cpu: Int, deadline: UInt64)] = [:]
  private var directEnds: [UInt64: ServiceResume] = [:]

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(host: Host, cpus count: Int = 1, bindings: Int = 8, queued: Int = 8) {
    self.host = host
    cpuCount = count
    holder = Array(repeating: 0, count: count)
    interrupts = Array(repeating: [], count: count)
    work = Array(repeating: false, count: count)
    trace = Array(repeating: [], count: count)
    cpus = .allocate(capacity: count)
    for index in 0..<count {
      (cpus + index).initialize(to: BootstrapCPU(now: 0, identity: UInt64(index + 1)))
    }
    graph = .allocate(capacity: 1)
    tables = .allocate(capacity: 1)
    services = .allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<KernelServiceThread>.allocate(
      capacity: host.threadCount)
    // Exercise the control-page layout the kernel uses for the user-memory
    // areas: 128 payload bytes at offset 64 of each page and four names at
    // offset 192, with one page between successive threads.
    let pages = UnsafeMutableRawBufferPointer.allocate(
      byteCount: host.threadCount * 4096, alignment: 4096)
    memset(pages.baseAddress!, 0, pages.count)
    areaPages = pages
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: host.threadCount * 4)
    storage += [UnsafeMutableRawPointer(threads.baseAddress!), pages.baseAddress!,
      UnsafeMutableRawPointer(grants.baseAddress!)]
    areas = KernelServiceAreas(
      threadControlPages: pages, pageBytes: 4096, threads: threads, grants: grants)!
    let edges = slab(WaitPropagationSlot.self, 64)
    edges.initialize(repeating: WaitPropagationSlot())
    graph.initialize(
      to: WaitPropagation(
        storage: edges, waiterIndex: slab(Int.self, 64), ownerIndex: slab(Int.self, 64)))
    services.initialize(
      to: KernelServiceSpace(
        channels: UnsafePointer(host.channels), koids: UnsafePointer(host.koids), tables: tables,
        locals: slab(KernelServiceLocal<DirectSwitchCPUHandle<BootstrapCPU>>.self, count),
        workHeads: slab(Int.self, count),
        bindingSlots: slab(ServiceBindingSlot.self, bindings),
        bindingObjects: slab(ServiceBindingObjectStorage.self, bindings),
        work: slab(KernelServiceWork.self, bindings),
        parkSlots: slab(ServiceParkSlot.self, bindings),
        servingSlots: slab(ServiceParkSlot.self, bindings),
        queuedSlots: slab(QueuedServiceWaitSlot.self, queued),
        waiterSlots: slab(ServiceWaiterSlot<DirectSwitchCPUHandle<BootstrapCPU>>.self, count * 4),
        activeSlots: slab(ActiveServiceCallSlot<DirectSwitchCPUHandle<BootstrapCPU>>.self, count * 4))!)
    host.rig = self
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
  }

  private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  private func drop(_ header: UnsafePointer<ObjectHeader>) {
    if header.pointee.release() == .destroy { _ = host.channels.pointee.destroy(header) }
  }

  // MARK: What a test reads

  func ran(on cpu: Int) -> [UInt64] {
    gate.lock()
    defer { gate.unlock() }
    return trace[cpu]
  }

  func inheritedClass(of thread: UInt64) -> UInt8? {
    propagation.lock()
    defer { propagation.unlock() }
    return inherited[thread]
  }

  var notified: [UInt32] {
    flags.lock()
    defer { flags.unlock() }
    return notifications
  }

  func parked(_ endpoint: UnsafePointer<ObjectHeader>, on cpu: Int) -> UInt32 {
    host.channels.pointee.withPair(endpoint) { pair in
      services.pointee.parked(endpoint: endpoint, pair: pair, cpu: UInt32(cpu))
    } ?? 0
  }

  /// `count` other services, each with one caller waiting on it: calls made
  /// straight on the space by threads that never run again.
  func bystanders(_ count: Int) -> Bool {
    let cells = slab(HandleCell.self, 4)
    var table = HandleTable(storage: cells, salt: 21)!
    let size = UnsafeMutablePointer<ChannelSize>.allocate(capacity: 1)
    size.initialize(to: ChannelSize())
    storage.append(UnsafeMutableRawPointer(size))
    let request = serviceWire(1, response: false)
    var queued = 0
    for index in 0..<count {
      let slot = host.channels.pointee.create(ownerJob: 1)!
      let end = host.channels.pointee.ends(of: slot).a
      let started = request.withUnsafeBytes { bytes in
        host.channels.pointee.withPair(end) { pair in
          var cpuHandle = DirectSwitchCPUHandle<BootstrapCPU>(state: cpus)
          return services.pointee.startCall(
            pair: &pair, from: .a, caller: UInt64(1_000 + index), deadline: .max,
            message: ServiceMessage(bytes: bytes, names: .init(start: nil, count: 0)),
            output: BlockingCallOutput(
              bytes: .init(start: nil, count: 0), names: .init(start: nil, count: 0), size: size),
            sender: &table, peer: nil, cpu: &cpuHandle, on: 0, now: now(),
            invalidate: { _ in }, retire: { self.drop($0) }, notify: { _ in })
        }
      }
      if case .started(.blocked, _, _)? = started { queued += 1 }
    }
    table.drain { _ in }
    return queued == count
  }

  // MARK: The CPUs. Everything below runs under `gate` unless it says so.

  func runs(_ thread: UInt64) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return cpuOf[thread] != nil
  }

  private func takeWork(_ cpu: Int) -> Bool {
    flags.lock()
    defer { flags.unlock() }
    let had = work[cpu]
    work[cpu] = false
    return had
  }

  private func due(_ cpu: Int) -> Bool {
    flags.lock()
    let pending = work[cpu]
    flags.unlock()
    if pending || !interrupts[cpu].isEmpty { return true }
    return services.pointee.nextDeadline(on: UInt32(cpu)).map { $0 <= now() } ?? false
  }

  /// Drive the exact direct-operation deadline of `thread` on `cpu`. The
  /// receiver token is tried first, as in the production deadline bridge;
  /// when no receive exists the donated call belonging to that exact caller
  /// is expired. The timer evidence is consumed either way: a false answer
  /// means the operation had already completed, never that another caller's
  /// deadline may be substituted.
  private func expireDirectDeadline(_ thread: UInt64, on cpu: Int) {
    var cpuHandle = DirectSwitchCPUHandle<BootstrapCPU>(state: cpus + cpu)
    if services.pointee.withdraw(
      thread: thread, cpu: &cpuHandle, on: UInt32(cpu), now: now(), end: .deadline)
      || services.pointee.expire(
        thread: thread, cpu: &cpuHandle, on: UInt32(cpu), now: now(), end: .deadline)
    {
      directEnds[thread] = .timeout
    }
    directDeadlines.removeValue(forKey: thread)
  }

  /// Take the CPU's pending interrupts. The caller executes on `cpu` or the
  /// CPU is idle.
  private func interrupt(_ cpu: Int) {
    let dueDirect = directDeadlines.filter { entry in
      entry.value.cpu == cpu && entry.value.deadline <= now()
    }.map(\.key).sorted()
    for thread in dueDirect {
      expireDirectDeadline(thread, on: cpu)
    }
    for entry in interrupts[cpu] {
      switch entry {
      case .create(let thread, let qos):
        XCTAssertTrue(cpus[cpu].create(id: thread, qos: qos))
        XCTAssertTrue(cpus[cpu].wake(thread, now: now()))
      case .wake(let thread): _ = cpus[cpu].wake(thread, now: now())
      }
    }
    interrupts[cpu] = []
    if takeWork(cpu) {
      var cpuHandle = DirectSwitchCPUHandle<BootstrapCPU>(state: cpus + cpu)
      services.pointee.runWork(
        cpu: &cpuHandle, on: UInt32(cpu), now: now(), retire: { self.drop($0) },
        notify: { self.notify($0) })
    }
  }

  /// The CPU's thread stopped executing: run what its scheduler state runs,
  /// or the next thread it selects.
  private func dispatch(_ cpu: Int) {
    interrupt(cpu)
    var next = cpus[cpu].running
    if next == 0 { next = cpus[cpu].select(now: now(), yield: true) }
    holder[cpu] = next
    if next != 0, trace[cpu].last != next { trace[cpu].append(next) }
    gate.broadcast()
  }

  /// Wait until `thread` executes on `cpu`. When this direct operation's
  /// deadline passes, the exact receiver or donated caller named by the
  /// operation is ended first. Only then does the idle CPU take unrelated
  /// work; in particular the active-call heap is never allowed to substitute
  /// a different expired caller for the thread whose deadline fired.
  private func waitForCPU(_ thread: UInt64, _ cpu: Int, deadline: UInt64 = .max) -> ServiceResume {
    while holder[cpu] != thread {
      if holder[cpu] == 0 {
        if deadline != .max, now() >= deadline {
          expireDirectDeadline(thread, on: cpu)
          dispatch(cpu)
          continue
        }
        if due(cpu) {
          dispatch(cpu)
          continue
        }
      }
      _ = gate.wait(until: Date(timeIntervalSinceNow: 0.001))
    }
    directDeadlines.removeValue(forKey: thread)
    return directEnds.removeValue(forKey: thread) ?? .resumed
  }

  /// Run `body` as kernel thread `slot + 1` on `cpu`, from the moment the
  /// CPU first runs it until it exits.
  func thread<T>(_ slot: Int, on cpu: Int, qos: UInt8, _ body: @escaping () -> T) -> Running<T> {
    let id = UInt64(slot + 1)
    gate.lock()
    cpuOf[id] = cpu
    propagation.lock()
    base[id] = qos
    propagation.unlock()
    interrupts[cpu].append(.create(id, qos))
    gate.unlock()
    return Running {
      self.gate.lock()
      if self.holder[cpu] == 0 { self.dispatch(cpu) }
      _ = self.waitForCPU(id, cpu)
      self.gate.unlock()
      let value = body()
      self.gate.lock()
      self.interrupt(cpu)
      XCTAssertTrue(self.cpus[cpu].sleepRunning(now: self.now()))
      self.holder[cpu] = 0
      self.dispatch(cpu)
      self.gate.unlock()
      return value
    }
  }

  // MARK: The machine's side

  func onCPU<R>(_ thread: UInt64, deadline: UInt64, _ body: (inout DirectSwitchCPUHandle<BootstrapCPU>, UInt32) -> R)
    -> (R, ServiceResume)
  {
    gate.lock()
    let cpu = cpuOf[thread]!
    precondition(holder[cpu] == thread, "a thread ran kernel code off its CPU")
    // Entering the kernel is a preemption point: a ready thread the
    // scheduler prefers runs first, unless this one runs on a lent context.
    interrupt(cpu)
    if cpus[cpu].charging == thread, cpus[cpu].select(now: now()) != thread {
      holder[cpu] = 0
      dispatch(cpu)
      _ = waitForCPU(thread, cpu)
    }
    gate.unlock()
    // Preemption is off: nothing else touches this CPU's state.
    var handle = DirectSwitchCPUHandle<BootstrapCPU>(state: cpus + cpu)
    let result = body(&handle, UInt32(cpu))
    gate.lock()
    defer { gate.unlock() }
    interrupt(cpu)
    guard cpus[cpu].running != thread else { return (result, .resumed) }
    if deadline != .max { directDeadlines[thread] = (cpu, deadline) }
    holder[cpu] = 0
    dispatch(cpu)
    return (result, waitForCPU(thread, cpu, deadline: deadline))
  }

  func park(_ machine: Host.Machine, _ ticket: SleepTicket) -> WaitEnd {
    let thread = machine.thread
    gate.lock()
    let cpu = cpuOf[thread]!
    interrupt(cpu)
    XCTAssertTrue(cpus[cpu].sleepRunning(now: now()))
    holder[cpu] = 0
    dispatch(cpu)
    gate.unlock()
    let end = host.park(ticket, queue: host.space.pointee.objectWaits)
    gate.lock()
    interrupts[cpu].append(.wake(thread))
    if holder[cpu] == 0 { dispatch(cpu) }
    _ = waitForCPU(thread, cpu)
    gate.unlock()
    return end
  }

  /// Deliver this CPU's timer interrupt in the host model. A busy CPU keeps
  /// its current thread after the exact direct operation has been ended,
  /// just as an interrupt handler does not itself perform a direct switch;
  /// an idle CPU dispatches the work the expiry made runnable.
  func timerInterrupt(on cpu: Int) {
    gate.lock()
    let dueDirect = directDeadlines.filter { entry in
      entry.value.cpu == cpu && entry.value.deadline <= now()
    }.map(\.key).sorted()
    for thread in dueDirect {
      expireDirectDeadline(thread, on: cpu)
    }
    if holder[cpu] == 0 { dispatch(cpu) }
    gate.broadcast()
    gate.unlock()
  }

  /// May run under a channel's lock: it only records the interrupt.
  func notify(_ cpu: UInt32) {
    flags.lock()
    work[Int(cpu)] = true
    notifications.append(cpu)
    flags.unlock()
  }

  func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R {
    propagation.lock()
    defer { propagation.unlock() }
    return body(
      &graph.pointee, { self.base[$0] },
      {
        self.inherited[$0] = $1
        return true
      })
  }
}

extension Host.Machine: ServiceCallMachine {
  typealias CPU = DirectSwitchCPUHandle<BootstrapCPU>
  var thread: UInt64 { UInt64(threadSlot + 1) }
  func onCPU<R>(deadline: UInt64, _ body: (inout DirectSwitchCPUHandle<BootstrapCPU>, UInt32) -> R) -> (R, ServiceResume) {
    host.rig!.onCPU(thread, deadline: deadline, body)
  }
  func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R { host.rig!.withPropagation(body) }
  func notifyService(cpu: UInt32) { host.rig!.notify(cpu) }
}
