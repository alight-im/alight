public enum ShutdownKind: Equatable {
  case powerOff
  case restart
}

public enum ShutdownExit: Equatable {
  case deviceRefused
  case platformRefused
  case accepted(ShutdownKind)
}

public enum ShutdownResult: Equatable {
  case busy, recovering
  case finished(ShutdownExit)
}

/// Serialized power-off and restart transitions over the same validated
/// dependent-before-provider power plane used for suspend. No wake source is
/// armed for shutdown. The platform closure is invoked only after every device
/// transition succeeds; returning false must mean the platform refused before
/// any effect, while true is the point of no return (a successful power-off or
/// restart does not come back through the old kernel instance).
public struct SystemShutdown: ~Copyable {
  private var devices: SleepTransaction
  private var active = false
  private var outcome: ShutdownExit?
  private var terminal = false

  /// The pinned-order contract is the same as SystemSleep's: `order` may be
  /// larger than `nodes`, but only the validated prefix is part of the plane.
  public init?(
    nodes: Int, dependencies: UnsafeBufferPointer<PowerEdge>,
    scratch: UnsafeMutableBufferPointer<Int>, order: UnsafeMutableBufferPointer<Int>
  ) {
    guard planSuspend(nodes, dependencies, scratch: scratch, into: order) else { return nil }
    devices = SleepTransaction(
      order: UnsafeBufferPointer(start: order.baseAddress, count: nodes))
  }

  /// Quiesce devices in dependency order, then invoke the platform's power-off
  /// or restart primitive once. Device refusal and a definite pre-effect
  /// platform refusal roll back the suspended prefix in reverse order. A
  /// resume failure retains the cursor for `recover` rather than skipping a
  /// provider or admitting a second shutdown.
  public mutating func shutdown(
    _ kind: ShutdownKind,
    sleep: (Int) -> Bool, platform: (ShutdownKind) -> Bool, resume: (Int) -> Bool
  ) -> ShutdownResult {
    guard !terminal, !active, outcome == nil else { return .busy }
    active = true
    if devices.quiesce(sleep, { false }, resume) {
      if platform(kind) {
        active = false
        terminal = true
        return .finished(.accepted(kind))
      }
      outcome = .platformRefused
      return recover(resume: resume)
    }
    outcome = .deviceRefused
    // A device-stage failure has already made its first rollback attempt
    // inside quiesce; do not tight-loop an unavailable provider. A platform
    // refusal above has not started rollback yet, so its first resume attempt
    // is part of this shutdown call.
    if devices.asleep != 0 { return .recovering }
    return recover(resume: resume)
  }

  /// Retry only the first unavailable provider. Nothing re-invokes the
  /// platform primitive or repeats an already restored dependent; a definite
  /// refusal is complete only after every device has been restored.
  public mutating func recover(resume: (Int) -> Bool) -> ShutdownResult {
    guard active, let outcome else { return .busy }
    guard devices.restore(resume) else { return .recovering }
    active = false
    self.outcome = nil
    return .finished(outcome)
  }
}
