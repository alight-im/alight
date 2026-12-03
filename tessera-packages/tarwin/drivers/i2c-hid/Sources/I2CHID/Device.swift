// One HID over I2C device: brought up through its reset, then served one
// read per interrupt. `I2CHIDLink` is the bus under any such device.
// Everything above it (the report descriptor, the checks on every report,
// the ring to the service) is `HIDInputDevice` for an input device
// (`I2CHIDDevice`) and `HIDSensorHub` for a sensor hub (`I2CHIDSensorDevice`).

import HIDInput
import HIDSensors
import I2CBus
import TarwinDeviceKit
import TarwinIPC

/// What bring-up needs from the driver's process while it waits for the
/// device to say its reset is over.
public protocol I2CHIDBringUp {
  /// Waits until the device's interrupt is delivered, or `milliseconds`
  /// pass. True when it was delivered.
  func awaitInterrupt(milliseconds: UInt32) -> Bool
  /// The device was read after a delivery: the interrupt may be unmasked.
  func interruptHandled()
  /// The monotonic time.
  func nanoseconds() -> UInt64
}

/// What one interrupt came to.
public enum I2CHIDService: Equatable, Sendable {
  /// A report reached the ring; `notifyPeer` says its reader sleeps.
  case delivered(notifyPeer: Bool)
  /// Nothing reached the ring: the device had nothing, or what it sent is
  /// not a report its descriptor declares, or the ring was full.
  case nothing
  /// The device reset itself and was set up again.
  case reset
}

public struct I2CHIDCounters: Equatable, Sendable {
  public var delivered: UInt64 = 0
  /// Reports the descriptor does not declare, or shorter than declared.
  public var refused: UInt64 = 0
  /// Reports that found the ring full.
  public var dropped: UInt64 = 0
  /// Reads whose length field the device could not have meant.
  public var malformed: UInt64 = 0
  /// Resets, the device's own and those the driver asked for.
  public var resets: UInt64 = 0
}

public enum I2CHIDPhase: Equatable, Sendable { case running, asleep, failed }

/// The bus side of a device that has been reset: what its interrupt is
/// read into, with the recovery of a device that cannot be read.
public struct I2CHIDLink: Sendable {
  /// How long a device may take to answer a reset (specification 7.2.1).
  public static let resetMilliseconds: UInt64 = 5000
  /// Unreadable inputs in a row before the driver resets the device, and
  /// again that many after the reset before it gives the device up.
  public static let malformedLimit = 8

  /// What one read of the device's input came to.
  public enum Read: Equatable, Sendable {
    case report([UInt8])
    /// The device says it has been reset: what was set in it is gone.
    case reset
    case nothing
  }

  public let transport: I2CHIDTransport
  public private(set) var phase = I2CHIDPhase.running
  public internal(set) var counters = I2CHIDCounters()
  private var malformedRun = 0
  /// The driver asked for a reset after a run of unreadable inputs and has
  /// not seen the device say it is over.
  private var recovering = false

  /// Reads the device's HID descriptor, powers it on, resets it and waits
  /// for the reset to be over. Fails closed: a device that does not get
  /// through all of it is left alone.
  public init(
    bus: any I2CDeviceEndpoint, descriptorRegister: UInt16, bringUp: borrowing some I2CHIDBringUp
  ) throws(DriverError) {
    let transport = try I2CHIDTransport(bus: bus, descriptorRegister: descriptorRegister)
    try transport.setPower(on: true).get()
    try transport.reset().get()
    let deadline = bringUp.nanoseconds() &+ Self.resetMilliseconds * 1_000_000
    var over = false
    while !over {
      let now = bringUp.nanoseconds()
      guard now < deadline else { throw .deviceNotResponding }
      let left = (deadline - now + 999_999) / 1_000_000
      guard bringUp.awaitInterrupt(milliseconds: UInt32(min(left, Self.resetMilliseconds))) else {
        throw .deviceNotResponding
      }
      let input = transport.readInput()
      bringUp.interruptHandled()
      switch input {
      case .success(.reset): over = true
      case .failure(.deviceRemoved): throw .deviceRemoved
      // A report from before the reset, or a read the device was not ready
      // for: the time limit bounds how long this goes on.
      case .success, .failure: break
      }
    }
    self.transport = transport
    counters.resets = 1
  }

  /// The device raised its interrupt: reads what it has, once. A failure is
  /// final: the device is gone (`deviceRemoved`) or was given up
  /// (`hardware`), and its interrupt should stay masked.
  public mutating func read() -> Result<Read, DriverError> {
    guard phase == .running else {
      return .failure(.invalidRequest("device is not running"))
    }
    switch transport.readInput() {
    case .failure(.deviceRemoved):
      phase = .failed
      return .failure(.deviceRemoved)
    case .failure:
      // The line stays up for as long as the device thinks it has something
      // to say, so a device that cannot be read would interrupt for ever.
      counters.malformed += 1
      malformedRun += 1
      guard malformedRun >= Self.malformedLimit else { return .success(.nothing) }
      malformedRun = 0
      if !recovering, case .success = transport.reset() {
        recovering = true
        return .success(.nothing)
      }
      phase = .failed
      return .failure(.hardware(0, "device keeps sending input that cannot be read"))
    case .success(.reset):
      // Reset, asked for or not: what the driver had set is gone.
      counters.resets += 1
      malformedRun = 0
      recovering = false
      return .success(.reset)
    case .success(.empty):
      malformedRun = 0
      return .success(.nothing)
    case .success(.report(let report)):
      malformedRun = 0
      return .success(.report(report))
    }
  }

  /// The device went away while it was being set up again.
  mutating func removed() -> DriverError {
    phase = .failed
    return .deviceRemoved
  }

  /// Puts the device in its sleep state. It keeps its settings and may
  /// still raise its interrupt, which is how it wakes the system.
  public mutating func sleep() -> Result<Void, DriverError> {
    guard phase == .running else { return .failure(.invalidRequest("device is not running")) }
    if case .failure(let error) = transport.setPower(on: false) { return .failure(error) }
    phase = .asleep
    return .success(())
  }

  /// Wakes the device. One that lost power meanwhile says so with a reset.
  public mutating func wake() -> Result<Void, DriverError> {
    guard phase == .asleep else { return .failure(.invalidRequest("device is not asleep")) }
    if case .failure(let error) = transport.setPower(on: true) { return .failure(error) }
    phase = .running
    return .success(())
  }
}

public struct I2CHIDDevice: ~Copyable {
  public typealias Phase = I2CHIDPhase

  public static var resetMilliseconds: UInt64 { I2CHIDLink.resetMilliseconds }
  public static var malformedLimit: Int { I2CHIDLink.malformedLimit }

  public private(set) var device: HIDInputDevice<I2CHIDTransport>
  private var link: I2CHIDLink
  public var phase: Phase { link.phase }
  public var counters: I2CHIDCounters { link.counters }
  public var descriptor: I2CHIDDescriptor { link.transport.descriptor }

  /// Brings the device up: reads its HID descriptor, powers it on, resets
  /// it, waits for the reset to be over, then reads and checks the report
  /// descriptor. Fails closed: a device that does not get through all of
  /// it is left alone.
  public init(
    bus: any I2CDeviceEndpoint, descriptorRegister: UInt16, bringUp: borrowing some I2CHIDBringUp,
    writer: consuming InputReportWriter
  ) throws(DriverError) {
    let link = try I2CHIDLink(bus: bus, descriptorRegister: descriptorRegister, bringUp: bringUp)
    device = try HIDInputDevice(transport: link.transport, writer: writer)
    self.link = link
  }

  /// Brings up a device that has been reset and whose report descriptor
  /// the driver has read already.
  public init(
    link: I2CHIDLink, reportDescriptor: [UInt8], writer: consuming InputReportWriter
  ) throws(DriverError) {
    device = try HIDInputDevice(
      transport: link.transport, descriptorBytes: reportDescriptor, writer: writer)
    self.link = link
  }

  /// The device raised its interrupt: reads what it has, once. A failure is
  /// final: the device is gone (`deviceRemoved`) or was given up
  /// (`hardware`), and its interrupt should stay masked.
  public mutating func interrupt(timestampNanoseconds: UInt64) -> Result<I2CHIDService, DriverError>
  {
    switch link.read() {
    case .failure(let error): return .failure(error)
    case .success(.nothing): return .success(.nothing)
    case .success(.reset):
      if case .failure(.deviceRemoved) = device.selectNativeMode() {
        return .failure(link.removed())
      }
      return .success(.reset)
    case .success(.report(let report)):
      switch device.received(report, timestampNanoseconds: timestampNanoseconds) {
      case .success(let notifyPeer):
        link.counters.delivered += 1
        return .success(.delivered(notifyPeer: notifyPeer))
      case .failure(.malformed):
        link.counters.refused += 1
      case .failure(.dropped), .failure(.ringFailed):
        link.counters.dropped += 1
      }
      return .success(.nothing)
    }
  }

  /// Sends an output or feature report the descriptor declares.
  public mutating func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError> {
    guard phase == .running else { return .failure(.invalidRequest("device is not running")) }
    return device.send(bytes, kind: kind)
  }

  /// Reads a feature or input report on request.
  public mutating func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError>
  {
    guard phase == .running else { return .failure(.invalidRequest("device is not running")) }
    return device.read(kind, reportID: reportID)
  }

  /// Puts the device in its sleep state. It keeps its settings and may
  /// still raise its interrupt, which is how it wakes the system.
  public mutating func sleep() -> Result<Void, DriverError> { link.sleep() }

  /// Wakes the device. One that lost power meanwhile says so with a reset,
  /// which `interrupt` answers by setting it up again.
  public mutating func wake() -> Result<Void, DriverError> { link.wake() }
}

/// A sensor hub behind HID over I2C: the same bus, with `HIDSensorHub`
/// above it and the sensor service at the other end of the ring.
public struct I2CHIDSensorDevice: ~Copyable {
  public private(set) var hub: HIDSensorHub<I2CHIDTransport>
  private var link: I2CHIDLink
  public var counters: I2CHIDCounters { link.counters }
  public var descriptor: I2CHIDDescriptor { link.transport.descriptor }
  /// `asleep` while the system sleeps, also when the device itself was
  /// left on for a sensor that is to wake the system.
  public var phase: I2CHIDPhase {
    link.phase == .running && hub.suspended ? .asleep : link.phase
  }
  /// The device itself is in its sleep state (SET_POWER).
  public var poweredDown: Bool { link.phase == .asleep }

  /// Brings up a hub that has been reset and whose report descriptor the
  /// driver has read already. Every sensor is switched off.
  public init(
    link: I2CHIDLink, reportDescriptor: [UInt8], writer: consuming SensorSampleWriter
  ) throws(DriverError) {
    hub = try HIDSensorHub(
      transport: link.transport, descriptorBytes: reportDescriptor, writer: writer)
    self.link = link
  }

  /// The device raised its interrupt: reads what it has, once. A sample of
  /// a sensor nobody asked for samples is read and left out. A failure is
  /// final, as for an input device.
  public mutating func interrupt(timestampNanoseconds: UInt64) -> Result<I2CHIDService, DriverError>
  {
    switch link.read() {
    case .failure(let error): return .failure(error)
    case .success(.nothing): return .success(.nothing)
    case .success(.reset):
      // The sensors are as the firmware leaves them: every request is put
      // in force again.
      if case .failure(.deviceRemoved) = hub.restore() { return .failure(link.removed()) }
      return .success(.reset)
    case .success(.report(let report)):
      switch hub.received(report, timestampNanoseconds: timestampNanoseconds) {
      case .success(let notifyPeer):
        link.counters.delivered += 1
        return .success(.delivered(notifyPeer: notifyPeer))
      case .failure(.malformed):
        link.counters.refused += 1
      case .failure(.dropped), .failure(.ringFailed):
        link.counters.dropped += 1
      case .failure(.unknownSensor), .failure(.disabled), .failure(.notReady), .failure(.noValue):
        break  // Counted by the hub.
      }
      return .success(.nothing)
    }
  }

  /// Sets how one sensor reports.
  public mutating func configure(sensor: Int, _ request: SensorRequest)
    -> Result<SensorSetting, DriverError>
  {
    guard link.phase == .running, !hub.suspended else {
      return .failure(.invalidRequest("device is not running"))
    }
    let result = hub.configure(sensor: sensor, request)
    if case .failure(.deviceRemoved) = result { _ = link.removed() }
    return result
  }

  public func setting(sensor: Int) -> Result<SensorSetting, DriverError> {
    hub.setting(sensor: sensor)
  }

  private var wakeArmed: Bool {
    for index in hub.sensors.indices {
      if case .success(let setting) = hub.setting(sensor: index), setting.enabled, setting.wake {
        return true
      }
    }
    return false
  }

  /// The system is going to sleep. Sensors asked to wake it keep
  /// reporting and the device stays on for them; with none, every sensor
  /// is switched off and the device is put in its sleep state.
  public mutating func sleep() -> Result<Void, DriverError> {
    guard link.phase == .running, !hub.suspended else {
      return .failure(.invalidRequest("device is not running"))
    }
    switch hub.suspend() {
    case .success: break
    case .failure(.deviceRemoved): return .failure(link.removed())
    case .failure(let error):
      // A sensor that did not take its sleeping state: the hub is put back
      // as it was and the system is told this device cannot sleep.
      if case .failure(.deviceRemoved) = hub.resume() { return .failure(link.removed()) }
      return .failure(error)
    }
    guard !wakeArmed else { return .success(()) }
    if case .failure(let error) = link.sleep() {
      if case .failure(.deviceRemoved) = hub.resume() { return .failure(link.removed()) }
      return .failure(error)
    }
    return .success(())
  }

  /// Wakes the device and puts every sensor's request back in force. A
  /// device that lost power meanwhile says so with a reset, which
  /// `interrupt` answers by doing so again.
  public mutating func wake() -> Result<Void, DriverError> {
    guard hub.suspended, link.phase != .failed else {
      return .failure(.invalidRequest("device is not asleep"))
    }
    if link.phase == .asleep, case .failure(let error) = link.wake() { return .failure(error) }
    switch hub.resume() {
    case .failure(.deviceRemoved): return .failure(link.removed())
    // A sensor that did not take its request back keeps the setting it
    // reports; the hub runs.
    case .success, .failure: return .success(())
    }
  }

  /// The driver is stopping: every sensor is switched off and the device
  /// put in its sleep state, so it stops raising an interrupt nobody takes.
  public mutating func quiesce() -> Result<Void, DriverError> {
    guard link.phase != .failed else { return .failure(.invalidRequest("device is not running")) }
    if link.phase == .asleep { return .success(()) }
    if case .failure(.deviceRemoved) = hub.quiesce() { return .failure(link.removed()) }
    return link.sleep()
  }
}
