/// Exact exception-route edges of Tarwin section 11.4. These functions are
/// deliberately independent of channel storage: they define which lane is
/// offered next, which answers end the route, and the terminal ordering after
/// an unhandled exception. Implementations supply only what happened when a
/// lane was offered.

public enum ExceptionRoutePosition: Equatable, Hashable, Sendable {
  case thread
  case process
  /// Nearest ancestor job first; zero is the process's immediate parent job.
  case job(depth: Int)
  case systemCrashHandler
}

/// The event observed at one lane. A lane that has no handler, cannot take
/// the message, or answers unhandled never ends the route. `stopped` means
/// the faulting thread itself was told to stop while waiting; the exception
/// route ends without a process-crash outcome.
public enum ExceptionLaneEvent: Equatable, Sendable {
  case noHandler
  case offerFailed
  case answerUnhandled
  case answerResume
  case answerTerminate
  case stopped
}

public enum ExceptionRouteOutcome: Equatable, Sendable {
  case resumed(ExceptionRoutePosition)
  case terminatedByHandler(ExceptionRoutePosition)
  case threadTerminatedWhileWaiting(ExceptionRoutePosition)
  case processTerminatedUnhandled
}

public struct ExceptionRouteTrace: Equatable, Sendable {
  public var attempted: [ExceptionRoutePosition]
  public var outcome: ExceptionRouteOutcome
}

/// The canonical route order: thread, process, each ancestor job nearest
/// first, then the system crash handler. `ancestorJobCount` is the number of
/// job lanes above the process in its job tree.
public func canonicalExceptionRoute(ancestorJobCount: Int) -> [ExceptionRoutePosition] {
  var route: [ExceptionRoutePosition] = [.thread, .process]
  if ancestorJobCount > 0 {
    for depth in 0..<ancestorJobCount { route.append(.job(depth: depth)) }
  }
  route.append(.systemCrashHandler)
  return route
}

/// Evaluate one route. `events[index]` is the event of `route[index]`; a
/// missing event means the lane could not take the message. Only lanes that
/// are attempted are present in the trace. No lane is offered after
/// an answer that resumes or terminates the thread or after the waiting
/// thread is stopped.
public func evaluateExceptionRoute(
  route: [ExceptionRoutePosition], events: [ExceptionLaneEvent]
) -> ExceptionRouteTrace {
  var attempted: [ExceptionRoutePosition] = []
  for (index, lane) in route.enumerated() {
    let event = index < events.count ? events[index] : .offerFailed
    switch event {
    case .noHandler:
      continue
    case .offerFailed, .answerUnhandled:
      attempted.append(lane)
    case .answerResume:
      attempted.append(lane)
      return ExceptionRouteTrace(attempted: attempted, outcome: .resumed(lane))
    case .answerTerminate:
      attempted.append(lane)
      return ExceptionRouteTrace(attempted: attempted, outcome: .terminatedByHandler(lane))
    case .stopped:
      attempted.append(lane)
      return ExceptionRouteTrace(
        attempted: attempted, outcome: .threadTerminatedWhileWaiting(lane))
    }
  }
  return ExceptionRouteTrace(attempted: attempted, outcome: .processTerminatedUnhandled)
}

public enum UnhandledExceptionFinishStep: Equatable, Sendable {
  case sendCrashReport
  case recordCrash
  case terminateProcess
}

/// Terminal ordering of section 11.4 rule 3. A registered process reporter
/// is written first; failure of that write does not alter or delay the rest.
/// The system crash report is then recorded, and only then is the process
/// terminated.
public func unhandledExceptionFinishPlan(
  reporterRegistered: Bool
) -> [UnhandledExceptionFinishStep] {
  (reporterRegistered ? [.sendCrashReport] : []) + [.recordCrash, .terminateProcess]
}

/// Positions used by `Debug.break`/breakpoint delivery. Such a break stops
/// after the process's own lane: job lanes and the system crash handler are
/// not offered, and no crash is recorded when neither lane handles it.
public func canonicalOwnExceptionRoute() -> [ExceptionRoutePosition] {
  [.thread, .process]
}
