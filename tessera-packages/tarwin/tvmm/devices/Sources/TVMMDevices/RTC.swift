/// virtio RTC feature bits (virtio 1.3 section 5.19). Bit zero is the
/// alarm queue and its alarm requests.
public enum VirtioRTCFeature {
  public static let alarm: UInt64 = 1 << 0
}

public enum VirtioRTCStatus: UInt8, Error, Equatable, Sendable {
  case ok = 0
  case unsupported = 2
  case noDevice = 3
  case invalid = 4
  case ioError = 5
}

public enum VirtioRTCClockKind: UInt8, Equatable, Sendable {
  case utc = 0
  case monotonic = 2
}

public enum VirtioRTCCounter: UInt8, Equatable, Sendable {
  case armVirtualCount = 0
  case x86Tsc = 1
}

/// One precise-time clock the device can truthfully expose. Clock IDs are
/// dense indices of the device's clock array. Cross-timestamp counters are
/// capabilities, not obligations, and may occur at most once per clock.
public struct VirtioRTCClock: Equatable, Sendable {
  public let kind: VirtioRTCClockKind
  public let alarm: Bool
  public let crossCounters: [VirtioRTCCounter]

  public init?(kind: VirtioRTCClockKind, alarm: Bool, crossCounters: [VirtioRTCCounter]) {
    guard crossCounters.count <= 2 else { return nil }
    var seen = Set<VirtioRTCCounter>()
    for counter in crossCounters where !seen.insert(counter).inserted { return nil }
    self.kind = kind
    self.alarm = alarm
    self.crossCounters = crossCounters
  }
}

public struct VirtioRTCCrossTimestamp: Equatable, Sendable {
  public let clockReading: UInt64
  public let counterCycles: UInt64

  public init(clockReading: UInt64, counterCycles: UInt64) {
    self.clockReading = clockReading
    self.counterCycles = counterCycles
  }
}

public enum VirtioRTCAlarmAnswer: Equatable, Sendable {
  /// The host owns the generation passed to `setAlarm`.
  case armed
  /// The clock had already reached the alarm time when the host accepted it.
  case expired
  /// The disable operation was accepted and earlier generations are dead.
  case disabled
  /// Definite pre-commit failure; the previous host alarm generation is unchanged.
  case failure
}

/// Host time and alarm service. Time readings are nanoseconds in each
/// clock's own standard. `setAlarm` is atomic: the generation argument is
/// installed only when the answer commits the requested state. A later
/// expiration is reported with that generation; replacement, disable and
/// device reset make every earlier generation stale.
public protocol VirtioRTCTimeBackend: Sendable {
  func clockReading(clockID: UInt16, clock: VirtioRTCClock) -> UInt64?
  func crossTimestamp(
    clockID: UInt16, clock: VirtioRTCClock, counter: VirtioRTCCounter
  ) -> VirtioRTCCrossTimestamp?
  func setAlarm(
    clockID: UInt16, clock: VirtioRTCClock, time: UInt64, enabled: Bool,
    generation: UInt64
  ) -> VirtioRTCAlarmAnswer
}

public enum VirtioRTCDeviceError: Error, Equatable, Sendable {
  case alarmRequestContainsReadableBuffer
  case alarmBufferTooSmall
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

private struct VirtioRTCAlarmState: Equatable, Sendable {
  var time: UInt64 = 0
  var enabled = false
  var expirationPending = false
}

private enum RTCMessage {
  static let read: UInt16 = 0x0001
  static let readCross: UInt16 = 0x0002
  static let configuration: UInt16 = 0x1000
  static let clockCapabilities: UInt16 = 0x1001
  static let crossCapabilities: UInt16 = 0x1002
  static let readAlarm: UInt16 = 0x1003
  static let setAlarm: UInt16 = 0x1004
  static let setAlarmEnabled: UInt16 = 0x1005
  static let alarmNotification: UInt16 = 0x2000
}

private struct RTCRequest {
  var type: UInt16
  var clockID: UInt16
  var counterByte: UInt8
  var alarmTime: UInt64
  var alarmEnabled: Bool
}

private func rtcWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func appendRTCWord(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}

/// virtio RTC device, device ID 17. The model implements the precise-time
/// request queue and, when negotiated, the alarm queue. Request and response
/// chains may be larger than the architectural fixed records; bytes past the
/// 24-byte architectural maxima are never read or written.
public struct VirtioRTCDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 17
  public static let maximumClocks = 8
  private static let maximumMessageBytes = 24
  private static let alarmNotificationBytes = 16

  /// A request whose chain has been consumed but whose response has not yet
  /// been published. `response` is nil while even the command bytes still
  /// have to be read; once the host operation has executed, the complete
  /// response is cached so retrying publication never commits that operation
  /// a second time. The ring format is part of the value so a split and a
  /// packed retry can never be confused.
  private enum RetainedRequest: Equatable, Sendable {
    case split(chain: VirtioDescriptorChain, response: [UInt8]?)
    case packed(chain: PackedVirtqueueChain, response: [UInt8]?)
  }

  /// One alarmq buffer list device-owned while it waits for an expiration.
  /// The ring format is part of the value so a split and a packed buffer can
  /// never be confused.
  private enum HeldAlarmChain: Equatable, Sendable {
    case split(VirtioDescriptorChain)
    case packed(PackedVirtqueueChain)
  }

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public private(set) var alarmQueue: SplitVirtqueue
  public private(set) var packedRequestQueue: PackedVirtqueue
  public private(set) var packedAlarmQueue: PackedVirtqueue
  public let clocks: [VirtioRTCClock]
  public let offersAlarm: Bool

  private var alarms: [VirtioRTCAlarmState]
  private var generations: [UInt64]
  private var retainedRequest: RetainedRequest?
  private var heldAlarmChain: HeldAlarmChain?

  /// Whether one alarmq chain is device-owned while it waits for an
  /// expiration. Holding it is what makes the notification exactly once:
  /// the buffer is neither consumed empty nor made dependent on a second kick.
  public var alarmBufferHeld: Bool { heldAlarmChain != nil }
  public var hasPendingAlarmNotification: Bool {
    alarms.contains { $0.expirationPending }
  }

  public init?(
    clocks: [VirtioRTCClock],
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    guard !clocks.isEmpty, clocks.count <= VirtioRTCDevice.maximumClocks else { return nil }
    self.clocks = clocks
    offersAlarm = clocks.contains { $0.alarm }
    var features = commonFeatures
    if offersAlarm { features |= VirtioRTCFeature.alarm }
    state = VirtioDeviceState(offeredFeatures: features)
    requestQueue = SplitVirtqueue()
    alarmQueue = SplitVirtqueue()
    packedRequestQueue = PackedVirtqueue()
    packedAlarmQueue = PackedVirtqueue()
    alarms = [VirtioRTCAlarmState](repeating: VirtioRTCAlarmState(), count: clocks.count)
    generations = [UInt64](repeating: 0, count: clocks.count)
  }

  /// A device reset drops alarm state, as virtio permits, and invalidates
  /// every host generation so a timer of the pre-reset device can never be
  /// accepted as an expiration of the post-reset device.
  public mutating func reset() {
    state.reset()
    requestQueue.reset()
    alarmQueue.reset()
    packedRequestQueue.reset()
    packedAlarmQueue.reset()
    alarms = [VirtioRTCAlarmState](repeating: VirtioRTCAlarmState(), count: clocks.count)
    for index in generations.indices { generations[index] &+= 1 }
    retainedRequest = nil
    heldAlarmChain = nil
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// Reset the request queue without touching the rest of the device, the
  /// virtio 1.3 section 2.6.1 operation a transport exposes through its
  /// queue-reset register when VIRTIO_F_RING_RESET is negotiated. The
  /// queue's available and used state returns to its default, including the
  /// broken state a protocol violation latched: no further requests are
  /// executed from it and nothing more is published or notified for it. A
  /// request chain retained behind clock-access backpressure is dropped
  /// without completion exactly as device reset cancels it, while feature
  /// negotiation, device status, every clock's alarm state and the alarm
  /// queue are untouched.
  public mutating func resetRequestQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioRTCDeviceError.ringResetNotNegotiated
    }
    requestQueue.reset()
    packedRequestQueue.reset()
    retainedRequest = nil
  }

  /// Reset the alarm queue without touching the rest of the device, under
  /// the same section 2.6.1 rules as the request queue. The held buffer is
  /// dropped without notification, but the expiration it waited on is alarm
  /// state rather than queue state: a pending expiration stays pending and
  /// is published into the next buffer the driver posts after re-enabling,
  /// so the exactly-once notification cannot be lost by the reset itself.
  /// Host timer generations are not invalidated either; the alarms they
  /// belong to survive the queue exactly as they survive the queue having
  /// no posted buffer.
  public mutating func resetAlarmQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioRTCDeviceError.ringResetNotNegotiated
    }
    alarmQueue.reset()
    packedAlarmQueue.reset()
    heldAlarmChain = nil
  }

  private var alarmNegotiated: Bool {
    state.acceptedFeatures & VirtioRTCFeature.alarm != 0
  }

  private static func requestShape(_ type: UInt16) -> (request: Int, response: Int)? {
    switch type {
    case RTCMessage.read, RTCMessage.clockCapabilities: return (16, 16)
    case RTCMessage.readCross: return (16, 24)
    case RTCMessage.configuration: return (8, 16)
    case RTCMessage.crossCapabilities: return (16, 16)
    case RTCMessage.readAlarm: return (16, 24)
    case RTCMessage.setAlarm: return (24, 8)
    case RTCMessage.setAlarmEnabled: return (16, 8)
    default: return nil
    }
  }

  private static func decode(_ bytes: [UInt8]) -> Result<RTCRequest, VirtioRTCStatus> {
    guard bytes.count >= 8 else { return .failure(.invalid) }
    for index in 2..<8 where bytes[index] != 0 { return .failure(.invalid) }
    let type = UInt16(rtcWord(bytes, 0, 2))
    guard let shape = requestShape(type) else {
      return .success(RTCRequest(
        type: type, clockID: 0, counterByte: 0xff, alarmTime: 0, alarmEnabled: false))
    }
    guard bytes.count >= shape.request else { return .failure(.invalid) }

    var clockID: UInt16 = 0
    var counter: UInt8 = 0xff
    var time: UInt64 = 0
    var enabled = false
    switch type {
    case RTCMessage.clockCapabilities, RTCMessage.read, RTCMessage.readAlarm:
      clockID = UInt16(rtcWord(bytes, 8, 2))
      for index in 10..<16 where bytes[index] != 0 { return .failure(.invalid) }
    case RTCMessage.readCross, RTCMessage.crossCapabilities:
      clockID = UInt16(rtcWord(bytes, 8, 2))
      counter = bytes[10]
      for index in 11..<16 where bytes[index] != 0 { return .failure(.invalid) }
    case RTCMessage.setAlarm:
      time = rtcWord(bytes, 8, 8)
      clockID = UInt16(rtcWord(bytes, 16, 2))
      guard bytes[18] & ~1 == 0 else { return .failure(.invalid) }
      enabled = bytes[18] & 1 != 0
      for index in 19..<24 where bytes[index] != 0 { return .failure(.invalid) }
    case RTCMessage.setAlarmEnabled:
      clockID = UInt16(rtcWord(bytes, 8, 2))
      guard bytes[10] & ~1 == 0 else { return .failure(.invalid) }
      enabled = bytes[10] & 1 != 0
      for index in 11..<16 where bytes[index] != 0 { return .failure(.invalid) }
    default:
      break
    }
    return .success(RTCRequest(
      type: type, clockID: clockID, counterByte: counter,
      alarmTime: time, alarmEnabled: enabled))
  }

  private static func response(
    status: VirtioRTCStatus, body: [UInt8], responseSize: Int, capacity: Int
  ) -> [UInt8] {
    if capacity == 0 { return [] }
    var bytes: [UInt8]
    if capacity >= responseSize {
      bytes = [UInt8](repeating: 0, count: responseSize)
    } else {
      // Only the one-byte common status is architecturally meaningful in a
      // short response buffer; used length must not claim unwritten bytes.
      bytes = [0]
    }
    bytes[0] = status.rawValue
    if bytes.count == responseSize {
      for index in body.indices where 8 + index < bytes.count { bytes[8 + index] = body[index] }
    }
    return bytes
  }

  private static func counter(byte: UInt8) -> VirtioRTCCounter? {
    VirtioRTCCounter(rawValue: byte)
  }

  private mutating func execute(
    _ command: [UInt8], writeCapacity: Int, backend: any VirtioRTCTimeBackend
  ) -> [UInt8] {
    let decoded: RTCRequest
    switch VirtioRTCDevice.decode(command) {
    case .failure(let status):
      return VirtioRTCDevice.response(
        status: status, body: [], responseSize: 8, capacity: writeCapacity)
    case .success(let request): decoded = request
    }

    guard let shape = VirtioRTCDevice.requestShape(decoded.type) else {
      return VirtioRTCDevice.response(
        status: .unsupported, body: [], responseSize: 8, capacity: writeCapacity)
    }
    guard writeCapacity >= shape.response else {
      return VirtioRTCDevice.response(
        status: .invalid, body: [], responseSize: shape.response, capacity: writeCapacity)
    }

    func finish(_ status: VirtioRTCStatus, _ body: [UInt8] = []) -> [UInt8] {
      VirtioRTCDevice.response(
        status: status, body: body, responseSize: shape.response, capacity: writeCapacity)
    }

    if decoded.type == RTCMessage.configuration {
      var body: [UInt8] = []
      appendRTCWord(&body, UInt64(clocks.count), 2)
      body += [UInt8](repeating: 0, count: 6)
      return finish(.ok, body)
    }

    guard Int(decoded.clockID) < clocks.count else { return finish(.noDevice) }
    let index = Int(decoded.clockID)
    let clock = clocks[index]

    switch decoded.type {
    case RTCMessage.clockCapabilities:
      let alarmBit: UInt8 = alarmNegotiated && clock.alarm ? 1 : 0
      return finish(.ok, [clock.kind.rawValue, 0, alarmBit, 0, 0, 0, 0, 0])

    case RTCMessage.crossCapabilities:
      guard let counter = VirtioRTCDevice.counter(byte: decoded.counterByte)
      else { return finish(.unsupported) }
      let capable: UInt8 = clock.crossCounters.contains(counter) ? 1 : 0
      return finish(.ok, [capable, 0, 0, 0, 0, 0, 0, 0])

    case RTCMessage.read:
      guard let reading = backend.clockReading(clockID: decoded.clockID, clock: clock)
      else { return finish(.ioError) }
      var body: [UInt8] = []
      appendRTCWord(&body, reading, 8)
      return finish(.ok, body)

    case RTCMessage.readCross:
      guard let counter = VirtioRTCDevice.counter(byte: decoded.counterByte),
        clock.crossCounters.contains(counter)
      else { return finish(.unsupported) }
      guard let stamp = backend.crossTimestamp(
        clockID: decoded.clockID, clock: clock, counter: counter)
      else { return finish(.ioError) }
      var body: [UInt8] = []
      appendRTCWord(&body, stamp.clockReading, 8)
      appendRTCWord(&body, stamp.counterCycles, 8)
      return finish(.ok, body)

    case RTCMessage.readAlarm:
      guard alarmNegotiated, clock.alarm else { return finish(.noDevice) }
      let alarm = alarms[index]
      var body: [UInt8] = []
      appendRTCWord(&body, alarm.time, 8)
      body.append(alarm.enabled ? 1 : 0)
      body += [UInt8](repeating: 0, count: 7)
      return finish(.ok, body)

    case RTCMessage.setAlarm, RTCMessage.setAlarmEnabled:
      guard alarmNegotiated, clock.alarm else { return finish(.noDevice) }
      let old = alarms[index]
      let time = decoded.type == RTCMessage.setAlarm ? decoded.alarmTime : old.time
      let candidate = generations[index] &+ 1
      let answer = backend.setAlarm(
        clockID: decoded.clockID, clock: clock, time: time,
        enabled: decoded.alarmEnabled, generation: candidate)
      switch (decoded.alarmEnabled, answer) {
      case (_, .failure):
        return finish(.ioError)
      case (true, .armed):
        generations[index] = candidate
        alarms[index] = VirtioRTCAlarmState(time: time, enabled: true, expirationPending: false)
      case (true, .expired):
        generations[index] = candidate
        alarms[index] = VirtioRTCAlarmState(time: time, enabled: true, expirationPending: true)
      case (false, .disabled):
        generations[index] = candidate
        alarms[index] = VirtioRTCAlarmState(time: time, enabled: false, expirationPending: false)
      default:
        return finish(.ioError)
      }
      return finish(.ok)

    default:
      return finish(.unsupported)
    }
  }

  /// Copy at most the fixed architectural request prefix. Excess readable
  /// buffer space is ignored without being read, as the RTC contract requires.
  private static func gatherRequest(
    segments: [VirtioDescriptorSegment], memory: any VirtioMemory
  ) throws -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(maximumMessageBytes)
    for segment in segments where !segment.writable {
      let needed = maximumMessageBytes - bytes.count
      if needed == 0 { break }
      guard segment.length <= UInt64(Int.max) else {
        throw VirtioChainDataError.segmentLengthOverflow
      }
      let count = min(Int(segment.length), needed)
      if count != 0 { bytes += try memory.readBytes(at: segment.address, count: count) }
    }
    return bytes
  }

  /// Service one requestq chain. The result is nil when no chain is
  /// available, otherwise whether its completion requires an interrupt. A
  /// consumed chain remains device-owned until its used record exists: a
  /// failed memory read retries the same command bytes, and a failed write
  /// or completion retries the cached response without invoking the time
  /// service again. Nothing younger is consumed while that retry is pending.
  @discardableResult
  public mutating func processRequest(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioRTCTimeBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    }
    let chain: VirtioDescriptorChain
    let cachedResponse: [UInt8]?
    if case .split(let retainedChain, let retainedResponse)? = retainedRequest {
      chain = retainedChain
      cachedResponse = retainedResponse
    } else if retainedRequest != nil {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    } else {
      guard let popped = try requestQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      chain = popped
      cachedResponse = nil
      retainedRequest = .split(chain: chain, response: nil)
    }

    let reply: [UInt8]
    if let cached = cachedResponse {
      reply = cached
    } else {
      let command = try VirtioRTCDevice.gatherRequest(segments: chain.segments, memory: memory)
      let writeCapacity = min(
        chain.writableBytes, UInt64(VirtioRTCDevice.maximumMessageBytes))
      reply = execute(command, writeCapacity: Int(writeCapacity), backend: backend)
      retainedRequest = .split(chain: chain, response: reply)
    }
    if !reply.isEmpty { try scatterWritableBytes(reply, into: chain, memory: memory) }
    let interrupt = try requestQueue.complete(
      chain, bytesWritten: UInt64(reply.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
    retainedRequest = nil
    return interrupt
  }

  /// Service one requestq buffer list of a packed ring selected by feature
  /// negotiation. The command decoding, cached-response retry and exact used
  /// length are the split-ring behavior; only availability detection, list
  /// metadata and the one used descriptor's placement are packed-ring
  /// operations.
  @discardableResult
  public mutating func processRequestPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioRTCTimeBackend
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    }
    let chain: PackedVirtqueueChain
    let cachedResponse: [UInt8]?
    if case .packed(let retainedChain, let retainedResponse)? = retainedRequest {
      chain = retainedChain
      cachedResponse = retainedResponse
    } else if retainedRequest != nil {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    } else {
      guard let popped = try packedRequestQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      chain = popped
      cachedResponse = nil
      retainedRequest = .packed(chain: chain, response: nil)
    }

    let reply: [UInt8]
    if let cached = cachedResponse {
      reply = cached
    } else {
      let command = try VirtioRTCDevice.gatherRequest(segments: chain.segments, memory: memory)
      let writeCapacity = min(
        chain.writableBytes, UInt64(VirtioRTCDevice.maximumMessageBytes))
      reply = execute(command, writeCapacity: Int(writeCapacity), backend: backend)
      retainedRequest = .packed(chain: chain, response: reply)
    }
    if !reply.isEmpty { try scatterWritableBytes(reply, into: chain, memory: memory) }
    let interrupt = try packedRequestQueue.complete(
      chain, bytesWritten: UInt64(reply.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
    retainedRequest = nil
    return interrupt
  }

  private func validateAlarmShape(readableBytes: UInt64, writableBytes: UInt64) throws {
    guard readableBytes == 0 else {
      throw VirtioRTCDeviceError.alarmRequestContainsReadableBuffer
    }
    guard writableBytes >= UInt64(VirtioRTCDevice.alarmNotificationBytes) else {
      throw VirtioRTCDeviceError.alarmBufferTooSmall
    }
  }

  /// The fixed alarm-notification record for one clock index.
  private static func alarmNotificationBytes(clock index: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    appendRTCWord(&bytes, UInt64(RTCMessage.alarmNotification), 2)
    bytes += [UInt8](repeating: 0, count: 6)
    appendRTCWord(&bytes, UInt64(index), 2)
    bytes += [UInt8](repeating: 0, count: 6)
    return bytes
  }

  /// Service one alarmq chain. While no expiration is pending the first
  /// valid posted buffer stays device-owned (`alarmBufferHeld`); a later
  /// expiration uses exactly that buffer rather than requiring another kick.
  @discardableResult
  public mutating func processAlarm(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    }
    guard alarmNegotiated else { return nil }
    let chain: VirtioDescriptorChain
    if case .split(let held)? = heldAlarmChain {
      chain = held
    } else if heldAlarmChain != nil {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    } else {
      guard let popped = try alarmQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      try validateAlarmShape(
        readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
      chain = popped
    }

    // Whether the chain was already held or has just been consumed, it is
    // device-owned until the notification's used record has been published.
    // Keeping it across a failed scatter or completion makes the retry use
    // exactly this buffer instead of leaking the chain and overtaking it
    // with a younger post.
    heldAlarmChain = .split(chain)
    guard let index = alarms.indices.first(where: { alarms[$0].expirationPending }) else {
      return nil
    }

    let bytes = VirtioRTCDevice.alarmNotificationBytes(clock: index)
    try scatterWritableBytes(bytes, into: chain, memory: memory)
    let interrupt = try alarmQueue.complete(
      chain, bytesWritten: UInt64(bytes.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
    // Expiration evidence is device state until publication. Partial writes
    // inside an unpublished buffer are not observable, so only now may the
    // pending notification and buffer ownership end.
    alarms[index].expirationPending = false
    heldAlarmChain = nil
    return interrupt
  }

  /// Service one alarmq buffer list of a packed ring selected by feature
  /// negotiation. The held-buffer exactly-once notification behavior is the
  /// split-ring behavior; only availability detection, list metadata and the
  /// one used descriptor's placement are packed-ring operations.
  @discardableResult
  public mutating func processAlarmPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    }
    guard alarmNegotiated else { return nil }
    let chain: PackedVirtqueueChain
    if case .packed(let held)? = heldAlarmChain {
      chain = held
    } else if heldAlarmChain != nil {
      throw VirtioRTCDeviceError.ringModeNotNegotiated
    } else {
      guard let popped = try packedAlarmQueue.pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      try validateAlarmShape(
        readableBytes: popped.readableBytes, writableBytes: popped.writableBytes)
      chain = popped
    }

    heldAlarmChain = .packed(chain)
    guard let index = alarms.indices.first(where: { alarms[$0].expirationPending }) else {
      return nil
    }

    let bytes = VirtioRTCDevice.alarmNotificationBytes(clock: index)
    try scatterWritableBytes(bytes, into: chain, memory: memory)
    let interrupt = try packedAlarmQueue.complete(
      chain, bytesWritten: UInt64(bytes.count), layout: layout,
      memory: memory, features: state.acceptedFeatures)
    alarms[index].expirationPending = false
    heldAlarmChain = nil
    return interrupt
  }

  /// Accept a host expiration only for the exact generation the device last
  /// committed and only after the clock has genuinely reached the alarm time.
  /// Replacement, disable and reset therefore cancel stale host callbacks.
  @discardableResult
  public mutating func alarmFired(
    clockID: UInt16, generation: UInt64, backend: any VirtioRTCTimeBackend
  ) -> Bool {
    guard Int(clockID) < clocks.count else { return false }
    let index = Int(clockID)
    let clock = clocks[index]
    guard generation == generations[index], alarms[index].enabled,
      !alarms[index].expirationPending,
      let reading = backend.clockReading(clockID: clockID, clock: clock),
      reading >= alarms[index].time
    else { return false }
    alarms[index].expirationPending = true
    return true
  }
}
