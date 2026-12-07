import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

@testable import TarwinVirtioFS

private func serverU32(_ value: UInt32) -> [UInt8] { FuseWire.u32(value) }
private func serverU64(_ value: UInt64) -> [UInt8] { FuseWire.u64(value) }

/// A minimal frame-boundary endpoint for server-composition tests. It is not
/// a volume-operation double: it proves INIT's exact wire transaction and
/// then has no further behavior to fake.
private final class InitOnlyFuseTransport: FuseMessageTransport {
  var invalidated = false

  func invalidate() { invalidated = true }

  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard !invalidated, !highPriority, frame.count == 56,
      FuseWire.readU32(frame, 0) == UInt32(frame.count),
      FuseWire.readU32(frame, 4) == FuseWire.initialize
    else { return nil }
    let unique = FuseWire.readU64(frame, 8)
    var answer = serverU32(7) + serverU32(34) + serverU32(0) + serverU32(0)
    answer += [64, 0, 48, 0]
    answer += serverU32(128 * 1024) + serverU32(1)
    answer += [8, 0, 0, 0]
    answer += [UInt8](repeating: 0, count: 32)
    return serverU32(UInt32(16 + answer.count)) + serverU32(0) + serverU64(unique) + answer
  }
}

private final class ServerScriptedNotifications: FuseNotificationPolling {
  var events: [FuseNotification] = []
  var failed = false

  func pollNotifications() -> [FuseNotification]? {
    guard !failed else { return nil }
    defer { events.removeAll() }
    return events
  }
}

private struct FuseServerShares: ReadOnlyShares {
  var written: [UInt64: [UInt8]] = [:]

  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { [] }

  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard bytes.count <= capacity else { return false }
    written[share] = bytes
    return true
  }
}

final class FuseFileServerTests: XCTestCase {
  /// The production virtio-fs server composition connects device-originated
  /// invalidations to the A.5 long-poll watch operation. The overflow record
  /// is deliberately coarse because FUSE notification parent evidence cannot
  /// be translated into kernel Watch ancestry for every watcher.
  func testNotificationOverflowCompletesParkedA5Watch() throws {
    let notifications = ServerScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: InitOnlyFuseTransport()),
      notificationSource: notifications)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var server = FuseFileServer(
        volume: volume, epoch: 29,
        requests: mapping.endpoint(completion: false, producer: false)!,
        replies: mapping.endpoint(completion: true, producer: true)!)
    else { return XCTFail("server construction failed") }
    var clientRequests = mapping.endpoint(completion: false, producer: true)!
    var clientReplies = mapping.endpoint(completion: true, producer: false)!
    var shares = FuseServerShares()

    let watch = FsRecord(
      op: .watch, id: 1, node: volume.root, other: 0, offset: 0,
      input: 0, output: 3, inputBytes: 0, outputBytes: 24)
    guard case .transferred = clientRequests.push(watch.record()) else {
      return XCTFail("request ring refused the watch")
    }
    XCTAssertEqual(
      server.step(shares: &shares, signalSpace: {}, signalReply: {}), ReadOnlyStep.waitRequest)

    notifications.events = [.invalidateEntry(parent: 1, name: [120], expireOnly: false)]
    XCTAssertEqual(
      server.step(shares: &shares, signalSpace: {}, signalReply: {}), ReadOnlyStep.replied)
    var record = RingRecord()
    guard case .transferred = clientReplies.pop(into: &record) else {
      return XCTFail("watch completion missing")
    }
    XCTAssertEqual(FsReply(record: record), FsReply(epoch: 29, id: 1, status: .ok, produced: 24))
    XCTAssertEqual(shares.written[3]?.count, 24)
    XCTAssertEqual(shares.written[3]?.first, 24)
    XCTAssertEqual(shares.written[3]?.dropFirst().allSatisfy { $0 == 0 }, true)
  }
}
