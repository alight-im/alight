/// Traditional virtio-balloon page ownership (device 5).
///
/// The transport owns descriptor memory and queue publication. This ledger owns
/// the driver-visible memory rules: PFN encoding, duplicate rejection, exact
/// acknowledgement matching, the `actual` page count, and the point at which a
/// page may be used again. PFNs are the virtio wire form: physical addresses
/// divided by 4,096, independent of the guest CPU's runtime page size.

/// virtio-balloon feature bits (virtio 1.3 section 5.5.3). The ledger implements
/// the ownership discipline of every optional feature in this mask. `deviceBits`
/// is therefore the mask a composition may offer to `isolatedSplitFeatures` when
/// it can write poison through the ledger's explicit preparation callbacks; a
/// composition that cannot write poison must clear PAGE_POISON as virtio requires.
public enum VirtioBalloonFeature {
  public static let mustTellHost: UInt64 = 1 << 0
  public static let statisticsQueue: UInt64 = 1 << 1
  public static let deflateOnOOM: UInt64 = 1 << 2
  public static let freePageHinting: UInt64 = 1 << 3
  public static let pagePoison: UInt64 = 1 << 4
  public static let pageReporting: UInt64 = 1 << 5

  public static let deviceBits: UInt64 = mustTellHost | statisticsQueue | deflateOnOOM
    | freePageHinting | pagePoison | pageReporting

  /// The device-feature mask for one composition. There are no architectural
  /// dependencies between these bits; PAGE_POISON is instead a promise about
  /// driver behavior. When `writesPoison` is false the bit is cleared rather
  /// than negotiated as evidence the memory owner cannot provide.
  public static func deviceBits(writesPoison: Bool) -> UInt64 {
    writesPoison ? deviceBits : deviceBits & ~pagePoison
  }
}

/// The traditional balloon queue numbers. Statistics, free-page hinting and
/// reporting queues exist only when their feature bits were negotiated.
public enum VirtioBalloonQueue: Int, Equatable, Sendable {
  case inflate = 0
  case deflate = 1
  case statistics = 2
  case freePageHinting = 3
  case freePageReporting = 4

  public func exists(features: UInt64) -> Bool {
    switch self {
    case .inflate, .deflate:
      return true
    case .statistics:
      return features & VirtioBalloonFeature.statisticsQueue != 0
    case .freePageHinting:
      return features & VirtioBalloonFeature.freePageHinting != 0
    case .freePageReporting:
      return features & VirtioBalloonFeature.pageReporting != 0
    }
  }

  /// The queues of one negotiated feature word in wire order.
  public static func present(features: UInt64) -> [VirtioBalloonQueue] {
    var queues: [VirtioBalloonQueue] = [.inflate, .deflate]
    if VirtioBalloonQueue.statistics.exists(features: features) { queues.append(.statistics) }
    if VirtioBalloonQueue.freePageHinting.exists(features: features) {
      queues.append(.freePageHinting)
    }
    if VirtioBalloonQueue.freePageReporting.exists(features: features) {
      queues.append(.freePageReporting)
    }
    return queues
  }
}

/// One generation-consistent snapshot of the traditional balloon configuration.
/// `num_pages` and `actual` are always present. `free_page_hint_cmd_id` and
/// `poison_val` occupy their fixed little-endian fields only when their features
/// were negotiated; absent feature fields are nil rather than invented zeroes.
public struct VirtioBalloonConfiguration: Equatable, Sendable {
  public let targetPageCount: UInt32
  public let actualPageCount: UInt32
  public let freePageHintCommandID: UInt32?
  public let poisonValue: UInt32?

  public init(
    targetPageCount: UInt32, actualPageCount: UInt32,
    freePageHintCommandID: UInt32? = nil, poisonValue: UInt32? = nil
  ) {
    self.targetPageCount = targetPageCount
    self.actualPageCount = actualPageCount
    self.freePageHintCommandID = freePageHintCommandID
    self.poisonValue = poisonValue
  }

  /// Read one consistent configuration snapshot. The feature word is the
  /// negotiated one, not the device's offer: feature-dependent fields have no
  /// meaning before negotiation selects them. As with other virtio configuration
  /// reads, a generation that changes during the read invalidates the attempt;
  /// a bounded number of retries prevents a malicious device from looping the
  /// driver forever.
  public static func snapshot(
    features: UInt64, configBytes: UInt64, generation: () -> UInt32, read: (Int) -> UInt8
  ) -> Self? {
    let hasHint = features & VirtioBalloonFeature.freePageHinting != 0
    let hasPoison = features & VirtioBalloonFeature.pagePoison != 0
    var requiredBytes: UInt64 = 8
    if hasHint { requiredBytes = 12 }
    if hasPoison { requiredBytes = 16 }
    guard configBytes >= requiredBytes else { return nil }

    func word(_ offset: Int) -> UInt32 {
      UInt32(read(offset)) | UInt32(read(offset + 1)) << 8 | UInt32(read(offset + 2)) << 16
        | UInt32(read(offset + 3)) << 24
    }

    for _ in 0..<8 {
      let before = generation()
      let target = word(0)
      let actual = word(4)
      let command = hasHint ? word(8) : nil
      let poison = hasPoison ? word(12) : nil
      guard before == generation() else { continue }
      return Self(
        targetPageCount: target, actualPageCount: actual,
        freePageHintCommandID: command, poisonValue: poison)
    }
    return nil
  }

  /// Encode the driver-writable `actual` field at its exact configuration
  /// offsets 4...7. The value is the ledger's acknowledged count; pending
  /// operations are not evidence the device may read.
  public static func encodeActualPageCount(_ actual: UInt32, writeByte: (Int, UInt8) -> Void) {
    writeByte(4, UInt8(actual & 0xff))
    writeByte(5, UInt8((actual >> 8) & 0xff))
    writeByte(6, UInt8((actual >> 16) & 0xff))
    writeByte(7, UInt8((actual >> 24) & 0xff))
  }

  /// Encode `poison_val` at its exact configuration offsets 12...15. Virtio
  /// requires this write before DRIVER_OK and forbids changing it while the
  /// device is live; enforcing that lifecycle belongs to the transport owner.
  public static func encodePoisonValue(_ poison: UInt32, writeByte: (Int, UInt8) -> Void) {
    writeByte(12, UInt8(poison & 0xff))
    writeByte(13, UInt8((poison >> 8) & 0xff))
    writeByte(14, UInt8((poison >> 16) & 0xff))
    writeByte(15, UInt8((poison >> 24) & 0xff))
  }
}

/// Memory-statistic tag values defined by virtio. Unknown tag values remain
/// representable in `VirtioBalloonStatistic` because devices ignore tags they
/// do not recognize and a driver may deliberately negotiate only a subset.
public enum VirtioBalloonStatisticTag {
  public static let swapIn: UInt16 = 0
  public static let swapOut: UInt16 = 1
  public static let majorFaults: UInt16 = 2
  public static let minorFaults: UInt16 = 3
  public static let freeMemory: UInt16 = 4
  public static let totalMemory: UInt16 = 5
  public static let availableMemory: UInt16 = 6
  public static let caches: UInt16 = 7
  public static let hugePageAllocations: UInt16 = 8
  public static let hugePageAllocationFailures: UInt16 = 9
}

/// One memory-statistics entry exactly as carried in the statistics queue:
/// a little-endian 16-bit tag followed by a little-endian 64-bit value, ten
/// bytes without padding.
public struct VirtioBalloonStatistic: Equatable, Sendable {
  public let tag: UInt16
  public let value: UInt64

  public init(tag: UInt16, value: UInt64) {
    self.tag = tag
    self.value = value
  }
}

/// The one-output-buffer statistics stream virtio requires. The statistic set
/// and order are fixed for the life of the reporter, so every buffer carries
/// the same subset. Publication is atomic from this object's point of view:
/// bytes are encoded through `writeByte`, `submit` either publishes that whole
/// buffer or leaves the stream without an outstanding buffer, and only a used
/// completion may be turned into the mandatory replacement buffer.
public struct VirtioBalloonStatisticsReporter {
  public let statistics: [VirtioBalloonStatistic]
  public private(set) var outputOutstanding = false
  public var byteCount: Int { statistics.count * 10 }

  /// Create a reporter for a non-empty set of distinct statistic tags. A driver
  /// that supports no statistics has no reason to negotiate the queue, and a
  /// duplicate tag is not a subset in virtio's sense.
  public init?(_ statistics: [VirtioBalloonStatistic]) {
    guard !statistics.isEmpty, statistics.count <= Int(UInt32.max / 10) else { return nil }
    var tags = Set<UInt16>()
    tags.reserveCapacity(statistics.count)
    for statistic in statistics {
      guard tags.insert(statistic.tag).inserted else { return nil }
    }
    self.statistics = statistics
  }

  /// Encode every statistic in declaration order. The callback receives offsets
  /// within the output buffer, not a configuration or descriptor address.
  public static func encode(
    _ statistics: [VirtioBalloonStatistic], writeByte: (Int, UInt8) -> Void
  ) {
    for (index, statistic) in statistics.enumerated() {
      let offset = index * 10
      writeByte(offset, UInt8(statistic.tag & 0xff))
      writeByte(offset + 1, UInt8(statistic.tag >> 8))
      for byte in 0..<8 {
        writeByte(offset + 2 + byte, UInt8(truncatingIfNeeded: statistic.value >> (byte * 8)))
      }
    }
  }

  /// Encode and atomically publish the initial output buffer. Returns false
  /// without changing stream state when a buffer is already outstanding or the
  /// queue refuses the whole publication.
  @discardableResult
  public mutating func publish(
    writeByte: (Int, UInt8) -> Void, submit: (Int) -> Bool
  ) -> Bool {
    guard !outputOutstanding else { return false }
    Self.encode(statistics, writeByte: writeByte)
    guard submit(byteCount) else { return false }
    outputOutstanding = true
    return true
  }

  /// Consume the one used statistics buffer and atomically replace it, as the
  /// device-operation rules require. If replacement publication fails the old
  /// buffer is already consumed, so the stream is empty rather than pretending
  /// the device still owns it; a later `publish` retries cleanly.
  @discardableResult
  public mutating func acknowledgeAndRepublish(
    writeByte: (Int, UInt8) -> Void, submit: (Int) -> Bool
  ) -> Bool {
    guard outputOutstanding else { return false }
    outputOutstanding = false
    Self.encode(statistics, writeByte: writeByte)
    guard submit(byteCount) else { return false }
    outputOutstanding = true
    return true
  }

  /// Forget queue ownership after device reset. No memory statistics change;
  /// only the device-visible outstanding-buffer state ends.
  public mutating func reset() {
    outputOutstanding = false
  }
}

/// The memory movement needed to move the balloon toward `num_pages`.
public enum VirtioBalloonTargetAdjustment: Equatable, Sendable {
  case none
  case inflate(UInt32)
  case deflate(UInt32)
}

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

public extension VirtioBalloonSubmission {
  /// The one device-readable descriptor segment carrying this encoded PFN
  /// array. `iova` is the caller-pinned output buffer's address in the
  /// device's isolated DMA domain; the ledger never treats a guest physical
  /// page number array as DMA evidence by itself.
  func outputSegment(iova: UInt64) -> Segment? {
    guard validArea(iova, UInt64(byteCount), 1) else { return nil }
    return Segment(iova: iova, length: byteCount, deviceWrites: false)
  }
}

public extension VirtioBalloonPageReportSubmission {
  /// The reporting queue's descriptor pages in submission order. Every page
  /// remains a separate device-writable segment because the caller's DMA pins
  /// are page-granular authority; physical adjacency alone is not proof that
  /// the IOVA extent may be coalesced.
  func pageSegments() -> [Segment] {
    physicalAddresses.map { Segment(iova: $0, length: 4096, deviceWrites: true) }
  }
}

public extension VirtioBalloonHintSubmission {
  /// The hinted pages in submission order, each one device-writable segment.
  func pageSegments() -> [Segment] {
    physicalAddresses.map { Segment(iova: $0, length: 4096, deviceWrites: true) }
  }

  /// The exact descriptor order of one hint publication: every four-byte
  /// command output first, then every hinted input page. `commandIOVAs` is
  /// indexed exactly like `outputCommands`; each address names a pinned
  /// four-byte output buffer the caller has filled with
  /// `encodeCommand`. Command storage must not overlap another command or a
  /// hinted page. Pages are already known aligned, distinct and non-overflowing
  /// because only the ledger can construct this submission.
  func segments(commandIOVAs: [UInt64]) -> [Segment]? {
    guard commandIOVAs.count == outputCommands.count else { return nil }
    var parts: [Segment] = []
    parts.reserveCapacity(commandIOVAs.count + physicalAddresses.count)
    for (index, iova) in commandIOVAs.enumerated() {
      guard validArea(iova, 4, 1) else { return nil }
      for earlier in commandIOVAs[..<index] {
        guard distinctAreas(earlier, 4, iova, 4) else { return nil }
      }
      for page in physicalAddresses {
        guard distinctAreas(iova, 4, page, 4096) else { return nil }
      }
      parts.append(Segment(iova: iova, length: 4, deviceWrites: false))
    }
    parts.append(contentsOf: pageSegments())
    return parts
  }
}

public extension VirtioBalloonStatisticsReporter {
  /// The one device-readable descriptor segment carrying this reporter's
  /// encoded statistics buffer. The stream still enforces at most one
  /// outstanding buffer; this method only translates already pinned storage.
  func outputSegment(iova: UInt64) -> Segment? {
    guard validArea(iova, UInt64(byteCount), 1), byteCount <= Int(UInt32.max) else { return nil }
    return Segment(iova: iova, length: UInt32(byteCount), deviceWrites: false)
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
  private var pendingDeflateCount: UInt32 = 0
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

  /// The memory movement implied by one device-supplied `num_pages` target,
  /// accounting for operations already published but not yet acknowledged.
  /// Outstanding inflates count as memory the balloon is about to own and
  /// outstanding deflates as memory it is about to release, so a repeated
  /// configuration observation cannot overshoot the target. A deflate demand
  /// is capped at pages whose inflate is acknowledged and which are not already
  /// deflating; if in-flight operations temporarily make that count zero the
  /// caller re-evaluates after their acknowledgements.
  public func adjustmentTowardTarget(_ targetPageCount: UInt32) -> VirtioBalloonTargetAdjustment {
    let projected = Int64(actual) + Int64(pendingInflateCount) - Int64(pendingDeflateCount)
    let target = Int64(targetPageCount)
    if target > projected {
      return .inflate(UInt32(target - projected))
    }
    if target < projected {
      let immediatelyDeflatable = UInt64(actual) - UInt64(pendingDeflateCount)
      let wanted = UInt64(projected - target)
      let amount = min(wanted, immediatelyDeflatable)
      return amount == 0 ? .none : .deflate(UInt32(amount))
    }
    return .none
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
      actual >= UInt32(record.pages.count), pendingDeflateCount >= UInt32(record.pages.count)
    else { return false }
    for pfn in record.pages {
      if pagePoison, pages[pfn] == .deflating(operation) {
        pages[pfn] = .deflatedRequiringPoison
      } else {
        pages.removeValue(forKey: pfn)
      }
    }
    actual -= UInt32(record.pages.count)
    pendingDeflateCount -= UInt32(record.pages.count)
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
    if kind == .inflate {
      pendingInflateCount += UInt32(pfns.count)
    } else {
      pendingDeflateCount += UInt32(pfns.count)
    }
    return operation
  }
}
