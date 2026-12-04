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

/// The host memory-management sink behind the balloon. PFNs in inflate and
/// deflate requests are the protocol's 4 KiB page frame numbers, while hint
/// and reporting extents are guest physical byte addresses.
public protocol VirtioBalloonBackend: Sendable {
  func inflateBalloon(pages: [UInt32])
  func deflateBalloon(pages: [UInt32])
  func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic])
  func beginFreePageHinting(commandID: UInt32)
  func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent])
  func stopFreePageHinting()
  func reportFreePages(_ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?)
}

extension VirtioBalloonBackend {
  public func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic]) {}
  public func beginFreePageHinting(commandID: UInt32) {}
  public func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent]) {}
  public func stopFreePageHinting() {}
  public func reportFreePages(_ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?) {}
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

  public private(set) var targetPageCount: UInt32
  public private(set) var actualPageCount: UInt32
  public private(set) var freePageHintCommandID: UInt32
  public private(set) var poisonValue: UInt32
  public let initialPoisonValue: UInt32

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
    actualPageCount = 0
    freePageHintCommandID = VirtioBalloonCommandID.stop.rawValue
    poisonValue = initialPoisonValue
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

  private func pageNumbers(
    from chain: VirtioDescriptorChain, memory: any VirtioMemory, writableAllowed: Bool
  ) throws -> [UInt32] {
    if writableAllowed {
      guard chain.writableBytes == 0 else {
        throw VirtioBalloonDeviceError.inflateRequestContainsWritableBuffer
      }
    } else {
      guard chain.writableBytes == 0 else {
        throw VirtioBalloonDeviceError.deflateRequestContainsWritableBuffer
      }
    }
    guard chain.readableBytes % 4 == 0, chain.readableBytes <= UInt64(Int.max) else {
      throw VirtioBalloonDeviceError.pageArrayLengthInvalid
    }
    let bytes = try gatherReadableBytes(chain, memory: memory)
    var pages: [UInt32] = []
    pages.reserveCapacity(bytes.count / 4)
    for offset in stride(from: 0, to: bytes.count, by: 4) {
      pages.append(le32(bytes[offset..<(offset + 4)]))
    }
    return pages
  }

  /// Service one inflateq or deflateq entry. Both queues carry only a
  /// device-readable array of little-endian 32-bit page-frame numbers and are
  /// acknowledged with a used length of zero.
  @discardableResult
  public mutating func processInflateOrDeflate(
    _ queue: Queue, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard queue == .inflate || queue == .deflate else {
      throw VirtioBalloonDeviceError.invalidQueueIndex
    }
    if queue == .inflate {
      guard let chain = try inflateQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      let pages = try pageNumbers(from: chain, memory: memory, writableAllowed: true)
      backend.inflateBalloon(pages: pages)
      return try inflateQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
    } else {
      guard let chain = try deflateQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      let pages = try pageNumbers(from: chain, memory: memory, writableAllowed: false)
      backend.deflateBalloon(pages: pages)
      return try deflateQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
    }
  }

  /// Consume one statistics buffer. Statistics are ten-byte tag/value entries;
  /// trailing partial bytes are a driver framing error because the driver may
  /// submit only whole entries.
  @discardableResult
  public mutating func processStatistics(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioBalloonFeature.statisticsQueue != 0 else { return nil }
    guard let chain = try statisticsQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.writableBytes == 0 else {
      throw VirtioBalloonDeviceError.statisticsRequestContainsWritableBuffer
    }
    guard chain.readableBytes % 10 == 0, chain.readableBytes <= UInt64(Int.max) else {
      throw VirtioBalloonDeviceError.statisticsLengthInvalid
    }
    let bytes = try gatherReadableBytes(chain, memory: memory)
    var statistics: [VirtioBalloonStatistic] = []
    statistics.reserveCapacity(bytes.count / 10)
    for offset in stride(from: 0, to: bytes.count, by: 10) {
      statistics.append(
        VirtioBalloonStatistic(
          tag: le16(bytes[offset..<(offset + 2)]),
          value: le64(bytes[(offset + 2)..<(offset + 10)])))
    }
    backend.consumeBalloonStatistics(statistics)
    return try statisticsQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  private func extents(from chain: VirtioDescriptorChain) throws -> [VirtioBalloonPageExtent] {
    var extents: [VirtioBalloonPageExtent] = []
    for segment in chain.segments where segment.writable {
      guard segment.length != 0, segment.length % 4096 == 0,
        segment.address % 4096 == 0
      else { throw VirtioBalloonDeviceError.freePageBufferInvalid }
      extents.append(VirtioBalloonPageExtent(address: segment.address, length: segment.length))
    }
    return extents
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
    guard state.acceptedFeatures & VirtioBalloonFeature.freePageHinting != 0 else { return nil }
    guard let chain = try freePageQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    if chain.readableBytes != 0 {
      guard chain.readableBytes == 4, chain.writableBytes == 0 else {
        throw VirtioBalloonDeviceError.freePageCommandLengthInvalid
      }
      let bytes = try gatherReadableBytes(chain, memory: memory)
      let command = le32(bytes[0..<4])
      if command == VirtioBalloonCommandID.stop.rawValue {
        backend.stopFreePageHinting()
      } else if command == freePageHintCommandID && command > VirtioBalloonCommandID.done.rawValue {
        backend.beginFreePageHinting(commandID: command)
      }
    } else {
      let extents = try extents(from: chain)
      if freePageHintCommandID > VirtioBalloonCommandID.done.rawValue {
        backend.hintFreePages(commandID: freePageHintCommandID, extents: extents)
      }
    }
    return try freePageQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  /// Service one free-page-reporting entry. The buffers themselves are the
  /// reported memory; acknowledgement is the device's only answer.
  @discardableResult
  public mutating func processFreePageReporting(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioBalloonBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioBalloonFeature.pageReporting != 0 else { return nil }
    guard let chain = try reportingQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes == 0 else {
      throw VirtioBalloonDeviceError.reportingRequestContainsReadableBuffer
    }
    let extents = try extents(from: chain)
    guard !extents.isEmpty else { throw VirtioBalloonDeviceError.reportingExtentInvalid }
    let poison = state.acceptedFeatures & VirtioBalloonFeature.pagePoison != 0 ? poisonValue : nil
    backend.reportFreePages(extents, poisonValue: poison)
    return try reportingQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }
}
