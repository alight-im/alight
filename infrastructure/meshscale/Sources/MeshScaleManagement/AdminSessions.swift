import Foundation

/// Remembers ACS's recent answers to "may this session administer the
/// mesh?", so a console refreshing its peer list doesn't cost two ACS
/// calls per request. Answers live for ``lifetime``; a revoked session
/// loses access within that window.
actor AdminSessions {
  /// How long an answer is trusted.
  static let lifetime: TimeInterval = 60
  /// Past this many remembered sessions the cache starts over, bounding
  /// memory against a caller cycling through made-up tokens.
  static let capacity = 1_024

  private struct Answer {
    var permitted: Bool
    var until: Date
  }

  private var answers: [String: Answer] = [:]

  /// The remembered answer for `token`, if still fresh at `now`.
  func answer(for token: String, at now: Date = Date()) -> Bool? {
    guard let answer = answers[token] else { return nil }
    guard answer.until > now else {
      answers[token] = nil
      return nil
    }
    return answer.permitted
  }

  /// Remembers `permitted` for `token`, answered at `now`.
  func remember(_ permitted: Bool, for token: String, at now: Date = Date()) {
    if answers.count >= Self.capacity { answers.removeAll() }
    answers[token] = Answer(permitted: permitted, until: now.addingTimeInterval(Self.lifetime))
  }
}
