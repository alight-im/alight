import Testing

@testable import TarwinCounters

// §28.3: "per thread or process for its owner, system-wide with the Debug
// resource". The table is what makes a session findable by its target.

@Test func aStoppedSessionAnswersItsTotalOnceAndItsTokenDies() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  let token = sessions.open(.thread, target: 7, try selection(.cycles))
  #expect(token != 0)
  #expect(sessions.targeted == 1)
  #expect(sessions.total(token) == 0)
  // Finishing needs a close first.
  #expect(sessions.finish(token) == .unknown)
  #expect(sessions.close(token))
  #expect(!sessions.close(token))
  #expect(sessions.targeted == 0)
  #expect(sessions.finish(token) == .finished(0))
  #expect(sessions.finish(token) == .unknown)
  #expect(sessions.total(token) == nil)
  // The record is reused under a token the old one cannot be mistaken for.
  let again = sessions.open(.thread, target: 7, try selection(.cycles))
  #expect(again != 0 && again != token)
  #expect(sessions.total(token) == nil)
  #expect(sessions.total(again) == 0)
}

@Test func aSessionACpuStillCountsForIsNotFreed() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  let token = sessions.open(.process, target: 3, try selection(.instructions))
  let key = try #require(CounterSessions.key(.process, 3))
  var held: [CounterSessions.Held] = []
  sessions.each(key) { held.append($0) }
  #expect(held.count == 1 && held[0].token == token)
  sessions.fold(held[0].index, 500)
  #expect(sessions.close(token))
  #expect(sessions.finish(token) == .scheduled)
  // Closed sessions are not found any more.
  var after = 0
  sessions.each(key) { _ in after += 1 }
  #expect(after == 0)
  sessions.unhold(held[0].index)
  #expect(sessions.finish(token) == .finished(500))
}

@Test func kernelCountsNeedTheSystemScope() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  let both = try selection(.cycles, kernel: true)
  #expect(sessions.open(.thread, target: 5, both) == 0)
  #expect(sessions.open(.process, target: 5, both) == 0)
  #expect(sessions.open(.system, target: 0, both) != 0)
  // A system session has no target, a thread session must have one.
  #expect(sessions.open(.system, target: 5, both) == 0)
  #expect(sessions.open(.thread, target: 0, try selection(.cycles)) == 0)
  // A selection counts somewhere and samples no faster than allowed.
  #expect(CounterSelection(event: .cycles, user: false, kernel: false) == nil)
  #expect(CounterSelection(event: .cycles, period: CounterSelection.minimumPeriod - 1) == nil)
  #expect(CounterSelection(event: .cycles, period: CounterSelection.maximumPeriod + 1) == nil)
  #expect(CounterSelection(event: .cycles, raw: 9) == nil)
}

@Test func aSelectionSurvivesTheCallEncoding() throws {
  for event in [CounterEvent.cycles, .instructions, .branchMisses, .raw] {
    let original = try selection(
      event, raw: event == .raw ? 0x1234 : 0, user: true, kernel: event == .raw,
      period: 100_000)
    #expect(
      CounterSelection(word: original.word, raw: original.raw, period: original.period)
        == original)
  }
  #expect(CounterSelection(word: 0x101 | 1 << 10, raw: 0, period: 0) == nil)
  #expect(CounterSelection(word: 0x100 | 99, raw: 0, period: 0) == nil)
}

@Test func aFullGroupRefusesAndOtherTargetsAreUntouched() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  var tokens: [UInt64] = []
  for _ in 0..<CounterSessions.groupKeys {
    tokens.append(sessions.open(.thread, target: 11, try selection(.cycles)))
  }
  #expect(!tokens.contains(0))
  #expect(Set(tokens).count == tokens.count)
  #expect(sessions.open(.thread, target: 11, try selection(.cycles)) == 0)
  // Room again once one is finished.
  #expect(sessions.close(tokens[3]))
  #expect(sessions.finish(tokens[3]) == .finished(0))
  #expect(sessions.open(.thread, target: 11, try selection(.cycles)) != 0)
}

@Test func concurrentStartsAndStopsLoseNoSessionAndNoCount() async throws {
  let table = try #require(Table(capacity: 4096))
  let sessions = table.sessions
  let totals = await withTaskGroup(of: UInt64.self) { group in
    for worker in 0..<4 {
      group.addTask {
        var sum: UInt64 = 0
        for round in 0..<2_000 {
          let target = UInt64(worker * 10_000 + round % 50 + 1)
          guard let chosen = CounterSelection(event: .cycles) else { continue }
          let token = sessions.open(.thread, target: target, chosen)
          if token == 0 { continue }
          guard let key = CounterSessions.key(.thread, target) else { continue }
          sessions.each(key) { held in
            if held.token == token { sessions.fold(held.index, 3) }
            sessions.unhold(held.index)
          }
          if sessions.close(token), case .finished(let total) = sessions.finish(token) {
            sum += total
          }
        }
        return sum
      }
    }
    var all: [UInt64] = []
    for await total in group { all.append(total) }
    return all
  }
  // Every session each worker opened was its own, folded once, and freed.
  #expect(totals.allSatisfy { $0 == 3 * 2_000 })
  #expect(sessions.targeted == 0)
}

@Test func anUnpublishedSessionIsInvisibleUntilPublished() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  let token = sessions.openUnpublished(.thread, target: 19, try selection(.cycles))
  #expect(token != 0)
  let key = try #require(CounterSessions.key(.thread, 19))
  var found = 0
  sessions.each(key) { held in
    found += 1
    sessions.unhold(held.index)
  }
  #expect(found == 0)
  #expect(sessions.targeted == 0)
  #expect(!sessions.close(token))

  #expect(sessions.publish(token, scope: .thread, target: 19))
  #expect(sessions.targeted == 1)
  sessions.each(key) { held in
    found += 1
    sessions.unhold(held.index)
  }
  #expect(found == 1)
  #expect(!sessions.publish(token, scope: .thread, target: 19))
  #expect(sessions.close(token))
  #expect(sessions.finish(token) == .finished(0))
}

@Test func anUnpublishedSessionRollsBackWithoutTouchingAdoptionCounts() throws {
  let table = try #require(Table(capacity: 64))
  let sessions = table.sessions
  let change = sessions.change
  let token = sessions.openUnpublished(.process, target: 23, try selection(.instructions))
  #expect(token != 0)
  #expect(sessions.change == change)
  #expect(sessions.targeted == 0)
  #expect(sessions.discardUnpublished(token))
  #expect(!sessions.discardUnpublished(token))
  #expect(sessions.total(token) == nil)
  #expect(sessions.change == change)
  #expect(sessions.targeted == 0)

  // The record can be reused, but the dead token's generation cannot.
  let again = sessions.open(.process, target: 23, try selection(.instructions))
  #expect(again != 0)
  #expect(again != token)
  #expect(sessions.total(token) == nil)
  #expect(sessions.total(again) == 0)
}
