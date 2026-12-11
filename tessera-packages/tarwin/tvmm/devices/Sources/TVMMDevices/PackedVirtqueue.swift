/// Packed-ring descriptor flag bits (virtio 1.3 section 2.8.1). The two
/// high bits are not ordinary capability bits: their values are relative to
/// the wrap counter of the pass in which the descriptor is meaningful.
public enum VirtioPackedDescriptorFlag {
  public static let next: UInt16 = 1 << 0
  public static let write: UInt16 = 1 << 1
  public static let indirect: UInt16 = 1 << 2
  public static let available: UInt16 = 1 << 7
  public static let used: UInt16 = 1 << 15
}

/// Values in the two low bits of a packed-ring event-suppression structure.
public enum VirtioPackedEventFlag {
  public static let enable: UInt16 = 0
  public static let disable: UInt16 = 1
  public static let descriptor: UInt16 = 2
}

public enum PackedVirtqueueError: Error, Equatable, Sendable {
  case queueBroken
  case descriptorFlagsInvalid
  case indirectNotNegotiated
  case indirectDescriptorInvalid
  case descriptorChainTooLong
  case descriptorChainTooManyBytes
  case descriptorDirectionInvalid
  case chainTruncated
  case completionInvalid
  case usedLengthTooLarge
}

/// A complete buffer list popped from a packed virtqueue. `bufferID` is the
/// driver-chosen identifier from the last direct descriptor, or from the
/// controlling descriptor of an indirect list. `ringIndex` and
/// `ringDescriptorCount` identify the main-ring entries occupied by the
/// list; they are completion metadata rather than payload descriptor links.
public struct PackedVirtqueueChain: Equatable, Sendable {
  public let bufferID: UInt16
  public let ringIndex: Int
  public let ringDescriptorCount: Int
  public let wrapCounter: Bool
  public let segments: [VirtioDescriptorSegment]
  public let usedIndirectDescriptor: Bool

  public init(
    bufferID: UInt16, ringIndex: Int, ringDescriptorCount: Int,
    wrapCounter: Bool, segments: [VirtioDescriptorSegment],
    usedIndirectDescriptor: Bool
  ) {
    self.bufferID = bufferID
    self.ringIndex = ringIndex
    self.ringDescriptorCount = ringDescriptorCount
    self.wrapCounter = wrapCounter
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

/// The guest-visible placement of one packed virtqueue (virtio 1.3 section
/// 2.8.2). Unlike a split ring, a packed ring's size is not required to be
/// a power of two, although it still may not exceed 2^15 entries. Each of
/// the two event-suppression areas is exactly four bytes and four-byte
/// aligned.
public struct PackedVirtqueueLayout: Equatable, Sendable {
  public let queueSize: Int
  public let descriptorRing: UInt64
  public let driverArea: UInt64
  public let deviceArea: UInt64

  public init?(
    queueSize: Int, descriptorRing: UInt64, driverArea: UInt64,
    deviceArea: UInt64
  ) {
    guard queueSize >= 1, queueSize <= 32_768,
      aligned(descriptorRing, 16), aligned(driverArea, 4), aligned(deviceArea, 4),
      validSpan(descriptorRing, UInt64(queueSize) * 16),
      validSpan(driverArea, 4), validSpan(deviceArea, 4)
    else { return nil }
    self.queueSize = queueSize
    self.descriptorRing = descriptorRing
    self.driverArea = driverArea
    self.deviceArea = deviceArea
  }

  public func descriptorAddress(_ index: Int) -> UInt64 {
    descriptorRing + UInt64(index % queueSize) * 16
  }

  public var driverEventOffsetAddress: UInt64 { driverArea }
  public var driverEventFlagsAddress: UInt64 { driverArea + 2 }
  public var deviceEventOffsetAddress: UInt64 { deviceArea }
  public var deviceEventFlagsAddress: UInt64 { deviceArea + 2 }
}

/// A device-side packed virtqueue. The model consumes buffers in ring order,
/// tracks the one-bit driver-pass wrap counter, validates a complete list
/// before exposing it to a device model, and publishes the single used
/// descriptor required by the packed-ring format.
///
/// Packed rings deliberately have no available or used index. Availability
/// is detected from the AVAIL and USED bits at the device's current input
/// position. A descriptor that does not have the exact polarity of the
/// current pass is simply not new work; it may be an uninitialised entry or
/// an entry from an older pass. Once the exact availability polarity is
/// observed, the remainder of the list is validated strictly because the
/// driver is required to have written it before exposing the first
/// descriptor.
public struct PackedVirtqueue: Equatable, Sendable {
  /// The next main-ring entry the device will examine for new work.
  public private(set) var nextAvailableIndex: Int
  /// The driver-pass wrap counter for `nextAvailableIndex`. It starts set
  /// and toggles whenever the input position moves from the last ring entry
  /// to entry zero.
  public private(set) var availableWrapCounter: Bool
  /// A protocol violation makes the queue unusable until device reset. The
  /// virtio specification leaves the resulting hardware behavior loose; a
  /// reference implementation exposes the violation deterministically.
  public private(set) var broken: Bool

  public init() {
    nextAvailableIndex = 0
    availableWrapCounter = true
    broken = false
  }

  public init(
    nextAvailableIndex: Int, availableWrapCounter: Bool, broken: Bool = false
  ) {
    self.nextAvailableIndex = nextAvailableIndex
    self.availableWrapCounter = availableWrapCounter
    self.broken = broken
  }

  public mutating func reset() {
    nextAvailableIndex = 0
    availableWrapCounter = true
    broken = false
  }

  private struct Descriptor {
    var address: UInt64
    var length: UInt32
    var id: UInt16
    var flags: UInt16
  }

  private func descriptor(
    at address: UInt64, memory: any VirtioMemory
  ) throws -> Descriptor {
    let bytes = try memory.readBytes(at: address, count: 16)
    return Descriptor(
      address: le64(bytes[0..<8]), length: le32(bytes[8..<12]),
      id: le16(bytes[12..<14]), flags: le16(bytes[14..<16]))
  }

  @inline(__always)
  private func availabilityMatches(_ flags: UInt16, wrap: Bool) -> Bool {
    let available = flags & VirtioPackedDescriptorFlag.available != 0
    let used = flags & VirtioPackedDescriptorFlag.used != 0
    return available == wrap && used != wrap
  }

  @inline(__always)
  private func advance(
    position: inout Int, wrap: inout Bool, queueSize: Int
  ) {
    position += 1
    if position == queueSize {
      position = 0
      wrap.toggle()
    }
  }

  private func appendDataDescriptor(
    _ descriptor: Descriptor, writableSeen: inout Bool, totalBytes: inout UInt64,
    segments: inout [VirtioDescriptorSegment]
  ) throws {
    guard validSpan(descriptor.address, UInt64(descriptor.length)) else {
      throw PackedVirtqueueError.indirectDescriptorInvalid
    }
    let length = UInt64(descriptor.length)
    guard length <= UInt64.max - totalBytes else {
      throw PackedVirtqueueError.descriptorChainTooManyBytes
    }
    totalBytes += length
    guard totalBytes <= UInt64(1) << 32 else {
      throw PackedVirtqueueError.descriptorChainTooManyBytes
    }
    let writable = descriptor.flags & VirtioPackedDescriptorFlag.write != 0
    guard !(writableSeen && !writable) else {
      throw PackedVirtqueueError.descriptorDirectionInvalid
    }
    writableSeen = writable
    segments.append(
      VirtioDescriptorSegment(
        address: descriptor.address, length: length, writable: writable))
  }

  /// Append all payload entries in a packed indirect table. Unlike split
  /// indirect entries, packed indirect entries are positional: the table
  /// length is the list length, NEXT and INDIRECT are reserved and ignored,
  /// and only WRITE affects the device-visible segment list.
  private func appendIndirectTable(
    tableAddress: UInt64, tableLength: UInt32, memory: any VirtioMemory,
    maximumDescriptors: Int,
    writableSeen: inout Bool, totalBytes: inout UInt64,
    into segments: inout [VirtioDescriptorSegment]
  ) throws {
    guard tableLength != 0, tableLength % 16 == 0,
      validSpan(tableAddress, UInt64(tableLength)),
      UInt64(tableLength / 16) <= UInt64(Int.max)
    else { throw PackedVirtqueueError.indirectDescriptorInvalid }

    let count = Int(tableLength / 16)
    guard count <= maximumDescriptors else {
      throw PackedVirtqueueError.descriptorChainTooLong
    }
    for index in 0..<count {
      let entry = try descriptor(
        at: tableAddress + UInt64(index) * 16, memory: memory)
      try appendDataDescriptor(
        entry, writableSeen: &writableSeen, totalBytes: &totalBytes,
        segments: &segments)
    }
  }

  /// Pop one available packed-ring buffer list. Returns nil when the entry
  /// at the input frontier does not have the exact availability polarity of
  /// the current pass. A throwing pop after that polarity has been observed
  /// leaves the input position untouched and marks the queue broken.
  public mutating func pop(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> PackedVirtqueueChain? {
    guard !broken else { throw PackedVirtqueueError.queueBroken }
    guard nextAvailableIndex >= 0, nextAvailableIndex < layout.queueSize else {
      broken = true
      throw PackedVirtqueueError.queueBroken
    }

    let startIndex = nextAvailableIndex
    let startWrap = availableWrapCounter
    let first = try descriptor(
      at: layout.descriptorAddress(startIndex), memory: memory)
    guard availabilityMatches(first.flags, wrap: startWrap) else { return nil }

    do {
      let chain = try parseChain(
        first: first, startIndex: startIndex, startWrap: startWrap,
        layout: layout, memory: memory, features: features)
      var position = startIndex
      var wrap = startWrap
      for _ in 0..<chain.ringDescriptorCount {
        advance(position: &position, wrap: &wrap, queueSize: layout.queueSize)
      }
      nextAvailableIndex = position
      availableWrapCounter = wrap
      return chain
    } catch {
      broken = true
      throw error
    }
  }

  private func parseChain(
    first: Descriptor, startIndex: Int, startWrap: Bool,
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> PackedVirtqueueChain {
    var segments: [VirtioDescriptorSegment] = []
    var writableSeen = false
    var totalBytes: UInt64 = 0
    let structuralBits = VirtioPackedDescriptorFlag.next
      | VirtioPackedDescriptorFlag.write | VirtioPackedDescriptorFlag.indirect
    let availabilityBits = VirtioPackedDescriptorFlag.available
      | VirtioPackedDescriptorFlag.used

    if first.flags & VirtioPackedDescriptorFlag.indirect != 0 {
      guard features & VirtioFeature.ringIndirectDescriptor != 0 else {
        throw PackedVirtqueueError.indirectNotNegotiated
      }
      guard first.flags & VirtioPackedDescriptorFlag.next == 0,
        first.flags & ~(structuralBits | availabilityBits) == 0
      else { throw PackedVirtqueueError.descriptorFlagsInvalid }
      try appendIndirectTable(
        tableAddress: first.address, tableLength: first.length,
        memory: memory, maximumDescriptors: layout.queueSize,
        writableSeen: &writableSeen, totalBytes: &totalBytes,
        into: &segments)
      return PackedVirtqueueChain(
        bufferID: first.id, ringIndex: startIndex, ringDescriptorCount: 1,
        wrapCounter: startWrap, segments: segments,
        usedIndirectDescriptor: true)
    }

    var descriptor = first
    var position = startIndex
    var wrap = startWrap
    var ringCount = 0
    while true {
      guard ringCount < layout.queueSize else {
        throw PackedVirtqueueError.descriptorChainTooLong
      }
      guard availabilityMatches(descriptor.flags, wrap: wrap) else {
        throw PackedVirtqueueError.chainTruncated
      }
      guard descriptor.flags & ~(structuralBits | availabilityBits) == 0,
        descriptor.flags & VirtioPackedDescriptorFlag.indirect == 0
      else { throw PackedVirtqueueError.descriptorFlagsInvalid }

      ringCount += 1
      let isLast = descriptor.flags & VirtioPackedDescriptorFlag.next == 0
      try appendDataDescriptor(
        descriptor, writableSeen: &writableSeen, totalBytes: &totalBytes,
        segments: &segments)
      if isLast {
        return PackedVirtqueueChain(
          bufferID: descriptor.id, ringIndex: startIndex,
          ringDescriptorCount: ringCount, wrapCounter: startWrap,
          segments: segments, usedIndirectDescriptor: false)
      }
      guard ringCount < layout.queueSize else {
        throw PackedVirtqueueError.descriptorChainTooLong
      }

      advance(position: &position, wrap: &wrap, queueSize: layout.queueSize)
      descriptor = try self.descriptor(
        at: layout.descriptorAddress(position), memory: memory)
    }
  }

  private static func validateCompletion(
    _ chain: PackedVirtqueueChain, bytesWritten: UInt64, queueSize: Int
  ) throws {
    guard chain.ringIndex >= 0, chain.ringIndex < queueSize,
      chain.ringDescriptorCount >= 1, chain.ringDescriptorCount <= queueSize
    else { throw PackedVirtqueueError.completionInvalid }
    guard bytesWritten <= UInt64(UInt32.max) else {
      throw PackedVirtqueueError.usedLengthTooLarge
    }
  }

  private static func usedDescriptorBytes(
    for chain: PackedVirtqueueChain, bytesWritten: UInt64
  ) -> [UInt8] {
    var flags = chain.wrapCounter
      ? VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
      : 0
    var length: UInt32 = 0
    if bytesWritten != 0 {
      flags |= VirtioPackedDescriptorFlag.write
      length = UInt32(bytesWritten)
    }
    return bytesLE64(0) + bytesLE32(length)
      + bytesLE16(chain.bufferID) + bytesLE16(flags)
  }

  /// Publish the single used descriptor for a popped packed-ring list. The
  /// write overwrites the first main-ring descriptor occupied by the list,
  /// carries the buffer identifier of its last direct descriptor (or of the
  /// controlling indirect descriptor), and sets AVAIL and USED to the same
  /// pass polarity. With no written bytes WRITE is clear and the length is
  /// zero; with written bytes WRITE is set and the length is exact.
  ///
  /// The whole descriptor is written by one memory operation because the
  /// memory contract makes that write atomic. Interrupt evidence is read
  /// once before publication so permanent evidence failures leave the chain
  /// retryable, then read again after publication as virtio's suppression
  /// race requires. A post-publication evidence failure is answered with a
  /// conservative interrupt rather than an error.
  @discardableResult
  public mutating func complete(
    _ chain: PackedVirtqueueChain, bytesWritten: UInt64,
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    try Self.validateCompletion(
      chain, bytesWritten: bytesWritten, queueSize: layout.queueSize)

    _ = try interruptNeeded(
      for: chain, layout: layout, memory: memory, features: features)
    try memory.writeBytes(
      at: layout.descriptorAddress(chain.ringIndex),
      bytes: Self.usedDescriptorBytes(for: chain, bytesWritten: bytesWritten))

    do {
      return try interruptNeeded(
        for: chain, layout: layout, memory: memory, features: features)
    } catch {
      return true
    }
  }

  /// Publish the used descriptors of one logical multi-buffer completion.
  /// Packed rings have no used index whose single update can make a group
  /// visible atomically. Because every list in `completions` belongs to the
  /// same logical completion, later lists are written before the first one:
  /// once the driver observes the first list's used polarity, every list of
  /// the group is already complete. This ordering inside one completion does
  /// not reorder completions of separate packets or requests.
  ///
  /// Interrupt evidence follows the same suppression race rule as a single
  /// completion: evidence is read once before publication so a permanent
  /// failure leaves the group unpublished, then again afterwards; a
  /// post-publication evidence failure produces a conservative interrupt.
  @discardableResult
  public mutating func completeAll(
    _ completions: [(chain: PackedVirtqueueChain, bytesWritten: UInt64)],
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    guard !completions.isEmpty else { throw PackedVirtqueueError.completionInvalid }
    for completion in completions {
      try Self.validateCompletion(
        completion.chain, bytesWritten: completion.bytesWritten,
        queueSize: layout.queueSize)
    }
    for completion in completions {
      _ = try interruptNeeded(
        for: completion.chain, layout: layout, memory: memory, features: features)
    }

    for completion in completions.reversed() {
      try memory.writeBytes(
        at: layout.descriptorAddress(completion.chain.ringIndex),
        bytes: Self.usedDescriptorBytes(
          for: completion.chain, bytesWritten: completion.bytesWritten))
    }

    var needed = false
    for completion in completions {
      do {
        if try interruptNeeded(
          for: completion.chain, layout: layout, memory: memory, features: features)
        { needed = true }
      } catch {
        return true
      }
    }
    return needed
  }

  private func eventSuppression(
    at address: UInt64, memory: any VirtioMemory
  ) throws -> (offset: Int, wrap: Bool, flags: UInt16) {
    let rawOffset = try memory.readUInt16(at: address)
    let rawFlags = try memory.readUInt16(at: address + 2)
    return (
      offset: Int(rawOffset & 0x7fff), wrap: rawOffset & 0x8000 != 0,
      flags: rawFlags & 0x3)
  }

  private func eventNeeded(
    event: (offset: Int, wrap: Bool, flags: UInt16), position: Int, wrap: Bool,
    features: UInt64
  ) -> Bool {
    switch event.flags {
    case VirtioPackedEventFlag.enable:
      return true
    case VirtioPackedEventFlag.disable:
      return false
    case VirtioPackedEventFlag.descriptor:
      guard features & VirtioFeature.ringEventIndex != 0 else { return true }
      return event.offset == position && event.wrap == wrap
    default:
      // Value three is reserved. Interrupting/notifying conservatively is
      // always permitted and preserves forward compatibility.
      return true
    }
  }

  /// Whether publication of `chain` requires a driver interrupt under the
  /// packed-ring event-suppression structure in the driver area.
  public func interruptNeeded(
    for chain: PackedVirtqueueChain,
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    let event = try eventSuppression(at: layout.driverArea, memory: memory)
    return eventNeeded(
      event: event, position: chain.ringIndex, wrap: chain.wrapCounter,
      features: features)
  }

  /// Whether publication of any descriptor position in one logical or
  /// coalesced completion group requires a driver interrupt. Descriptor
  /// event mode is positional in a packed ring: the union is exact because
  /// the driver asked for an event when any one of these positions became
  /// used, not merely when the group's last position did.
  public func interruptNeeded(
    forAny positions: [(position: Int, wrap: Bool)],
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    let event = try eventSuppression(at: layout.driverArea, memory: memory)
    return positions.contains {
      eventNeeded(
        event: event, position: $0.position, wrap: $0.wrap, features: features)
    }
  }

  /// Whether the driver needed to notify the device when `chain` first
  /// became available, under the suppression state most recently written by
  /// the device into the device area. Device implementations that poll can
  /// use this symmetrically when deciding whether polling is still required.
  public func driverNotificationNeeded(
    for chain: PackedVirtqueueChain,
    layout: PackedVirtqueueLayout, memory: any VirtioMemory, features: UInt64
  ) throws -> Bool {
    let event = try eventSuppression(at: layout.deviceArea, memory: memory)
    return eventNeeded(
      event: event, position: chain.ringIndex, wrap: chain.wrapCounter,
      features: features)
  }

  /// Encode an event-suppression structure. `offset` is a descriptor index
  /// in the low fifteen bits and `wrap` is its pass bit. The two low bits of
  /// `flags` select enable, disable, or descriptor-event mode; all other
  /// bits are zero in a conforming structure.
  public static func eventSuppressionBytes(
    offset: UInt16, wrap: Bool, flags: UInt16
  ) -> [UInt8] {
    bytesLE16((offset & 0x7fff) | (wrap ? 0x8000 : 0)) + bytesLE16(flags & 0x3)
  }
}
