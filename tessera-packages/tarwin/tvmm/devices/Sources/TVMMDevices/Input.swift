/// virtio-input device model (virtio 1.3 section 5.8). One instance is one
/// evdev-like keyboard, pointer, tablet or touch device; event semantics stay
/// with the backend because the virtio contract transports Linux input events.
public struct VirtioInputEvent: Equatable, Sendable {
  public var type: UInt16
  public var code: UInt16
  public var value: UInt32

  public init(type: UInt16, code: UInt16, value: UInt32) {
    self.type = type; self.code = code; self.value = value
  }

  public var bytes: [UInt8] { bytesLE16(type) + bytesLE16(code) + bytesLE32(value) }

  public init?(bytes: [UInt8]) {
    guard bytes.count == 8 else { return nil }
    type = le16(bytes[0..<2]); code = le16(bytes[2..<4]); value = le32(bytes[4..<8])
  }
}

public struct VirtioInputDeviceIDs: Equatable, Sendable {
  public var bustype: UInt16; public var vendor: UInt16
  public var product: UInt16; public var version: UInt16
  public init(bustype: UInt16, vendor: UInt16, product: UInt16, version: UInt16) {
    self.bustype = bustype; self.vendor = vendor; self.product = product; self.version = version
  }
  public var bytes: [UInt8] { bytesLE16(bustype) + bytesLE16(vendor) + bytesLE16(product) + bytesLE16(version) }
}

public struct VirtioInputAbsoluteInfo: Equatable, Sendable {
  public var min: UInt32; public var max: UInt32; public var fuzz: UInt32
  public var flat: UInt32; public var resolution: UInt32
  public init(min: UInt32, max: UInt32, fuzz: UInt32, flat: UInt32, resolution: UInt32) {
    self.min = min; self.max = max; self.fuzz = fuzz; self.flat = flat; self.resolution = resolution
  }
  public var bytes: [UInt8] {
    bytesLE32(min) + bytesLE32(max) + bytesLE32(fuzz) + bytesLE32(flat) + bytesLE32(resolution)
  }
}

/// Static device identity and supported-event bitmaps. Bitmaps follow evdev:
/// bit N is byte N/8 bit N%8. Properties and every supported event type's
/// bitmap are the configuration union's full 128 bytes; their exposed size is
/// trimmed after the final nonzero byte, so an all-zero bitmap is unsupported.
public struct VirtioInputDescription: Equatable, Sendable {
  public var name: [UInt8]
  public var serial: [UInt8]
  public var ids: VirtioInputDeviceIDs
  public var properties: [UInt8]
  public var eventBits: [UInt8: [UInt8]]
  public var absoluteAxes: [UInt8: VirtioInputAbsoluteInfo]

  public init?(
    name: [UInt8], serial: [UInt8] = [], ids: VirtioInputDeviceIDs,
    properties: [UInt8], eventBits: [UInt8: [UInt8]] = [:],
    absoluteAxes: [UInt8: VirtioInputAbsoluteInfo] = [:]
  ) {
    guard name.count <= 128, serial.count <= 128, properties.count == 128,
      eventBits.values.allSatisfy({ $0.count == 128 })
    else { return nil }
    self.name = name; self.serial = serial; self.ids = ids
    self.properties = properties; self.eventBits = eventBits; self.absoluteAxes = absoluteAxes
  }
}

public enum VirtioInputError: Error, Equatable, Sendable {
  case eventBufferHasReadableBytes
  case statusBufferHasWritableBytes
  case statusEventMalformed
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// How one host input service answers a complete status batch. Acceptance is
/// atomic: every event was consumed exactly once. Wait means none was consumed
/// and the device retains both the queue chain and the parsed batch unchanged.
public protocol VirtioInputBackend: Sendable {
  func acceptInputStatusEvents(_ events: [VirtioInputEvent]) -> Bool
}

public enum VirtioInputQueueResult: Equatable, Sendable {
  /// No available buffer, no input event or no complete operation exists.
  case idle
  /// The chain is device-owned while host status credit is unavailable.
  case waiting
  /// One chain completed; the value is whether the driver needs an interrupt.
  case completed(interrupt: Bool)
}

/// One status batch retained behind host backpressure. The ring format is
/// part of the value so a split and a packed retry can never be confused.
private enum RetainedInputStatus: Equatable, Sendable {
  case split(chain: VirtioDescriptorChain, events: [VirtioInputEvent])
  case packed(chain: PackedVirtqueueChain, events: [VirtioInputEvent])
}

private func trimmedBitmapSize(_ bytes: [UInt8]) -> Int {
  var end = bytes.count
  while end > 0 && bytes[end - 1] == 0 { end -= 1 }
  return end
}

/// Device ID 18. No device-specific feature bits exist; only common ring
/// features are offered.
public struct VirtioInputDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 18

  public private(set) var state: VirtioDeviceState
  public private(set) var eventQueue: SplitVirtqueue
  public private(set) var statusQueue: SplitVirtqueue
  public private(set) var packedEventQueue: PackedVirtqueue
  public private(set) var packedStatusQueue: PackedVirtqueue
  public let description: VirtioInputDescription
  /// Host-input events retained by the device before guest buffers exist.
  /// This bound is an embedder policy; when it is full a complete newly
  /// arriving update sequence is dropped, never part of one.
  public let maximumBufferedEvents: Int
  public private(set) var select: UInt8 = 0
  public private(set) var subselect: UInt8 = 0
  private var pendingEvents: [VirtioInputEvent] = []
  private var pendingOffset = 0
  private var retainedStatus: RetainedInputStatus?

  public init(
    description: VirtioInputDescription,
    maximumBufferedEvents: Int = 1024,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    precondition(maximumBufferedEvents > 0)
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    eventQueue = SplitVirtqueue(); statusQueue = SplitVirtqueue()
    packedEventQueue = PackedVirtqueue(); packedStatusQueue = PackedVirtqueue()
    self.description = description
    self.maximumBufferedEvents = maximumBufferedEvents
  }

  public var pendingEventCount: Int { pendingEvents.count - pendingOffset }

  public mutating func reset() {
    state.reset(); eventQueue.reset(); statusQueue.reset()
    packedEventQueue.reset(); packedStatusQueue.reset()
    select = 0; subselect = 0
    pendingEvents = []; pendingOffset = 0
    // Device reset is the cancellation point of the status generation. No
    // event in a retained batch was accepted, so there is nothing to undo.
    retainedStatus = nil
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws { try state.selectFeatures(selection) }

  /// Reset the event queue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched. Buffered host input is not
  /// queue state: events the device accepted but never placed into a driver
  /// buffer survive the reset and are offered to the buffers posted after
  /// re-enabling, exactly as they survive the queue simply having no posted
  /// buffers. The status queue, the configuration select state and the
  /// feature negotiation are untouched.
  public mutating func resetEventQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioInputError.ringResetNotNegotiated
    }
    eventQueue.reset()
    packedEventQueue.reset()
  }

  /// Reset the status queue under the same section 2.6.1 rules. A retained
  /// status batch is dropped without completion exactly as device reset
  /// cancels it: no event of a batch waiting on host acceptance was
  /// consumed, so there is nothing to undo and no younger batch ever passed
  /// it. The event queue and its buffered input are untouched.
  public mutating func resetStatusQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioInputError.ringResetNotNegotiated
    }
    statusQueue.reset()
    packedStatusQueue.reset()
    retainedStatus = nil
  }

  /// Driver configuration writes affect only `select` (offset 0) and
  /// `subsel` (offset 1). Touching any device-owned byte is a driver protocol
  /// violation and changes nothing.
  @discardableResult
  public mutating func writeConfiguration(at offset: Int, bytes: [UInt8]) -> Bool {
    guard offset >= 0, offset <= 2, !bytes.isEmpty, bytes.count <= 2 - offset else { return false }
    for (index, byte) in bytes.enumerated() {
      if offset + index == 0 { select = byte } else { subselect = byte }
    }
    return true
  }

  private func selectedData() -> [UInt8] {
    switch select {
    case 0x01 where subselect == 0: return description.name
    case 0x02 where subselect == 0: return description.serial
    case 0x03 where subselect == 0: return description.ids.bytes
    case 0x10 where subselect == 0:
      return Array(description.properties.prefix(trimmedBitmapSize(description.properties)))
    case 0x11:
      guard let bitmap = description.eventBits[subselect] else { return [] }
      return Array(bitmap.prefix(trimmedBitmapSize(bitmap)))
    case 0x12: return description.absoluteAxes[subselect]?.bytes ?? []
    default: return []
    }
  }

  /// The complete 136-byte virtio_input_config snapshot for the currently
  /// selected query. Strings do not include a NUL; unsupported queries expose
  /// size zero and zero data.
  public func configurationBytes() -> [UInt8] {
    let data = selectedData()
    var bytes = [select, subselect, UInt8(data.count), 0, 0, 0, 0, 0]
    bytes += data
    bytes += [UInt8](repeating: 0, count: 128 - data.count)
    return bytes
  }

  /// Enqueue one complete evdev update sequence. When the bounded device
  /// buffer cannot hold the whole sequence, the whole sequence is dropped;
  /// the sequence is retained or dropped at whole-update granularity. Events
  /// already buffered remain in order and may span eventq buffers.
  /// Returns whether the sequence was accepted.
  @discardableResult
  public mutating func enqueueInputSequence(_ events: [VirtioInputEvent]) -> Bool {
    guard !events.isEmpty else { return true }
    guard events.count <= maximumBufferedEvents - pendingEventCount else { return false }
    if pendingOffset != 0, pendingOffset == pendingEvents.count {
      pendingEvents = []
      pendingOffset = 0
    }
    pendingEvents += events
    return true
  }

  private func pendingEventsPrefix(limit: Int) -> [VirtioInputEvent] {
    let count = min(limit, pendingEventCount)
    guard count != 0 else { return [] }
    return Array(pendingEvents[pendingOffset..<(pendingOffset + count)])
  }

  private mutating func dropPendingEvents(_ count: Int) {
    pendingOffset += count
    // Keep the front slice bounded without copying on every single event.
    if pendingOffset == pendingEvents.count {
      pendingEvents = []
      pendingOffset = 0
    } else if pendingOffset >= 64 && pendingOffset * 2 >= pendingEvents.count {
      pendingEvents.removeFirst(pendingOffset)
      pendingOffset = 0
    }
  }

  /// Write one eventq buffer. A buffer carries as many complete input events
  /// as fit in its writable bytes, preserving update order across descriptor
  /// boundaries. An undersized driver buffer is completed empty because the
  /// eight-byte event record is indivisible and the protocol has no error
  /// field. No buffer is consumed while the device has no input to put in it.
  @discardableResult
  public mutating func processEvent(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioInputQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioInputError.ringModeNotNegotiated
    }
    guard pendingEventCount != 0 else { return .idle }
    guard let chain = try eventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return .idle }
    guard chain.readableBytes == 0 else { throw VirtioInputError.eventBufferHasReadableBytes }
    let capacity = chain.writableBytes / 8
    if capacity == 0 {
      let interrupt = try eventQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
    let limit = min(capacity, UInt64(pendingEventCount), UInt64(Int.max))
    let events = pendingEventsPrefix(limit: Int(limit))
    var bytes: [UInt8] = []
    bytes.reserveCapacity(events.count * 8)
    for event in events { bytes += event.bytes }
    try scatterWritableBytes(bytes, into: chain, memory: memory)
    let interrupt = try eventQueue.complete(
      chain, bytesWritten: UInt64(bytes.count), layout: layout, memory: memory,
      features: state.acceptedFeatures)
    // Input events leave the device only after the used record that hands
    // them to the driver exists. Before then they remain device-owned;
    // whatever an interrupted scatter put in an unpublished buffer is not
    // observable input.
    dropPendingEvents(events.count)
    return .completed(interrupt: interrupt)
  }

  private static func parseStatusEvents(_ bytes: [UInt8]) throws -> [VirtioInputEvent] {
    guard bytes.count >= 8, bytes.count % 8 == 0 else {
      throw VirtioInputError.statusEventMalformed
    }
    var events: [VirtioInputEvent] = []
    events.reserveCapacity(bytes.count / 8)
    for offset in stride(from: 0, to: bytes.count, by: 8) {
      guard let event = VirtioInputEvent(bytes: Array(bytes[offset..<(offset + 8)])) else {
        throw VirtioInputError.statusEventMalformed
      }
      events.append(event)
    }
    return events
  }

  /// Consume one statusq batch atomically. The first attempt snapshots and
  /// parses every event before the host is asked. If the host has no credit,
  /// the chain and immutable parsed batch stay device-owned; a retry therefore
  /// cannot observe guest mutation or deliver a different prefix. Reset cancels
  /// that retained operation without any host effect having happened.
  @discardableResult
  public mutating func processStatus(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioInputBackend
  ) throws -> VirtioInputQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioInputError.ringModeNotNegotiated
    }
    let chain: VirtioDescriptorChain
    let events: [VirtioInputEvent]
    if case .split(let retainedChain, let retainedEvents)? = retainedStatus {
      chain = retainedChain
      events = retainedEvents
    } else if retainedStatus != nil {
      throw VirtioInputError.ringModeNotNegotiated
    } else {
      guard let popped = try statusQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard popped.writableBytes == 0 else { throw VirtioInputError.statusBufferHasWritableBytes }
      chain = popped
      events = try Self.parseStatusEvents(gatherReadableBytes(chain, memory: memory))
    }
    guard backend.acceptInputStatusEvents(events) else {
      retainedStatus = .split(chain: chain, events: events)
      return .waiting
    }
    retainedStatus = nil
    let interrupt = try statusQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }

  /// Write one packed-ring eventq buffer. It carries exactly the same
  /// indivisible eight-byte event records and the same empty-completion rule
  /// as a split eventq buffer; only descriptor publication changes.
  @discardableResult
  public mutating func processEventPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> VirtioInputQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioInputError.ringModeNotNegotiated
    }
    guard pendingEventCount != 0 else { return .idle }
    guard let chain = try packedEventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return .idle }
    guard chain.readableBytes == 0 else { throw VirtioInputError.eventBufferHasReadableBytes }
    let capacity = chain.writableBytes / 8
    if capacity == 0 {
      let interrupt = try packedEventQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
      return .completed(interrupt: interrupt)
    }
    let limit = min(capacity, UInt64(pendingEventCount), UInt64(Int.max))
    let events = pendingEventsPrefix(limit: Int(limit))
    var bytes: [UInt8] = []
    bytes.reserveCapacity(events.count * 8)
    for event in events { bytes += event.bytes }
    try scatterWritableBytes(bytes, into: chain, memory: memory)
    let interrupt = try packedEventQueue.complete(
      chain, bytesWritten: UInt64(bytes.count), layout: layout, memory: memory,
      features: state.acceptedFeatures)
    // Input events leave the device only after the used record that hands
    // them to the driver exists.
    dropPendingEvents(events.count)
    return .completed(interrupt: interrupt)
  }

  /// Consume one packed-ring statusq batch atomically. The first attempt
  /// snapshots and parses every event, `.wait` retains that immutable batch
  /// ahead of all younger work, and reset remains the cancellation point.
  @discardableResult
  public mutating func processStatusPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioInputBackend
  ) throws -> VirtioInputQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioInputError.ringModeNotNegotiated
    }
    let chain: PackedVirtqueueChain
    let events: [VirtioInputEvent]
    if case .packed(let retainedChain, let retainedEvents)? = retainedStatus {
      chain = retainedChain
      events = retainedEvents
    } else if retainedStatus != nil {
      throw VirtioInputError.ringModeNotNegotiated
    } else {
      guard let popped = try packedStatusQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return .idle }
      guard popped.writableBytes == 0 else { throw VirtioInputError.statusBufferHasWritableBytes }
      chain = popped
      events = try Self.parseStatusEvents(gatherReadableBytes(chain, memory: memory))
    }
    guard backend.acceptInputStatusEvents(events) else {
      retainedStatus = .packed(chain: chain, events: events)
      return .waiting
    }
    retainedStatus = nil
    let interrupt = try packedStatusQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
    return .completed(interrupt: interrupt)
  }
}
