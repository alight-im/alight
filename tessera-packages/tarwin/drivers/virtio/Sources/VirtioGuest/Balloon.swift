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

private enum BalloonPageState: Equatable {
  case inflating(VirtioBalloonOperation)
  case ballooned
  case deflating(VirtioBalloonOperation)
}

private enum BalloonOperationKind: Equatable {
  case inflate
  case deflate
}

public struct VirtioBalloonLedger {
  public let mustTellHost: Bool
  public private(set) var actual: UInt32 = 0
  private var nextOperation: UInt64 = 0
  private var pendingInflateCount: UInt32 = 0
  private var pages: [UInt32: BalloonPageState] = [:]
  private var operations: [VirtioBalloonOperation: (kind: BalloonOperationKind, pages: [UInt32])] =
    [:]

  public init(mustTellHost: Bool) {
    self.mustTellHost = mustTellHost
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
    guard shifted <= UInt64(UInt32.max) else { return false }
    switch pages[UInt32(shifted)] {
    case nil:
      return true
    case .inflating, .ballooned:
      return false
    case .deflating:
      return !mustTellHost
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
    return submit(kind: .inflate, pfns: pfns, publish: publish)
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
      guard seen.insert(pfn).inserted, pages[pfn] == .ballooned else { return nil }
    }
    return submit(kind: .deflate, pfns: pfns, publish: publish)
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
  /// negotiated; without it `mayUse` already became true at publication.
  @discardableResult
  public mutating func acknowledgeDeflate(_ operation: VirtioBalloonOperation) -> Bool {
    guard let record = operations[operation], record.kind == .deflate,
      record.pages.allSatisfy({ pages[$0] == .deflating(operation) }),
      actual >= UInt32(record.pages.count)
    else { return false }
    for pfn in record.pages { pages.removeValue(forKey: pfn) }
    actual -= UInt32(record.pages.count)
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
    physicalAddresses: [UInt64], pages: [UInt32: BalloonPageState]
  ) -> [UInt32]? {
    guard let pfns = pageFrameNumbers(physicalAddresses: physicalAddresses) else { return nil }
    var seen = Set<UInt32>()
    for pfn in pfns {
      guard seen.insert(pfn).inserted, pages[pfn] == nil else { return nil }
    }
    return pfns
  }

  private mutating func submit(
    kind: BalloonOperationKind, pfns: [UInt32],
    publish: (VirtioBalloonSubmission) -> Bool
  ) -> VirtioBalloonOperation? {
    guard nextOperation != UInt64.max else { return nil }
    nextOperation += 1
    let operation = VirtioBalloonOperation(rawValue: nextOperation)
    let submission = VirtioBalloonSubmission(operation: operation, pageFrameNumbers: pfns)

    for pfn in pfns {
      pages[pfn] = kind == .inflate ? .inflating(operation) : .deflating(operation)
    }
    operations[operation] = (kind, pfns)

    guard publish(submission) else {
      for pfn in pfns {
        if kind == .inflate {
          pages.removeValue(forKey: pfn)
        } else {
          pages[pfn] = .ballooned
        }
      }
      operations.removeValue(forKey: operation)
      return nil
    }
    if kind == .inflate { pendingInflateCount += UInt32(pfns.count) }
    return operation
  }
}
