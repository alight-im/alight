/// Fixed-storage lifecycle state behind LibTessera's graceful process-stop
/// notification. A stop request is not a death claimant: it asks the process
/// to leave through its normal entry point, while an unresponsive process is
/// still subject to the shutdown owner's later kill. The notification itself
/// is level state. A watch registered after the request completes immediately
/// rather than missing an event that happened before registration.
///
/// The table owns only exact fanout state. Port-handle rights, completion
/// queue capacity, cancellation delivery and the authority to ask a process
/// to stop belong to the object, IPC and shutdown owners. Those owners pin
/// the storage for the kernel's life and serialize every mutation of one
/// table.
public struct ProcessStopProcessSlot {
  fileprivate static var free: UInt8 { 0 }
  fileprivate static var live: UInt8 { 1 }
  fileprivate static var tombstone: UInt8 { 2 }

  fileprivate var state: UInt8 = ProcessStopProcessSlot.free
  fileprivate var generation: UInt32 = 1
  fileprivate var processID: UInt64 = 0
  fileprivate var stopRequested = false
  fileprivate var firstWatch = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  fileprivate var nextFree = -1

  public init() {}
}

/// One registered `(port, key)` watch. Registration storage is intrusive in
/// both the owning process's fanout chain and a `(port, key)` index used by
/// cancellation. A `(port, key)` pair may arm at most one watch because the
/// pair is also the cancellation identity; a duplicate registration would be
/// indistinguishable cancellation state rather than a second semantic watch.
public struct ProcessStopWatchSlot {
  fileprivate static var free: UInt8 { 0 }
  fileprivate static var live: UInt8 { 1 }
  fileprivate static var tombstone: UInt8 { 2 }

  fileprivate var state: UInt8 = ProcessStopWatchSlot.free
  fileprivate var generation: UInt32 = 1
  fileprivate var processSlot = -1
  fileprivate var port: UInt64 = 0
  fileprivate var key: UInt64 = 0
  fileprivate var nextInProcess = -1
  fileprivate var previousInProcess = -1
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  fileprivate var nextFree = -1

  public init() {}
}

/// Opaque exact-generation process registration token. It is valid only for
/// the table that returned it and becomes stale forever when that exact
/// process registration terminates; slot reuse can never make an old token
/// refer to a later process.
public struct ProcessStopProcessToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

/// Opaque exact-generation watch token. The object/IPC owner uses it when a
/// watch is withdrawn through owner teardown rather than through the public
/// `(port, key)` cancellation edge.
public struct ProcessStopWatchToken: Equatable, Sendable {
  let slot: Int
  let generation: UInt32
}

/// One completion owed by a stop request. `port` and `key` are the exact
/// values supplied to `Process.watchTermination`; no error, kind or delivery
/// semantics are invented here because those belong to the port implementation.
public struct ProcessStopWatchCompletion: Equatable, Sendable {
  public let port: UInt64
  public let key: UInt64

  public init(port: UInt64, key: UInt64) {
    self.port = port
    self.key = key
  }
}

public enum ProcessStopAdmissionOutcome: Equatable, Sendable {
  case admitted(ProcessStopProcessToken)
  case invalidProcess
  case duplicateProcess
  case capacityExhausted
}

public enum ProcessStopWatchRegistrationOutcome: Equatable, Sendable {
  /// The watch is armed and owes exactly one completion if a stop request
  /// reaches the process before cancellation or process termination.
  case registered(ProcessStopWatchToken)
  /// The process's stop-request level was already set. The registration is
  /// not stored; the caller must post exactly one completion for this port
  /// and key immediately through the same port ownership edge as a stored
  /// watch would have used.
  case completeNow(ProcessStopWatchCompletion)
  case invalidWatch
  case invalidProcessToken
  case duplicateWatch
  case capacityExhausted
}

public enum ProcessStopAskOutcome: Equatable, Sendable {
  /// This was the first stop request for the exact process generation.
  /// `posted` counts registrations whose completion edge succeeded and
  /// `withdrawn` counts registrations whose port had already become unable
  /// to accept it. Every stored registration was consumed exactly once in
  /// either count.
  case requested(posted: Int, withdrawn: Int)
  /// A previous stop request is already level state. Repeated requests do
  /// not manufacture duplicate completions.
  case alreadyRequested
  case invalidProcessToken
}

public enum ProcessStopWatchCancellationOutcome: Equatable, Sendable {
  /// The exact armed watch was withdrawn before any stop request consumed
  /// it. This exact-generation owner-teardown edge is silent; user-visible
  /// pair cancellation instead uses `cancelWatch(port:key:)` and owes the
  /// ordinary `Cancelled` completion.
  case cancelled(ProcessStopWatchCompletion)
  case notFound
  case invalidWatchToken
}

public enum ProcessStopProcessTerminationOutcome: Equatable, Sendable {
  /// The process registration retired. `withdrawnWatches` counts armed
  /// watches removed because the process ended without a stop request.
  case retired(withdrawnWatches: Int)
  case invalidProcessToken
}

/// Fixed-capacity indexed router for graceful process-stop watches.
///
/// Process lookup uses a mixed-priority treap, cancellation lookup uses a
/// second mixed-priority treap keyed by the exact `(port, key)` pair, and a
/// stop request walks only the target process's intrusive fanout chain. No
/// operation scans spare capacity or unrelated processes. The cost of a
/// request is inherently proportional to the number of completions it posts;
/// every other mutation is expected logarithmic or constant time.
public struct ProcessStopWatchTable: ~Copyable {
  private let processes: UnsafeMutableBufferPointer<ProcessStopProcessSlot>
  private let watches: UnsafeMutableBufferPointer<ProcessStopWatchSlot>
  private var processFreeHead = -1
  private var watchFreeHead = -1
  private var processIndexRoot = -1
  private var watchIndexRoot = -1

  @unsafe public init(
    processStorage: UnsafeMutableBufferPointer<ProcessStopProcessSlot>,
    watchStorage: UnsafeMutableBufferPointer<ProcessStopWatchSlot>
  ) {
    processes = processStorage
    watches = watchStorage
    for index in processes.indices {
      processes[index] = ProcessStopProcessSlot()
      processes[index].nextFree = index + 1 == processes.count ? -1 : index + 1
    }
    for index in watches.indices {
      watches[index] = ProcessStopWatchSlot()
      watches[index].nextFree = index + 1 == watches.count ? -1 : index + 1
    }
    processFreeHead = processes.isEmpty ? -1 : 0
    watchFreeHead = watches.isEmpty ? -1 : 0
  }

  private static func mixedPriority(_ first: UInt64, _ second: UInt64 = 0) -> UInt64 {
    var h = first &* 0x9E37_79B9_7F4A_7C15 &+ second &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  private func processIndex(of processID: UInt64) -> Int {
    var current = processIndexRoot
    while current != -1 {
      if processes[current].processID == processID { return current }
      current = processID < processes[current].processID
        ? processes[current].indexLeft : processes[current].indexRight
    }
    return -1
  }

  private static func comparePair(
    _ leftPort: UInt64, _ leftKey: UInt64,
    _ rightPort: UInt64, _ rightKey: UInt64
  ) -> Int {
    if leftPort != rightPort { return leftPort < rightPort ? -1 : 1 }
    if leftKey != rightKey { return leftKey < rightKey ? -1 : 1 }
    return 0
  }

  private func watchIndex(port: UInt64, key: UInt64) -> Int {
    var current = watchIndexRoot
    while current != -1 {
      let order = Self.comparePair(
        port, key, watches[current].port, watches[current].key)
      if order == 0 { return current }
      current = order < 0 ? watches[current].indexLeft : watches[current].indexRight
    }
    return -1
  }

  private mutating func rotateProcessUp(_ slot: Int) {
    let parent = processes[slot].indexParent
    guard parent != -1 else {
      processIndexRoot = slot
      return
    }
    let grandparent = processes[parent].indexParent
    if processes[parent].indexLeft == slot {
      let middle = processes[slot].indexRight
      processes[slot].indexRight = parent
      processes[parent].indexLeft = middle
      if middle != -1 { processes[middle].indexParent = parent }
    } else {
      let middle = processes[slot].indexLeft
      processes[slot].indexLeft = parent
      processes[parent].indexRight = middle
      if middle != -1 { processes[middle].indexParent = parent }
    }
    processes[parent].indexParent = slot
    processes[slot].indexParent = grandparent
    if grandparent == -1 {
      processIndexRoot = slot
    } else if processes[grandparent].indexLeft == parent {
      processes[grandparent].indexLeft = slot
    } else {
      processes[grandparent].indexRight = slot
    }
  }

  private mutating func rotateWatchUp(_ slot: Int) {
    let parent = watches[slot].indexParent
    guard parent != -1 else {
      watchIndexRoot = slot
      return
    }
    let grandparent = watches[parent].indexParent
    if watches[parent].indexLeft == slot {
      let middle = watches[slot].indexRight
      watches[slot].indexRight = parent
      watches[parent].indexLeft = middle
      if middle != -1 { watches[middle].indexParent = parent }
    } else {
      let middle = watches[slot].indexLeft
      watches[slot].indexLeft = parent
      watches[parent].indexRight = middle
      if middle != -1 { watches[middle].indexParent = parent }
    }
    watches[parent].indexParent = slot
    watches[slot].indexParent = grandparent
    if grandparent == -1 {
      watchIndexRoot = slot
    } else if watches[grandparent].indexLeft == parent {
      watches[grandparent].indexLeft = slot
    } else {
      watches[grandparent].indexRight = slot
    }
  }

  private mutating func insertProcessIndex(_ slot: Int, processID: UInt64) {
    processes[slot].indexPriority = Self.mixedPriority(processID)
    var parent = -1
    var current = processIndexRoot
    while current != -1 {
      parent = current
      current = processID < processes[current].processID
        ? processes[current].indexLeft : processes[current].indexRight
    }
    processes[slot].indexParent = parent
    if parent == -1 {
      processIndexRoot = slot
    } else if processID < processes[parent].processID {
      processes[parent].indexLeft = slot
    } else {
      processes[parent].indexRight = slot
    }
    while processes[slot].indexParent != -1,
      processes[slot].indexPriority > processes[processes[slot].indexParent].indexPriority
    {
      rotateProcessUp(slot)
    }
  }

  private mutating func insertWatchIndex(_ slot: Int, port: UInt64, key: UInt64) {
    watches[slot].indexPriority = Self.mixedPriority(port, key)
    var parent = -1
    var current = watchIndexRoot
    while current != -1 {
      parent = current
      let order = Self.comparePair(port, key, watches[current].port, watches[current].key)
      current = order < 0 ? watches[current].indexLeft : watches[current].indexRight
    }
    watches[slot].indexParent = parent
    if parent == -1 {
      watchIndexRoot = slot
    } else if Self.comparePair(port, key, watches[parent].port, watches[parent].key) < 0 {
      watches[parent].indexLeft = slot
    } else {
      watches[parent].indexRight = slot
    }
    while watches[slot].indexParent != -1,
      watches[slot].indexPriority > watches[watches[slot].indexParent].indexPriority
    {
      rotateWatchUp(slot)
    }
  }

  private mutating func removeProcessIndex(_ slot: Int) {
    while processes[slot].indexLeft != -1 || processes[slot].indexRight != -1 {
      let left = processes[slot].indexLeft
      let right = processes[slot].indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || processes[left].indexPriority >= processes[right].indexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateProcessUp(child)
    }
    let parent = processes[slot].indexParent
    if parent == -1 {
      if processIndexRoot == slot { processIndexRoot = -1 }
    } else if processes[parent].indexLeft == slot {
      processes[parent].indexLeft = -1
    } else {
      processes[parent].indexRight = -1
    }
    processes[slot].indexLeft = -1
    processes[slot].indexRight = -1
    processes[slot].indexParent = -1
    processes[slot].indexPriority = 0
  }

  private mutating func removeWatchIndex(_ slot: Int) {
    while watches[slot].indexLeft != -1 || watches[slot].indexRight != -1 {
      let left = watches[slot].indexLeft
      let right = watches[slot].indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || watches[left].indexPriority >= watches[right].indexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateWatchUp(child)
    }
    let parent = watches[slot].indexParent
    if parent == -1 {
      if watchIndexRoot == slot { watchIndexRoot = -1 }
    } else if watches[parent].indexLeft == slot {
      watches[parent].indexLeft = -1
    } else {
      watches[parent].indexRight = -1
    }
    watches[slot].indexLeft = -1
    watches[slot].indexRight = -1
    watches[slot].indexParent = -1
    watches[slot].indexPriority = 0
  }

  private mutating func takeProcessSlot() -> Int? {
    let slot = processFreeHead
    guard slot != -1 else { return nil }
    processFreeHead = processes[slot].nextFree
    processes[slot].nextFree = -1
    return slot
  }

  private mutating func takeWatchSlot() -> Int? {
    let slot = watchFreeHead
    guard slot != -1 else { return nil }
    watchFreeHead = watches[slot].nextFree
    watches[slot].nextFree = -1
    return slot
  }

  private mutating func retireProcessSlot(_ slot: Int) {
    if processes[slot].generation == .max {
      processes[slot] = ProcessStopProcessSlot()
      processes[slot].state = ProcessStopProcessSlot.tombstone
      return
    }
    let nextGeneration = processes[slot].generation + 1
    processes[slot] = ProcessStopProcessSlot()
    processes[slot].generation = nextGeneration
    processes[slot].nextFree = processFreeHead
    processFreeHead = slot
  }

  private mutating func retireWatchSlot(_ slot: Int) {
    if watches[slot].generation == .max {
      watches[slot] = ProcessStopWatchSlot()
      watches[slot].state = ProcessStopWatchSlot.tombstone
      return
    }
    let nextGeneration = watches[slot].generation + 1
    watches[slot] = ProcessStopWatchSlot()
    watches[slot].generation = nextGeneration
    watches[slot].nextFree = watchFreeHead
    watchFreeHead = slot
  }

  private func exactProcessSlot(of token: ProcessStopProcessToken) -> Int? {
    guard token.slot >= 0, token.slot < processes.count,
      processes[token.slot].state == ProcessStopProcessSlot.live,
      processes[token.slot].generation == token.generation
    else { return nil }
    return token.slot
  }

  private func exactWatchSlot(of token: ProcessStopWatchToken) -> Int? {
    guard token.slot >= 0, token.slot < watches.count,
      watches[token.slot].state == ProcessStopWatchSlot.live,
      watches[token.slot].generation == token.generation
    else { return nil }
    return token.slot
  }

  /// Resolve the table's exact token for a live process object identifier.
  /// The process identifier is kernel-owned identity, never a user handle.
  public func token(forProcess processID: UInt64) -> ProcessStopProcessToken? {
    let slot = processIndex(of: processID)
    guard slot != -1 else { return nil }
    return ProcessStopProcessToken(slot: slot, generation: processes[slot].generation)
  }

  /// Admit a live process generation to stop routing. Admission is separate
  /// from watch registration so the shutdown owner can resolve process
  /// identity without scanning task space, while termination retains exact
  /// ownership of withdrawing undelivered watches.
  public mutating func admitProcess(_ processID: UInt64) -> ProcessStopAdmissionOutcome {
    guard processID != 0 else { return .invalidProcess }
    guard processIndex(of: processID) == -1 else { return .duplicateProcess }
    guard let slot = takeProcessSlot() else { return .capacityExhausted }
    processes[slot].state = ProcessStopProcessSlot.live
    processes[slot].processID = processID
    processes[slot].stopRequested = false
    processes[slot].firstWatch = -1
    insertProcessIndex(slot, processID: processID)
    return .admitted(ProcessStopProcessToken(slot: slot, generation: processes[slot].generation))
  }

  /// Arm one watch for the exact live process generation. The port identity
  /// must be nonzero; the key is opaque and may be zero. A duplicate
  /// `(port, key)` pair is refused because cancellation is pair-exact.
  public mutating func registerWatch(
    process token: ProcessStopProcessToken,
    port: UInt64,
    key: UInt64
  ) -> ProcessStopWatchRegistrationOutcome {
    guard port != 0 else { return .invalidWatch }
    guard let processSlot = exactProcessSlot(of: token) else {
      return .invalidProcessToken
    }
    let completion = ProcessStopWatchCompletion(port: port, key: key)
    if processes[processSlot].stopRequested {
      return .completeNow(completion)
    }
    guard watchIndex(port: port, key: key) == -1 else { return .duplicateWatch }
    guard let slot = takeWatchSlot() else { return .capacityExhausted }
    watches[slot].state = ProcessStopWatchSlot.live
    watches[slot].processSlot = processSlot
    watches[slot].port = port
    watches[slot].key = key
    let oldHead = processes[processSlot].firstWatch
    watches[slot].nextInProcess = oldHead
    watches[slot].previousInProcess = -1
    if oldHead != -1 { watches[oldHead].previousInProcess = slot }
    processes[processSlot].firstWatch = slot
    insertWatchIndex(slot, port: port, key: key)
    return .registered(ProcessStopWatchToken(slot: slot, generation: watches[slot].generation))
  }

  private mutating func unlinkWatchFromProcess(_ slot: Int) {
    let processSlot = watches[slot].processSlot
    guard processSlot != -1 else { return }
    let next = watches[slot].nextInProcess
    let previous = watches[slot].previousInProcess
    if previous == -1 {
      processes[processSlot].firstWatch = next
    } else {
      watches[previous].nextInProcess = next
    }
    if next != -1 { watches[next].previousInProcess = previous }
    watches[slot].nextInProcess = -1
    watches[slot].previousInProcess = -1
    watches[slot].processSlot = -1
  }

  private mutating func withdrawWatch(_ slot: Int) -> ProcessStopWatchCompletion {
    let completion = ProcessStopWatchCompletion(
      port: watches[slot].port, key: watches[slot].key)
    removeWatchIndex(slot)
    unlinkWatchFromProcess(slot)
    retireWatchSlot(slot)
    return completion
  }

  /// Cancel one armed watch through its exact-generation owner token. This is
  /// the teardown edge used when port or watch backing disappears without a
  /// user-visible `Port.cancel` operation.
  public mutating func cancelWatch(
    _ token: ProcessStopWatchToken
  ) -> ProcessStopWatchCancellationOutcome {
    guard let slot = exactWatchSlot(of: token) else { return .invalidWatchToken }
    return .cancelled(withdrawWatch(slot))
  }

  /// Cancel the one watch armed for this exact `(port, key)` pair. Pair
  /// lookup is indexed and does not inspect unrelated processes or spare
  /// watch storage. This is the user-visible `Port.cancel` edge: the port
  /// owner must use the returned evidence to deliver the operation's ordinary
  /// `Cancelled` completion. It is not a stop notification and carries no
  /// successful termination result.
  public mutating func cancelWatch(
    port: UInt64, key: UInt64
  ) -> ProcessStopWatchCancellationOutcome {
    let slot = watchIndex(port: port, key: key)
    guard slot != -1 else { return .notFound }
    return .cancelled(withdrawWatch(slot))
  }

  /// Ask one exact live process generation to stop. The first request sets
  /// process-wide level state and consumes every armed watch exactly once.
  /// `post` is the port owner's completion edge for one watch and returns
  /// whether the completion was accepted. It must not reenter this table.
  /// A false answer withdraws that registration because its port cannot
  /// deliver the notification; neither outcome leaves a stored watch behind.
  @discardableResult
  public mutating func askToStop(
    _ token: ProcessStopProcessToken,
    post: (ProcessStopWatchCompletion) -> Bool
  ) -> ProcessStopAskOutcome {
    guard let processSlot = exactProcessSlot(of: token) else {
      return .invalidProcessToken
    }
    guard !processes[processSlot].stopRequested else { return .alreadyRequested }
    processes[processSlot].stopRequested = true
    var posted = 0
    var withdrawn = 0
    while processes[processSlot].firstWatch != -1 {
      let slot = processes[processSlot].firstWatch
      let completion = ProcessStopWatchCompletion(
        port: watches[slot].port, key: watches[slot].key)
      let accepted = post(completion)
      _ = withdrawWatch(slot)
      if accepted {
        posted += 1
      } else {
        withdrawn += 1
      }
    }
    return .requested(posted: posted, withdrawn: withdrawn)
  }

  /// Retire the exact process generation at process termination. Armed
  /// watches are withdrawn without notification: termination before a stop
  /// request means the process was never asked to stop. Watches for a process
  /// whose request already fired cannot remain stored because the request
  /// consumed them exactly once.
  @discardableResult
  public mutating func terminateProcess(
    _ token: ProcessStopProcessToken
  ) -> ProcessStopProcessTerminationOutcome {
    guard let slot = exactProcessSlot(of: token) else { return .invalidProcessToken }
    var withdrawn = 0
    while processes[slot].firstWatch != -1 {
      _ = withdrawWatch(processes[slot].firstWatch)
      withdrawn += 1
    }
    removeProcessIndex(slot)
    retireProcessSlot(slot)
    return .retired(withdrawnWatches: withdrawn)
  }
}
