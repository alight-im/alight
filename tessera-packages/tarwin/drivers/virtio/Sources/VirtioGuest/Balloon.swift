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

  public init(mustTellHost: Bool, pageReporting: Bool = false, pagePoison: Bool = false) {
    self.mustTellHost = mustTellHost
    self.pageReporting = pageReporting
    self.pagePoison = pagePoison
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
    case .inflating, .ballooned, .reporting, .deflatedRequiringPoison:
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
