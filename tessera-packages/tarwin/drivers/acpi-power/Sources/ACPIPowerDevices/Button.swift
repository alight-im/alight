// The power button (`PNP0C0C`) and the sleep button (`PNP0C0E`) firmware
// describes as devices (ACPI 6.4 section 4.8.2.2.1.2). A press is a HID
// System Control report on the `Input` family's ring, the way every other
// key reaches the input service, so the policy for it lives where the
// policy for keys lives.

import HIDInput
import Synchronization
import TarwinDeviceKit

/// What the button driver's process gives it besides the device's methods.
public protocol ACPIButtonEnvironment: Sendable {
  /// The monotonic time, taken when a notification is handled.
  func timestampNanoseconds() -> UInt64
  /// The producer side of a new ring to the input service for the button
  /// behind `slot`.
  func inputStream(_ slot: DeviceSlotHandle) throws(DriverError) -> InputReportWriter
  /// The input service sleeps on that ring: wake it.
  func signalInput(_ slot: DeviceSlotHandle)
}

public enum ACPIButtonReport {
  /// One input report of one byte: bit 0 System Power Down, bit 1 System
  /// Sleep, bit 2 System Wake Up (HID Usage Tables, Generic Desktop page).
  public static let descriptor: [UInt8] = [
    0x05, 0x01,  // Usage Page (Generic Desktop)
    0x09, 0x80,  // Usage (System Control)
    0xa1, 0x01,  // Collection (Application)
    0x19, 0x81,  //   Usage Minimum (System Power Down)
    0x29, 0x83,  //   Usage Maximum (System Wake Up)
    0x15, 0x00,  //   Logical Minimum (0)
    0x25, 0x01,  //   Logical Maximum (1)
    0x75, 0x01,  //   Report Size (1)
    0x95, 0x03,  //   Report Count (3)
    0x81, 0x02,  //   Input (Data, Variable, Absolute)
    0x75, 0x05,  //   Report Size (5)
    0x95, 0x01,  //   Report Count (1)
    0x81, 0x03,  //   Input (Constant)
    0xc0,  // End Collection
  ]
  static let powerDown: UInt8 = 1 << 0
  static let sleep: UInt8 = 1 << 1
  static let wakeUp: UInt8 = 1 << 2
}

public final class ACPIButton: ACPIPowerUnit, InputDeviceEndpoint {
  public typealias Environment = any ACPIButtonEnvironment
  public static let identities = ["PNP0C0C", "PNP0C0E"]
  public static let driverName = "ACPIButton"
  public static let familyName = InputFamily.familyName
  public static let wakeEvents = ["power-button"]

  struct State: ~Copyable {
    var writer: InputReportWriter
    var phase = ACPIPowerPhase.running
    /// Firmware notified the button while the system slept: that press is
    /// what woke it, and is reported as a wake once resumed.
    var woke = false
    var presses: UInt64 = 0
    var dropped: UInt64 = 0
  }

  private let environment: any ACPIButtonEnvironment
  private let slot: DeviceSlotHandle
  private let log: any DriverLog
  /// The usage a press of this button is.
  private let pressed: UInt8
  private let state: Mutex<State>

  private init(
    environment: any ACPIButtonEnvironment, slot: DeviceSlotHandle, log: any DriverLog,
    pressed: UInt8, writer: consuming sending InputReportWriter
  ) {
    self.environment = environment
    self.slot = slot
    self.log = log
    self.pressed = pressed
    state = Mutex(State(writer: writer))
  }

  public static func start(
    environment: any ACPIButtonEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIButton, DriverError> {
    let sleep = acpiNode(context.node().properties, answersTo: ["PNP0C0E"])
    let unit: ACPIButton
    do throws(DriverError) {
      unit = ACPIButton(
        environment: environment, slot: slot, log: context.log(),
        pressed: sleep ? ACPIButtonReport.sleep : ACPIButtonReport.powerDown,
        writer: try environment.inputStream(slot))
    } catch { return .failure(error) }
    return context.register(node: node, implementation: unit, as: InputFamily.self).map { _ in
      context.setProperty(key: "power.wakeCapable", value: .bool(true))
      return unit
    }
  }

  /// A press and its release: firmware reports that the button was
  /// pressed, never how long it is held. Whether the reader must be woken.
  private func click(_ usage: UInt8, _ state: inout State) -> Bool {
    let timestamp = environment.timestampNanoseconds()
    var wake = false
    for report in [[usage], [0]] as [[UInt8]] {
      switch state.writer.deliver(report, kind: .input, timestampNanoseconds: timestamp) {
      case .delivered(let notifyPeer): wake = wake || notifyPeer
      case .dropped, .failed:
        // The release of a press that was delivered must not be lost
        // alone; the reader sees the loss mark on the next report.
        state.dropped += 1
      }
    }
    state.presses += 1
    return wake
  }

  public func notified(_ value: UInt64) {
    let wake = state.withLock { state -> Bool in
      switch state.phase {
      case .running:
        switch value {
        case ACPIPowerNotification.statusChanged: return click(pressed, &state)
        // The button woke the system (ACPI 6.4 section 5.6.6, device wake).
        case 2: return click(ACPIButtonReport.wakeUp, &state)
        default: return false
        }
      case .suspended:
        state.woke = true
        return false
      case .stopped, .removed: return false
      }
    }
    if wake { environment.signalInput(slot) }
  }

  public func suspend() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .running else { return .failure(ACPIPowerRefusal.notStarted) }
      state.phase = .suspended
      return .success(())
    }
  }

  public func resume() -> Result<Void, DriverError> {
    let wake = state.withLock { state -> Bool? in
      guard state.phase == .suspended else { return nil }
      state.phase = .running
      guard state.woke else { return false }
      state.woke = false
      return click(ACPIButtonReport.wakeUp, &state)
    }
    guard let wake else { return .failure(.invalidRequest("device is not suspended")) }
    if wake { environment.signalInput(slot) }
    return .success(())
  }

  public func close(removed: Bool) {
    state.withLock { $0.phase = removed ? .removed : .stopped }
  }

  public func summary() -> String {
    state.withLock { "phase \($0.phase) presses \($0.presses) dropped \($0.dropped)" }
  }

  // MARK: Input family

  public var reportDescriptor: [UInt8] { ACPIButtonReport.descriptor }

  /// The button takes no report.
  public func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError> {
    .failure(.invalidRequest("the button has no output or feature report"))
  }

  /// The button as it is now: never held, since firmware reports presses
  /// and not the state.
  public func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError> {
    guard kind == .input, reportID == 0 else {
      return .failure(.invalidRequest("the button has one input report"))
    }
    return state.withLock { state in
      state.phase == .stopped || state.phase == .removed ? .failure(.deviceRemoved) : .success([0])
    }
  }
}
