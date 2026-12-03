import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// What `ThreadSpawnMachine.reserveThreadRegion` found.
public enum ThreadRegion: Equatable {
  /// The lowest address of the reservation: the first byte of the guard.
  case reserved(base: UInt64)
  /// The address space has no room for a reservation of that size.
  case invalidArgument
  /// No memory, or the job's memory limit refuses the stack.
  case outOfMemory
}

/// What the fused `Thread.spawn` needs beyond `CallMachine`: the address
/// space's side of a stack the kernel builds (LibTessera 7.3, Tarwin §11.3
/// rule 1). `KernelTaskContext` conforms to `ThreadSpawnContext` over a
/// machine that has it.
public protocol ThreadSpawnMachine: CallMachine {
  /// The size of a user page of the calling process, a power of two.
  var pageBytes: UInt64 { get }
  /// The stack a thread is given when its options ask for none: the
  /// `defaultStackSize` that `System.info(.Limits)` reports.
  var defaultStackBytes: UInt64 { get }
  /// Reserve `guardBytes + stackBytes + controlBytes` of the address space of
  /// `process` for `thread`, all three multiples of `pageBytes`. From the
  /// bottom: the guard, which is never mapped; the stack, zero-filled
  /// anonymous memory mapped read and write and charged to the process; the
  /// thread control block's pages, mapped the same way. The reservation is
  /// the thread's as its shadow stack is: the machine releases it once the
  /// thread has stopped and nothing uses its stacks. No lock of the call
  /// layer is held; this may sleep.
  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion
  /// `thread` was not created: release its reservation. `discardThread`
  /// does not. No lock of the call layer is held.
  func releaseThreadRegion(for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
}

/// The reservation of a thread the kernel builds the stack of, in bytes.
struct ThreadRegionLayout: Equatable {
  let guardBytes: UInt64
  let stackBytes: UInt64
  let controlBytes: UInt64

  /// A zero stack size is `defaultStack`. Both sizes are rounded up to
  /// pages; the guard is never less than Tarwin §11.3's minimum. Nil when a
  /// size cannot be rounded or the three do not fit in the address space
  /// `range` covers.
  @_semantics("tarwin.context.any")
  init?(
    stackSize: UInt64, guardSize: UInt64, page: UInt64, defaultStack: UInt64, range: Range<UInt64>
  ) {
    guard page != 0, page & (page - 1) == 0 else { return nil }
    func round(_ value: UInt64) -> UInt64? {
      value <= UInt64.max - (page - 1) ? (value + page - 1) & ~(page - 1) : nil
    }
    guard let stack = round(stackSize == 0 ? defaultStack : stackSize), stack != 0,
      let asked = round(guardSize), let floor = round(ThreadLaunch.minimumGuardBytes)
    else { return nil }
    let lowest = asked > floor ? asked : floor
    let room = range.upperBound - range.lowerBound
    guard lowest <= room, stack <= room - lowest, page <= room - lowest - stack else { return nil }
    guardBytes = lowest
    stackBytes = stack
    controlBytes = page
  }
}

extension KernelTaskContext: ThreadSpawnContext where M: ThreadSpawnMachine {
  // Invariant: `destination` is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  /// The fused `Thread.spawn`: the kernel reserves the guard, the stack and
  /// a zeroed thread control block, and the thread is admitted, named by its
  /// handle (unless detached) and runnable in one step. A class above the
  /// job's ceiling is `denied`, as for `Thread.setQos`; the realtime class
  /// needs the entitlement, and a thread that is only now being made holds
  /// no reservation to run it under, so an entitled caller is answered
  /// `unsupported` and uses `Thread.setRealtime` on the thread it spawned.
  /// Whatever was made for a thread that is not spawned is released before
  /// this returns.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the thread space is the one bound to `tasks`. The minted
  // header is this call's until `admit` publishes it, and `name` is the
  // provider's kernel scratch for the length of the call.
  public mutating func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome {
    let machine = self.machine
    let process = unsafe self.process
    guard let narrow = UInt8(exactly: qos), narrow <= 5,
      let layout = ThreadRegionLayout(
        stackSize: stackSize, guardSize: guardSize, page: machine.pageBytes,
        defaultStack: machine.defaultStackBytes, range: machine.userRange)
    else { return .invalidArgument }
    // The ceiling before the entitlement, and both before anything is made.
    let refusal: ThreadSpawnOutcome? = withCallerLocked { execution, tree in
      guard let limits = tree.policy(execution.job) else { return .invalidArgument }
      guard narrow <= limits.maxQos else { return .denied }
      guard narrow == 5 else { return nil }
      return execution.permitsEntitlement(TarwinEntitlement.schedulingRealtime, tree: tree)
        ? .unsupported : .notEntitled
    }
    if let refusal { return refusal }
    guard let threads = unsafe tasks.pointee.threads,
      let slot = unsafe threads.pointee.mint(for: process)
    else { return .outOfMemory }
    let header = unsafe threads.pointee.header(slot)
    let koid = unsafe header.pointee.koid
    unsafe header.pointee.setDiagnosticName(name)
    let base: UInt64
    switch unsafe machine.reserveThreadRegion(
      for: koid, guardBytes: layout.guardBytes, stackBytes: layout.stackBytes,
      controlBytes: layout.controlBytes, of: process)
    {
    case .reserved(let lowest): base = lowest
    case .invalidArgument:
      unsafe threads.pointee.unmint(slot)
      return .invalidArgument
    case .outOfMemory:
      unsafe threads.pointee.unmint(slot)
      return .outOfMemory
    }
    // The layout fits the user range, so a base inside it cannot overflow.
    let stackBase = base &+ layout.guardBytes
    guard
      let launch = ThreadLaunch(
        entry: entry, argument: argument, stackBase: stackBase, stackSize: layout.stackBytes,
        threadControlBlock: stackBase &+ layout.stackBytes)
    else {
      unsafe machine.releaseThreadRegion(for: koid, of: process)
      unsafe threads.pointee.unmint(slot)
      return .invalidArgument
    }
    switch admit(slot, launch: launch, qos: narrow, handle: !detached, start: true) {
    case .created(let handle): return .spawned(handle)
    case .invalidArgument:
      unsafe machine.releaseThreadRegion(for: koid, of: process)
      return .invalidArgument
    case .outOfMemory:
      unsafe machine.releaseThreadRegion(for: koid, of: process)
      return .outOfMemory
    case .quotaExceeded:
      unsafe machine.releaseThreadRegion(for: koid, of: process)
      return .quotaExceeded
    case .badState:
      // The process began to exit: it takes no new thread.
      unsafe machine.releaseThreadRegion(for: koid, of: process)
      return .badState
    }
  }
}
