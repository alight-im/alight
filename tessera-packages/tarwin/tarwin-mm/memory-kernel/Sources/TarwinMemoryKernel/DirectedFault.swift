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
  /// Device PRI/ATS publication is deliberately not approximated here. This
  /// entry services the CPU consumer named by `map`; device faults still use
  /// `serviceDeviceFault` until the IOMMU owns a publication operation that
  /// can prove the device translation it wrote.
  @_semantics("tarwin.context.sleepable")
  public func directedPageFault<Translations: KernelAddressTranslations>(
    _ fault: PageFault, in map: UInt64, translations: Translations,
    director: borrowing VirtFaultDirector,
    fileReadAhead: FileReadAheadContext? = nil,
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
      guard unsafe composition.pointee.backingProviders != nil else {
        return fault.origin == .user ? .exception(failure) : .copyFault(failure)
      }
      let lookup = unsafe virtMemoryFaultLookup(
        at: fault.address, in: spaces[faultSlot], objects: composition.pointee.objects)
      let request = VirtFaultRequest(
        consumer: .cpu(addressSpace: map), address: fault.address,
        access: virtAccess(fault.access), origin: virtOrigin(fault.origin),
        cause: virtCause(fault.cause), userBits: userBits,
        pageSize: UInt64(unsafe composition.pointee.objects.pageSize),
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
        case .revokeTranslations(_, _):
          var drained = true
          while true {
            guard let report = director.executeTranslationRevocationBatch(transaction, invalidate: { entry in
              switch entry.consumer.kind {
              case .cpu:
                guard let slot = slot(ofAddressSpace: entry.consumer.addressSpace) else { return false }
                let size = UInt64(unsafe composition.pointee.objects.pageSize)
                let done: Bool
                if entry.writePublished, entry.executePublished {
                  done = translations.revokeWriteOrExecute(
                    slot: slot, base: entry.virtualAddress, size: size)
                } else if entry.writePublished {
                  done = translations.revokeWrite(
                    slot: slot, base: entry.virtualAddress, size: size)
                } else if entry.executePublished {
                  done = translations.revokeExecute(
                    slot: slot, base: entry.virtualAddress, size: size)
                } else {
                  done = translations.remove(
                    slot: slot, base: entry.virtualAddress, size: size)
                }
                syncTranslationTableMemory(slot: slot, translations: translations)
                return done
              case .devicePageRequest, .deviceTranslatedAccess:
                return invalidateDevice(
                  entry.consumer.device, entry.consumer.pasid,
                  entry.virtualAddress, UInt64(unsafe composition.pointee.objects.pageSize))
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
          let advance: VirtBackingAdvance?
          if operation == .decompress || operation == .swapIn {
            advance = unsafe performVirtBackingRestoration(
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              mappingEpoch: mappingEpoch)
          } else {
            advance = unsafe performVirtBackingOperation(
              director: director, transaction: transaction,
              composition: composition.pointee, object: object, page: identity.page,
              expectedIdentity: identity, operation: operation,
              writable: fault.access == .write,
              tagged: tagged,
              mappingEpoch: mappingEpoch,
              fileReadAhead: fileReadAhead)
          }
          guard let advance else {
            return fault.origin == .user ? .exception(failure) : .copyFault(failure)
          }
          // A completed storage handoff is release evidence owned by this
          // integration. File leases are returned to the pager only now;
          // anonymous frames need no release operation because the memory
          // object resolution has already retargeted or freed their slots.
          if let lease = advance.handoff?.lease,
            let unpin = unsafe composition.pointee.backingProviders?.unpinFilePage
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
