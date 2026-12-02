/// Exact surface identity used by seat input routing. The surface number is
/// meaningful only with its client, authenticated context and non-repeating
/// slot epoch; a hit or grant missing any of those fields is not routable.
public struct TvGpuInputTarget: Equatable, Sendable {
  public let client: UInt64
  public let context: UInt64
  public let surface: UInt64
  public let epoch: UInt64

  public init?(client: UInt64, context: UInt64, surface: UInt64, epoch: UInt64) {
    guard client != 0, context != 0, surface != 0, epoch != 0 else { return nil }
    self.client = client
    self.context = context
    self.surface = surface
    self.epoch = epoch
  }

  public init(grant: MosaicGrant) {
    client = grant.client
    context = grant.context
    surface = grant.surface
    epoch = grant.epoch
  }
}

/// Caller-owned fixed slot for one compositor-issued input grant. Generation
/// and free-list links are router-private; copying a proof cannot survive slot
/// reuse because publication advances the generation.
public struct TvGpuInputGrantSlot {
  fileprivate var target: TvGpuInputTarget?
  fileprivate var generation: UInt64 = 0
  fileprivate var live = false
  fileprivate var nextFree = -1

  public init() {}

  fileprivate var pristine: Bool {
    target == nil && generation == 0 && !live && nextFree == -1
  }
}

/// Compositor-local proof that one input grant was published for an exact
/// surface target. This is not a client capability and is never put on the
/// surface wire; it lets the seat router re-resolve the live slot in constant
/// time at each route or pending-delivery check.
public struct TvGpuInputGrantProof: Equatable, Sendable {
  public let target: TvGpuInputTarget
  public let slot: Int
  public let generation: UInt64

  fileprivate init(target: TvGpuInputTarget, slot: Int, generation: UInt64) {
    self.target = target
    self.slot = slot
    self.generation = generation
  }
}

public enum TvGpuRoutedInputKind: UInt8, Sendable {
  case pointer = 1
  case keyboard = 2
}

/// One routing decision whose continued validity can be checked immediately
/// before delivery. The target and local coordinates are the only event
/// destination facts. Slot, generation and routing epoch are internal exact
/// invalidation evidence, not input payload.
public struct TvGpuRoutedInput: Equatable, Sendable {
  public let kind: TvGpuRoutedInputKind
  public let target: TvGpuInputTarget
  public let localX: UInt32?
  public let localY: UInt32?
  fileprivate let slot: Int
  fileprivate let generation: UInt64
  fileprivate let routingEpoch: UInt64

  fileprivate init(
    kind: TvGpuRoutedInputKind, target: TvGpuInputTarget,
    localX: UInt32?, localY: UInt32?, slot: Int, generation: UInt64,
    routingEpoch: UInt64
  ) {
    self.kind = kind
    self.target = target
    self.localX = localX
    self.localY = localY
    self.slot = slot
    self.generation = generation
    self.routingEpoch = routingEpoch
  }
}

/// Serialized seat-routing authority for the compositor. Routing itself is
/// constant-time: a hit supplies the exact target, the compositor supplies its
/// grant proof for that target, and the proof is re-resolved in one fixed slot.
/// The router stores no event payload and performs no allocation or IPC.
///
/// The latched composition remains responsible for producing the topmost hit
/// in local pixel coordinates. This router is the authority boundary that keeps
/// a stale hit, revoked surface, retired output generation or old focus decision
/// from becoming delivery. Control operations such as grant publication and
/// surface revocation are outside the input hot path; route and pending checks
/// never scan the grant table.
public struct TvGpuSeatRouter: ~Copyable {
  public let compositor: UInt64
  private let slots: UnsafeMutableBufferPointer<TvGpuInputGrantSlot>
  private var freeHead = -1
  private var routingEpoch: UInt64 = 1
  private var focusSlot = -1
  private var focusGeneration: UInt64 = 0
  public private(set) var retired = false

  public init?(
    compositor: UInt64,
    storage: UnsafeMutableBufferPointer<TvGpuInputGrantSlot>
  ) {
    guard compositor != 0, !storage.isEmpty else { return nil }
    for slot in storage where !slot.pristine { return nil }
    self.compositor = compositor
    slots = storage
    var index = storage.count
    while index != 0 {
      index -= 1
      slots[index].nextFree = freeHead
      freeHead = index
    }
  }

  private mutating func invalidateRouting() {
    if routingEpoch == .max {
      retired = true
    } else {
      routingEpoch += 1
    }
  }

  private func proofValid(_ proof: TvGpuInputGrantProof) -> Bool {
    slots.indices.contains(proof.slot) && slots[proof.slot].live
      && slots[proof.slot].generation == proof.generation
      && slots[proof.slot].target == proof.target
  }

  /// Publish a live input grant for a surface owned by this compositor. The
  /// grant is exact compositor-local authority; it neither comes from nor is
  /// sent to the surface client. A reused slot receives a new generation, so
  /// copied proofs from an older grant cannot route input.
  public mutating func publishInputGrant(_ grant: MosaicGrant) -> TvGpuInputGrantProof? {
    guard !retired, grant.compositor == compositor, freeHead >= 0,
      slots[freeHead].generation != .max
    else { return nil }
    let index = freeHead
    freeHead = slots[index].nextFree
    slots[index].nextFree = -1
    slots[index].generation += 1
    let target = TvGpuInputTarget(grant: grant)
    slots[index].target = target
    slots[index].live = true
    return TvGpuInputGrantProof(
      target: target, slot: index, generation: slots[index].generation)
  }

  private mutating func freeSlot(_ index: Int) {
    slots[index].target = nil
    slots[index].live = false
    slots[index].nextFree = freeHead
    freeHead = index
  }

  private mutating func clearFocus() {
    focusSlot = -1
    focusGeneration = 0
  }

  /// Revoke one exact grant. Revocation invalidates every routing decision not
  /// yet delivered, including decisions for other surfaces, because the seat's
  /// pending routing state is no longer known to describe the live layout.
  @discardableResult
  public mutating func revokeInputGrant(_ proof: TvGpuInputGrantProof) -> Bool {
    guard !retired, proofValid(proof) else { return false }
    if focusSlot == proof.slot { clearFocus() }
    freeSlot(proof.slot)
    invalidateRouting()
    return true
  }

  /// Revoke every input grant naming this exact surface epoch and clear focus
  /// if it names the same target. Surface revocation is control-plane evidence
  /// supplied by the compositor; it invalidates pending routing even when the
  /// surface currently has no live grant.
  @discardableResult
  public mutating func revokeSurface(_ target: TvGpuInputTarget) -> Bool {
    guard !retired else { return false }
    if focusSlot >= 0, slots.indices.contains(focusSlot),
      slots[focusSlot].target == target
    {
      clearFocus()
    }
    var index = 0
    while index < slots.count {
      if slots[index].live, slots[index].target == target { freeSlot(index) }
      index += 1
    }
    invalidateRouting()
    return true
  }

  /// Output revocation, generation retirement or loss of the latched layout
  /// invalidates pending routing. No new route can be honestly derived until
  /// the caller hit-tests a newly latched layout.
  public mutating func invalidateOutput() {
    guard !retired else { return }
    invalidateRouting()
  }

  /// Make one live input grant the seat's current keyboard focus grant. Focus
  /// changes invalidate all pending routing, including pointer decisions.
  @discardableResult
  public mutating func setFocus(_ proof: TvGpuInputGrantProof) -> Bool {
    guard !retired, proofValid(proof) else { return false }
    focusSlot = proof.slot
    focusGeneration = proof.generation
    invalidateRouting()
    return true
  }

  /// Explicit focus loss invalidates pending routing. Returns false when there
  /// was no focus change to invalidate.
  @discardableResult
  public mutating func removeFocus() -> Bool {
    guard !retired, focusSlot >= 0 else { return false }
    clearFocus()
    invalidateRouting()
    return true
  }

  /// Route a pointer hit only when the compositor's proof still names a live
  /// input grant for exactly the hit target. The hit must already be the
  /// topmost surface of a latched layout and carry local pixel coordinates.
  public func routePointer(
    hit: TvGpuSoftwareHit, inputGrant proof: TvGpuInputGrantProof
  ) -> TvGpuRoutedInput? {
    guard !retired, proofValid(proof),
      proof.target.client == hit.client,
      proof.target.context == hit.context,
      proof.target.surface == hit.surface,
      proof.target.epoch == hit.epoch
    else { return nil }
    return TvGpuRoutedInput(
      kind: .pointer, target: proof.target, localX: hit.x, localY: hit.y,
      slot: proof.slot, generation: proof.generation, routingEpoch: routingEpoch)
  }

  /// Route keyboard input only to the live input grant that is also the seat's
  /// current focus grant. No hit position is synthesized for keyboard input.
  public func routeKeyboard(inputGrant proof: TvGpuInputGrantProof) -> TvGpuRoutedInput? {
    guard !retired, proofValid(proof),
      focusSlot == proof.slot, focusGeneration == proof.generation
    else { return nil }
    return TvGpuRoutedInput(
      kind: .keyboard, target: proof.target, localX: nil, localY: nil,
      slot: proof.slot, generation: proof.generation, routingEpoch: routingEpoch)
  }

  /// Revalidate a routing decision immediately before delivery. Surface or
  /// output revocation and any focus change advance the routing epoch; grant
  /// replacement additionally advances the slot generation. Either fact makes
  /// a copied pending decision undeliverable.
  public func validatePending(_ routed: TvGpuRoutedInput) -> Bool {
    guard !retired, routed.routingEpoch == routingEpoch,
      slots.indices.contains(routed.slot), slots[routed.slot].live,
      slots[routed.slot].generation == routed.generation,
      slots[routed.slot].target == routed.target
    else { return false }
    if routed.kind == .keyboard {
      return focusSlot == routed.slot && focusGeneration == routed.generation
    }
    return true
  }

  /// Terminal seat teardown. Existing routing decisions remain undeliverable
  /// because `retired` is terminal; no input grant or focus state is reused.
  public mutating func remove() {
    retired = true
    clearFocus()
  }
}
