// Following the ACPI namespace after boot (ACPI 6.4 section 5.6.6): the
// devices firmware adds, removes and asks to have ejected.
//
// Firmware reports a change by running `Notify` from an event handler: a
// general-purpose event method (`\_GPE._Lxx`, `_Exx`) or an embedded
// controller query (`_Qxx`). `ACPIPlatform` runs the handler, takes the
// notifications it issued and looks again at exactly the part of the
// namespace each one names, so a change costs what that device and the
// devices below it hold, whatever the size of the machine.

import TarwinDeviceKit

/// One difference between the inventory before an event and after it.
public enum PlatformChange: Equatable, Sendable {
  /// A device that is now present; a parent is reported before its children.
  case added(PlatformNode)
  /// The device at this path is gone; children are reported before their
  /// parent.
  case removed(path: String)
  /// A device that stayed but is described differently (other resources,
  /// another parent).
  case changed(PlatformNode)
  /// A device named only by `_ADR` appeared, or its address changed.
  case addressed(path: String, address: UInt64)
  case addressRemoved(path: String)
  /// Firmware asks for the device to be ejected: once its driver has
  /// stopped, `ACPIPlatform.eject` carries it out.
  case ejectRequested(path: String)
  /// The device woke the system or asks to be woken.
  case wake(path: String)
  /// Any other notification, for the device's own driver.
  case notified(path: String, value: UInt64)
}

public struct ACPIEventOutcome: Sendable {
  public var changes: [PlatformChange] = []
  /// What could not be evaluated while looking again.
  public var diagnostics: [PlatformDiagnostic] = []
  /// Why the handler (or `_EJ0`) itself failed, when it did. Notifications
  /// it issued before failing are followed all the same.
  public var error: AMLError?
}

public final class ACPIPlatform {
  public let namespace: AMLNamespace
  public private(set) var inventory: PlatformInventory

  /// Rounds of notifications followed for one event: looking again runs
  /// `_STA` and `_INI`, which may notify in turn.
  static let rounds = 8

  private init(namespace: AMLNamespace, inventory: PlatformInventory) {
    self.namespace = namespace
    self.inventory = inventory
  }

  /// Loads the DSDT and SSDTs and enumerates the namespace, as
  /// `platformInventory` does, keeping the namespace for what follows.
  public static func make(definitionBlocks: [[UInt8]], host: any AMLHost = AMLIsolatedHost())
    -> Result<ACPIPlatform, PlatformRefusal>
  {
    acpiInventory(definitionBlocks, host: host).map { made in
      // Whatever initialization notified about has just been enumerated.
      _ = made.namespace.takeNotifications()
      return ACPIPlatform(namespace: made.namespace, inventory: made.inventory)
    }
  }

  /// The method firmware defines for general-purpose event `number`, level
  /// (`_Lxx`) or edge (`_Exx`); nil when it defines none.
  public func eventHandler(_ number: UInt8) -> String? {
    let digits = Array("0123456789ABCDEF".utf8)
    let suffix = String(
      decoding: [digits[Int(number >> 4)], digits[Int(number & 0xf)]], as: UTF8.self)
    for prefix in ["_L", "_E"] {
      let path = "\\_GPE." + prefix + suffix
      if namespace.kind(of: path) == .method { return path }
    }
    return nil
  }

  /// Runs an event handler and follows what it notified.
  public func run(_ method: String, arguments: [AMLValue] = []) -> ACPIEventOutcome {
    var outcome = ACPIEventOutcome()
    if case .failure(let error) = namespace.evaluate(method, arguments: arguments) {
      outcome.error = error
    }
    follow(&outcome)
    return outcome
  }

  /// Follows notifications issued by evaluations made outside `run`.
  public func follow() -> ACPIEventOutcome {
    var outcome = ACPIEventOutcome()
    follow(&outcome)
    return outcome
  }

  /// Looks again at the object at `path` and everything below it.
  public func rescan(_ path: String) -> ACPIEventOutcome {
    var outcome = ACPIEventOutcome()
    look(path, &outcome)
    follow(&outcome)
    return outcome
  }

  /// Ejects the device at `path` (`_EJ0`), which its driver has let go of,
  /// and reports what is gone. A device firmware keeps present is reported
  /// by no change.
  public func eject(_ path: String) -> ACPIEventOutcome {
    var outcome = ACPIEventOutcome()
    let method = amlJoin(path, "_EJ0")
    guard namespace.kind(of: path) == .device, namespace.kind(of: method) == .method else {
      outcome.error = .undefined(method)
      return outcome
    }
    if case .failure(let error) = namespace.evaluate(method, arguments: [.integer(1)]) {
      outcome.error = error
    }
    look(path, &outcome)
    follow(&outcome)
    return outcome
  }

  private func follow(_ outcome: inout ACPIEventOutcome) {
    for round in 0... {
      let taken = namespace.takeNotifications()
      guard !taken.notifications.isEmpty || taken.lost else { return }
      guard round < Self.rounds else {
        outcome.diagnostics.append(PlatformDiagnostic(subject: "notifications", error: .limit))
        return
      }
      if taken.lost {
        // Which devices changed is no longer known: look at all of them.
        look("\\", &outcome)
        continue
      }
      var looked: Set<String> = []
      for notification in taken.notifications {
        switch notification.value {
        case 0, 1, 4:
          // Bus check and device check: the device, or something below
          // it, came or went.
          guard looked.insert(notification.path).inserted else { continue }
          let before = outcome.changes.count
          look(notification.path, &outcome)
          // A device that was there and still is has changed in a way
          // only its driver can read (a battery put in its bay keeps the
          // bay's node): the driver is told, as for any other value.
          let appeared = outcome.changes[before...].contains {
            if case .added(let node) = $0 { node.path == notification.path } else { false }
          }
          if !appeared, inventory.node(at: notification.path) != nil {
            outcome.changes.append(
              .notified(path: notification.path, value: notification.value))
          }
        case 2: outcome.changes.append(.wake(path: notification.path))
        case 3: outcome.changes.append(.ejectRequested(path: notification.path))
        default:
          outcome.changes.append(
            .notified(path: notification.path, value: notification.value))
        }
      }
    }
  }

  private func look(_ path: String, _ outcome: inout ACPIEventOutcome) {
    var scope = "\\"
    var only: String?
    if path != "\\" {
      guard namespace.kind(of: path) != nil, let above = amlParent(path) else {
        outcome.diagnostics.append(PlatformDiagnostic(subject: path, error: .undefined(path)))
        return
      }
      // A device is looked at as part of what holds it: below an ancestor
      // that was not present when last seen, the look starts at the
      // outermost such ancestor, which decides whether any of it exists.
      var outermost: String?
      var holder: String? = above
      while let here = holder, here != "\\" {
        if namespace.kind(of: here) == .device, !namespace.initialized.contains(here) {
          outermost = here
        }
        holder = amlParent(here)
      }
      if let outermost { return look(outermost, &outcome) }
      scope = above
      only = path
    }
    // The nearest ancestor that is itself listed.
    var parent: String?
    var at: String? = only == nil ? nil : scope
    while let here = at {
      if inventory.node(at: here) != nil {
        parent = here
        break
      }
      at = amlParent(here)
    }

    // What the inventory holds there now: the namespace's own shape says
    // where to look, with nothing evaluated.
    var listed: [String] = []
    var addressed: [String] = []
    var pending = only.map { [$0] } ?? namespace.children(of: scope).reversed()
    var visited = 0
    while let here = pending.popLast(), visited < AMLLimits.objects {
      visited += 1
      switch namespace.kind(of: here) {
      case .device?:
        if inventory.node(at: here) != nil { listed.append(here) }
        if inventory.address(of: here) != nil { addressed.append(here) }
      case .scope?, .processor?, .thermalZone?, .powerResource?: break
      default: continue
      }
      pending.append(contentsOf: namespace.children(of: here).reversed())
    }

    let found = acpiScan(namespace, scope: scope, parent: parent, only: only)
    for failure in found.unevaluated {
      outcome.diagnostics.append(
        PlatformDiagnostic(subject: failure.path + "." + failure.object, error: failure.error))
    }
    var present: Set<String> = []
    for node in found.nodes { present.insert(node.path) }
    var stillAddressed: Set<String> = []
    for entry in found.addressed { stillAddressed.insert(entry.path) }

    for gone in listed.reversed() where !present.contains(gone) {
      inventory.remove(gone)
      outcome.changes.append(.removed(path: gone))
    }
    for gone in addressed where !stillAddressed.contains(gone) {
      inventory.setAddress(nil, of: gone)
      outcome.changes.append(.addressRemoved(path: gone))
    }
    for node in found.nodes {
      let old = inventory.node(at: node.path)
      if old == node { continue }
      inventory.insert(node)
      outcome.changes.append(old == nil ? .added(node) : .changed(node))
    }
    for entry in found.addressed
    where inventory.setAddress(entry.address, of: entry.path) != entry.address {
      outcome.changes.append(.addressed(path: entry.path, address: entry.address))
    }
  }
}

extension PlatformNode {
  /// What the manager publishes for one registry record that has just
  /// appeared, when this is the device the record stands for: the stable
  /// identifier is this node's and the record's resources stay inside the
  /// description (`PlatformInventory.bind`, for a single device).
  public func description(
    for record: PlatformRegistryRecord, stableIdentity: ([UInt8]) -> StableNodeID?
  ) -> Result<NodeDescriptionInput, PlatformContradiction> {
    guard stableIdentity(busPath) == record.stable else { return .failure(.otherDevice) }
    if let why = contradiction(of: record) { return .failure(why) }
    return .success(description)
  }
}
