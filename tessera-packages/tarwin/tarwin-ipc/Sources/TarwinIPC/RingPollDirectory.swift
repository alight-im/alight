/// Fixed storage for one process that owns ring ports or holds a dedicated
/// polling CPU.
public struct RingPollProcessSlot {
  var process: UInt64 = 0
  /// The CPU dedicated to polling this process's rings, or -1.
  var cpu: Int32 = -1
  /// The grant was revoked; the CPU is handing the polled rings back.
  var retiring = false
  /// The port the CPU visits next. The ports form a circular list.
  var cursor = -1
  var ports: UInt32 = 0
  /// Ports whose rings are in the polled state.
  var polled: UInt32 = 0
  /// Consecutive polling turns that consumed nothing.
  var quiet: UInt32 = 0
  /// Bucket heads live in every slot, including occupied ones; the chain
  /// links only occupied slots.
  var head = -1, prev = -1, next = -1
  var nextFree = -1

  public init() {}
}

/// Fixed storage for one ring port, linked into its owner's circular list.
public struct RingPollPortSlot {
  var port: UInt64 = 0
  var owner = -1
  var polled = false
  var before = -1, after = -1
  var head = -1, prev = -1, next = -1
  var nextFree = -1

  public init() {}
}

/// The outcome of dedicating one CPU to one process's ring ports. One CPU
/// serves one process and one process holds one CPU, so the busy cases
/// report which half of the pairing is unavailable; `full` means the
/// fixed directory storage is exhausted.
public enum RingPollGrant: Equatable {
  /// The CPU is now dedicated to the process's rings.
  case granted
  /// The process already holds exactly this CPU.
  case unchanged
  /// The CPU polls for another process, or is still handing one's rings back.
  case cpuBusy
  /// The process holds another CPU, or its revoked one is not released yet.
  case processBusy
  case full, invalid
}

/// The outcome of taking a polling grant back. Rings in the polled state
/// are handed back to notifications by the CPU's next passes before the
/// CPU is free, so `retiring` means the grant is ending but the CPU is not
/// yet released; `released` means no ring was in the polled state and the
/// CPU is free at once.
public enum RingPollRevocation: Equatable {
  case notGranted
  /// No ring was in the polled state; the CPU is free.
  case released(cpu: UInt32)
  /// The CPU stays dedicated until its passes have handed every polled ring
  /// back to notifications.
  case retiring(cpu: UInt32)
}

/// The outcome of enrolling one ring port under its owner process when
/// the port is created. `duplicate` means the port is already enrolled;
/// `full` means the fixed directory storage is exhausted, which the port
/// creation path treats as a refusal of the ring port itself.
public enum RingPollEnrollment: Equatable {
  case enrolled, duplicate, full, invalid
}

/// The outcome of withdrawing one ring port from the directory, as its
/// destruction does. The carried CPU is the one this withdrawal freed —
/// the port was the last polled ring of a revoked grant — or nil when no
/// CPU was waiting on this port.
public enum RingPollWithdrawal: Equatable {
  case notEnrolled
  /// `released` is the CPU this withdrawal freed: the port was the last
  /// polled ring of a revoked grant.
  case withdrawn(released: UInt32?)
}

/// What a dedicated CPU does next.
public enum RingPollStep: Equatable {
  /// No process holds this CPU.
  case unassigned
  /// The process holds the CPU but owns no ring port.
  case empty
  /// Run a polling turn on this port.
  case poll(port: UInt64, process: UInt64)
  /// Hand this port back to notifications (`stopPolling`). When this was
  /// the revoked grant's last polled ring the CPU is already free, and its
  /// next step is `.unassigned`.
  case retire(port: UInt64, process: UInt64)
}

/// Whether a polling pass is making progress. `quiet` means a whole round
/// of the process's ports consumed nothing, which is the loop's one signal
/// to relax the CPU; it never means the CPU may sleep, because the busy
/// state of a polled ring arms no notification to wake it.
public enum RingPollPace: Equatable {
  /// Something was consumed since the last full round of the ports.
  case busy
  /// A whole round of the process's ports consumed nothing.
  case quiet
}

/// Which ring ports a dedicated polling CPU consumes continuously (Tarwin
/// section 10.5 rule 2).
///
/// Every ring port is recorded under its owner process when it is created,
/// whether or not the process holds a CPU, so a grant that arrives later
/// covers the ports that already exist. A grant dedicates one CPU to one
/// process. The CPU asks `step` for its next port, runs the turn outside this
/// directory's lock and reports it with `finished`; ports are visited round
/// robin, so one busy ring cannot keep the others waiting.
///
/// A polled ring never asks its process for a notification. Revoking a grant
/// therefore does not free the CPU at once: its next steps are `.retire`
/// until every polled ring has had the ordinary turn that restores
/// notifications.
///
/// Every operation costs the same whatever the number of processes and ports:
/// both tables are found through hash chains kept in the slots, the CPU index
/// is direct, and a step moves one link along a list. The caller serializes
/// all operations (one lock; it is never held across a ring turn).
public struct RingPollDirectory: ~Copyable {
  private let processes: IPCPinnedSlab<RingPollProcessSlot>
  private let ports: IPCPinnedSlab<RingPollPortSlot>
  /// CPU index → process slot, or -1.
  private let cpus: IPCPinnedSlab<Int32>
  private var freeProcess = -1
  private var freePort = -1
  public private(set) var portCount = 0
  public private(set) var grantCount = 0

  // Invariant: the three buffers are pinned storage that outlives this
  // directory and is never touched outside it; every element is initialized
  // here before a slab can reach it.
  public init?(
    processes: UnsafeMutableBufferPointer<RingPollProcessSlot>,
    ports: UnsafeMutableBufferPointer<RingPollPortSlot>,
    cpus: UnsafeMutableBufferPointer<Int32>
  ) {
    guard processes.count != 0, ports.count != 0, cpus.count != 0,
      processes.count <= Int(Int32.max)
    else { return nil }
    unsafe self.processes = IPCPinnedSlab(processes)
    unsafe self.ports = IPCPinnedSlab(ports)
    unsafe self.cpus = IPCPinnedSlab(cpus)
    for index in processes.indices {
      unsafe processes[index] = RingPollProcessSlot()
      unsafe processes[index].nextFree = index + 1 == processes.count ? -1 : index + 1
    }
    for index in ports.indices {
      unsafe ports[index] = RingPollPortSlot()
      unsafe ports[index].nextFree = index + 1 == ports.count ? -1 : index + 1
    }
    for index in cpus.indices { unsafe cpus[index] = -1 }
    freeProcess = 0
    freePort = 0
  }

  // MARK: Lookup

  private func processIndex(_ process: UInt64) -> Int? {
    var index = processes[fixedBucket(process, slots: processes.count)].head
    while index >= 0 {
      if processes[index].process == process { return index }
      index = processes[index].next
    }
    return nil
  }

  private func portIndex(_ port: UInt64) -> Int? {
    var index = ports[fixedBucket(port, slots: ports.count)].head
    while index >= 0 {
      if ports[index].port == port { return index }
      index = ports[index].next
    }
    return nil
  }

  private mutating func takeProcess(_ process: UInt64) -> Int? {
    let index = freeProcess
    guard index >= 0 else { return nil }
    freeProcess = processes[index].nextFree
    // The slot's bucket head belongs to the bucket, not to the entry.
    let head = processes[index].head
    processes[index] = RingPollProcessSlot()
    processes[index].head = head
    processes[index].process = process
    let bucket = fixedBucket(process, slots: processes.count)
    let first = processes[bucket].head
    processes[index].next = first
    if first >= 0 { processes[first].prev = index }
    processes[bucket].head = index
    return index
  }

  /// Free a process entry that holds neither a CPU nor a port.
  private mutating func dropProcessIfUnused(_ index: Int) {
    guard processes[index].ports == 0, processes[index].cpu < 0 else { return }
    let previous = processes[index].prev
    let following = processes[index].next
    if previous >= 0 {
      processes[previous].next = following
    } else {
      processes[fixedBucket(processes[index].process, slots: processes.count)].head = following
    }
    if following >= 0 { processes[following].prev = previous }
    processes[index].process = 0
    processes[index].prev = -1
    processes[index].next = -1
    processes[index].nextFree = freeProcess
    freeProcess = index
  }

  private mutating func release(_ index: Int) -> UInt32 {
    let cpu = processes[index].cpu
    cpus[Int(cpu)] = -1
    processes[index].cpu = -1
    processes[index].retiring = false
    processes[index].quiet = 0
    grantCount -= 1
    dropProcessIfUnused(index)
    return UInt32(cpu)
  }

  // MARK: Grants

  /// Dedicate `cpu` to polling the rings of `process`. Only the composer
  /// that applies the Power resource's policy calls this (system services
  /// only); the directory enforces that a CPU serves one process and a
  /// process holds one CPU.
  public mutating func grant(process: UInt64, cpu: UInt32) -> RingPollGrant {
    guard process != 0, Int(cpu) < cpus.count else { return .invalid }
    let existing = processIndex(process)
    if let existing, processes[existing].cpu >= 0 {
      if processes[existing].retiring { return .processBusy }
      return processes[existing].cpu == Int32(cpu) ? .unchanged : .processBusy
    }
    guard cpus[Int(cpu)] < 0 else { return .cpuBusy }
    guard let index = existing ?? takeProcess(process) else { return .full }
    processes[index].cpu = Int32(cpu)
    processes[index].retiring = false
    processes[index].quiet = 0
    cpus[Int(cpu)] = Int32(index)
    grantCount += 1
    return .granted
  }

  /// Withdraw the process's polling CPU: Power policy changed, the CPU is
  /// going offline, or the process exited.
  public mutating func revoke(process: UInt64) -> RingPollRevocation {
    guard let index = processIndex(process), processes[index].cpu >= 0 else { return .notGranted }
    let cpu = UInt32(processes[index].cpu)
    if processes[index].polled == 0 { return .released(cpu: release(index)) }
    processes[index].retiring = true
    return .retiring(cpu: cpu)
  }

  /// The process a CPU polls for, if any.
  public func process(on cpu: UInt32) -> UInt64? {
    guard Int(cpu) < cpus.count, cpus[Int(cpu)] >= 0 else { return nil }
    return processes[Int(cpus[Int(cpu)])].process
  }

  /// The CPU that polls a process's rings, unless its grant is being revoked.
  public func pollingCPU(of process: UInt64) -> UInt32? {
    guard let index = processIndex(process), processes[index].cpu >= 0,
      !processes[index].retiring
    else { return nil }
    return UInt32(processes[index].cpu)
  }

  // MARK: Ports

  /// Record a ring port under its owner when the port is created.
  public mutating func enroll(port: UInt64, process: UInt64) -> RingPollEnrollment {
    guard port != 0, process != 0 else { return .invalid }
    guard portIndex(port) == nil else { return .duplicate }
    guard freePort >= 0 else { return .full }
    guard let owner = processIndex(process) ?? takeProcess(process) else { return .full }
    let index = freePort
    freePort = ports[index].nextFree
    let head = ports[index].head
    ports[index] = RingPollPortSlot()
    ports[index].head = head
    ports[index].port = port
    ports[index].owner = owner
    let bucket = fixedBucket(port, slots: ports.count)
    let first = ports[bucket].head
    ports[index].next = first
    if first >= 0 { ports[first].prev = index }
    ports[bucket].head = index
    // Insert behind the cursor: the new port is visited after every port
    // that was already waiting for its turn.
    let cursor = processes[owner].cursor
    if cursor < 0 {
      ports[index].before = index
      ports[index].after = index
      processes[owner].cursor = index
    } else {
      let last = ports[cursor].before
      ports[index].before = last
      ports[index].after = cursor
      ports[last].after = index
      ports[cursor].before = index
    }
    processes[owner].ports += 1
    // A new ring may hold work: the round that found nothing is void.
    processes[owner].quiet = 0
    portCount += 1
    return .enrolled
  }

  /// Remove a ring port when it is closed, or when a turn found its rings
  /// unusable.
  public mutating func withdraw(port: UInt64) -> RingPollWithdrawal {
    guard let index = portIndex(port) else { return .notEnrolled }
    let owner = ports[index].owner
    let previous = ports[index].prev
    let following = ports[index].next
    if previous >= 0 {
      ports[previous].next = following
    } else {
      ports[fixedBucket(port, slots: ports.count)].head = following
    }
    if following >= 0 { ports[following].prev = previous }
    if ports[index].after == index {
      processes[owner].cursor = -1
    } else {
      let before = ports[index].before
      let after = ports[index].after
      ports[before].after = after
      ports[after].before = before
      if processes[owner].cursor == index { processes[owner].cursor = after }
    }
    processes[owner].ports -= 1
    var released: UInt32?
    if ports[index].polled {
      processes[owner].polled -= 1
      if processes[owner].retiring, processes[owner].polled == 0 { released = release(owner) }
    }
    ports[index].port = 0
    ports[index].owner = -1
    ports[index].polled = false
    ports[index].prev = -1
    ports[index].next = -1
    ports[index].nextFree = freePort
    freePort = index
    portCount -= 1
    if released == nil { dropProcessIfUnused(owner) }
    return .withdrawn(released: released)
  }

  /// Whether a port's rings are in the polled state, by this directory's
  /// account.
  public func isPolled(port: UInt64) -> Bool {
    guard let index = portIndex(port) else { return false }
    return ports[index].polled
  }

  // MARK: The dedicated CPU

  /// The next thing `cpu` does. Only that CPU calls this, and it reports a
  /// `.poll` with `finished` before asking again.
  public mutating func step(cpu: UInt32) -> RingPollStep {
    guard Int(cpu) < cpus.count, cpus[Int(cpu)] >= 0 else { return .unassigned }
    let owner = Int(cpus[Int(cpu)])
    let process = processes[owner].process
    if processes[owner].retiring {
      // release() runs as soon as the count reaches zero, so a retiring
      // process always has a cursor here.
      let index = processes[owner].cursor
      processes[owner].cursor = ports[index].after
      if ports[index].polled {
        ports[index].polled = false
        processes[owner].polled -= 1
      }
      let port = ports[index].port
      if processes[owner].polled == 0 {
        // The caller still runs this last port's ordinary turn; the CPU
        // itself is free from here on.
        _ = release(owner)
      }
      return .retire(port: port, process: process)
    }
    let index = processes[owner].cursor
    guard index >= 0 else { return .empty }
    processes[owner].cursor = ports[index].after
    if !ports[index].polled {
      ports[index].polled = true
      processes[owner].polled += 1
    }
    return .poll(port: ports[index].port, process: process)
  }

  /// Report the polling turn `step` asked for. `.quiet` after a whole round
  /// of the process's ports consumed nothing: the CPU may relax before its
  /// next round (it keeps polling; it does not wait for a notification).
  public mutating func finished(cpu: UInt32, consumed: UInt32) -> RingPollPace {
    guard Int(cpu) < cpus.count, cpus[Int(cpu)] >= 0 else { return .quiet }
    let owner = Int(cpus[Int(cpu)])
    if consumed != 0 {
      processes[owner].quiet = 0
      return .busy
    }
    if processes[owner].quiet < processes[owner].ports { processes[owner].quiet += 1 }
    return processes[owner].quiet >= processes[owner].ports ? .quiet : .busy
  }
}
