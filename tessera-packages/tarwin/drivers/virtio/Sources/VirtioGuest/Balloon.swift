/// Traditional virtio-balloon page ownership (device 5).
///
/// The transport owns descriptor memory and queue publication. This ledger owns
/// the driver-visible memory rules: PFN encoding, duplicate rejection, exact
/// acknowledgement matching, the `actual` page count, and the point at which a
/// page may be used again. PFNs are the virtio wire form: physical addresses
/// divided by 4,096, independent of the guest CPU's runtime page size.
public struct VirtioBalloonOperation: Equatable, Hashable {
  public let rawValue: UInt64
  init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct VirtioBalloonSubmission: Equatable {
  public let operation: VirtioBalloonOperation
  public let pageFrameNumbers: [UInt32]
  public var byteCount: UInt32 { UInt32(pageFrameNumbers.count) * 4 }

  init(operation: VirtioBalloonOperation, pageFrameNumbers: [UInt32]) {
    self.operation = operation
    self.pageFrameNumbers = pageFrameNumbers
  }
}

/// One atomic free-page-reporting publication. Unlike inflate/deflate, the
/// reporting queue does not carry a little-endian PFN array: every page is
/// itself one scatter-gather element whose guest physical address the device
/// already knows. The transport may coalesce adjacent elements into larger
/// extents; ownership accounting remains exact at the virtio 4 KiB page
/// granularity.
public struct VirtioBalloonPageReportSubmission: Equatable {
  public let operation: VirtioBalloonOperation
  public let physicalAddresses: [UInt64]
  public var byteCount: UInt64 { UInt64(physicalAddresses.count) * 4096 }

  init(operation: VirtioBalloonOperation, physicalAddresses: [UInt64]) {
    self.operation = operation
    self.physicalAddresses = physicalAddresses
  }
}

/// One atomic free-page-hinting publication. Every command in
/// `outputCommands` is a separate four-byte output buffer on the free-page
/// queue, in array order and before every input page of this publication; the
/// command identifier itself appears at most once in a round. The pages are
/// individual scatter-gather input elements, as in page reporting.
public struct VirtioBalloonHintSubmission: Equatable {
  public static let stopCommand = UInt32(0)
  public static let doneCommand = UInt32(1)

  public let outputCommands: [UInt32]
  public let physicalAddresses: [UInt64]
  public var outputByteCount: Int { outputCommands.count * 4 }
  public var inputByteCount: UInt64 { UInt64(physicalAddresses.count) * 4096 }

  init(outputCommands: [UInt32], physicalAddresses: [UInt64]) {
    self.outputCommands = outputCommands
    self.physicalAddresses = physicalAddresses
  }

  /// Encode one four-byte little-endian command output. The transport calls
  /// this once for every element of `outputCommands`; each encoded command
  /// occupies its own output buffer.
  public static func encodeCommand(_ command: UInt32, writeByte: (Int, UInt8) -> Void) {
    writeByte(0, UInt8(command & 0xff))
    writeByte(1, UInt8((command >> 8) & 0xff))
    writeByte(2, UInt8((command >> 16) & 0xff))
    writeByte(3, UInt8((command >> 24) & 0xff))
  }
}

/// The committed effect of observing `free_page_hint_cmd_id`.
public enum VirtioBalloonHintCommandEffect: Equatable {
  /// No state changed (for example the same active command was re-read).
  case none
  /// A new non-reserved command may begin one hinting round.
  case start(UInt32)
  /// Hinting stops, but already hinted pages remain withheld from the guest.
  case stop
  /// Hinting is complete; these exact pages return to the guest. Their prior
  /// contents are not evidence: they are uninitialized memory.
  case done([UInt64])
}

private enum BalloonPageState: Equatable {
  case inflating(VirtioBalloonOperation)
  case ballooned
  case deflating(VirtioBalloonOperation)
  /// A page whose poison was written while its no-MUST_TELL_HOST deflate was
  /// outstanding. It remains tied to the exact operation until acknowledgement.
  case deflatingPoisoned(VirtioBalloonOperation)
  /// A deflate the device has acknowledged whose poison still has to be
  /// written before the memory manager may reuse the page.
  case deflatedRequiringPoison
  case reporting(VirtioBalloonOperation)
  /// A page whose contents have been hinted as discardable for the command.
  /// It is withheld while this state exists; virtio's optional early reuse is
  /// admitted only through the explicit initialization boundary.
  case hinting(UInt32)
}

private enum BalloonOperationKind: Equatable {
  case inflate
  case deflate
  case report
}

public struct VirtioBalloonLedger {
  public let mustTellHost: Bool
  public private(set) var actual: UInt32 = 0
  private var nextOperation: UInt64 = 0
  private var pendingInflateCount: UInt32 = 0
  private var pages: [UInt64: BalloonPageState] = [:]
  private var operations: [VirtioBalloonOperation: (kind: BalloonOperationKind, pages: [UInt64])] =
    [:]
  private var activeHintCommand: UInt32?
  private var activeHintCommandPublished = false
  private var activeHintRoundCompleted = false
  /// Insertion-ordered linked index of pages awaiting DONE. Keeping them
  /// in a side table means ordinary balloon/reporting ownership does not pay
  /// for hinting links; the table exists only while migration hinting does.
  /// Exact early release is constant time and DONE visits only still-hinted
  /// pages rather than unrelated ownership or already released history.
  private var hintedPageLinks: [UInt64: (previous: UInt64?, next: UInt64?)] = [:]
  private var firstHintedPage: UInt64?
  private var lastHintedPage: UInt64?
  private var hintedPageCount = 0
  /// Whether VIRTIO_BALLOON_F_PAGE_REPORTING was negotiated. The reporting
  /// methods fail closed when it was not; a queue that does not exist cannot
  /// become a covert ownership-transfer path.
  public let pageReporting: Bool
  /// Whether VIRTIO_BALLOON_F_PAGE_POISON was negotiated. When it was, a
  /// report is admitted only with an explicit preparation callback and a
  /// deflated page becomes reusable only through `prepareDeflatedPageForReuse`;
  /// those callbacks are where the compositor writes the negotiated poison
  /// value before memory reuse or publication.
  public let pagePoison: Bool
  /// Whether VIRTIO_BALLOON_F_FREE_PAGE_HINT was negotiated. Without it the
  /// free-page queue does not exist and command observation/submission fail
  /// closed rather than manufacturing hints no device asked for.
  public let freePageHinting: Bool

  public init(
    mustTellHost: Bool, pageReporting: Bool = false, pagePoison: Bool = false,
    freePageHinting: Bool = false
  ) {
    self.mustTellHost = mustTellHost
    self.pageReporting = pageReporting
    self.pagePoison = pagePoison
    self.freePageHinting = freePageHinting
  }

  /// Validate physical addresses and encode their virtio PFN array as little
  /// endian bytes. The callback is invoked only after every address has been
  /// accepted, so a malformed late entry cannot leave a partial publication.
  public static func encodePageFrames(
    physicalAddresses: [UInt64], writeByte: (Int, UInt8) -> Void
  ) -> [UInt32]? {
    guard let pfns = pageFrameNumbers(physicalAddresses: physicalAddresses),
      physicalAddresses.count <= Int(UInt32.max / 4)
    else { return nil }
    for (index, pfn) in pfns.enumerated() {
      let offset = index * 4
      writeByte(offset, UInt8(pfn & 0xff))
      writeByte(offset + 1, UInt8((pfn >> 8) & 0xff))
      writeByte(offset + 2, UInt8((pfn >> 16) & 0xff))
      writeByte(offset + 3, UInt8((pfn >> 24) & 0xff))
    }
    return pfns
  }

  /// Whether the driver may use this page for guest memory. Untracked pages
  /// are ordinary memory. Inflating and inflated pages are never usable.
  /// A deflating page becomes usable at publication only when the device did
  /// not negotiate MUST_TELL_HOST; otherwise acknowledgement is mandatory.
  public func mayUse(physicalAddress: UInt64) -> Bool {
    guard physicalAddress & 0xfff == 0 else { return false }
    let shifted = physicalAddress >> 12
    switch pages[shifted] {
    case nil:
      return true
    case .inflating, .ballooned, .reporting, .deflatedRequiringPoison, .hinting:
      return false
    case .deflating:
      return !mustTellHost && !pagePoison
    case .deflatingPoisoned:
      return true
    }
  }

  /// Mark unused pages as entering the balloon and let the caller encode and
  /// publish their PFN array atomically. If the closure returns false the
  /// ledger is rolled back; the closure must therefore be the queue's atomic
  /// publication operation, not merely a best-effort memory write.
  public mutating func submitInflate(
    physicalAddresses: [UInt64], publish: (VirtioBalloonSubmission) -> Bool
  ) -> VirtioBalloonOperation? {
    guard let pfns = Self.validateNewInflate(physicalAddresses: physicalAddresses, pages: pages),
      UInt64(actual) + UInt64(pendingInflateCount) + UInt64(pfns.count) <= UInt64(UInt32.max)
    else { return nil }
    return submit(kind: .inflate, pfns: pfns.map(UInt64.init), publish: publish)
  }

  /// Mark already inflated pages for withdrawal and publish their PFN array.
  /// Pages still being inflated, unknown pages, duplicates and ordinary guest
  /// pages are rejected before any publication closure runs.
  public mutating func submitDeflate(
    physicalAddresses: [UInt64], publish: (VirtioBalloonSubmission) -> Bool
  ) -> VirtioBalloonOperation? {
    guard let pfns = Self.pageFrameNumbers(physicalAddresses: physicalAddresses),
      pfns.count <= actual
    else { return nil }
    var seen = Set<UInt32>()
    for pfn in pfns {
      guard seen.insert(pfn).inserted, pages[UInt64(pfn)] == .ballooned else { return nil }
    }
    return submit(kind: .deflate, pfns: pfns.map(UInt64.init), publish: publish)
  }

  /// Apply the device acknowledgement for the exact inflate operation. A stale
  /// or wrong-queue operation is malformed evidence and changes nothing.
  @discardableResult
  public mutating func acknowledgeInflate(_ operation: VirtioBalloonOperation) -> Bool {
    guard let record = operations[operation], record.kind == .inflate,
      record.pages.allSatisfy({ pages[$0] == .inflating(operation) }),
      actual <= UInt32.max - UInt32(record.pages.count)
    else { return false }
    for pfn in record.pages { pages[pfn] = .ballooned }
    pendingInflateCount -= UInt32(record.pages.count)
    actual += UInt32(record.pages.count)
    operations.removeValue(forKey: operation)
    return true
  }

  /// Apply the device acknowledgement for the exact deflate operation. The
  /// pages return to ordinary guest memory only here when MUST_TELL_HOST was
  /// negotiated; without it `mayUse` can become true at publication. When
  /// page poison was negotiated, acknowledgement alone is still not reuse
  /// authority: the page first enters `deflatedRequiringPoison` unless its
  /// poison was already written for a no-MUST_TELL_HOST early reuse.
  @discardableResult
  public mutating func acknowledgeDeflate(_ operation: VirtioBalloonOperation) -> Bool {
    guard let record = operations[operation], record.kind == .deflate,
      record.pages.allSatisfy({
        pages[$0] == .deflating(operation) || pages[$0] == .deflatingPoisoned(operation)
      }),
      actual >= UInt32(record.pages.count)
    else { return false }
    for pfn in record.pages {
      if pagePoison, pages[pfn] == .deflating(operation) {
        pages[pfn] = .deflatedRequiringPoison
      } else {
        pages.removeValue(forKey: pfn)
      }
    }
    actual -= UInt32(record.pages.count)
    operations.removeValue(forKey: operation)
    return true
  }

  /// Write the negotiated poison value before reusing a deflated page. With
  /// MUST_TELL_HOST the page must already have been acknowledged; without it
  /// the virtio specification permits reuse while the deflate is outstanding,
  /// so preparation is accepted in that exact operation state and retained
  /// until acknowledgement. The callback is the memory owner's actual write;
  /// this ledger never treats the call itself as evidence of success.
  @discardableResult
  public mutating func prepareDeflatedPageForReuse(
    physicalAddress: UInt64, writePoison: (UInt64) -> Bool
  ) -> Bool {
    guard pagePoison, physicalAddress & 0xfff == 0 else { return false }
    let pfn = physicalAddress >> 12
    switch pages[pfn] {
    case .deflatedRequiringPoison:
      guard writePoison(physicalAddress) else { return false }
      pages.removeValue(forKey: pfn)
      return true
    case .deflating(let operation) where !mustTellHost:
      guard writePoison(physicalAddress) else { return false }
      pages[pfn] = .deflatingPoisoned(operation)
      return true
    default:
      return false
    }
  }

  /// Publish one batch of free pages on the reporting queue. Reported pages
  /// are not balloon pages and do not change `actual`, but they are equally
  /// unusable until the exact report is acknowledged: the device may discard
  /// their contents while the report is outstanding. Validation and rollback
  /// are atomic in the same way as inflate/deflate publication. With page
  /// poison negotiated, `prepareForReport` is mandatory and must write the
  /// poison value to the page; without poison the caller must treat every
  /// reported page as uninitialized memory after acknowledgement.
  public mutating func submitPageReport(
    physicalAddresses: [UInt64], prepareForReport: ((UInt64) -> Bool)? = nil,
    publish: (VirtioBalloonPageReportSubmission) -> Bool
  ) -> VirtioBalloonOperation? {
    guard pageReporting, !physicalAddresses.isEmpty,
      UInt64(physicalAddresses.count) <= UInt64.max / 4096, nextOperation != UInt64.max,
      !pagePoison || prepareForReport != nil
    else { return nil }
    var seen = Set<UInt64>()
    seen.reserveCapacity(physicalAddresses.count)
    for address in physicalAddresses {
      guard address & 0xfff == 0, address <= UInt64.max - 4095,
        seen.insert(address).inserted, pages[address >> 12] == nil
      else { return nil }
    }

    nextOperation += 1
    let operation = VirtioBalloonOperation(rawValue: nextOperation)
    let submission = VirtioBalloonPageReportSubmission(
      operation: operation, physicalAddresses: physicalAddresses)
    let pfns = physicalAddresses.map { $0 >> 12 }
    for pfn in pfns { pages[pfn] = .reporting(operation) }
    operations[operation] = (.report, pfns)

    func rollBack() {
      for pfn in pfns { pages.removeValue(forKey: pfn) }
      operations.removeValue(forKey: operation)
    }
    if let prepareForReport {
      for address in physicalAddresses {
        guard prepareForReport(address) else {
          rollBack()
          return nil
        }
      }
    }
    guard publish(submission) else {
      rollBack()
      return nil
    }
    return operation
  }

  /// Apply the device acknowledgement for the exact free-page report. Only
  /// acknowledgement returns reported pages to ordinary guest memory; no
  /// deflate-style device notification is needed because page reporting has
  /// no inverse queue.
  @discardableResult
  public mutating func acknowledgePageReport(_ operation: VirtioBalloonOperation) -> Bool {
    guard let record = operations[operation], record.kind == .report,
      record.pages.allSatisfy({ pages[$0] == .reporting(operation) })
    else { return false }
    for pfn in record.pages { pages.removeValue(forKey: pfn) }
    operations.removeValue(forKey: operation)
    return true
  }

  /// Apply one read of the device-written `free_page_hint_cmd_id`. STOP and
  /// DONE invalidate an active round. DONE is the only transition that returns
  /// hinted pages to the guest, because stopping only ends additional hinting;
  /// it is not reuse authority. A non-reserved command starts a round when no
  /// command is active, or after the driver completed the prior round with its
  /// own STOP output. A different non-reserved command inside an unfinished
  /// round is malformed device evidence and returns nil without changing state.
  /// The ledger is serialized by its caller, so output publication and config
  /// observation cannot interleave inside one transition.
  @discardableResult
  public mutating func updateFreePageHintCommand(_ commandID: UInt32)
    -> VirtioBalloonHintCommandEffect?
  {
    guard freePageHinting else { return nil }
    if commandID == VirtioBalloonHintSubmission.stopCommand {
      activeHintCommand = nil
      activeHintCommandPublished = false
      activeHintRoundCompleted = false
      return .stop
    }
    if commandID == VirtioBalloonHintSubmission.doneCommand {
      activeHintCommand = nil
      activeHintCommandPublished = false
      activeHintRoundCompleted = false
      var released: [UInt64] = []
      released.reserveCapacity(hintedPageCount)
      var current = firstHintedPage
      while let pfn = current, let link = hintedPageLinks[pfn] {
        let address = pfn << 12
        released.append(address)
        pages.removeValue(forKey: pfn)
        current = link.next
      }
      hintedPageLinks.removeAll(keepingCapacity: false)
      firstHintedPage = nil
      lastHintedPage = nil
      hintedPageCount = 0
      return .done(released)
    }

    if let active = activeHintCommand {
      if active == commandID { return .some(.none) }
      guard activeHintRoundCompleted else { return nil }
    }
    activeHintCommand = commandID
    activeHintCommandPublished = false
    activeHintRoundCompleted = false
    return .start(commandID)
  }

  /// Publish one non-empty batch of pages for the active hint command. Pages
  /// are validated before any state changes, withheld from guest use as soon as
  /// publication commits, and never overlap balloon, reporting or other hinted
  /// pages. The command identifier is emitted as a four-byte output buffer on
  /// exactly the first committed batch of a round; following batches are input
  /// only, matching the free-page queue's command-then-pages stream. If atomic
  /// queue publication fails, ownership and the command-publication bit roll
  /// back together.
  public mutating func submitFreePageHints(
    physicalAddresses: [UInt64], publish: (VirtioBalloonHintSubmission) -> Bool
  ) -> VirtioBalloonHintSubmission? {
    guard freePageHinting, let command = activeHintCommand, !activeHintRoundCompleted,
      !physicalAddresses.isEmpty, UInt64(physicalAddresses.count) <= UInt64.max / 4096
    else { return nil }
    var seen = Set<UInt64>()
    seen.reserveCapacity(physicalAddresses.count)
    for address in physicalAddresses {
      guard address & 0xfff == 0, address <= UInt64.max - 4095,
        seen.insert(address).inserted, pages[address >> 12] == nil
      else { return nil }
    }

    let outputCommands = activeHintCommandPublished ? [] : [command]
    let submission = VirtioBalloonHintSubmission(
      outputCommands: outputCommands, physicalAddresses: physicalAddresses)
    let pfns = physicalAddresses.map { $0 >> 12 }
    for pfn in pfns {
      pages[pfn] = .hinting(command)
      appendHintedPage(pfn)
    }
    let commandWasPublished = activeHintCommandPublished
    activeHintCommandPublished = true

    guard publish(submission) else {
      for pfn in pfns.reversed() {
        unlinkHintedPage(pfn)
        pages.removeValue(forKey: pfn)
      }
      activeHintCommandPublished = commandWasPublished
      return nil
    }
    return submission
  }

  /// Release one hinted page before DONE because the memory manager needs it.
  /// Virtio permits this even before the device has used the hint descriptor,
  /// but only after the driver initializes the page: stale hinted contents may
  /// already have been discarded. The callback is the memory owner's actual
  /// whole-page initialization write and is never treated as successful merely
  /// because it ran. Failure leaves the page hinted; success removes exactly
  /// this page while every other hinted page remains withheld. The linked
  /// index keeps release independent of both the unrelated memory population
  /// and the number of other outstanding or already released hints.
  @discardableResult
  public mutating func releaseHintedPageForReuse(
    physicalAddress: UInt64, initialize: (UInt64) -> Bool
  ) -> Bool {
    guard freePageHinting, physicalAddress & 0xfff == 0,
      physicalAddress <= UInt64.max - 4095
    else { return false }
    let pfn = physicalAddress >> 12
    guard case .hinting = pages[pfn], hintedPageLinks[pfn] != nil else { return false }
    guard initialize(physicalAddress) else { return false }
    unlinkHintedPage(pfn)
    pages.removeValue(forKey: pfn)
    return true
  }

  /// Finish the active hint round because the memory manager has no more pages
  /// to supply. Every output command is a separate four-byte buffer. If this
  /// round never committed a page batch, its initial command identifier and
  /// STOP are emitted together (still as separate output buffers); otherwise
  /// only STOP is emitted. No page ownership changes here: STOP is completion
  /// of supply, not reuse authority.
  public mutating func finishFreePageHinting(
    publish: (VirtioBalloonHintSubmission) -> Bool
  ) -> VirtioBalloonHintSubmission? {
    guard freePageHinting, let command = activeHintCommand, !activeHintRoundCompleted
    else { return nil }
    var outputCommands: [UInt32] = []
    if !activeHintCommandPublished { outputCommands.append(command) }
    outputCommands.append(VirtioBalloonHintSubmission.stopCommand)
    let submission = VirtioBalloonHintSubmission(outputCommands: outputCommands, physicalAddresses: [])
    guard publish(submission) else { return nil }
    activeHintRoundCompleted = true
    return submission
  }

  private mutating func appendHintedPage(_ pfn: UInt64) {
    let previous = lastHintedPage
    if let previous, var predecessor = hintedPageLinks[previous] {
      predecessor.next = pfn
      hintedPageLinks[previous] = predecessor
    } else {
      firstHintedPage = pfn
    }
    hintedPageLinks[pfn] = (previous: previous, next: nil)
    lastHintedPage = pfn
    hintedPageCount += 1
  }

  private mutating func unlinkHintedPage(_ pfn: UInt64) {
    guard let link = hintedPageLinks.removeValue(forKey: pfn) else { return }
    if let previous = link.previous, var predecessor = hintedPageLinks[previous] {
      predecessor.next = link.next
      hintedPageLinks[previous] = predecessor
    } else {
      firstHintedPage = link.next
    }
    if let next = link.next, var successor = hintedPageLinks[next] {
      successor.previous = link.previous
      hintedPageLinks[next] = successor
    } else {
      lastHintedPage = link.previous
    }
    hintedPageCount -= 1
  }

  private static func pageFrameNumbers(physicalAddresses: [UInt64]) -> [UInt32]? {
    guard !physicalAddresses.isEmpty, physicalAddresses.count <= Int(UInt32.max / 4)
    else { return nil }
    var pfns: [UInt32] = []
    pfns.reserveCapacity(physicalAddresses.count)
    for address in physicalAddresses {
      guard address & 0xfff == 0 else { return nil }
      let shifted = address >> 12
      guard shifted <= UInt64(UInt32.max) else { return nil }
      pfns.append(UInt32(shifted))
    }
    return pfns
  }

  private static func validateNewInflate(
    physicalAddresses: [UInt64], pages: [UInt64: BalloonPageState]
  ) -> [UInt32]? {
    guard let pfns = pageFrameNumbers(physicalAddresses: physicalAddresses) else { return nil }
    var seen = Set<UInt32>()
    for pfn in pfns {
      guard seen.insert(pfn).inserted, pages[UInt64(pfn)] == nil else { return nil }
    }
    return pfns
  }

  private mutating func submit(
    kind: BalloonOperationKind, pfns: [UInt64],
    publish: (VirtioBalloonSubmission) -> Bool
  ) -> VirtioBalloonOperation? {
    guard nextOperation != UInt64.max else { return nil }
    nextOperation += 1
    let operation = VirtioBalloonOperation(rawValue: nextOperation)
    let submission = VirtioBalloonSubmission(
      operation: operation, pageFrameNumbers: pfns.map { UInt32($0) })

    for pfn in pfns {
      pages[pfn] = kind == .inflate ? .inflating(operation) : .deflating(operation)
    }
    operations[operation] = (kind, pfns)

    guard publish(submission) else {
      for pfn in pfns {
        if kind == .deflate {
          pages[pfn] = .ballooned
        } else {
          pages.removeValue(forKey: pfn)
        }
      }
      operations.removeValue(forKey: operation)
      return nil
    }
    if kind == .inflate { pendingInflateCount += UInt32(pfns.count) }
    return operation
  }
}
