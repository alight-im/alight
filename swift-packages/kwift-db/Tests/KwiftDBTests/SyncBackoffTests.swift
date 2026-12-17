import KwiftDB
import Testing

/// The waits between a sync client's redials.
@Suite("Sync backoff")
struct SyncBackoffTests {
  @Test("waits grow with each failed attempt, stay within their ceiling and never pass the longest")
  func grows() {
    var backoff = SyncBackoff(first: .milliseconds(100), longest: .seconds(2))
    var ceilings: [Duration] = []
    for _ in 0..<20 {
      let ceiling = backoff.ceiling
      let wait = backoff.next()
      #expect(wait >= ceiling / 2 && wait <= ceiling, "wait \(wait) outside \(ceiling / 2)...\(ceiling)")
      #expect(wait <= backoff.longest)
      ceilings.append(ceiling)
    }
    #expect(ceilings == ceilings.sorted(), "ceilings shrank: \(ceilings)")
    #expect(ceilings.first == backoff.first)
    #expect(ceilings.last == backoff.longest)
  }

  @Test("waits are jittered, so clients dropped together do not redial together")
  func jittered() {
    var waits: Set<Duration> = []
    for _ in 0..<20 {
      var backoff = SyncBackoff(first: .seconds(1), longest: .seconds(30))
      waits.insert(backoff.next())
    }
    #expect(waits.count > 1)
  }

  @Test("a session that worked starts the waits over")
  func resets() {
    var backoff = SyncBackoff(first: .milliseconds(100), longest: .seconds(2))
    for _ in 0..<10 { _ = backoff.next() }
    #expect(backoff.ceiling == backoff.longest)
    backoff.reset()
    #expect(backoff.attempts == 0)
    #expect(backoff.next() <= backoff.first)
  }
}
