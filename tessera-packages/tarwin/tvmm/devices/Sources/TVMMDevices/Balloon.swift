/// virtio-balloon feature bits (virtio 1.3 section 5.5.3).
public enum VirtioBalloonFeature {
  public static let mustTellHost: UInt64 = 1 << 0
  public static let statisticsQueue: UInt64 = 1 << 1
  public static let deflateOnOOM: UInt64 = 1 << 2
  public static let freePageHinting: UInt64 = 1 << 3
  public static let pagePoison: UInt64 = 1 << 4
  public static let pageReporting: UInt64 = 1 << 5
}

public enum VirtioBalloonCommandID: UInt32, Equatable, Sendable {
  case stop = 0
  case done = 1
}

/// One memory-statistics entry exactly as carried in the statistics queue.
/// Unknown tags are preserved for the backend; virtio requires the device to
/// ignore entries it does not recognize, not to reject the buffer.
public struct VirtioBalloonStatistic: Equatable, Sendable {
  public let tag: UInt16
  public let value: UInt64

  public init(tag: UInt16, value: UInt64) {
    self.tag = tag
    self.value = value
  }
}

/// A free page extent supplied by free-page hinting or free-page reporting.
/// Free-page hinting supplies guest pages; reporting may use larger extents,
/// which the driver is encouraged to do by the specification.
public struct VirtioBalloonPageExtent: Equatable, Sendable {
  public let address: UInt64
  public let length: UInt64

  public init(address: UInt64, length: UInt64) {
    self.address = address
    self.length = length
  }
}

/// The memory-management answer for one complete balloon transfer. Acceptance
/// is atomic: `.completed` means the whole batch changed memory ownership or
/// content exactly once, while `.wait` is definite pre-transfer
/// backpressure and means no page or byte changed. A memory service may drop
/// free-page contents after accepting them, but it may never answer `.wait`
/// after consuming one.
public enum VirtioBalloonMemoryAnswer: Equatable, Sendable {
  case completed
  case wait
}

/// What one memory-queue service call did. `.waiting` means the chain head
/// and its validated transfer are retained inside the device behind definite
/// host backpressure; nothing was published and no younger chain on that queue
/// may pass it.
public enum VirtioBalloonQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// The host memory-management sink behind the balloon. PFNs in inflate and
/// deflate requests are the protocol's 4 KiB page frame numbers, while hint
/// and reporting extents are guest physical byte addresses. Inflate, deflate
/// and reporting calls are atomic under the ownership answer above.
public protocol VirtioBalloonBackend: Sendable {
  func inflateBalloon(pages: [UInt32]) -> VirtioBalloonMemoryAnswer
  func deflateBalloon(pages: [UInt32]) -> VirtioBalloonMemoryAnswer
  func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic])
  func beginFreePageHinting(commandID: UInt32)
  func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent])
  func stopFreePageHinting()
  func reportFreePages(
    _ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?
  ) -> VirtioBalloonMemoryAnswer
}

extension VirtioBalloonBackend {
  public func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic]) {}
  public func beginFreePageHinting(commandID: UInt32) {}
  public func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent]) {}
  public func stopFreePageHinting() {}
  public func reportFreePages(
    _ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?
  ) -> VirtioBalloonMemoryAnswer { .completed }
}

/// A validated inflate or deflate request retained behind memory-service
/// backpressure. The page-frame array is device-owned state from the first
/// attempt, so a retry cannot turn later mutation of the uncompleted guest
/// memory into a different ownership transfer. The ring format is part of
/// the value so a split and a packed retry can never be confused.
private enum RetainedBalloonPages: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, pages: [UInt32])
  case packed(chain: PackedVirtqueueChain, pages: [UInt32])
}

/// A validated free-page report retained behind memory-service backpressure.
/// Extents and the poison value are fixed when the report is first attempted:
/// the chain is still uncompleted guest memory, but neither may be replaced
/// beneath a retry. The ring format is part of the value so a split and a
/// packed retry can never be confused.
private enum RetainedBalloonReport: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, extents: [VirtioBalloonPageExtent], poisonValue: UInt32?)
  case packed(chain: PackedVirtqueueChain, extents: [VirtioBalloonPageExtent], poisonValue: UInt32?)
}

public enum VirtioBalloonDeviceError: Error, Equatable, Sendable {
  case invalidQueueIndex
  case inflateRequestContainsWritableBuffer
  case deflateRequestContainsWritableBuffer
  case pageArrayLengthInvalid
  case statisticsRequestContainsWritableBuffer
  case statisticsLengthInvalid
  case freePageCommandLengthInvalid
  case freePageBufferInvalid
  case reportingRequestContainsReadableBuffer
  case reportingExtentInvalid
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// Traditional virtio memory balloon, device ID 5. The model owns the exact
/// wire behavior of inflate, deflate, statistics, free-page hinting and
/// free-page reporting queues. The policy of when to inflate is the host's:
/// `setTargetPageCount` changes `num_pages` and raises a configuration
/// generation change for the transport to interrupt.
public struct VirtioBalloonDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 5

  public enum Queue: Int, Equatable, Sendable {
    case inflate = 0
    case deflate = 1
    case statistics = 2
    case freePageHinting = 3
    case freePageReporting = 4
  }

  public private(set) var state: VirtioDeviceState
  public private(set) var inflateQueue: SplitVirtqueue
  public private(set) var deflateQueue: SplitVirtqueue
  public private(set) var statisticsQueue: SplitVirtqueue
  public private(set) var freePageQueue: SplitVirtqueue
  public private(set) var reportingQueue: SplitVirtqueue
  public private(set) var packedInflateQueue: PackedVirtqueue
  public private(set) var packedDeflateQueue: PackedVirtqueue
  public private(set) var packedStatisticsQueue: PackedVirtqueue
  public private(set) var packedFreePageQueue: PackedVirtqueue
  public private(set) var packedReportingQueue: PackedVirtqueue

  public private(set) var targetPageCount: UInt32
  public private(set) var actualPageCount: UInt32
  public private(set) var freePageHintCommandID: UInt32
  public private(set) var poisonValue: UInt32
  public let initialPoisonValue: UInt32
  private var retainedInflate: RetainedBalloonPages?
  private var retainedDeflate: RetainedBalloonPages?
  private var retainedReporting: RetainedBalloonReport?

  public init(
    targetPageCount: UInt32 = 0,
    poisonValue: UInt32 = 0,
    freePageHinting: Bool = true,
    pagePoison: Bool = true,
    pageReporting: Bool = true,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    var features = commonFeatures
      | VirtioBalloonFeature.mustTellHost
      | VirtioBalloonFeature.statisticsQueue
      | VirtioBalloonFeature.deflateOnOOM
    if freePageHinting { features |= VirtioBalloonFeature.freePageHinting }
    if pagePoison { features |= VirtioBalloonFeature.pagePoison }
    if pageReporting { features |= VirtioBalloonFeature.pageReporting }
    state = VirtioDeviceState(offeredFeatures: features)
    inflateQueue = SplitVirtqueue()
    deflateQueue = SplitVirtqueue()
    statisticsQueue = SplitVirtqueue()
    freePageQueue = SplitVirtqueue()
    reportingQueue = SplitVirtqueue()
    packedInflateQueue = PackedVirtqueue()
    packedDeflateQueue = PackedVirtqueue()
    packedStatisticsQueue = PackedVirtqueue()
    packedFreePageQueue = PackedVirtqueue()
    packedReportingQueue = PackedVirtqueue()
    self.targetPageCount = targetPageCount
    actualPageCount = 0
    freePageHintCommandID = VirtioBalloonCommandID.stop.rawValue
    self.poisonValue = poisonValue
    initialPoisonValue = poisonValue
  }

  public mutating func reset() {
    state.reset()
    inflateQueue.reset()
    deflateQueue.reset()
    statisticsQueue.reset()
    freePageQueue.reset()
    reportingQueue.reset()
    packedInflateQueue.reset()
    packedDeflateQueue.reset()
    packedStatisticsQueue.reset()
    packedFreePageQueue.reset()
    packedReportingQueue.reset()
    actualPageCount = 0
    freePageHintCommandID = VirtioBalloonCommandID.stop.rawValue
    poisonValue = initialPoisonValue
    // Reset is the cancellation point of every retained memory transfer. A
    // `.wait` answer is definite pre-transfer backpressure, so dropping the
    // chain here cannot lose memory ownership that already moved.
    retainedInflate = nil
    retainedDeflate = nil
    retainedReporting = nil
  }

  /// Reset one virtqueue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched: no further requests are
  /// executed from it and nothing more is published or notified for it. A
  /// memory transfer retained behind definite pre-transfer backpressure is
  /// dropped without completion exactly as device reset cancels it — no
  /// page ownership moved while the answer was `.wait`, so cancellation
  /// cannot lose memory — while every other queue, the target and actual
  /// page counts, the hint command latch and the poison configuration are
  /// untouched.
  public mutating func resetQueue(_ queue: Queue) throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioBalloonDeviceError.ringResetNotNegotiated
    }
    switch queue {
    case .inflate:
      inflateQueue.reset()
      packedInflateQueue.reset()
      retainedInflate = nil
    case .deflate:
      deflateQueue.reset()
      packedDeflateQueue.reset()
      retainedDeflate = nil
    case .statistics:
      statisticsQueue.reset()
      packedStatisticsQueue.reset()
    case .freePageHinting:
      freePageQueue.reset()
      packedFreePageQueue.reset()
    case .freePageReporting:
      reportingQueue.reset()
      packedReportingQueue.reset()
      retainedReporting = nil
    }
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  public mutating func setTargetPageCount(_ pages: UInt32) {
    if targetPageCount != pages {
      targetPageCount = pages
      state.configurationChanged()
    }
  }

  /// Start a fresh free-page-hinting round. Command IDs zero and one are the
  /// architectural STOP and DONE values and can never start a round.
  public mutating func beginFreePageHintRound(commandID: UInt32) -> Bool {
    guard commandID > VirtioBalloonCommandID.done.rawValue,
      freePageHintCommandID == VirtioBalloonCommandID.stop.rawValue
        || freePageHintCommandID == VirtioBalloonCommandID.done.rawValue
    else { return false }
    freePageHintCommandID = commandID
    state.configurationChanged()
    return true
  }

  public mutating func stopFreePageHintRound(done: Bool) {
    freePageHintCommandID = done
      ? VirtioBalloonCommandID.done.rawValue : VirtioBalloonCommandID.stop.rawValue
    state.configurationChanged()
  }

  public func configurationBytes() -> [UInt8] {
    bytesLE32(targetPageCount) + bytesLE32(actualPageCount)
      + bytesLE32(freePageHintCommandID) + bytesLE32(poisonValue)
  }

  /// Write driver-writable configuration bytes. `actual` may change at any
  /// time; `poison_val` only before DRIVER_OK and only when PAGE_POISON was
  /// negotiated. Other configuration fields are device-owned.
  public mutating func writeConfiguration(at offset: Int, bytes: [UInt8]) {
    for (index, byte) in bytes.enumerated() {
      let field = offset + index
      if field >= 4 && field < 8 {
        var value = actualPageCount
        let shift = UInt32(field - 4) * 8
        value = (value & ~(UInt32(0xff) << shift)) | UInt32(byte) << shift
        actualPageCount = value
      } else if field >= 12 && field < 16,
        state.acceptedFeatures & VirtioBalloonFeature.pagePoison != 0,
        !state.live
      {
        var value = poisonValue
        let shift = UInt32(field - 12) * 8
        value = (value & ~(UInt32(0xff) << shift)) | UInt32(byte) << shift
        poisonValue = value
      }
    }
  }

  /// Validate one inflate or deflate chain shape exactly as the wire format
  /// requires, then gather and decode its page-frame array. Validation
  /// precedes the gather because a chain that cannot be a page array is a
  /// protocol violation regardless of what memory reads would answer.
  private func pageNumbers(
    readableBytes: UInt64, writableBytes: UInt64, inflate: Bool,
    gather: () throws -> [UInt8]
  ) throws -> [UInt32] {
    guard writableBytes == 0 else {
      throw inflate
        ? VirtioBalloonDeviceError.inflateRequestContainsWritableBuffer
        : VirtioBalloonDeviceError.deflateRequestContainsWritableBuffer
    }
    guard readableBytes % 4 == 0, readableBytes <= UInt64(Int.max) else {
      throw VirtioBalloonDeviceError.pageArrayLengthInvalid
    }
    let bytes = try gather()
    var pages: [UInt32] = []
    pages.reserveCapacity(bytes.count / 4)
    for offset in stride(from: 0, to: bytes.count, by: 4) {
      pages.append(le32(bytes[offset..<(offset + 4)]))
    }
    return pages
  }

  private static func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  private static func brokenQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  /// Service one inflateq or deflateq entry. Both queues carry only a
  /// device-readable array of little-endian 32-bit page-frame numbers and are
  /// acknowledged with a used length of zero. Host `.wait` retains the exact
  /// validated array inside the device: no page changes ownership, no used
  /// element is published and no younger request on that queue may pass it.
  /// Device reset is the cancellation point.
  @discardableResult
  public mutating func processInflateOrDeflate(
    _ queue: Queue, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> VirtioBalloonQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard queue == .inflate || queue == .deflate else {
      throw VirtioBalloonDeviceError.invalidQueueIndex
    }
    let inflate = queue == .inflate
    var ring = inflate ? inflateQueue : deflateQueue
    var retained = inflate ? retainedInflate : retainedDeflate
    defer {
      if inflate {
        inflateQueue = ring
        retainedInflate = retained
      } else {
        deflateQueue = ring
        retainedDeflate = retained
      }
    }

    do {
      let chain: VirtioDescriptorChain
      let pages: [UInt32]
      if case .split(let retainedChain, let retainedPages)? = retained {
        chain = retainedChain
        pages = retainedPages
      } else if retained != nil {
        throw VirtioBalloonDeviceError.ringModeNotNegotiated
      } else {
        guard let popped = try ring.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        chain = popped
        pages = try pageNumbers(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes,
          inflate: inflate
        ) { try gatherReadableBytes(popped, memory: memory) }
      }
      let request: RetainedBalloonPages = .split(chain: chain, pages: pages)

      let answer = inflate
        ? backend.inflateBalloon(pages: pages)
        : backend.deflateBalloon(pages: pages)
      switch answer {
      case .wait:
        retained = request
        return .waiting
      case .completed:
        // Completion failure after ownership moved cannot be retried as the
        // same transfer: the memory service already accepted the batch exactly
        // once. The queue is broken rather than reinterpreted later.
        retained = nil
        let interrupt = try ring.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retained = nil
      if !ring.broken { ring = Self.brokenQueue(ring) }
      throw error
    }
  }

  /// Service one inflateq or deflateq entry of a packed ring selected by
  /// feature negotiation. The device-visible memory behavior is exactly the
  /// split-ring behavior above; only availability detection, list metadata
  /// and the one used descriptor's placement are packed-ring operations.
  @discardableResult
  public mutating func processInflateOrDeflatePacked(
    _ queue: Queue, layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> VirtioBalloonQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard queue == .inflate || queue == .deflate else {
      throw VirtioBalloonDeviceError.invalidQueueIndex
    }
    let inflate = queue == .inflate
    var ring = inflate ? packedInflateQueue : packedDeflateQueue
    var retained = inflate ? retainedInflate : retainedDeflate
    defer {
      if inflate {
        packedInflateQueue = ring
        retainedInflate = retained
      } else {
        packedDeflateQueue = ring
        retainedDeflate = retained
      }
    }

    do {
      let chain: PackedVirtqueueChain
      let pages: [UInt32]
      if case .packed(let retainedChain, let retainedPages)? = retained {
        chain = retainedChain
        pages = retainedPages
      } else if retained != nil {
        throw VirtioBalloonDeviceError.ringModeNotNegotiated
      } else {
        guard let popped = try ring.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        chain = popped
        pages = try pageNumbers(
          readableBytes: popped.readableBytes, writableBytes: popped.writableBytes,
          inflate: inflate
        ) { try gatherReadableBytes(popped, memory: memory) }
      }
      let request: RetainedBalloonPages = .packed(chain: chain, pages: pages)

      let answer = inflate
        ? backend.inflateBalloon(pages: pages)
        : backend.deflateBalloon(pages: pages)
      switch answer {
      case .wait:
        retained = request
        return .waiting
      case .completed:
        // As in the split ring, the memory service's acceptance cannot be
        // taken back once ownership moved; publication failure is device
        // corruption, not a retry of the same pages as a younger request.
        retained = nil
        let interrupt = try ring.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retained = nil
      if !ring.broken { ring = Self.brokenQueue(ring) }
      throw error
    }
  }

  private func validateStatisticsShape(readableBytes: UInt64, writableBytes: UInt64) throws {
    guard writableBytes == 0 else {
      throw VirtioBalloonDeviceError.statisticsRequestContainsWritableBuffer
    }
    guard readableBytes % 10 == 0, readableBytes <= UInt64(Int.max) else {
      throw VirtioBalloonDeviceError.statisticsLengthInvalid
    }
  }

  private func statistics(from bytes: [UInt8]) -> [VirtioBalloonStatistic] {
    var statistics: [VirtioBalloonStatistic] = []
    statistics.reserveCapacity(bytes.count / 10)
    for offset in stride(from: 0, to: bytes.count, by: 10) {
      statistics.append(
        VirtioBalloonStatistic(
          tag: le16(bytes[offset..<(offset + 2)]),
          value: le64(bytes[(offset + 2)..<(offset + 10)])))
    }
    return statistics
  }

  /// Consume one statistics buffer. Statistics are ten-byte tag/value entries;
  /// trailing partial bytes are a driver framing error because the driver may
  /// submit only whole entries.
  @discardableResult
  public mutating func processStatistics(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.statisticsQueue != 0 else { return nil }
    guard let chain = try statisticsQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    try validateStatisticsShape(
      readableBytes: chain.readableBytes, writableBytes: chain.writableBytes)
    backend.consumeBalloonStatistics(
      statistics(from: try gatherReadableBytes(chain, memory: memory)))
    return try statisticsQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  /// Consume one packed-ring statistics buffer. The statistics wire format
  /// and the exact framing errors are the split-ring behavior; only
  /// availability detection and the one used descriptor's placement are
  /// packed-ring operations.
  @discardableResult
  public mutating func processStatisticsPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.statisticsQueue != 0 else { return nil }
    guard let chain = try packedStatisticsQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    try validateStatisticsShape(
      readableBytes: chain.readableBytes, writableBytes: chain.writableBytes)
    backend.consumeBalloonStatistics(
      statistics(from: try gatherReadableBytes(chain, memory: memory)))
    return try packedStatisticsQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  private func extents(from segments: [VirtioDescriptorSegment]) throws -> [VirtioBalloonPageExtent] {
    var extents: [VirtioBalloonPageExtent] = []
    for segment in segments where segment.writable {
      guard segment.length != 0, segment.length % 4096 == 0,
        segment.address % 4096 == 0
      else { throw VirtioBalloonDeviceError.freePageBufferInvalid }
      extents.append(VirtioBalloonPageExtent(address: segment.address, length: segment.length))
    }
    return extents
  }

  /// Apply one free-page-hinting chain's wire meaning exactly once. Returns
  /// nothing because the acknowledgement carries no bytes in either format.
  private func serveFreePageHint(
    readableBytes: UInt64, writableBytes: UInt64, segments: [VirtioDescriptorSegment],
    gather: () throws -> [UInt8], backend: any VirtioBalloonBackend
  ) throws {
    if readableBytes != 0 {
      guard readableBytes == 4, writableBytes == 0 else {
        throw VirtioBalloonDeviceError.freePageCommandLengthInvalid
      }
      let bytes = try gather()
      let command = le32(bytes[0..<4])
      if command == VirtioBalloonCommandID.stop.rawValue {
        backend.stopFreePageHinting()
      } else if command == freePageHintCommandID && command > VirtioBalloonCommandID.done.rawValue {
        backend.beginFreePageHinting(commandID: command)
      }
    } else {
      let extents = try extents(from: segments)
      if freePageHintCommandID > VirtioBalloonCommandID.done.rawValue {
        backend.hintFreePages(commandID: freePageHintCommandID, extents: extents)
      }
    }
  }

  /// Service one free_page_vq entry. A four-byte device-readable chain is a
  /// command marker; a writable-only chain is a batch of hinted pages for the
  /// currently active command ID. Pages for a stale command are ignored, as
  /// the specification requires.
  @discardableResult
  public mutating func processFreePageHinting(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.freePageHinting != 0 else { return nil }
    guard let chain = try freePageQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    try serveFreePageHint(
      readableBytes: chain.readableBytes, writableBytes: chain.writableBytes,
      segments: chain.segments, gather: { try gatherReadableBytes(chain, memory: memory) },
      backend: backend)
    return try freePageQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  /// Service one packed-ring free_page_vq entry. The command-marker and
  /// hinted-page wire meanings are exactly the split-ring behavior; only
  /// availability detection and the one used descriptor's placement are
  /// packed-ring operations.
  @discardableResult
  public mutating func processFreePageHintingPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.freePageHinting != 0 else { return nil }
    guard let chain = try packedFreePageQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    try serveFreePageHint(
      readableBytes: chain.readableBytes, writableBytes: chain.writableBytes,
      segments: chain.segments, gather: { try gatherReadableBytes(chain, memory: memory) },
      backend: backend)
    return try packedFreePageQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  /// Service one free-page-reporting entry. The buffers themselves are the
  /// reported memory; acknowledgement is the device's only answer. Host
  /// `.wait` retains the exact extents and poison value of the first attempt,
  /// so later mutation of the uncompleted descriptor memory cannot change
  /// which memory is discarded or how it is filled. Device reset is the
  /// cancellation point.
  @discardableResult
  public mutating func processFreePageReporting(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> VirtioBalloonQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.pageReporting != 0 else { return .idle }
    var ring = reportingQueue
    var retained = retainedReporting
    defer {
      reportingQueue = ring
      retainedReporting = retained
    }

    do {
      let chain: VirtioDescriptorChain
      let extents: [VirtioBalloonPageExtent]
      let poison: UInt32?
      if case .split(let retainedChain, let retainedExtents, let retainedPoison)? = retained {
        chain = retainedChain
        extents = retainedExtents
        poison = retainedPoison
      } else if retained != nil {
        throw VirtioBalloonDeviceError.ringModeNotNegotiated
      } else {
        guard let popped = try ring.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        guard popped.readableBytes == 0 else {
          throw VirtioBalloonDeviceError.reportingRequestContainsReadableBuffer
        }
        let parsed = try self.extents(from: popped.segments)
        guard !parsed.isEmpty else { throw VirtioBalloonDeviceError.reportingExtentInvalid }
        chain = popped
        extents = parsed
        poison = state.acceptedFeatures & VirtioBalloonFeature.pagePoison != 0
          ? poisonValue : nil
      }
      let request: RetainedBalloonReport = .split(
        chain: chain, extents: extents, poisonValue: poison)

      switch backend.reportFreePages(extents, poisonValue: poison) {
      case .wait:
        retained = request
        return .waiting
      case .completed:
        retained = nil
        let interrupt = try ring.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retained = nil
      if !ring.broken { ring = Self.brokenQueue(ring) }
      throw error
    }
  }

  /// Service one free-page-reporting entry of a packed ring selected by
  /// feature negotiation. The exact extent validation, poison capture and
  /// backpressure retention are the split-ring behavior; only availability
  /// detection, list metadata and the one used descriptor's placement are
  /// packed-ring operations.
  @discardableResult
  public mutating func processFreePageReportingPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> VirtioBalloonQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioBalloonDeviceError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioBalloonFeature.pageReporting != 0 else { return .idle }
    var ring = packedReportingQueue
    var retained = retainedReporting
    defer {
      packedReportingQueue = ring
      retainedReporting = retained
    }

    do {
      let chain: PackedVirtqueueChain
      let extents: [VirtioBalloonPageExtent]
      let poison: UInt32?
      if case .packed(let retainedChain, let retainedExtents, let retainedPoison)? = retained {
        chain = retainedChain
        extents = retainedExtents
        poison = retainedPoison
      } else if retained != nil {
        throw VirtioBalloonDeviceError.ringModeNotNegotiated
      } else {
        guard let popped = try ring.pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        guard popped.readableBytes == 0 else {
          throw VirtioBalloonDeviceError.reportingRequestContainsReadableBuffer
        }
        let parsed = try self.extents(from: popped.segments)
        guard !parsed.isEmpty else { throw VirtioBalloonDeviceError.reportingExtentInvalid }
        chain = popped
        extents = parsed
        poison = state.acceptedFeatures & VirtioBalloonFeature.pagePoison != 0
          ? poisonValue : nil
      }
      let request: RetainedBalloonReport = .packed(
        chain: chain, extents: extents, poisonValue: poison)

      switch backend.reportFreePages(extents, poisonValue: poison) {
      case .wait:
        retained = request
        return .waiting
      case .completed:
        retained = nil
        let interrupt = try ring.complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retained = nil
      if !ring.broken { ring = Self.brokenQueue(ring) }
      throw error
    }
  }
}
