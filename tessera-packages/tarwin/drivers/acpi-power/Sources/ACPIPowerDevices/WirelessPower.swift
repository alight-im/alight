// Wireless Power Calibration devices (`ACPI0014`, ACPI 6.4 section 10.5):
// firmware's operational state and polling cadence, plus the exact action
// family of each notification. Participant-radio lookup and the power action
// itself remain machine composition.

import Synchronization
import TarwinDeviceKit

/// The operational control state `_WPC` reports.
public enum WirelessPowerControlState: UInt32, Equatable, Sendable {
  case directProximityPowerControl = 0
  case interferenceMitigationControl = 1
  case operationalBandChangeControl = 2
}

/// The action family encoded by a Wireless Power Calibration notification.
public enum WirelessPowerEventKind: UInt8, Equatable, Sendable {
  case proximityPowerCalibration = 0
  case wifiBluetoothInterferenceMitigation = 1
  case wifiCellularInterferenceMitigation = 2
  case bluetoothCellularInterferenceMitigation = 3

  /// The exact Notify values ACPI defines. Values reserved inside each
  /// action family are not events and must never be guessed as one.
  public init?(notifyValue: UInt64) {
    switch notifyValue {
    case 0x80: self = .proximityPowerCalibration
    case 0x81: self = .wifiBluetoothInterferenceMitigation
    case 0x86: self = .wifiCellularInterferenceMitigation
    case 0x91: self = .bluetoothCellularInterferenceMitigation
    default: return nil
    }
  }
}

/// Current wireless-power calibration evidence. `pollingTenthsSeconds` is
/// exact: zero means either `_WPP` returned zero or the object is absent,
/// both of which ACPI defines as asynchronous operation needing no polling.
/// `lastEvent` and `eventSequence` describe the latest defined notification;
/// the sequence changes even when two notifications have the same kind.
public struct WirelessPowerCalibrationReading: Equatable, Sendable {
  public static let unknown = WirelessPowerCalibrationReading(
    controlState: nil, pollingTenthsSeconds: nil, lastEvent: nil, eventSequence: 0)

  public let controlState: WirelessPowerControlState?
  public let pollingTenthsSeconds: UInt32?
  public let lastEvent: WirelessPowerEventKind?
  public let eventSequence: UInt64

  public init(
    controlState: WirelessPowerControlState?, pollingTenthsSeconds: UInt32?,
    lastEvent: WirelessPowerEventKind?, eventSequence: UInt64
  ) {
    self.controlState = controlState
    self.pollingTenthsSeconds = pollingTenthsSeconds
    self.lastEvent = lastEvent
    self.eventSequence = eventSequence
  }
}

public protocol WirelessPowerCalibrationEndpoint: Sendable {
  func reading() -> Result<Sampled<WirelessPowerCalibrationReading>, DriverError>
  func refresh() -> Result<Sampled<WirelessPowerCalibrationReading>, DriverError>
}

public enum WirelessPowerCalibrationFamily: DeviceKitFamilyType {
  public static let familyName = "WirelessPowerCalibration"
  public typealias Implementation = any WirelessPowerCalibrationEndpoint
  public typealias Client = any WirelessPowerCalibrationEndpoint
}

private final class WirelessPowerEventBox: Sendable {
  struct State: Equatable, Sendable {
    var kind: WirelessPowerEventKind?
    var sequence: UInt64 = 0
  }

  let state = Mutex(State())
}

public final class ACPIWirelessPowerCalibration: ACPIPowerUnit, WirelessPowerCalibrationEndpoint {
  public typealias Environment = any ACPIPowerEnvironment
  public static let identities = ["ACPI0014"]
  public static let driverName = "ACPIWirelessPowerCalibration"
  public static let familyName = WirelessPowerCalibrationFamily.familyName
  /// A calibration notification is radio power-management input, not by
  /// itself evidence that the device can wake the whole system.
  public static let wakeEvents: [String] = []

  private let watch: Watch<WirelessPowerCalibrationReading>
  private let events: WirelessPowerEventBox

  private init(watch: Watch<WirelessPowerCalibrationReading>, events: WirelessPowerEventBox) {
    self.watch = watch
    self.events = events
  }

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIWirelessPowerCalibration, DriverError> {
    environment.methods(slot).flatMap { methods in
      guard methods.defines("_WPC") else {
        return .failure(.unsupported("the wireless power calibration device has no _WPC"))
      }
      // `_WPC` is required operational evidence. A malformed answer, or a
      // malformed present `_WPP`, is not a wireless power device to offer.
      do throws(DriverError) {
        let control = try dword(methods.evaluate("_WPC", []), "_WPC")
        guard WirelessPowerControlState(rawValue: control) != nil else {
          throw ACPIPowerRefusal.shape("_WPC")
        }
        if methods.defines("_WPP") { _ = try dword(methods.evaluate("_WPP", []), "_WPP") }
      } catch {
        return .failure(error)
      }
      let box = WirelessPowerEventBox()
      let watch = Watch<WirelessPowerCalibrationReading>(
        methods: methods, environment: environment, slot: slot, log: context.log(),
        unknown: .unknown
      ) { methods, _, _ throws(DriverError) in
        let controlWord = try dword(methods.evaluate("_WPC", []), "_WPC")
        guard let control = WirelessPowerControlState(rawValue: controlWord) else {
          throw ACPIPowerRefusal.shape("_WPC")
        }
        let polling: UInt32
        if methods.defines("_WPP") {
          polling = try dword(methods.evaluate("_WPP", []), "_WPP")
        } else {
          polling = 0
        }
        let event = box.state.withLock { $0 }
        return WirelessPowerCalibrationReading(
          controlState: control, pollingTenthsSeconds: polling,
          lastEvent: event.kind, eventSequence: event.sequence)
      }
      let unit = ACPIWirelessPowerCalibration(watch: watch, events: box)
      started(watch)
      return context.register(node: node, implementation: unit, as: WirelessPowerCalibrationFamily.self)
        .map { _ in unit }
        .mapError { error in
          watch.close(removed: false)
          return error
        }
    }
  }

  public func reading() -> Result<Sampled<WirelessPowerCalibrationReading>, DriverError> {
    watch.last
  }

  public func refresh() -> Result<Sampled<WirelessPowerCalibrationReading>, DriverError> {
    watch.refresh()
  }

  public func notified(_ value: UInt64) {
    guard let kind = WirelessPowerEventKind(notifyValue: value) else { return }
    events.state.withLock { state in
      state.kind = kind
      state.sequence += 1
    }
    // The notification is itself the event. Refreshing `_WPC`/`_WPP` keeps
    // operational evidence current, while the sequence guarantees clients
    // are signalled even when neither method's answer changed.
    watch.notified(everything: false, event: true)
  }

  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> { watch.resume() }
  public func close(removed: Bool) { watch.close(removed: removed) }
  public func summary() -> String { watch.summary() }
}
