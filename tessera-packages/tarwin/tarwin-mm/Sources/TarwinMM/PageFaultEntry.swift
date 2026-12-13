import KCore

// §13.5 page-fault entry. An architecture trap handler decodes its syndrome
// (ESR_EL1/FAR_EL1, the x64 #PF error code and CR2, scause/stval) into the
// architecture-neutral `PageFault` below and calls
// `UserAddressSpace.handlePageFault`. The outcome is the only thing the trap
// handler acts on: publish one translation, deliver a §11.4 exception, run
// the copy routine's fixup, wait for reclamation and retry, or panic.

public enum PageFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

/// Where the faulting instruction ran. `kernelUserCopy` is a kernel access
/// made by a §10.3 user-copy routine, proved by the architecture's exact
/// fixup-table match on the faulting instruction; any other kernel access
/// is `kernel`.
public enum PageFaultOrigin: UInt8, Equatable, Sendable {
  case user = 0
  case kernelUserCopy = 1
  case kernel = 2
}

/// What the hardware reported. `translation` covers a missing translation
/// and an access-flag fault; `permission` an existing translation that
/// forbids the access; `tagCheck` a memory-tag mismatch (§13.11).
public enum PageFaultCause: UInt8, Equatable, Sendable {
  case translation = 0
  case permission = 1
  case tagCheck = 2
}

public struct PageFault: Equatable, Sendable {
  /// Faulting virtual address with any pointer tag already removed.
  public let address: UInt64
  public let access: PageFaultAccess
  public let origin: PageFaultOrigin
  public let cause: PageFaultCause

  public init(
    address: UInt64, access: PageFaultAccess, origin: PageFaultOrigin, cause: PageFaultCause
  ) {
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
  }
}

/// Why a fault could not be resolved (§13.5 "becomes an exception").
public enum PageFaultExceptionKind: UInt8, Equatable, Sendable {
  /// No mapping and no guard covers the address.
  case pageNotMapped = 0
  /// A mapping covers the address but forbids the access.
  case permission = 1
  /// The address is in the guard extent below a mapping. For the faulting
  /// thread's stack mapping this is §11.4's stack overflow at a guard region.
  case guardBelow = 2
  /// The address is in the guard extent above a mapping.
  case guardAbove = 3
  case tagCheck = 4
  /// The mapping permits the access but its backing could not supply the
  /// page: a pager, signature, decompression or swap-read failure. The page
  /// is never replaced by zero-filled memory.
  case backingFailure = 5
}

public struct PageFaultException: Equatable, Sendable {
  public let kind: PageFaultExceptionKind
  public let address: UInt64
  /// Base of the guarded mapping for the two guard kinds, otherwise zero.
  public let guardedMappingBase: UInt64

  public init(kind: PageFaultExceptionKind, address: UInt64, guardedMappingBase: UInt64 = 0) {
    self.kind = kind
    self.address = address
    self.guardedMappingBase = guardedMappingBase
  }
}

public enum KernelPageFaultPanic: UInt8, Equatable, Sendable {
  /// A kernel access faulted on a kernel address: kernel memory is wired.
  /// `KernelStackTable.diagnoseFault` says whether it was a stack overflow.
  case kernelAddress = 0
  /// Kernel code touched or fetched from user memory outside a copy routine.
  case userAddressOutsideCopy = 1
}

/// The one translation the architecture layer may publish for a resolved
/// fault. `largePage` is present when the fault completed an extent that
/// satisfies every §13.2 transparent-promotion condition; the translation
/// owner consumes it through `LargePageTranslationTracker.promote`.
public struct PageFaultPublication: Equatable, Sendable {
  public let pageBase: UInt64
  public let object: MemoryObjectHandle
  public let objectPage: Int
  public let writable: Bool
  public let executable: Bool
  public let cachePolicy: MemoryCachePolicy
  public let largePage: LargePagePromotionProof?

  public init(
    pageBase: UInt64, object: MemoryObjectHandle, objectPage: Int,
    writable: Bool, executable: Bool, cachePolicy: MemoryCachePolicy,
    largePage: LargePagePromotionProof?
  ) {
    self.pageBase = pageBase
    self.object = object
    self.objectPage = objectPage
    self.writable = writable
    self.executable = executable
    self.cachePolicy = cachePolicy
    self.largePage = largePage
  }
}

public enum PageFaultOutcome: Equatable, Sendable {
  case publish(PageFaultPublication)
  /// Deliver to the faulting thread's exception channel (§11.4).
  case exception(PageFaultException)
  /// A user-copy routine's access failed: resume at its fixup, which
  /// returns the fault to the system call. Nothing is delivered.
  case copyFault(PageFaultException)
  /// No frame was free. The faulting thread waits for reclamation and the
  /// fault is retried; it is not an exception.
  case waitForMemory
  case kernelPanic(KernelPageFaultPanic)
}

/// Work done by the most recent fault's large-page check, as evidence that
/// its cost follows the extent it proves and not the mapping or the object.
public struct PageFaultProbeCount: Equatable, Sendable {
  public var largePageCandidates = 0
  public var largePageProofs = 0
  /// Mapping-index nodes visited to classify an unmapped address.
  public var guardDescentSteps = 0
  public init() {}
}

/// Transparent large-page kinds of one architecture, smallest first, never
/// the direct-map-only form.
func transparentLargePageKind(
  _ architecture: MemoryArchitecture, rank: Int
) -> LargePageKind? {
  switch (architecture, rank) {
  case (.aarch64, 0): return .aarch64Contiguous2MiB
  case (.aarch64, 1): return .aarch64Block32MiB
  case (.x64, 0): return .x64Page2MiB
  case (.x64, 1): return .x64Page1GiB
  case (.rv64, 0): return .rv64Napot64KiB
  case (.rv64, 1): return .rv64Page2MiB
  case (.rv64, 2): return .rv64Page1GiB
  default: return nil
  }
}

extension UserAddressSpace {
  private borrowing func populatedForLargePage(
    _ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int
  ) -> Bool {
    guard let backing = space.faultBacking(object, page: page) else { return false }
    return backing == .resident || backing == .copyOnWrite
  }

  /// Large-page proof for a just-resolved fault. Kinds are tried smallest
  /// first and a larger kind only after the smaller one proved, because a
  /// populated larger extent contains a populated smaller one. Before the
  /// full proof walks an extent, four samples (the faulting page's two
  /// neighbours and the extent's two ends) reject an extent that is still
  /// being filled, so sequential and sparse fault patterns cost a constant
  /// number of probes per fault.
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public borrowing func largePageForFault(
    space: borrowing MemoryObjectSpace, info: MappingInfo, address: UInt64,
    probes: UnsafeMutablePointer<PageFaultProbeCount>?
  ) -> LargePagePromotionProof? {
    var best: LargePagePromotionProof? = nil
    var rank = 0
    while let kind = transparentLargePageKind(architecture, rank: rank) {
      rank += 1
      let size = largePageSize(architecture, kind: kind)
      let largeBase = address - address % size
      guard size != 0,
        withinRange(largeBase, length: size, lower: info.base, upper: info.base + info.size)
      else { break }
      unsafe probes?.pointee.largePageCandidates += 1
      let page = Int(info.objectOffset / pageSize)
      let first = page - Int((address - largeBase) / pageSize)
      let last = first + Int(size / pageSize) - 1
      if page > first, !populatedForLargePage(space, info.object, page: page - 1) { break }
      if page < last, !populatedForLargePage(space, info.object, page: page + 1) { break }
      guard populatedForLargePage(space, info.object, page: first),
        populatedForLargePage(space, info.object, page: last)
      else { break }
      unsafe probes?.pointee.largePageProofs += 1
      guard let proof = largePagePromotionProof(space: space, address: address, kind: kind)
      else { break }
      best = proof
    }
    return best
  }

  /// The extent a faulting page's frame is placed for: the largest
  /// transparent kind of this architecture, no larger than a reservation
  /// may be, whose aligned extent around the address lies inside the
  /// mapping. Nil when the mapping holds no such extent.
  public borrowing func largePagePlacement(info: MappingInfo, address: UInt64) -> LargePagePlacement? {
    var best: LargePagePlacement? = nil
    var rank = 0
    while let kind = transparentLargePageKind(architecture, rank: rank) {
      rank += 1
      let size = largePageSize(architecture, kind: kind)
      let frames = size / pageSize
      guard size != 0, frames <= UInt64(1) << UInt64(largePageReservationMaximumOrder) else { break }
      let largeBase = address - address % size
      guard withinRange(largeBase, length: size, lower: info.base, upper: info.base + info.size)
      else { break }
      let first = Int(info.objectOffset / pageSize) - Int((address - largeBase) / pageSize)
      guard first >= 0 else { break }
      best = LargePagePlacement(firstPage: first, order: UInt8(frames.trailingZeroBitCount))
    }
    return best
  }

  /// §13.5 fault entry. Classifies the fault, resolves it through the
  /// object fault driver and reports what the trap handler does next.
  ///
  /// - A kernel fault outside a copy routine is never resolved: kernel
  ///   memory is wired, and kernel code does not touch user memory except
  ///   through the copy routines.
  /// - A tag-check fault is never resolved by mapping.
  /// - A fault the mapping forbids, or that no mapping covers, is an
  ///   exception; a guard hit names the guarded mapping.
  /// - A fault that failed only because no frame was free is retried after
  ///   reclamation.
  /// - `preferredNode` is the first-touch memory node of the faulting
  ///   thread; backing restoration tries it before firmware-ranked fallback.
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public borrowing func handlePageFault(
    _ fault: PageFault,
    space: borrowing MemoryObjectSpace,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil, preferredNode: Int? = nil,
    probes: UnsafeMutablePointer<PageFaultProbeCount>? = nil,
    writableTranslationsTrackDirty: Bool = false,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> PageFaultOutcome {
    unsafe probes?.pointee = PageFaultProbeCount()
    let address = fault.address
    let userAddress = address < UInt64(1) << UInt64(userBits)
    switch fault.origin {
    case .kernel:
      return .kernelPanic(userAddress ? .userAddressOutsideCopy : .kernelAddress)
    case .kernelUserCopy:
      // A copy routine reads and writes data; it never executes it.
      if fault.access == .execute { return .kernelPanic(.userAddressOutsideCopy) }
    case .user:
      break
    }
    let fromCopy = fault.origin == .kernelUserCopy
    // Invariant: the pointer names a record its supplier keeps allocated and
    // initialized for as long as this value is used (the supplier's
    // contract); it is reached only for the duration of this call.
    func failed(_ kind: PageFaultExceptionKind, guarded: UInt64 = 0) -> PageFaultOutcome {
      let exception = PageFaultException(kind: kind, address: address, guardedMappingBase: guarded)
      return fromCopy ? .copyFault(exception) : .exception(exception)
    }
    guard userAddress, space.pageSize == Int(pageSize) else { return failed(.pageNotMapped) }
    if fault.cause == .tagCheck { return failed(.tagCheck) }

    let write = fault.access == .write
    let execute = fault.access == .execute
    guard let info = lookup(address, write: write, execute: execute) else {
      if queryMapping(address) != nil { return failed(.permission) }
      var steps = 0
      let hit = guardRegion(containing: address, descentSteps: &steps)
      unsafe probes?.pointee.guardDescentSteps = steps
      if let hit {
        return failed(hit.below ? .guardBelow : .guardAbove, guarded: hit.mappingBase)
      }
      return failed(.pageNotMapped)
    }
    let page = Int(info.objectOffset / pageSize)
    let needsFrame = faultNeedsMemoryFrame(space.faultBacking(info.object, page: page), write: write)
    let resolution = unsafe space.resolveFault(
      info.object, page: page, writable: write,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead,
      placement: largePagePlacement(info: info, address: address), preferredNode: preferredNode,
      writableTranslationsTrackDirty: writableTranslationsTrackDirty,
      compressedPools: population)
    guard resolution.permission != .exception else {
      if needsFrame && space.freeOrdinaryPages() == 0 { return .waitForMemory }
      return failed(.backingFailure)
    }
    return unsafe .publish(
      PageFaultPublication(
        pageBase: address - address % pageSize, object: info.object, objectPage: page,
        writable: resolution.permission == .mapWritable,
        executable: info.protection == .readExecute,
        cachePolicy: resolution.cachePolicy,
        largePage: largePageForFault(space: space, info: info, address: address, probes: probes)))
  }
}
