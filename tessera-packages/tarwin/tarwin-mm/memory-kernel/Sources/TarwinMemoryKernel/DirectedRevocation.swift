import TarwinMM
import TarwinMMVirt

// Directed reverse-index maintenance for translations revoked outside a
// fault. Fault-time revocation drains through `VirtFaultDirector`'s bounded
// batches, but unmap, protect, decommit, object destruction, cache-policy
// mutation, pinning and snapshotting remove or narrow translations through
// the memory call surface instead. Those edits are exactly as much backing
// ownership evidence as a fault-time revocation: unless the same serialized
// operation drops or narrows the director's consumer relation, fixed ledger
// storage keeps counting a translation that no longer exists and a later
// storage handoff can never become ready.
//
// Device relations are dropped rather than permission-narrowed. The SVA
// invalidation edge names a range, not one authority, so even a scoped CPU
// protection edit removes the device consumer's whole cached translation.
// A device fault must re-enter and republish under the new authority rather
// than keeping read access the processor kept.

extension KernelMemorySpace {
  /// Record that `[base, base + size)` of the address space in `slot` was
  /// revoked with `revocation`, after the CPU table edit and every bound
  /// device's invalidation completed. The caller remains inside the memory
  /// owner's serialization, so the reverse-index update is the same atomic
  /// memory-ownership operation as the translation edit and the metadata
  /// mutation that follows it.
  ///
  /// `.all` drops the CPU consumer's relations because the translation is
  /// gone. Scoped CPU revocation narrows the published authority counts but
  /// keeps the relation indexed: the read translation still occupies backing
  /// storage. Every active device binding of the process drops both PRI and
  /// ATS relations in the range because device invalidation is whole-range
  /// even when the processor edit was scoped.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; `director` is pinned as MemoryCallMachine
  // promises.
  @_semantics("tarwin.context.any")
  func noteRangeTranslationsRevoked(
    slot: Int, base: UInt64, size: UInt64, revocation: TranslationRevocation,
    director: borrowing VirtFaultDirector
  ) {
    guard size != 0, base <= UInt64.max - size,
      let process = addressSpaceName(slot: slot)
    else { return }
    let cpu = VirtConsumer.cpu(addressSpace: process)
    switch revocation {
    case .all:
      _ = director.dropRange(
        consumer: cpu, virtualBase: base, virtualSize: size, scope: .allConsumers)
    case .write:
      _ = director.revokeRangePermissions(
        consumer: cpu, virtualBase: base, virtualSize: size, scope: .writableConsumers)
    case .execute:
      _ = director.revokeRangePermissions(
        consumer: cpu, virtualBase: base, virtualSize: size, scope: .executeConsumers)
    case .writeOrExecute:
      _ = director.revokeRangePermissions(
        consumer: cpu, virtualBase: base, virtualSize: size,
        scope: .writableOrExecuteConsumers)
    }

    let deviceBindingCount = unsafe deviceBindingStorage.count
    guard deviceBindingCount != 0 else { return }
    let table = unsafe SharedVirtualAddressingTable(
      continuing: deviceBindingStorage, index: deviceBindingIndex)
    _ = table.forEachActiveBinding(process: process) { device, pasid in
      _ = director.dropRange(
        consumer: .devicePageRequest(device: device, pasid: pasid, addressSpace: process),
        virtualBase: base, virtualSize: size, scope: .allConsumers)
      _ = director.dropRange(
        consumer: .deviceTranslatedAccess(device: device, pasid: pasid, addressSpace: process),
        virtualBase: base, virtualSize: size, scope: .allConsumers)
    }
  }
}
