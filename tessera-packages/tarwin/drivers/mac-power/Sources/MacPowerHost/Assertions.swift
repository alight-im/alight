import CoreFoundation
import Foundation
import IOKit
import IOKit.pwr_mgt

/// macOS power assertions the hosted machine's central power policy can hold.
/// These are the modern user-idle assertions: they never prevent lid close,
/// an explicit user sleep command, low-battery sleep or thermal sleep.
public enum MacPowerAssertionKind: CaseIterable, Equatable, Sendable {
  /// Keep the system itself from idle sleep. The display may still dim and
  /// sleep unless `userIdleDisplaySleep` is also active.
  case userIdleSystemSleep
  /// Keep the display from dimming for user idleness. While active this also
  /// prevents user-idle system sleep, as IOKit documents for display sleep.
  case userIdleDisplaySleep

  var assertionType: CFString {
    switch self {
    case .userIdleSystemSleep: kIOPMAssertPreventUserIdleSystemSleep as CFString
    case .userIdleDisplaySleep: kIOPMAssertPreventUserIdleDisplaySleep as CFString
    }
  }

  var assertionName: CFString {
    switch self {
    case .userIdleSystemSleep: "Tarwin hosted machine running" as CFString
    case .userIdleDisplaySleep: "Tarwin hosted machine scanout active" as CFString
    }
  }
}

/// Exact failure of one power-assertion state transition. A creation failure
/// leaves the assertion inactive. A release failure leaves it active with its
/// identifier retained so a later disable or `stop()` retries the same release.
public enum MacPowerAssertionFailure: Error, Equatable {
  case createFailed(IOReturn)
  case releaseFailed(IOReturn)
}

/// Owner of the process's hosted-machine power assertions. Assertions are
/// rare, synchronous IOKit state transitions; one lock serializes them so an
/// enable and disable can never reorder or release the same identifier twice.
/// The controller holds at most one assertion of each kind and does not scan
/// process-wide assertions belonging to other components.
public final class MacPowerAssertionController: @unchecked Sendable {
  typealias CreateAssertion = (
    CFString, IOPMAssertionLevel, CFString, UnsafeMutablePointer<IOPMAssertionID>
  ) -> IOReturn
  typealias ReleaseAssertion = (IOPMAssertionID) -> IOReturn

  private let createAssertion: CreateAssertion
  private let releaseAssertion: ReleaseAssertion
  private let lock = NSLock()
  private var assertions: [MacPowerAssertionKind: IOPMAssertionID] = [:]

  public convenience init() {
    self.init(create: { type, level, name, id in
      IOPMAssertionCreateWithName(type, level, name, id)
    }, release: { id in
      IOPMAssertionRelease(id)
    })
  }

  init(create: @escaping CreateAssertion, release: @escaping ReleaseAssertion) {
    createAssertion = create
    releaseAssertion = release
  }

  deinit {
    // IOKit also tears process assertions down at process exit, but object
    // lifetime must not rely on process exit while the host process continues.
    // A release failure at this last ownership edge is unrecoverable here;
    // normal users receive exact errors through setActive or stop.
    for (_, id) in assertions where id != 0 {
      _ = releaseAssertion(id)
    }
  }

  /// Whether the controller currently owns an unreleased assertion of `kind`.
  public func isActive(_ kind: MacPowerAssertionKind) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return assertions[kind] != nil
  }

  /// Change one assertion's state. Repeatedly setting the same state is a
  /// no-op rather than replacing the assertion, so power-management state is
  /// not churned by independent refresh passes. Creation is all-or-nothing.
  /// Release failure keeps the exact identifier active for a later retry.
  public func setActive(_ active: Bool, kind: MacPowerAssertionKind) throws {
    lock.lock()
    defer { lock.unlock() }
    let current = assertions[kind]
    if active == (current != nil) { return }
    if active {
      var id = IOPMAssertionID(0)
      let status = withUnsafeMutablePointer(to: &id) { pointer in
        createAssertion(kind.assertionType, IOPMAssertionLevel(kIOPMAssertionLevelOn),
          kind.assertionName, pointer)
      }
      guard status == kIOReturnSuccess, id != 0 else {
        throw MacPowerAssertionFailure.createFailed(status)
      }
      assertions[kind] = id
    } else {
      guard let id = current else { return }
      let status = releaseAssertion(id)
      guard status == kIOReturnSuccess else {
        throw MacPowerAssertionFailure.releaseFailed(status)
      }
      assertions.removeValue(forKey: kind)
    }
  }

  /// Release every owned assertion. Returns false if any release failed; those
  /// assertions remain tracked and a later `stop()` retries the same IDs.
  @discardableResult
  public func stop() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    var complete = true
    for (kind, id) in Array(assertions) {
      guard releaseAssertion(id) == kIOReturnSuccess else {
        complete = false
        continue
      }
      assertions.removeValue(forKey: kind)
    }
    return complete
  }

  /// Count of owned assertions not yet successfully released. This is zero in
  /// normal operation and diagnostic after an IOKit release failure.
  public var unreleasedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return assertions.count
  }
}
