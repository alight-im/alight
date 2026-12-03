// One HID over I2C device: brought up through its reset, then served one
// read per interrupt. Everything above the bus (the report descriptor, the
// checks on every report, the ring to the input service) is `HIDInputDevice`.

import HIDInput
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

public struct I2CHIDDevice: ~Copyable {
  public enum Phase: Equatable, Sendable { case running, asleep, failed }

  /// How long a device may take to answer a reset (specification 7.2.1).
  public static let resetMilliseconds: UInt64 = 5000
  /// Unreadable inputs in a row before the driver resets the device, and
  /// again that many after the reset before it gives the device up.
  public static let malformedLimit = 8

  public private(set) var device: HIDInputDevice<I2CHIDTransport>
  private let transport: I2CHIDTransport
  public private(set) var phase = Phase.running
  public private(set) var counters = I2CHIDCounters()
  private var malformedRun = 0
  /// The driver asked for a reset after a run of unreadable inputs and has
  /// not seen the device say it is over.
  private var recovering = false

  public var descriptor: I2CHIDDescriptor { transport.descriptor }

  /// Brings the device up: reads its HID descriptor, powers it on, resets
  /// it, waits for the reset to be over, then reads and checks the report
  /// descriptor. Fails closed: a device that does not get through all of
  /// it is left alone.
  public init(
    bus: any I2CDeviceEndpoint, descriptorRegister: UInt16, bringUp: borrowing some I2CHIDBringUp,
    writer: consuming InputReportWriter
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
    device = try HIDInputDevice(transport: transport, writer: writer)
    self.transport = transport
    counters.resets = 1
  }

  /// The device raised its interrupt: reads what it has, once. A failure is
  /// final: the device is gone (`deviceRemoved`) or was given up
  /// (`hardware`), and its interrupt should stay masked.
  public mutating func interrupt(timestampNanoseconds: UInt64) -> Result<I2CHIDService, DriverError>
  {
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
      if case .failure(.deviceRemoved) = device.selectNativeMode() {
        phase = .failed
        return .failure(.deviceRemoved)
      }
      return .success(.reset)
    case .success(.empty):
      malformedRun = 0
      return .success(.nothing)
    case .success(.report(let report)):
      malformedRun = 0
      switch device.received(report, timestampNanoseconds: timestampNanoseconds) {
      case .success(let notifyPeer):
        counters.delivered += 1
        return .success(.delivered(notifyPeer: notifyPeer))
      case .failure(.malformed):
        counters.refused += 1
      case .failure(.dropped), .failure(.ringFailed):
        counters.dropped += 1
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
  public mutating func sleep() -> Result<Void, DriverError> {
    guard phase == .running else { return .failure(.invalidRequest("device is not running")) }
    if case .failure(let error) = transport.setPower(on: false) { return .failure(error) }
    phase = .asleep
    return .success(())
  }

  /// Wakes the device. One that lost power meanwhile says so with a reset,
  /// which `interrupt` answers by setting it up again.
  public mutating func wake() -> Result<Void, DriverError> {
    guard phase == .asleep else { return .failure(.invalidRequest("device is not asleep")) }
    if case .failure(let error) = transport.setPower(on: true) { return .failure(error) }
    phase = .running
    return .success(())
  }
}
