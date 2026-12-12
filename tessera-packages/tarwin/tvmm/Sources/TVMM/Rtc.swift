// Virtio RTC device, the virtio precise-time/PTP clock profile used by tvmm.
// Request and response layouts are the little-endian virtio RTC wire contract;
// every guest byte is copied through the VM's pinned-memory host boundary.
public enum VirtioRTCStatus: UInt8, Error {
  case ok = 0
  case unsupported = 2
  case noDevice = 3
  case invalid = 4
  case ioError = 5
}

public enum VirtioRTCClockKind: UInt8, Sendable {
  case utc = 0
  case monotonic = 2
}

public enum VirtioRTCCounter: UInt8, Sendable {
  case armVirtualCount = 0
  case x86Tsc = 1
}

public struct VirtioRTCClock: Equatable, Sendable {
  public let kind: VirtioRTCClockKind
  public let alarm: Bool
  public let crossCounters: [VirtioRTCCounter]

  /// tvmm's clock profile is deliberately limited to clocks whose time
  /// standard the host service can implement truthfully: UTC and monotonic
  /// physical time. At most the two standardized architecture counters can be
  /// cross-timestamped for one clock. Duplicate counters would make the capability response ambiguous.
  public init?(kind: VirtioRTCClockKind, alarm: Bool, crossCounters: [VirtioRTCCounter]) {
    guard crossCounters.count <= 2 else { return nil }
    var seen = Set<VirtioRTCCounter>()
    for counter in crossCounters {
      guard seen.insert(counter).inserted else { return nil }
    }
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

public enum VirtioRTCAlarmHostAnswer {
  /// The host owns an armed, current-generation alarm.
  case armed
  /// The clock had already reached the requested time when the host atomically
  /// accepted the request; no later host callback is needed for this expiration.
  case expired
  /// The alarm is disabled and no callback for an earlier generation remains.
  case disabled
  /// Definite pre-commit failure: the prior host alarm state is unchanged.
  case failure
}

/// Host time and VM-memory services for one serialized RTC device. Time reads
/// are nanoseconds in the clock's own standard. setAlarm atomically replaces
/// the complete host-side alarm generation for one clock; when a current alarm
/// later expires the host calls VirtioRTC.alarmFired on the VM device loop.
/// A disabled or replaced generation never calls it again.
public protocol VirtioRTCHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func clockReading(clockID: UInt16, clock: VirtioRTCClock) -> UInt64?
  func crossTimestamp(
    clockID: UInt16, clock: VirtioRTCClock, counter: VirtioRTCCounter
  ) -> VirtioRTCCrossTimestamp?
  func setAlarm(
    clockID: UInt16, clock: VirtioRTCClock, time: UInt64, enabled: Bool
  ) -> VirtioRTCAlarmHostAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

struct VirtioRTCAlarmState {
  var time: UInt64 = 0
  var enabled = false
  var expirationPending = false
}

struct VirtioRTCState {
  let clocks: [VirtioRTCClock]
  var alarms: [VirtioRTCAlarmState]

  init?(clocks: [VirtioRTCClock]) {
    // Clock IDs are dense indices. Eight is the bounded tvmm metadata profile;
    // a machine normally composes UTC plus monotonic time.
    guard clocks.count <= 8 else { return nil }
    self.clocks = clocks
    alarms = Array(repeating: VirtioRTCAlarmState(), count: clocks.count)
  }

  mutating func reset() {
    alarms = Array(repeating: VirtioRTCAlarmState(), count: clocks.count)
  }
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
  let type: UInt16
  let clockID: UInt16
  let counterByte: UInt8
  let alarmTime: UInt64
  let alarmEnabled: Bool
}

private func rtcWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func appendRTCWord(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}

/// One modern-PCI virtio RTC device. The device offers the alarm feature only
/// when at least one composed clock declares alarm support. Alarm state is not
/// retained across reset, which virtio explicitly permits.
public struct VirtioRTC {
  public let function: VirtioPCIFunction
  private let backend: RTCBackend

  public init?(
    queueSize: UInt16, vectors: UInt16, clocks: [VirtioRTCClock], host: any VirtioRTCHost
  ) {
    guard let state = VirtioRTCState(clocks: clocks), !clocks.isEmpty else { return nil }
    let offersAlarm = clocks.contains { $0.alarm }
    let backend = RTCBackend(host, state: state)
    let features = (UInt64(1) << 32) | VirtioPCITransportFeature.standardRingFeatures
      | (offersAlarm ? 1 : 0)
    guard
      let function = VirtioPCIFunction(
        device: 17, classCode: 0xff0000, features: features,
        queues: offersAlarm ? [queueSize, queueSize] : [queueSize], vectors: vectors,
        configLength: 0, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// Retry a queue after host time, host scheduling capacity or a posted
  /// alarmq buffer becomes available. The waiting head remains device-owned.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  /// Accept a current-generation host alarm expiration. Stale callbacks are
  /// ignored: the clock must still have the same alarm enabled and must already
  /// have reached its alarm time.
  @discardableResult public func alarmFired(clockID: UInt16) -> Bool {
    backend.alarmFired(clockID: clockID)
  }

  private static let maximumRequestBytes = 24
  private static let maximumResponseBytes = 24
  private static let alarmNotificationBytes = 16

  private static func lengths(_ segments: [Segment]) -> (read: Int, write: Int)? {
    var read = 0
    var write = 0
    var writableSeen = false
    for span in segments {
      if span.length != 0 && span.length - 1 > UInt64.max - span.address { return nil }
      if writableSeen && !span.writable { return nil }
      writableSeen = span.writable
      let limit = span.writable ? maximumResponseBytes : maximumRequestBytes
      let contribution = span.length >= UInt64(limit) ? limit : Int(span.length)
      if span.writable {
        write = min(maximumResponseBytes, write + contribution)
      } else {
        read = min(maximumRequestBytes, read + contribution)
      }
    }
    return (read, write)
  }

  private static func gatherRequest(
    _ segments: [Segment], _ host: any VirtioRTCHost
  ) -> [UInt8]? {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(maximumRequestBytes)
    for span in segments where !span.writable {
      let needed = maximumRequestBytes - bytes.count
      if needed == 0 { break }
      let count = span.length >= UInt64(needed) ? needed : Int(span.length)
      for index in 0..<count { bytes.append(host.readByte(span.address + UInt64(index))) }
    }
    return bytes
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
      type: type, clockID: clockID, counterByte: counter, alarmTime: time,
      alarmEnabled: enabled))
  }

  private static func response(
    status: VirtioRTCStatus, body: [UInt8], responseSize: Int, capacity: Int
  ) -> [UInt8] {
    if capacity == 0 { return [] }
    let full = responseSize
    var bytes: [UInt8]
    if capacity >= full {
      bytes = Array(repeating: 0, count: full)
    } else {
      // The one-byte common status is the only field that fits. Used length is
      // therefore one; the device never claims bytes it did not write.
      bytes = [0]
    }
    bytes[0] = status.rawValue
    if bytes.count == full {
      for index in body.indices where 8 + index < bytes.count { bytes[8 + index] = body[index] }
    }
    return bytes
  }

  private static func counter(byte: UInt8) -> VirtioRTCCounter? {
    VirtioRTCCounter(rawValue: byte)
  }

  private static func execute(
    _ command: [UInt8], writeCapacity: Int, state: inout VirtioRTCState,
    alarmNegotiated: Bool, host: any VirtioRTCHost
  ) -> [UInt8] {
    let decoded: RTCRequest
    switch decode(command) {
    case .failure(let status):
      return response(status: status, body: [], responseSize: 8, capacity: writeCapacity)
    case .success(let request): decoded = request
    }

    guard let shape = requestShape(decoded.type) else {
      return response(status: .unsupported, body: [], responseSize: 8, capacity: writeCapacity)
    }
    if writeCapacity < shape.response {
      return response(status: .invalid, body: [], responseSize: shape.response, capacity: writeCapacity)
    }

    func finish(_ status: VirtioRTCStatus, _ body: [UInt8] = []) -> [UInt8] {
      response(status: status, body: body, responseSize: shape.response, capacity: writeCapacity)
    }

    if decoded.type == RTCMessage.configuration {
      var body: [UInt8] = []
      appendRTCWord(&body, UInt64(state.clocks.count), 2)
      body.append(contentsOf: Array(repeating: 0, count: 6))
      return finish(.ok, body)
    }

    guard decoded.clockID < state.clocks.count else { return finish(.noDevice) }
    let clock = state.clocks[Int(decoded.clockID)]

    switch decoded.type {
    case RTCMessage.clockCapabilities:
      let alarmBit: UInt8 = alarmNegotiated && clock.alarm ? 1 : 0
      return finish(.ok, [clock.kind.rawValue, 0, alarmBit, 0, 0, 0, 0, 0])

    case RTCMessage.crossCapabilities:
      guard let counter = counter(byte: decoded.counterByte) else { return finish(.unsupported) }
      let capable: UInt8 = clock.crossCounters.contains(counter) ? 1 : 0
      return finish(.ok, [capable, 0, 0, 0, 0, 0, 0, 0])

    case RTCMessage.read:
      guard let reading = host.clockReading(clockID: decoded.clockID, clock: clock) else {
        return finish(.ioError)
      }
      var body: [UInt8] = []
      appendRTCWord(&body, reading, 8)
      return finish(.ok, body)

    case RTCMessage.readCross:
      guard let counter = counter(byte: decoded.counterByte) else { return finish(.unsupported) }
      guard clock.crossCounters.contains(counter) else { return finish(.unsupported) }
      guard
        let stamp = host.crossTimestamp(
          clockID: decoded.clockID, clock: clock, counter: counter)
      else { return finish(.ioError) }
      var body: [UInt8] = []
      appendRTCWord(&body, stamp.clockReading, 8)
      appendRTCWord(&body, stamp.counterCycles, 8)
      return finish(.ok, body)

    case RTCMessage.readAlarm:
      guard alarmNegotiated, clock.alarm else { return finish(.noDevice) }
      let alarm = state.alarms[Int(decoded.clockID)]
      var body: [UInt8] = []
      appendRTCWord(&body, alarm.time, 8)
      body.append(alarm.enabled ? 1 : 0)
      body.append(contentsOf: Array(repeating: 0, count: 7))
      return finish(.ok, body)

    case RTCMessage.setAlarm, RTCMessage.setAlarmEnabled:
      guard alarmNegotiated, clock.alarm else { return finish(.noDevice) }
      let index = Int(decoded.clockID)
      let old = state.alarms[index]
      let time = decoded.type == RTCMessage.setAlarm ? decoded.alarmTime : old.time
      let answer = host.setAlarm(
        clockID: decoded.clockID, clock: clock, time: time, enabled: decoded.alarmEnabled)
      // The host answer must be coherent with the operation it was given. A
      // mismatched answer is definite failure, never permission to invent an
      // enabled software alarm the host does not own (or vice versa).
      switch (decoded.alarmEnabled, answer) {
      case (_, .failure):
        return finish(.ioError)
      case (true, .armed):
        state.alarms[index] = VirtioRTCAlarmState(
          time: time, enabled: true, expirationPending: false)
      case (true, .expired):
        state.alarms[index] = VirtioRTCAlarmState(
          time: time, enabled: true, expirationPending: true)
        host.schedule(queue: 1, waiting: false)
      case (false, .disabled):
        state.alarms[index] = VirtioRTCAlarmState(
          time: time, enabled: false, expirationPending: false)
      default:
        return finish(.ioError)
      }
      return finish(.ok)

    default:
      return finish(.unsupported)
    }
  }

  /// Service one requestq descriptor chain. Request bytes beyond the fixed
  /// 24-byte architectural maximum and writable space beyond the fixed
  /// 24-byte maximum response are ignored without copying them, as virtio
  /// requires for excess buffer space.
  static func requestTransfer(
    segments: [Segment], state: inout VirtioRTCState, alarmNegotiated: Bool,
    host: any VirtioRTCHost
  ) -> QueueTransfer {
    guard let lengths = lengths(segments) else { return .invalid }
    return host.withPinnedPayload(segments) {
      guard let command = gatherRequest(segments, host) else { return .invalid }
      let reply = execute(
        command, writeCapacity: lengths.write, state: &state,
        alarmNegotiated: alarmNegotiated, host: host)
      guard scatterDeviceReply(segments, reply, host.writeByte) else { return .invalid }
      return .complete(UInt64(reply.count))
    }
  }

  /// Service one alarmq buffer. A posted buffer remains device-owned while no
  /// expiration is pending; host scheduling retries the same head rather than
  /// requiring a second guest kick.
  static func alarmTransfer(
    segments: [Segment], state: inout VirtioRTCState, host: any VirtioRTCHost
  ) -> QueueTransfer {
    guard let lengths = lengths(segments), lengths.read == 0 else { return .invalid }
    guard lengths.write >= alarmNotificationBytes else { return .invalid }
    guard let index = state.alarms.indices.first(where: { state.alarms[$0].expirationPending })
    else { return .waitForHost }
    return host.withPinnedPayload(segments) {
      var bytes: [UInt8] = []
      appendRTCWord(&bytes, UInt64(RTCMessage.alarmNotification), 2)
      bytes.append(contentsOf: Array(repeating: 0, count: 6))
      appendRTCWord(&bytes, UInt64(index), 2)
      bytes.append(contentsOf: Array(repeating: 0, count: 6))
      guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
      state.alarms[index].expirationPending = false
      return .complete(UInt64(bytes.count))
    }
  }
}

private final class RTCBackend: VirtioPCIBackend {
  let host: any VirtioRTCHost
  var state: VirtioRTCState
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  var master = false
  var negotiatedAlarm = false
  var ram: GuestAperture { host.ram }

  init(_ host: any VirtioRTCHost, state: VirtioRTCState) {
    self.host = host
    self.state = state
  }

  private var alarmNegotiated: Bool { negotiatedAlarm }

  func transportStateDidChange() {
    // PCICommon invokes this after its mutating access ends. Queue pin must
    // use this snapshot: reading common.transport from inside pin would be a
    // simultaneous access while the transport write is still being applied.
    negotiatedAlarm = (function?.common.transport.accepted ?? 0) & 1 != 0
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    let queueCount = state.clocks.contains { $0.alarm } ? 2 : 1
    guard queue < queueCount, pumps[queue] == nil else { return false }
    // Without the negotiated alarm feature the alarmq does not exist as a
    // device contract, even though a machine offering the feature exposes the
    // transport's static maximum queue shape before negotiation.
    if queue == 1 && !alarmNegotiated { return false }
    guard host.pin(queue: queue, layout: layout) else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    let queueCount = state.clocks.contains { $0.alarm } ? 2 : 1
    guard queue >= 0, queue < queueCount else { return false }
    pumps[queue] = nil
    // Clock readings, alarm ownership and pending expirations are completed
    // device state, not available/used ring state, so they survive a reset
    // of either queue.
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    negotiatedAlarm = false
    state.reset()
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
    guard master, let function, var pump = pumps[queue] else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: {
        if queue == 0 {
          return VirtioRTC.requestTransfer(
            segments: $0, state: &self.state, alarmNegotiated: self.alarmNegotiated,
            host: self.host)
        }
        return VirtioRTC.alarmTransfer(segments: $0, state: &self.state, host: self.host)
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    return result != .broken && delivered
  }

  @discardableResult func alarmFired(clockID: UInt16) -> Bool {
    guard clockID < state.clocks.count else { return false }
    let index = Int(clockID)
    let clock = state.clocks[index]
    guard state.alarms[index].enabled, !state.alarms[index].expirationPending,
      let reading = host.clockReading(clockID: clockID, clock: clock),
      reading >= state.alarms[index].time
    else { return false }
    state.alarms[index].expirationPending = true
    host.schedule(queue: 1, waiting: false)
    guard let function, function.common.transport.ready(), function.common.queues.count > 1
    else { return true }
    return kick(queue: 1, layout: function.common.queues[1])
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  private var hasAlarmClocks: Bool { state.clocks.contains { $0.alarm } }

  /// What a guest can observe: where the device's queues stand and, for an
  /// alarm-capable device, each clock's alarm time, enablement and pending
  /// expiration. Host timer ownership is recreated from those exact facts on
  /// restore; it is not a second, divergent copy of the alarm state.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    guard hasAlarmClocks else { return encodeQueues([pumps[0]], master: master) }
    var out = StateWriter()
    out.put(counted: encodeQueues([pumps[0], pumps[1]], master: master))
    out.put(UInt64(state.clocks.count), 1)
    for alarm in state.alarms {
      out.put(alarm.time, 8)
      out.put(alarm.enabled)
      out.put(alarm.expirationPending)
    }
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard pumps.isEmpty else { return false }
    if !hasAlarmClocks {
      guard let decoded = decodeQueues(bytes, count: 1, layouts: queues),
        stoppedMasterMatches(decoded.master, function: function)
      else { return false }
      transportStateDidChange()
      if let position = decoded.queues[0] {
        guard pin(queue: 0, layout: queues[0]) else {
          _ = reset()
          return false
        }
        pumps[0]?.nextAvail = position.nextAvail
        pumps[0]?.nextUsed = position.nextUsed
        pumps[0]?.broken = position.broken
      }
      guard setBusMaster(decoded.master) else {
        _ = reset()
        return false
      }
      return true
    }

    var input = StateReader(bytes)
    let positions = input.counted()
    let clockCount = Int(input.take(1))
    var recorded: [VirtioRTCAlarmState] = []
    for _ in 0..<clockCount {
      let time = input.take(8)
      let enabled = input.flag()
      let pending = input.flag()
      recorded.append(VirtioRTCAlarmState(time: time, enabled: enabled, expirationPending: pending))
    }
    guard input.finished, clockCount == state.clocks.count,
      let decoded = decodeQueues(positions, count: 2, layouts: queues),
        stoppedMasterMatches(decoded.master, function: function)
    else { return false }
    for index in state.clocks.indices {
      if !state.clocks[index].alarm {
        guard !recorded[index].enabled, !recorded[index].expirationPending,
          recorded[index].time == 0
        else { return false }
      } else if !recorded[index].enabled {
        guard !recorded[index].expirationPending else { return false }
      }
    }

    transportStateDidChange()
    for (queue, position) in decoded.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }

    var restored = recorded
    for index in state.clocks.indices where state.clocks[index].alarm && recorded[index].enabled {
      let answer = host.setAlarm(
        clockID: UInt16(index), clock: state.clocks[index], time: recorded[index].time,
        enabled: true)
      switch answer {
      case .armed:
        break
      case .expired:
        restored[index].expirationPending = true
        host.schedule(queue: 1, waiting: false)
      case .disabled, .failure:
        _ = reset()
        return false
      }
    }
    state.alarms = restored
    guard setBusMaster(decoded.master) else {
      _ = reset()
      return false
    }
    return true
  }
}
