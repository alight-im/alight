/// One contiguous byte range named by a virtio descriptor. `writable` is
/// from the device's point of view, exactly as VIRTQ_DESC_F_WRITE is.
public struct VirtioDescriptorSegment: Equatable, Sendable {
  public let address: UInt64
  public let length: UInt64
  public let writable: Bool

  public init(address: UInt64, length: UInt64, writable: Bool) {
    self.address = address
    self.length = length
    self.writable = writable
  }
}

/// A complete descriptor chain popped from a split virtqueue. The segment
/// order is the descriptor order; data-carving rules belong to the device
/// type, not to the queue.
public struct VirtioDescriptorChain: Equatable, Sendable {
  public let head: UInt16
  public let segments: [VirtioDescriptorSegment]
  public let usedIndirectDescriptor: Bool

  public init(head: UInt16, segments: [VirtioDescriptorSegment], usedIndirectDescriptor: Bool) {
    self.head = head
    self.segments = segments
    self.usedIndirectDescriptor = usedIndirectDescriptor
  }

  public var readableBytes: UInt64 {
    segments.reduce(0) { $0 + ($1.writable ? 0 : $1.length) }
  }

  public var writableBytes: UInt64 {
    segments.reduce(0) { $0 + ($1.writable ? $1.length : 0) }
  }
}

public enum SplitVirtqueueError: Error, Equatable, Sendable {
  case queueSizeInvalid
  case invalidDescriptorIndex
  case descriptorFlagsInvalid
  case indirectNotNegotiated
  case indirectDescriptorInvalid
  case nestedIndirectDescriptor
  case descriptorLoop
  case descriptorChainTooLong
  case descriptorChainTooManyBytes
  case descriptorDirectionInvalid
  case availableIndexExceedsQueue
  case usedLengthTooLarge
  case usedBatchInvalid
}

/// The guest-visible placement of one split virtqueue (virtio 1.3 sections
/// 2.7.5 and 2.7.6). Transports program the three base addresses separately.
/// The model validates what is architectural—power-of-two size, alignment
/// and address arithmetic—and leaves pinning and protection to the memory
/// implementation.
public struct SplitVirtqueueLayout: Equatable, Sendable {
  public let queueSize: Int
  public let descriptorTable: UInt64
  public let driverArea: UInt64
  public let deviceArea: UInt64

  public init?(
    queueSize: Int, descriptorTable: UInt64, driverArea: UInt64, deviceArea: UInt64
  ) {
    guard queueSize >= 1, queueSize <= 32_768, queueSize & (queueSize - 1) == 0,
      aligned(descriptorTable, 16), aligned(driverArea, 2), aligned(deviceArea, 4),
      validSpan(descriptorTable, UInt64(queueSize) * 16),
      validSpan(driverArea, 6 + UInt64(queueSize) * 2),
      validSpan(deviceArea, 6 + UInt64(queueSize) * 8)
    else { return nil }
    self.queueSize = queueSize
    self.descriptorTable = descriptorTable
    self.driverArea = driverArea
    self.deviceArea = deviceArea
  }

  public func descriptorAddress(_ index: Int) -> UInt64 {
    descriptorTable + UInt64(index) * 16
  }

  public var availableFlagsAddress: UInt64 { driverArea }
  public var availableIndexAddress: UInt64 { driverArea + 2 }
  public func availableRingAddress(_ index: Int) -> UInt64 {
    driverArea + 4 + UInt64(index % queueSize) * 2
  }
  public var usedEventAddress: UInt64 { driverArea + 4 + UInt64(queueSize) * 2 }

  public var usedFlagsAddress: UInt64 { deviceArea }
  public var usedIndexAddress: UInt64 { deviceArea + 2 }
  public func usedRingAddress(_ index: Int) -> UInt64 {
    deviceArea + 4 + UInt64(index % queueSize) * 8
  }
  public var availableEventAddress: UInt64 { deviceArea + 4 + UInt64(queueSize) * 8 }
}

/// Virtio's wrapping ring event test. This is the same comparison as
/// `vring_need_event`: an event is due when the event index lies in the
/// wrapping interval `(old, new)` of published indices.
@inline(__always) public func virtioNeedEvent(event: UInt16, new: UInt16, old: UInt16) -> Bool {
  new &- event &- 1 < new &- old
}

/// A device-side split virtqueue. It consumes available entries in index
/// order, validates descriptor chains exactly once when they are popped, and
/// publishes used entries in completion order. Queue implementations for
/// devices may hold several of these; the type itself has no policy about
/// which queue belongs to which device feature.
public struct SplitVirtqueue: Equatable, Sendable {
  /// The next available index the device will consume, modulo 2^16.
  public private(set) var nextAvailableIndex: UInt16
  /// The next used index the device will publish, modulo 2^16.
  public private(set) var nextUsedIndex: UInt16
  /// A protocol violation makes the queue unusable until device reset. The
  /// virtio specification leaves the resulting hardware behavior loose; a
  /// reference implementation exposes the violation deterministically.
  public private(set) var broken: Bool

  public init() {
    nextAvailableIndex = 0
    nextUsedIndex = 0
    broken = false
  }

  public init(nextAvailableIndex: UInt16, nextUsedIndex: UInt16, broken: Bool = false) {
    self.nextAvailableIndex = nextAvailableIndex
    self.nextUsedIndex = nextUsedIndex
    self.broken = broken
  }

  public mutating func reset() {
    nextAvailableIndex = 0
    nextUsedIndex = 0
    broken = false
  }

  private struct Descriptor {
    var address: UInt64
    var length: UInt32
    var flags: UInt16
    var next: UInt16
  }

  private func descriptor(
    at address: UInt64, memory: any VirtioMemory
  ) throws -> Descriptor {
    let bytes = try memory.readBytes(at: address, count: 16)
    return Descriptor(
      address: le64(bytes[0..<8]), length: le32(bytes[8..<12]),
      flags: le16(bytes[12..<14]), next: le16(bytes[14..<16]))
  }

  private func appendDataDescriptor(
    _ descriptor: Descriptor, writableSeen: inout Bool, totalBytes: inout UInt64,
    segments: inout [VirtioDescriptorSegment]
  ) throws {
    guard validSpan(descriptor.address, UInt64(descriptor.length)) else {
      throw SplitVirtqueueError.indirectDescriptorInvalid
    }
    totalBytes += UInt64(descriptor.length)
    guard totalBytes <= UInt64(1) << 32 else {
      throw SplitVirtqueueError.descriptorChainTooManyBytes
    }
    let writable = descriptor.flags & 0x2 != 0
    guard !(writableSeen && !writable) else {
      throw SplitVirtqueueError.descriptorDirectionInvalid
    }
    writableSeen = writable
    segments.append(
      VirtioDescriptorSegment(
        address: descriptor.address, length: UInt64(descriptor.length), writable: writable))
  }

  /// Append the one chain stored in an indirect table. Entries are linked
  /// by their `next` fields; table entries after the terminating descriptor
  /// are unused space, not additional chains. VIRTIO_F_IN_ORDER makes the
  /// linked indices sequential, but does not change the termination rule.
  private func appendIndirectChain(
    tableAddress: UInt64, tableLength: UInt32, memory: any VirtioMemory,
    features: UInt64, remainingDescriptors: inout Int,
    writableSeen: inout Bool, totalBytes: inout UInt64,
    into segments: inout [VirtioDescriptorSegment]
  ) throws {
    guard tableLength != 0, tableLength % 16 == 0,
      validSpan(tableAddress, UInt64(tableLength)),
      UInt64(tableLength / 16) <= UInt64(Int.max)
    else { throw SplitVirtqueueError.indirectDescriptorInvalid }

    let count = Int(tableLength / 16)
    var index = 0
    while true {
      guard remainingDescriptors > 0 else {
        throw SplitVirtqueueError.descriptorChainTooLong
      }
      guard index < count else { throw SplitVirtqueueError.invalidDescriptorIndex }
      let descriptor = try self.descriptor(
        at: tableAddress + UInt64(index) * 16, memory: memory)
      guard descriptor.flags & ~UInt16(0x3) == 0 else {
        if descriptor.flags & 0x4 != 0 { throw SplitVirtqueueError.nestedIndirectDescriptor }
        throw SplitVirtqueueError.descriptorFlagsInvalid
      }
      remainingDescriptors -= 1
      try appendDataDescriptor(
        descriptor, writableSeen: &writableSeen, totalBytes: &totalBytes,
        segments: &segments)
      if descriptor.flags & 0x1 == 0 { return }
      if features & VirtioFeature.inOrder != 0 {
        guard Int(descriptor.next) == index + 1 else {
          throw SplitVirtqueueError.invalidDescriptorIndex
        }
      }
      index = Int(descriptor.next)
    }
  }

  /// Parse one chain under the split-ring framing rules. Zero or more
  /// ordinary descriptors may be followed by one indirect-table descriptor;
  /// the controlling descriptor's WRITE bit is ignored and it contributes no
  /// payload bytes. The queue-size limit counts every payload descriptor in
  /// the combined chain, including those in the indirect table.
  private func parseChain(
    head: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    features: UInt64
  ) throws -> (segments: [VirtioDescriptorSegment], indirect: Bool) {
    var segments: [VirtioDescriptorSegment] = []
    var remainingDescriptors = layout.queueSize
    var writableSeen = false
    var totalBytes: UInt64 = 0
    var index = head

    while true {
      guard remainingDescriptors > 0 else {
        throw SplitVirtqueueError.descriptorChainTooLong
      }
      guard index >= 0 && index < layout.queueSize else {
        throw SplitVirtqueueError.invalidDescriptorIndex
      }
      let descriptor = try self.descriptor(at: layout.descriptorAddress(index), memory: memory)
      guard descriptor.flags & ~UInt16(0x7) == 0 else {
        throw SplitVirtqueueError.descriptorFlagsInvalid
      }
      remainingDescriptors -= 1

      if descriptor.flags & 0x4 != 0 {
        guard features & VirtioFeature.ringIndirectDescriptor != 0 else {
          throw SplitVirtqueueError.indirectNotNegotiated
        }
        guard descriptor.flags & 0x1 == 0 else {
          throw SplitVirtqueueError.indirectDescriptorInvalid
        }
        try appendIndirectChain(
          tableAddress: descriptor.address, tableLength: descriptor.length,
          memory: memory, features: features,
          remainingDescriptors: &remainingDescriptors,
          writableSeen: &writableSeen, totalBytes: &totalBytes, into: &segments)
        return (segments, true)
      }

      try appendDataDescriptor(
        descriptor, writableSeen: &writableSeen, totalBytes: &totalBytes,
        segments: &segments)
      if descriptor.flags & 0x1 == 0 { return (segments, false) }
      if features & VirtioFeature.inOrder != 0 {
        let expected = index == layout.queueSize - 1 ? 0 : index + 1
        guard Int(descriptor.next) == expected else {
          throw SplitVirtqueueError.invalidDescriptorIndex
        }
      }
      index = Int(descriptor.next)
    }
  }

  /// Pop one available chain. Returns nil when the driver has published no
  /// new available index. A throwing pop leaves `nextAvailableIndex` untouched
  /// and marks the queue broken: the invalid chain remains observable for
  /// diagnostics and cannot be reinterpreted as a different request later.
  public mutating func pop(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> VirtioDescriptorChain? {
    guard !broken else { throw SplitVirtqueueError.descriptorLoop }
    let available = try memory.readUInt16(at: layout.availableIndexAddress)
    guard available != nextAvailableIndex else { return nil }
    let outstanding = available &- nextAvailableIndex
    guard outstanding <= UInt16(layout.queueSize) else {
      broken = true
      throw SplitVirtqueueError.availableIndexExceedsQueue
    }

    let ringSlot = Int(nextAvailableIndex) % layout.queueSize
    let head = Int(try memory.readUInt16(at: layout.availableRingAddress(ringSlot)))
    guard head < layout.queueSize else {
      broken = true
      throw SplitVirtqueueError.invalidDescriptorIndex
    }

    do {
      let chain = try parseChain(
        head: head, layout: layout, memory: memory, features: features)
      nextAvailableIndex &+= 1
      return VirtioDescriptorChain(
        head: UInt16(head), segments: chain.segments,
        usedIndirectDescriptor: chain.indirect)
    } catch {
      broken = true
      throw error
    }
  }

  /// Publish a batch of used-ring entries atomically at the ring's index:
  /// every entry is in memory before the used index moves, so a driver never
  /// observes a proper prefix as completed work. A thrown error always means
  /// the index never moved; once the batch is published the answer is at
  /// worst a conservative interrupt, never a post-publication failure. This
  /// is required where one device operation consumes several buffers, most
  /// visibly mergeable virtio-net receive packets.
  @discardableResult
  public mutating func completeAll(
    _ completions: [(chain: VirtioDescriptorChain, bytesWritten: UInt64)],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    guard !completions.isEmpty, completions.count <= layout.queueSize else {
      throw SplitVirtqueueError.usedBatchInvalid
    }
    for completion in completions where completion.bytesWritten > UInt64(UInt32.max) {
      throw SplitVirtqueueError.usedLengthTooLarge
    }
    let oldIndex = nextUsedIndex
    var newIndex = oldIndex
    for _ in completions { newIndex &+= 1 }
    // Interrupt evidence is fallible memory. Read it once before the first
    // publication write so a permanently unreadable ring control byte fails
    // while the batch is still unpublished and retryable. The answering read
    // nevertheless happens after the used index moves, as virtio's event
    // suppression race requires; if that read fails the publication has
    // already happened, so the only ownership-exact answer is the conservative
    // interrupt rather than an error a caller could mistake for unpublished
    // work. Spurious interrupts are always permitted.
    _ = try interruptNeeded(
      newIndex: newIndex, oldIndex: oldIndex, layout: layout,
      memory: memory, features: features)
    var elementIndex = oldIndex
    for completion in completions {
      let element = bytesLE32(UInt32(completion.chain.head))
        + bytesLE32(UInt32(completion.bytesWritten))
      try memory.writeBytes(at: layout.usedRingAddress(Int(elementIndex)), bytes: element)
      elementIndex &+= 1
    }
    try memory.writeUInt16(at: layout.usedIndexAddress, value: newIndex)
    nextUsedIndex = newIndex
    do {
      return try interruptNeeded(
        newIndex: newIndex, oldIndex: oldIndex, layout: layout,
        memory: memory, features: features)
    } catch {
      return true
    }
  }

  /// Publish a used-ring entry for a popped chain and answer whether the
  /// driver must be interrupted for it. `bytesWritten` is the virtio used
  /// length: the number of bytes the device wrote into writable descriptors,
  /// not the number it consumed from readable ones.
  @discardableResult
  public mutating func complete(
    _ chain: VirtioDescriptorChain, bytesWritten: UInt64,
    layout: SplitVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    try completeAll(
      [(chain: chain, bytesWritten: bytesWritten)], layout: layout,
      memory: memory, features: features)
  }

  /// Whether publication of `newIndex` requires an interrupt under the
  /// negotiated event-suppression rules.
  public func interruptNeeded(
    newIndex: UInt16, oldIndex: UInt16,
    layout: SplitVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    if features & VirtioFeature.ringEventIndex != 0 {
      let event = try memory.readUInt16(at: layout.usedEventAddress)
      return virtioNeedEvent(event: event, new: newIndex, old: oldIndex)
    }
    let flags = try memory.readUInt16(at: layout.availableFlagsAddress)
    return flags & 1 == 0
  }

  /// Whether the device needs another available-buffer notification after
  /// publishing `newIndex` as its latest consumed index. Devices that poll
  /// their queues use the symmetric suppression contract in the used ring.
  public func driverNotificationNeeded(
    newIndex: UInt16, oldIndex: UInt16,
    layout: SplitVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    if features & VirtioFeature.ringEventIndex != 0 {
      let event = try memory.readUInt16(at: layout.availableEventAddress)
      return virtioNeedEvent(event: event, new: newIndex, old: oldIndex)
    }
    let flags = try memory.readUInt16(at: layout.usedFlagsAddress)
    return flags & 1 == 0
  }
}
