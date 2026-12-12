// Shared virtual addressing: binding a process's page tables to a device's
// PASID (Tarwin.md section 19.4 item 5, section 13.12). The binding lifecycle
// follows the same rule as DMA unmapping: invalidation completes before the
// page tables can be released, always; there is no deferred invalidation.

/// Architectural PASID width on PCIe, SMMUv3 substreams and VT-d. PASID zero
/// is never allocated: on every supported interconnect it names the
/// no-PASID traffic of the function itself, so a bound process must never
/// share it (DV-017).
public let pasidArchitecturalSpace: UInt32 = 1 << 20

/// The exact process-consent proof a driver presents when it asks the kernel
/// to bind a client's page tables to a PASID. This is the kernel boundary's
/// representation of the manager's consent record: the client process is the
/// memory owner, while the lease is the exact device-group assignment whose
/// driver may present the proof. The proof is a value, not authority by
/// itself; `SvaDomain.bind` authenticates it against composition-owned live
/// lease and consent surfaces before anything is programmed.
public struct SvaConsentProof: Equatable, Sendable {
  public let id: UInt64
  /// The consenting client process whose page tables may be bound.
  public let process: UInt64
  /// The exact slot lease the consent names.
  public let lease: GroupLease

  public init?(id: UInt64, process: UInt64, lease: GroupLease) {
    guard id != 0, process != 0, lease.node != 0, lease.group != 0,
      lease.process != 0, lease.epoch != 0
    else { return nil }
    self.init(uncheckedID: id, process: process, lease: lease)
  }

  private init(uncheckedID id: UInt64, process: UInt64, lease: GroupLease) {
    self.id = id
    self.process = process
    self.lease = lease
  }

  /// Storage filler for slots whose occupancy bit is clear. Every field is
  /// nonzero so the value never violates the type invariant if inspected
  /// after being accidentally substituted for a live record.
  static let storageFiller = SvaConsentProof(
    uncheckedID: 1, process: 1, lease: GroupLease(node: 1, group: 1, process: 1, epoch: 1))
}

public enum SvaStep: UInt8, Equatable {
  /// Device page requests for this PASID are stopped first: after this step
  /// no new faulting translation can be installed on the binding's behalf.
  case stoppingRequests = 0
  /// The PASID is detached from the process's page tables in the IOMMU.
  case detaching = 1
  /// IOTLB invalidation for the binding's translations.
  case invalidatingIotlb = 2
  /// Device ATC invalidation for the PASID.
  case invalidatingAtc = 3
  /// Outstanding device writes of the binding are drained.
  case drainingWrites = 4
  /// Only now may the page-table pin be released.
  case releasingPageTables = 5
}

public enum SvaRetirePhase: Equatable {
  case bound
  case released
  /// A step timed out or faulted: the PASID, its slot and the page-table
  /// pin are quarantined for retry at exactly that step. Nothing is reused
  /// while uncertain; completed earlier steps are never repeated.
  case quarantined(SvaStep)
}

/// One live or retiring PASID binding. `process` is the kernel identity of
/// the owning process; the exact consent that authorized the binding is
/// retained so consent revocation can name the binding without scanning or
/// trusting a driver-restated identifier. The page-table pin is
/// composition-owned and held from successful bind until
/// `releasingPageTables` completes.
public struct SvaBinding: Equatable {
  public let pasid: UInt32
  public let process: UInt64
  public let consent: SvaConsentProof
  public internal(set) var phase: SvaRetirePhase

  public init(pasid: UInt32, process: UInt64, consent: SvaConsentProof) {
    self.pasid = pasid
    self.process = process
    self.consent = consent
    self.phase = .bound
  }
}

public enum SvaBindRejection: Equatable, Error {
  /// The consent names a lease of another IOMMU group. This is decided
  /// before either authentication surface is consulted.
  case consentOutsideDomain
  /// The exact lease inside the consent is not the live slot lease. A stale
  /// driver cannot present even a genuine pre-restart consent.
  case leaseNotLive
  /// The manager-owned consent surface does not contain exactly this
  /// identifier, client process and lease.
  case consentInvalid
  /// The domain has no free binding slot or no free PASID.
  case capacity
  /// The process already holds a binding in this domain (DV-017).
  case duplicateProcess
  /// The platform refused the attach.
  case attachFailed
  /// The function's shared-virtual features are not enabled for the exact
  /// lease the consent names: without ATS there is no device translation
  /// cache to invalidate and without PRI no page-request channel, so a
  /// binding would be unreachable hardware state. Enablement is proved
  /// from composition-owned evidence, never from driver-restated
  /// capability.
  case deviceSvaNotEnabled
}

public enum SvaCompletion: Equatable {
  case complete
  case uncertain
  case fault
}

/// Serialized PASID-binding owner for one IOMMU domain. All operations are
/// idempotent steps in the mandatory order; an uncertain step is retried,
/// never skipped, and a faulting or timed-out step quarantines the PASID
/// and its page-table pin rather than risking reuse while the device may
/// still translate (DV-017).
///
/// A domain of `capacity` bindings only ever hands out PASIDs 1...capacity:
/// the lowest free PASID cannot exceed the number of bindings plus one. So a
/// binding lives in the slot its PASID names, the free PASID is the lowest
/// clear bit of an occupancy map, and the binding of a process is one probe
/// of an index. Nothing here allocates or walks the bindings.
public struct SvaDomain: ~Copyable {
  public static let maximumCapacity = 1024
  public let group: UInt64
  public let capacity: Int
  // Invariant: both regions lie in the storage given at construction, which
  // outlives the domain; `slots` holds `capacity` initialized bindings and
  // slot `p - 1` is meaningful exactly when bit `p - 1` of `occupied` is set.
  private let slots: UnsafeMutablePointer<SvaBinding>
  private let byProcess: IndexTable
  private let byConsent: IndexTable
  private var occupied = InlineArray<16, UInt64>(repeating: 0)
  public private(set) var count = 0
  private let ownedStorage: UnsafeMutableRawPointer?

  public static func storageBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= maximumCapacity else { return nil }
    return StorageCarver.bytes(SvaBinding.self, capacity)
      + StorageCarver.bytes(Int32.self, StorageCarver.tableSlots(capacity)) * 2
  }

  /// `storage` is exclusively the domain's from here on: at least
  /// `storageBytes(capacity:)` bytes at a 16-byte aligned address, kept
  /// mapped for as long as the domain exists.
  public init?(group: UInt64, capacity: Int, storage: UnsafeMutableRawBufferPointer) {
    self.init(group: group, capacity: capacity, storage: storage, owned: nil)
  }

  init?(
    group: UInt64, capacity: Int, storage: UnsafeMutableRawBufferPointer,
    owned: UnsafeMutableRawPointer?
  ) {
    guard group != 0, let bytes = Self.storageBytes(capacity: capacity),
      let base = storage.baseAddress, storage.count >= bytes, UInt(bitPattern: base) & 15 == 0
    else { return nil }
    self.group = group
    self.capacity = capacity
    var carver = StorageCarver(base: base)
    slots = carver.carve(
      SvaBinding.self, capacity,
      SvaBinding(pasid: 0, process: 0, consent: SvaConsentProof.storageFiller))
    byProcess = carver.table(capacity)
    byConsent = carver.table(capacity)
    ownedStorage = owned
  }

  deinit {
    // Invariant: non-nil only for the hosted constructor, which allocated
    // exactly this region and gave it to no one else.
    ownedStorage?.deallocate()
  }

  private func isOccupied(_ slot: Int) -> Bool {
    occupied[slot >> 6] & (1 << UInt64(slot & 63)) != 0
  }

  /// The lowest occupied slot, or nil when the domain is empty.
  private func firstOccupied() -> Int? {
    for word in 0..<16 where occupied[word] != 0 {
      return word * 64 + occupied[word].trailingZeroBitCount
    }
    return nil
  }

  /// The lowest nonzero PASID not bound or quarantined in this domain. A
  /// PASID is never reused while any binding record still names it, so a
  /// quarantined PASID stays occupied until its retirement completes.
  public func freePasid() -> UInt32? {
    for word in 0..<16 where occupied[word] != .max {
      let slot = word * 64 + (~occupied[word]).trailingZeroBitCount
      return slot < capacity ? UInt32(slot + 1) : nil
    }
    return nil
  }

  public func binding(forPasid pasid: UInt32) -> SvaBinding? {
    guard pasid != 0, pasid <= UInt32(capacity), isOccupied(Int(pasid) - 1) else { return nil }
    return slots[Int(pasid) - 1]
  }

  public func binding(forProcess process: UInt64) -> SvaBinding? {
    byProcess.find(mix(process)) { slots[Int($0)].process == process }.map { slots[Int($0)] }
  }

  /// The binding made from one exact consent identifier, in one indexed
  /// probe. Consent revocation uses this rather than walking PASIDs; a
  /// consent identifier is never reused within a boot, so the identifier is
  /// an exact binding key even after its process has another consent.
  public func binding(forConsent consentID: UInt64) -> SvaBinding? {
    guard consentID != 0 else { return nil }
    return byConsent.find(mix(consentID)) { slots[Int($0)].consent.id == consentID }
      .map { slots[Int($0)] }
  }

  /// The binding with the lowest PASID, or nil when the domain is empty.
  public var firstBinding: SvaBinding? { firstOccupied().map { slots[$0] } }

  /// Bind a consenting process's page tables to a fresh PASID. The driver
  /// presents only the consent proof; this operation decides authority in
  /// order before touching the IOMMU. The proof must belong to this domain's
  /// group, `validateLease` must confirm that the exact lease is still the
  /// live slot owner under the composition's registry lock, and
  /// `validateConsent` must confirm exact equality with the manager-owned
  /// consent record. `attach` programs the IOMMU (substream on SMMUv3,
  /// scalable-mode context on VT-d) for exactly this domain, PASID and
  /// page-table root; it is invoked only after the kernel chose the PASID,
  /// never with driver-supplied geometry. The page-table pin is taken by
  /// composition before this call and released only through retirement.
  @discardableResult
  public mutating func bind(
    consent: SvaConsentProof,
    validateLease: (GroupLease) -> Bool,
    validateConsent: (SvaConsentProof) -> Bool,
    attach: (UInt32) -> Bool
  ) -> Result<SvaBinding, SvaBindRejection> {
    guard consent.lease.group == group else { return .failure(.consentOutsideDomain) }
    guard validateLease(consent.lease) else { return .failure(.leaseNotLive) }
    guard validateConsent(consent) else { return .failure(.consentInvalid) }
    guard binding(forConsent: consent.id) == nil, binding(forProcess: consent.process) == nil
    else { return .failure(.duplicateProcess) }
    guard let pasid = freePasid() else { return .failure(.capacity) }
    guard attach(pasid) else { return .failure(.attachFailed) }
    let binding = SvaBinding(pasid: pasid, process: consent.process, consent: consent)
    let slot = Int(pasid) - 1
    slots[slot] = binding
    occupied[slot >> 6] |= 1 << UInt64(slot & 63)
    byProcess.insert(mix(consent.process), Int32(slot))
    byConsent.insert(mix(consent.id), Int32(slot))
    count += 1
    return .success(binding)
  }

  /// Drive one binding's retirement through the mandatory step order.
  /// Every closure is idempotent, is passed (group, pasid) and answers
  /// whether the step completed. A completed binding is removed from the
  /// domain; anything else keeps its PASID and pin occupied.
  @discardableResult
  public mutating func retire(
    pasid: UInt32,
    stopRequests: (UInt64, UInt32) -> SvaCompletion,
    detach: (UInt64, UInt32) -> SvaCompletion,
    invalidateIotlb: (UInt64, UInt32) -> SvaCompletion,
    invalidateAtc: (UInt64, UInt32) -> SvaCompletion,
    drainWrites: (UInt64, UInt32) -> SvaCompletion,
    releasePageTables: (UInt64, UInt32) -> SvaCompletion
  ) -> Bool {
    guard let binding = binding(forPasid: pasid) else { return false }
    let slot = Int(pasid) - 1
    // A quarantined binding resumes at its failed step; a fresh retirement
    // starts at the first step. Completed steps are never repeated.
    let start: Int
    switch binding.phase {
    case .bound:
      start = 0
    case .quarantined(let step):
      start = Int(step.rawValue)
    case .released:
      return false
    }
    for stepIndex in start..<6 {
      let step = SvaStep(rawValue: UInt8(stepIndex))!
      let completion: SvaCompletion
      switch step {
      case .stoppingRequests: completion = stopRequests(group, pasid)
      case .detaching: completion = detach(group, pasid)
      case .invalidatingIotlb: completion = invalidateIotlb(group, pasid)
      case .invalidatingAtc: completion = invalidateAtc(group, pasid)
      case .drainingWrites: completion = drainWrites(group, pasid)
      case .releasingPageTables: completion = releasePageTables(group, pasid)
      }
      guard completion == .complete else {
        slots[slot].phase = .quarantined(step)
        return false
      }
    }
    byProcess.remove(mix(binding.process), Int32(slot)) { mix(slots[Int($0)].process) }
    byConsent.remove(mix(binding.consent.id), Int32(slot)) { mix(slots[Int($0)].consent.id) }
    occupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    count -= 1
    return true
  }

  /// Retirement of every binding, in the same mandatory order each. Used by
  /// slot revocation and domain teardown; a binding that cannot finish
  /// remains quarantined in the domain and the domain is not empty.
  @discardableResult
  public mutating func retireAll(
    stopRequests: (UInt64, UInt32) -> SvaCompletion,
    detach: (UInt64, UInt32) -> SvaCompletion,
    invalidateIotlb: (UInt64, UInt32) -> SvaCompletion,
    invalidateAtc: (UInt64, UInt32) -> SvaCompletion,
    drainWrites: (UInt64, UInt32) -> SvaCompletion,
    releasePageTables: (UInt64, UInt32) -> SvaCompletion
  ) -> Bool {
    while let slot = firstOccupied() {
      guard
        retire(
          pasid: UInt32(slot + 1), stopRequests: stopRequests, detach: detach,
          invalidateIotlb: invalidateIotlb, invalidateAtc: invalidateAtc,
          drainWrites: drainWrites, releasePageTables: releasePageTables)
      else { return false }
    }
    return true
  }

  public var isEmpty: Bool { count == 0 }
}

#if !hasFeature(Embedded)
  extension SvaDomain {
    /// Hosted convenience: a domain over storage it allocates and frees.
    public init?(group: UInt64, capacity: Int) {
      guard let bytes = Self.storageBytes(capacity: capacity) else { return nil }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
      self.init(group: group, capacity: capacity, storage: storage, owned: storage.baseAddress)
    }

    /// Every binding in ascending PASID order.
    public var bindings: [SvaBinding] {
      (1...UInt32(capacity)).compactMap { binding(forPasid: $0) }
    }
  }
#endif

/// The exact permissions a device page request asks the process fault
/// service to establish. PCIe PRI can ask for execute permission as well as
/// read and write, so this is deliberately not `DmaAccess` (which describes
/// only device DMA direction). The compatibility names mirror that direction
/// vocabulary for callers that do not use execute permission.
public struct SvaPagePermissions: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let read = Self(rawValue: 1)
  public static let write = Self(rawValue: 2)
  public static let execute = Self(rawValue: 4)
  public static let deviceRead = Self.read
  public static let deviceWrite = Self.write
  public static let both: Self = [.read, .write]
}

/// Validation of one device page request (PRI) before it is translated into
/// a memory fault of the bound process. The composition's fault service
/// then treats it like the CPU fault of section 13.12: same permissions,
/// same page tables. A request naming a PASID with no live bound binding,
/// a misaligned address or no valid access is answered as a failure to the
/// device, never serviced (DV-017).
public struct SvaPageRequest: Equatable {
  public let pasid: UInt32
  public let address: UInt64
  public let access: SvaPagePermissions
  public let last: Bool

  public init?(
    pasid: UInt32, address: UInt64, access: SvaPagePermissions, last: Bool, page: UInt64
  ) {
    guard pasid != 0, !access.isEmpty, access.rawValue & ~0x7 == 0, page != 0,
      page & (page - 1) == 0, address & (page - 1) == 0
    else { return nil }
    self.pasid = pasid
    self.address = address
    self.access = access
    self.last = last
  }
}

public enum SvaPageVerdict: Equatable {
  /// The request is well-formed and names a live binding; the fault service
  /// may service it with the process's own permissions. `device` is the
  /// stable device-node identity of the exact lease the consent names: a
  /// requester number is hardware topology, not the memory binding's device
  /// identity, and a PASID of another function in the same isolation group
  /// never silently becomes this binding's owner.
  case service(device: UInt64, process: UInt64, address: UInt64, access: SvaPagePermissions)
  /// The PASID has no live binding in this domain.
  case noBinding
  /// The request is malformed; it is failed back to the device.
  case malformed
}

/// The exact evidence one page-request service gives the process fault
/// service. `device` and `process` are the memory binding's stable kernel
/// identities from the verdict, while `requester` is the hardware requester
/// whose record raised the fault. Keeping both is deliberate: memory
/// authentication must use the stable binding identity, while diagnostics
/// and device-cache ownership still need the exact hardware source. The
/// memory composition stamps the binding's page-table epoch only after
/// authenticating `(device, pasid, process)`; the raw requester input never
/// carries that epoch.
public struct SvaFaultServiceRequest: Equatable, Sendable {
  public let device: UInt64
  public let requester: UInt32
  public let pasid: UInt32
  public let process: UInt64
  public let address: UInt64
  public let access: SvaPagePermissions

  public init(
    device: UInt64, requester: UInt32, pasid: UInt32, process: UInt64,
    address: UInt64, access: SvaPagePermissions
  ) {
    self.device = device
    self.requester = requester
    self.pasid = pasid
    self.process = process
    self.address = address
    self.access = access
  }
}

extension SvaDomain {
  /// A retiring or quarantined binding never services new page requests:
  /// its translations are being torn down and a fresh faulting install
  /// would extend a lifetime the retirement evidence no longer covers.
  public func verdict(for request: SvaPageRequest) -> SvaPageVerdict {
    guard let binding = binding(forPasid: request.pasid) else { return .noBinding }
    guard case .bound = binding.phase else { return .noBinding }
    return .service(
      device: binding.consent.lease.node, process: binding.process,
      address: request.address, access: request.access)
  }
}
