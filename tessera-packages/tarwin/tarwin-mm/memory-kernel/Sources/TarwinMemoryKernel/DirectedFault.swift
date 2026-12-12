import TarwinMM
import TarwinMMVirt
import TarwinMMVirtReclaim

// Production directed fault composition. The legacy `pageFault` entry remains
// the compatibility service; this entry uses the section 13.5 transaction
// coordinator for the whole access: one serialized mapping/backing snapshot,
// director-owned revocation quanta, backing completion validation and the
// generation-qualified publication bridge. The execution is synchronous in
// the memory-owner critical section, which is exactly the shape demanded by
// `performVirtBackingOperation` and `performVirtBackingRestoration`:
// cancellation cannot interleave with operation start. Providers whose pager
// or swap data path leaves that serialization must split at the operation
// edge and re-enter through the completion executors instead of treating this
// synchronous service as permission to drop the memory lock inside backing
// I/O.

private func virtAccess(_ access: PageFaultAccess) -> VirtFaultAccess {
  switch access {
  case .read: return .read
  case .write: return .write
  case .execute: return .execute
  }
}

private func virtOrigin(_ origin: PageFaultOrigin) -> VirtFaultOrigin {
  switch origin {
  case .user: return .user
  case .kernelUserCopy: return .kernelUserCopy
  case .kernel: return .kernel
  }
}

private func virtCause(_ cause: PageFaultCause) -> VirtFaultCause {
  switch cause {
  case .translation: return .translation
  case .permission: return .permission
  case .tagCheck: return .tagCheck
  }
}

private func pageFaultException(_ exception: VirtFaultException) -> PageFaultException {
  let kind: PageFaultExceptionKind
  switch exception.kind {
  case .pageNotMapped: kind = .pageNotMapped
  case .permission: kind = .permission
  case .guardBelow: kind = .guardBelow
  case .guardAbove: kind = .guardAbove
  case .tagCheck: kind = .tagCheck
  case .backingFailure: kind = .backingFailure
  }
  return PageFaultException(
    kind: kind, address: exception.address, guardedMappingBase: exception.guardedMappingBase)
}

private func pageFaultPanic(_ panic: VirtKernelFaultPanic) -> KernelPageFaultPanic {
  switch panic {
  case .kernelAddress: return .kernelAddress
  case .userAddressOutsideCopy: return .userAddressOutsideCopy
  }
}

private func pageFaultDisposition(
  _ terminal: VirtFaultTerminal, origin: PageFaultOrigin
) -> PageFaultDisposition {
  switch terminal {
  case .exception(let exception): return .exception(pageFaultException(exception))
  case .copyFault(let exception): return .copyFault(pageFaultException(exception))
  case .kernelPanic(let panic): return .kernelPanic(pageFaultPanic(panic))
  case .waitForMemory: return .waitForMemory
  case .tablesRefused: return .tablesRefused
  case .retry:
    // A lost backing or mapping epoch race is repaired by re-entering the
    // access. `.resume` is exactly the trap-level retry disposition: the
    // instruction faults again if no translation was published.
    return .resume
  case .configurationExhausted:
    // Fixed director capacity is composition configuration, not memory
    // pressure. Waiting for reclamation cannot manufacture a transaction
    // slot, so surface the same fail-closed tables/configuration refusal
    // the trap owner already knows how to diagnose.
    return .tablesRefused
  }
}

extension KernelMemorySpace {
  /// Merge the upgraded pager lease's authority into the backing ledger after
  /// a same-identity shared-file write upgrade. The ledger deliberately makes
  /// lease authority monotonic while an epoch is open, but a same-identity
  /// completion reuses the fault's begin-time admission rather than opening
  /// another one; without this serialized evidence merge the epoch still
  /// holds the pre-upgrade read-only lease and writable publication fails
  /// closed. The temporary admission is withdrawn immediately: opening the
  /// record is the ledger's only authority-merge edge, not an extra consumer.
  @_semantics("tarwin.context.any")
  private func refreshUpgradedFileLeaseAuthority(
    object: MemoryObjectHandle, page: Int, backing: VirtBackingIdentity,
    director: borrowing VirtFaultDirector
  ) {
    guard let current = unsafe composition.pointee.objects.backingIdentity(of: object, page: page),  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
      current.storage == .fileLease
    else { return }
    let lease = VirtPagerLease(
      token: current.leaseToken, physical: current.leasePhysical,
      write: current.leaseWritable, dirty: current.leaseDirty)
    guard lease.write,
      let admission = director.handoffs.openForPublication(
        backing, kind: .fileShared, lease: lease)
    else { return }
    _ = director.handoffs.withdrawAdmission(admission)
  }

  /// Resolve one CPU fault through the virt fault director and publish the
  /// resulting translation. `translations` must be the raw CPU translation
  /// owner, not the reverse-index decorator: the director itself reserves,
  /// commits and removes every directed relation. The decorator remains the
  /// correct owner for legacy undirected publication and range maintenance.
  ///
  /// Every phase is bounded. Revocation drains in the director's fixed 32-
  /// translation quanta; backing operations are the memory owner's existing
  /// bounded resolution paths; publication is exactly one base-page critical
  /// section. The complete call remains serialized with unmap, protect,
  /// compression, swap and teardown, so no mutation can interpose between
  /// the snapshot and publication in this synchronous integration.
  ///
  /// Device PRI/ATS requests use `directedDeviceFault`, whose IOMMU-owned
  /// joint publication operation carries the device-specific proof. This
  /// entry remains the CPU consumer path named by `map`. `preferredNode` is
  /// explicit first-touch placement evidence for backing allocated while the
  /// fault is restored; otherwise `firstTouchCPU` is the logical processor
  /// the faulting thread is executing on and immutable firmware topology
  /// supplies the node inside this serialization. The hint is scoped only
  /// around that backing operation.
  @_semantics("tarwin.context.sleepable")
  public func directedPageFault<Translations: KernelAddressTranslations>(
    _ fault: PageFault, in map: UInt64, translations: Translations,
    director: borrowing VirtFaultDirector,
    fileReadAhead: FileReadAheadContext? = nil, preferredNode: Int? = nil,
    firstTouchCPU: Int? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> PageFaultDisposition {
    if fault.origin == .kernel {
      return .kernelPanic(
        fault.address < UInt64(1) << UInt64(userBits) ? .userAddressOutsideCopy : .kernelAddress)
    }
    let failure = PageFaultException(kind: .backingFailure, address: fault.address)
    let unmapped = PageFaultException(kind: .pageNotMapped, address: fault.address)
    let disposition: PageFaultDisposition? = serialized {
      guard let faultSlot = slot(ofAddressSpace: map) else {
        return fault.origin == .user ? .exception(unmapped) : .copyFault(unmapped)
      }
      guard unsafe composition.pointee.backingProviders != nil else {  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
        return fault.origin == .user ? .exception(failure) : .copyFault(failure)
      }
      // Access/dirty accounting is not a backing transaction: the leaf is
      // already present and writable in capability. Consuming it before the
      // director prevents a clean dirty-tracked encoding from being planned
      // and republished unchanged forever.
      switch translations.consumeAccessDirtyFault(
        slot: faultSlot, fault: fault, objects: unsafe composition.pointee.objects,  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
        addressSpace: spaces[faultSlot])
      {
      case .done:
        syncTranslationTableMemory(slot: faultSlot, translations: translations)
        return .resume
      case .unchanged:
        break
      case .noMemory, .invalid, .refused:
        return .tablesRefused
      }
      let lookup = unsafe virtMemoryFaultLookup(  // Invariant: the lookup only reads live object and address-space state under the serialization this serialized block provides.
        at: fault.address, in: spaces[faultSlot], objects: composition.pointee.objects)
      var attemptNode = preferredNode
      if attemptNode == nil, let firstTouchCPU {
        attemptNode = unsafe composition.pointee.objects.allocationNode(forCPU: firstTouchCPU)  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and this immutable topology lookup is under memory serialization.
      }
      let request = VirtFaultRequest(
        consumer: .cpu(addressSpace: map), address: fault.address,
        access: virtAccess(fault.access), origin: virtOrigin(fault.origin),
        cause: virtCause(fault.cause), userBits: userBits,
        pageSize: UInt64(unsafe composition.pointee.objects.pageSize),  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
        architecture: architecture)
      let transaction: VirtFaultTransactionHandle
      var step: VirtFaultStep
      switch director.begin(request, lookup: lookup) {
      case .terminal(let terminal):
        return pageFaultDisposition(terminal, origin: fault.origin)
      case .transaction(let handle, let first):
        transaction = handle
        step = first
      }

      // The snapshot's epoch is stable across this synchronous serialized
      // operation. Backing mutation does not edit the mapping epoch; only
      // unmap/protect do, and neither can enter while the memory lock is held.
      let mappingEpoch: UInt64
      let tagged: Bool
      if case .mapping(let snapshot) = lookup {
        mappingEpoch = snapshot.mappingEpoch
        tagged = snapshot.backing.tagged
      } else {
        mappingEpoch = 0
        tagged = false
      }

      while true {
        switch step {
        case .revokeTranslations(_, let scope):
          var drained = true
          while true {
            guard let report = director.executeTranslationRevocationBatch(transaction, invalidate: { entry in
              switch entry.consumer.kind {
              case .cpu:
                guard let slot = slot(ofAddressSpace: entry.consumer.addressSpace) else { return false }
                let size = UInt64(unsafe composition.pointee.objects.pageSize)  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
                if scope != .executeConsumers,
                  !translations.consumeDirtyEvidence(
                    slot: slot, base: entry.virtualAddress, size: size,
                    objects: unsafe composition.pointee.objects, addressSpace: spaces[slot])  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
                {
                  syncTranslationTableMemory(slot: slot, translations: translations)
                  return false
                }
                let done: Bool
                switch scope {
                case .allConsumers:
                  done = translations.remove(
                    slot: slot, base: entry.virtualAddress, size: size)
                case .writableConsumers:
                  done = translations.revokeWrite(
                    slot: slot, base: entry.virtualAddress, size: size)
                case .executeConsumers:
                  done = translations.revokeExecute(
                    slot: slot, base: entry.virtualAddress, size: size)
                case .writableOrExecuteConsumers:
                  done = translations.revokeWriteOrExecute(
                    slot: slot, base: entry.virtualAddress, size: size)
                case .none:
                  // The director never emits a revocation step for `.none`;
                  // treating it as removal would destroy authority the plan
                  // never asked to revoke.
                  done = false
                }
                syncTranslationTableMemory(slot: slot, translations: translations)
                return done
              case .devicePageRequest, .deviceTranslatedAccess:
                return invalidateDevice(
                  entry.consumer.device, entry.consumer.pasid,
                  entry.virtualAddress, UInt64(unsafe composition.pointee.objects.pageSize))  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
              }
            })
            else {
              drained = false
              break
            }
            if report.failed != 0 {
              drained = false
              break
            }
            if report.exhaustedTargets { break }
            // A bounded scan can end without targets before the chain end.
            // The director's cursor makes the next quantum forward progress;
            // a report with neither targets nor remaining work is the only
            // termination state besides exhaustion.
            if report.targetCount == 0 && !translationRevocationBatchWorkRemains(report) { break }
          }
          step = director.finishRevocation(transaction, complete: drained)

        case .restoreBacking(let operation, let identity):
          guard let object = reacquireObject(forBacking: identity) else {
            return fault.origin == .user ? .exception(failure) : .copyFault(failure)
          }
          // Allocate the replacement frame inside the transparent extent
          // before promotion is even considered. Without this placement the
          // first backing mutation can populate a fragment outside the
          // aligned extent and make the exact promotion proof impossible
          // until reclaim or copy work happens to rebuild contiguity.
          let placement: LargePagePlacement?
          if let info = spaces[faultSlot].lookup(
            fault.address, write: fault.access == .write, execute: fault.access == .execute)
          {
            placement = spaces[faultSlot].largePagePlacement(info: info, address: fault.address)
          } else {
            placement = nil
          }
          // The backing operation is supplied by the virt subsystem and its
          // signature is fixed independently of memory placement. Explicit
          // first-touch evidence is scoped around whichever restoration
          // mechanism it selects. With no explicit evidence, leave any
          // enclosing serialized Memory-call hint intact: a user copy fault
          // inside such a call is still first touch by that call's thread.
          let advance: VirtBackingAdvance?
          if let attemptNode {
            let previousAllocationNode = unsafe composition.pointee.objects.exchangeAllocationNode(  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state under memory serialization.
              attemptNode)
            if operation == .decompress || operation == .swapIn {
              advance = unsafe performVirtBackingRestoration(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
                director: director, transaction: transaction,
                composition: composition.pointee, object: object, page: identity.page,
                expectedIdentity: identity, operation: operation,
                mappingEpoch: mappingEpoch, placement: placement)
            } else {
              advance = unsafe performVirtBackingOperation(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
                director: director, transaction: transaction,
                composition: composition.pointee, object: object, page: identity.page,
                expectedIdentity: identity, operation: operation,
                writable: fault.access == .write,
                tagged: tagged,
                mappingEpoch: mappingEpoch, placement: placement,
                fileReadAhead: fileReadAhead)
            }
            unsafe composition.pointee.objects.exchangeAllocationNode(previousAllocationNode)  // Invariant: same pinned composition state and serialization as the exchange above.
          } else if operation == .decompress || operation == .swapIn {
            advance = unsafe performVirtBackingRestoration(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              mappingEpoch: mappingEpoch, placement: placement)
          } else {
            advance = unsafe performVirtBackingOperation(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              writable: fault.access == .write,
              tagged: tagged,
              mappingEpoch: mappingEpoch, placement: placement,
              fileReadAhead: fileReadAhead)
          }
          guard let advance else {
            return fault.origin == .user ? .exception(failure) : .copyFault(failure)
          }
          if operation == .pagerWriteUpgrade,
            case .publish(let finalBacking, _) = advance.step
          {
            refreshUpgradedFileLeaseAuthority(
              object: object, page: identity.page, backing: finalBacking, director: director)
          }
          // A completed storage handoff is release evidence owned by this
          // integration. File leases are returned to the pager only now;
          // anonymous frames need no release operation because the memory
          // object resolution has already retargeted or freed their slots.
          // A private-file copy is the one exception: the object layer's
          // privatize operation copies the lease and releases that exact
          // lease reference as part of replacement. The handoff's record of
          // it is epoch evidence only here; unpinning it again would drop one
          // pager reference twice.
          if let lease = advance.handoff?.lease, operation != .copyPrivateFile,
            let unpin = unsafe composition.pointee.backingProviders?.unpinFilePage  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
          {
            unpin(lease.token, lease.dirty)
          }
          step = advance.step

        case .publish(let backing, let publication):
          guard let finished = settleDirectedPublication(
            transaction: transaction, backing: backing, publication: publication,
            pageBase: request.pageBase, consumer: request.consumer,
            translations: translations, director: director)
          else {
            return fault.origin == .user ? .exception(failure) : .copyFault(failure)
          }
          step = finished
          syncTranslationTableMemory(slot: faultSlot, translations: translations)

        case .terminal(let terminal):
          return pageFaultDisposition(terminal, origin: fault.origin)
        case .completed:
          return .resume
        }
      }
    }
    return disposition
      ?? (fault.origin == .user ? .exception(failure) : .copyFault(failure))
  }
}

private func deviceFaultAccess(_ request: DevicePageRequest) -> VirtFaultAccess? {
  if request.write { return request.execute ? nil : .write }
  return request.execute ? .execute : .read
}

private func deviceTerminalResolution(_ terminal: VirtFaultTerminal) -> ObjectFaultResolution {
  .exception
}

extension KernelMemorySpace {
  /// Service one PRI or ATS request through the section 13.5 director and
  /// the exact joint publication operation supplied by the device/IOMMU
  /// owner. The request is authenticated against the live binding epoch
  /// before any mapping or backing state is examined; a stale epoch is an
  /// exception, never a service using a rebound PASID.
  ///
  /// `publishDevice` is not a notification hook. It is the device owner's
  /// atomic publication operation: it may prepare its response, invoke the
  /// supplied shared-table publication closure exactly once, complete the
  /// PRI/ATS response or ATS grant, and only then return proof naming the
  /// same consumer, page and permission. Returning nil before the shared
  /// table closure runs publishes nothing. Once the table closure has run,
  /// the operation is contractually committed; malformed or absent proof is
  /// an integration failure and the director fails closed rather than
  /// inventing a translation.
  ///
  /// The director separately reverse-indexes the device relation and the
  /// CPU companion relation created because the process page table itself
  /// was written. Device unbinding can therefore drop the PASID/ATC lifetime
  /// without pretending the processor's own translation lifetime ended too.
  @_semantics("tarwin.context.sleepable")
  public func directedDeviceFault<Translations: KernelAddressTranslations>(
    _ request: DevicePageRequest, translations: Translations,
    director: borrowing VirtFaultDirector,
    publishDevice: @escaping (DirectedDevicePublication, () -> Bool)
      -> DirectedDevicePublicationProof?,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> DeviceFaultServiceAttempt? {
    serialized {
      guard let access = deviceFaultAccess(request),
        let faultSlot = slot(ofAddressSpace: request.process),
        unsafe composition.pointee.backingProviders != nil  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
      else { return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false) }
      let bindingTable = unsafe SharedVirtualAddressingTable(  // Invariant: the device binding storage and index are composition-pinned for the composition lifetime, so the continued veneer reads live state.
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      guard request.pageTableEpoch != 0,
        bindingTable.pageTableEpoch(
          device: request.device, pasid: request.pasid, process: request.process)
          == request.pageTableEpoch
      else { return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false) }

      let consumer: VirtConsumer = request.kind == .pageRequestInterface
        ? .devicePageRequest(
          device: request.device, pasid: request.pasid, addressSpace: request.process)
        : .deviceTranslatedAccess(
          device: request.device, pasid: request.pasid, addressSpace: request.process)
      let lookup = unsafe virtMemoryFaultLookup(  // Invariant: the lookup only reads live object and address-space state under the serialization this serialized block provides.
        at: request.address, in: spaces[faultSlot], objects: composition.pointee.objects)
      let virtRequest = VirtFaultRequest(
        consumer: consumer, address: request.address, access: access,
        origin: .device, cause: .translation, userBits: userBits,
        pageSize: UInt64(unsafe composition.pointee.objects.pageSize),  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
        architecture: architecture,
        deviceBinding: VirtDeviceBindingSnapshot(
          consumer: consumer, pageTableEpoch: request.pageTableEpoch))
      let transaction: VirtFaultTransactionHandle
      var step: VirtFaultStep
      switch director.begin(virtRequest, lookup: lookup) {
      case .terminal(let terminal):
        return DeviceFaultServiceAttempt(
          resolution: deviceTerminalResolution(terminal),
          waitForMemory: terminal == .waitForMemory)
      case .transaction(let handle, let first):
        transaction = handle
        step = first
      }

      let mappingEpoch: UInt64
      let tagged: Bool
      if case .mapping(let snapshot) = lookup {
        mappingEpoch = snapshot.mappingEpoch
        tagged = snapshot.backing.tagged
      } else {
        mappingEpoch = 0
        tagged = false
      }
      var finalPermission: VirtPublicationPermission? = nil

      while true {
        switch step {
        case .revokeTranslations(_, let scope):
          var drained = true
          while true {
            guard let report = director.executeTranslationRevocationBatch(transaction, invalidate: { entry in
              switch entry.consumer.kind {
              case .cpu:
                guard let slot = slot(ofAddressSpace: entry.consumer.addressSpace) else { return false }
                let size = UInt64(unsafe composition.pointee.objects.pageSize)  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
                if scope != .executeConsumers,
                  !translations.consumeDirtyEvidence(
                    slot: slot, base: entry.virtualAddress, size: size,
                    objects: unsafe composition.pointee.objects, addressSpace: spaces[slot])  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
                {
                  syncTranslationTableMemory(slot: slot, translations: translations)
                  return false
                }
                let done: Bool
                switch scope {
                case .allConsumers:
                  done = translations.remove(slot: slot, base: entry.virtualAddress, size: size)
                case .writableConsumers:
                  done = translations.revokeWrite(slot: slot, base: entry.virtualAddress, size: size)
                case .executeConsumers:
                  done = translations.revokeExecute(slot: slot, base: entry.virtualAddress, size: size)
                case .writableOrExecuteConsumers:
                  done = translations.revokeWriteOrExecute(slot: slot, base: entry.virtualAddress, size: size)
                case .none:
                  done = false
                }
                syncTranslationTableMemory(slot: slot, translations: translations)
                return done
              case .devicePageRequest, .deviceTranslatedAccess:
                return invalidateDevice(
                  entry.consumer.device, entry.consumer.pasid,
                  entry.virtualAddress, UInt64(unsafe composition.pointee.objects.pageSize))  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
              }
            })
            else {
              drained = false
              break
            }
            if report.failed != 0 {
              drained = false
              break
            }
            if report.exhaustedTargets { break }
            if report.targetCount == 0 && !translationRevocationBatchWorkRemains(report) { break }
          }
          step = director.finishRevocation(transaction, complete: drained)

        case .restoreBacking(let operation, let identity):
          guard let object = reacquireObject(forBacking: identity) else {
            return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false)
          }
          let placement: LargePagePlacement?
          if let info = spaces[faultSlot].lookup(
            request.address, write: request.write, execute: request.execute)
          {
            placement = spaces[faultSlot].largePagePlacement(info: info, address: request.address)
          } else {
            placement = nil
          }
          let advance: VirtBackingAdvance?
          if operation == .decompress || operation == .swapIn {
            advance = unsafe performVirtBackingRestoration(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              mappingEpoch: mappingEpoch, placement: placement)
          } else {
            advance = unsafe performVirtBackingOperation(  // Invariant: the transaction is the live one this serialized scope owns, and every raw pointer passed names composition state alive for it.
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              writable: request.write,
              tagged: tagged,
              mappingEpoch: mappingEpoch, placement: placement,
              fileReadAhead: fileReadAhead)
          }
          guard let advance else {
            return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false)
          }
          if operation == .pagerWriteUpgrade,
            case .publish(let finalBacking, _) = advance.step
          {
            refreshUpgradedFileLeaseAuthority(
              object: object, page: identity.page, backing: finalBacking, director: director)
          }
          // As on the CPU edge, a private-file copy's lease release is the
          // object layer's privatize operation itself; the completed handoff
          // must not release that same pager reference a second time.
          if let lease = advance.handoff?.lease, operation != .copyPrivateFile,
            let unpin = unsafe composition.pointee.backingProviders?.unpinFilePage  // Invariant: composition is the pinned kernel memory composition, alive for the whole director lifetime, and the access is of its own live state.
          {
            unpin(lease.token, lease.dirty)
          }
          step = advance.step

        case .publish(let backing, let publication):
          guard let finished = settleDirectedPublication(
            transaction: transaction, backing: backing, publication: publication,
            pageBase: virtRequest.pageBase, consumer: virtRequest.consumer,
            translations: translations, director: director,
            publishDevice: publishDevice)
          else {
            return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false)
          }
          finalPermission = publication.permission
          step = finished
          syncTranslationTableMemory(slot: faultSlot, translations: translations)

        case .terminal(let terminal):
          return DeviceFaultServiceAttempt(
            resolution: deviceTerminalResolution(terminal),
            waitForMemory: terminal == .waitForMemory)
        case .completed:
          let resolution: ObjectFaultResolution
          switch finalPermission {
          case .writable: resolution = .mapWritable
          case .executable: resolution = .mapExecutable
          case .readOnly, nil: resolution = .mapReadOnly
          }
          return DeviceFaultServiceAttempt(resolution: resolution, waitForMemory: false)
        }
      }
    }
  }
}

