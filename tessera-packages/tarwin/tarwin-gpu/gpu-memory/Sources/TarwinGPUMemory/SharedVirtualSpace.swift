import TarwinDevice
import TarwinGPU
import TarwinMM
import TarwinObject

/// What the machine's IOMMU and the device do for one PASID of a
/// shared-virtual GPU address space (Tarwin §19.4 item 5, §13.12). The
/// architecture port that owns the IOMMU of the device's group implements
/// it; the order in which the steps are asked for is `SvaDomain`'s.
public protocol GpuSharedVirtualHardware: ~Copyable {
  /// Pin the page tables named by `process` — the memory manager's exact
  /// address-space identity, not the process object koid — for the device
  /// and program the IOMMU so that `pasid` of `group` translates through
  /// them. False leaves nothing pinned and nothing programmed.
  mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool
  /// One step of the retirement of `pasid`. A step is repeated until it
  /// answers `complete` and is not asked for again after that.
  mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion

  /// Drop every translation of the 4 KiB-granule range `[base, base + size)`
  /// cached for the live binding of `pasid`, in the IOMMU and in every bound
  /// device's address-translation cache. The process's own tables have
  /// already withdrawn or narrowed the range, as they have for a processor
  /// shootdown (Tarwin §13.12); true means a later device access must raise
  /// a new translation request exactly as a processor access raises a new
  /// fault. False means completion is uncertain: pages already invalidated
  /// stay invalidated, the memory owner keeps the backing quarantined, and
  /// the same idempotent operation may be retried. A missing binding, a
  /// foreign group, a zero or unaligned size or base, and overflow are
  /// refusals, never partial successes. Units without device translation
  /// caches have no device-cache half to complete. The work is the range's
  /// granules and the fixed endpoint count of the group.
  mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool
}

/// Why a shared-virtual GPU address space was not made. In every case the
/// device is left without a PASID for the process, and the driver builds a
/// driver-managed address space with its own admitted mappings instead
/// (Tarwin.md sections 13.12 and 22.7: shared virtual addressing is never fallen back to or
/// from silently).
public enum GpuSharedVirtualRefusal: Equatable, Error {
  /// The context, device, epoch, consent/process pair or record storage is
  /// not usable.
  case invalid
  /// The consent names a lease of another IOMMU group.
  case consentOutsideDomain
  /// The exact lease inside the consent is not the live slot lease.
  case leaseNotLive
  /// The manager-owned consent surface does not contain exactly this
  /// identifier, client process and lease.
  case consentInvalid
  /// The device's domain has no free PASID.
  case capacity
  /// The process's page tables are already bound to this device.
  case alreadyBound
  /// The memory manager has no free binding, or the IOMMU refused.
  case attachFailed
  /// The function's shared-virtual features are not enabled for the exact
  /// lease inside the consent. Without ATS there is no device translation
  /// cache the retirement order can invalidate, and without PRI there is no
  /// page-request channel the memory manager can service.
  case deviceSvaNotEnabled
}

/// A shared-virtual GPU address space joined to the device's PASIDs and to
/// the memory manager (Tarwin §22.1 rule 3: "for shared virtual addressing
/// they use the process's page tables (section 13.12)").
///
/// Making one authenticates the client-process consent and exact live slot
/// lease before anything is programmed, binds the process's page tables to a
/// PASID the device's `SvaDomain` chooses, records the binding in the memory
/// manager's `SharedVirtualAddressingTable`, under which device page
/// requests are answered with the process's own permissions, and starts a
/// `GpuAddressSpace` of that PASID. `map` admits a range from what the
/// process's address space holds at an address, not from facts a driver or
/// client states. `retire` runs the one retirement both orders agree on.
///
/// The caller serializes a space with the device's domain (the device
/// lock) and reads the process's address space under the lock that
/// protects it. Nothing here allocates, and no operation's cost depends on
/// how many bindings the domain or the memory manager holds.
public struct GpuSharedVirtualSpace: ~Copyable {
  /// The admitted ranges. Commands are checked against it with `resolve`.
  public private(set) var space: GpuAddressSpace
  /// The device group whose domain holds the PASID.
  public let group: UInt64
  public let pasid: UInt32
  /// The memory manager's identity of the process page tables: the
  /// boot-local, generation-checked address-space name a composition stores
  /// as the process's `initialMap`, never the process object koid and never
  /// a driver-restated value.
  public let memorySpace: UInt64
  private let binding: SharedVirtualBindingHandle
  private var bound = true
  private var retirement = GpuSvaRetirement()
  private var began = false

  /// `process` is the owner of `userSpace` wherever one is passed later;
  /// `memorySpace` is the memory manager's exact address-space name of that
  /// same live process. The consent proof and the device domain authenticate
  /// the object-process identity, while the memory binding and page-table
  /// pin use `memorySpace`; confusing those namespaces would bind another
  /// tenant's tables or make memory revocations miss the device. `consent`
  /// is the exact manager-issued proof that this process consented
  /// to the device-group lease whose driver asked for the binding. The two
  /// validation closures are the composition's live lease and manager-owned
  /// consent surfaces; they run before the memory manager or IOMMU is
  /// touched. `geometry` is the range of the process's user addresses the
  /// device may be given. `storage` holds pristine records, one for each
  /// range admitted at once, and is the space's until `retired`; the caller
  /// makes the records pristine again before another space is given them.
  ///
  /// `sharedVirtualEnablement` is the PCIe-mediated composition's pinned
  /// evidence that the exact consenting lease completed ATS/PRI/PASID
  /// enablement. When supplied, it is consulted twice: exact lease evidence
  /// must exist before the domain's authority checks, and the domain's
  /// selected PASID must fit the enabled width immediately before either
  /// side of the install is touched. The optional nil form is only for a
  /// translation-unit composition whose device model is not PCIe-mediated;
  /// a PCIe root-complex composition never passes nil.
  // Invariant: `hardware` and a non-nil gate are addressed only for the
  // duration of the bind, through pointers that do not leave it.
  public init<H: GpuSharedVirtualHardware & ~Copyable>(
    process: ProcessKey, memorySpace: UInt64, consent: SvaConsentProof,
    validateLease: (GroupLease) -> Bool,
    validateConsent: (SvaConsentProof) -> Bool,
    context: UInt64, device: UInt64, slotEpoch: UInt64,
    geometry: GpuAddressSpaceGeometry,
    storage: UnsafeMutableBufferPointer<GpuTranslationRecord>,
    domain: inout SvaDomain, bindings: borrowing SharedVirtualAddressingTable,
    hardware: inout H,
    sharedVirtualEnablement gate: UnsafePointer<SvaEnablementGate>? = nil
  ) throws(GpuSharedVirtualRefusal) {
    guard memorySpace != 0, consent.process == process.id else { throw .invalid }
    // A PCIe function's completed ATS/PRI/PASID enablement is continuing
    // admission evidence, not a capability the driver restates. As at the
    // device kernel's gated bridge, absence or a lease mismatch is decided
    // before the domain's authority order consumes consent evidence. The
    // optional nil form exists only for a non-PCIe-mediated translation
    // composition whose device model has no such feature gate.
    if let gate = unsafe gate {
      guard unsafe gate.pointee.evidence(forNode: consent.lease.node)?.lease == consent.lease
      else { throw .deviceSvaNotEnabled }
    }
    // The PASID the domain will choose: the address space is made first, so
    // that nothing is bound when its arguments are refused. The domain is
    // serialized by its caller, so no other binding can take it before the
    // attach closure runs. When no PASID is free the domain's bind cannot
    // decide the earlier authority failures itself; decide them in exactly
    // its order before reporting capacity. In the ordinary path the domain
    // performs each authentication check once inside its atomic operation.
    guard let chosen = domain.freePasid() else {
      guard consent.lease.group == domain.group else { throw .consentOutsideDomain }
      guard validateLease(consent.lease) else { throw .leaseNotLive }
      guard validateConsent(consent) else { throw .consentInvalid }
      guard domain.binding(forProcess: process.id) == nil else { throw .alreadyBound }
      throw .capacity
    }
    guard
      let made = unsafe GpuAddressSpace(
        process: process, context: context, device: device, slotEpoch: slotEpoch,
        kind: .sharedVirtual(pasid: chosen), geometry: geometry, storage: storage)
    else { throw .invalid }
    let group = domain.group
    var handle: SharedVirtualBindingHandle? = nil
    let result = withUnsafeMutablePointer(to: &hardware) { hardware in
      domain.bind(
        consent: consent,
        validateLease: validateLease,
        validateConsent: validateConsent
      ) { pasid in
        // Width admission is decided against the PASID the domain actually
        // selected, immediately before either side of the install is
        // touched. The precheck above only proves the exact lease has
        // enablement evidence; this second consult proves the selected
        // PASID fits the width that evidence admits.
        if let gate = unsafe gate,
          !(unsafe gate.pointee.admits(lease: consent.lease, pasid: pasid))
        {
          return false
        }
        guard pasid == chosen,
          let record = bindings.bind(device: group, pasid: pasid, process: memorySpace)
        else { return false }
        guard unsafe hardware.pointee.attach(group: group, pasid: pasid, process: memorySpace)
        else {
          // Nothing was attached, so there is no translation to invalidate.
          // Unbinding this exact fresh handle cannot fail; the closure is
          // positive because no device translation exists yet.
          _ = bindings.unbind(record) { _, _, _ in true }
          return false
        }
        handle = record
        return true
      }
    }
    guard case .success = result, let handle else {
      switch result {
      case .failure(.consentOutsideDomain): throw .consentOutsideDomain
      case .failure(.leaseNotLive): throw .leaseNotLive
      case .failure(.consentInvalid): throw .consentInvalid
      case .failure(.capacity): throw .capacity
      case .failure(.duplicateProcess): throw .alreadyBound
      case .failure(.deviceSvaNotEnabled): throw .deviceSvaNotEnabled
      case .failure(.attachFailed), .success: throw .attachFailed
      }
    }
    space = made
    self.group = group
    pasid = chosen
    self.memorySpace = memorySpace
    binding = handle
  }

  /// Admit `bytes` at `allocationOffset` of a charged allocation, which the
  /// process has mapped at `address`. The facts are read here: the mapping
  /// that `userSpace`, the address space of the space's process, holds at
  /// `address` must be a shared mapping of the Memory object `header`
  /// names, cover the whole allocation from `address`, and allow what the
  /// device is asked to do. The GPU address is `address + allocationOffset`.
  ///
  /// A range stays admitted when the process later unmaps or protects the
  /// mapping; the device then faults, as the CPU would, and is refused.
  // Invariant: `header` is a live object header the caller holds a
  // reference to; it is read, and handed to the address space, only.
  public mutating func map(
    allocation: borrowing GpuAllocation, memory header: UnsafePointer<ObjectHeader>,
    address: UInt64, allocationOffset: UInt64, bytes: UInt64, access: GpuTranslationAccess,
    userSpace: borrowing UserAddressSpace, memory: borrowing MemoryComposition
  ) -> GpuTranslation? {
    guard !began,
      let found = userSpace.lookup(address, write: access.write, execute: access.execute),
      found.options & UInt32(MemoryCallConstants.mapPrivate) == 0,
      let koid = memory.koid(forObject: found.object), unsafe koid == header.pointee.koid,
      let object = memory.objects.info(found.object),
      allocation.bytes <= found.size - (address - found.base),
      let facts = GpuProcessMappingFacts(
        process: space.process, memory: koid, address: address, offset: found.objectOffset,
        bytes: allocation.bytes, read: true, write: found.protection == .readWrite,
        execute: found.protection == .readExecute)
    else { return nil }
    return unsafe space.mapShared(
      allocation: allocation, memory: header,
      memoryBytes: UInt64(object.pages) * UInt64(memory.objects.pageSize), mapping: facts,
      allocationOffset: allocationOffset, bytes: bytes, access: access)
  }

  /// Remove one admitted range, once the driver has made sure no command
  /// that names it is still running.
  public mutating func unmap(gpuAddress: UInt64, bytes: UInt64) -> Bool {
    space.unmap(gpuAddress: gpuAddress, bytes: bytes) { _ in true }
  }

  /// The request the memory manager answers for a device page request of
  /// `domain` (`SharedVirtualAddressingTable.service` or `serviceFault`,
  /// with the address space of the process the request names). `memorySpace`
  /// translates the object-process identity held by the domain into the exact
  /// memory-manager address-space name; it is composition evidence, never a
  /// driver-restated identifier. The exact nonzero page-table epoch is copied
  /// from the memory manager's live
  /// binding, so a request queued across unbind and a later rebind of the
  /// same device, PASID and process is stale instead of valid again. A
  /// writable-executable request is malformed under Tarwin's memory
  /// permissions rather than servable as either half. Nil when the PASID
  /// has no binding or its binding is retiring: the request is failed back
  /// to the device.
  public static func pageRequest(
    _ request: SvaPageRequest, kind: DevicePageRequestKind, domain: borrowing SvaDomain,
    bindings: borrowing SharedVirtualAddressingTable,
    memorySpace: (UInt64) -> UInt64?
  ) -> DevicePageRequest? {
    guard case .service(let process, let address, let access) = domain.verdict(for: request),
      !(access.contains(.write) && access.contains(.execute)),
      let map = memorySpace(process),
      let epoch = bindings.pageTableEpoch(device: domain.group, pasid: request.pasid, process: map)
    else { return nil }
    return DevicePageRequest(
      kind: kind, device: domain.group, pasid: request.pasid, process: map,
      address: address, write: access.contains(.write), execute: access.contains(.execute),
      pageTableEpoch: epoch)
  }

  /// The memory-manager request for a device page request of this space.
  /// Only the exact object process that owns the space is translated through
  /// its stored address-space name.
  public func pageRequest(
    _ request: SvaPageRequest, kind: DevicePageRequestKind, domain: borrowing SvaDomain,
    bindings: borrowing SharedVirtualAddressingTable
  ) -> DevicePageRequest? {
    let owner = space.process.id
    let map = memorySpace
    return Self.pageRequest(
      request, kind: kind, domain: domain, bindings: bindings,
      memorySpace: { $0 == owner ? map : nil })
  }

  /// True once `retire` finished: the PASID is free, the page tables are
  /// released and the record storage is the caller's again.
  public var retired: Bool { retirement.complete }

  /// The step of the address space's retirement whose evidence is awaited.
  public var pending: GpuSvaRetireStep? { retirement.pending }

  /// Retire the space: when the context or the process ends, the device
  /// resets, or shared virtual addressing is revoked. The first call stops
  /// the space resolving and admitting anything. Each call then takes the
  /// PASID's retirement as far as the hardware reports complete, in
  /// `SvaDomain`'s order (stop requests, detach, invalidate the IOMMU's and
  /// the device's translations, drain writes, release the page tables), and
  /// the address space follows: its admitted ranges leave after the writes
  /// drained, and the memory manager's binding with the page tables. False
  /// until everything finished; call again, the finished steps are not
  /// repeated.
  ///
  /// A PASID the domain has already retired (`SvaDomain.retireAll`, on the
  /// revocation of the device's slot) has had every step: the call then
  /// only withdraws the memory manager's binding and the admitted ranges.
  // Invariant: `hardware` is addressed only for the duration of the
  // domain's retirement, through a pointer that does not leave it.
  public mutating func retire<H: GpuSharedVirtualHardware & ~Copyable>(
    domain: inout SvaDomain, bindings: borrowing SharedVirtualAddressingTable,
    hardware: inout H
  ) -> Bool {
    if retirement.complete { return true }
    guard domain.group == group else { return false }
    if !began {
      guard retirement.begin(&space) else { return false }
      began = true
    }
    let process = space.process.id
    // While the memory manager's binding stands no other space can have
    // taken this PASID, so a binding of this process under it is this one.
    var finished: UInt8 = 6
    if bound, let live = domain.binding(forPasid: pasid), live.process == process {
      let done = withUnsafeMutablePointer(to: &hardware) { hardware in
        domain.retire(
          pasid: pasid,
          stopRequests: { unsafe hardware.pointee.retire(.stoppingRequests, group: $0, pasid: $1) },
          detach: { unsafe hardware.pointee.retire(.detaching, group: $0, pasid: $1) },
          invalidateIotlb: {
            unsafe hardware.pointee.retire(.invalidatingIotlb, group: $0, pasid: $1)
          },
          invalidateAtc: {
            unsafe hardware.pointee.retire(.invalidatingAtc, group: $0, pasid: $1)
          },
          drainWrites: { unsafe hardware.pointee.retire(.drainingWrites, group: $0, pasid: $1) },
          releasePageTables: {
            unsafe hardware.pointee.retire(.releasingPageTables, group: $0, pasid: $1)
          })
      }
      if !done {
        guard case .quarantined(let step)? = domain.binding(forPasid: pasid)?.phase else {
          return false
        }
        finished = step.rawValue
      }
    }
    if finished == 6, bound {
      // The device's cached translations were invalidated two steps ago.
      _ = bindings.unbind(binding) { _, _, _ in true }
      bound = false
    }
    return retirement.advance(&space) { step, _ in
      switch step {
      case .detachPasid: finished > SvaStep.detaching.rawValue
      case .invalidateTranslations: finished > SvaStep.invalidatingAtc.rawValue
      case .drainWrites: finished > SvaStep.drainingWrites.rawValue
      case .releasePageTables: finished > SvaStep.releasingPageTables.rawValue
      }
    }
  }
}
