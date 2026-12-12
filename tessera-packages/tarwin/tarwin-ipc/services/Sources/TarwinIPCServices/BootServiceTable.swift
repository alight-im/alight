import TarwinIPC

/// One slot of the boot service table. The kernel never shares it with
/// users; all mutable fields change only inside `BootServiceTable`, whose
/// caller serializes every operation. A slot can sit on three hash chains
/// at once — by name, by endpoint and by process — so it carries one
/// prev/next pair for each, plus the bucket index of every chain it is on,
/// which makes withdrawal constant time with no scan.
public struct BootServiceSlot {
  /// Bumped each time the slot is reused, so a token of a withdrawn or
  /// overwritten registration can never match a later one.
  var generation: UInt32 = 1
  var active = false
  /// The kernel object identifiers of the service's process and of the
  /// bootstrap channel end the kernel wrote its startup message through.
  /// The process is nonzero while the registration is active; the endpoint
  /// becomes zero when its consumer takes it or terminal cleanup closes it,
  /// with `consumedEndpoint` or `closedEndpoint` keeping the exact end until
  /// withdrawal or an unpublished-write rollback.
  var process: UInt64 = 0
  var endpoint: UInt64 = 0
  /// The endpoint whose consumption has not either been rolled back or made
  /// unreachable by withdrawal. Keeping it is what makes rollback exact: a
  /// caller cannot turn a consumed end into a different endpoint.
  var consumedEndpoint: UInt64 = 0
  /// The endpoint terminally closed because the completed boot wiring never
  /// consumed it. This state is distinct from consumption: no startup message
  /// owns the capability, and endpoint reverse lookup is retired before the
  /// deliberate kernel close can be mistaken for a boot-service death.
  var closedEndpoint: UInt64 = 0
  var nameLength = 0
  var name = InlineArray<64, UInt8>(repeating: 0)
  // Chain links, -1 ends a chain. The head of each chain lives in the
  // matching bucket array the owner supplies at initialization.
  var nameBucket = -1, namePrevious = -1, nameNext = -1
  var endpointBucket = -1, endpointPrevious = -1, endpointNext = -1
  var processBucket = -1, processPrevious = -1, processNext = -1
  var nextFree = -1

  public init() {}
}

/// What one active registration says, copied out under the caller's
/// serialization. The token is how a later withdrawal proves it is removing
/// the registration it means, never a reused slot. `endpoint` is zero after
/// the peer end was consumed into a startup message or terminally closed as
/// unconsumed boot-chain residue; the table keeps the exact identity
/// internally as ownership evidence until withdrawal.
public struct BootServiceRegistration: Equatable {
  public let token: UInt64
  public let process: UInt64
  public let endpoint: UInt64

  public init(token: UInt64, process: UInt64, endpoint: UInt64) {
    self.token = token
    self.process = process
    self.endpoint = endpoint
  }
}

/// The outcome of registering one kernel-started service. `registered`
/// carries the generation-checked withdrawal token and the registered object
/// identities; `conflictingObject` refuses a process or endpoint identifier
/// a live registration already holds, because accepting one twice would make
/// death attribution ambiguous (IP-101).
public enum BootServiceRegisterOutcome: Equatable {
  case registered(BootServiceRegistration)
  case invalidName
  case duplicate
  /// The process or endpoint object identifier already belongs to a live
  /// registration. Kernel object identifiers are unique, so accepting one
  /// twice would make death attribution ambiguous; the refusal is exact
  /// rather than treating the composition's broken identity input as a
  /// duplicate name.
  case conflictingObject
  case noSpace
  /// tessera.init has taken over service supervision and the kernel-owned
  /// boot window is terminally closed. The refusal dominates even malformed
  /// input because no post-handoff bytes can create boot-window attribution.
  case bootWindowClosed
}

/// Exact evidence of the handoff at which tessera.init takes over service
/// supervision. The transition itself is constant-time: the table remains
/// pinned, but every lookup and mutation of the kernel-owned boot registry is
/// terminally inert after it. `registrations`, `consumedEndpoints` and
/// `closedEndpoints` are the frozen census of what init received
/// responsibility for, not a scan repeated at every query. `newlyEnded` is
/// false for an idempotent repeated handoff edge; the census is repeated
/// then because it cannot change after the first edge.
public struct BootServiceHandoff: Equatable {
  public let newlyEnded: Bool
  public let registrations: Int
  public let consumedEndpoints: Int
  /// Registered bootstrap peer ends the completed wiring never consumed and
  /// whose kernel-held references were therefore terminally closed before or
  /// during boot-chain completion. They are not consumption: no startup
  /// message owns them.
  public let closedEndpoints: Int

  /// Registered bootstrap peer ends not transferred into startup messages.
  /// This complement includes terminally closed endpoints; use
  /// `openEndpoints` for ends still capable of endpoint reverse lookup.
  public var unconsumedEndpoints: Int { registrations - consumedEndpoints }

  /// Registered bootstrap peer ends neither transferred nor terminally
  /// closed. A completed production boot chain leaves none open; a handoff
  /// taken before chain completion can still report them exactly.
  public var openEndpoints: Int { registrations - consumedEndpoints - closedEndpoints }

  @_semantics("tarwin.context.any")
  public init(
    newlyEnded: Bool, registrations: Int, consumedEndpoints: Int, closedEndpoints: Int = 0
  ) {
    self.newlyEnded = newlyEnded
    self.registrations = registrations
    self.consumedEndpoints = consumedEndpoints
    self.closedEndpoints = closedEndpoints
  }
}

/// The kernel's registry of the services it starts itself (Tarwin section
/// 6.1): a bounded table in fixed storage the composition pins at boot.
/// Registration happens once per service as its process is created;
/// discovery is a lookup by exact name when the kernel composes a startup
/// message whose entries reference another early service, and a reverse
/// lookup by endpoint or process when one of them dies before init took
/// over — the boot chain treats either as a failed boot, but the table
/// still comes back exact so a debug boot can report which service it was.
///
/// Every operation is constant time in the number of unrelated services:
/// a slot comes from the free chain, a name or object identifier walks one
/// hash chain, withdrawal unchains through the embedded prev/next pairs,
/// the supervision handoff is one terminal flag transition, and nothing
/// scans the slots. The table has no lock of its own; the caller serializes
/// it like the other IPC tables, in the channels' lock domain or the boot
/// CPU's single-threaded composition.
///
/// `endBootWindow` is the exact edge at which init has the service channels
/// section 30.2 rule 3 makes it responsible for. It does not scan or destroy
/// the registry: the census stays readable as evidence while lookups and
/// mutations become inert in the same serialized transition, so a death
/// ordered before the edge is kernel-fatal attribution and one ordered after
/// it belongs to init. Registration state is never reused after handoff;
/// the boot table is pinned boot-window storage rather than a general service
/// broker.
@safe
public struct BootServiceTable {
  private let slots: IPCPinnedSlab<BootServiceSlot>
  /// Head-of-chain buckets, one per slot, for each of the three chains.
  private let nameBuckets: UnsafeMutableBufferPointer<Int32>
  private let endpointBuckets: UnsafeMutableBufferPointer<Int32>
  private let processBuckets: UnsafeMutableBufferPointer<Int32>
  private var freeHead = -1
  /// Whether the kernel-owned boot window still interprets this table. Once
  /// false it never becomes true again; registration slots remain as frozen
  /// census evidence but no lookup treats them as live attribution.
  private var windowOpen = true
  /// Registrations in the table. While the window is open this is the live
  /// count; after `endBootWindow` it is the frozen handoff census.
  public private(set) var count = 0
  /// Registrations whose bootstrap peer endpoint had been consumed into a
  /// startup message and not restored by an unpublished-write rollback.
  /// Maintained incrementally so the handoff census never scans slots.
  public private(set) var consumedEndpointCount = 0
  /// Registrations whose unconsumed bootstrap peer endpoint was terminally
  /// closed as kernel-held boot-chain residue. The transition is deliberate,
  /// exactly once and distinct from consumption; it is counted incrementally
  /// for the same scan-free handoff census.
  public private(set) var closedEndpointCount = 0

  /// Whether the kernel-owned boot window is open. False is terminal: init
  /// has taken over service supervision and this table no longer attributes
  /// process or endpoint death.
  public var bootWindowIsOpen: Bool {
    @_semantics("tarwin.context.any") get { windowOpen }
  }

  /// The three bucket arrays are storage of exactly the slot count each,
  /// pinned for the table's life. Nil when the sizes disagree or there is
  /// no slot.
  // Invariant: The caller's promise above, taken once; after initialization
  // every bucket word belongs to the table.
  @_semantics("tarwin.context.any")
  public init?(
    slots storage: UnsafeMutableBufferPointer<BootServiceSlot>,
    nameBuckets: UnsafeMutableBufferPointer<Int32>,
    endpointBuckets: UnsafeMutableBufferPointer<Int32>,
    processBuckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard storage.count > 0, storage.count < 1 << 16,
      nameBuckets.count == storage.count,
      endpointBuckets.count == storage.count,
      processBuckets.count == storage.count
    else { return nil }
    self.slots = unsafe IPCPinnedSlab(storage)
    unsafe self.nameBuckets = nameBuckets
    unsafe self.endpointBuckets = endpointBuckets
    unsafe self.processBuckets = processBuckets
    for index in nameBuckets.indices {
      unsafe nameBuckets[index] = -1
      unsafe endpointBuckets[index] = -1
      unsafe processBuckets[index] = -1
    }
    for index in storage.indices {
      unsafe storage[index].nextFree = index + 1 < storage.count ? index + 1 : -1
    }
    freeHead = 0
  }

  public var capacity: Int {
    @_semantics("tarwin.context.any") get { slots.count }
  }

  /// End the kernel-owned boot-service window because tessera.init has taken
  /// over service supervision. The first edge is terminal and idempotence is
  /// exact: later calls change nothing and report the same frozen census with
  /// `newlyEnded == false`. The operation deliberately performs no slot scan
  /// or withdrawal; live/death interpretation stops with the flag while the
  /// fixed registration records remain immutable census evidence in pinned
  /// storage.
  // Invariant: caller serialization is the same as every other table mutation;
  // ordering this edge against process termination is the composition's lock.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func endBootWindow() -> BootServiceHandoff {
    let newly = windowOpen
    windowOpen = false
    return BootServiceHandoff(
      newlyEnded: newly, registrations: count, consumedEndpoints: consumedEndpointCount,
      closedEndpoints: closedEndpointCount)
  }

  // Invariant: the modulus is the nonzero slot count, so the reduction is
  // a bucket of each array.
  @inline(__always)
  private func bucket(ofKoid koid: UInt64) -> Int {
    var mix = koid &* 0x9e37_79b9_7f4a_7c15
    mix ^= mix >> 29
    mix = mix &* 0xbf58_476d_1ce4_e5b9
    mix ^= mix >> 32
    return Int(mix % UInt64(slots.count))
  }

  @inline(__always)
  private func bucket(ofHash hash: UInt64) -> Int {
    Int((hash ^ (hash >> 32)) % UInt64(slots.count))
  }

  /// Whether the registered name of slot `index` is exactly `query`,
  /// compared in full. Reads go through the slab's own indexed accessor, so
  /// no pointer into the inline storage ever escapes.
  @inline(__always)
  private func nameMatches(_ index: Int, _ query: UnsafeRawBufferPointer) -> Bool {
    guard slots[index].nameLength == query.count else { return false }
    var difference: UInt8 = 0
    for byte in 0..<query.count {
      difference |= unsafe slots[index].name[byte] ^ query[byte]
    }
    return difference == 0
  }

  @inline(__always)
  private func token(of index: Int) -> UInt64 {
    UInt64(slots[index].generation) << 32 | UInt64(index + 1)
  }

  /// Register `name` while the kernel-owned boot window is open, for a
  /// service whose process object is `process` and whose bootstrap peer end
  /// is `endpoint`. After `endBootWindow` every call is `.bootWindowClosed`.
  /// Once per name among the live registrations: a duplicate of an active
  /// registration is refused. A withdrawn name may register again — withdrawal
  /// happens only on a boot-fatal death attribution, so a correct boot never
  /// re-registers, and fixed storage cannot hold a tombstone per name forever; the
  /// generation-checked token is what keeps a stale token of the first
  /// registration from ever matching the second (decision IP-098).
  // Invariant: every index written into a chain or the free chain is a slot
  // of the slab: it came from this table's own free chain or buckets.
  @_semantics("tarwin.context.any")
  public mutating func register(
    name: UnsafeRawBufferPointer, process: UInt64, endpoint: UInt64
  ) -> BootServiceRegisterOutcome {
    guard windowOpen else { return .bootWindowClosed }
    guard unsafe BootServiceName.valid(name), process != 0, endpoint != 0 else {
      return .invalidName
    }
    let hash = unsafe BootServiceName.hash(name)
    let nameBucket = bucket(ofHash: hash)
    var cursor = unsafe Int(nameBuckets[nameBucket])
    while cursor >= 0 {
      let slot = slots[cursor]
      if slot.active, unsafe nameMatches(cursor, name) {
        return .duplicate
      }
      cursor = slot.nameNext
    }
    // Object identifiers name exactly one kernel object for the whole boot.
    // A live registration holding either one — even an endpoint already
    // consumed into a startup message, whose object still exists in its
    // consumer — would make death attribution ambiguous, so refuse the
    // composition's broken input before taking a slot. Each check is the
    // same one-chain walk discovery performs.
    guard !endpointObjectIsHeld(endpoint), lookupProcess(process) == nil else {
      return .conflictingObject
    }
    guard freeHead >= 0 else { return .noSpace }
    let index = freeHead
    freeHead = slots[index].nextFree

    slots[index].generation &+= 1
    if slots[index].generation == 0 { slots[index].generation = 1 }
    slots[index].active = true
    slots[index].process = process
    slots[index].endpoint = endpoint
    slots[index].consumedEndpoint = 0
    slots[index].closedEndpoint = 0
    slots[index].nameLength = name.count
    for byte in 0..<64 {
      slots[index].name[byte] = unsafe byte < name.count ? name[byte] : 0
    }
    slots[index].nextFree = -1

    // Head-insert into the three chains.
    let nameHead = unsafe Int(nameBuckets[nameBucket])
    slots[index].nameBucket = nameBucket
    slots[index].namePrevious = -1
    slots[index].nameNext = nameHead
    if nameHead >= 0 { slots[nameHead].namePrevious = index }
    unsafe nameBuckets[nameBucket] = Int32(index)

    let endpointChain = bucket(ofKoid: endpoint)
    let endpointHead = unsafe Int(endpointBuckets[endpointChain])
    slots[index].endpointBucket = endpointChain
    slots[index].endpointPrevious = -1
    slots[index].endpointNext = endpointHead
    if endpointHead >= 0 { slots[endpointHead].endpointPrevious = index }
    unsafe endpointBuckets[endpointChain] = Int32(index)

    let processChain = bucket(ofKoid: process)
    let processHead = unsafe Int(processBuckets[processChain])
    slots[index].processBucket = processChain
    slots[index].processPrevious = -1
    slots[index].processNext = processHead
    if processHead >= 0 { slots[processHead].processPrevious = index }
    unsafe processBuckets[processChain] = Int32(index)

    count += 1
    return .registered(
      BootServiceRegistration(token: token(of: index), process: process, endpoint: endpoint))
  }

  /// The registration of exactly `name`, or nil. Constant time in the
  /// number of unrelated services: one hash, one chain walk among the
  /// names that share its bucket, byte comparison only inside it.
  @_semantics("tarwin.context.any")
  public func lookup(name: UnsafeRawBufferPointer) -> BootServiceRegistration? {
    guard windowOpen, unsafe BootServiceName.valid(name) else { return nil }
    var cursor = unsafe Int(nameBuckets[bucket(ofHash: BootServiceName.hash(name))])
    while cursor >= 0 {
      let slot = slots[cursor]
      if slot.active, unsafe nameMatches(cursor, name) {
        return BootServiceRegistration(
          token: token(of: cursor), process: slot.process, endpoint: slot.endpoint)
      }
      cursor = slot.nameNext
    }
    return nil
  }

  /// Whether any live registration owns `endpoint`, whether or not that
  /// end is still discoverable. Consumption retires discovery, never the
  /// object: the consumer's startup message now carries it, so the same
  /// object identifier remains held until the owning registration dies.
  @inline(__always)
  private func endpointObjectIsHeld(_ endpoint: UInt64) -> Bool {
    guard endpoint != 0 else { return false }
    var cursor = unsafe Int(endpointBuckets[bucket(ofKoid: endpoint)])
    while cursor >= 0 {
      let slot = slots[cursor]
      if slot.active, slot.endpoint == endpoint || slot.consumedEndpoint == endpoint
        || slot.closedEndpoint == endpoint
      {
        return true
      }
      cursor = slot.endpointNext
    }
    return false
  }

  /// The registration whose open, unconsumed bootstrap peer end is `endpoint`,
  /// or nil. Consumed and terminally closed ends remain on this chain as
  /// ownership evidence but never answer discovery: exactly one startup
  /// message may carry one end, and deliberate chain cleanup is not death.
  @_semantics("tarwin.context.any")
  public func lookupEndpoint(_ endpoint: UInt64) -> BootServiceRegistration? {
    guard windowOpen, endpoint != 0 else { return nil }
    var cursor = unsafe Int(endpointBuckets[bucket(ofKoid: endpoint)])
    while cursor >= 0 {
      let slot = slots[cursor]
      if slot.active, slot.endpoint == endpoint {
        return BootServiceRegistration(
          token: token(of: cursor), process: slot.process, endpoint: slot.endpoint)
      }
      cursor = slot.endpointNext
    }
    return nil
  }

  /// Whether `endpoint` is the bootstrap peer object identity of any live
  /// registration, open, consumed or terminally closed. Resolution uses this
  /// admission question for kernel-object entries: such an entry may name a
  /// resource, job or node, but never the endpoint whose ownership the
  /// service-peer wiring rules govern exactly once. Consumed and closed
  /// identities count because object identifiers are never reused and their
  /// ownership state must not be rewritten by a second representation.
  @_semantics("tarwin.context.any")
  public func endpointObjectIsRegistered(_ endpoint: UInt64) -> Bool {
    endpointObjectIsHeld(endpoint)
  }

  /// The registration whose process is `process`, or nil.
  @_semantics("tarwin.context.any")
  public func lookupProcess(_ process: UInt64) -> BootServiceRegistration? {
    guard windowOpen, process != 0 else { return nil }
    var cursor = unsafe Int(processBuckets[bucket(ofKoid: process)])
    while cursor >= 0 {
      let slot = slots[cursor]
      if slot.active, slot.process == process {
        return BootServiceRegistration(
          token: token(of: cursor), process: slot.process, endpoint: slot.endpoint)
      }
      cursor = slot.processNext
    }
    return nil
  }

  /// Copy the registered name of the slot `token` names into `out`,
  /// answering the name's full length — at most 64 — or nil when the
  /// token is stale or dead or the boot window has ended. The copy is at
  /// most `out.count` bytes; the full length lets a short buffer report
  /// the truncation exactly. This
  /// is how a death or close attribution names its service without the
  /// table ever sharing its inline storage.
  @_semantics("tarwin.context.any")
  public func copyName(of token: UInt64, into out: UnsafeMutableBufferPointer<UInt8>) -> Int? {
    guard windowOpen else { return nil }
    let low = token & 0xffff_ffff
    guard low >= 1, low <= UInt64(slots.count) else { return nil }
    let index = Int(low - 1)
    let slot = slots[index]
    guard slot.active, slot.generation == UInt32(token >> 32) else { return nil }
    var written = 0
    while written < out.count, written < slot.nameLength {
      unsafe out[written] = slots[index].name[written]
      written += 1
    }
    return slot.nameLength
  }

  /// Mark the registration `token` names as consumed: its bootstrap peer
  /// end has been handed to whoever the boot wiring named for it (init, in
  /// the one wirings a boot chain uses), so the kernel no longer holds it
  /// and the endpoint reverse lookup must never return it again. The
  /// registration itself stays live — the service's process is still
  /// registered — and the consumption is exactly once. False answers a
  /// second consume of the same registration, consumption of an endpoint
  /// already consumed through any registration, or any use after the boot
  /// window ended. This is what keeps one bootstrap peer end from ever
  /// being written into two startup messages.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func consumeEndpoint(token: UInt64) -> Bool {
    guard windowOpen else { return false }
    let low = token & 0xffff_ffff
    guard low >= 1, low <= UInt64(slots.count) else { return false }
    let index = Int(low - 1)
    let generation = UInt32(token >> 32)
    let slot = slots[index]
    guard slot.active, slot.generation == generation, slot.endpoint != 0 else { return false }

    // Keep the slot on the endpoint chain. Discovery compares only
    // `endpoint`, which becomes zero here, while ownership conflict compares
    // `consumedEndpoint` as well: the object has moved to its consumer, not
    // ceased to exist. Withdrawal still unchains in constant time through
    // the same embedded pair.
    slots[index].consumedEndpoint = slot.endpoint
    slots[index].endpoint = 0
    consumedEndpointCount += 1
    return true
  }

  /// Put back an endpoint consumed by a startup resolution whose write then
  /// failed before publication. This is not a second use of the endpoint and
  /// it is never a way to take back an endpoint that a startup message did
  /// publish: the transport's failures before `publish` move nothing, so the
  /// kernel still owns the end and discovery must still be able to find it.
  /// True only when the boot window is open, the live generation-checked
  /// registration is in the consumed state and no other registration holds
  /// the endpoint.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func restoreConsumedEndpoint(token: UInt64, endpoint: UInt64) -> Bool {
    guard windowOpen, endpoint != 0 else { return false }
    let low = token & 0xffff_ffff
    guard low >= 1, low <= UInt64(slots.count) else { return false }
    let index = Int(low - 1)
    let generation = UInt32(token >> 32)
    let slot = slots[index]
    guard slot.active, slot.generation == generation, slot.endpoint == 0,
      slot.consumedEndpoint == endpoint, lookupEndpoint(endpoint) == nil
    else { return false }

    // The chain links never left: consumption changed discoverability, not
    // ownership. Restoring the unpublished write is therefore exactly the
    // inverse state transition, with no second insertion.
    slots[index].endpoint = endpoint
    slots[index].consumedEndpoint = 0
    consumedEndpointCount -= 1
    return true
  }

  /// Retire the still kernel-held, unconsumed bootstrap peer endpoint of the
  /// registration `token` names because the completed wiring never handed it
  /// to a consumer. True only for the live generation-checked registration
  /// whose discoverable endpoint is exactly `endpoint`. The transition is
  /// made before the machine deliberately closes that end: endpoint reverse
  /// lookup is already inert, so the close cannot be attributed as the
  /// service dying, while process reverse lookup and the registration itself
  /// remain live for supervision handoff.
  ///
  /// This is not consumption and does not decrement the registration census.
  /// The endpoint identity remains on the endpoint chain as boot evidence;
  /// `endpoint` becomes zero so neither discovery nor a second terminal close
  /// can use it again.
  // Invariant: the caller holds the same serialization as registration and
  // invokes the machine's exact close immediately after a true answer. The
  // chain links deliberately remain in place, as they do for consumption.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func closeUnconsumedEndpoint(token: UInt64, endpoint: UInt64) -> Bool {
    guard windowOpen, endpoint != 0 else { return false }
    let low = token & 0xffff_ffff
    guard low >= 1, low <= UInt64(slots.count) else { return false }
    let index = Int(low - 1)
    let generation = UInt32(token >> 32)
    let slot = slots[index]
    guard slot.active, slot.generation == generation, slot.endpoint == endpoint,
      slot.consumedEndpoint == 0, slot.closedEndpoint == 0
    else { return false }

    slots[index].closedEndpoint = endpoint
    slots[index].endpoint = 0
    closedEndpointCount += 1
    return true
  }

  /// Withdraw the registration `token` names; true when the boot window is
  /// open and it was live. The slot returns to the free chain, every chain
  /// drops it in constant time through the embedded pairs, and no later
  /// lookup or withdrawal can
  /// return it again.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func withdraw(token: UInt64) -> Bool {
    guard windowOpen else { return false }
    let low = token & 0xffff_ffff
    guard low >= 1, low <= UInt64(slots.count) else { return false }
    let index = Int(low - 1)
    let generation = UInt32(token >> 32)
    let slot = slots[index]
    guard slot.active, slot.generation == generation else { return false }

    // Unchain from each of the three buckets through the embedded pairs.
    // Written out per chain: the kernel profile keeps this file free of key
    // paths, and the three blocks are six lines each.
    if slot.namePrevious >= 0 {
      slots[slot.namePrevious].nameNext = slot.nameNext
    } else {
      unsafe nameBuckets[slot.nameBucket] = Int32(slot.nameNext)
    }
    if slot.nameNext >= 0 {
      slots[slot.nameNext].namePrevious = slot.namePrevious
    }
    // The endpoint chain still holds consumed ends as ownership evidence;
    // withdrawal is where every version of the object identity leaves it.
    if slot.endpointBucket >= 0 {
      if slot.endpointPrevious >= 0 {
        slots[slot.endpointPrevious].endpointNext = slot.endpointNext
      } else {
        unsafe endpointBuckets[slot.endpointBucket] = Int32(slot.endpointNext)
      }
      if slot.endpointNext >= 0 {
        slots[slot.endpointNext].endpointPrevious = slot.endpointPrevious
      }
    }
    if slot.processPrevious >= 0 {
      slots[slot.processPrevious].processNext = slot.processNext
    } else {
      unsafe processBuckets[slot.processBucket] = Int32(slot.processNext)
    }
    if slot.processNext >= 0 {
      slots[slot.processNext].processPrevious = slot.processPrevious
    }

    slots[index].nameBucket = -1
    slots[index].namePrevious = -1
    slots[index].nameNext = -1
    slots[index].endpointBucket = -1
    slots[index].endpointPrevious = -1
    slots[index].endpointNext = -1
    slots[index].processBucket = -1
    slots[index].processPrevious = -1
    slots[index].processNext = -1
    if slot.consumedEndpoint != 0 { consumedEndpointCount -= 1 }
    if slot.closedEndpoint != 0 { closedEndpointCount -= 1 }
    slots[index].active = false
    slots[index].process = 0
    slots[index].endpoint = 0
    slots[index].consumedEndpoint = 0
    slots[index].closedEndpoint = 0
    slots[index].nameLength = 0
    slots[index].nextFree = freeHead
    freeHead = index
    count -= 1
    return true
  }
}
