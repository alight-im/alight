/// What one hardware performance counter measures across (Tarwin.md
/// section 22.10 rule 3).
public enum KMetalCounterScope: Equatable {
  /// Attributed to one context. Admitted only when the hardware isolates
  /// per-context attribution exactly; without that isolation a so-called
  /// context counter would leak every client's activity to its reader.
  case context
  /// Counts the whole adapter. It can reveal other clients' activity, so
  /// opening it requires the broader profiling authority, not only the GPU
  /// performance entitlement.
  case adapter
}

/// The family's access to the hardware counters of one adapter (Tarwin.md
/// section 22.10 rule 3). The table never keeps counter values: the device
/// is the counter, and a read answers what the hardware holds now.
public protocol KMetalCounterDevice: ~Copyable {
  /// The counter's current value, or nil when the device does not answer
  /// (the adapter is gone or the counter is stopped).
  mutating func readCounter(_ familyIndex: UInt64) -> UInt64?
  /// Zero the counter's state. False when the device did not reset it; the
  /// table then treats the counter as not safely reusable.
  mutating func resetCounter(_ familyIndex: UInt64) -> Bool
}

/// A client reference to one open counter. It names a slot and a generation
/// of one table; it resolves only in the context that opened it.
public struct KMetalCounter: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one hardware counter's registration and open
/// state. The registration is the driver's immutable fact of the device; the
/// open state is which context and epoch hold the counter now.
public struct KMetalCounterSlot {
  internal var generation: UInt64 = 0
  internal var live = false
  internal var familyIndex: UInt64 = 0
  internal var scope: KMetalCounterScope = .context
  internal var contextIsolated = false
  internal var open = false
  internal var openContext: UInt64 = 0
  internal var openEpoch: UInt64 = 0

  public init() {}
}

private let kMetalCounterIndexBits: UInt64 = 20
private let kMetalCounterIndexMask: UInt64 = (1 << 20) - 1
private let kMetalCounterMaximumGeneration: UInt64 = (1 << 44) - 1

/// The performance counters of one adapter (Tarwin.md section 22.10 rule 3).
///
/// A counter is a device resource: the driver registers each hardware
/// counter once, with its scope and the exact fact of whether the hardware
/// isolates per-context attribution, and at most one context holds it at a
/// time. Opening validates authority on the driver's proofs, never on what
/// the client asks for:
///
/// - any open requires the context live with the `performance` operation
///   class, which the context carries only when the kernel's entitlement
///   query admitted `tessera.kmetal.performance` for it (section 22.6
///   rule 4);
/// - a context-scoped counter opens only when the hardware isolates
///   attribution, since an unisolated "context" counter would report other
///   clients' work;
/// - an adapter-wide counter opens only with `adapterWideAuthority`, the
///   driver's kernel proof of the broader profiling entitlement — the same
///   system-wide profiling authority section 28 requires of a system-wide
///   CPU performance session — because it can reveal every client's
///   activity.
///
/// When a context's epoch ends, `contextEnded` resets every counter it
/// holds through the device and ends the holds: no client reads counter
/// state another client's work produced, and a counter whose reset the
/// device refused is not reusable until the device answers again. Every
/// operation is a direct index plus a generation; ending a context walks
/// the table once, a walk bounded by the hardware counters that exist,
/// never by client objects.
public struct KMetalCounterTable<Device: KMetalCounterDevice & ~Copyable>: ~Copyable {

  private let slots: UnsafeMutableBufferPointer<KMetalCounterSlot>
  private var device: Device
  /// Registered counters the device resets or reads again without fault.
  public private(set) var count = 0

  /// Take caller-owned storage and the device. Every slot must start
  /// unregistered; the first `count` family indices are registered with
  /// `register` before the table serves a client.
  public init?(slots: UnsafeMutableBufferPointer<KMetalCounterSlot>, device: consuming Device) {
    guard !slots.isEmpty, slots.count <= 1 << 20 else { return nil }
    for index in slots.indices where slots[index].live || slots[index].open
      || slots[index].generation != 0
    {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
    }
    self.slots = slots
    self.device = device
  }

  /// Register one hardware counter of the adapter. `contextIsolated` is the
  /// exact hardware fact of per-context attribution isolation, not a driver
  /// preference. nil when the table has no free registration or a counter of
  /// this family index is already registered.
  public mutating func register(
    familyIndex: UInt64, scope: KMetalCounterScope, contextIsolated: Bool
  ) -> Bool {
    for index in slots.indices where slots[index].live && slots[index].familyIndex == familyIndex {
      return false
    }
    for index in slots.indices where !slots[index].live {
      slots[index].live = true
      slots[index].familyIndex = familyIndex
      slots[index].scope = scope
      slots[index].contextIsolated = contextIsolated
      slots[index].open = false
      count += 1
      return true
    }
    return false
  }

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & kMetalCounterIndexMask)
    guard index < slots.count, slots[index].live, slots[index].open,
      slots[index].generation == raw >> kMetalCounterIndexBits
    else { return nil }
    return index
  }

  /// Open a counter for `context`. `counter` is the counter's family index,
  /// as the family published it. `adapterWideAuthority` is the driver's
  /// proof of the broader profiling entitlement for this client; the table
  /// consults it for adapter-wide counters only. nil when the counter is not
  /// registered, is already held, or the authority the rule needs is absent;
  /// nothing is recorded then.
  public mutating func open(
    counter familyIndex: UInt64, context: borrowing KMetalContext, adapterWideAuthority: Bool
  ) -> KMetalCounter? {
    guard context.acceptsWork, context.permits(KMetalOperation.performance) else { return nil }
    for index in slots.indices
    where slots[index].live && !slots[index].open && slots[index].familyIndex == familyIndex {
      switch slots[index].scope {
      case .context:
        guard slots[index].contextIsolated else { return nil }
      case .adapter:
        guard adapterWideAuthority else { return nil }
      }
      guard slots[index].generation < kMetalCounterMaximumGeneration else { return nil }
      slots[index].open = true
      slots[index].openContext = context.id
      slots[index].openEpoch = context.epoch
      let raw = slots[index].generation << kMetalCounterIndexBits | UInt64(index)
      return KMetalCounter(raw: raw)
    }
    return nil
  }

  /// The counter's value now, read in `context`. nil when the reference is
  /// not this context's live open counter or the device does not answer.
  public mutating func read(
    _ counter: KMetalCounter, context: borrowing KMetalContext
  ) -> UInt64? {
    guard context.acceptsWork, let index = held(counter.raw),
      slots[index].openContext == context.id, slots[index].openEpoch == context.epoch
    else { return nil }
    return device.readCounter(slots[index].familyIndex)
  }

  /// End the client's hold. The counter is reset through the device before
  /// it can be opened again, so the next holder starts from state its own
  /// work produced. False when the reference named no open counter.
  public mutating func close(_ counter: KMetalCounter) -> Bool {
    guard let index = held(counter.raw) else { return false }
    release(index)
    return true
  }

  /// End every counter hold of a context whose epoch ended (reset, device
  /// loss or process death): the counters are reset through the device, so
  /// no state one client's work produced survives for another client to
  /// read (Tarwin.md section 22.10 rule 3). A counter the device does not
  /// reset stays closed: it is not reusable while its state is uncertain.
  public mutating func contextEnded(context: UInt64, epoch: UInt64) {
    for index in slots.indices
    where slots[index].open && slots[index].openContext == context
      && slots[index].openEpoch == epoch
    {
      release(index)
    }
  }

  /// Reset and free one held slot. The hold ends whatever the device
  /// answers; a refused reset unregisters the counter rather than letting
  /// uncertain state reach a later holder.
  private mutating func release(_ index: Int) {
    let reset = device.resetCounter(slots[index].familyIndex)
    slots[index].open = false
    slots[index].openContext = 0
    slots[index].openEpoch = 0
    slots[index].generation += 1
    if reset {
      // A fresh hold must never resolve a reference of the one that ended.
    } else {
      slots[index].live = false
      count -= 1
    }
  }

  /// Whether the counter is held by any context.
  public func isOpen(_ counter: KMetalCounter) -> Bool {
    held(counter.raw) != nil
  }

  /// The family backend's access to its device, for the counter operations
  /// the table does not itself perform.
  public mutating func withDevice<R>(_ body: (inout Device) -> R) -> R { body(&device) }

  /// The registered scope and isolation fact of a counter, as the driver
  /// published them. nil for an unregistered family index.
  public func registration(of familyIndex: UInt64) -> (scope: KMetalCounterScope, contextIsolated: Bool)? {
    for index in slots.indices where slots[index].live && slots[index].familyIndex == familyIndex {
      return (slots[index].scope, slots[index].contextIsolated)
    }
    return nil
  }
}
