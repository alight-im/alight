import Foundation

/// How the server is, in the words a person needs: up, slow, not serving,
/// not answering, or not checked yet.
public enum ServerCondition: Sendable, Hashable {
  case unknown
  case up(Duration)
  case slow(Duration)
  case notServing
  case unreachable

  /// A round trip at or above this reads as slow.
  public static let slowRoundTrip = Duration.seconds(1)

  /// The condition `health` (the last answer) and `problem` (the last check
  /// failed) describe.
  public init(health: ServerHealth?, problem: CairnProblem?) {
    if problem != nil {
      self = .unreachable
    } else if let health {
      if !health.isServing {
        self = .notServing
      } else if health.roundTrip >= Self.slowRoundTrip {
        self = .slow(health.roundTrip)
      } else {
        self = .up(health.roundTrip)
      }
    } else {
      self = .unknown
    }
  }

  /// The condition of `workspace`'s server.
  @MainActor public init(_ workspace: CairnWorkspace) {
    self.init(health: workspace.health, problem: workspace.healthProblem)
  }
}
