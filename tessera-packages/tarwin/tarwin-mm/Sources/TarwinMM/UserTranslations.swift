import KCore

// §13.2, §13.5, §13.6, §13.8: the translations of one user address space,
// kept true to what memory management decided. `UserAddressSpace` says what
// a fault may publish and `MemoryObjectSpace` holds the frame; this type
// puts that frame in the tables (`UserPageTable`), merges a proved extent
// into a large page, and takes translations away again when a range is
// unmapped, when a copy-on-write snapshot needs the next write to fault, and
// when reclamation takes a frame. It is the one owner of the address
// space's table and of its record of large translations, so the two never
// disagree.

/// What the trap handler does with a page fault once it has been handled.
public enum PageFaultDisposition: Equatable, Sendable {
  /// Return to the faulting instruction. The translation it needs is in
  /// the tables, or the page changed while the fault was handled and the
  /// access faults once more.
  case resume
  /// Deliver to the faulting thread's exception channel (§11.4).
  case exception(PageFaultException)
  /// Resume a user-copy routine at its fixup.
  case copyFault(PageFaultException)
  /// Wait for reclamation, then take the fault again.
  case waitForMemory
  case kernelPanic(KernelPageFaultPanic)
  /// The gated writer refused a store or the tables hold an entry this
  /// kernel never writes (§25.2.1): the address space cannot run further.
  case tablesRefused
}

/// The exact result of carrying out one fault outcome. `resume` deliberately
/// covers both a translation now present and a publication superseded before
/// it reached the tables; coordination state such as the reverse translation
/// index cannot treat the two alike. `publicationPresent` is true only when
/// the publication the outcome named is present in the tables after the
/// settlement (including the already-present unchanged form). It is false
/// for every non-publication outcome and for a superseded publication, whose
/// retry will classify the page afresh.
public struct PageFaultSettlement: Equatable, Sendable {
  public let disposition: PageFaultDisposition
  public let publicationPresent: Bool

  public init(disposition: PageFaultDisposition, publicationPresent: Bool) {
    self.disposition = disposition
    self.publicationPresent = publicationPresent
  }
}

/// Which translations of an object's pages are taken away.
public enum TranslationRevocation: UInt8, Equatable, Sendable {
  /// All of them: the frames are leaving the pages (reclamation, purge,
  /// decommit).
  case all = 0
  /// Only the permission to write: the frames are about to be shared
  /// copy-on-write.
  case write = 1
  /// Only the permission to execute: a protection change withdrew it.
  case execute = 2
  /// Write or execute authority, in translations that carry either. Used
  /// when one protection-change range withdraws different authorities in
  /// different mappings.
  case writeOrExecute = 3
}

public struct UserTranslations<Format: TranslationFormat>: ~Copyable {
  public private(set) var table: UserPageTable<Format>
  private var large: LargePageTranslationTracker
  /// Physical address of position 0 of the object space's frame memory.
  public let frameBase: UInt64
  /// The process runs with memory tagging: its anonymous and clone pages
  /// are published as tagged memory (§13.11).
  public let memoryTagging: Bool

  /// Large translations merged and split since the address space began.
  public private(set) var merges: UInt64 = 0
  public private(set) var splits: UInt64 = 0

  /// `largePages` is storage for the record of large translations: one slot
  /// for each this address space may hold at once. With none, every page
  /// stays a base page.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is handed to the
  // tracker as given.
  public init?<Memory: TranslationTableMemory & ~Copyable>(
    format: Format, largePages: UnsafeMutableBufferPointer<LargePageTranslationSlot>,
    frameBase: UInt64, memoryTagging: Bool, memory: inout Memory
  ) {
    let pageSize = UInt64(1) << UInt64(format.pageShift)
    guard frameBase & (pageSize - 1) == 0,
      let table = UserPageTable(format: format, memory: &memory)
    else { return nil }
    self.table = table
    large = unsafe LargePageTranslationTracker(slots: largePages)
    self.frameBase = frameBase
    self.memoryTagging = memoryTagging
  }

  public var pageSize: UInt64 { table.pageSize }
  /// What the processor's root register and a device's PASID entry are
  /// given.
  public var root: UInt64 { table.root }
  /// Kernel memory charged to the process for its tables (§13.13).
  public var tableBytes: UInt64 { table.tableBytes }
  public borrowing func largeTranslations() -> Int { large.liveCount() }

  // MARK: Faults

  /// Carry out what the fault entry decided (§13.5): publish the page it
  /// resolved, merge the large page the fault completed, and say how the
  /// trap returns.
  public mutating func settle<Memory: TranslationTableMemory & ~Copyable>(
    _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace, memory: inout Memory
  ) -> PageFaultDisposition {
    settleReporting(outcome, objects: objects, memory: &memory).disposition
  }

  /// `settle`, with exact evidence of whether the publication reached (or
  /// already occupied) the tables. A demand-zero, compressed or swapped page
  /// can be handed here only by a stale or incorrectly composed fault outcome:
  /// retrying the access is correct, but no reverse-index relation may be
  /// committed for a translation that does not exist.
  public mutating func settleReporting<Memory: TranslationTableMemory & ~Copyable>(
    _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace, memory: inout Memory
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
    case .publish(let publication):
      let publicationResult = publishReporting(publication, objects: objects, memory: &memory)
      let result = publicationResult.result
      let disposition: PageFaultDisposition
      switch result {
      case .done, .unchanged: disposition = .resume
      case .noMemory: disposition = .waitForMemory
      case .invalid, .refused: disposition = .tablesRefused
      }
      return PageFaultSettlement(
        disposition: disposition, publicationPresent: publicationResult.present)
    }
  }

  /// Publish one resolved page. `.unchanged` also covers a page whose
  /// frame left it since the fault resolved it: nothing is published and
  /// the access faults again. `.noMemory` is a table page that could not
  /// be had; the page itself stays resolved.
  public mutating func publish<Memory: TranslationTableMemory & ~Copyable>(
    _ publication: PageFaultPublication, objects: borrowing MemoryObjectSpace,
    memory: inout Memory
  ) -> TranslationEditResult {
    publishReporting(publication, objects: objects, memory: &memory).result
  }

  /// Publish and report whether the publication's translation is present.
  /// Keeping that evidence here, where the missing-frame and already-present
  /// meanings of `.unchanged` are separated, is what lets fault coordination
  /// account only for relations the tables really hold.
  private mutating func publishReporting<Memory: TranslationTableMemory & ~Copyable>(
    _ publication: PageFaultPublication, objects: borrowing MemoryObjectSpace,
    memory: inout Memory
  ) -> (result: TranslationEditResult, present: Bool) {
    guard objects.pageSize == Int(pageSize) else { return (.invalid, false) }
    guard let frame = objects.translationFrame(publication.object, page: publication.objectPage)
    else { return (.unchanged, false) }
    let physical: UInt64
    switch frame.location {
    case .frame(let position):
      let (offset, overflow) = UInt64(position).multipliedReportingOverflow(by: pageSize)
      guard !overflow, offset <= UInt64.max - frameBase else { return (.invalid, false) }
      physical = frameBase + offset
    case .lease(let leased):
      physical = leased
    }
    let dirtyTracked = table.format.dirtyTracking && publication.writable
      && !publication.executable && publication.cachePolicy != .device
    if publication.writable && !dirtyTracked {
      // An untracked writable publication is the last point at which the
      // memory manager can observe the write authority it grants. A large
      // publication grants that authority to every base page of the extent,
      // not only the faulting page: after promotion a write there has no
      // page-granular fault in which it could be noticed. Account the whole
      // grain before the entry becomes visible; a later refusal then only
      // leaves conservative dirty facts, never a lost writeback.
      var firstPage = publication.objectPage
      var pageCount = 1
      if let large = publication.largePage, publication.pageBase >= large.base {
        let offset = publication.pageBase - large.base
        let offsetPages = Int(offset / pageSize)
        let grainPages = Int(large.size / pageSize)
        firstPage -= offsetPages
        pageCount = grainPages
      }
      guard pageCount > 0 else { return (.invalid, false) }
      for page in firstPage..<(firstPage + pageCount) {
        guard objects.noteWrite(publication.object, page: page)
        else { return (.invalid, false) }
      }
    }
    let leaf = TranslationLeaf(
      physical: physical, writable: publication.writable, executable: publication.executable,
      cachePolicy: publication.cachePolicy, tagged: memoryTagging && frame.taggable)
    let result = table.publish(virtual: publication.pageBase, leaf: leaf, memory: &memory)
    guard result == .done || result == .unchanged else { return (result, false) }
    // A page published over a large translation that said otherwise split
    // it.
    if result == .done { reconcile(base: publication.pageBase, size: pageSize, memory: &memory) }
    if let proof = publication.largePage, merge(proof, memory: &memory) == .refused {
      return (.refused, true)
    }
    return (result, true)
  }

  /// Merge a proved extent (§13.2). The tables decide: an extent whose
  /// pages are not all published alike stays base pages, and is merged by
  /// the fault that publishes the last of them.
  private mutating func merge<Memory: TranslationTableMemory & ~Copyable>(
    _ proof: LargePagePromotionProof, memory: inout Memory
  ) -> TranslationEditResult {
    if let held = large.translation(at: proof.base), held.base == proof.base,
      held.size == proof.size
    {
      return .unchanged
    }
    // No slot to record it in: an unrecorded large translation could not
    // be found again to be split, so the extent stays as it is. A smaller
    // translation inside the extent gives its slot to the merged one.
    guard
      large.hasRoom || large.firstIntersecting(base: proof.base, length: proof.size) != nil
    else { return .unchanged }
    let result = table.promote(proof, memory: &memory)
    guard result == .done || result == .unchanged else {
      return result == .refused ? .refused : .unchanged
    }
    // The merged translation takes the place of any smaller ones inside it.
    large.splitIntersecting(base: proof.base, length: proof.size) { _, _, _ in }
    guard large.promote(proof, architecture: table.format.architecture) else {
      // The record refuses a proof that is not this architecture's. Splitting
      // a hinted group needs no table page; a block that cannot be split for
      // want of one is reported, never left unrecorded in silence.
      return table.splitLargePages(base: proof.base, size: proof.size, memory: &memory)
        == .done ? .unchanged : .refused
    }
    if result == .done { merges += 1 }
    return .done
  }

  /// Drop the record of every large translation touching the range that
  /// the tables no longer hold whole. The cost is the large translations
  /// the range touches.
  private mutating func reconcile<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) {
    let end = base + size
    var cursor = base
    while cursor < end, let held = large.firstIntersecting(base: cursor, length: end - cursor) {
      let found = table.lookup(held.base, memory: &memory)
      if found == nil || found!.size != held.size {
        large.splitIntersecting(base: held.base, length: held.size) { _, _, _ in }
        splits += 1
      }
      let next = held.base + held.size
      guard next > cursor else { break }
      cursor = next
    }
  }

  // MARK: Ranges of the address space

  /// Remove every translation of `[base, base + size)` (an unmap, or a
  /// protection change that takes access away). On return no processor
  /// holds one.
  public mutating func remove<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    let result = table.remove(base: base, size: size, memory: &memory)
    if result == .done { reconcile(base: base, size: size, memory: &memory) }
    return result
  }

  /// Take the write permission off every translation of the range. On
  /// return no processor can write through one.
  public mutating func revokeWrite<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    let result = table.revokeWrite(base: base, size: size, memory: &memory)
    if result == .done { reconcile(base: base, size: size, memory: &memory) }
    return result
  }

  /// Take the execute permission off every translation of the range. On
  /// return no processor can execute through one.
  public mutating func revokeExecute<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    let result = table.revokeExecute(base: base, size: size, memory: &memory)
    if result == .done { reconcile(base: base, size: size, memory: &memory) }
    return result
  }

  /// Take write and execute permissions off the translations of the range.
  /// Read-only access remains valid where the protection change kept it.
  public mutating func revokeWriteOrExecute<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, memory: inout Memory
  ) -> TranslationEditResult {
    let result = table.revokeWriteOrExecute(base: base, size: size, memory: &memory)
    if result == .done { reconcile(base: base, size: size, memory: &memory) }
    return result
  }

  // MARK: Access and write evidence

  /// Consume the architecture's access/dirty accounting fault before the
  /// ordinary fault resolver runs. `.done` means the leaf now carries the
  /// architectural post-fault state and the instruction may resume.
  /// `.unchanged` means this is not explained as an accounting fault and the
  /// ordinary resolver must classify it. Only after the table accepts the
  /// architectural transition is a write reported to the object space, so an
  /// ordinary first write fault is not mistaken for write evidence.
  public mutating func consumeAccessDirtyFault<Memory: TranslationTableMemory & ~Copyable>(
    _ fault: PageFault, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace, memory: inout Memory
  ) -> TranslationEditResult {
    guard objects.pageSize == Int(pageSize), addressSpace.pageSize == pageSize else {
      return .invalid
    }
    let result = table.consumeAccessDirtyFault(
      virtual: fault.address, access: fault.access, cause: fault.cause, memory: &memory)
    guard result == .done, fault.access == .write else { return result }
    // Only an entry the architecture accepted as a write accounting fault is
    // write evidence. In particular an ordinary first write fault, a missing
    // leaf and a real permission failure must not become dirty merely because
    // the mapping is writable.
    guard let info = addressSpace.lookup(fault.address, write: true, execute: false),
      objects.noteWrite(info.object, page: Int(info.objectOffset / pageSize))
    else { return .refused }
    return .done
  }

  /// Collect the hardware access and dirty evidence of the whole address
  /// space into the object space, re-arming both for the next epoch. Access
  /// evidence keeps the existing conservative large-translation rule: every
  /// base page of the translation is touched because the architecture cannot
  /// say which part was used. Dirty evidence of a large translation is also
  /// applied to every base page it covers. That is intentionally conservative
  /// ownership rather than a claim that each page was written: object dirty
  /// state is monotone writeback safety information, and losing a write would
  /// be corruption while keeping a clean page dirty costs only writeback or
  /// reclamation work. Base-page evidence is exact.
  public mutating func collectEvidenceFrames<Memory: TranslationTableMemory & ~Copyable>(
    objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace,
    memory: inout Memory
  ) -> TranslationEditResult {
    guard objects.pageSize == Int(pageSize), addressSpace.pageSize == pageSize else {
      return .invalid
    }
    let pageSize = self.pageSize
    return table.collectAccessAndDirtyEvidence(memory: &memory) {
      virtual, _, size, accessed, dirty in
      var address = virtual
      let end = virtual + size
      while address < end {
        if let info = addressSpace.lookup(address, write: false, execute: false) {
          let page = Int(info.objectOffset / pageSize)
          if accessed { _ = objects.noteAccess(info.object, page: page) }
          if dirty {
            // Dirty evidence is writeback safety evidence, not a heuristic.
            // It must be owned by the object space before the leaf is re-armed.
            guard objects.noteWrite(info.object, page: page) else { return false }
          }
        } else if dirty {
          return false
        }
        address += pageSize
      }
      return true
    }
  }

  /// Collect the hardware access evidence of the whole address space into
  /// the object space's frame ages, clearing it for the next epoch. The
  /// scan sees what no fault or kernel copy sees: user accesses satisfied
  /// entirely by the processor's walk. Base pages of one accessed large
  /// translation are all touched, because the architecture's evidence does
  /// not say which part of the translation was used. The virtual mapping —
  /// not the physical address — decides the object page, so a file lease or
  /// other backing outside the object pool cannot be mistaken for an
  /// anonymous frame that happens to lie at the same physical offset.
  public mutating func collectAccessedFrames<Memory: TranslationTableMemory & ~Copyable>(
    objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace,
    memory: inout Memory
  ) -> TranslationEditResult {
    guard objects.pageSize == Int(pageSize), addressSpace.pageSize == pageSize else {
      return .invalid
    }
    let pageSize = self.pageSize
    return table.clearAccessedLeaves(memory: &memory) { virtual, _, size in
      var address = virtual
      let end = virtual + size
      while address < end {
        if let info = addressSpace.lookup(address, write: false, execute: false) {
          _ = objects.noteAccess(info.object, page: Int(info.objectOffset / pageSize))
        }
        address += pageSize
      }
    }
  }

  /// Consume dirty evidence of the translations in `[base, base + size)`
  /// into the object space before write authority or the whole translation
  /// is withdrawn. Clean tracked leaves stay clean; this is not a
  /// conservative dirtying of the range. A large dirty grain conservatively
  /// dirties every object page it covers because the architecture cannot
  /// name the written constituent.
  public mutating func consumeDirtyWrites<Memory: TranslationTableMemory & ~Copyable>(
    base: UInt64, size: UInt64, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace, memory: inout Memory
  ) -> TranslationEditResult {
    guard objects.pageSize == Int(pageSize), addressSpace.pageSize == pageSize else {
      return .invalid
    }
    let pageSize = self.pageSize
    return table.consumeDirtyEvidence(base: base, size: size, memory: &memory) {
      virtual, _, grainSize in
      var address = virtual
      let end = virtual + grainSize
      while address < end {
        guard let info = addressSpace.lookup(address, write: false, execute: false),
          objects.noteWrite(info.object, page: Int(info.objectOffset / pageSize))
        else { return false }
        address += pageSize
      }
      return true
    }
  }

  // MARK: Pages of an object

  /// Take away this address space's translations of `pageRange` of
  /// `object`, wherever `addressSpace` maps those frames: through the
  /// object and through every shared slice over it. False when the tables
  /// refused; whatever was already revoked stays revoked, which costs a
  /// fault and nothing else. The composition calls this for every address
  /// space that maps the object (`MemoryCallContext.revokeWritableTranslations`,
  /// and the `PageTranslationRevoke` of reclamation).
  public mutating func revoke<Memory: TranslationTableMemory & ~Copyable>(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle, pageRange: Range<Int>,
    objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace,
    memory: inout Memory
  ) -> Bool {
    guard objects.pageSize == Int(pageSize) else { return false }
    var intact = true
    let page = pageSize
    let known = objects.forEachFrameSharer(of: object, pageRange: pageRange) { sharer, pages in
      addressSpace.forEachMapping(
        of: sharer, offset: UInt64(pages.lowerBound) * page, length: UInt64(pages.count) * page
      ) { base, size in
        var evidenceConsumed = true
        if revocation != .execute && table.format.dirtyTracking {
          switch consumeDirtyWrites(
            base: base, size: size, objects: objects, addressSpace: addressSpace,
            memory: &memory)
          {
          case .done, .unchanged:
            break
          case .noMemory, .invalid, .refused:
            evidenceConsumed = false
          }
        }
        guard evidenceConsumed else {
          intact = false
          return
        }
        let result =
          switch revocation {
          case .all: remove(base: base, size: size, memory: &memory)
          case .write: revokeWrite(base: base, size: size, memory: &memory)
          case .execute: revokeExecute(base: base, size: size, memory: &memory)
          case .writeOrExecute: revokeWriteOrExecute(base: base, size: size, memory: &memory)
          }
        if result != .done && result != .unchanged { intact = false }
      }
    }
    return known && intact
  }

  // MARK: Reading and teardown

  /// What the tables translate `address` to.
  public mutating func lookup<Memory: TranslationTableMemory & ~Copyable>(
    _ address: UInt64, memory: inout Memory
  ) -> TranslationLookup? {
    table.lookup(address, memory: &memory)
  }

  /// The root's entries above the user range (x64 and rv64; zero on
  /// aarch64).
  public var kernelRootEntries: Int { table.kernelRootEntries }

  /// Give the root the kernel's half before it is installed
  /// (`UserPageTable.adoptKernelHalf`).
  public mutating func adoptKernelHalf<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory, entry: (Int) -> UInt64
  ) -> Bool {
    table.adoptKernelHalf(memory: &memory, entry: entry)
  }

  /// Release every table of an address space that has ended. The caller
  /// has invalidated the whole context and no processor runs in it.
  public consuming func destroy<Memory: TranslationTableMemory & ~Copyable>(
    memory: inout Memory
  ) -> Bool {
    table.destroy(memory: &memory)
  }
}
