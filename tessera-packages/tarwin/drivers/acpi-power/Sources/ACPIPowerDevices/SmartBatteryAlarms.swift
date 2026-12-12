// Smart Battery SMBus alarms as control-method power-device notifications.
//
// ACPI section 10.1.1 makes the alarm itself the status-change event: the
// charger, system manager or selector raises it when battery configuration
// or AC status changes, and a battery's alarm carries its BatteryStatus
// word. This bridge keeps the distinction between evidence and uncertainty
// exact. Presence-mask transitions in a manager or selector state and the
// charger status word's battery-present bit are known insertion/removal
// evidence and become battery-information notifications. Charger operation
// bits are dynamic charging evidence, while the first alarm from a source
// has no preceding word to compare and conservatively becomes a device
// check rather than a falsely precise narrower cause.

import EmbeddedController
import Synchronization

/// One notification a smart-battery alarm asks the power-device runtime to
/// deliver.
public struct SmartBatteryAlarmUpdate: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// Batteries whose subsystem slots are in the mask. Bit zero is slot
    /// one through bit three slot four. Nil means the alarm evidence does
    /// not identify a subset and every battery of the subsystem is affected.
    case batteries(slots: UInt8?)
    /// The smart charger as the subsystem's external-power source.
    case charger
  }

  public let target: Target
  /// The exact ACPI notification value to deliver. Only zero (device
  /// check), 0x80 (status changed) and 0x81 (battery information changed)
  /// are produced: those are the notifications whose meaning the alarm
  /// evidence can support.
  public let notification: UInt64

  public init(target: Target, notification: UInt64) {
    self.target = target
    self.notification = notification
  }
}

/// Stateful translation of smart-battery alarms into the notifications a
/// control-method battery or adapter already understands. One bridge belongs
/// to one smart-battery subsystem on one SMBus segment; the same seven-bit
/// smart-battery addresses on another host are another subsystem.
///
/// The bridge is deliberately conservative at the first alarm from a
/// charger or manager. ACPI says that alarm means battery configuration or
/// AC status changed, but without a preceding word there is no transition to
/// attribute. Device checks for the batteries and charger preserve that
/// ambiguity. Once a word has been seen, only the bits that changed decide
/// the narrower notification: manager presence bits are exact static battery
/// evidence, a charger AC bit is exact external-power evidence, and changes
/// in manager or charger operating bits are dynamic status evidence.
public final class SmartBatteryAlarmBridge: Sendable {
  public typealias BatteryNotifier = @Sendable (UInt64, UInt8?) -> Void
  public typealias ChargerNotifier = @Sendable (UInt64) -> Void

  private struct State: Sendable {
    var charger: SmartBatteryChargerStatus?
    var system: SmartBatterySystemState?
  }

  private let state: Mutex<State>
  private let batteryNotifier: BatteryNotifier?
  private let chargerNotifier: ChargerNotifier?

  /// Makes a bridge, optionally seeded with the charger and manager or
  /// selector words read before alarm routing began. Seeding is evidence,
  /// not prediction: the first alarm after routing can then be compared with
  /// the exact pre-routing word instead of always becoming a conservative
  /// device check. A sample that could not be probed must remain nil.
  public init(
    battery batteryNotifier: BatteryNotifier? = nil,
    charger chargerNotifier: ChargerNotifier? = nil,
    initialChargerStatus: SmartBatteryChargerStatus? = nil,
    initialSystemState: SmartBatterySystemState? = nil
  ) {
    state = Mutex(State(charger: initialChargerStatus, system: initialSystemState))
    self.batteryNotifier = batteryNotifier
    self.chargerNotifier = chargerNotifier
  }

  /// Decodes and translates one alarm without invoking the registered
  /// notifiers. Unknown SMBus devices produce no updates; they are not part
  /// of the smart-battery subsystem.
  public func updates(for alarm: ECSMBusAlarm) -> [SmartBatteryAlarmUpdate] {
    guard let evidence = SmartBatteryAlarmEvidence(alarm) else { return [] }
    return state.withLock { state in
      switch evidence.source {
      case .battery:
        // BatteryStatus is dynamic state. Capacity, time and safety alarm
        // bits all require the same operating-state reevaluation; none is
        // insertion or removal evidence.
        return [SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80)]

      case .systemManagerOrSelector(let current):
        let previous = state.system
        state.system = current
        guard let previous else { return unattributedAlarmUpdates() }

        var updates: [SmartBatteryAlarmUpdate] = []
        let presenceDelta = previous.batteryPresenceMask ^ current.batteryPresenceMask
        if presenceDelta != 0 {
          // Low bits zero through three are exact slot-presence evidence in
          // both BatterySystemState and SelectorState.
          updates.append(
            SmartBatteryAlarmUpdate(
              target: .batteries(slots: presenceDelta), notification: 0x81))
        }
        if previous.selectedBatteryMask != current.selectedBatteryMask {
          // Selector state changes which battery the single smart-battery
          // interface presents. Static identity must be reread even though
          // the alarm data does not carry a battery object path.
          updates.append(
            SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x81))
        }
        if previous.controlStateBits != current.controlStateBits {
          // The remaining manager bits are operating state. They are exact
          // dynamic battery evidence; whether any of them represents input
          // power depends on the manager kind, so the charger receives a
          // device check rather than a falsely precise status notification.
          updates.append(
            SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80))
          updates.append(SmartBatteryAlarmUpdate(target: .charger, notification: 0))
        }
        // The alarm is itself a change event. If every decoded bit is the
        // same as the last alarm, the transition is outside what this word
        // can attribute (or changed back before the host was serviced), not
        // a notification to drop.
        guard !updates.isEmpty else { return unattributedAlarmUpdates() }
        return deduplicated(updates)

      case .charger(let current):
        let previous = state.charger
        state.charger = current
        guard let previous else { return unattributedAlarmUpdates() }

        var updates: [SmartBatteryAlarmUpdate] = []
        if previous.batteryPresent != current.batteryPresent {
          // ChargerStatus bit fourteen is exact insertion or removal
          // evidence. It does not number a subsystem slot, so every battery
          // the composition mapped to this subsystem must reevaluate its
          // static identity.
          updates.append(
            SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x81))
        }

        let acChanged = previous.acPowerPresent != current.acPowerPresent
        let powerFailChanged = previous.powerFail != current.powerFail
        // Bits zero through twelve are charging-operation state. Bit
        // thirteen (power fail) is input-power evidence and is handled with
        // the AC bit rather than as an ordinary charging detail.
        let operationDelta = (previous.chargeStateBits ^ current.chargeStateBits) & ~UInt16(0x2000)
        if acChanged || powerFailChanged || operationDelta != 0 {
          // External power and charging-operation state both determine
          // whether the battery is charging or discharging.
          updates.append(
            SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0x80))
        }
        if acChanged || powerFailChanged {
          updates.append(SmartBatteryAlarmUpdate(target: .charger, notification: 0x80))
        }
        // As with a manager alarm, an identical word still came from a
        // status-change notification. Reevaluate conservatively rather than
        // treating the alarm as noise.
        guard !updates.isEmpty else { return unattributedAlarmUpdates() }
        return deduplicated(updates)
      }
    }
  }

  /// Handles one host alarm and invokes the registered power-device
  /// notifiers. The answer is whether the alarm belonged to a smart-battery
  /// device. Notification order is the translation order; handlers are
  /// invoked after the bridge has recorded the new state, so a handler that
  /// synchronously raises another alarm cannot make the bridge compare a
  /// transition against stale words.
  @discardableResult
  public func handle(_ alarm: ECSMBusAlarm) -> Bool {
    let updates = updates(for: alarm)
    guard !updates.isEmpty else { return false }
    for update in updates {
      switch update.target {
      case .batteries(let slots): batteryNotifier?(update.notification, slots)
      case .charger: chargerNotifier?(update.notification)
      }
    }
    return true
  }
}

private func unattributedAlarmUpdates() -> [SmartBatteryAlarmUpdate] {
  [
    SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: 0),
    SmartBatteryAlarmUpdate(target: .charger, notification: 0),
  ]
}

private func deduplicated(_ updates: [SmartBatteryAlarmUpdate]) -> [SmartBatteryAlarmUpdate] {
  var result: [SmartBatteryAlarmUpdate] = []
  for update in updates where !result.contains(update) { result.append(update) }
  // A battery notification without slot evidence already reaches every
  // battery. Keeping a narrower copy of the same notification beside it
  // would make an overlapping slot reevaluate twice for one alarm.
  return result.filter { update in
    switch update.target {
    case .batteries(let slots):
      guard slots != nil else { return true }
      return !result.contains(
        SmartBatteryAlarmUpdate(target: .batteries(slots: nil), notification: update.notification))
    case .charger: return true
    }
  }
}
