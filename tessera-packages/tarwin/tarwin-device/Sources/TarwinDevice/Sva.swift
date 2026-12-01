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
public struct SvaDomain: Equatable {
  public let group: UInt64
  public private(set) var bindings: [SvaBinding]
  public let capacity: Int

  public init?(group: UInt64, capacity: Int) {
    guard group != 0, capacity > 0, capacity <= 1024 else { return nil }
    self.group = group
    self.capacity = capacity
    self.bindings = []
  }

  /// The lowest nonzero PASID not bound or quarantined in this domain. A
  /// PASID is never reused while any binding record still names it, so a
  /// quarantined PASID stays occupied until its retirement completes.
  public func freePasid() -> UInt32? {
    var candidate: UInt32 = 1
    while candidate < pasidArchitecturalSpace {
      var taken = false
      for binding in bindings where binding.pasid == candidate {
        taken = true
        break
      }
      if !taken { return candidate }
      candidate &+= 1
    }
    return nil
  }

  public func binding(forPasid pasid: UInt32) -> SvaBinding? {
    for binding in bindings where binding.pasid == pasid { return binding }
    return nil
  }

  public func binding(forProcess process: UInt64) -> SvaBinding? {
    for binding in bindings where binding.process == process { return binding }
    return nil
  }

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
    guard bindings.count < capacity, let pasid = freePasid() else {
      return .failure(.capacity)
    }
    guard attach(pasid) else { return .failure(.attachFailed) }
    let binding = SvaBinding(pasid: pasid, process: process)
    bindings.append(binding)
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
    guard let index = bindings.firstIndex(where: { $0.pasid == pasid }) else { return false }
    var binding = bindings[index]
    if case .released = binding.phase { return false }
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
    func run(
      _ step: SvaStep, _ action: (UInt64, UInt32) -> SvaCompletion
    ) -> Bool {
      switch action(group, pasid) {
      case .complete:
        return true
      case .uncertain, .fault:
        binding.phase = .quarantined(step)
        bindings[index] = binding
        return false
      }
    }
    for stepIndex in start..<6 {
      let step = SvaStep(rawValue: UInt8(stepIndex))!
      let done: Bool
      switch step {
      case .stoppingRequests: done = run(step, stopRequests)
      case .detaching: done = run(step, detach)
      case .invalidatingIotlb: done = run(step, invalidateIotlb)
      case .invalidatingAtc: done = run(step, invalidateAtc)
      case .drainingWrites: done = run(step, drainWrites)
      case .releasingPageTables: done = run(step, releasePageTables)
      }
      guard done else { return false }
    }
    binding.phase = .released
    bindings.remove(at: index)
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
    var all = true
    while let pasid = bindings.first?.pasid {
      if !retire(
        pasid: pasid, stopRequests: stopRequests, detach: detach,
        invalidateIotlb: invalidateIotlb, invalidateAtc: invalidateAtc,
        drainWrites: drainWrites, releasePageTables: releasePageTables)
      {
        all = false
        break
      }
    }
    return all && bindings.isEmpty
  }

  public var isEmpty: Bool { bindings.isEmpty }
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
