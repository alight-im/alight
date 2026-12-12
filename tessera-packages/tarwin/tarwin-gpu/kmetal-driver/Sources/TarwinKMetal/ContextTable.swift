/// Trusted facts of one adapter for exactly one device epoch (Tarwin.md
/// section 22.6 rule 3). The family-private capability bits are immutable
/// for the epoch: a driver reports the absence of a feature rather than
/// emulating it with weaker isolation, coherence, precision or memory
/// lifetime. A replacement epoch is a new facts value after the old epoch's
/// clients have all been told what happened to the old one.
public struct KMetalAdapterEpochFacts: Equatable {
  public let adapter: UInt64
  public let device: UInt64
  public let epoch: UInt64
  /// Every GPU operation class the adapter can ever perform in this epoch.
  public let supportedOperations: UInt64
  /// Exact family-private feature bits, frozen for this epoch.
  public let capabilities: UInt64
  /// Whether the DeviceKit slot is already being replaced. Such an epoch
  /// never admits a new context.
  public let replacing: Bool

  public init?(
    adapter: UInt64, device: UInt64, epoch: UInt64,
    supportedOperations: UInt64, capabilities: UInt64, replacing: Bool = false
  ) {
    guard adapter != 0, device != 0, epoch != 0,
      supportedOperations != 0, supportedOperations & ~KMetalOperation.all == 0
    else { return nil }
    self.adapter = adapter
    self.device = device
    self.epoch = epoch
    self.supportedOperations = supportedOperations
    self.capabilities = capabilities
    self.replacing = replacing
  }
}

/// Lifecycle state of one adapter epoch owner.
public enum KMetalAdapterEpochState: UInt8, Equatable {
  /// The epoch can admit contexts and work.
  case live
  /// The epoch ended. No new work is admitted; every live context still
  /// enrolled in it is owed exactly one current indication before rebind.
  case ending
  /// The device is gone. The epoch never rebinds.
  case removed
}

/// The driver-side owner of one adapter's current epoch. It does not reset
/// hardware: firmware, execution drain and recovery evidence remain the
/// family composition's. This object is the client-visible epoch contract
/// beneath that recovery. Ending an epoch is constant work because contexts
/// enroll in it; rebind waits for indications by count rather than scanning
/// every context, and an old enrollment generation cannot affect the
/// replacement epoch afterwards.
public struct KMetalAdapterEpoch: ~Copyable {
  public private(set) var facts: KMetalAdapterEpochFacts
  public private(set) var state = KMetalAdapterEpochState.live
  private var indication: KMetalEpochIndication?
  /// Enrollment generation of the live epoch. Advancing it withdraws every
  /// old-epoch context from counting without visiting it.
  private var enrollment: UInt64 = 1
  /// Indication generation of the current end/loss transition. Escalating
  /// the truth from reset to loss advances it again, so a client that was
  /// already told "reset" is told the wider truth exactly once more.
  private var notice: UInt64 = 0
  private var contexts = 0
  private var pending = 0

  public init?(facts: KMetalAdapterEpochFacts) {
    guard !facts.replacing else { return nil }
    self.facts = facts
  }

  public var adapter: UInt64 { facts.adapter }
  public var device: UInt64 { facts.device }
  public var epoch: UInt64 { facts.epoch }
  /// Contexts of the live enrollment still owed the current indication.
  public var pendingIndications: Int { pending }
  /// The indication clients of the current end or loss transition are owed,
  /// or nil while the epoch is live. This is evidence for the recovery
  /// composition, never delivery authority by itself.
  public var currentIndication: KMetalEpochIndication? { indication }

  /// End admission into this epoch. Every enrolled context becomes owed the
  /// indication; a context whose client reference closes first stops being
  /// owed it because there is no client left to inform.
  public mutating func endEpoch(_ indication: KMetalEpochIndication) -> Bool {
    guard state == .live else { return false }
    state = .ending
    self.indication = indication
    notice &+= 1
    pending = contexts
    return true
  }

  /// Widen a reset indication to loss when reconstruction proves impossible.
  /// This is a new indication generation even for clients already told about
  /// the reset: silently strengthening what they were told would violate the
  /// explicit-indication rule.
  public mutating func escalateToDeviceLoss() -> Bool {
    guard state == .ending, indication == .reset else { return false }
    indication = .deviceLost
    notice &+= 1
    pending = contexts
    return true
  }

  /// The device departed. Removal is terminal and rebinds never occur, but
  /// the same exact indication accounting applies first.
  public mutating func remove() {
    guard state != .removed else { return }
    state = .removed
    indication = .deviceLost
    notice &+= 1
    pending = contexts
  }

  /// Bind the replacement epoch after every enrolled client received the
  /// current indication. The adapter and kernel device identities are stable
  /// slot identities; the epoch must strictly advance. New facts are the
  /// exact immutable capability set of the replacement epoch.
  public mutating func rebind(to replacement: KMetalAdapterEpochFacts) -> Bool {
    guard state == .ending, pending == 0, !replacement.replacing,
      replacement.adapter == facts.adapter, replacement.device == facts.device,
      replacement.epoch > facts.epoch
    else { return false }
    facts = replacement
    state = .live
    indication = nil
    enrollment &+= 1
    contexts = 0
    pending = 0
    return true
  }

  /// Enroll one new context. The tuple is the generation pair the context
  /// slot stores; it is evidence for counting, never client-visible identity.
  internal mutating func enroll() -> (enrollment: UInt64, notice: UInt64)? {
    guard state == .live, contexts < Int.max else { return nil }
    contexts += 1
    return (enrollment, notice)
  }

  /// Whether one enrolled context generation still admits work.
  internal func admits(enrollment contextEnrollment: UInt64, epoch contextEpoch: UInt64) -> Bool {
    state == .live && contextEnrollment == enrollment && contextEpoch == facts.epoch
  }

  /// Withdraw one enrolled context exactly once. If the epoch is ending and
  /// the context had not yet received the current indication, its close
  /// removes that obligation: a closed client cannot receive one, and its
  /// object/memory drains are independent of admission into the new epoch.
  internal mutating func withdraw(enrollment contextEnrollment: UInt64, indicatedNotice: UInt64) {
    guard contextEnrollment == enrollment, contexts != 0 else { return }
    contexts -= 1
    if state != .live, indicatedNotice != notice, pending != 0 { pending -= 1 }
  }

  /// Mark the current indication delivered to one enrolled context. The
  /// returned notice is stored in the context slot, making delivery exactly
  /// once per indication generation while allowing a later widened loss to
  /// be delivered again.
  internal mutating func markIndicated(
    enrollment contextEnrollment: UInt64, indicatedNotice: UInt64
  ) -> (notice: UInt64, indication: KMetalEpochIndication)? {
    guard contextEnrollment == enrollment, state != .live,
      indicatedNotice != notice, pending != 0,
      let current = indication
    else { return nil }
    pending -= 1
    return (notice, current)
  }
}

/// A client reference to one driver context. It names a slot and generation
/// of one `KMetalContextTable`; it is local object identity, never a
/// capability, host pointer, GPU address or cross-epoch proof.
public struct KMetalDriverContext: Equatable {
  internal let raw: UInt64
}

/// The exact immutable facts a live context resolution proves. Capabilities
/// are the adapter epoch's facts, not a copy of a client request.
public struct KMetalDriverContextDescription: Equatable {
  public let process: UInt64
  public let adapter: UInt64
  public let device: UInt64
  public let context: UInt64
  public let epoch: UInt64
  public let operations: UInt64
  public let currentEntitledOperations: UInt64
  public let capabilities: UInt64
  public let requiredFeatures: UInt64
}

/// Caller-owned storage of one driver context.
public struct KMetalContextSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var closed = false
  internal var enrolled = false
  internal var process: UInt64 = 0
  internal var adapter: UInt64 = 0
  internal var device: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var capabilities: UInt64 = 0
  internal var requiredFeatures: UInt64 = 0
  internal var enrollment: UInt64 = 0
  internal var indicatedNotice: UInt64 = 0
  /// A context-scope recovery has permanently stopped admission into this
  /// hardware context while the device epoch continues. The client reference
  /// may remain open for its explicit indication and exact drains, but no
  /// fresh resolution may treat the replaced hardware context as live.
  internal var recoveryAdmissionStopped = false
  /// The indication the open client is owed for that context-scope recovery.
  /// Context replacement is `.reset`: the device epoch and other contexts
  /// survive even when this hardware context's state could not be rebuilt.
  internal var recoveryIndication: KMetalEpochIndication?
  /// Whether the open client was told the current context-scope recovery.
  internal var recoveryIndicationDelivered = false
  /// Driver objects, translations, execution references and other exact
  /// uses that must drain before this slot can be reused.
  internal var uses: UInt32 = 0

  public init() {}
}

/// What closing a driver context came to.
public enum KMetalContextClose: Equatable {
  /// The reference and all draining uses are gone; the slot can be reused.
  case released
  /// The client reference is closed and admits no new work, but exact uses
  /// or caller-supplied object/memory drain evidence remain.
  case draining
  /// Not a live context generation of this table.
  case refused
}

/// Driver-side contexts for one serialized KMetal driver service (Tarwin.md
/// sections 22.5 and 22.6). Creation binds one authenticated client process,
/// one adapter/device epoch, exact immutable adapter capabilities, required
/// features and the operation classes admitted by the kernel's current
/// entitlement query. Every resolution repeats that query input and the live
/// epoch comparison; the returned `KMetalContext` carries the intersection
/// of the context's admitted operations with the currently entitled ones,
/// so a tightened job ceiling cannot continue to authorize object creation
/// through a copied proof.
///
/// The family-independent table cannot itself know Tarwin's process or job
/// types. `entitledOperations` must therefore be the driver service's fresh
/// kernel proof for this exact process at the instant of the call, never a
/// client-supplied mask or a cached creation-time mask; a dead process has no
/// positive proof, so the service passes zero and resolution refuses it.
/// Closing a context ends admission immediately while uses drain; replacement
/// epochs come from `KMetalAdapterEpoch` only after every still-open client
/// received reset or loss indication. Create, resolve, indicate, close and exact use counting
/// are direct-index operations whose cost does not depend on other contexts.
public struct KMetalContextTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalContextSlot>
  private var freeHead: Int32 = -1
  /// Live context slots, including closed ones whose drains are unfinished.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalContextSlot>) {
    guard !slots.isEmpty, slots.count <= 1 << 20 else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  private func unpack(_ context: KMetalDriverContext) -> Int? {
    let index = Int(context.raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == context.raw >> Self.indexBits
    else { return nil }
    return index
  }

  private static func validOperations(_ operations: UInt64) -> Bool {
    operations != 0 && operations & ~KMetalOperation.all == 0
  }

  /// Create a context for one authenticated process in `adapter`'s live
  /// epoch. `entitledOperations` is the current executable/job entitlement
  /// intersection of that exact process, or zero when that process is not
  /// live.
  /// Required family features must be present exactly; lack is reported rather
  /// than emulated.
  public mutating func create(
    process: UInt64,
    adapter: inout KMetalAdapterEpoch,
    operations: UInt64,
    requiredFeatures: UInt64 = 0,
    entitledOperations: UInt64
  ) -> KMetalDriverContext? {
    guard process != 0, Self.validOperations(operations),
      Self.validOperations(entitledOperations),
      adapter.facts.supportedOperations & operations == operations,
      entitledOperations & operations == operations,
      adapter.facts.capabilities & requiredFeatures == requiredFeatures,
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration,
      let enrollment = adapter.enroll()
    else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].enrolled = true
    slots[index].process = process
    slots[index].adapter = adapter.adapter
    slots[index].device = adapter.device
    slots[index].epoch = adapter.epoch
    slots[index].operations = operations
    slots[index].capabilities = adapter.facts.capabilities
    slots[index].requiredFeatures = requiredFeatures
    slots[index].enrollment = enrollment.enrollment
    slots[index].indicatedNotice = enrollment.notice
    slots[index].recoveryAdmissionStopped = false
    slots[index].recoveryIndication = nil
    slots[index].recoveryIndicationDelivered = false
    slots[index].uses = 0
    count += 1
    return KMetalDriverContext(
      raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  private func openIndex(
    _ context: KMetalDriverContext,
    adapter: borrowing KMetalAdapterEpoch,
    process: UInt64,
    requiredOperations: UInt64,
    entitledOperations: UInt64
  ) -> Int? {
    guard Self.validOperations(requiredOperations),
      Self.validOperations(entitledOperations),
      let index = unpack(context)
    else { return nil }
    let slot = slots[index]
    guard !slot.closed, slot.enrolled, !slot.recoveryAdmissionStopped,
      adapter.admits(enrollment: slot.enrollment, epoch: slot.epoch),
      slot.adapter == adapter.adapter, slot.device == adapter.device,
      slot.process == process,
      slot.operations & requiredOperations == requiredOperations,
      entitledOperations & requiredOperations == requiredOperations
    else { return nil }
    return index
  }

  private func view(at index: Int, entitledOperations: UInt64) -> KMetalContext? {
    let slot = slots[index]
    let narrowed = slot.operations & entitledOperations & KMetalOperation.all
    return KMetalContext(
      process: slot.process, adapter: slot.adapter, id: ticket(at: index),
      epoch: slot.epoch, operations: narrowed)
  }

  private func ticket(at index: Int) -> UInt64 {
    slots[index].generation << Self.indexBits | UInt64(index)
  }

  /// Resolve a context for one use. The proof returned to object and command
  /// tables is narrowed to the operation classes still present in the fresh
  /// entitlement query. It is identity for this composition step only, not
  /// continuing authority.
  public func resolve(
    _ context: KMetalDriverContext,
    adapter: borrowing KMetalAdapterEpoch,
    process: UInt64,
    requiredOperations: UInt64,
    entitledOperations: UInt64
  ) -> KMetalContext? {
    guard let index = openIndex(
      context, adapter: adapter, process: process,
      requiredOperations: requiredOperations, entitledOperations: entitledOperations)
    else { return nil }
    return view(at: index, entitledOperations: entitledOperations)
  }

  /// Resolve the exact immutable description of the same live composition.
  public func description(
    of context: KMetalDriverContext,
    adapter: borrowing KMetalAdapterEpoch,
    process: UInt64,
    requiredOperations: UInt64,
    entitledOperations: UInt64
  ) -> KMetalDriverContextDescription? {
    guard let index = openIndex(
      context, adapter: adapter, process: process,
      requiredOperations: requiredOperations, entitledOperations: entitledOperations)
    else { return nil }
    let slot = slots[index]
    return KMetalDriverContextDescription(
      process: slot.process, adapter: slot.adapter, device: slot.device,
      context: ticket(at: index), epoch: slot.epoch, operations: slot.operations,
      currentEntitledOperations: slot.operations & entitledOperations & KMetalOperation.all,
      capabilities: slot.capabilities, requiredFeatures: slot.requiredFeatures)
  }

  /// Begin one exact use that must later be ended with `endUse`. Object
  /// creation, execution reference, translation install and scanout use are
  /// examples; the driver chooses the granularity, but every begun use needs
  /// exactly one end before the context slot can be reused.
  public mutating func beginUse(
    _ context: KMetalDriverContext,
    adapter: borrowing KMetalAdapterEpoch,
    process: UInt64,
    requiredOperations: UInt64,
    entitledOperations: UInt64
  ) -> KMetalContext? {
    guard let index = openIndex(
      context, adapter: adapter, process: process,
      requiredOperations: requiredOperations, entitledOperations: entitledOperations),
      slots[index].uses != .max
    else { return nil }
    slots[index].uses += 1
    return view(at: index, entitledOperations: entitledOperations)
  }

  /// End one exact use. Uses deliberately remain countable after close or
  /// epoch end: they are drain ownership, not admission.
  public mutating func endUse(_ context: KMetalDriverContext) -> Bool {
    guard let index = unpack(context), slots[index].uses != 0 else { return false }
    slots[index].uses -= 1
    return true
  }

  /// Whether exact uses still hold this context generation.
  public func inUse(_ context: KMetalDriverContext) -> Bool {
    guard let index = unpack(context) else { return false }
    return slots[index].uses != 0
  }

  /// The table index of `context` when it is a live, unrecovered context of
  /// `adapter`'s current epoch. Recovery admission uses identity rather than
  /// operation authority: stopping a faulted hardware context must never
  /// depend on the client still holding the entitlement needed to create it.
  internal func liveRecoveryIndex(
    _ context: KMetalDriverContext, adapter: borrowing KMetalAdapterEpoch
  ) -> Int? {
    guard let index = unpack(context) else { return nil }
    let slot = slots[index]
    guard slot.enrolled, !slot.closed, !slot.recoveryAdmissionStopped,
      slot.adapter == adapter.adapter, slot.device == adapter.device,
      adapter.admits(enrollment: slot.enrollment, epoch: slot.epoch)
    else { return nil }
    return index
  }

  /// Permanently stop fresh work resolution for a context being recovered.
  /// The slot remains open for indication, close and drain accounting. This
  /// is deliberately not close: closing is the client's reference lifetime,
  /// while recovery is the hardware context's terminal admission state.
  internal mutating func beginRecovery(at index: Int) {
    slots[index].recoveryAdmissionStopped = true
    slots[index].recoveryIndication = .reset
    slots[index].recoveryIndicationDelivered = false
  }

  /// Deliver the context-scope recovery indication to the still-open client,
  /// exactly once for this context generation. Unlike adapter-loss delivery
  /// this does not use the adapter epoch's indication count, because the
  /// device epoch remains live for every unaffected context.
  internal mutating func indicateRecovery(
    _ context: KMetalDriverContext
  ) -> KMetalEpochIndication? {
    guard let index = unpack(context), slots[index].recoveryAdmissionStopped,
      !slots[index].closed, !slots[index].recoveryIndicationDelivered,
      let indication = slots[index].recoveryIndication
    else { return nil }
    slots[index].recoveryIndicationDelivered = true
    return indication
  }

  /// Whether the indication obligation of the recovered context named by
  /// `context` is settled. A live unrecovered context is not evidence either
  /// way and answers false; a recovered open context is settled by delivery
  /// or by its client reference closing first, while a fully released slot
  /// can no longer receive anything and is settled. The caller supplies the
  /// same serialized ticket it admitted to the recovery.
  internal func recoveryIndicationSettled(_ context: KMetalDriverContext) -> Bool {
    guard let index = unpack(context) else { return true }
    guard slots[index].recoveryAdmissionStopped else { return false }
    return slots[index].closed || slots[index].recoveryIndicationDelivered
  }

  /// Deliver the epoch's current reset or loss indication to one still-open
  /// context, exactly once per indication generation. Closing and teardown
  /// do not require authority: losing entitlement must never prevent the
  /// driver from telling the truth or removing old epoch state.
  public mutating func indicate(
    _ context: KMetalDriverContext,
    adapter: inout KMetalAdapterEpoch
  ) -> KMetalEpochIndication? {
    guard let index = unpack(context), slots[index].enrolled, !slots[index].closed
    else { return nil }
    guard let delivered = adapter.markIndicated(
      enrollment: slots[index].enrollment,
      indicatedNotice: slots[index].indicatedNotice)
    else { return nil }
    slots[index].indicatedNotice = delivered.notice
    return delivered.indication
  }

  private mutating func withdrawEnrollment(at index: Int, adapter: inout KMetalAdapterEpoch) {
    guard slots[index].enrolled else { return }
    adapter.withdraw(
      enrollment: slots[index].enrollment,
      indicatedNotice: slots[index].indicatedNotice)
    slots[index].enrolled = false
  }

  /// Close the client reference. From the first successful call the context
  /// resolves to nothing in new work; the slot remains only while exact uses
  /// and caller-supplied object, memory, translation, scanout and compositor
  /// drains remain. A context that closes before indication is withdrawn
  /// from the epoch's pending count because there is no client left to
  /// inform; its drain does not block a fresh epoch from accepting work.
  public mutating func close(
    _ context: KMetalDriverContext,
    adapter: inout KMetalAdapterEpoch,
    referencesDrained: () -> Bool
  ) -> KMetalContextClose {
    guard let index = unpack(context) else { return .refused }
    if !slots[index].closed {
      slots[index].closed = true
      withdrawEnrollment(at: index, adapter: &adapter)
    }
    guard slots[index].uses == 0, referencesDrained() else { return .draining }
    let generation = slots[index].generation
    slots[index] = KMetalContextSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return .released
  }
}
