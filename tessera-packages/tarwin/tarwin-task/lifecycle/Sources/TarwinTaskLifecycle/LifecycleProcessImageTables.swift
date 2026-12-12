import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinLoader
import TarwinSync

/// Result of binding one process's pinned image-table object into lifecycle
/// ownership. `invalidStorage` means the table has no image-record capacity;
/// lifecycle never binds a table that cannot represent even the executable
/// whose admission created the process.
public enum LifecycleImageTableBindOutcome: Equatable, Sendable {
  case bound
  case invalidToken
  case alreadyBound
  case invalidStorage
}

/// Result of registering one loaded image through the exact live process
/// association. The table-level refusal cases are restated here rather than
/// wrapped in optionality so a composition cannot confuse a missing process
/// association with malformed or overlapping image evidence.
public enum LifecycleProcessImageRegistrationOutcome: Equatable, Sendable {
  case registered(ProcessImageHandle)
  case unavailable
  case full
  case overlaps
  case outsideImage
  case systemCallRange
  case imageMemoryOverlaps
}

/// Result of withdrawing one exact image registration through the process
/// association.
public enum LifecycleProcessImageWithdrawalOutcome: Equatable, Sendable {
  case withdrawn
  case unavailable
  case unknownRegistration
}

/// Trap-site lookup for one process program counter. `notTrapSite` is a
/// valid negative answer from a bound table; `unavailable` means no live
/// lifecycle generation currently owns image tables for the process and is
/// composition evidence rather than proof that the program counter is not a
/// trap site.
public enum LifecycleProcessImageTrapLookup: Equatable, Sendable {
  case unavailable
  case notTrapSite
  case trap(code: UInt16)
}

/// System-call-range lookup for one process. Absence of LibTessera's range
/// is distinct from absence of the live process association itself.
public enum LifecycleProcessImageSystemCallRangeLookup: Equatable, Sendable {
  case unavailable
  case none
  case range(Range<UInt64>)
}

/// Unwind-table lookup for one process program counter.
public enum LifecycleProcessImageUnwindLookup: Equatable, Sendable {
  case unavailable
  case outsideImages
  case found(ProcessImageUnwind)
}

/// GPU-entry-count lookup for one exact image registration.
public enum LifecycleProcessImageGPUEntryCountLookup: Equatable, Sendable {
  case unavailable
  case unknownRegistration
  case count(UInt32)
}

/// Admission of one architectural system-call instruction by the exact live
/// process's registered LibTessera code interval. `outsideRange` includes an
/// absent interval, an impossible instruction width, a start before the
/// interval and an instruction whose final byte would cross its end.
public enum LifecycleProcessSystemCallAdmission: Equatable, Sendable {
  case unavailable
  case outsideRange
  case admitted
}

/// Exact byte layout of the three pinned backing objects a process image
/// table needs when they are carved from one contiguous backing extent. The
/// table value starts at offset zero so its natural alignment is supplied by
/// the backing allocation itself; the exclusion and record array are aligned
/// upward in address order. All values are byte offsets in that extent.
public struct LifecycleImageTableBackingLayout: Equatable, Sendable {
  public let tableOffset: UInt64
  public let exclusionOffset: UInt64
  public let recordsOffset: UInt64
  public let bytes: UInt64

  private static func alignUp(_ value: UInt64, alignment: UInt64) -> UInt64? {
    let (added, overflow) = value.addingReportingOverflow(alignment - 1)
    guard !overflow else { return nil }
    return added & ~(alignment - 1)
  }

  public init?(imageCapacity: Int) {
    guard imageCapacity >= 0 else { return nil }
    let (recordBytes, recordOverflow) = UInt64(imageCapacity).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<ProcessImageRecord>.stride))
    let tableBytes = UInt64(MemoryLayout<ProcessImageTables>.stride)
    let lockAlignment = UInt64(MemoryLayout<KernelSpinLock>.alignment)
    let recordAlignment = UInt64(MemoryLayout<ProcessImageRecord>.alignment)
    guard !recordOverflow,
      let exclusionOffset = Self.alignUp(tableBytes, alignment: lockAlignment)
    else { return nil }
    let (recordsEndOfLock, lockOverflow) = exclusionOffset.addingReportingOverflow(
      UInt64(MemoryLayout<KernelSpinLock>.stride))
    guard !lockOverflow,
      let recordsOffset = Self.alignUp(recordsEndOfLock, alignment: recordAlignment)
    else { return nil }
    let (bytes, bytesOverflow) = recordsOffset.addingReportingOverflow(recordBytes)
    guard !bytesOverflow else { return nil }
    self.tableOffset = 0
    self.exclusionOffset = exclusionOffset
    self.recordsOffset = recordsOffset
    self.bytes = bytes
  }
}

extension TaskLifecycleRegistry {
  /// Exact fixed kernel memory occupied by the process-owned image-table
  /// backing whose association this registry stores. The value is the end of
  /// `LifecycleImageTableBackingLayout`: the aligned table value,
  /// per-process exclusion lock and `imageCapacity` registration records in
  /// one backing extent. It is part of the image backing a launch machine
  /// must include in the process-key backing footprint; lifecycle does not
  /// charge it a second time when the association is bound. Nil means the
  /// requested capacity cannot be represented without unsigned overflow.
  @_semantics("tarwin.context.any")
  public static func imageTableBackingMemory(imageCapacity: Int) -> UInt64? {
    LifecycleImageTableBackingLayout(imageCapacity: imageCapacity)?.bytes
  }

  /// Initialize the table value, per-process exclusion and registration
  /// records in one previously uninitialized backing extent using the exact
  /// layout above. The extent must be aligned at least to the strictest of
  /// those object alignments and must be disjoint from every other live
  /// allocation; after success it is pinned backing and must not be reused
  /// until process memory teardown has finished. The returned objects borrow
  /// the extent: no heap allocation is made and no destructor releases it.
  /// Nil means the capacity, size or alignment cannot represent the layout.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeImageTablesBacking(
    _ backing: UnsafeMutableRawBufferPointer,
    imageCapacity: Int
  ) -> (
    tables: UnsafeMutablePointer<ProcessImageTables>,
    exclusion: UnsafePointer<KernelSpinLock>,
    layout: LifecycleImageTableBackingLayout
  )? {
    guard let layout = LifecycleImageTableBackingLayout(imageCapacity: imageCapacity),
      UInt64(backing.count) >= layout.bytes,
      let base = backing.baseAddress
    else { return nil }
    let tableAlignment = MemoryLayout<ProcessImageTables>.alignment
    let lockAlignment = MemoryLayout<KernelSpinLock>.alignment
    let recordAlignment = MemoryLayout<ProcessImageRecord>.alignment
    let requiredAlignment = max(tableAlignment, max(lockAlignment, recordAlignment))
    guard UInt(bitPattern: base) % UInt(requiredAlignment) == 0 else { return nil }

    let recordPointer = unsafe base.advanced(by: Int(layout.recordsOffset))
      .assumingMemoryBound(to: ProcessImageRecord.self)
    unsafe recordPointer.initialize(repeating: ProcessImageRecord(), count: imageCapacity)
    let records = unsafe UnsafeMutableBufferPointer(start: recordPointer, count: imageCapacity)

    let exclusionPointer = unsafe base.advanced(by: Int(layout.exclusionOffset))
      .assumingMemoryBound(to: KernelSpinLock.self)
    unsafe exclusionPointer.initialize(to: KernelSpinLock())

    let tablePointer = unsafe base.advanced(by: Int(layout.tableOffset))
      .assumingMemoryBound(to: ProcessImageTables.self)
    unsafe tablePointer.initialize(to: ProcessImageTables(records: records))
    return unsafe (tablePointer, UnsafePointer(exclusionPointer), layout)
  }

  /// Bind the pinned image-table object and its per-process exclusion to one
  /// exact live lifecycle generation. The table may already contain the
  /// executable/LibTessera registrations made while the image was being
  /// prepared before admission; no user trap or dynamic image operation can
  /// have raced them because the process is not yet published. Once bound,
  /// every registration, withdrawal, trap lookup, unwind lookup and
  /// system-call-range lookup for this process uses the same exclusion.
  ///
  /// `tables`, its registration-record backing and `exclusion` must remain
  /// pinned until the process's memory teardown completes. `imageCapacity`
  /// is the backing owner's exact immutable capacity proof for the table's
  /// registration-record storage. Every operation entered through this
  /// registry holds the lifecycle generation gate while entering the table
  /// exclusion, so the death-claimant edge cannot end the association or start the
  /// backing-reuse path while that bounded operation is still using the
  /// table. The caller must not reenter lifecycle or sleep inside the table
  /// exclusion. One table object is owned by at most one process; this is
  /// part of the backing owner's pinned-storage proof.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func bindImageTables(
    _ tables: UnsafeMutablePointer<ProcessImageTables>,
    exclusion: UnsafePointer<KernelSpinLock>,
    imageCapacity: Int,
    to token: LifecycleProcessToken
  ) -> LifecycleImageTableBindOutcome {
    guard imageCapacity > 0,
      LifecycleImageTableBackingLayout(imageCapacity: imageCapacity) != nil
    else { return .invalidStorage }
    gate.lock()
    defer { gate.unlock() }
    guard isLive(token) else { return .invalidToken }
    guard unsafe records[token.slot].imageTables == 0 else { return .alreadyBound }
    unsafe records[token.slot].imageTables = UInt(bitPattern: tables)
    unsafe records[token.slot].imageTableExclusion = UInt(bitPattern: exclusion)
    return .bound
  }

  /// Resolve the live association while lifecycle's generation gate is held.
  /// The returned exclusion is entered before that gate is released, giving
  /// the total lock order lifecycle-gate then process-image-exclusion.
  // Invariant: caller holds `gate` and the record is live/generation-exact.
  @_semantics("tarwin.context.any")
  @unsafe private func lockedImageTableOwnership(
    forProcess koid: UInt64
  ) -> (
    table: UnsafeMutablePointer<ProcessImageTables>, exclusion: UnsafePointer<KernelSpinLock>
  )? {
    guard let slot = index.find(koid) else { return nil }
    let record = unsafe records[slot]
    guard record.state == LifecycleProcessRecord.live,
      let table = unsafe UnsafeMutablePointer<ProcessImageTables>(bitPattern: record.imageTables),
      let exclusion = unsafe UnsafePointer<KernelSpinLock>(bitPattern: record.imageTableExclusion)
    else { return nil }
    return unsafe (table, exclusion)
  }

  /// Run one bounded image-table operation under the exact live process's
  /// exclusion. Nil means no live lifecycle generation has an image-table
  /// association for `koid`. Lifecycle's generation gate remains held while
  /// the table exclusion is entered and the fixed-cost operation runs; that
  /// is what prevents retirement and the backing-reuse path from overtaking
  /// the borrowed table storage. The operation must not sleep, reenter
  /// lifecycle or use the table after returning.
  @_semantics("tarwin.context.any")
  @unsafe public func withImageTables<R>(
    ofProcess koid: UInt64,
    _ body: (inout ProcessImageTables) -> R
  ) -> R? {
    gate.lock()
    guard let ownership = unsafe lockedImageTableOwnership(forProcess: koid) else {
      gate.unlock()
      return nil
    }
    unsafe ownership.exclusion.pointee.lock()
    let result = unsafe body(&ownership.table.pointee)
    unsafe ownership.exclusion.pointee.unlock()
    gate.unlock()
    return result
  }

  private static func registrationOutcome(
    _ outcome: ProcessImageRegister
  ) -> LifecycleProcessImageRegistrationOutcome {
    switch outcome {
    case .registered(let handle): .registered(handle)
    case .full: .full
    case .overlaps: .overlaps
    case .outsideImage: .outsideImage
    case .systemCallRange: .systemCallRange
    case .imageMemoryOverlaps: .imageMemoryOverlaps
    }
  }

  /// Register one image in the exact live process's table. Nothing is
  /// changed when the process has no live table association; image ownership
  /// therefore cannot escape process retirement merely because a loader had
  /// older koid evidence in flight.
  @_semantics("tarwin.context.any")
  @unsafe public func registerImage(
    _ registration: borrowing ImageLoadRegistration,
    placement: ImagePlacementReservation,
    process: UInt64
  ) -> LifecycleProcessImageRegistrationOutcome {
    gate.lock()
    guard let ownership = unsafe lockedImageTableOwnership(forProcess: process) else {
      gate.unlock()
      return .unavailable
    }
    unsafe ownership.exclusion.pointee.lock()
    let outcome = unsafe ownership.table.pointee.register(
      registration, placement: placement)
    unsafe ownership.exclusion.pointee.unlock()
    gate.unlock()
    return Self.registrationOutcome(outcome)
  }

  /// Withdraw one exact image registration before its image is unmapped or
  /// its signed-byte hold is released. `unknownRegistration` is the table's
  /// false answer restated as a total outcome.
  @_semantics("tarwin.context.any")
  @unsafe public func withdrawImage(
    _ handle: ProcessImageHandle,
    process: UInt64
  ) -> LifecycleProcessImageWithdrawalOutcome {
    gate.lock()
    guard let ownership = unsafe lockedImageTableOwnership(forProcess: process) else {
      gate.unlock()
      return .unavailable
    }
    unsafe ownership.exclusion.pointee.lock()
    let withdrawn = unsafe ownership.table.pointee.withdraw(handle)
    unsafe ownership.exclusion.pointee.unlock()
    gate.unlock()
    return withdrawn ? .withdrawn : .unknownRegistration
  }

  /// Resolve the TIR trap-site code of `pc` in the exact live process. The
  /// table's negative answer remains distinct from a missing process
  /// association so malformed composition cannot be mistaken for an ordinary
  /// non-TIR fault.
  @_semantics("tarwin.context.any")
  @unsafe public func imageTrapCode(
    at pc: UInt64,
    process: UInt64
  ) -> LifecycleProcessImageTrapLookup {
    unsafe withImageTables(ofProcess: process) { tables in
      if let code = tables.trapCode(at: pc) { return .trap(code: code) }
      return .notTrapSite
    } ?? .unavailable
  }

  /// Resolve the process's one legal system-call code interval. This is a
  /// copy of immutable registration state, so the answer cannot be mutated
  /// after the table exclusion is released.
  @_semantics("tarwin.context.any")
  @unsafe public func imageSystemCallRange(
    ofProcess process: UInt64
  ) -> LifecycleProcessImageSystemCallRangeLookup {
    unsafe withImageTables(ofProcess: process) { tables in
      if let range = tables.systemCallRange { return .range(range) }
      return .none
    } ?? .unavailable
  }

  /// Resolve the unwind tables of the image containing `pc` in the exact
  /// live process.
  @_semantics("tarwin.context.any")
  @unsafe public func imageUnwindTables(
    containing pc: UInt64,
    process: UInt64
  ) -> LifecycleProcessImageUnwindLookup {
    unsafe withImageTables(ofProcess: process) { tables in
      if let unwind = tables.unwindTables(containing: pc) { return .found(unwind) }
      return .outsideImages
    } ?? .unavailable
  }

  /// Resolve the registered `.tirgpu` entry count of one exact image handle.
  @_semantics("tarwin.context.any")
  @unsafe public func imageGPUEntryCount(
    _ handle: ProcessImageHandle,
    process: UInt64
  ) -> LifecycleProcessImageGPUEntryCountLookup {
    unsafe withImageTables(ofProcess: process) { tables in
      if let count = tables.gpuEntryCount(handle) { return .count(count) }
      return .unknownRegistration
    } ?? .unavailable
  }
  /// Whether the whole system-call instruction at `address` lies inside the
  /// exact live process's registered LibTessera code interval. This is the
  /// process-table form of the architectural rule used by syscall entry: the
  /// first byte inside is not sufficient when a four-byte instruction begins
  /// at the interval's last byte, and widths other than the architectural
  /// two- and four-byte forms are never admitted.
  @_semantics("tarwin.context.any")
  @unsafe public func imageSystemCallAdmission(
    at address: UInt64,
    width: UInt64,
    process: UInt64
  ) -> LifecycleProcessSystemCallAdmission {
    unsafe withImageTables(ofProcess: process) { tables in
      guard let range = tables.systemCallRange, width == 2 || width == 4,
        address >= range.lowerBound, address < range.upperBound,
        width <= range.upperBound - address
      else { return .outsideRange }
      return .admitted
    } ?? .unavailable
  }

  /// Project aarch64 user-trap evidence using the exact live process's
  /// registered trap-site tables. Nil means the process has no live image
  /// association, which is composition corruption rather than evidence that
  /// no `.tirtrap` site exists. The architecture decision itself is returned
  /// unchanged, including memory-owner and invalid-machine-evidence outcomes.
  @_semantics("tarwin.context.any")
  @unsafe public func projectAarch64UserException(
    kind: ArmUserExceptionKind,
    syndrome: ArmExceptionSyndrome,
    interruptedPC: UInt64,
    process: UInt64
  ) -> LifecycleUserExceptionProjection.Decision? {
    unsafe withImageTables(ofProcess: process) { tables in
      LifecycleUserExceptionProjection.projectAarch64(
        kind: kind, syndrome: syndrome, interruptedPC: interruptedPC, images: tables)
    }
  }

  /// Project x64 user-trap evidence using the exact live process's
  /// registered trap-site tables.
  @_semantics("tarwin.context.any")
  @unsafe public func projectX64UserException(
    kind: X64UserExceptionKind,
    vector: X64ExceptionVector,
    interruptedPC: UInt64,
    process: UInt64
  ) -> LifecycleUserExceptionProjection.Decision? {
    unsafe withImageTables(ofProcess: process) { tables in
      LifecycleUserExceptionProjection.projectX64(
        kind: kind, vector: vector, interruptedPC: interruptedPC, images: tables)
    }
  }

  /// Project rv64 user-trap evidence using the exact live process's
  /// registered trap-site tables.
  @_semantics("tarwin.context.any")
  @unsafe public func projectRv64UserException(
    kind: RvUserExceptionKind,
    cause: RvTrapCause,
    interruptedPC: UInt64,
    process: UInt64
  ) -> LifecycleUserExceptionProjection.Decision? {
    unsafe withImageTables(ofProcess: process) { tables in
      LifecycleUserExceptionProjection.projectRv64(
        kind: kind, cause: cause, interruptedPC: interruptedPC, images: tables)
    }
  }

}
