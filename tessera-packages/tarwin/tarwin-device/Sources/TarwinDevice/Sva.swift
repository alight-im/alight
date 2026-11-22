// Shared virtual addressing: binding a process's page tables to a device's
// PASID (Tarwin.md section 19.4 item 5, section 13.12). The binding lifecycle
// follows the same rule as DMA unmapping: invalidation completes before the
// page tables can be released, always; there is no deferred invalidation.

/// Architectural PASID width on PCIe, SMMUv3 substreams and VT-d. PASID zero
/// is never allocated: on every supported interconnect it names the
/// no-PASID traffic of the function itself, so a bound process must never
/// share it (DV-017).
public let pasidArchitecturalSpace: UInt32 = 1 << 20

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
/// the owning process; the page-table pin is composition-owned and held from
/// successful bind until `releasingPageTables` completes.
public struct SvaBinding: Equatable {
  public let pasid: UInt32
  public let process: UInt64
  public internal(set) var phase: SvaRetirePhase

  public init(pasid: UInt32, process: UInt64) {
    self.pasid = pasid
    self.process = process
    self.phase = .bound
  }
}

public enum SvaBindRejection: Equatable, Error {
  /// The domain has no free binding slot or no free PASID.
  case capacity
  /// The process already holds a binding in this domain (DV-017).
  case duplicateProcess
  /// The platform refused the attach.
  case attachFailed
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
  private var occupied = InlineArray<16, UInt64>(repeating: 0)
  public private(set) var count = 0
  private let ownedStorage: UnsafeMutableRawPointer?

  public static func storageBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= maximumCapacity else { return nil }
    return StorageCarver.bytes(SvaBinding.self, capacity)
      + StorageCarver.bytes(Int32.self, StorageCarver.tableSlots(capacity))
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
    slots = carver.carve(SvaBinding.self, capacity, SvaBinding(pasid: 0, process: 0))
    byProcess = carver.table(capacity)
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

  /// The binding with the lowest PASID, or nil when the domain is empty.
  public var firstBinding: SvaBinding? { firstOccupied().map { slots[$0] } }

  /// Bind a process's page tables to a fresh PASID. `attach` programs the
  /// IOMMU (substream on SMMUv3, scalable-mode context on VT-d) for exactly
  /// this domain, PASID and page-table root; it is invoked only after the
  /// kernel chose the PASID, never with driver-supplied geometry. The
  /// page-table pin is taken by composition before this call and released
  /// only through retirement.
  @discardableResult
  public mutating func bind(
    process: UInt64, attach: (UInt32) -> Bool
  ) -> Result<SvaBinding, SvaBindRejection> {
    guard process != 0 else { return .failure(.attachFailed) }
    guard binding(forProcess: process) == nil else { return .failure(.duplicateProcess) }
    guard let pasid = freePasid() else { return .failure(.capacity) }
    guard attach(pasid) else { return .failure(.attachFailed) }
    let binding = SvaBinding(pasid: pasid, process: process)
    let slot = Int(pasid) - 1
    slots[slot] = binding
    occupied[slot >> 6] |= 1 << UInt64(slot & 63)
    byProcess.insert(mix(process), Int32(slot))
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

/// Validation of one device page request (PRI) before it is translated into
/// a memory fault of the bound process. The composition's fault service
/// then treats it like the CPU fault of section 13.12: same permissions,
/// same page tables. A request naming a PASID with no live bound binding,
/// a misaligned address or no valid access is answered as a failure to the
/// device, never serviced (DV-017).
public struct SvaPageRequest: Equatable {
  public let pasid: UInt32
  public let address: UInt64
  public let access: DmaAccess
  public let last: Bool

  public init?(pasid: UInt32, address: UInt64, access: DmaAccess, last: Bool, page: UInt64) {
    guard pasid != 0, page != 0, page & (page - 1) == 0, address & (page - 1) == 0
    else { return nil }
    self.pasid = pasid
    self.address = address
    self.access = access
    self.last = last
  }
}

public enum SvaPageVerdict: Equatable {
  /// The request is well-formed and names a live binding; the fault service
  /// may service it with the process's own permissions.
  case service(process: UInt64, address: UInt64, access: DmaAccess)
  /// The PASID has no live binding in this domain.
  case noBinding
  /// The request is malformed; it is failed back to the device.
  case malformed
}

extension SvaDomain {
  /// A retiring or quarantined binding never services new page requests:
  /// its translations are being torn down and a fresh faulting install
  /// would extend a lifetime the retirement evidence no longer covers.
  public func verdict(for request: SvaPageRequest) -> SvaPageVerdict {
    guard let binding = binding(forPasid: request.pasid) else { return .noBinding }
    guard case .bound = binding.phase else { return .noBinding }
    return .service(process: binding.process, address: request.address, access: request.access)
  }
}
