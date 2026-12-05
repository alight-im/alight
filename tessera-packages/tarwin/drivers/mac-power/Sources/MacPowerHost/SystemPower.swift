import CoreFoundation
import IOKit
import IOKit.pwr_mgt
import MacPowerWire

typealias MacSystemPowerAcknowledger = (io_connect_t, Int) -> IOReturn

/// IOKit's user-visible root-power message values are fixed ABI values. They
/// are spelled out here because the C headers construct them through
/// function-like macros rather than exported constants.
enum MacSystemPowerMessage {
  static let canSleep: UInt32 = 0xE000_0270
  static let willSleep: UInt32 = 0xE000_0280
  static let willNotSleep: UInt32 = 0xE000_0290
  static let hasPoweredOn: UInt32 = 0xE000_0300
  static let willPowerOn: UInt32 = 0xE000_0320
}

private let macSystemPowerCallback: IOServiceInterestCallback = { context, _, messageType, argument in
  guard let context else { return }
  let owner = Unmanaged<MacSystemPowerController>.fromOpaque(context).takeUnretainedValue()
  let notificationID = argument.map { Int(bitPattern: $0) } ?? 0
  MainActor.assumeIsolated {
    owner.receiveRootPowerMessage(messageType: messageType, notificationID: notificationID)
  }
}

/// Root-domain power notifications for the macOS host. `NSWorkspace` only
/// reports the two ends of sleep; the root domain also supplies early power-on,
/// completed power-on and the vetoable idle-sleep question. Registration uses
/// the main run loop because every consumer of this package serializes power
/// publication there. Construct, use, stop and release the controller on the
/// main actor.
public final class MacSystemPowerController: @unchecked Sendable {
  /// Called for a state transition. `.sleep` is the non-abortable will-sleep
  /// notification and `.wake` is delivered only after hardware power-on has
  /// completed. The callback runs before the required acknowledgement for
  /// `.sleep`, giving the host composition one synchronous chance to publish
  /// the transition first.
  public var onEvent: (@MainActor (PowerSystemEvent) -> Void)?
  /// Answer whether an idle-sleep request may proceed. A nil answer preserves
  /// the host's normal policy and allows it. Return false only while the
  /// hosted machine's own power policy cannot tolerate host idle sleep.
  public var permitsIdleSleep: (@MainActor () -> Bool)?

  private let allowPowerChange: MacSystemPowerAcknowledger
  private let cancelPowerChange: MacSystemPowerAcknowledger
  private var connection: io_connect_t = 0
  private var notifier: io_object_t = 0
  private var notificationPort: IONotificationPortRef?
  private var sourceAdded = false
  public private(set) var registered = false

  init(
    registering: Bool,
    allowPowerChange: @escaping MacSystemPowerAcknowledger,
    cancelPowerChange: @escaping MacSystemPowerAcknowledger
  ) {
    self.allowPowerChange = allowPowerChange
    self.cancelPowerChange = cancelPowerChange
    if registering { register() }
  }

  public convenience init?() {
    self.init(
      registering: true,
      allowPowerChange: IOAllowPowerChange,
      cancelPowerChange: IOCancelPowerChange)
    guard registered else { return nil }
  }

  deinit { cleanup() }

  private func register() {
    var port: IONotificationPortRef?
    var notifier: io_object_t = 0
    let connection = IORegisterForSystemPower(
      Unmanaged.passUnretained(self).toOpaque(), &port, macSystemPowerCallback, &notifier)
    guard connection != 0, let port, notifier != 0 else {
      if notifier != 0 { IODeregisterForSystemPower(&notifier) }
      if let port { IONotificationPortDestroy(port) }
      if connection != 0 { IOServiceClose(connection) }
      return
    }
    self.connection = connection
    self.notifier = notifier
    notificationPort = port
    guard let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else {
      cleanup()
      return
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    sourceAdded = true
    registered = true
  }

  private func cleanup() {
    if notifier != 0 {
      IODeregisterForSystemPower(&notifier)
      notifier = 0
    }
    if let notificationPort {
      if sourceAdded, let source = IONotificationPortGetRunLoopSource(notificationPort)?.takeUnretainedValue() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      }
      sourceAdded = false
      IONotificationPortDestroy(notificationPort)
      self.notificationPort = nil
    }
    if connection != 0 {
      IOServiceClose(connection)
      connection = 0
    }
    registered = false
  }

  public func stop() { cleanup() }

  /// Handle one root-domain message on the main actor. Idle sleep is a
  /// question and must be acknowledged with either allow or cancel; will-sleep
  /// is non-abortable and is always allowed after publishing the transition.
  /// The other transitions have no acknowledgement.
  @MainActor func receiveRootPowerMessage(messageType: UInt32, notificationID: Int) {
    switch messageType {
    case MacSystemPowerMessage.canSleep:
      if permitsIdleSleep?() ?? true {
        _ = allowPowerChange(connection, notificationID)
      } else {
        _ = cancelPowerChange(connection, notificationID)
      }
    case MacSystemPowerMessage.willSleep:
      onEvent?(.sleep)
      _ = allowPowerChange(connection, notificationID)
    case MacSystemPowerMessage.willPowerOn:
      onEvent?(.willPowerOn)
    case MacSystemPowerMessage.hasPoweredOn:
      onEvent?(.wake)
    case MacSystemPowerMessage.willNotSleep:
      onEvent?(.sleepCancelled)
    default:
      break
    }
  }
}
