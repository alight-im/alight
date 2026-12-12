import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

private final class WatchProbeHandler: FsRequestHandler {
  var ordinaryRequests = 0

  func handle<S: ReadOnlyShares & ~Copyable>(_ request: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  ) {
    ordinaryRequests += 1
    return (.ok, 0)
  }
}

private final class WatchProbeSource: FsWatchOverflowSource {
  var available = true
  var overflow = false
  var takes = 0

  var canWatchOverflow: Bool { available }

  func takeWatchOverflow() -> Bool {
    takes += 1
    defer { overflow = false }
    return overflow
  }
}

private struct WatchProbeShares: ReadOnlyShares {
  var written: [UInt64: [UInt8]] = [:]

  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { [] }

  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard bytes.count <= capacity else { return false }
    written[share] = bytes
    return true
  }
}

private func withWatchProbeServer(
  watch: WatchProbeSource?,
  _ body: (
    inout FsWatchableRequestServer<WatchProbeHandler>,
    inout RingEndpoint,
    inout RingEndpoint
  ) -> Void
) {
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
  defer { raw.deallocate() }
  guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64) else {
    XCTFail("ring construction failed")
    return
  }
  var produce = mapping.endpoint(completion: false, producer: true)!
  var consume = mapping.endpoint(completion: true, producer: false)!
  guard var server = FsWatchableRequestServer(
    handler: WatchProbeHandler(), watch: watch, epoch: 17,
    requests: mapping.endpoint(completion: false, producer: false)!,
    replies: mapping.endpoint(completion: true, producer: true)!)
  else {
    XCTFail("server construction failed")
    return
  }
  body(&server, &produce, &consume)
}

private func push(
  _ record: FsRecord, into endpoint: inout RingEndpoint, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .transferred = endpoint.push(record.record()) else {
    XCTFail("request ring refused the record", file: file, line: line)
    return
  }
}

private func popReply(from endpoint: inout RingEndpoint) -> FsReply? {
  var record = RingRecord()
  guard case .transferred = endpoint.pop(into: &record) else { return nil }
  return FsReply(record: record)
}

final class WatchableRequestServerTests: XCTestCase {
  func testWatchParksBehindOrdinaryWorkAndOverflowCompletesExactlyOnce() {
    let source = WatchProbeSource()
    withWatchProbeServer(watch: source) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      push(FsRecord(
        op: .watch, id: 1, node: 1, other: 0, offset: 0,
        input: 0, output: 3, inputBytes: 0, outputBytes: 24), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .waitRequest)
      XCTAssertNil(popReply(from: &clientReplies))

      push(FsRecord(
        op: .sync, id: 2, node: 1, other: 0, offset: 0,
        input: 0, output: 0, inputBytes: 0, outputBytes: 0), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(popReply(from: &clientReplies), FsReply(epoch: 17, id: 2, status: .ok, produced: 0))

      source.overflow = true
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(popReply(from: &clientReplies), FsReply(epoch: 17, id: 1, status: .ok, produced: 24))
      XCTAssertEqual(shares.written[3]?.count, 24)
      XCTAssertEqual(shares.written[3]?.first, 24)
      XCTAssertEqual(shares.written[3]?.dropFirst().allSatisfy { $0 == 0 }, true)
      XCTAssertFalse(source.overflow)
    }
  }

  func testImmediateOverflowMalformedShapeAndUnsupportedSourceAreDistinct() {
    let source = WatchProbeSource()
    source.overflow = true
    withWatchProbeServer(watch: source) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      push(FsRecord(
        op: .watch, id: 1, node: 1, other: 0, offset: 0,
        input: 0, output: 3, inputBytes: 0, outputBytes: 24), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(popReply(from: &clientReplies), FsReply(epoch: 17, id: 1, status: .ok, produced: 24))

    }

    // A nonzero watch offset is outside the fixed-record contract itself.
    // The server therefore treats the ring as damaged rather than inventing
    // an operation answer to a record it cannot decode.
    withWatchProbeServer(watch: source) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      push(FsRecord(
        op: .watch, id: 1, node: 1, other: 0, offset: 1,
        input: 0, output: 3, inputBytes: 0, outputBytes: 24), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .stopped)
      XCTAssertNil(popReply(from: &clientReplies))
    }

    // Too small an output share is still a decodable request. The long-poll
    // service answers that it cannot provide the service rather than
    // truncating the overflow record.
    withWatchProbeServer(watch: source) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      push(FsRecord(
        op: .watch, id: 1, node: 1, other: 0, offset: 0,
        input: 0, output: 3, inputBytes: 0, outputBytes: 23), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(popReply(from: &clientReplies), FsReply(epoch: 17, id: 1, status: .unsupported, produced: 0))
    }

    withWatchProbeServer(watch: nil) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      push(FsRecord(
        op: .watch, id: 1, node: 1, other: 0, offset: 0,
        input: 0, output: 3, inputBytes: 0, outputBytes: 24), into: &clientRequests)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(popReply(from: &clientReplies), FsReply(epoch: 17, id: 1, status: .unsupported, produced: 0))
    }
  }

  func testWatchOverflowCompletionDoesNotScanRequestHistory() {
    let source = WatchProbeSource()
    withWatchProbeServer(watch: source) { server, clientRequests, clientReplies in
      var shares = WatchProbeShares()
      var steps = 0
      for cycle in 1...256 {
        push(FsRecord(
          op: .watch, id: UInt64(cycle * 2 - 1), node: 1, other: 0, offset: 0,
          input: 0, output: 3, inputBytes: 0, outputBytes: 24), into: &clientRequests)
        if server.step(shares: &shares, signalSpace: {}, signalReply: {}) == .waitRequest { steps += 1 }
        push(FsRecord(
          op: .sync, id: UInt64(cycle * 2), node: 1, other: 0, offset: 0,
          input: 0, output: 0, inputBytes: 0, outputBytes: 0), into: &clientRequests)
        if server.step(shares: &shares, signalSpace: {}, signalReply: {}) == .replied { steps += 1 }
        _ = popReply(from: &clientReplies)
        source.overflow = true
        if server.step(shares: &shares, signalSpace: {}, signalReply: {}) == .replied { steps += 1 }
        _ = popReply(from: &clientReplies)
      }
      XCTAssertEqual(steps, 256 * 3)
      // Every cycle is the same three-step state machine independent of how
      // many watch generations preceded it: park one request, answer one
      // ordinary request, complete one overflow. This is the operation's
      // fixed-cost evidence rather than a timing constant.
      XCTAssertEqual(server.handler.ordinaryRequests, 256)
    }
  }
}
