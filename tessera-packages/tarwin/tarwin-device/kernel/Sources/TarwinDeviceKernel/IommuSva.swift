import TarwinDevice
import TarwinObject

/// The retained invalidation keys of one domain's shared-virtual contexts
/// (Tarwin §13.12, §19.4 rule 5). `SvaTranslation.installSharedContext`
/// answers the architecture's invalidation key — the SMMUv3 ASID or the
/// RISC-V process address-space identifier — because retirement must
/// invalidate by that exact key after the table entry the key was read
/// from is detached. The key therefore outlives the installation answer
/// inside this fixed storage, indexed by PASID, until the binding's
/// retirement completes. Nothing is allocated: the caller pins the storage
/// and the composition serializes every access under the device lock.
///
/// VT-d and AMD-Vi contexts are fully named by domain and PASID, so their
/// key is architecturally zero. The occupancy bit, not the key value, is
/// the evidence a live installation left here.
@safe
public struct IommuSvaKeys: @unchecked Sendable {
  private let words: UnsafeMutablePointer<UInt64>
  public let capacity: Int

  /// The bytes `storage` must hold for `capacity` PASIDs: one occupancy
  /// bit and one unit-release bit per PASID and one key word per PASID, in
  /// that order.
  @_semantics("tarwin.context.any")
  public static func storageBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= SvaDomain.maximumCapacity else { return nil }
    return 8 * (2 * ((capacity + 63) / 64) + capacity)
  }

  /// `storage` is exclusively this value's from here on: at least
  /// `storageBytes(capacity:)` bytes at an 8-byte aligned address, kept
  /// mapped for as long as the value exists. It starts empty.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(capacity: Int, storage: UnsafeMutableRawBufferPointer) {
    guard let bytes = Self.storageBytes(capacity: capacity),
      let base = storage.baseAddress, storage.count >= bytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    let words = unsafe base.assumingMemoryBound(to: UInt64.self)
    for index in 0..<(bytes / 8) { unsafe words[index] = 0 }
    unsafe self.words = words
    self.capacity = capacity
  }

  private var maskWords: Int { (capacity + 63) / 64 }
  /// The occupancy bits precede the unit-release bits, which precede the
  /// key words.
  private var releaseBase: Int { maskWords }
  private var keyBase: Int { 2 * maskWords }

  /// PASIDs are 1...capacity in the domain this serves; slot is the
  /// zero-based index of that PASID. Nil is out of the storage entirely.
  @_semantics("tarwin.context.any")
  private func slot(_ pasid: UInt32) -> Int? {
    guard pasid != 0, pasid <= UInt32(capacity) else { return nil }
    return Int(pasid) - 1
  }

  // Invariant: `index` is inside the pinned storage by the initializer's
  // contract and the capacity check of every caller.
  @_semantics("tarwin.context.any")
  private func word(_ index: Int) -> UnsafeMutablePointer<UInt64> {
    assert(index >= 0 && index < keyBase + capacity)
    return unsafe words + index
  }

  /// Whether a key for this PASID can be retained without overwriting live
  /// evidence. The bind bridge asks this before touching hardware so damaged
  /// or undersized key storage cannot strand an installed context whose
  /// architectural invalidation key cannot be retained.
  @_semantics("tarwin.context.any")
  func canStore(pasid: UInt32) -> Bool {
    guard let slot = slot(pasid) else { return false }
    return unsafe word(slot >> 6).pointee & (1 << UInt64(slot & 63)) == 0
  }

  /// Retain the installation key of one PASID. A second installation of
  /// the same PASID is impossible while the first binding lives — the
  /// domain quarantines an occupied PASID — so an already occupied key slot
  /// is damage evidence and is never overwritten. Only the exact clear of a
  /// completed retirement makes the slot vacant for the PASID's reuse.
  @_semantics("tarwin.context.any")
  public func store(pasid: UInt32, key: SvaContextKey) -> Bool {
    guard canStore(pasid: pasid) else { return false }
    let slot = Int(pasid) - 1
    unsafe word(keyBase + slot).pointee = key.addressSpace
    unsafe word(slot >> 6).pointee |= 1 << UInt64(slot & 63)
    return true
  }

  /// The key retirement must invalidate by, or nil when this storage
  /// carries no live installation for the PASID. Nil is fail-closed:
  /// invalidation without the exact architectural key is never guessed.
  @_semantics("tarwin.context.any")
  public func key(forPasid pasid: UInt32) -> SvaContextKey? {
    guard let slot = slot(pasid), unsafe word(slot >> 6).pointee & (1 << UInt64(slot & 63)) != 0
    else { return nil }
    return unsafe SvaContextKey(addressSpace: word(keyBase + slot).pointee)
  }

  /// Drop the retained key. Only a completed retirement may do this; a
  /// quarantined binding resumes at its failed step and still needs the
  /// exact key.
  @_semantics("tarwin.context.any")
  public func clear(pasid: UInt32) {
    guard let slot = slot(pasid) else { return }
    unsafe word(slot >> 6).pointee &= ~(1 << UInt64(slot & 63))
    unsafe word(releaseBase + (slot >> 6)).pointee &= ~(1 << UInt64(slot & 63))
  }

  /// Remember that the unit-side release of this PASID's detached context
  /// completed. Hardware release is not idempotent on every backend — a
  /// repeated release of an already vacant context is false evidence — so
  /// the retirement step that joins it to the memory pin's release must
  /// never perform it twice when the pin half is retried.
  @_semantics("tarwin.context.any")
  func markUnitReleased(pasid: UInt32) {
    guard let slot = slot(pasid) else { return }
    unsafe word(releaseBase + (slot >> 6)).pointee |= 1 << UInt64(slot & 63)
  }

  @_semantics("tarwin.context.any")
  func isUnitReleased(pasid: UInt32) -> Bool {
    guard let slot = slot(pasid) else { return false }
    return unsafe word(releaseBase + (slot >> 6)).pointee & (1 << UInt64(slot & 63)) != 0
  }
}

extension IommuDma where T: SvaTranslation {
  /// Bind one consenting process's pinned page tables in this domain, with
  /// the IOMMU installation as exactly the attach step of `SvaDomain.bind`
  /// (Tarwin §13.12): the authority order — domain, live lease, exact
  /// consent, no duplicate — is decided before any hardware state is
  /// touched, and the kernel-chosen PASID is the only one installed. The
  /// installation's architectural invalidation key is retained in `keys`
  /// before the binding is answered, so retirement can never lose it. The
  /// caller pins the process page tables before this call and releases
  /// that pin only through the retirement sequence; `tables` is the
  /// backend's exact pinned description of them.
  ///
  /// A failure of the hardware install after authority succeeded is
  /// `.attachFailed` and the binding does not exist; the PASID was never
  /// occupied. Key-slot availability is proved before the hardware install,
  /// so damaged or undersized key storage refuses the attach without
  /// stranding a context whose invalidation key was lost.
  @_semantics("tarwin.context.any")
  public mutating func bindSharedContext(
    domain: inout SvaDomain, keys: IommuSvaKeys, consent: SvaConsentProof,
    tables: T.ProcessTables,
    validateLease: (GroupLease) -> Bool,
    validateConsent: (SvaConsentProof) -> Bool
  ) -> Result<SvaBinding, SvaBindRejection> {
    let lease = consent.lease
    return domain.bind(
      consent: consent, validateLease: validateLease, validateConsent: validateConsent
    ) { pasid in
      // Key retention is proved before hardware is touched: an install
      // whose architectural invalidation key cannot be retained must never
      // become a stranded context the retirement order cannot invalidate.
      guard keys.canStore(pasid: pasid),
        let key = installSharedContext(lease: lease, pasid: pasid, tables: tables),
        keys.store(pasid: pasid, key: key)
      else { return false }
      return true
    }
  }

  /// Bind one consenting process's pinned page tables behind the
  /// shared-virtual enablement gate (Tarwin §13.12; DeviceKit.md §10.1).
  /// This is the only bind admission a root-complex composition may use:
  /// `bindSharedContext` without the gate exists for translation-unit
  /// compositions whose device model is not PCIe-mediated. The gate's
  /// evidence is consulted twice under the same serialization: once
  /// before the domain's authority order runs, so a function without
  /// completed enablement is refused as `.deviceSvaNotEnabled` rather
  /// than consuming authority evidence, and again inside the attach step
  /// against the kernel-chosen PASID, so the exact width the device was
  /// enabled with bounds the installation itself. The lease inside the
  /// evidence must equal the consent's lease exactly — a restarted driver
  /// re-enables under its new epoch and never inherits the dead
  /// instance's enablement, just as it never inherits its consents.
  ///
  /// The gate records nothing here: enablement is made by the feature
  /// programmer's completion and erased only when no binding of the node
  /// remains, both outside the bind path.
  @_semantics("tarwin.context.any")
  public mutating func bindSharedContext(
    domain: inout SvaDomain, keys: IommuSvaKeys, gate: borrowing SvaEnablementGate,
    consent: SvaConsentProof, tables: T.ProcessTables,
    validateLease: (GroupLease) -> Bool,
    validateConsent: (SvaConsentProof) -> Bool
  ) -> Result<SvaBinding, SvaBindRejection> {
    let lease = consent.lease
    // The evidence must belong to the exact lease the consent names: a
    // record of the same node under another epoch is the dead or the
    // replacement instance's enablement, never this lease's, so the bind
    // is refused before authority rather than reaching the install.
    guard gate.evidence(forNode: lease.node)?.lease == lease else {
      return .failure(.deviceSvaNotEnabled)
    }
    return domain.bind(
      consent: consent, validateLease: validateLease, validateConsent: validateConsent
    ) { pasid in
      // The width proof runs against the kernel-chosen PASID at the exact
      // install step: authority has already passed, so a refusal here is
      // an attach failure of hardware state that was never made, and the
      // PASID was never occupied.
      guard gate.admits(lease: lease, pasid: pasid),
        keys.canStore(pasid: pasid),
        let key = installSharedContext(lease: lease, pasid: pasid, tables: tables),
        keys.store(pasid: pasid, key: key)
      else { return false }
      return true
    }
  }

  /// Drive one binding through the mandatory retirement order of
  /// `SvaDomain.retire` with the IOMMU steps wired to this unit (Tarwin
  /// §19.4 rule 5, §13.12): stop page requests, detach the context,
  /// invalidate it in the unit, invalidate every offered device cache for
  /// exactly the PASID, drain the binding's outstanding writes, and only
  /// then release the page-table pin. The three device-adjacent steps —
  /// stopping the page-request service, draining the device and releasing
  /// the memory pin — remain the caller's exact evidence because they are
  /// owned by the fault service, the device reset composition and the
  /// memory manager rather than by the translation unit.
  ///
  /// The unit invalidation carries the exact architectural key retained at
  /// installation; a binding whose key is absent quarantines at the
  /// invalidating step rather than invalidating by a guessed key. The
  /// pin-release step first completes the unit-side release of the
  /// detached context — exactly once, even across a retried step — because
  /// the PASID's quarantine marker must be vacant before the process
  /// tables the hardware walked through it can be freed. Because
  /// the IOMMU operations run against the lease's `(group, epoch)` even
  /// after group teardown has begun, the same call is valid inside slot
  /// revocation with the lease the binding was made under. An uncertain
  /// step leaves the binding quarantined at exactly that step and the same
  /// call retried; completed steps are never repeated. Only a completed
  /// retirement drops the retained key.
  @_semantics("tarwin.context.any")
  public mutating func retireSharedContext(
    domain: inout SvaDomain, keys: IommuSvaKeys, lease: GroupLease, pasid: UInt32,
    stopRequests: (UInt64, UInt32) -> SvaCompletion,
    drainWrites: (UInt64, UInt32) -> SvaCompletion,
    releasePageTables: (UInt64, UInt32) -> SvaCompletion
  ) -> Bool {
    let retired = domain.retire(
      pasid: pasid,
      stopRequests: stopRequests,
      detach: { _, requested in
        detachSharedContext(lease: lease, pasid: requested) ? .complete : .uncertain
      },
      invalidateIotlb: { _, requested in
        guard let key = keys.key(forPasid: requested) else { return .uncertain }
        return invalidateSharedContext(lease: lease, pasid: requested, key: key)
          ? .complete : .uncertain
      },
      invalidateAtc: { _, requested in
        invalidateSharedContextDeviceCaches(lease: lease, pasid: requested)
          ? .complete : .uncertain
      },
      drainWrites: drainWrites,
      releasePageTables: { group, requested in
        // The unit release is the exact prerequisite of the pin release:
        // the PASID's table entry stays nonzero as the quarantine marker
        // until invalidation completed, and only a vacant entry lets the
        // memory composition free tables the hardware can no longer walk.
        // It is not idempotent on every backend, so the retained release
        // bit performs it exactly once even when the pin half is retried.
        if !keys.isUnitReleased(pasid: requested) {
          guard releaseSharedContext(lease: lease, pasid: requested) else { return .uncertain }
          keys.markUnitReleased(pasid: requested)
        }
        return releasePageTables(group, requested)
      })
    if retired { keys.clear(pasid: pasid) }
    return retired
  }

  /// Retire every binding of the domain in the same mandatory order each,
  /// as slot revocation and domain teardown require. A binding that cannot
  /// finish remains quarantined with its PASID, key and pin occupied, and
  /// the domain is not empty; the same call is retried, and bindings whose
  /// retirement already completed are not revisited.
  @_semantics("tarwin.context.any")
  public mutating func retireAllSharedContexts(
    domain: inout SvaDomain, keys: IommuSvaKeys, lease: GroupLease,
    stopRequests: (UInt64, UInt32) -> SvaCompletion,
    drainWrites: (UInt64, UInt32) -> SvaCompletion,
    releasePageTables: (UInt64, UInt32) -> SvaCompletion
  ) -> Bool {
    while let binding = domain.firstBinding {
      guard
        retireSharedContext(
          domain: &domain, keys: keys, lease: lease, pasid: binding.pasid,
          stopRequests: stopRequests, drainWrites: drainWrites,
          releasePageTables: releasePageTables)
      else { return false }
    }
    return true
  }

  /// Retire the binding one exact consent authorized, as consent
  /// revocation and process exit require (Tarwin §22.5: consent is
  /// continuing authority, never a one-time permission). The consent
  /// identifier is the exact binding key — a driver-restated process or
  /// PASID is never trusted — so revocation names exactly the binding the
  /// manager authenticated, in one indexed probe of the domain. True when
  /// no binding of the consent remains: either none was made or its
  /// retirement completed. False leaves the binding quarantined at its
  /// exact step for the same call to be retried.
  @_semantics("tarwin.context.any")
  public mutating func retireSharedConsent(
    domain: inout SvaDomain, keys: IommuSvaKeys, lease: GroupLease, consentID: UInt64,
    stopRequests: (UInt64, UInt32) -> SvaCompletion,
    drainWrites: (UInt64, UInt32) -> SvaCompletion,
    releasePageTables: (UInt64, UInt32) -> SvaCompletion
  ) -> Bool {
    guard let binding = domain.binding(forConsent: consentID) else { return true }
    return retireSharedContext(
      domain: &domain, keys: keys, lease: lease, pasid: binding.pasid,
      stopRequests: stopRequests, drainWrites: drainWrites,
      releasePageTables: releasePageTables)
  }

  /// Invalidate one live process-address range of a binding after memory
  /// management removed or narrowed its translation (Tarwin §13.12): every
  /// unit page invalidation completes before the first PASID-tagged device
  /// cache invalidation, so no device can refill its cache from the unit's
  /// stale entry. The invalidation carries the exact retained key of the
  /// installation; a missing key is fail-closed and leaves the memory range
  /// quarantined for retry rather than invalidating by a guess.
  @_semantics("tarwin.context.any")
  public mutating func invalidateSharedBindingPages(
    keys: IommuSvaKeys, lease: GroupLease, pasid: UInt32, base: UInt64, bytes: UInt64
  ) -> Bool {
    guard let key = keys.key(forPasid: pasid) else { return false }
    return invalidateSharedPages(lease: lease, pasid: pasid, key: key, base: base, bytes: bytes)
  }
}
