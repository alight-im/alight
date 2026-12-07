import TarwinObject

/// Whose activity a counter session can observe (Tarwin.md section 22).
public enum GpuCounterScope: Equatable {
  /// Only the session's own context, where the hardware attributes the
  /// counters to that context in isolation.
  case context
  /// The whole adapter, which reveals other clients' activity.
  case adapter
}

/// Trusted counter facts of one adapter epoch, from the device registry.
/// `contextSets` are the counter sets the hardware can attribute to one
/// context in isolation; `adapterSets` are the sets it exposes adapter-wide.
/// A set the hardware cannot isolate is absent from `contextSets`.
public struct GpuCounterCapability: Equatable {
  public let adapter: UInt64, device: UInt64, slotEpoch: UInt64
  public let contextSets: UInt64, adapterSets: UInt64

  public init?(adapter: GpuAdapterFacts, contextSets: UInt64, adapterSets: UInt64) {
    guard contextSets | adapterSets != 0 else { return nil }
    self.adapter = adapter.adapter
    device = adapter.device
    slotEpoch = adapter.slotEpoch
    self.contextSets = contextSets
    self.adapterSets = adapterSets
  }
}

/// Caller-owned storage of the counter session of one context slot.
public struct GpuCounterSlot {
  internal var generation: UInt64 = 0
  internal var live = false
  /// Set from the moment a session ends until the driver reported its
  /// counter state reset or isolated.
  internal var ending = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var adapter: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var adapterWide = false
  internal var sets: UInt64 = 0

  public init() {}
}

/// Non-owning evidence that one process may read the named counter sets
/// through one session. It is resolved again for every read.
public struct GpuCounterProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let session: UInt64
  public let adapter: UInt64, device: UInt64, slotEpoch: UInt64
  public let scope: GpuCounterScope
  public let sets: UInt64
}

/// Admission of performance-counter and profiling-stream access (Tarwin.md
/// sections 22.6 and 22.10). Counters are device resources: a session exists
/// only for a live context admitted for the performance operation whose
/// process currently holds the performance entitlement, and is scoped to that
/// context only for sets the hardware attributes in isolation. A request the
/// hardware cannot isolate is refused, never widened to the adapter. An
/// adapter-wide session additionally requires the composition's fresh proof
/// of the broader system-wide profiling authority because it can reveal other
/// clients' activity. Storage is indexed by the context registry's slot
/// index, one session per context, so open, read, close and the end of a
/// context cost the same however many sessions exist. A slot is not reusable,
/// by the same context or a later one in that context slot, until the driver
/// reported the ended session's counter state reset or isolated.
public struct GpuCounterRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let tag: UInt64 = 0x6000_0000_0000_0000
  private static let contextTag: UInt64 = 0x5000_0000_0000_0000

  private let slots: UnsafeMutableBufferPointer<GpuCounterSlot>
  public private(set) var count: Int = 0

  /// `slots` has one element per slot of the context registry it serves.
  public init?(slots: UnsafeMutableBufferPointer<GpuCounterSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, !slot.ending, slot.generation == 0, slot.process == nil,
        slot.context == 0, slot.adapter == 0, slot.device == 0, slot.slotEpoch == 0,
        !slot.adapterWide, slot.sets == 0
      else { return nil }
    }
    for index in slots.indices { slots[index].generation = 1 }
    self.slots = slots
  }

  private func index(ofContext context: UInt64) -> Int? {
    guard context & 0xf000_0000_0000_0000 == Self.contextTag else { return nil }
    let index = Int(context & Self.indexMask)
    return index < slots.count ? index : nil
  }

  private func unpack(_ ticket: UInt64) -> Int? {
    guard ticket & 0xf000_0000_0000_0000 == Self.tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == (ticket >> 12) & Self.maximumGeneration
    else { return nil }
    return index
  }

  private func proofAt(_ index: Int) -> GpuCounterProof? {
    let slot = slots[index]
    guard let process = slot.process else { return nil }
    return GpuCounterProof(
      process: process, context: slot.context,
      session: Self.tag | slot.generation << 12 | UInt64(index),
      adapter: slot.adapter, device: slot.device, slotEpoch: slot.slotEpoch,
      scope: slot.adapterWide ? .adapter : .context, sets: slot.sets)
  }

  /// Open the counter session of `context` over `sets`. The context must
  /// carry the performance operation and its process must currently hold the
  /// performance entitlement. A context-scoped session is admitted only for
  /// sets the hardware isolates per context; an adapter-wide session only for
  /// sets the adapter exposes and only with `adapterWideAuthority`, the
  /// driver composition's fresh proof of the broader system-wide profiling
  /// authority. The capability must describe the context's own adapter epoch.
  public mutating func open(
    context: GpuContextProof, capability: GpuCounterCapability, scope: GpuCounterScope,
    sets: UInt64, adapterWideAuthority: Bool,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuCounterProof? {
    let offered = scope == .context ? capability.contextSets : capability.adapterSets
    guard sets != 0, offered & sets == sets,
      scope == .context || adapterWideAuthority,
      capability.adapter == context.adapter, capability.device == context.device,
      capability.slotEpoch == context.slotEpoch, context.process == client.member,
      context.permits(GpuOperationClass.performance),
      GpuOperationClass.liveAndPermitted(
        GpuOperationClass.performance, client: client, tree: tree),
      let index = index(ofContext: context.context)
    else { return nil }
    guard !slots[index].live, !slots[index].ending,
      slots[index].generation < Self.maximumGeneration
    else { return nil }
    slots[index].live = true
    slots[index].process = context.process
    slots[index].context = context.context
    slots[index].adapter = context.adapter
    slots[index].device = context.device
    slots[index].slotEpoch = context.slotEpoch
    slots[index].adapterWide = scope == .adapter
    slots[index].sets = sets
    count += 1
    return proofAt(index)
  }

  /// Resolve a session for one read of `sets`. The context must be the
  /// session's own in its live epoch and still carry the performance
  /// operation, and the process must still hold the performance entitlement:
  /// a tightened job ceiling ends access to a session that is still open. An
  /// adapter-wide read additionally repeats the broader profiling authority
  /// proof rather than treating the open as continuing authority.
  public func proof(
    for ticket: UInt64, context: GpuContextProof, sets: UInt64,
    adapterWideAuthority: Bool,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuCounterProof? {
    guard let index = unpack(ticket) else { return nil }
    let slot = slots[index]
    guard sets != 0, slot.sets & sets == sets,
      !slot.adapterWide || adapterWideAuthority,
      slot.process == client.member, slot.process == context.process,
      slot.context == context.context, slot.device == context.device,
      slot.slotEpoch == context.slotEpoch,
      context.permits(GpuOperationClass.performance),
      GpuOperationClass.liveAndPermitted(
        GpuOperationClass.performance, client: client, tree: tree)
    else { return nil }
    return proofAt(index)
  }

  private mutating func end(_ index: Int, isolated: () -> Bool) -> Bool {
    if slots[index].live {
      slots[index].live = false
      slots[index].ending = true
      count -= 1
    }
    guard slots[index].ending else { return true }
    guard isolated() else { return false }
    let generation = slots[index].generation
    slots[index] = GpuCounterSlot()
    // A slot whose ticket space would wrap stays unusable.
    slots[index].generation = generation < Self.maximumGeneration ? generation + 1 : generation
    return true
  }

  /// Close a session. The ticket stops resolving at once; the slot accepts a
  /// new session only after `isolated` reported the counter state reset or
  /// isolated. A false answer leaves the slot ending; `endContext` retries.
  public mutating func close(_ ticket: UInt64, isolated: () -> Bool) -> Bool {
    guard let index = unpack(ticket) else { return false }
    return end(index, isolated: isolated)
  }

  /// End whatever counter session the context slot of `context` holds, before
  /// the context is removed. True when the slot holds no counter state another
  /// client could read: there was none, or `isolated` reported it reset or
  /// isolated. The context must not be removed, and its slot not reused,
  /// while this returns false.
  public mutating func endContext(_ context: UInt64, isolated: () -> Bool) -> Bool {
    guard let index = index(ofContext: context) else { return false }
    if slots[index].live, slots[index].context != context { return false }
    return end(index, isolated: isolated)
  }
}

/// Whether the system build exposes development-only inspection.
public enum GpuBuildKind: Equatable {
  case release
  case development
}

/// One thing a frame capture can record (Tarwin.md section 22).
public enum GpuCaptureItem: Equatable {
  /// An API command of `context`.
  case command(process: ProcessKey, context: UInt64)
  /// Metadata (shape, format, usage, identifiers) of one object.
  case metadata(GpuResourceProof)
  /// The bytes of one object.
  case contents(GpuResourceProof)
}

/// Who asks to debug a program.
public enum GpuInspector: Equatable {
  /// The process that owns the program's context.
  case owner(ProcessKey)
  /// A tool, with the rights of its live handle to the process `target`.
  case tool(target: ProcessKey, rights: UInt64)
}

/// The capture and debugging rules of Tarwin.md section 22.
public enum GpuInspection {
  /// A frame capture of `context` records that context's own API commands
  /// and object metadata. It records an object's bytes only when the object
  /// belongs to the capturing context and is not protected; another
  /// process's or context's commands, metadata and memory are never
  /// recorded.
  public static func captureAdmits(_ item: GpuCaptureItem, capturing context: GpuContextProof)
    -> Bool
  {
    switch item {
    case .command(let process, let owner):
      return process == context.process && owner == context.context
    case .metadata(let resource):
      return owns(context, resource)
    case .contents(let resource):
      return owns(context, resource)
        && GpuProtectedContent.permits(.capture, resource: resource)
    }
  }

  private static func owns(_ context: GpuContextProof, _ resource: GpuResourceProof) -> Bool {
    resource.process == context.process && resource.context == context.context
      && resource.device == context.device && resource.slotEpoch == context.slotEpoch
  }

  /// Shader debugging is offered only for a program whose verified binary
  /// was built with debug information, and only to the owning process or to
  /// a tool whose handle to that process carries the inspect right.
  public static func debugAdmits(program: GpuProgramProof, inspector: GpuInspector) -> Bool {
    guard program.debugInformation else { return false }
    switch inspector {
    case .owner(let process): return process == program.process
    case .tool(let target, let rights):
      return target == program.process && rights & TarwinRights.inspect != 0
    }
  }

  /// Reading back an object's bytes on behalf of an inspecting client. A
  /// release build has no such interface for arbitrary GPU memory; a
  /// development build offers it for unprotected objects of the inspected
  /// context only.
  public static func readbackAdmits(
    _ resource: GpuResourceProof, context: GpuContextProof, build: GpuBuildKind
  ) -> Bool {
    build == .development && owns(context, resource)
      && GpuProtectedContent.permits(.debugging, resource: resource)
  }
}
