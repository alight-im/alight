import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif
#if os(Linux) && arch(x86_64)
  import Synchronization
  @testable import TVMMLinux
#endif

@testable import TVMM

private final class ClockPort: QueueTestRAM, VirtioRTCHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var pinned = false
  var pinCount = 0
  var resetCount = 0
  var master = false
  var line = false
  var readings: [UInt16: UInt64] = [:]
  var crosses: [UInt16: VirtioRTCCrossTimestamp] = [:]
  var failReads = false
  var alarmAnswers: [VirtioRTCAlarmHostAnswer] = []
  var alarmWrites: [(UInt16, UInt64, Bool)] = []
  var schedules: [(Int, Bool)] = []
  var interruptCount = 0

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinCount += 1
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    alarmWrites.removeAll()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    bytes[Int(address)] = value
  }
  func clockReading(clockID: UInt16, clock: VirtioRTCClock) -> UInt64? {
    failReads ? nil : readings[clockID]
  }
  func crossTimestamp(
    clockID: UInt16, clock: VirtioRTCClock, counter: VirtioRTCCounter
  ) -> VirtioRTCCrossTimestamp? {
    failReads ? nil : crosses[clockID]
  }
  func setAlarm(
    clockID: UInt16, clock: VirtioRTCClock, time: UInt64, enabled: Bool
  ) -> VirtioRTCAlarmHostAnswer {
    alarmWrites.append((clockID, time, enabled))
    if !alarmAnswers.isEmpty { return alarmAnswers.removeFirst() }
    if !enabled { return .disabled }
    return (readings[clockID] ?? 0) >= time ? .expired : .armed
  }
  func schedule(queue: Int, waiting: Bool) { schedules.append((queue, waiting)) }
  func inject(message: UInt64, data: UInt32) -> Bool {
    interruptCount += 1
    return true
  }
  func setINTx(asserted: Bool) { line = asserted }
}


private func rtcMonotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func rtcRequest(
  _ type: UInt16, clock: UInt16 = 0, counter: UInt8 = 0, alarm: UInt64 = 0,
  flags: UInt8 = 0
) -> [UInt8] {
  var bytes = Array(repeating: UInt8(0), count: 24)
  bytes[0] = UInt8(type & 255)
  bytes[1] = UInt8(type >> 8)
  switch type {
  case 0x1004:
    for index in 0..<8 { bytes[8 + index] = UInt8(truncatingIfNeeded: alarm >> (index * 8)) }
    bytes[16] = UInt8(clock & 255)
    bytes[17] = UInt8(clock >> 8)
    bytes[18] = flags
  case 0x0002, 0x1002:
    bytes[8] = UInt8(clock & 255)
    bytes[9] = UInt8(clock >> 8)
    bytes[10] = counter
  case 0x1005:
    bytes[8] = UInt8(clock & 255)
    bytes[9] = UInt8(clock >> 8)
    bytes[10] = flags
  default:
    bytes[8] = UInt8(clock & 255)
    bytes[9] = UInt8(clock >> 8)
  }
  return bytes
}

private func clocks() throws -> [VirtioRTCClock] {
  [
    try #require(VirtioRTCClock(kind: .utc, alarm: true, crossCounters: [.x86Tsc])),
    try #require(VirtioRTCClock(kind: .monotonic, alarm: false, crossCounters: [.armVirtualCount])),
  ]
}

private func transfer(
  _ host: ClockPort, _ state: inout VirtioRTCState, _ command: [UInt8],
  writeLength: UInt64 = 24, alarmNegotiated: Bool = true, requestLength: UInt64? = nil
) -> QueueTransfer {
  for (index, byte) in command.enumerated() { host.bytes[100 + index] = byte }
  return VirtioRTC.requestTransfer(
    segments: [
      Segment(address: 100, length: requestLength ?? UInt64(command.count), writable: false),
      Segment(address: 1024, length: writeLength, writable: true),
    ],
    state: &state, alarmNegotiated: alarmNegotiated, host: host)
}

@Test func rtcControlAndClockReadsUseExactWireResponses() throws {
  let host = ClockPort()
  var state = try #require(VirtioRTCState(clocks: clocks()))
  host.readings = [0: 1_700_000_000_000_000_001, 1: 42]
  host.crosses[0] = VirtioRTCCrossTimestamp(clockReading: 1_700_000_000_000_000_001, counterCycles: 77)

  #expect(transfer(host, &state, rtcRequest(0x1000)) == .complete(16))
  #expect(host.bytes[1024] == 0 && vword(host.bytes, 1032, 2) == 2)

  #expect(transfer(host, &state, rtcRequest(0x1001, clock: 0)) == .complete(16))
  #expect(host.bytes[1024] == 0 && host.bytes[1032] == 0 && host.bytes[1034] == 1)
  #expect(transfer(host, &state, rtcRequest(0x1001, clock: 0), alarmNegotiated: false) == .complete(16))
  #expect(host.bytes[1034] == 0)
  #expect(transfer(host, &state, rtcRequest(0x1001, clock: 1)) == .complete(16))
  #expect(host.bytes[1032] == 2 && host.bytes[1034] == 0)

  #expect(transfer(host, &state, rtcRequest(0x1002, clock: 0, counter: 1)) == .complete(16))
  #expect(host.bytes[1024] == 0 && host.bytes[1032] == 1)
  #expect(transfer(host, &state, rtcRequest(0x1002, clock: 0, counter: 0)) == .complete(16))
  #expect(host.bytes[1032] == 0)
  #expect(transfer(host, &state, rtcRequest(0x1002, clock: 0, counter: 2)) == .complete(16))
  #expect(host.bytes[1024] == VirtioRTCStatus.unsupported.rawValue)

  #expect(transfer(host, &state, rtcRequest(0x0001, clock: 1)) == .complete(16))
  #expect(host.bytes[1024] == 0 && vword(host.bytes, 1032, 8) == 42)
  #expect(transfer(host, &state, rtcRequest(0x0002, clock: 0, counter: 1)) == .complete(24))
  #expect(host.bytes[1024] == 0 && vword(host.bytes, 1032, 8) == 1_700_000_000_000_000_001)
  #expect(vword(host.bytes, 1040, 8) == 77)

  host.failReads = true
  #expect(transfer(host, &state, rtcRequest(0x0001, clock: 1)) == .complete(16))
  #expect(host.bytes[1024] == VirtioRTCStatus.ioError.rawValue)
}

@Test func rtcMalformedRequestsFailWithoutHostEffectsAndTruncationNeverClaimsBytes() throws {
  let host = ClockPort()
  var state = try #require(VirtioRTCState(clocks: clocks()))
  host.readings = [0: 10]

  var unknown = rtcRequest(0xffff)
  #expect(transfer(host, &state, unknown) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.unsupported.rawValue)

  unknown[2] = 1
  #expect(transfer(host, &state, unknown) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.invalid.rawValue)

  #expect(transfer(host, &state, rtcRequest(0x0001), requestLength: 15) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.invalid.rawValue)
  #expect(transfer(host, &state, rtcRequest(0x0001), writeLength: 1) == .complete(1))
  #expect(host.bytes[1024] == VirtioRTCStatus.invalid.rawValue)
  #expect(transfer(host, &state, rtcRequest(0x0001), writeLength: 0) == .complete(0))

  // Additional device-readable bytes are ignored, including nonzero bytes.
  var longRead = rtcRequest(0x0001)
  longRead[23] = 99
  #expect(
    VirtioRTC.requestTransfer(
      segments: [
        Segment(address: 100, length: 24, writable: false),
        Segment(address: 200, length: 1000, writable: false),
        Segment(address: 1024, length: 24, writable: true),
      ],
      state: &state, alarmNegotiated: true, host: host) == .complete(16))
  #expect(host.bytes[1024] == 0 && vword(host.bytes, 1032, 8) == 10)

  // A direction violation is a malformed descriptor chain, not an RTC error
  // response; no clock read occurs while the chain is rejected.
  host.failReads = true
  #expect(
    VirtioRTC.requestTransfer(
      segments: [
        Segment(address: 1024, length: 24, writable: true),
        Segment(address: 100, length: 24, writable: false),
      ],
      state: &state, alarmNegotiated: true, host: host) == .invalid)
}

@Test func rtcAlarmControlIsAtomicAndExpirationUsesOneNotification() throws {
  let host = ClockPort()
  var state = try #require(VirtioRTCState(clocks: clocks()))
  host.readings = [0: 100]

  // The alarm messages are absent unless both the feature was negotiated and
  // this clock advertises alarm support.
  #expect(transfer(host, &state, rtcRequest(0x1003), alarmNegotiated: false) == .complete(24))
  #expect(host.bytes[1024] == VirtioRTCStatus.noDevice.rawValue)
  #expect(transfer(host, &state, rtcRequest(0x1003, clock: 1)) == .complete(24))
  #expect(host.bytes[1024] == VirtioRTCStatus.noDevice.rawValue)

  // A host-side definite failure leaves the prior time, enablement and pending
  // expiration untouched.
  host.alarmAnswers = [.failure]
  #expect(transfer(host, &state, rtcRequest(0x1004, alarm: 500, flags: 1)) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.ioError.rawValue)
  #expect(state.alarms[0].time == 0 && !state.alarms[0].enabled)
  #expect(host.alarmWrites.count == 1)
  #expect(host.alarmWrites[0].0 == 0 && host.alarmWrites[0].1 == 500 && host.alarmWrites[0].2)

  // An incoherent host answer is failure too: a disable request may not create
  // an enabled software alarm that the host does not own.
  host.alarmAnswers = [.armed]
  #expect(transfer(host, &state, rtcRequest(0x1004, alarm: 700, flags: 0)) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.ioError.rawValue)
  #expect(state.alarms[0].time == 0 && !state.alarms[0].enabled)

  // An already-reached alarm is accepted and becomes pending synchronously.
  #expect(transfer(host, &state, rtcRequest(0x1004, alarm: 50, flags: 1)) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.ok.rawValue)
  #expect(state.alarms[0].time == 50 && state.alarms[0].enabled)
  #expect(state.alarms[0].expirationPending)
  #expect(host.schedules.contains { $0.0 == 1 && !$0.1 })

  let spans = [Segment(address: 1200, length: 16, writable: true)]
  #expect(VirtioRTC.alarmTransfer(segments: spans, state: &state, host: host) == .complete(16))
  #expect(vword(host.bytes, 1200, 2) == 0x2000)
  #expect(vword(host.bytes, 1208, 2) == 0)
  #expect(!state.alarms[0].expirationPending)
  #expect(VirtioRTC.alarmTransfer(segments: spans, state: &state, host: host) == .waitForHost)

  // Replacing or disabling an alarm is one host operation. Disable discards an
  // unsent expiration before the successful response is published.
  state.alarms[0].expirationPending = true
  #expect(transfer(host, &state, rtcRequest(0x1005, flags: 0)) == .complete(8))
  #expect(host.bytes[1024] == VirtioRTCStatus.ok.rawValue)
  #expect(state.alarms[0].time == 50 && !state.alarms[0].enabled)
  #expect(!state.alarms[0].expirationPending)
  #expect(host.alarmWrites.last?.0 == 0 && host.alarmWrites.last?.1 == 50 && host.alarmWrites.last?.2 == false)

  #expect(transfer(host, &state, rtcRequest(0x1003)) == .complete(24))
  #expect(host.bytes[1024] == 0 && vword(host.bytes, 1032, 8) == 50)
  #expect(host.bytes[1040] == 0)
}

@Test func rtcPciQueuesServeRequestsAndRetainAlarmBuffers() throws {
  let host = ClockPort()
  host.readings[0] = 100
  let device = try #require(VirtioRTC(queueSize: 4, vectors: 3, clocks: clocks(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 1))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  // Queue 0: descriptor 0, driver 128, device 256. Queue 1: descriptor 512,
  // driver 640, device 768. Both are four-entry split rings in one VM.
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinCount == 2)

  // Post one alarmq buffer before any expiration. It remains device-owned and
  // unpublished rather than being consumed as an empty notification.
  host.put(512, 1200, 8)
  host.put(520, 16, 4)
  host.put(524, 2, 2)
  host.put(642, 1, 2)
  #expect(put(4096 + 4, 2, 1))
  #expect(host.load16Acquire(770) == 0)

  // A SET_ALARM request whose time is already reached completes on the
  // requestq, then the retained alarmq buffer carries exactly one notification.
  let command = rtcRequest(0x1004, alarm: 50, flags: 1)
  for (index, byte) in command.enumerated() { host.bytes[1500 + index] = byte }
  host.put(0, 1500, 8)
  host.put(8, 24, 4)
  host.put(12, 1, 2)
  host.put(14, 1, 1)
  host.put(16, 1024, 8)
  host.put(24, 24, 4)
  host.put(28, 2, 2)
  host.put(130, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.bytes[1024] == VirtioRTCStatus.ok.rawValue)
  #expect(host.load16Acquire(258) == 1)

  #expect(device.resume(queue: 1))
  #expect(vword(host.bytes, 1200, 2) == 0x2000 && vword(host.bytes, 1208, 2) == 0)
  #expect(host.load16Acquire(770) == 1)
  #expect(vword(host.bytes, 776, 4) == 16)
  #expect(host.line)

  // The stopped record carries the enabled alarm itself. A restore recreates
  // exactly one host generation for it and reproduces the same device record.
  let stopped = try #require(device.function.stoppedState())
  let restoredHost = ClockPort()
  restoredHost.readings[0] = 0
  let restored = try #require(VirtioRTC(queueSize: 4, vectors: 3, clocks: clocks(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(stopped))
  #expect(restoredHost.alarmWrites.count == 1)
  #expect(restoredHost.alarmWrites[0].0 == 0)
  #expect(restoredHost.alarmWrites[0].1 == 50)
  #expect(restoredHost.alarmWrites[0].2)
  #expect(restored.function.stoppedState() == stopped)
}

@Test func rtcRingResetCancelsOnlyTheAlarmQueueEpoch() throws {
  let host = ClockPort()
  host.readings[0] = 100
  let device = try #require(VirtioRTC(queueSize: 4, vectors: 3, clocks: clocks(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 1))
  try #require(put(8, 4, 1) && put(12, 4, 0x101))  // VERSION_1 and RING_RESET
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))

  // Retain one empty alarmq buffer, then make an alarm already expired. The
  // expiration is completed device state while the buffer is only ring state.
  host.put(512, 1200, 8)
  host.put(520, 16, 4)
  host.put(524, 2, 2)
  host.put(642, 1, 2)
  #expect(put(4096 + 4, 2, 1))
  let command = rtcRequest(0x1004, alarm: 50, flags: 1)
  for (index, byte) in command.enumerated() { host.bytes[1500 + index] = byte }
  host.put(0, 1500, 8)
  host.put(8, 24, 4)
  host.put(12, 1, 2)
  host.put(14, 1, 1)
  host.put(16, 1024, 8)
  host.put(24, 24, 4)
  host.put(28, 2, 2)
  host.put(130, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.bytes[1024] == VirtioRTCStatus.ok.rawValue)

  // Queue reset cancels the old buffer epoch without consuming it. Re-enabling
  // the same logical alarmq at new addresses exposes the still-pending alarm
  // exactly once; alarm ownership is not ring state and is not reset.
  try #require(put(22, 2, 1))
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(host.load16Acquire(770) == 0)
  #expect(!device.resume(queue: 1))
  try #require(put(32, 8, 2048) && put(40, 8, 2176) && put(48, 8, 2304))
  try #require(put(28, 2, 1))
  host.put(2048, 2500, 8)
  host.put(2056, 16, 4)
  host.put(2060, 2, 2)
  host.put(2178, 1, 2)
  #expect(put(4096 + 4, 2, 1))
  #expect(vword(host.bytes, 2500, 2) == 0x2000)
  #expect(vword(host.bytes, 2508, 2) == 0)
  #expect(host.load16Acquire(2306) == 1)
  #expect(host.alarmWrites.count == 1)
}


private func alarmFreeClocks() throws -> [VirtioRTCClock] {
  [
    try #require(VirtioRTCClock(kind: .utc, alarm: false, crossCounters: [])),
    try #require(VirtioRTCClock(kind: .monotonic, alarm: false, crossCounters: [])),
  ]
}

@Test func rtcAlarmFreeDeviceStoppedStateRestoresItsRequestQueue() throws {
  let host = ClockPort()
  host.readings[0] = 100
  let device = try #require(VirtioRTC(queueSize: 4, vectors: 2, clocks: alarmFreeClocks(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinCount == 1)

  let state = try #require(device.function.stoppedState())
  let restoredHost = ClockPort()
  let restored = try #require(
    VirtioRTC(queueSize: 4, vectors: 2, clocks: alarmFreeClocks(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restoredHost.pinCount == 1)
  #expect(restored.function.stoppedState() == state)

  let alarmed = try #require(VirtioRTC(queueSize: 4, vectors: 3, clocks: clocks(), host: ClockPort()))
  #expect(alarmed.function.stoppedState() != nil)
}

#if os(Linux) && arch(x86_64)
  @Test func linuxPrecisionClockReadsTheHostsUtcAndMonotonicClocks() throws {
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: bytes)
    let lane = Lane()
    let port = PrecisionClock(memory: ram, lane: lane, deliver: { _, _ in true })
    let utc = try #require(VirtioRTCClock(kind: .utc, alarm: false, crossCounters: []))
    let monotonic = try #require(
      VirtioRTCClock(kind: .monotonic, alarm: false, crossCounters: []))

    let utcReading = try #require(port.clockReading(clockID: 0, clock: utc))
    let firstMonotonic = try #require(port.clockReading(clockID: 1, clock: monotonic))
    let secondMonotonic = try #require(port.clockReading(clockID: 1, clock: monotonic))
    #expect(utcReading != 0)
    #expect(secondMonotonic >= firstMonotonic)
    #expect(
      port.crossTimestamp(clockID: 0, clock: utc, counter: .x86Tsc) == nil)

    // With a host counter clock the same machine-time sample is the
    // monotonic reading and both clocks' cross-timestamps. A UTC stamp is
    // absent when the sample carries no realtime half, and no other counter
    // is invented.
    let timeSample = TvmmHostTimeSample(realtime: 1_700_000_000_000_000_001, monotonic: 42)
    let sample = TvmmHostClockSample(realtime: 1_700_000_000_000_000_001, monotonic: 42, counterCycles: 77)
    let stamped = PrecisionClock(
      memory: ram, lane: lane, deliver: { _, _ in true },
      machineClock: { timeSample }, counterClock: { sample })
    #expect(stamped.clockReading(clockID: 1, clock: monotonic) == 42)
    #expect(
      stamped.crossTimestamp(clockID: 1, clock: monotonic, counter: .x86Tsc)
        == VirtioRTCCrossTimestamp(clockReading: 42, counterCycles: 77))
    #expect(
      stamped.crossTimestamp(clockID: 0, clock: utc, counter: .x86Tsc)
        == VirtioRTCCrossTimestamp(clockReading: 1_700_000_000_000_000_001, counterCycles: 77))
    #expect(stamped.crossTimestamp(clockID: 1, clock: monotonic, counter: .armVirtualCount) == nil)
    let monotonicOnly = TvmmHostClockSample(realtime: nil, monotonic: 43, counterCycles: 78)
    let stampedMonotonic = PrecisionClock(
      memory: ram, lane: lane, deliver: { _, _ in true }, counterClock: { monotonicOnly })
    #expect(stampedMonotonic.crossTimestamp(clockID: 0, clock: utc, counter: .x86Tsc) == nil)

    // Ordinary monotonic readings use the machine clock directly. They do
    // not pay for the counter translation only a cross-timestamp needs.
    let counterTranslations = Mutex(0)
    let split = PrecisionClock(
      memory: ram, lane: lane, deliver: { _, _ in true },
      machineClock: { timeSample },
      counterClock: {
        counterTranslations.withLock { $0 += 1 }
        return sample
      })
    #expect(split.clockReading(clockID: 1, clock: monotonic) == 42)
    #expect(counterTranslations.withLock { $0 } == 0)
    #expect(split.crossTimestamp(clockID: 1, clock: monotonic, counter: .x86Tsc) != nil)
    #expect(counterTranslations.withLock { $0 } == 1)

    // Bounded translation noise never makes the architectural counter move
    // backwards in request order. Device reset does not reset the machine's
    // hardware counter, so that ordering survives the reset as well.
    let decreasingCounter = Mutex<UInt64>(100)
    let decreasing = PrecisionClock(
      memory: ram, lane: lane, deliver: { _, _ in true },
      counterClock: {
        decreasingCounter.withLock { cycles in
          defer { cycles -= 1 }
          return TvmmHostClockSample(realtime: nil, monotonic: 44, counterCycles: cycles)
        }
      })
    let firstDecreasing = try #require(
      decreasing.crossTimestamp(clockID: 1, clock: monotonic, counter: .x86Tsc))
    let secondDecreasing = try #require(
      decreasing.crossTimestamp(clockID: 1, clock: monotonic, counter: .x86Tsc))
    #expect(secondDecreasing.counterCycles == firstDecreasing.counterCycles)
    #expect(decreasing.reset())
    let afterReset = try #require(
      decreasing.crossTimestamp(clockID: 1, clock: monotonic, counter: .x86Tsc))
    #expect(afterReset.counterCycles == firstDecreasing.counterCycles)

    // A monotonic alarm is armed in the machine counter clock's time base,
    // not in the host's unrelated CLOCK_MONOTONIC epoch.
    let alarmedMonotonic = try #require(
      VirtioRTCClock(kind: .monotonic, alarm: true, crossCounters: []))
    var armedMonotonic = false
    if case .armed = stamped.setAlarm(
      clockID: 1, clock: alarmedMonotonic, time: 100, enabled: true)
    { armedMonotonic = true }
    #expect(armedMonotonic)
    stamped.stopAlarms()

    // The hosted clock owns real alarm generations. An already passed time
    // expires atomically, a future time arms, and disable consumes that
    // generation. A clock profile that does not offer alarms still fails.
    let alarmedUTC = try #require(VirtioRTCClock(kind: .utc, alarm: true, crossCounters: []))
    var expired = false
    if case .expired = port.setAlarm(clockID: 0, clock: alarmedUTC, time: 1, enabled: true) {
      expired = true
    }
    #expect(expired)

    let now = try #require(port.clockReading(clockID: 0, clock: alarmedUTC))
    var armed = false
    if case .armed = port.setAlarm(
      clockID: 0, clock: alarmedUTC, time: now + 500_000_000, enabled: true)
    { armed = true }
    #expect(armed)
    var disabled = false
    if case .disabled = port.setAlarm(
      clockID: 0, clock: alarmedUTC, time: now + 500_000_000, enabled: false)
    { disabled = true }
    #expect(disabled)
    var refused = false
    if case .failure = port.setAlarm(
      clockID: 0, clock: utc, time: now + 500_000_000, enabled: true)
    { refused = true }
    #expect(refused)
    port.stopAlarms()
  }

  @Test func linuxPrecisionClockAlarmWorkerFiresOnlyCurrentGenerations() throws {
    let fired = Mutex<[(UInt16, UInt64)]>([])
    let worker = try #require(
      PrecisionClockAlarmWorker { clockID, generation, _ in
        fired.withLock { $0.append((clockID, generation)) }
      })
    defer { worker.stop() }

    var time = timespec()
    #expect(clock_gettime(CLOCK_MONOTONIC, &time) == 0)
    let now = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    worker.arm(
      clockID: 1,
      alarm: PrecisionClockAlarmWorker.Alarm(
        kind: .monotonic, time: now + 20_000_000, generation: 42))

    let gaveUp = now + 2_000_000_000
    while fired.withLock({ $0.isEmpty }) {
      #expect(clock_gettime(CLOCK_MONOTONIC, &time) == 0)
      let current = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
      #expect(current < gaveUp)
      if current >= gaveUp { break }
      usleep(1_000)
    }
    var observed = fired.withLock { $0 }
    #expect(observed.count == 1)
    #expect(observed.first?.0 == 1)
    #expect(observed.first?.1 == 42)

    #expect(clock_gettime(CLOCK_MONOTONIC, &time) == 0)
    let cancelledAt = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    worker.arm(
      clockID: 2,
      alarm: PrecisionClockAlarmWorker.Alarm(
        kind: .monotonic, time: cancelledAt + 20_000_000, generation: 7))
    worker.cancel(clockID: 2)
    usleep(50_000)
    observed = fired.withLock { $0 }
    #expect(observed.count == 1)
    #expect(observed.first?.0 == 1)
    #expect(observed.first?.1 == 42)

    // Replacing one clock's pending alarm discards the older worker entry;
    // only the replacement's generation expires.
    #expect(clock_gettime(CLOCK_MONOTONIC, &time) == 0)
    let replacedAt = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    worker.arm(
      clockID: 3,
      alarm: PrecisionClockAlarmWorker.Alarm(
        kind: .monotonic, time: replacedAt + 20_000_000, generation: 8))
    worker.arm(
      clockID: 3,
      alarm: PrecisionClockAlarmWorker.Alarm(
        kind: .monotonic, time: replacedAt + 30_000_000, generation: 9))
    let replacementGaveUp = replacedAt + 2_000_000_000
    while fired.withLock({ $0.count == 1 }) {
      #expect(clock_gettime(CLOCK_MONOTONIC, &time) == 0)
      let current = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
      #expect(current < replacementGaveUp)
      if current >= replacementGaveUp { break }
      usleep(1_000)
    }
    observed = fired.withLock { $0 }
    #expect(observed.count == 2)
    #expect(observed.last?.0 == 3)
    #expect(observed.last?.1 == 9)
  }
#endif

@Test func rtcRequestCostDoesNotGrowWithRequestHistory() throws {
  let host = ClockPort()
  var state = try #require(VirtioRTCState(clocks: clocks()))
  host.readings = [0: 1_000_000_000, 1: 2_000]
  host.crosses[0] = VirtioRTCCrossTimestamp(clockReading: 1_000_000_000, counterCycles: 9)
  let requests = [rtcRequest(0x0001), rtcRequest(0x0002, counter: 1), rtcRequest(0x1000)]
  let iterations = 2_000
  let batch = 250
  var batchTimes: [UInt64] = []
  var checksum: UInt64 = 0
  var start = rtcMonotonicNanoseconds()

  for iteration in 0..<iterations {
    let result = transfer(host, &state, requests[iteration % requests.count])
    if case .complete(let used) = result { checksum = checksum &+ used }
    checksum = checksum &+ UInt64(host.bytes[1024])
    if (iteration + 1) % batch == 0 {
      let end = rtcMonotonicNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }

  #expect(checksum != 0)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("rtc request batch times (ns per \(batch)): \(batchTimes)")
  #expect(late <= max(early * 2, 500_000))
  #expect(Double(late) / Double(batch) < 50_000)
}
