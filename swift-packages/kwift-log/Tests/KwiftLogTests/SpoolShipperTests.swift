import Foundation
import Kten
import KwiftLog
@testable import KwiftLogShipping
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A log service that answers with scripted statuses and keeps every batch
/// it accepted.
actor FakeLogService {
  private(set) var accepted: [LogBatch] = []
  private(set) var attempts = 0
  private var statuses: [Int]

  init(statuses: [Int] = []) {
    self.statuses = statuses
  }

  func answer(_ request: URLRequest) throws -> LogSpoolShipper.Reply {
    attempts += 1
    let status = statuses.isEmpty ? 200 : statuses.removeFirst()
    if (200..<300).contains(status) {
      accepted.append(try KtenDecoder().decode(LogBatch.self, from: request.httpBody ?? Data()))
    }
    return LogSpoolShipper.Reply(status: status)
  }

  var records: [LogRecord] { accepted.flatMap(\.records) }
}

@Suite("spool shipper")
struct SpoolShipperTests {
  private func shipper(root: URL, service: FakeLogService) -> LogSpoolShipper {
    LogSpoolShipper(
      configuration: .init(root: root, endpoint: URL(string: "http://[::1]:1/v1/logs/events")!, recordLimit: 50, heartbeatInterval: .seconds(3600)),
      spool: nil
    ) { request in try await service.answer(request) }
  }

  @Test func acceptedRecordsAreSentOnce() async throws {
    let root = TemporaryFolder()
    let spool = try LogSpool(directory: root.url.appending(path: "acshostd"), source: LogSource(service: "acshostd"))
    for index in 1...120 { spool.append(sampleEvent(index)) }
    let service = FakeLogService()
    let shipper = shipper(root: root.url, service: service)

    for _ in 0..<5 { _ = await shipper.pass() }

    let records = await service.records
    #expect(records.map(\.sequence) == Array(1...120))
    #expect(await service.accepted.allSatisfy { $0.source.service == "acshostd" })
  }

  @Test func aFailedUploadIsSentAgainAndNothingIsLost() async throws {
    let root = TemporaryFolder()
    let spool = try LogSpool(directory: root.url.appending(path: "acsd"), source: LogSource(service: "acsd"))
    for index in 1...10 { spool.append(sampleEvent(index)) }
    let service = FakeLogService(statuses: [503])
    let shipper = shipper(root: root.url, service: service)

    let failed = await shipper.pass()
    let retried = await shipper.pass(now: .now + .seconds(120))

    #expect(failed.failed == 1)
    #expect(retried.shipped == 10)
    #expect(await service.records.map(\.sequence) == Array(1...10))
  }

  @Test func noBusyServiceStarvesAnother() async throws {
    let root = TemporaryFolder()
    let busy = try LogSpool(directory: root.url.appending(path: "busy"), source: LogSource(service: "busy"))
    let quiet = try LogSpool(directory: root.url.appending(path: "quiet"), source: LogSource(service: "quiet"))
    for index in 1...500 { busy.append(sampleEvent(index)) }
    quiet.append(sampleEvent(1))
    let service = FakeLogService()
    let shipper = shipper(root: root.url, service: service)

    _ = await shipper.pass()

    #expect(await service.accepted.contains { $0.source.service == "quiet" })
  }

  @Test func aBacktracerReportIsShippedAsACrashAndRemoved() async throws {
    let root = TemporaryFolder()
    let crashes = root.url.appending(path: "harmonyd/crashes", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: crashes, withIntermediateDirectories: true)
    let report = crashes.appending(path: "harmonyd-4242.log")
    try Data("Crash: Fatal error: Index out of range\nThread 0 crashed:\n0 0x0000000000412345".utf8).write(to: report)
    let service = FakeLogService()
    let shipper = shipper(root: root.url, service: service)

    _ = await shipper.pass()

    let crash = try #require(await service.records.first)
    #expect(crash.kind == .crash)
    #expect(await service.accepted.first?.source.service == "harmonyd")
    #expect(crash.event.fields.contains { $0.name == "backtrace" })
    #expect(!FileManager.default.fileExists(atPath: report.path))
  }

  @Test func theSpoolRootLimitDropsTheOldestFinishedSegmentsVisibly() async throws {
    let root = TemporaryFolder()
    let old = try LogSpool(
      directory: root.url.appending(path: "old"), source: LogSource(service: "old", started: Date(timeIntervalSince1970: 1_000)),
      limits: .init(segmentBytes: 4 << 10, capacityBytes: 1 << 20))
    for index in 1...400 { old.append(sampleEvent(index)) }
    old.close()
    let own = try LogSpool(directory: root.url.appending(path: "kwift-log-shipper"), source: LogSource(service: "kwift-log-shipper"))
    let shipper = LogSpoolShipper(
      configuration: .init(root: root.url, endpoint: URL(string: "http://[::1]:1/v1/logs/events")!, spoolLimit: 16 << 10, heartbeatInterval: .seconds(3600)),
      spool: own
    ) { _ in LogSpoolShipper.Reply(status: 503) }

    _ = await shipper.pass()

    let remaining = try LogSpoolReader(directory: root.url.appending(path: "old")).segments()
    let notes = try readAll(root.url.appending(path: "kwift-log-shipper"))
    #expect(remaining.count < 10)
    #expect(notes.contains { $0.kind == .loss })
  }
}
