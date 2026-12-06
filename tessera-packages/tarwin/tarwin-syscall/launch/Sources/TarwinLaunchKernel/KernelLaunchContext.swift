import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall

/// How the Launcher's calls end.
public enum LaunchServiceOutcome {
  case invalidArgument, invalidHandle, wrongType, accessDenied, notFound, tooManyHandles
}

@_semantics("tarwin.context.any")
private func failure(_ outcome: LaunchServiceOutcome) -> CallResult {
  let code: UInt32
  switch outcome {
  case .invalidArgument: code = 1
  case .invalidHandle: code = 2
  case .wrongType: code = 3
  case .accessDenied: code = 4
  case .notFound: code = 20
  case .tooManyHandles: code = 33
  }
  return CallResult(status: syscallStatus(code, 1))
}

/// The completion kind of `Process.launch` (LibTessera §5.2).
private var launchKind: UInt32 { @_semantics("tarwin.context.any") get { 5 } }
/// The errors the kernel itself answers a launch with (LibTessera §4).
private var tooManyHandles: UInt32 { @_semantics("tarwin.context.any") get { 33 } }
private var internalError: UInt32 { @_semantics("tarwin.context.any") get { 90 } }

/// The startup tags the kernel adds to a request (LibTessera §11.2).
private var launchTag: UInt64 { @_semantics("tarwin.context.any") get { 8 } }
private var jobTag: UInt64 { @_semantics("tarwin.context.any") get { 13 } }
private var executableTag: UInt64 { @_semantics("tarwin.context.any") get { 14 } }

/// The kernel's context for `Process.launch` and for the Launcher's calls of
/// one thread: the native call context of its process, the task space and
/// the kernel's launch space. A kernel registers LibTessera's provider and
/// the Launcher's over it:
///
///     ProcessLaunchCalls(context: KernelLaunchContext(calls: context, tasks: tasks, launches: space))
///     LaunchServiceCalls(context: KernelLaunchContext(calls: context, tasks: tasks, launches: space))
@safe
public struct KernelLaunchContext<M: LaunchCallMachine> {
  public var calls: KernelCallContext<M>
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  public let launches: UnsafeMutablePointer<KernelLaunchSpace>

  /// `tasks` and `launches` are pinned kernel storage that outlives the
  /// call; `tasks` is the space that made the calling process.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, tasks: UnsafeMutablePointer<KernelTaskSpace>,
    launches: UnsafeMutablePointer<KernelLaunchSpace>
  ) {
    self.calls = calls
    unsafe self.tasks = tasks
    unsafe self.launches = launches
  }

  /// Drop the grants in `count` cells from `first`, each as a handle that
  /// was closed.
  // Invariant: The caller holds the record the cells belong to, and each of
  // them holds a grant, which is moved out exactly once.
  mutating func dropCells(_ first: Int, _ count: Int) {
    guard count > 0 else { return }
    let grants = unsafe launches.pointee.grants
    calls.withRead { _, lifecycle in
      for cell in first..<first + count {
        let grant = unsafe (grants.baseAddress! + cell).move()
        let (koid, kind) = unsafe (grant.header.pointee.koid, grant.header.pointee.kind)
        if unsafe grant.drop(retire: { unsafe lifecycle.retire($0) }) {
          lifecycle.lastHandleClosed(koid: koid, kind: kind)
        }
      }
    }
  }

  /// Deliver the completion of `record`; false when there was none to
  /// deliver (the operation was cancelled or the port closed).
  // Invariant: The caller holds `record`.
  mutating func answer(
    _ record: Int, error: UInt32, result0: UInt64 = 0, result1: UInt64 = 0, aux: UInt64 = 0
  ) -> Bool {
    var delivered = false
    if let reservation = unsafe launches.pointee.records[record].reservation.take() {
      var ports = calls.machine.ports()
      reservation.finish(at: calls.machine.monotonic(), ports: &ports) {
        delivered = true
        var packet = PortPacket()
        packet.error = error
        packet.subsystem = error == 0 ? 0 : 1
        packet.result0 = result0
        packet.result1 = result1
        packet.aux = aux
        return packet
      }
    }
    return delivered
  }

  /// End a record whose cells are empty and whose completion is settled:
  /// the parent may launch again and the record is free.
  // Invariant: The caller holds `record`. The parent's header carries the
  // record's reference until it is released here; `discard` therefore runs
  // first, so unlinking the record cannot touch a process state whose last
  // reference has already gone.
  mutating func finish(_ record: Int) {
    let parent = unsafe launches.pointee.records[record].parent
    if let parent = unsafe parent, let state = unsafe tasks.pointee.process(of: parent) {
      unsafe state.pointee.pendingLaunches.subtract(1, ordering: .relaxed)
    }
    unsafe launches.pointee.records[record].parent = nil
    unsafe launches.pointee.records[record].count = 0
    unsafe launches.pointee.discard(record)
    if let parent = unsafe parent {
      calls.withRead { _, lifecycle in
        if unsafe parent.pointee.release() == .destroy { unsafe lifecycle.retire(parent) }
      }
    }
  }

  /// Nil when `name` is a handle of the caller to an object of `kind` with
  /// `need`.
  // Invariant: The read view is the calling process's own.
  mutating func check(_ name: UInt64, kind: UInt32, need: UInt64) -> ProcessLaunchOutcome? {
    calls.withRead { reader, lifecycle -> ProcessLaunchOutcome? in
      switch reader.pinWithinEpoch(name, kind: kind, need: need) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
        return nil
      }
    }
  }

  /// Put a capability to the object `name` names, with the caller's rights
  /// on it, in `cell`, to go to the Launcher under `tag`. The caller keeps
  /// its handle.
  // Invariant: The caller holds the record `cell` belongs to and the cell
  // is empty; it is initialized exactly when nil is returned.
  mutating func carry(
    _ name: UInt64, kind: UInt32, need: UInt64, cell: Int, tag: UInt64
  ) -> ProcessLaunchOutcome? {
    let grants = unsafe launches.pointee.grants
    let words = unsafe launches.pointee.words
    return calls.withRead { reader, lifecycle -> ProcessLaunchOutcome? in
      switch reader.pinWithinEpoch(name, kind: kind, need: need) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        guard let minted = unsafe grant.mintingHandle(retire: { unsafe lifecycle.retire($0) })
        else { return .outOfMemory }
        unsafe (grants.baseAddress! + cell).initialize(to: minted)
        unsafe words[cell * 2] = tag
        return nil
      }
    }
  }

  /// Nil when `name` is the registered `Launch` resource (Tarwin §9.4).
  @_semantics("tarwin.context.any")
  func prove(_ name: UInt64) -> LaunchServiceOutcome? {
    // Invariant: `tasks` and `calls.process` are the pinned spaces this
    // context was made over and `calls.machine` is its machine, the exact
    // contract `KernelTaskContext`'s initializer states.
    let task = unsafe KernelTaskContext(
      tasks: tasks, process: calls.process, thread: 0, machine: calls.machine)
    switch task.proveResource(name, kind: .launch) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .proven: return nil
    }
  }
}

extension KernelLaunchContext: ProcessLaunchContext {
  public var userRange: Range<UInt64> { calls.machine.userRange }

  // Invariant: `destination` is the provider's kernel scratch.
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe calls.readBytes(from: address, into: destination)
  }

  public mutating func preflight(
    executable: UInt64, job: UInt64, port: UInt64
  ) -> ProcessLaunchOutcome? {
    if let refusal = check(
      executable, kind: TarwinKind.node, need: TarwinRights.read | TarwinRights.execute)
    {
      return refusal
    }
    if let refusal = check(port, kind: TarwinKind.port, need: TarwinRights.write) {
      return refusal
    }
    if job != 0, let refusal = check(job, kind: TarwinKind.job, need: TarwinRights.manage) {
      return refusal
    }
    return nil
  }

  /// The order is: the caller's authority (entitlement, job policy); its
  /// share of the pool; a record; capabilities to the executable, the job
  /// and the arguments, which the caller keeps its handles to; and then, in
  /// one step under the caller's table lock, the proof of every startup
  /// handle, the reservation of the completion and the move of the handles
  /// into the record. Until that step nothing of the caller changed; after
  /// it nothing can fail.
  // Invariant: `tasks`, `launches` and the process are the pinned storage
  // the initializers were promised. The record is this call's alone from
  // `allocate` to `enqueue`; a cell is initialized exactly once before the
  // record's count covers it. `initialEntries` and `name` are the
  // provider's kernel scratch, read inside their bounds.
  public mutating func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    let machine = calls.machine
    let process = unsafe calls.process
    let entries = Int(initialCount)
    guard entries <= 256, initialEntries.count == entries * 16, name.count <= 64 else {
      return .invalidArgument
    }
    guard unsafe machine.permitsLaunch(of: process) else { return .notEntitled }
    let task = unsafe KernelTaskContext(
      tasks: tasks, process: process, thread: 0, machine: machine)
    guard !task.callerJobDeniesLaunch() else { return .accessDenied }

    // The port, by its koid: the reservation holds it from the commit on.
    var portKoid: UInt64 = 0
    let refusal = calls.withRead { reader, lifecycle -> ProcessLaunchOutcome? in
      switch reader.pinWithinEpoch(port, kind: TarwinKind.port, need: TarwinRights.write) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        portKoid = unsafe grant.header.pointee.koid
        _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
        return nil
      }
    }
    if let refusal { return refusal }

    let pending = unsafe process.pointee.pendingLaunches.add(1, ordering: .relaxed).newValue
    guard unsafe pending <= launches.pointee.perProcess else {
      unsafe process.pointee.pendingLaunches.subtract(1, ordering: .relaxed)
      return .quotaExceeded
    }
    guard let record = unsafe launches.pointee.allocate() else {
      unsafe process.pointee.pendingLaunches.subtract(1, ordering: .relaxed)
      return .outOfMemory
    }
    let parent = unsafe process.pointee.header
    guard unsafe parent.pointee.retainIfLive() else {
      unsafe process.pointee.pendingLaunches.subtract(1, ordering: .relaxed)
      unsafe launches.pointee.discard(record)
      return .outOfMemory
    }
    unsafe launches.pointee.records[record].parent = parent
    unsafe launches.pointee.records[record].parentState = process

    let base = unsafe launches.pointee.base(record)
    var count = 0
    var failed = carry(
      executable, kind: TarwinKind.node, need: TarwinRights.read | TarwinRights.execute,
      cell: base, tag: executableTag)
    if failed == nil {
      count = 1
      if job != 0 {
        failed = carry(
          job, kind: TarwinKind.job, need: TarwinRights.manage, cell: base + count, tag: jobTag)
        if failed == nil { count += 1 }
      }
    }
    if failed == nil, arguments != 0 {
      failed = carry(
        arguments, kind: TarwinKind.memory, need: TarwinRights.read, cell: base + count,
        tag: launchTag)
      if failed == nil { count += 1 }
    }
    if let failed {
      dropCells(base, count)
      finish(record)
      return failed
    }

    // The startup entries: {tag u32, rights u32, handle u64}.
    let grants = unsafe launches.pointee.grants
    let words = unsafe launches.pointee.words
    let first = base + count
    var names = InlineArray<256, UInt64>(repeating: 0)
    for index in 0..<entries {
      unsafe words[(first + index) * 2] = initialEntries.loadUnaligned(
        fromByteOffset: index * 16, as: UInt64.self
      ).littleEndian
      names[index] = unsafe initialEntries.loadUnaligned(
        fromByteOffset: index * 16 + 8, as: UInt64.self
      ).littleEndian
    }
    var reservation: IoReservation? = nil
    var asked = false
    let owner = unsafe OperationHandle(process: process.pointee.koid, name: executable)
    // A port delivers the completions of one source in the order they were
    // reserved. Launches are independent of each other, so each is its own
    // source: its id, in the half of the number space no koid is in.
    let object = unsafe 1 << 63 | launches.pointee.id(of: record)
    let moved = withUnsafeMutableBytes(of: &names) { raw -> HandleCheck in
      let list = unsafe UnsafeBufferPointer(
        start: raw.baseAddress?.assumingMemoryBound(to: UInt64.self), count: entries)
      return calls.withWriter { table, lifecycle -> HandleCheck in
        unsafe table.moveForLaunch(
          list,
          admit: {
            asked = true
            var ports = machine.ports()
            reservation = IoReservation(
              port: portKoid, object: object, key: key, kind: launchKind, owner: owner,
              ports: &ports)
            return reservation != nil
          },
          invalidate: { lifecycle.invalidate($0) },
          take: { index, grant in
            // The child gets no right outside the mask; `Transfer` stays for
            // the hop through the Launcher, which reads the mask beside it.
            let mask = unsafe words[(first + index) * 2] >> 32
            if mask == 0 {
              unsafe (grants.baseAddress! + first + index).initialize(to: grant)
            } else {
              unsafe (grants.baseAddress! + first + index).initialize(
                to: grant.narrowed(to: mask | TarwinRights.transfer))
            }
          })
      }
    }
    guard case .allowed = moved, let made = reservation.take() else {
      dropCells(base, count)
      finish(record)
      if asked { return .outOfMemory }
      if case .accessDenied = moved { return .accessDenied }
      return .invalidHandle
    }

    unsafe launches.pointee.records[record].reservation = consume made
    unsafe launches.pointee.records[record].parentJob = process.pointee.job
    unsafe launches.pointee.records[record].flags = flags
    unsafe launches.pointee.records[record].stackSize = stackSize
    unsafe launches.pointee.records[record].nameCount = name.count
    for index in 0..<name.count {
      unsafe launches.pointee.records[record].name[index] = name[index]
    }
    unsafe launches.pointee.records[record].count = count + entries
    guard unsafe launches.pointee.enqueue(record) else {
      // Termination claimed the parent while this submission was being
      // built. Nothing was published to the Launcher, but the completion
      // reservation still receives the operation's terminal cancellation.
      dropCells(base, count + entries)
      _ = answer(record, error: 26)
      finish(record)
      return .submitted
    }
    machine.launchRequested()
    return .submitted
  }
}

extension KernelLaunchContext {
  /// Cancel every unanswered launch of the terminating `process`. Each
  /// request receives `Cancelled` when its completion can still be
  /// delivered, its startup capabilities close as handles that
  /// never reached a child, its pending-launch count is repaid and its
  /// parent reference is released. Requests the Launcher has already taken
  /// carry no startup capabilities, but their reservations and parent
  /// references are settled the same way; a later `Launch.complete` for one
  /// of them is `NotFound` because cancellation won the ownership race.
  ///
  /// The walk visits only the terminating process's own unanswered chain.
  /// A record being delivered or answered is not cancellation's to touch;
  /// such a record is finished by the call that owns it. Every record
  /// cancellation can own is finished here before the walk continues, so the
  /// cost is the parent's unanswered operations and never grows with launch
  /// traffic belonging to other processes. The return is how many records
  /// this call itself settled.
  // Invariant: `cancelOne` makes this call the record's sole owner. A queued
  // record still owns `count` grants, moved out and dropped exactly once; a
  // taken record's grants already moved to the Launcher. `answer` consumes
  // the reservation at most once and `finish` releases the parent reference
  // exactly once.
  public mutating func cancelLaunches(
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> Int {
    let parent = unsafe process.pointee.header
    // Publish termination before the walk. A record momentarily owned by
    // `Launch.next` checks this bit when it tries to re-enter the queue or
    // the taken list, so the walk cannot pass it and then leave it published
    // behind a dead parent. The termination edge already holds the pinned
    // process state, so cancellation does not rediscover it through an object
    // lookup that could only fail by violating the task space's invariant.
    unsafe process.pointee.launchTermination.store(1, ordering: .releasing)
    var settled = 0
    while let cancelled = unsafe launches.pointee.cancelOne(
      parent: parent, state: process
    ) {
      let record = cancelled.record
      if cancelled.queued {
        let base = unsafe launches.pointee.base(record)
        dropCells(base, unsafe launches.pointee.records[record].count)
      }
      _ = answer(record, error: 26)
      finish(record)
      settled += 1
    }
    return settled
  }

  /// `Launch.next`: take the oldest waiting request. Its handles enter the
  /// caller's table and the request is written to `out`: 128 bytes (the id
  /// the answer names it by; the koids of the launching process and of its
  /// job; the launch flags in the low half of a word and the entry count in
  /// the high half; the stack size; the name's length and, from offset 48,
  /// its 64 bytes) and then one 16-byte `StartupEntry` for each handle: the
  /// executable (tag 14), the job and the arguments when the parent named
  /// them (tags 13 and 8), and the parent's own entries in its order, each
  /// with the rights mask the child's handle is to be narrowed to. The first
  /// result is the bytes written, zero when no request waits.
  // Invariant: The record is this call's alone from `dequeue` until it is
  // put back, delivered or finished. Each of its cells holds a grant, which
  // is moved into the table exactly once; the words read and written are
  // the record's own.
  public mutating func next(launch: UInt64, out: UInt64, capacity: UInt64) -> CallResult {
    if let refusal = prove(launch) { return failure(refusal) }
    let range = calls.machine.userRange
    guard capacity >= UInt64(KernelLaunchSpace.maximumRequestBytes),
      userBufferInRange(out, capacity, range.lowerBound, range.upperBound)
    else { return failure(.invalidArgument) }
    guard let record = unsafe launches.pointee.dequeue() else { return CallResult() }
    let grants = unsafe launches.pointee.grants
    let words = unsafe launches.pointee.words
    let base = unsafe launches.pointee.base(record)
    let count = unsafe launches.pointee.records[record].count

    let room = calls.withWriter { table, lifecycle -> Bool in
      guard table.freeCount >= count else { return false }
      for index in 0..<count {
        switch unsafe table.installMoved((grants.baseAddress! + base + index).move()) {
        case .installed(let name): unsafe words[(base + index) * 2 + 1] = name
        case .limit(let grant):
          // The room was counted under this lock.
          unsafe words[(base + index) * 2 + 1] = 0
          _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
        }
      }
      return true
    }
    guard room else {
      if unsafe launches.pointee.enqueue(record, first: true) {
        return failure(.tooManyHandles)
      }
      // Termination won while the request was being delivered. The grants
      // never moved into the Launcher's full table, so close them with the
      // rest of the cancelled launch instead of requeueing them forever.
      dropCells(base, count)
      _ = answer(record, error: 26)
      finish(record)
      return failure(.tooManyHandles)
    }

    var header = InlineArray<16, UInt64>(repeating: 0)
    header[0] = unsafe launches.pointee.id(of: record)
    if let parent = unsafe launches.pointee.records[record].parent {
      header[1] = unsafe parent.pointee.koid
    }
    header[2] = unsafe launches.pointee.records[record].parentJob
    header[3] = unsafe UInt64(launches.pointee.records[record].flags) | UInt64(count) << 32
    header[4] = unsafe launches.pointee.records[record].stackSize
    let nameCount = unsafe launches.pointee.records[record].nameCount
    header[5] = UInt64(nameCount)
    for index in 0..<nameCount {
      header[6 + index / 8] |=
        unsafe UInt64(launches.pointee.records[record].name[index]) << UInt64(8 * (index % 8))
    }
    for index in header.indices { header[index] = header[index].littleEndian }
    var written = withUnsafeBytes(of: &header) { raw in
      unsafe calls.writeBytes(to: out, from: raw)
    }
    if written {
      let entries = unsafe UnsafeMutableBufferPointer(
        rebasing: words[base * 2..<(base + count) * 2])
      written = unsafe calls.writeBytes(to: out + 128, from: UnsafeRawBufferPointer(entries))
    }
    guard written else {
      // The Launcher's memory refused the request: it cannot answer what it
      // never saw, so the handles close and the launch fails.
      calls.withWriter { table, lifecycle in
        for index in 0..<count {
          let closed = unsafe table.closeDetailed(
            words[(base + index) * 2 + 1], invalidate: { lifecycle.invalidate($0) },
            retire: { unsafe lifecycle.retire($0) })
          if closed.lastHandle { lifecycle.lastHandleClosed(koid: closed.koid, kind: closed.kind) }
        }
      }
      _ = answer(record, error: internalError)
      finish(record)
      return failure(.invalidArgument)
    }
    if unsafe !launches.pointee.delivered(record) {
      // The bytes reached the Launcher but termination won the state
      // publication race. The request's completion is therefore Cancelled
      // and a later answer to its id is NotFound; the handle grants are
      // already the Launcher's table entries and were closed above if the
      // bytes could not be written.
      _ = answer(record, error: 26)
      finish(record)
    }
    return CallResult(first: UInt64(128 + count * 16))
  }

  /// `Launch.complete`: answer the request `id`. With `status` zero the
  /// launch succeeded: `process` and `channel` (the parent's end of the
  /// private channel) leave the caller's table for the parent's, the
  /// process handle with Wait, Inspect, Manage and Duplicate, and the
  /// parent's completion carries their names and the child's id (LibTessera
  /// §11.2). Otherwise `status` is the error the parent's completion
  /// carries and the two handles are zero. With `id` zero and an error,
  /// every request the caller's resource took and has not answered fails
  /// with it (a Launcher starting again after a crash). The first result is
  /// one when the parent received the answer and zero when it did not (it
  /// cancelled, closed its port, ended, or has no room for the two
  /// handles), or, for id zero, the number of requests failed.
  // Invariant: The record is this call's alone from `claim` until it is put
  // back or finished. Its first two cells are empty when it is claimed (the
  // Launcher took what they held) and are initialized by the move and
  // emptied by the installation or the drop, each exactly once.
  public mutating func complete(
    launch: UInt64, id: UInt64, status: UInt64, process: UInt64, channel: UInt64
  ) -> CallResult {
    if let refusal = prove(launch) { return failure(refusal) }
    guard status >> 32 == 0 else { return failure(.invalidArgument) }
    let error = UInt32(truncatingIfNeeded: status)
    if error != 0 {
      guard process == 0, channel == 0 else { return failure(.invalidArgument) }
      if id == 0 {
        var failed: UInt64 = 0
        while let record = unsafe launches.pointee.claim(0) {
          _ = answer(record, error: error)
          finish(record)
          failed += 1
        }
        return CallResult(first: failed)
      }
      guard let record = unsafe launches.pointee.claim(id) else { return failure(.notFound) }
      let delivered = answer(record, error: error)
      finish(record)
      return CallResult(first: delivered ? 1 : 0)
    }
    guard id != 0 else { return failure(.invalidArgument) }

    for index in 0..<2 {
      let (name, kind) =
        index == 0 ? (process, TarwinKind.process) : (channel, TarwinKind.channel)
      switch check(name, kind: kind, need: TarwinRights.transfer) {
      case nil: break
      case .wrongType: return failure(.wrongType)
      case .accessDenied: return failure(.accessDenied)
      default: return failure(.invalidHandle)
      }
    }
    guard let record = unsafe launches.pointee.claim(id) else { return failure(.notFound) }
    let machine = calls.machine
    let grants = unsafe launches.pointee.grants
    let base = unsafe launches.pointee.base(record)
    var names: InlineArray<2, UInt64> = [process, channel]
    let moved = withUnsafeMutableBytes(of: &names) { raw -> HandleCheck in
      let list = unsafe UnsafeBufferPointer(
        start: raw.baseAddress?.assumingMemoryBound(to: UInt64.self), count: 2)
      return calls.withWriter { table, lifecycle -> HandleCheck in
        unsafe table.moveForLaunch(
          list, invalidate: { lifecycle.invalidate($0) },
          take: { index, grant in
            unsafe (grants.baseAddress! + base + index).initialize(to: grant)
          })
      }
    }
    guard case .allowed = moved else {
      // Nothing moved. Normally the request is still the Launcher's to
      // answer; if termination won the publication race, settle it instead
      // of putting it back into the taken list behind a dead parent.
      if unsafe !launches.pointee.delivered(record) {
        _ = answer(record, error: 26)
        finish(record)
      }
      if case .accessDenied = moved { return failure(.accessDenied) }
      return failure(.invalidHandle)
    }
    // The names were proved before the claim; one replaced since then by
    // another thread of the Launcher names something else. What it named
    // is closed, as a moved handle is, and the request stays the
    // Launcher's to answer: its parent is not failed for it.
    guard unsafe grants[base].header.pointee.kind == TarwinKind.process,
      unsafe grants[base + 1].header.pointee.kind == TarwinKind.channel
    else {
      dropCells(base, 2)
      if unsafe !launches.pointee.delivered(record) {
        _ = answer(record, error: 26)
        finish(record)
      }
      return failure(.wrongType)
    }
    let child = unsafe grants[base].header.pointee.koid
    let space = unsafe calls.space
    let rights =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.duplicate

    var parent: UnsafeMutablePointer<ProcessCallState>? = nil
    if let header = unsafe launches.pointee.records[record].parent {
      unsafe parent = unsafe tasks.pointee.process(of: header)
    }
    var installed: (process: UInt64, channel: UInt64)? = nil
    // Whether an installation attempt moved the grants out of their launch
    // cells. The distinction matters on a failure: unattempted cells still
    // hold grants and are dropped as such, while a partial attempt owns and
    // rolls back every grant it moved. A parent must never retain one of the
    // two handles when the answer carries neither.
    var movedOut = false
    if let parent = unsafe parent {
      let placement = unsafe parent.pointee.withLiveTable(space: space, machine: machine) {
        table, lifecycle -> (attempted: Bool, placed: (process: UInt64, channel: UInt64)?) in
        guard table.freeCount >= 2 else { return (false, nil) }
        let processName: UInt64
        switch unsafe table.installMoved((grants.baseAddress! + base).move().narrowed(to: rights)) {
        case .installed(let name): processName = name
        case .limit(let grant):
          _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
          return (true, nil)
        }
        switch unsafe table.installMoved((grants.baseAddress! + base + 1).move()) {
        case .installed(let channelName):
          return (true, (processName, channelName))
        case .limit(let grant):
          _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
          let closed = unsafe table.closeDetailed(
            processName, invalidate: { lifecycle.invalidate($0) },
            retire: { unsafe lifecycle.retire($0) })
          if closed.lastHandle { lifecycle.lastHandleClosed(koid: closed.koid, kind: closed.kind) }
          return (true, nil)
        }
      }
      if let placement {
        movedOut = placement.attempted
        installed = placement.placed
      }
    }
    guard let installed, let parent = unsafe parent else {
      // The parent ended or its table is full: nobody is left to hold them.
      // Grants that never reached an installation attempt are still in the
      // record's cells; grants that did were consumed or rolled back there.
      if !movedOut { dropCells(base, 2) }
      _ = answer(record, error: tooManyHandles)
      finish(record)
      return CallResult()
    }
    let delivered = answer(
      record, error: 0, result0: installed.process, result1: installed.channel, aux: child)
    if !delivered {
      // A cancelled launch names nothing in its caller's table.
      _ = unsafe parent.pointee.withLiveTable(space: space, machine: machine) { table, lifecycle in
        for index in 0..<2 {
          let name = index == 0 ? installed.process : installed.channel
          let closed = unsafe table.closeDetailed(
            name, invalidate: { lifecycle.invalidate($0) },
            retire: { unsafe lifecycle.retire($0) })
          if closed.lastHandle { lifecycle.lastHandleClosed(koid: closed.koid, kind: closed.kind) }
        }
      }
    }
    finish(record)
    return CallResult(first: delivered ? 1 : 0)
  }
}

/// The Launcher's calls (`tarwin-syscall/extensions.txt`, the bank at
/// 0x10600), authorized by its `Launch` resource.
public struct LaunchServiceCalls<M: LaunchCallMachine>: CallProvider {
  public var context: KernelLaunchContext<M>
  public init(context: KernelLaunchContext<M>) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.launchNext: return 3
    case TarwinCall.launchComplete: return 5
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else {
      return CallResult(status: syscallStatus(10, 1))
    }
    guard words.count == Int(count) else { return failure(.invalidArgument) }
    if number == TarwinCall.launchNext {
      return unsafe context.next(launch: words[0], out: words[1], capacity: words[2])
    }
    return unsafe context.complete(
      launch: words[0], id: words[1], status: words[2], process: words[3], channel: words[4])
  }
}
