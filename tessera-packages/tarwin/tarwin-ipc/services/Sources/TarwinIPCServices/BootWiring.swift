/// What one entry of one early service's startup message carries, as the
/// boot wiring describes it before any object exists. The wiring is boot
/// configuration, not policy invented here: the spec fixes the services
/// (Tarwin section 6.1: `tessera.init`, `devicekit.manager`, the
/// boot-device storage drivers) and what init is given (section 9.4: the
/// resources); how the kernel-started services reach one another is the
/// composition's wiring, expressed in these entries.
public enum BootEntryKind: UInt8 {
  /// A kernel object the composition mints for the service: a resource of
  /// section 9.4 for init, the root node or the service's own job for the
  /// system processes of LibTessera section 11.5. `operand` is the
  /// composition's ordinal for it, opaque here. The object it resolves to
  /// may not be any bootstrap peer endpoint: those endpoints move only
  /// through `servicePeer` consumption, never through this ordinary object
  /// representation.
  case kernelObject = 0
  /// The bootstrap peer end of another early service: the entry is how one
  /// kernel-started service discovers and reaches another before any
  /// broker exists — init's wiring names every other service this way, so
  /// init holds a channel to each process it must watch and restart
  /// (section 30.2 rule 3). `operand` is the service's index in the wiring.
  case servicePeer = 1
}

public struct BootWiringEntry {
  public var tag: UInt32 = 0
  public var kind: BootEntryKind = .kernelObject
  public var operand: UInt32 = 0

  public init(tag: UInt32, kind: BootEntryKind, operand: UInt32) {
    self.tag = tag
    self.kind = kind
    self.operand = operand
  }
}

/// One service of the boot wiring: its boot-set program name and the
/// startup entries the kernel writes into its bootstrap channel. `entries`
/// is a slice of one backing array the whole wiring shares, so the wiring
/// itself is fixed storage wherever the composition keeps it.
@safe
public struct BootWiringService {
  public var name: UnsafeRawBufferPointer
  public var entries: UnsafeBufferPointer<BootWiringEntry>

  public init(name: UnsafeRawBufferPointer, entries: UnsafeBufferPointer<BootWiringEntry>) {
    unsafe self.name = name
    unsafe self.entries = entries
  }
}

public enum BootWiringVerdict: Equatable {
  case valid
  /// A service name is empty, malformed or longer than the table's bound,
  /// or two services carry the same name.
  case invalidName
  /// One service's entries exceed the startup message's 64, repeat a tag,
  /// use a tag outside the valid ranges or carry a kind byte the wire does
  /// not define.
  case invalidEntries
  /// A servicePeer entry names a service index outside the wiring.
  case unresolvedReference
  /// Two entries — anywhere in the wiring — would consume the same
  /// service's bootstrap peer end. One end has exactly one consumer.
  case sharedPeer
  /// The reference graph has a cycle: no start order can write every
  /// startup message after the services it references are registered.
  case cyclic
}

public enum BootWiring {

  /// Validate a whole wiring. Cheap, once, at boot; the service count is
  /// bounded by the table the composition pins, so the quadratic name and
  /// reference comparisons are constant-bounded — the wiring of section
  /// 6.1 holds a handful of services, and the table's ceiling is fixed.
  @_semantics("tarwin.context.any")
  public static func validate(
    _ services: UnsafeBufferPointer<BootWiringService>
  ) -> BootWiringVerdict {
    guard services.count > 0 else { return .invalidName }
    // The service count is bounded by the same ceiling the table and the
    // cycle proof use; a larger wiring is malformed as a whole.
    guard services.count <= 64 else { return .invalidEntries }
    for index in services.indices {
      let service = unsafe services[index]
      guard unsafe BootServiceName.valid(service.name) else { return .invalidName }
      for other in 0..<index {
        if unsafe BootServiceName.same(service.name, services[other].name) {
          return .invalidName
        }
      }
      let entries = unsafe service.entries
      guard entries.count <= 64 else { return .invalidEntries }
      for entry in entries.indices {
        let wire = unsafe entries[entry]
        guard (1...16).contains(wire.tag) || wire.tag >= 4096 else { return .invalidEntries }
        for earlier in 0..<entry where unsafe entries[earlier].tag == wire.tag {
          return .invalidEntries
        }
        if wire.kind == .servicePeer, Int(wire.operand) >= services.count {
          return .unresolvedReference
        }
      }
    }
    // One peer end, one consumer: count the references to each service.
    for target in services.indices {
      var references = 0
      for index in services.indices {
        let service = unsafe services[index]
        let entries = unsafe service.entries
        for entry in entries.indices {
          let wire = unsafe entries[entry]
          if wire.kind == .servicePeer, Int(wire.operand) == target {
            references += 1
          }
        }
      }
      if references > 1 { return .sharedPeer }
    }
    // No cycles, of any length: a wiring whose references cannot be
    // ordered is no wiring, and the validator is where the boot chain
    // refuses it — `startOrder` below then never fails on a validated
    // wiring. The proof is the same repeated selection the start order
    // uses, over the reference bitmask: a service is placeable when
    // everything it references is already placed, and a cycle — a
    // self-reference included, whose own bit never leaves the unplaced
    // set — strands its members forever.
    let masks = unsafe referenceMasks(services)
    if unsafe selectOrder(services.count, masks: masks, into: nil) == nil {
      return .cyclic
    }
    return .valid
  }

  /// The reference graph of a validated-shape wiring as one bitmask per
  /// service: bit `b` of word `a` is set when service `a`'s entries
  /// reference service `b`, a self-reference included. At most 64 services
  /// make one word per service exact. Built once per ordering question;
  /// every placement scan after that is bitmask arithmetic rather than a
  /// walk through the entries.
  // Invariant: only services below `services.count` set bits, so no entry
  // of the wiring can name a bit outside the graph.
  @inline(__always)
  private static func referenceMasks(
    _ services: UnsafeBufferPointer<BootWiringService>
  ) -> InlineArray<64, UInt64> {
    var masks = InlineArray<64, UInt64>(repeating: 0)
    for index in services.indices {
      let entries = unsafe services[index].entries
      var mask: UInt64 = 0
      for entry in entries.indices {
        let wire = unsafe entries[entry]
        if wire.kind == .servicePeer, Int(wire.operand) < 64 {
          mask |= 1 &<< UInt64(wire.operand)
        }
      }
      masks[index] = mask
    }
    return masks
  }

  /// One pass of the repeated selection both the validator's cycle proof
  /// and `startOrder` share: at most 64 rounds, each placing every service
  /// whose references are all placed, answering the placement count — the
  /// service count when the graph ordered, less when a cycle stranded its
  /// members. When `order` is non-nil it must hold exactly the service
  /// count, and receives the indices in placement order. The selection is
  /// deterministic: within one round the lowest unplaced index goes first,
  /// so the answer never depends on iteration accidents.
  // Invariant: bit operations only below the service count, which the
  // callers bound to 64 — one word per service is exact.
  @inline(__always)
  private static func selectOrder(
    _ count: Int, masks: InlineArray<64, UInt64>, into order: UnsafeMutableBufferPointer<Int>?
  ) -> Int? {
    var placed: UInt64 = 0
    var placedCount = 0
    while placedCount < count {
      var roundPicked = false
      for candidate in 0..<count {
        let bit: UInt64 = 1 &<< UInt64(candidate)
        if placed & bit != 0 { continue }
        if masks[candidate] & ~placed == 0 {
          placed |= bit
          if let order = unsafe order {
            unsafe order[placedCount] = candidate
          }
          placedCount += 1
          roundPicked = true
        }
      }
      if !roundPicked { return nil }
    }
    return placedCount
  }

  /// The order of a wiring already proven valid. BootChain uses this after
  /// its own validation; the public entry point below validates first rather
  /// than silently ignoring an out-of-range reference while building the
  /// dependency masks.
  // Invariant: `order` is written only below the service count it was sized
  // for; the caller's validation bounded the count and every reference.
  @_semantics("tarwin.context.any")
  static func startOrderOfValidated(
    _ services: UnsafeBufferPointer<BootWiringService>,
    into order: UnsafeMutableBufferPointer<Int>
  ) -> Bool {
    guard order.count == services.count, !services.isEmpty, services.count <= 64 else {
      return false
    }
    return unsafe selectOrder(services.count, masks: referenceMasks(services), into: order) != nil
  }

  /// The order the kernel starts the services in: a referenced service
  /// always before everyone who references it, so when a startup message
  /// is written every service it names is already registered and its peer
  /// end is still the kernel's to give. `order` is caller storage of
  /// exactly `services.count` slots, filled with service indices when the
  /// answer is true; false means the wiring is invalid or its graph cannot
  /// be ordered.
  ///
  /// The sort is a bounded repeated selection over at most the table's
  /// fixed service capacity of 64; its cost never depends on anything
  /// outside the wiring.
  // Invariant: `placed` and `order` are written only below their count,
  // which is the service count every index here is reduced to.
  @_semantics("tarwin.context.any")
  public static func startOrder(
    _ services: UnsafeBufferPointer<BootWiringService>,
    into order: UnsafeMutableBufferPointer<Int>
  ) -> Bool {
    guard unsafe validate(services) == .valid else { return false }
    return unsafe startOrderOfValidated(services, into: order)
  }
}

/// Why resolving one startup entry failed. The cases are exact for the
/// boot-fatal panic record and never cascade: a missing kernel object, a
/// kernel-object token conflicting with bootstrap endpoint ownership, an
/// unregistered referenced service, a peer end an earlier write already
/// consumed (which means the boot ran out of order, because the validator
/// refuses shared peers) or output storage too small.
public enum BootEntryFailure: Equatable {
  /// The kernel object the composition was asked for does not exist.
  case missingObject
  /// The kernel object token is the bootstrap peer endpoint of a live boot
  /// service or of the service currently booting. That object is not an
  /// ordinary ordinal object: its exactly-once ownership is governed by
  /// `servicePeer` wiring, so admitting it through the kernel-object
  /// representation would bypass consumption and release.
  case conflictingObject
  /// The referenced service is not registered — it was never started, or
  /// its registration was withdrawn after a death.
  case unregisteredService
  /// The referenced service's peer end was already consumed by an earlier
  /// startup write. The wiring validator refuses shared peers, so reaching
  /// this means the boot ran out of order; either way the write must not
  /// happen.
  case consumedPeer
  /// The caller's output storage does not hold the service's entries.
  case outputTooSmall
}

/// The answer of resolving one service's startup entries: how many entries
/// resolved, or the first failure with its entry index.
public enum BootResolutionOutcome: Equatable {
  case resolved(Int)
  case failed(BootEntryFailure, Int)
}

/// The resolution half of one service's boot: turning the wiring's entries
/// into the object capabilities of its startup message through the registry,
/// and restoring the endpoints a failed boot step consumed so they remain
/// available to later early services (IP-102). Resolution consumes each
/// referenced peer end exactly once; restore is usable only before the
/// startup write has published, because a published message owns the
/// endpoints it carried.
public enum BootWiringResolution {

  /// Restore the peer endpoints of the first `limit` entries of one
  /// service's resolved wiring. This is the rollback half of the atomic
  /// batch: usable only before the startup write has published, because a
  /// published message owns the endpoints it carried. Entries that were
  /// never consumed restore as false and are ignored — after a failed boot
  /// step the caller needs the endpoints that were rolled back, not a
  /// second failure cascading out of cleanup.
  // Invariant: reads stay below both the wiring entry count and the handle
  // count; the table validates every token and consumed state itself.
  @_semantics("tarwin.context.any")
  static func restoreConsumedEndpoints(
    service: Int,
    wiring services: UnsafeBufferPointer<BootWiringService>,
    registry table: inout BootServiceTable,
    handles: UnsafeBufferPointer<UInt64>,
    entries limit: Int
  ) {
    guard service >= 0, service < services.count else { return }
    let entries = unsafe services[service].entries
    let upper = limit < entries.count ? limit : entries.count
    guard upper > 0 else { return }
    for index in 0..<upper {
      guard index < handles.count else { return }
      let entry = unsafe entries[index]
      guard entry.kind == .servicePeer else { continue }
      let target = Int(entry.operand)
      guard target < services.count,
        let registration = unsafe table.lookup(name: services[target].name)
      else { continue }
      _ = table.restoreConsumedEndpoint(
        token: registration.token, endpoint: unsafe handles[index])
    }
  }

  /// Resolve one service's startup entries into the concrete tag/handle
  /// list the privileged startup write carries. This is the boot chain's
  /// service discovery: `kernelObject` entries ask the composition for the
  /// object of that ordinal (a resource, the root node, a job), and
  /// `servicePeer` entries look the referenced service up in the registry
  /// by exact name and consume its bootstrap peer end — exactly once, so
  /// the consumer named by the wiring is the only process that ever holds
  /// it. `tags` and `handles` are caller storage of at least the service's
  /// entry count; the answer is how many entries were resolved, or the
  /// first failure with its entry index. `localEndpoint` is the peer end of
  /// the service currently booting, not yet present in the registry; zero
  /// is used only by resolution tests that intentionally have no such end.
  /// On any failure nothing is consumed: resolution is a dry run first and
  /// a consumption pass only when every entry resolved — a startup write
  /// that cannot be completed leaves every other service's wiring intact.
  /// The object ordinal is read exactly once, in the dry run, so a stateful
  /// or changing composition cannot pass the proof and then answer
  /// differently to the consumption pass.
  // Invariant: `tags`/`handles` are written only below the entry count the
  // caller sized them for; consumption happens only after the full dry run
  // resolved, keeping the exactly-once and all-or-nothing rules.
  @_semantics("tarwin.context.any")
  public static func resolve(
    service: Int,
    wiring services: UnsafeBufferPointer<BootWiringService>,
    registry table: inout BootServiceTable,
    object: (UInt32) -> UInt64?,
    tags: UnsafeMutableBufferPointer<UInt32>,
    handles: UnsafeMutableBufferPointer<UInt64>,
    localEndpoint: UInt64
  ) -> BootResolutionOutcome {
    guard service >= 0, service < services.count else {
      return .failed(.unregisteredService, 0)
    }
    let entries = unsafe services[service].entries
    guard tags.count >= entries.count, handles.count >= entries.count else {
      return .failed(.outputTooSmall, 0)
    }
    // Dry run: prove every entry before consuming anything, capturing the
    // concrete handle each entry will carry at the same time.
    for index in entries.indices {
      let entry = unsafe entries[index]
      switch entry.kind {
      case .kernelObject:
        guard let token = object(entry.operand), token != 0 else {
          return .failed(.missingObject, index)
        }
        // A bootstrap peer is not an ordinary object merely because its
        // object identifier is in the startup object directory. The registry
        // admission covers every endpoint of services already registered;
        // `localEndpoint` covers the service currently booting, which is not
        // registered until after its write. Admitting either here would move
        // the same endpoint without the servicePeer consumption edge and its
        // exactly-once kernel reference release.
        guard token != localEndpoint, !table.endpointObjectIsRegistered(token) else {
          return .failed(.conflictingObject, index)
        }
        unsafe handles[index] = token
      case .servicePeer:
        let target = Int(entry.operand)
        guard target < services.count else {
          return .failed(.unregisteredService, index)
        }
        guard let registration = unsafe table.lookup(name: services[target].name) else {
          return .failed(.unregisteredService, index)
        }
        // A registration whose endpoint is zero was already consumed; the
        // dry run refuses it here so the consumption pass below cannot
        // consume one service's peer and then fail on another's.
        guard registration.endpoint != 0 else {
          return .failed(.consumedPeer, index)
        }
        unsafe handles[index] = registration.endpoint
      }
    }
    // Consumption pass: every entry resolves, so now take the peer ends.
    for index in entries.indices {
      let entry = unsafe entries[index]
      if entry.kind == .servicePeer {
        let target = Int(entry.operand)
        guard let registration = unsafe table.lookup(name: services[target].name) else {
          unsafe restoreConsumedEndpoints(
            service: service, wiring: services, registry: &table,
            handles: UnsafeBufferPointer(start: handles.baseAddress, count: handles.count),
            entries: index)
          return .failed(.unregisteredService, index)
        }
        guard table.consumeEndpoint(token: registration.token) else {
          unsafe restoreConsumedEndpoints(
            service: service, wiring: services, registry: &table,
            handles: UnsafeBufferPointer(start: handles.baseAddress, count: handles.count),
            entries: index)
          return .failed(.consumedPeer, index)
        }
        unsafe handles[index] = registration.endpoint
      }
      unsafe tags[index] = entry.tag
    }
    return .resolved(entries.count)
  }
}
