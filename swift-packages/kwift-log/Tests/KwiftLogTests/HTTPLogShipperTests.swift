import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
@testable import KwiftLogShipping
import Testing

@Suite("HTTP log shipping buffer")
struct HTTPLogShipperTests {
  @Test func aFullBufferDropsTheOldestEntry() {
    let buffer = BoundedLogEntries(limit: 3)
    for index in 1...4 { buffer.append("entry \(index)") }

    #expect(buffer.takeFirst(limit: 3) == ["entry 2", "entry 3", "entry 4"])
  }

  @Test func aFullBufferCountsTheEntryItDropped() {
    let buffer = BoundedLogEntries(limit: 2)
    for index in 1...3 { buffer.append("entry \(index)") }

    #expect(buffer.droppedCount == 1)
  }

  @Test func sustainedOverflowKeepsTheNewestEntriesInOrder() {
    let buffer = BoundedLogEntries(limit: 3)
    for index in 1...100 { buffer.append("entry \(index)") }

    #expect(buffer.takeFirst(limit: 3) == ["entry 98", "entry 99", "entry 100"])
  }

  @Test func takingABatchLeavesLaterEntriesWaiting() {
    let buffer = BoundedLogEntries(limit: 4)
    for index in 1...3 { buffer.append("entry \(index)") }
    _ = buffer.takeFirst(limit: 2)

    #expect(buffer.takeFirst(limit: 4) == ["entry 3"])
  }

  @Test func finishingStopsNewEntriesButKeepsBufferedOnes() {
    let buffer = BoundedLogEntries(limit: 2)
    buffer.append("entry 1")
    buffer.finish()
    let accepted = buffer.append("entry 2")

    #expect((accepted, buffer.takeFirst(limit: 2)) == (false, ["entry 1"]))
  }
}

extension HTTPLogShipperTests {
  private actor Receiver {
    private var statuses: [Int]
    private var delay: Duration?
    private(set) var bodies: [Data] = []

    init(_ statuses: [Int] = [], delay: Duration? = nil) {
      self.statuses = statuses
      self.delay = delay
    }

    func receive(_ request: URLRequest) throws -> HTTPLogShipper.Reply {
      guard request.httpMethod == "POST", let data = request.httpBody else { throw URLError(.badURL) }
      bodies.append(data)
      let status = statuses.isEmpty ? 200 : statuses.removeFirst()
      if status == 0 { throw URLError(.timedOut) }
      return .init(status: status, retryAfter: delay)
    }

    func lines() throws -> [String] {
      try bodies.flatMap { try JSONDecoder().decode([String: [String]].self, from: $0)["events"] ?? [] }
    }
  }

  private func shipper(_ receiver: Receiver) throws -> HTTPLogShipper {
    let endpoint = try #require(URL(string: "https://logs.invalid/append"))
    return HTTPLogShipper(destination: .init(endpoint: endpoint, token: "test")) {
      try await receiver.receive($0)
    }
  }

  @Test func uploadPoolNeverBorrowsControlPlaneConnectionsOrCredentials() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpAdditionalHeaders = ["authorization": "unrelated"]
    let control = URLSession(configuration: configuration)
    defer { control.invalidateAndCancel() }
    let first = HTTPLogShipper.DeliverySession(template: control)
    let second = HTTPLogShipper.DeliverySession(template: nil)
    #expect(first.session !== control)
    #expect(first.session.delegateQueue !== control.delegateQueue)
    #expect(first.session !== second.session)
    #expect(first.session.configuration.httpAdditionalHeaders?["authorization"] == nil)
    #expect(first.session.configuration.urlCredentialStorage == nil)
    #expect(first.session.configuration.httpCookieStorage == nil)
    #expect(control.configuration.httpAdditionalHeaders?["authorization"] != nil)
  }

  @Test func bytePressureEvictsOldEntriesAndTruncatesOnScalarBoundaries() {
    let buffer = BoundedLogEntries(limit: 8, byteLimit: 12, entryLimit: 8)
    buffer.append("first")
    buffer.append("next")
    buffer.append("🌍🌍🌍")
    #expect(buffer.takeFirst(limit: 8) == ["next", "🌍…"])
    #expect(buffer.droppedCount == 1)
  }

  @Test func encodedLimitIncludesEscapingAndSuccessIsRateLimited() async throws {
    let receiver = Receiver()
    let sender = try shipper(receiver)
    let start = ContinuousClock.now
    let line = String(repeating: "\u{1}\"\\/🌍", count: 420)
    let events = Array(repeating: line, count: 20)
    for event in events { sender.entries.append(event) }
    await sender.flush(at: start)
    await sender.flush(at: start)
    #expect(await receiver.bodies.count == 1)
    for step in 1...events.count {
      await sender.flush(at: start + HTTPLogShipper.flushInterval * step)
    }
    let bodies = await receiver.bodies
    #expect(bodies.count > 1)
    #expect(bodies.allSatisfy { $0.count <= HTTPLogShipper.bodyLimit })
    let lines = try await receiver.lines()
    #expect(lines == events)
  }

  @Test(arguments: [400, 401, 403, 413, 307])
  func permanentRejectionCannotReplayOrFloodWithNewLogs(status: Int) async throws {
    let receiver = Receiver([status])
    let sender = try shipper(receiver)
    let start = ContinuousClock.now
    sender.entries.append("rejected")
    await sender.flush(at: start)
    for i in 1...500 {
      sender.entries.append("new \(i)")
      await sender.flush(at: start + .milliseconds(50 * i))
    }
    #expect(await receiver.bodies.count == 1)
    await sender.flush(at: start + .seconds(3600))
    let lines = try await receiver.lines()
    #expect(lines.prefix(2) == ["rejected", "new 1"])
  }

  @Test(arguments: [0, 408, 425, 429, 503])
  func transientFailureRetainsExactBatchAcrossOverflow(status: Int) async throws {
    let receiver = Receiver([status])
    let sender = try shipper(receiver)
    let start = ContinuousClock.now
    sender.entries.append("first")
    await sender.flush(at: start)
    for i in 1...50_000 { sender.entries.append("new \(i)") }
    await sender.flush(at: start + .milliseconds(500))
    #expect(await receiver.bodies.count == 1)
    await sender.flush(at: start + .seconds(3600))
    let bodies = await receiver.bodies
    #expect(bodies.count == 2 && bodies.first == bodies.last)
    await sender.flush(at: start + .seconds(7200))
    let lines = try await receiver.lines()
    #expect(lines.count > 2 && lines.last != "first")
  }

  @Test func retryBudgetSurvivesNewEntriesAndBatchRetirement() async throws {
    let receiver = Receiver(Array(repeating: 503, count: HTTPLogShipper.attemptLimit))
    let sender = try shipper(receiver)
    let start = ContinuousClock.now
    sender.entries.append("old")
    for step in 0..<HTTPLogShipper.attemptLimit {
      let now = start + .seconds(3600 * step)
      await sender.flush(at: now)
      sender.entries.append("new")
      await sender.flush(at: now + .milliseconds(100))
    }
    #expect(await receiver.bodies.count == HTTPLogShipper.attemptLimit)
    await sender.flush(at: start + .seconds(3600 * HTTPLogShipper.attemptLimit))
    let lines = try await receiver.lines()
    #expect(lines.filter { $0 == "old" }.count == HTTPLogShipper.attemptLimit)
    #expect(lines.last == "new")
  }

  @Test func serverDelayOverridesLocalBackoff() async throws {
    let now = Date(timeIntervalSince1970: 0)
    let delay = try #require(HTTPLogShipper.retryDelay("Thu, 01 Jan 1970 00:01:00 GMT", now: now))
    #expect(delay == HTTPLogShipper.retryDelay("60"))
    let receiver = Receiver([429], delay: delay)
    let sender = try shipper(receiver)
    let start = ContinuousClock.now
    sender.entries.append("wait")
    await sender.flush(at: start)
    await sender.flush(at: start + .seconds(59))
    #expect(await receiver.bodies.count == 1)
    await sender.flush(at: start + .seconds(120))
    #expect(await receiver.bodies.count == 2)
  }

  @Test func suspendedDeliveryOwnsTheOnlySlot() async throws {
    let (began, started) = AsyncStream<Void>.makeStream()
    let (release, resume) = AsyncStream<Void>.makeStream()
    let receiver = Receiver()
    let endpoint = try #require(URL(string: "https://logs.invalid/append"))
    let sender = HTTPLogShipper(destination: .init(endpoint: endpoint, token: "test")) { request in
      let reply = try await receiver.receive(request)
      if await receiver.bodies.count == 1 {
        started.finish()
        for await _ in release {}
      }
      return reply
    }
    sender.entries.append("first")
    let start = ContinuousClock.now
    async let delivery: Void = sender.flush(at: start)
    for await _ in began {}
    sender.entries.append("second")
    await sender.flush(at: start + .seconds(3600))
    resume.finish()
    await delivery
    #expect(await receiver.bodies.count == 1)
  }

  @Test func benchmarkSustainedOutage() async throws {
    let receiver = Receiver([503])
    let sender = try shipper(receiver)
    let clock = ContinuousClock()
    let event = String(repeating: "event ", count: 75)
    sender.entries.append(event)
    let start = clock.now
    await sender.flush(at: start)
    let elapsed = await clock.measure {
      for index in 1...250_000 {
        sender.entries.append(event)
        if index.isMultiple(of: 100) { await sender.flush(at: start + .milliseconds(10)) }
      }
    }
    #expect(await receiver.bodies.count == 1)
    #expect(sender.entries.droppedCount > 0)
    print("250000 writes during an outage took \(elapsed)")
  }
}
