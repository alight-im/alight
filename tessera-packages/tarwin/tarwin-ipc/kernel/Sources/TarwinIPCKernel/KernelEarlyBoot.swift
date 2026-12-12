import TarwinCallKernel
import TarwinIPCChannels
import TarwinIPCServices
import TarwinObject

/// The exact initial-table evidence of one kernel-installed handle that
/// precedes a bootstrap channel. tessera.init is the one early process that
/// enters boot with kernel objects besides its bootstrap channel: section 9.4
/// gives it the ten boot Resource authorities before the first frame. A normal
/// early service carries no such entries, so the bootstrap channel remains its
/// one initial handle. Zero in any word is never valid evidence.
public struct KernelEarlyBootHandleEvidence {
  public let name: UInt64
  public let koid: UInt64
  public let kind: UInt32
  public let rights: UInt64

  @_semantics("tarwin.context.any")
  public init(name: UInt64, koid: UInt64, kind: UInt32, rights: UInt64) {
    self.name = name
    self.koid = koid
    self.kind = kind
    self.rights = rights
  }

  @_semantics("tarwin.context.any")
  init() {
    self.init(name: 0, koid: 0, kind: 0, rights: 0)
  }
}

/// One empty entry of the early-boot process directory. The state word is a
/// pinned `ProcessCallState` address rather than a counted object reference:
/// the directory exists only inside the serialized boot chain, while the
/// process object itself is held by the task space that created it. Zero in
/// either word is an empty entry. The fixed preinstalled array has exactly the
/// boot-resource population's ten slots; ordinary services use none of them.
@safe
public struct KernelEarlyBootProcessBinding {
  var process: UInt64 = 0
  var state: UInt = 0
  var bootstrapEndpoint: UInt64 = 0
  var bootstrapName: UInt64 = 0
  var preinstalledCount = 0
  var preinstalled = InlineArray<10, KernelEarlyBootHandleEvidence>(
    repeating: KernelEarlyBootHandleEvidence())

  public init() {}
}

/// The child-local bootstrap channel evidence of one early process whose
/// child end was installed: the object identifier of that end and its
/// child-local handle name. The boot chain still decides whether the service
/// became ready; this record is the first-frame evidence only after that
/// ready edge. It is not a capability: owning the
/// values neither duplicates nor transfers the handle.
public struct KernelEarlyBootstrap {
  public let endpoint: UInt64
  public let name: UInt64
  let preinstalledCount: Int
  let preinstalled: InlineArray<10, KernelEarlyBootHandleEvidence>

  init(
    endpoint: UInt64, name: UInt64, preinstalledCount: Int,
    preinstalled: InlineArray<10, KernelEarlyBootHandleEvidence>
  ) {
    self.endpoint = endpoint
    self.name = name
    self.preinstalledCount = preinstalledCount
    self.preinstalled = preinstalled
  }

  /// Prove that `process` is still at its first-frame bootstrap shape before
  /// its main thread is started: every explicitly bound kernel-installed
  /// handle is live with its exact object identity, type and rights, the
  /// bootstrap channel is at this record's name naming this endpoint with
  /// exactly Read, and the table contains nothing else. The proof reads the
  /// live table rather than trusting the boot-chain record, so a process that
  /// was never started cannot enter a first frame from stale evidence. False
  /// is a boot-composition defect, never a reason to patch the process up and
  /// continue.
  // Invariant: `process` and `space` are pinned kernel storage. `withTable`
  // holds the process writer lock; every grant pins its header until dropped
  // into the same retirement lane.
  @_semantics("tarwin.context.any")
  public func validateInitial<M: CallMachine>(
    of process: UnsafeMutablePointer<ProcessCallState>,
    space: UnsafePointer<KernelObjectSpace>, machine: M
  ) -> Bool {
    unsafe process.pointee.withTable(space: space, machine: machine) { table, retirement in
      guard table.count == preinstalledCount + 1 else { return false }
      for index in 0..<preinstalledCount {
        let evidence = preinstalled[index]
        switch table.reader.pinWithinEpoch(
          evidence.name, kind: evidence.kind, need: evidence.rights)
        {
        case .found(let grant):
          let valid = unsafe grant.header.pointee.koid == evidence.koid
            && grant.rights == evidence.rights
          unsafe grant.drop { unsafe retirement.retire($0) }
          guard valid else { return false }
        default:
          return false
        }
      }
      switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: TarwinRights.read) {
      case .found(let grant):
        let valid = unsafe grant.header.pointee.koid == endpoint && grant.rights == TarwinRights.read
        unsafe grant.drop { unsafe retirement.retire($0) }
        return valid
      default:
        return false
      }
    }
  }
}

/// The boot chain's koid-to-process-state directory.
///
/// Early boot is the one kernel path that is given a process object identifier
/// before userspace can present a handle to that process. `KernelTaskSpace`
/// deliberately resolves process state from object-header membership, not from
/// a bare koid, so this small fixed directory is the explicit boot boundary:
/// process creation binds each suspended early process once, the boot machine
/// looks it up while wiring and writing its startup message, and the directory
/// is pinned for exactly the serialized boot chain. It never scans task-space
/// storage and it never turns the mapping into an object reference.
///
/// Capacity is the composition's boot-service bound. Lookup is linear in that
/// fixed bound, not in the number of processes in the kernel; duplicate and
/// zero identifiers are refused so one boot service cannot be wired through a
/// stale or ambiguous state pointer.
@safe
public struct KernelEarlyBootProcessDirectory {
  private let entries: UnsafeMutableBufferPointer<KernelEarlyBootProcessBinding>
  public private(set) var count = 0

  /// `entries` is initialized empty storage, pinned for the boot chain. Nil
  /// when there is no entry or any entry is not empty: accepting partially
  /// filled storage would make the first lookup depend on bytes outside the
  /// boot composition's explicit bindings.
  // Invariant: only the first `count` entries are live bindings; entries at
  // and after `count` remain the initialized empty values the caller supplied.
  @_semantics("tarwin.context.any")
  public init?(entries storage: UnsafeMutableBufferPointer<KernelEarlyBootProcessBinding>) {
    guard storage.count > 0 else { return nil }
    for index in storage.indices {
      guard unsafe storage[index].process == 0, unsafe storage[index].state == 0,
        unsafe storage[index].bootstrapEndpoint == 0, unsafe storage[index].bootstrapName == 0,
        unsafe storage[index].preinstalledCount == 0
      else { return nil }
      for evidenceIndex in 0..<TarwinResourceKind.kindCount {
        let evidence = unsafe storage[index].preinstalled[evidenceIndex]
        guard evidence.name == 0, evidence.koid == 0, evidence.kind == 0, evidence.rights == 0
        else { return nil }
      }
    }
    unsafe self.entries = storage
  }

  public var capacity: Int {
    @_semantics("tarwin.context.any") get { unsafe entries.count }
  }

  /// Bind one suspended early process. `state` must be the pinned call-state
  /// address of the process object whose koid is `process`; a mismatch is
  /// refused rather than trusted because every later startup write resolves
  /// process state by the object identifier alone. False when either word is
  /// zero, the identity does not match, the process was already bound, or the
  /// fixed directory is full. The binding borrows the process state's pinning;
  /// it neither keeps the process object alive nor transfers ownership of the
  /// state storage.
  // Invariant: writes only the first empty entry after the existing prefix;
  // a duplicate scan never reads beyond `count`.
  @_semantics("tarwin.context.any")
  public mutating func bind(
    process: UInt64, state: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    unsafe bind(
      process: process, state: state,
      preinstalled: UnsafeBufferPointer<KernelEarlyBootHandleEvidence>(start: nil, count: 0))
  }

  /// Bind one suspended early process together with the exact handles the
  /// kernel already installed before its bootstrap channel. This is the
  /// tessera.init shape of section 9.4: the boot Resource population is part
  /// of the initial table, so the later bootstrap-channel installation must
  /// distinguish those explicit kernel-installed authorities from accidental
  /// preexisting handles. Every evidence entry must be nonzero and unique in
  /// both handle name and object identity. An ordinary early service uses the
  /// empty form above.
  ///
  /// False when the evidence is malformed, either process word is zero, the
  /// identity does not match, the process was already bound, or the fixed
  /// directory is full. On false nothing in the directory changes.
  // Invariant: writes only the first empty entry after all validation has
  // passed; a duplicate scan never reads beyond `count` or the evidence count.
  @_semantics("tarwin.context.any")
  public mutating func bind(
    process: UInt64, state: UnsafeMutablePointer<ProcessCallState>,
    preinstalled handles: UnsafeBufferPointer<KernelEarlyBootHandleEvidence>
  ) -> Bool {
    let address = UInt(bitPattern: state)
    let stateKoid = unsafe state.pointee.koid
    let capacity = unsafe entries.count
    guard process != 0, address != 0, process == stateKoid, count < capacity,
      handles.count <= TarwinResourceKind.kindCount
    else { return false }
    for index in handles.indices {
      let evidence = unsafe handles[index]
      guard evidence.name != 0, evidence.koid != 0, evidence.kind != 0, evidence.rights != 0
      else { return false }
      for earlier in 0..<index {
        let before = unsafe handles[earlier]
        if before.name == evidence.name || before.koid == evidence.koid { return false }
      }
    }
    for index in 0..<count {
      let boundProcess = unsafe entries[index].process
      let boundState = unsafe entries[index].state
      if boundProcess == process || boundState == address { return false }
    }
    var binding = unsafe entries[count]
    binding.process = process
    binding.state = address
    binding.preinstalledCount = handles.count
    for index in handles.indices {
      binding.preinstalled[index] = unsafe handles[index]
    }
    unsafe entries[count] = binding
    count += 1
    return true
  }

  /// Record the bootstrap channel installation of a bound process. Internal
  /// to the kernel module: only the boot machine may turn a handle-table
  /// installation into this first-frame evidence. False when the process is
  /// unbound, either word is zero, or a bootstrap was already recorded.
  // Invariant: the write fills only fields of the binding whose process koid
  // was already visible in the live prefix.
  @_semantics("tarwin.context.any")
  mutating func recordBootstrap(process: UInt64, endpoint: UInt64, name: UInt64) -> Bool {
    guard endpoint != 0, name != 0 else { return false }
    for index in 0..<count where unsafe entries[index].process == process {
      guard unsafe entries[index].bootstrapName == 0 else { return false }
      unsafe entries[index].bootstrapEndpoint = endpoint
      unsafe entries[index].bootstrapName = name
      return true
    }
    return false
  }

  /// The bootstrap channel evidence recorded for `process`, or nil before
  /// its child end was installed. The values are exact for first-frame
  /// composition after the boot chain reports the service ready.
  @_semantics("tarwin.context.any")
  public func bootstrap(of process: UInt64) -> KernelEarlyBootstrap? {
    for index in 0..<count where unsafe entries[index].process == process {
      let endpoint = unsafe entries[index].bootstrapEndpoint
      let name = unsafe entries[index].bootstrapName
      guard endpoint != 0, name != 0 else { return nil }
      return KernelEarlyBootstrap(
        endpoint: endpoint, name: name,
        preinstalledCount: unsafe entries[index].preinstalledCount,
        preinstalled: unsafe entries[index].preinstalled)
    }
    return nil
  }

  /// Prove the first-frame bootstrap shape of every process bound here. A
  /// boot composition runs this after `BootChainOutcome.ready` and before it
  /// starts the main threads: the chain outcome is the proof that exactly one
  /// startup message was written for each service, while this live-table pass
  /// is the proof that each process still holds exactly its bootstrap channel
  /// end. One false answer fails the whole boot composition; there is no
  /// partial-start recovery because no service has run yet.
  // Invariant: every nonzero state word was pinned by `bind`; the validations
  // take one process lock at a time and never nest them.
  @_semantics("tarwin.context.any")
  public func validateInitials<M: CallMachine>(
    space: UnsafePointer<KernelObjectSpace>, machine: M
  ) -> Bool {
    guard count > 0 else { return false }
    for index in 0..<count {
      let endpoint = unsafe entries[index].bootstrapEndpoint
      let name = unsafe entries[index].bootstrapName
      guard endpoint != 0, name != 0,
        let state = unsafe UnsafeMutablePointer<ProcessCallState>(
          bitPattern: unsafe entries[index].state)
      else { return false }
      let evidence = KernelEarlyBootstrap(
        endpoint: endpoint, name: name,
        preinstalledCount: unsafe entries[index].preinstalledCount,
        preinstalled: unsafe entries[index].preinstalled)
      guard unsafe evidence.validateInitial(of: state, space: space, machine: machine) else {
        return false
      }
    }
    return true
  }

  /// The pinned process state bound for `process`, or nil when the boot
  /// composition did not bind that exact object identifier.
  // Invariant: nonzero state words are the pinned addresses `bind` was given;
  // they are formed only here and only for the serialized boot chain.
  @_semantics("tarwin.context.any")
  public func process(_ process: UInt64) -> UnsafeMutablePointer<ProcessCallState>? {
    guard process != 0 else { return nil }
    for index in 0..<count where unsafe entries[index].process == process {
      return unsafe UnsafeMutablePointer<ProcessCallState>(
        bitPattern: unsafe entries[index].state)
    }
    return nil
  }

  /// The preinstalled-handle evidence bound for `process`, copied out of the
  /// serialized directory for one bootstrap installation edge.
  // Invariant: the fixed array is copied whole; only its first
  // `preinstalledCount` entries are evidence.
  @_semantics("tarwin.context.any")
  func preinstalled(
    of process: UInt64
  ) -> (count: Int, handles: InlineArray<10, KernelEarlyBootHandleEvidence>)? {
    for index in 0..<count where unsafe entries[index].process == process {
      return (
        unsafe entries[index].preinstalledCount,
        unsafe entries[index].preinstalled
      )
    }
    return nil
  }
}

/// One end of a bootstrap channel created by `KernelEarlyBootMachine`.
///
/// The token is intentionally small and unforged outside the machine: its
/// initializer is internal, so boot code can pass the end back exactly but
/// cannot invent a slot. `.b` is the child end installed as the process's
/// bootstrap handle and `.a` is the peer end the kernel writes the privileged
/// startup message through, matching the bootstrap-channel orientation of
/// `ChannelPair.preloadStartup`.
public struct KernelEarlyBootEnd {
  /// The channel-space slot the end belongs to.
  public let slot: Int
  /// Which end of the pair this token names.
  public let side: ChannelEnd

  init(slot: Int, side: ChannelEnd) {
    self.slot = slot
    self.side = side
  }
}

/// The exclusive-write owner behind one kernel bootstrap startup transport.
///
/// `BootStartupChannelWrite` needs a mutable `ChannelPair`, a private staging
/// `HandleTable`, and object-retirement/signal hooks in one serialized edge.
/// This owner supplies exactly that shape over the production channel pool:
/// the target process's own lock serializes the write, the peer end's channel
/// lock is taken inside it, and retirement goes through the process call
/// state's `KernelRetirement`, so resources, tasks, events and IPC objects all
/// follow the same destruction routing as an ordinary kernel operation. The
/// staging table is kernel-private; because its names are never visible to a
/// process or an external handle cache, removal needs no invalidation beyond
/// the table mutation itself.
///
/// The process is suspended throughout early boot, so taking its lock cannot
/// wait behind userspace. Boot-channel writes are serialized by the boot chain;
/// the owner does not make a shared staging table safe for concurrent writes.
@safe
public struct KernelBootStartupWriteOwner<M: CallMachine>: StartupChannelWriteOwner {
  public let channels: UnsafePointer<KernelChannelSpace>
  public let objects: UnsafePointer<KernelObjectSpace>
  public let end: UnsafePointer<ObjectHeader>
  public let process: UnsafeMutablePointer<ProcessCallState>
  public let staging: UnsafeMutablePointer<HandleTable>
  public var machine: M

  /// All pointer arguments name storage pinned for the boot chain. `end` is
  /// the live peer end and `process` the suspended child process the bootstrap
  /// channel was created for. `staging` must be empty on entry; reservation
  /// either leaves it empty or consumes every minted name into the one startup
  /// message before the owner is used again.
  // Invariant: the caller's pinning and serialization promises are taken once;
  // the object references beneath `end` and every staged object keep the
  // pointed-to objects alive for the whole write.
  @_semantics("tarwin.context.any")
  public init(
    channels: UnsafePointer<KernelChannelSpace>, objects: UnsafePointer<KernelObjectSpace>,
    end: UnsafePointer<ObjectHeader>, process: UnsafeMutablePointer<ProcessCallState>,
    staging: UnsafeMutablePointer<HandleTable>, machine: M
  ) {
    unsafe self.channels = channels
    unsafe self.objects = objects
    unsafe self.end = end
    unsafe self.process = process
    unsafe self.staging = staging
    self.machine = machine
  }

  /// Run one startup-write step with the real pair, kernel-private staging
  /// table and production retirement/signal routing. The write is charged to
  /// the kernel account (`writer` zero) because kernel authority, not the
  /// suspended child, is the sender.
  // Invariant: the process lock is outermost and the channel pair lock is
  // taken inside it, matching the task-space lock order. `body` is not stored
  // and neither are the closures handed to it.
  @_semantics("tarwin.context.any")
  public mutating func withStartupWrite<R>(
    _ body: (
      inout ChannelPair,
      inout HandleTable,
      (UInt64) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void,
      (UnsafePointer<ObjectHeader>) -> Void
    ) -> R
  ) -> R {
    let channels = unsafe self.channels
    let objects = unsafe self.objects
    let end = unsafe self.end
    let process = unsafe self.process
    let staging = unsafe self.staging
    let machine = self.machine
    return unsafe process.pointee.withTable(space: objects, machine: machine) { _, retirement in
      guard let answer = unsafe channels.pointee.withPair(end, writer: 0, { pair in
        unsafe body(
          &pair, &staging.pointee,
          { _ in },
          { header in unsafe retirement.retire(header) },
          { header in unsafe publishChannelSignals(objects, machine, header) })
      }) else {
        preconditionFailure("bootstrap startup write end left the kernel channel space")
      }
      return answer
    }
  }
}

/// The production `EarlyBootMachine` over `KernelChannelSpace`.
///
/// One machine value is the kernel end of the fixed early-service boot chain.
/// `makePair` creates a real channel pair charged to the same job as the
/// suspended child process: `.b` is the child end and `.a` the peer end. The
/// creator reference of the child end is released exactly when that end is
/// installed as the child's bootstrap handle, with the child-local name and
/// endpoint recorded in the process directory as first-frame evidence. The
/// creator reference of the peer end is the kernel's boot-chain reference: it
/// keeps the endpoint alive
/// while its koid is registered in the boot service table and startup object
/// directory. `releaseConsumedEndpoint` drops it exactly once after the
/// privileged startup write has moved that endpoint into the consumer's
/// message; `closeKernelEndpoint` drops it exactly once at completed-chain
/// cleanup when no wiring consumed it. No hidden directory reference exists.
///
/// Failure before publication is exact. `closeKernelEnd` withdraws a peer end
/// from the object directory and drops the one creator reference of either
/// end; object destruction is reported to the machine's normal destroy hook,
/// whose production implementation routes IPC objects back to their spaces for
/// deferred settlement. A failure after the child handle was installed is a
/// boot failure for the process as a whole, so the machine does not partially
/// dismantle the child behind the task lifecycle's back. Successful chain
/// completion uses the same withdrawal once for every peer endpoint no wiring
/// consumed: the registry has already retired that endpoint's death-attribution
/// edge, and dropping the boot-chain reference closes it while the startup
/// message queued for the child drains.
///
/// The object directory, staging table, process directory, channel space and
/// object space are all pinned kernel storage. The boot chain serializes every
/// use; nothing here allocates or introduces a second ordering of boot
/// writes.
///
/// When the machine carries `KernelRingPollAccountTable` routing, making the
/// bootstrap pair is also the bounded point at which a suspended early
/// service's channel-buffer account is opened if process creation did not
/// already publish one. The child cannot have performed IPC yet, so this is
/// still before its first charge. A state outside the process slab or an
/// exhausted account generation refuses the pair before a channel slot is
/// consumed; a running boot service never becomes an uncharged ring-polling
/// process by accident.
@safe
public struct KernelEarlyBootMachine<M: CallMachine>: EarlyBootMachine {
  public typealias End = KernelEarlyBootEnd
  public typealias Write = BootStartupChannelWrite<KernelBootStartupWriteOwner<M>>

  public let channels: UnsafePointer<KernelChannelSpace>
  public let objects: UnsafePointer<KernelObjectSpace>
  public let startupObjects: UnsafeMutablePointer<BootStartupObjectDirectory>
  public let staging: UnsafeMutablePointer<HandleTable>
  public let processes: UnsafeMutablePointer<KernelEarlyBootProcessDirectory>
  /// Optional process-slot routing to the buffer accounts carried by
  /// `channels`. Every process-state slot must have an account slot; extra
  /// account slots may serve fixed kernel or job accounts. The table's atomic
  /// publication is safe because the boot chain is serialized while process
  /// termination uses the same atomic withdrawal discipline.
  public let ringPollAccounts: KernelRingPollAccountTable?
  public var machine: M
  /// The process and channel slot of the most recently created bootstrap
  /// pair, plus whether its one startup writer was vended. `EarlyServiceBoot`
  /// creates, installs and writes one service in one serialized step, so this
  /// is boot-chain state rather than a registry.
  private var bootProcess: UInt64 = 0
  private var bootSlot = -1
  private var bootWriterVended = false

  /// All spaces and directories are pinned for the boot chain. `staging` is
  /// a kernel-private table that must be empty whenever a boot step begins.
  // Invariant: the caller's pinning and serialization promises are taken once;
  // channel slots returned by `create` stay alive through the references this
  // machine documents until they are released here.
  @_semantics("tarwin.context.any")
  public init(
    channels: UnsafePointer<KernelChannelSpace>, objects: UnsafePointer<KernelObjectSpace>,
    startupObjects: UnsafeMutablePointer<BootStartupObjectDirectory>,
    staging: UnsafeMutablePointer<HandleTable>,
    processes: UnsafeMutablePointer<KernelEarlyBootProcessDirectory>, machine: M,
    ringPollAccounts: KernelRingPollAccountTable? = nil
  ) {
    if let ringPollAccounts {
      guard let accounts = unsafe channels.pointee.accounts else {
        preconditionFailure("early-service ring account routing without channel buffer accounts")
      }
      precondition(
        accounts.count >= ringPollAccounts.count,
        "early-service ring account routing and channel buffer accounts do not cover every process slot")
    }
    unsafe self.channels = channels
    unsafe self.objects = objects
    unsafe self.startupObjects = startupObjects
    unsafe self.staging = staging
    unsafe self.processes = processes
    self.ringPollAccounts = ringPollAccounts
    self.machine = machine
  }

  /// The object header of a token this machine created.
  // Invariant: `End` cannot be constructed outside the module; its slot came
  // from `create`, so `ends(of:)` is in range.
  @_semantics("tarwin.context.any")
  private func header(of endpoint: End) -> UnsafePointer<ObjectHeader> {
    let ends = unsafe channels.pointee.ends(of: endpoint.slot)
    switch endpoint.side {
    case .a: return unsafe ends.a
    case .b: return unsafe ends.b
    }
  }

  /// Drop the creator/boot-chain reference of one channel end through the
  /// machine's ordinary object-destruction hook. The channel space performs
  /// its deferred settlement when the production machine routes the hook to
  /// its IPC object lifecycle.
  // Invariant: the reference being dropped exists; the header is therefore
  // alive until the release transition here.
  @_semantics("tarwin.context.any")
  private mutating func releaseEndReference(_ header: UnsafePointer<ObjectHeader>) {
    if unsafe header.pointee.release() == .destroy { unsafe machine.destroy(header) }
  }

  /// Create the child/peer pair for one bound early process and register the
  /// peer object in the startup object directory with the full channel rights
  /// of a newly created channel. Charging both end objects to the child's job
  /// makes the fixed kernel-memory ownership of the bootstrap channel follow
  /// the process being started rather than the kernel's otherwise invisible
  /// boot actuator. When ring-polling account routing is present, the
  /// suspended process must already have a published account or acquire its
  /// one slot use here before the channel slot is taken; otherwise the pair
  /// is refused with no channel mutation. An account opened here is process
  /// lifetime state, so later boot-pair failure does not close it behind the
  /// process lifecycle's back.
  // Invariant: the slot is fresh, so only this machine can publish or close
  // its ends. Registration failure happens before any token escapes; both
  // creator references are then still present and are dropped exactly once.
  // Account publication is atomic and process-lifecycle owned; it is not a
  // reference of this channel pair.
  @_semantics("tarwin.context.any")
  public mutating func makePair(for process: UInt64) -> (child: End, peer: End)? {
    guard let state = unsafe processes.pointee.process(process) else { return nil }
    if let ringPollAccounts, unsafe ringPollAccounts.bufferAccount(for: state) == 0 {
      guard let accounts = unsafe channels.pointee.accounts,
        unsafe ringPollAccounts.openAccount(for: state, in: accounts) != nil
      else { return nil }
    }
    let ownerJob = unsafe state.pointee.job
    guard let slot = unsafe channels.pointee.create(ownerJob: ownerJob) else { return nil }
    let ends = unsafe channels.pointee.ends(of: slot)
    guard unsafe startupObjects.pointee.register(
      ends.a, rights: KernelChannelSpace.initialRights)
    else {
      unsafe releaseEndReference(ends.a)
      unsafe releaseEndReference(ends.b)
      return nil
    }
    bootProcess = process
    bootSlot = slot
    bootWriterVended = false
    return (End(slot: slot, side: .b), End(slot: slot, side: .a))
  }

  /// The kernel object identifier by which the boot registry and wiring name
  /// this end.
  @_semantics("tarwin.context.any")
  public func koid(of end: End) -> UInt64 {
    unsafe header(of: end).pointee.koid
  }

  /// Install `.b` as the child's bootstrap closeable handle with exactly
  /// Read, the bootstrap-channel rights `ChannelPair.preloadStartup` installs.
  /// The process must be the one `makePair` was given and its table must
  /// contain exactly the preinstalled evidence bound with it: empty for an
  /// ordinary early service, or the exact kernel-installed Resource handles
  /// tessera.init receives under section 9.4. The check is exact rather than a
  /// count so no accidental, borrowed, narrowed or wrong-object handle can be
  /// reinterpreted as part of the boot population. On success the child's
  /// creator reference becomes the installed handle's reference and is not
  /// released separately.
  // Invariant: the process lock inside `withTable` makes the initial-table
  // proof and installation one edge. The header is alive through the creator
  // reference until that edge either installs or leaves it untouched.
  @_semantics("tarwin.context.any")
  public mutating func installInitial(_ child: End, of process: UInt64) -> Bool {
    switch child.side {
    case .b: break
    case .a: return false
    }
    guard process == bootProcess, child.slot == bootSlot,
      let state = unsafe processes.pointee.process(process),
      let preinstalled = unsafe processes.pointee.preinstalled(of: process)
    else { return false }
    let header = unsafe header(of: child)
    let objects = unsafe self.objects
    let machine = self.machine
    var initialName: UInt64 = 0
    let installed = unsafe state.pointee.withTable(space: objects, machine: machine) {
      table, retirement in
      guard table.count == preinstalled.count else { return false }
      for index in 0..<preinstalled.count {
        let evidence = preinstalled.handles[index]
        switch table.reader.pinWithinEpoch(
          evidence.name, kind: evidence.kind, need: evidence.rights)
        {
        case .found(let grant):
          let valid = unsafe grant.header.pointee.koid == evidence.koid
            && grant.rights == evidence.rights
          unsafe grant.drop { unsafe retirement.retire($0) }
          guard valid else { return false }
        default:
          return false
        }
      }
      if case .installed(let name) = unsafe table.install(header, rights: TarwinRights.read) {
        initialName = name
        return true
      }
      return false
    }
    if installed {
      precondition(
        unsafe processes.pointee.recordBootstrap(
          process: process, endpoint: unsafe header.pointee.koid, name: initialName))
      unsafe releaseEndReference(header)
    }
    return installed
  }

  /// The object-identified startup-write transport for `.a`. It writes through
  /// the real channel pair while resolving every wiring object identifier in
  /// the pinned boot startup object directory.
  // Invariant: called only in the same serialized boot step as `makePair`; the
  // peer creator reference is still held, so the end and pair are alive.
  @_semantics("tarwin.context.any")
  public mutating func writer(for peer: End) -> Write {
    switch peer.side {
    case .a: break
    case .b: preconditionFailure("bootstrap child end cannot carry the kernel startup write")
    }
    guard peer.slot == bootSlot, !bootWriterVended else {
      preconditionFailure("bootstrap startup writer requested twice or for a stale pair")
    }
    guard let state = unsafe processes.pointee.process(bootProcess) else {
      preconditionFailure("bootstrap write requested for an unbound early process")
    }
    bootWriterVended = true
    let owner = unsafe KernelBootStartupWriteOwner(
      channels: channels, objects: objects, end: header(of: peer), process: state,
      staging: staging, machine: machine)
    return unsafe BootStartupChannelWrite(
      owner: owner, end: .a, objects: UnsafePointer(startupObjects))
  }

  /// Close one kernel end after a pre-publication boot failure. For the peer
  /// this withdraws the object-directory registration before the reference is
  /// dropped, so no later startup write can resolve a pointer whose boot-chain
  /// lifetime has ended.
  // Invariant: exactly the creator/boot-chain reference documented on the end
  // remains at this point; it is dropped once.
  @_semantics("tarwin.context.any")
  public mutating func closeKernelEnd(_ end: End) {
    let header = unsafe header(of: end)
    switch end.side {
    case .a:
      let endpoint = unsafe header.pointee.koid
      precondition(unsafe startupObjects.pointee.unregister(endpoint))
    case .b:
      break
    }
    unsafe releaseEndReference(header)
  }

  /// Close the still kernel-held bootstrap peer endpoint the completed wiring
  /// never consumed. The endpoint must still be the registered `.a` object of
  /// one of this machine's bootstrap pairs; terminal cleanup has already
  /// retired it in the boot-service registry, so the destruction hook's
  /// ordinary channel close routing cannot withdraw that service as a death.
  /// Unlike `releaseConsumedEndpoint` there is no moved message capability:
  /// dropping this reference really closes the endpoint while leaving the
  /// already published startup message to drain through the child end.
  // Invariant: exactly the boot-chain reference documented on the endpoint
  // remains here. The directory borrow is withdrawn before that reference is
  // released, and terminal cleanup runs at most once for the endpoint.
  @_semantics("tarwin.context.any")
  public mutating func closeKernelEndpoint(_ endpoint: UInt64) {
    guard let object = unsafe startupObjects.pointee.lookup(endpoint),
      unsafe channels.pointee.owns(object.header)
    else {
      preconditionFailure("unconsumed bootstrap endpoint was not a registered kernel channel end")
    }
    precondition(unsafe startupObjects.pointee.unregister(endpoint))
    unsafe releaseEndReference(object.header)
  }

  /// Release the kernel's exactly-once-consumed peer endpoint after its
  /// startup write published. The endpoint token must still resolve in the
  /// startup object directory; the registration is withdrawn and the creator/
  /// boot-chain reference dropped in the same serialized boot edge. The
  /// published message now owns the moved endpoint capability, so this release
  /// must not itself destroy a correctly written channel end.
  // Invariant: the boot validator's exactly-once rule means this runs at most
  // once for the endpoint. The directory borrow is withdrawn before the only
  // reference that made that borrow safe is released.
  @_semantics("tarwin.context.any")
  public mutating func releaseConsumedEndpoint(_ endpoint: UInt64) {
    guard let object = unsafe startupObjects.pointee.lookup(endpoint),
      unsafe channels.pointee.owns(object.header)
    else {
      preconditionFailure("consumed bootstrap endpoint was not a registered kernel channel end")
    }
    precondition(unsafe startupObjects.pointee.unregister(endpoint))
    unsafe releaseEndReference(object.header)
  }
}
