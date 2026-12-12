// Virtio 1.3 §5.8 input device: queue 0 carries device-written input events,
// queue 1 carries driver-written status events. MosaicDisplay input is
// supplied by the VM-scoped host object; the device model never interprets
// evdev semantics or manufactures input events.

public struct VirtioInputEvent: Equatable, Sendable {
  public let type: UInt16
  public let code: UInt16
  public let value: UInt32

  public init(type: UInt16, code: UInt16, value: UInt32) {
    self.type = type
    self.code = code
    self.value = value
  }

  public init?(bytes: [UInt8]) {
    guard bytes.count == 8 else { return nil }
    type = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    code = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
    value = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16
      | UInt32(bytes[7]) << 24
  }

  public var bytes: [UInt8] {
    [
      UInt8(type & 255), UInt8(type >> 8), UInt8(code & 255), UInt8(code >> 8),
      UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255),
      UInt8(value >> 24),
    ]
  }
}

public struct VirtioInputIDs: Equatable, Sendable {
  public let bustype, vendor, product, version: UInt16
  public init(bustype: UInt16, vendor: UInt16, product: UInt16, version: UInt16) {
    self.bustype = bustype
    self.vendor = vendor
    self.product = product
    self.version = version
  }
}

public struct VirtioInputAbsInfo: Equatable, Sendable {
  public let minimum, maximum, fuzz, flat, resolution: UInt32
  public init(
    minimum: UInt32, maximum: UInt32, fuzz: UInt32, flat: UInt32, resolution: UInt32
  ) {
    self.minimum = minimum
    self.maximum = maximum
    self.fuzz = fuzz
    self.flat = flat
    self.resolution = resolution
  }
}

/// Static input-device description. Bitmaps are exactly the 128-byte union
/// payload; their exposed configuration size is trimmed after the last nonzero
/// byte, so an all-zero bitmap means unsupported.
public struct VirtioInputDescription: Sendable {
  public let name: [UInt8]
  public let serial: [UInt8]
  public let ids: VirtioInputIDs
  public let properties: [UInt8]
  public let eventBits: [UInt8: [UInt8]]
  public let absoluteAxes: [UInt8: VirtioInputAbsInfo]

  public init?(
    name: [UInt8], serial: [UInt8], ids: VirtioInputIDs, properties: [UInt8],
    eventBits: [UInt8: [UInt8]], absoluteAxes: [UInt8: VirtioInputAbsInfo]
  ) {
    guard name.count <= 128, serial.count <= 128, properties.count == 128,
      eventBits.count <= 256, eventBits.values.allSatisfy({ $0.count == 128 }),
      absoluteAxes.count <= 256
    else { return nil }
    self.name = name
    self.serial = serial
    self.ids = ids
    self.properties = properties
    self.eventBits = eventBits
    self.absoluteAxes = absoluteAxes
  }
}

private func trimmedSize(_ bytes: [UInt8]) -> Int {
  var end = bytes.count
  while end > 0 && bytes[end - 1] == 0 { end -= 1 }
  return end
}

/// Serialized virtio-input configuration union. There is no generation
/// counter; callers serialize select/subsel writes with reads on the VM device
/// loop, which is the ownership boundary the specification requires.
public struct VirtioInputConfiguration {
  private let description: VirtioInputDescription
  private var select: UInt8 = 0
  private var subsel: UInt8 = 0

  public init(description: VirtioInputDescription) {
    self.description = description
  }

  private func selectedBytes() -> [UInt8] {
    var result = [UInt8](repeating: 0, count: 128)
    let size: Int
    switch select {
    case 1:
      guard subsel == 0 else { size = 0; break }
      result.replaceSubrange(0..<description.name.count, with: description.name)
      size = description.name.count
    case 2:
      guard subsel == 0 else { size = 0; break }
      result.replaceSubrange(0..<description.serial.count, with: description.serial)
      size = description.serial.count
    case 3:
      guard subsel == 0 else { size = 0; break }
      for (index, value) in [
        description.ids.bustype, description.ids.vendor, description.ids.product,
        description.ids.version,
      ].enumerated() {
        result[index * 2] = UInt8(value & 255)
        result[index * 2 + 1] = UInt8(value >> 8)
      }
      size = 8
    case 0x10:
      guard subsel == 0 else { size = 0; break }
      result = description.properties
      size = trimmedSize(result)
    case 0x11:
      guard let bitmap = description.eventBits[subsel] else { size = 0; break }
      result = bitmap
      size = trimmedSize(result)
    case 0x12:
      guard let axis = description.absoluteAxes[subsel] else { size = 0; break }
      for (index, value) in [
        axis.minimum, axis.maximum, axis.fuzz, axis.flat, axis.resolution,
      ].enumerated() {
        for byte in 0..<4 {
          result[index * 4 + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8))
        }
      }
      size = 20
    default:
      size = 0
    }
    return [UInt8(size)] + result
  }

  /// Bytes 0...136: select, subsel, size, five reserved zero bytes, then the
  /// 128-byte union. Unsupported combinations expose size zero and zero data.
  public func read(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 136 else { return nil }
    let selected = selectedBytes()
    var result: UInt64 = 0
    for byte in 0..<width {
      let at = offset + byte
      let value: UInt8
      switch at {
      case 0: value = select
      case 1: value = subsel
      case 2: value = selected[0]
      case 3...7: value = 0
      default: value = selected[at - 7]
      }
      result |= UInt64(value) << (byte * 8)
    }
    return result
  }

  /// Device reset returns the mutable selectors to UNSET/zero while the static
  /// device description is retained.
  public mutating func reset() {
    select = 0
    subsel = 0
  }

  var selectors: (select: UInt8, subsel: UInt8) {
    get { (select, subsel) }
    set { (select, subsel) = newValue }
  }

  /// Only select and subsel are writable. A multi-byte write may update both,
  /// but touching any other configuration byte is a driver protocol violation.
  public mutating func write(offset: Int, width: Int, value: UInt64) -> Bool {
    guard [1, 2].contains(width), offset >= 0, offset + width <= 2 else { return false }
    for byte in 0..<width {
      let byteValue = UInt8(truncatingIfNeeded: value >> (byte * 8))
      if offset + byte == 0 { select = byteValue } else { subsel = byteValue }
    }
    return true
  }
}

// The host is the VM's input router. drainInputEvents returns the next events
// in the order the router gave them, at most `limit` of them: a driver may
// post a buffer for each event (Linux does), so one update can span buffers,
// and its events are never reordered, repeated or dropped between them.
// Empty means no input is ready. acceptStatus is atomic for the whole
// batch: false means no event was consumed. schedule runs on the serialized
// device loop after readiness changes; when waiting, arm a level-triggered
// host event so existing input or status credit is not missed.
// stoppedInput is what the host holds for the device while the machine is
// stopped (events not yet given to the driver), and restoreInput installs
// it in a host that has given the device nothing.
public protocol InputHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func drainInputEvents(limit: Int) -> [VirtioInputEvent]
  func acceptStatus(_ events: [VirtioInputEvent]) -> Bool
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
  func stoppedInput() -> [UInt8]
  func restoreInput(_ bytes: [UInt8]) -> Bool
}

extension InputHost {
  public func stoppedInput() -> [UInt8] { [] }
  public func restoreInput(_ bytes: [UInt8]) -> Bool { bytes.isEmpty }
}

public struct VirtioInput {
  public let function: VirtioPCIFunction
  private let backend: InputBackend

  public init?(
    queueSize: UInt16, vectors: UInt16, description: VirtioInputDescription,
    host: any InputHost
  ) {
    let backend = InputBackend(host, configuration: VirtioInputConfiguration(description: description))
    guard
      let function = VirtioPCIFunction(
        device: 18, classCode: 0x098000,
        features: (1 << 32) | VirtioPCITransportFeature.indirectAndEventIndex,
        queues: [queueSize, queueSize],
        vectors: vectors, configLength: 136, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// Retry one queue after input arrives or status credit becomes available.
  /// The waiting head is still owned by the device; a second guest kick is not
  /// required.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  static func validEventChain(_ segments: [Segment]) -> UInt64? {
    var size: UInt64 = 0
    for span in segments {
      guard span.writable, span.length <= DeviceIoLimit.bytes - size,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return nil }
      size += span.length
    }
    return size
  }

  static func eventTransfer(segments: [Segment], host: any InputHost) -> QueueTransfer {
    guard let size = validEventChain(segments) else { return .invalid }
    let capacity = size / 8
    guard capacity != 0 else { return .complete(0) }
    return host.withPinnedPayload(segments) {
      let events = host.drainInputEvents(limit: Int(capacity))
      guard !events.isEmpty else { return .waitForHost }
      guard events.count <= Int(capacity) else { return .invalid }
      var bytes: [UInt8] = []
      bytes.reserveCapacity(events.count * 8)
      for event in events { bytes.append(contentsOf: event.bytes) }
      guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
      return .complete(UInt64(bytes.count))
    }
  }

  /// Validate and execute one statusq chain. `commandOverride` is the exact
  /// byte string retained behind a previous definite host-backpressure answer;
  /// when it is absent `snapshot` receives the first validated gather so the
  /// queue backend can retain those bytes rather than reinterpret driver-owned
  /// memory on retry. The callback is synchronous with validation.
  static func statusTransfer(
    segments: [Segment], host: any InputHost,
    commandOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    var size: UInt64 = 0
    for span in segments {
      guard !span.writable, span.length <= DeviceIoLimit.bytes - size,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      size += span.length
    }
    guard size >= 8, size % 8 == 0 else { return .invalid }
    return host.withPinnedPayload(segments) {
      let command: [UInt8]
      if let commandOverride {
        guard UInt64(commandOverride.count) == size else { return .invalid }
        command = commandOverride
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
        command = gathered
      }
      var events: [VirtioInputEvent] = []
      var offset = 0
      while offset + 8 <= command.count {
        guard let event = VirtioInputEvent(bytes: Array(command[offset..<(offset + 8)]))
        else { return .invalid }
        events.append(event)
        offset += 8
      }
      guard events.count == command.count / 8 else { return .invalid }
      if commandOverride == nil { snapshot?(command) }
      guard host.acceptStatus(events) else { return .waitForHost }
      return .complete(0)
    }
  }
}

private final class InputBackend: VirtioPCIBackend {
  let host: any InputHost
  var configuration: VirtioInputConfiguration
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The exact status-command bytes retained behind host backpressure.
  var retainedStatus: [UInt8]?
  var master = false
  var ram: GuestAperture { host.ram }

  init(_ host: any InputHost, configuration: VirtioInputConfiguration) {
    self.host = host
    self.configuration = configuration
  }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard (0...1).contains(queue), pumps[queue] == nil, host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }
  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    retainedStatus = nil
    configuration.reset()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.keys { host.schedule(queue: queue, waiting: false) }
    }
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard (0...1).contains(queue), master, let function, var pump = pumps[queue] else {
      return false
    }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        if queue == 0 { return VirtioInput.eventTransfer(segments: segments, host: host) }
        var gathered: [UInt8]?
        let transfer = VirtioInput.statusTransfer(
          segments: segments, host: host, commandOverride: retainedStatus,
          snapshot: { gathered = $0 })
        if transfer == .waitForHost {
          if retainedStatus == nil { retainedStatus = gathered }
        } else {
          retainedStatus = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    return result != .broken && delivered
  }
  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
  func readConfig(offset: Int, width: Int) -> UInt64? {
    configuration.read(offset: offset, width: width)
  }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool {
    configuration.write(offset: offset, width: width, value: value)
  }

  // What a guest can observe of the device: where its queues stand, the
  // configuration selectors, and the input its host holds for it.
  func stoppedState() -> [UInt8]? {
    // A retained status command is pre-completion driver input. Until the
    // stopped-state format carries retained chains and their exact bytes, a
    // record without it would silently drop or reinterpret the command.
    guard retainedStatus == nil, stoppedMasterMatches(master, function: function) else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues([pumps[0], pumps[1]], master: master))
    out.put(UInt64(configuration.selectors.select), 1)
    out.put(UInt64(configuration.selectors.subsel), 1)
    out.put(counted: host.stoppedInput())
    return out.bytes
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    let positions = input.counted()
    let select = UInt8(input.take(1))
    let subsel = UInt8(input.take(1))
    let held = input.counted()
    guard input.finished, pumps.isEmpty,
      let state = decodeQueues(positions, count: 2, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    guard host.restoreInput(held) else {
      _ = reset()
      return false
    }
    configuration.selectors = (select, subsel)
    // Buffers the driver posted before the state was taken are filled now.
    return setBusMaster(state.master)
  }
}
