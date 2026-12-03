import Synchronization

/// What a cross-CPU check of the counter's epoch found (section 17.1: the
/// architectural counter is one clock on every CPU).
public enum CounterEpochVerdict: Equatable, Sendable {
  /// The peer's reads fell inside the local brackets, twice, and its
  /// counter advanced between them.
  case common
  /// The peer did not answer before the caller gave up.
  case noAnswer
  /// The peer read a count outside the local bracket, or the round trip
  /// took longer than the span the caller accepts as evidence.
  case outsideBracket
  /// The second exchange did not follow the first by the minimum, or the
  /// peer's counter did not advance.
  case notAdvancing
}

/// The words two CPUs exchange counter reads through. One CPU asks, with
/// `check`; the other answers, with `answerCheck`. Rounds are numbered from
/// one and each check takes higher ones than the last, so an answer to an
/// earlier round is never taken for the current one. The owner keeps the value where both
/// CPUs reach it and lets one pair use it at a time.
@available(macOS 15, *)
public struct CounterExchange: ~Copyable, Sendable {
  private let request = Atomic<UInt64>(0)
  private let reply = Atomic<UInt64>(0)
  private let tick = Atomic<UInt64>(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// The answering CPU: waits for a round after `last` to be asked, reads
  /// its counter, publishes the read and answers the round it served.
  /// `waiting` is called between looks and returns false to give up; nil
  /// is then the answer here.
  @_semantics("tarwin.context.any")
  public borrowing func answer(
    after last: UInt64, counter: () -> UInt64, waiting: () -> Bool
  ) -> UInt64? {
    var round = request.load(ordering: .acquiring)
    while round <= last {
      guard waiting() else { return nil }
      round = request.load(ordering: .acquiring)
    }
    tick.store(counter(), ordering: .releasing)
    reply.store(round, ordering: .releasing)
    return round
  }

  /// Both rounds of the next check, on the answering CPU: it serves the
  /// two rounds asked after the last one this exchange answered.
  @_semantics("tarwin.context.any")
  public borrowing func answerCheck(counter: () -> UInt64, waiting: () -> Bool) -> Bool {
    let served = reply.load(ordering: .acquiring)
    guard let first = answer(after: served, counter: counter, waiting: waiting) else { return false }
    return answer(after: first, counter: counter, waiting: waiting) != nil
  }

  @_semantics("tarwin.context.any")
  private borrowing func sample(
    round: UInt64, maximumSpan: UInt64, counter: () -> UInt64, waiting: () -> Bool
  ) -> (rendezvous: CounterRendezvous?, answered: Bool) {
    let before = counter()
    request.store(round, ordering: .releasing)
    while reply.load(ordering: .acquiring) != round {
      guard waiting() else { return (nil, false) }
    }
    let peer = tick.load(ordering: .acquiring)
    let after = counter()
    return (CounterRendezvous(before: before, peer: peer, after: after, maximumSpan: maximumSpan), true)
  }

  /// The asking CPU: two exchanges, `minimumTicks` apart, each holding the
  /// peer's read between two local reads no more than `maximumSpan` apart.
  /// It takes rounds `firstRound` and `firstRound + 1`. `waiting` is called
  /// between looks, while the peer has not answered and while the minimum
  /// has not passed, and returns false to give up.
  @_semantics("tarwin.context.any")
  public borrowing func check(
    firstRound: UInt64, minimumTicks: UInt64, maximumSpan: UInt64,
    counter: () -> UInt64, waiting: () -> Bool
  ) -> CounterEpochVerdict {
    guard firstRound != 0, firstRound < .max, minimumTicks != 0 else { return .notAdvancing }
    let one = sample(round: firstRound, maximumSpan: maximumSpan, counter: counter, waiting: waiting)
    guard one.answered else { return .noAnswer }
    guard let first = one.rendezvous else { return .outsideBracket }
    while true {
      let now = counter()
      guard now >= first.after else { return .notAdvancing }
      if now - first.after >= minimumTicks { break }
      guard waiting() else { return .notAdvancing }
    }
    let two = sample(
      round: firstRound + 1, maximumSpan: maximumSpan, counter: counter, waiting: waiting)
    guard two.answered else { return .noAnswer }
    guard let next = two.rendezvous else { return .outsideBracket }
    return next.follows(first, minimumTicks: minimumTicks) ? .common : .notAdvancing
  }
}
