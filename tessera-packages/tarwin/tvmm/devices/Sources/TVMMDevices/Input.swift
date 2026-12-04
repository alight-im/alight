/// virtio-input device model (virtio 1.3 §5.8). One instance is one evdev-like
/// keyboard, pointer, tablet or touch device; event semantics deliberately stay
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
/// bit N is byte N/8 bit N%8, little-endian bit order within each byte.
public struct VirtioInputDescription: Equatable, Sendable {
  public var name: [UInt8]
  public var serial: [UInt8]
  public var ids: VirtioInputDeviceIDs
  public var properties: [UInt8]
  public var eventBits: [UInt16: [UInt8]]
  public var absoluteAxes: [UInt16: VirtioInputAbsoluteInfo]

  public init(
    name: [UInt8], serial: [UInt8] = [], ids: VirtioInputDeviceIDs,
    properties: [UInt8] = [], eventBits: [UInt16: [UInt8]] = [:],
    absoluteAxes: [UInt16: VirtioInputAbsoluteInfo] = [:]
  ) {
    self.name = name; self.serial = serial; self.ids = ids
    self.properties = properties; self.eventBits = eventBits; self.absoluteAxes = absoluteAxes
  }
}

public enum VirtioInputError: Error, Equatable, Sendable {
  case eventBufferHasReadableBytes
  case eventBufferTooSmall
  case statusBufferHasWritableBytes
  case statusEventMalformed
}

public protocol VirtioInputBackend: Sendable {
  func inputStatusEvent(_ event: VirtioInputEvent)
}

/// Device ID 18. No device-specific feature bits exist; only common ring
/// features are offered.
public struct VirtioInputDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 18

  public private(set) var state: VirtioDeviceState
  public private(set) var eventQueue: SplitVirtqueue
  public private(set) var statusQueue: SplitVirtqueue
  public let description: VirtioInputDescription
  public private(set) var select: UInt8 = 0
  public private(set) var subselect: UInt8 = 0
  private var pendingSequences: [[VirtioInputEvent]] = []

  public init(
    description: VirtioInputDescription,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    state = VirtioDeviceState(offeredFeatures: commonFeatures)
    eventQueue = SplitVirtqueue(); statusQueue = SplitVirtqueue()
    self.description = description
  }

  public mutating func reset() {
    state.reset(); eventQueue.reset(); statusQueue.reset()
    select = 0; subselect = 0; pendingSequences = []
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws { try state.selectFeatures(selection) }

  /// Driver configuration writes affect only `select` (offset 0) and
  /// `subsel` (offset 1); all other fields are device-owned.
  public mutating func writeConfiguration(at offset: Int, bytes: [UInt8]) {
    for (index, byte) in bytes.enumerated() {
      if offset + index == 0 { select = byte }
      if offset + index == 1 { subselect = byte }
    }
  }

  private func selectedData() -> [UInt8] {
    switch select {
    case 0x01 where subselect == 0: return Array(description.name.prefix(128))
    case 0x02 where subselect == 0: return Array(description.serial.prefix(128))
    case 0x03 where subselect == 0: return description.ids.bytes
    case 0x10 where subselect == 0: return Array(description.properties.prefix(128))
    case 0x11: return Array((description.eventBits[UInt16(subselect)] ?? []).prefix(128))
    case 0x12: return description.absoluteAxes[UInt16(subselect)]?.bytes ?? []
    default: return []
    }
  }

  /// The complete 136-byte virtio_input_config snapshot for the currently
  /// selected query. Strings and bitmaps are exactly `size` bytes with no NUL.
  public func configurationBytes() -> [UInt8] {
    let data = selectedData()
    var bytes = [select, subselect, UInt8(data.count), 0, 0, 0, 0, 0]
    bytes += data
    bytes += [UInt8](repeating: 0, count: 128 - data.count)
    return bytes
  }

  /// Enqueue one complete evdev update sequence. The reference host is
  /// expected to include the terminating EV_SYN in the sequence when the
  /// physical input source has one.
  public mutating func enqueueInputSequence(_ events: [VirtioInputEvent]) {
    guard !events.isEmpty else { return }
    pendingSequences.append(events)
  }

  /// Write one eventq buffer. Every buffer carries exactly one 8-byte event,
  /// even when it is larger, because virtio_input_event is indivisible.
  @discardableResult
  public mutating func processEvent(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard !pendingSequences.isEmpty, !pendingSequences[0].isEmpty else { return nil }
    guard let chain = try eventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.readableBytes == 0 else { throw VirtioInputError.eventBufferHasReadableBytes }
    guard chain.writableBytes >= 8 else { throw VirtioInputError.eventBufferTooSmall }
    let event = pendingSequences[0].removeFirst()
    if pendingSequences[0].isEmpty { pendingSequences.removeFirst() }
    try writeWritableBytes(event.bytes, at: 0, into: chain, memory: memory)
    return try eventQueue.complete(
      chain, bytesWritten: 8, layout: layout, memory: memory, features: state.acceptedFeatures)
  }

  /// Consume one statusq event and pass it to the host input backend.
  @discardableResult
  public mutating func processStatus(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioInputBackend
  ) throws -> Bool? {
    guard let chain = try statusQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    guard chain.writableBytes == 0 else { throw VirtioInputError.statusBufferHasWritableBytes }
    let bytes = try gatherReadableBytes(chain, memory: memory)
    guard bytes.count >= 8, let event = VirtioInputEvent(bytes: Array(bytes.prefix(8))) else {
      throw VirtioInputError.statusEventMalformed
    }
    backend.inputStatusEvent(event)
    return try statusQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory, features: state.acceptedFeatures)
  }
}
