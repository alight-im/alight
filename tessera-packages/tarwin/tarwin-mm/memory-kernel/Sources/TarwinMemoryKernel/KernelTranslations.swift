import KCore
import TarwinMM

/// The published translations of a kernel's user address spaces, as the
/// memory space needs them (Tarwin sections 13.2, 13.5 and 13.6; decision
/// MM-222). `slot` is the index of a live address space
/// (`KernelMemorySpace.slot(ofAddressSpace:)`). Every requirement is called
/// inside `KernelMemorySpace.serialized`; a conformer is a value of pointers
/// to pinned storage.
public protocol KernelAddressTranslations {
  /// Remove every translation of `[base, base + size)` of the address
  /// space and return when no processor holds one. False: the tables
  /// refused and nothing may be assumed removed.
  @_semantics("tarwin.context.any")
  func remove(slot: Int, base: UInt64, size: UInt64) -> Bool
  /// Take the write permission off every translation of the range.
  @_semantics("tarwin.context.any")
  func revokeWrite(slot: Int, base: UInt64, size: UInt64) -> Bool
  /// Take the execute permission off every translation of the range.
  @_semantics("tarwin.context.any")
  func revokeExecute(slot: Int, base: UInt64, size: UInt64) -> Bool
  /// Take write and execute permissions off the translations of the range.
  @_semantics("tarwin.context.any")
  func revokeWriteOrExecute(slot: Int, base: UInt64, size: UInt64) -> Bool
  /// Carry out what the fault entry decided for a fault of the address
  /// space.
  @_semantics("tarwin.context.any")
  func settle(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultDisposition
  /// `settle` with exact evidence of whether the requested publication is
  /// present afterward. Coordination wrappers use this rather than treating
  /// every `.resume` as a published translation: a stale outcome may correctly
  /// resume only to fault again, and committing it would make the reverse
  /// translation index describe a translation the tables do not hold.
  @_semantics("tarwin.context.any")
  func settleReporting(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultSettlement
  /// Consume hardware write evidence in `[base, base + size)` before write
  /// authority or whole translations are withdrawn. True means either no
  /// evidence existed or the object space now owns every dirty fact that the
  /// edit could otherwise erase. Implementations without dirty evidence
  /// trivially succeed.
  @_semantics("tarwin.context.any")
  func consumeDirtyEvidence(
    slot: Int, base: UInt64, size: UInt64, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> Bool
  /// Consume an architecture access/dirty accounting fault against the
  /// address space's already-present leaf. `.done` means the exact transition
  /// is live and the instruction may resume; `.unchanged` means the ordinary
  /// fault resolver must classify the access.
  @_semantics("tarwin.context.any")
  func consumeAccessDirtyFault(
    slot: Int, fault: PageFault, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult
  /// Collect the access evidence hardware left in the address space's
  /// tables into the object space, clearing it for the next aging epoch.
  /// `.unchanged` is correct where the address space has no processor-walked
  /// tables. `.refused` means the tables cannot be trusted.
  @_semantics("tarwin.context.any")
  func collectAccessed(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult
  /// Collect access and write evidence in one scan, re-arming dirty-tracked
  /// leaves only after the object space owns the write fact. Implementations
  /// without dirty evidence may use the access-only scan exactly.
  @_semantics("tarwin.context.any")
  func collectEvidence(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult
  /// Bytes of page-table storage currently charged to the address space
  /// (Tarwin section 13.13): zero while the slot has no tables, and zero
  /// after `addressSpaceEnded` because the process no longer has page tables
  /// even though their storage may wait for `detach`.
  @_semantics("tarwin.context.any")
  func tableBytes(slot: Int) -> UInt64
  /// The address space has no mapping left and none of its threads will
  /// run again: invalidate its whole context and release its tables.
  @_semantics("tarwin.context.any")
  func addressSpaceEnded(slot: Int)
}

extension KernelAddressTranslations {
  /// Translation owners without dirty-tracked encodings cannot lose write
  /// evidence in a permission or removal edit.
  @_semantics("tarwin.context.any")
  public func consumeDirtyEvidence(
    slot: Int, base: UInt64, size: UInt64, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> Bool {
    true
  }

  /// Translation owners without access/dirty software accounting have no
  /// pre-resolver transition to consume.
  @_semantics("tarwin.context.any")
  public func consumeAccessDirtyFault(
    slot: Int, fault: PageFault, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    .unchanged
  }

  /// The default evidence scan is exactly the access-aging scan: without a
  /// dirty-tracked encoding there is no additional evidence to consume.
  @_semantics("tarwin.context.any")
  public func collectEvidence(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    collectAccessed(slot: slot, objects: objects, addressSpace: addressSpace)
  }

  /// A composition written before scoped execute revocation keeps exact
  /// safety by removing the range instead. It pays one unnecessary fault for
  /// read access it could have preserved, never a stale authority.
  @_semantics("tarwin.context.any")
  public func revokeExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    remove(slot: slot, base: base, size: size)
  }

  @_semantics("tarwin.context.any")
  public func revokeWriteOrExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    remove(slot: slot, base: base, size: size)
  }
}

/// The translations of a kernel that publishes none: its memory is reached
/// through `Memory.read` and `Memory.write` only, as on the hosted machine,
/// where no processor walks a table. Nothing is ever cached, so every
/// revocation is complete at once; a fault that asks for a page to be
/// published cannot be satisfied and ends the address space.
public struct NoAddressTranslations: KernelAddressTranslations {
  @_semantics("tarwin.context.any")
  public init() {}
  @_semantics("tarwin.context.any")
  public func remove(slot: Int, base: UInt64, size: UInt64) -> Bool { true }
  @_semantics("tarwin.context.any")
  public func revokeWrite(slot: Int, base: UInt64, size: UInt64) -> Bool { true }
  @_semantics("tarwin.context.any")
  public func revokeExecute(slot: Int, base: UInt64, size: UInt64) -> Bool { true }
  @_semantics("tarwin.context.any")
  public func revokeWriteOrExecute(slot: Int, base: UInt64, size: UInt64) -> Bool { true }
  @_semantics("tarwin.context.any")
  public func settle(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultDisposition {
    settleReporting(slot: slot, outcome, objects: objects).disposition
  }
  @_semantics("tarwin.context.any")
  public func settleReporting(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultSettlement {
    switch outcome {
    case .exception(let exception):
      return PageFaultSettlement(disposition: .exception(exception), publicationPresent: false)
    case .copyFault(let exception):
      return PageFaultSettlement(disposition: .copyFault(exception), publicationPresent: false)
    case .waitForMemory:
      return PageFaultSettlement(disposition: .waitForMemory, publicationPresent: false)
    case .kernelPanic(let panic):
      return PageFaultSettlement(disposition: .kernelPanic(panic), publicationPresent: false)
    case .publish:
      return PageFaultSettlement(disposition: .tablesRefused, publicationPresent: false)
    }
  }
  @_semantics("tarwin.context.any")
  public func collectAccessed(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    .unchanged
  }
  @_semantics("tarwin.context.any")
  public func tableBytes(slot: Int) -> UInt64 { 0 }
  @_semantics("tarwin.context.any")
  public func addressSpaceEnded(slot: Int) {}
}

/// One address space's place in a `KernelTranslationSpace`.
public struct AddressTranslationRecord {
  static var none: UInt8 { 0 }
  /// Tables and table memory are in the slot.
  static var attached: UInt8 { 1 }
  /// The tables are gone; the table memory waits for `detach`.
  static var ended: UInt8 { 2 }
  var state: UInt8 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The translation tables of every user address space of a kernel: for each
/// address-space slot of the memory space a `UserTranslations` and the table
/// memory it edits, which carries that address space's invalidation (its
/// ASID, PCID or hart set). The composing kernel attaches both when it makes
/// a process and takes the table memory back when the address space has been
/// taken down.
///
/// Every method is called inside `KernelMemorySpace.serialized`, which makes
/// the accesses exclusive. Storage is the caller's, pinned for the life of
/// the kernel. Nothing here allocates.
@safe
public struct KernelTranslationSpace<
  Format: TranslationFormat, Tables: TranslationTableMemory & ~Copyable
>: @unchecked Sendable {
  public let format: Format
  /// Physical address of position 0 of the object space's frame memory.
  public let frameBase: UInt64
  private let records: MemorySlab<AddressTranslationRecord>
  private let translations: MemorySlab<UserTranslations<Format>>
  private let tables: MemorySlab<Tables>

  /// One element of each buffer for each address-space slot of the memory
  /// space; `translations` and `tables` are uninitialized.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    format: Format, frameBase: UInt64,
    records: UnsafeMutableBufferPointer<AddressTranslationRecord>,
    translations: UnsafeMutableBufferPointer<UserTranslations<Format>>,
    tables: UnsafeMutableBufferPointer<Tables>
  ) {
    guard let records = unsafe MemorySlab(records),
      let translations = unsafe MemorySlab(translations), let tables = unsafe MemorySlab(tables),
      records.count == translations.count, records.count == tables.count
    else { return nil }
    self.format = format
    self.frameBase = frameBase
    self.records = records
    self.translations = translations
    self.tables = tables
    for slot in 0..<records.count { records.initialize(slot, to: AddressTranslationRecord()) }
  }

  private func attached(_ slot: Int) -> Bool {
    slot >= 0 && slot < records.count && records[slot].state == AddressTranslationRecord.attached
  }

  /// Give the address space in `slot` its tables, over `tables`; the root
  /// the processor's root register is given, or nil when the slot already
  /// has tables or no root table could be had. After a nil for want of a
  /// root, `detach` returns the table memory. `largePages` is one record
  /// for each large translation the address space may hold at once.
  // Invariant: `largePages` is the caller's promise, handed on to the
  // tables; the slot is uninitialized while its record says `none`.
  @_semantics("tarwin.context.any")
  public func attach(
    slot: Int, tables memory: consuming Tables,
    largePages: UnsafeMutableBufferPointer<LargePageTranslationSlot>, memoryTagging: Bool
  ) -> UInt64? {
    guard slot >= 0, slot < records.count, records[slot].state == AddressTranslationRecord.none
    else { return nil }
    tables.initialize(slot, to: memory)
    guard
      let made = unsafe UserTranslations(
        format: format, largePages: largePages, frameBase: frameBase,
        memoryTagging: memoryTagging, memory: &tables[slot])
    else {
      records[slot].state = AddressTranslationRecord.ended
      return nil
    }
    let root = made.root
    translations.initialize(slot, to: made)
    records[slot].state = AddressTranslationRecord.attached
    return root
  }

  /// Give the root of the address space the kernel's half before the root
  /// is installed (`UserPageTable.adoptKernelHalf`).
  @_semantics("tarwin.context.any")
  public func adoptKernelHalf(slot: Int, entry: (Int) -> UInt64) -> Bool {
    guard attached(slot) else { return false }
    return translations[slot].adoptKernelHalf(memory: &tables[slot], entry: entry)
  }

  /// The root table of the address space, while it has tables.
  @_semantics("tarwin.context.any")
  public func root(slot: Int) -> UInt64? { attached(slot) ? translations[slot].root : nil }

  /// Kernel memory the address space's tables take, charged to its process
  /// (section 13.13).
  @_semantics("tarwin.context.any")
  public func tableBytes(slot: Int) -> UInt64 { attached(slot) ? translations[slot].tableBytes : 0 }

  /// Collect and clear hardware access evidence of the address space's
  /// tables, touching the object-space frames it names. `.unchanged` when
  /// the slot has no tables or no leaf carried evidence.
  @_semantics("tarwin.context.any")
  public func collectAccessed(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    guard attached(slot) else { return .unchanged }
    return translations[slot].collectAccessedFrames(
      objects: objects, addressSpace: addressSpace, memory: &tables[slot])
  }

  /// Consume dirty evidence before a revocation erases it.
  @_semantics("tarwin.context.any")
  public func consumeDirtyEvidence(
    slot: Int, base: UInt64, size: UInt64, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> Bool {
    guard attached(slot), translations[slot].table.format.dirtyTracking else { return true }
    let result = translations[slot].consumeDirtyWrites(
      base: base, size: size, objects: objects, addressSpace: addressSpace,
      memory: &tables[slot])
    return result == .done || result == .unchanged
  }

  /// Consume an architecture access/dirty accounting fault against the
  /// already-present leaf of the address space.
  @_semantics("tarwin.context.any")
  public func consumeAccessDirtyFault(
    slot: Int, fault: PageFault, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    guard attached(slot) else { return .unchanged }
    return translations[slot].consumeAccessDirtyFault(
      fault, objects: objects, addressSpace: addressSpace, memory: &tables[slot])
  }

  /// Collect hardware access and dirty evidence of the address space's
  /// tables into object ownership. Dirty evidence is re-armed only after the
  /// object space accepts it.
  @_semantics("tarwin.context.any")
  public func collectEvidence(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    guard attached(slot) else { return .unchanged }
    return translations[slot].collectEvidenceFrames(
      objects: objects, addressSpace: addressSpace, memory: &tables[slot])
  }

  /// What the tables of the address space translate `address` to.
  @_semantics("tarwin.context.any")
  public func lookup(slot: Int, _ address: UInt64) -> TranslationLookup? {
    guard attached(slot) else { return nil }
    return translations[slot].lookup(address, memory: &tables[slot])
  }

  /// Borrow the table memory of the address space: its counters, and what
  /// its invalidator recorded.
  @_semantics("tarwin.context.any")
  public func withTables<R>(slot: Int, _ body: (borrowing Tables) -> R) -> R? {
    guard slot >= 0, slot < records.count, records[slot].state != AddressTranslationRecord.none
    else { return nil }
    return body(tables[slot])
  }

  /// Take back the table memory of an address space whose tables are gone.
  @_semantics("tarwin.context.any")
  public func detach(slot: Int) -> Tables? {
    guard slot >= 0, slot < records.count, records[slot].state == AddressTranslationRecord.ended
    else { return nil }
    records[slot].state = AddressTranslationRecord.none
    return tables.take(slot)
  }
}

extension KernelTranslationSpace: KernelAddressTranslations where Tables: ~Copyable {
  // An address space without tables has published nothing.
  @_semantics("tarwin.context.any")
  public func remove(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard attached(slot) else { return true }
    let result = translations[slot].remove(base: base, size: size, memory: &tables[slot])
    return result == .done || result == .unchanged
  }

  @_semantics("tarwin.context.any")
  public func revokeWrite(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard attached(slot) else { return true }
    let result = translations[slot].revokeWrite(base: base, size: size, memory: &tables[slot])
    return result == .done || result == .unchanged
  }

  @_semantics("tarwin.context.any")
  public func revokeExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard attached(slot) else { return true }
    let result = translations[slot].revokeExecute(base: base, size: size, memory: &tables[slot])
    return result == .done || result == .unchanged
  }

  @_semantics("tarwin.context.any")
  public func revokeWriteOrExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard attached(slot) else { return true }
    let result = translations[slot].revokeWriteOrExecute(base: base, size: size, memory: &tables[slot])
    return result == .done || result == .unchanged
  }

  @_semantics("tarwin.context.any")
  public func settle(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultDisposition {
    settleReporting(slot: slot, outcome, objects: objects).disposition
  }

  @_semantics("tarwin.context.any")
  public func settleReporting(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultSettlement {
    guard attached(slot) else {
      return NoAddressTranslations().settleReporting(slot: slot, outcome, objects: objects)
    }
    return translations[slot].settleReporting(outcome, objects: objects, memory: &tables[slot])
  }

  @_semantics("tarwin.context.any")
  public func addressSpaceEnded(slot: Int) {
    guard attached(slot) else { return }
    records[slot].state = AddressTranslationRecord.ended
    tables[slot].invalidate(base: 0, size: UInt64(1) << UInt64(format.userBits), tables: true)
    // A table the writer would not unlink stays allocated: it is lost to
    // the frame source, never handed out while an entry may still name it.
    _ = translations.take(slot).destroy(memory: &tables[slot])
  }
}
