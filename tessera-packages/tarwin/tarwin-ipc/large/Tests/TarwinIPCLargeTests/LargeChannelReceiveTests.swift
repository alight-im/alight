import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCLarge
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

private final class SnapshotState {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var captures: [(address: UInt64, byteCount: Int)] = []
  var released: [UInt64] = []
}

private struct SnapshotTransfers: ChannelPageTransfers {
  let state: SnapshotState
  var pageSize: UInt64 { state.pageSize }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    state.captures.append((address, byteCount))
    guard byteCount >= 0, let base = UnsafeRawPointer(bitPattern: UInt(address)) else {
      return .invalidUser
    }
    let token = state.next
    state.next += 1
    state.snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard byteCount >= 0, output.count >= byteCount,
      let snapshot = state.snapshots[token], snapshot.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    XCTAssertNotNil(state.snapshots.removeValue(forKey: token))
    state.released.append(token)
  }
}

/// One process holding both ends of a kernel-shaped channel pair, with the
/// transfer slots the copy-on-write queue requires.
private final class LargeChannelHarness: ChannelNamespace {
  static let messages = 4
  let koids = KoidSource()
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2 * messages)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 << 16, alignment: 4096)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 2 * messages * 64)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2 * messages)
  let snapshotState = SnapshotState()
  var pair: ChannelPair
  var table: HandleTable

  init() {
    for index in 0..<3 {
      (heads + index).initialize(
        to: ObjectHeader(
          source: koids, ownerJob: 1,
          kind: index == 2 ? TarwinKind.memory : TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    }
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    table = HandleTable(storage: cells, salt: 9)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    let transferSlots = self.transferSlots
    func queue(_ index: Int) -> ChannelQueue {
      let first = index * Self.messages
      return ChannelQueue(
        lengths: .init(rebasing: lengths[first..<first + Self.messages]),
        bytes: .init(rebasing: payload[(index << 16)..<((index + 1) << 16)]),
        grants: .init(start: grants.baseAddress! + first * 64, count: Self.messages * 64),
        transfers: .init(rebasing: transferSlots[first..<first + Self.messages]))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    var transfers = SnapshotTransfers(state: snapshotState)
    pair.close(.a, transfers: &transfers, retire: { _ in }, notify: { _ in })
    pair.close(.b, transfers: &transfers, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    heads.deinitialize(count: 3)
    heads.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    payload.deallocate()
    grants.deallocate()
  }

  func handle(_ object: Int, rights: UInt64 = TarwinRights.defaultCreated) -> UInt64 {
    guard case .installed(let name) = table.install(.init(heads + object), rights: rights) else {
      XCTFail("handle table full")
      return 0
    }
    return name
  }

  func object(of name: UInt64) -> Int? {
    switch table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .found(let grant):
      let header = grant.header
      grant.drop { _ in }
      for index in 0..<3 where header == UnsafePointer(heads + index) { return index }
      return nil
    default: return nil
    }
  }

  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    body(&pair, &table) { _ in }
  }

  struct Memory: ChannelUserInput, ChannelUserOutput {
    var userRange: Range<UInt64> { 4096..<(1 << 47) }

    func withCaptured(
      names: Range<UInt64>, bytes: Range<UInt64>?,
      _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
    ) -> CallResult? {
      var handles = [UInt64](repeating: 0, count: names.count / 8)
      if !names.isEmpty {
        let from = UnsafePointer<UInt64>(bitPattern: UInt(names.lowerBound))!
        for index in handles.indices { handles[index] = from[index] }
      }
      return handles.withUnsafeBufferPointer { handles in
        guard let bytes else { return body(handles, nil) }
        let data = [UInt8](
          UnsafeRawBufferPointer(
            start: UnsafeRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count))
        return data.withUnsafeBytes { body(handles, $0) }
      }
    }

    func withWritable(
      bytes: Range<UInt64>, names: Range<UInt64>,
      _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
    ) -> CallResult? {
      body(
        UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count),
        UnsafeMutableBufferPointer(
          start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(names.lowerBound)),
          count: names.count / 8))
    }
  }

  struct Lifecycle: HandleRetirement {
    func retire(_ header: UnsafePointer<ObjectHeader>) {}
    func invalidate(_ name: UInt64) {}
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  }
}

final class LargeChannelReceiveTests: XCTestCase {
  private func address(of pointer: UnsafeRawPointer?) -> UInt64 {
    UInt64(UInt(bitPattern: pointer))
  }

  func testCopyOnWriteMessageIsReadThroughTransferOwnerExactlyOnce() {
    let harness = LargeChannelHarness()
    let transfers = SnapshotTransfers(state: harness.snapshotState)
    var writer = ChannelWriteCalls(
      space: harness, memory: LargeChannelHarness.Memory(),
      lifecycle: LargeChannelHarness.Lifecycle(), transfers: transfers)
    var reader = LargeChannelReceiveCalls(
      space: harness, memory: LargeChannelHarness.Memory(), transfers: transfers)
    let channel = harness.handle(0)
    let readerChannel = harness.handle(1)

    let source = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { source.deallocate() }
    for index in source.indices { source[index] = UInt8(index % 251) }
    let noHandles = [UInt64]()
    var writeResult = noHandles.withUnsafeBufferPointer { handles in
      [
        channel, address(of: source.baseAddress), UInt64(source.count),
        address(of: handles.baseAddress), 0,
      ].withUnsafeBufferPointer { writer.invoke(number: TarwinCall.channelWrite, words: $0) }
    }
    XCTAssertEqual(writeResult.status, 0)
    XCTAssertEqual(harness.snapshotState.captures.count, 1)

    // The sender's later write is not part of the queued snapshot.
    source[100] = 0xaa
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 4096)
    defer { output.deallocate() }
    var handleOutput = [UInt64](repeating: 0, count: 1)
    let readResult = handleOutput.withUnsafeMutableBufferPointer { handles in
      [
        readerChannel, address(of: output.baseAddress), UInt64(output.count),
        address(of: handles.baseAddress), UInt64(handles.count),
      ].withUnsafeBufferPointer { reader.invoke(number: TarwinCall.channelRead, words: $0) }
    }
    XCTAssertEqual(readResult.status, 0)
    XCTAssertEqual(readResult.first, UInt64(source.count))
    XCTAssertEqual(readResult.second, 0)
    XCTAssertEqual(output[100], UInt8(100 % 251))
    XCTAssertEqual(harness.snapshotState.released.count, 1)
    XCTAssertTrue(harness.snapshotState.snapshots.isEmpty)
    writeResult = CallResult()
    _ = writeResult
  }

  func testMemoryObjectHandlePassesAsPayloadHandle() {
    let harness = LargeChannelHarness()
    let transfers = SnapshotTransfers(state: harness.snapshotState)
    var writer = ChannelWriteCalls(
      space: harness, memory: LargeChannelHarness.Memory(),
      lifecycle: LargeChannelHarness.Lifecycle(), transfers: transfers)
    var reader = LargeChannelReceiveCalls(
      space: harness, memory: LargeChannelHarness.Memory(), transfers: transfers)
    let channel = harness.handle(0)
    let readerChannel = harness.handle(1)
    let memory = harness.handle(2)
    var byte: UInt8 = 7

    let writeResult = [memory].withUnsafeBufferPointer { passed in
      withUnsafeBytes(of: &byte) { bytes in
        [
          channel, address(of: bytes.baseAddress), UInt64(bytes.count),
          address(of: passed.baseAddress), UInt64(passed.count),
        ].withUnsafeBufferPointer { writer.invoke(number: TarwinCall.channelWrite, words: $0) }
      }
    }
    XCTAssertEqual(writeResult.status, 0)

    var outputByte: UInt8 = 0
    var received = [UInt64](repeating: 0, count: 1)
    let readResult = received.withUnsafeMutableBufferPointer { handles in
      withUnsafeMutableBytes(of: &outputByte) { output in
        [
          readerChannel, address(of: output.baseAddress), UInt64(output.count),
          address(of: handles.baseAddress), UInt64(handles.count),
        ].withUnsafeBufferPointer { reader.invoke(number: TarwinCall.channelRead, words: $0) }
      }
    }
    XCTAssertEqual(readResult.status, 0)
    XCTAssertEqual(readResult.first, 1)
    XCTAssertEqual(readResult.second, 1)
    XCTAssertEqual(harness.object(of: received[0]), 2)
    XCTAssertEqual(outputByte, 7)
  }

  func testClosingTheReceiverReleasesAnUnreadCopyOnWriteCaptureExactlyOnce() {
    let harness = LargeChannelHarness()
    let transfers = SnapshotTransfers(state: harness.snapshotState)
    var writer = ChannelWriteCalls(
      space: harness, memory: LargeChannelHarness.Memory(),
      lifecycle: LargeChannelHarness.Lifecycle(), transfers: transfers)
    let channel = harness.handle(0)
    let source = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { source.deallocate() }
    for index in source.indices { source[index] = UInt8(index % 253) }
    let noHandles = [UInt64]()
    let writeResult = noHandles.withUnsafeBufferPointer { handles in
      [
        channel, address(of: source.baseAddress), UInt64(source.count),
        address(of: handles.baseAddress), 0,
      ].withUnsafeBufferPointer { writer.invoke(number: TarwinCall.channelWrite, words: $0) }
    }
    XCTAssertEqual(writeResult.status, 0)
    XCTAssertEqual(harness.snapshotState.captures.count, 1)

    var closing = SnapshotTransfers(state: harness.snapshotState)
    harness.pair.close(
      .b, transfers: &closing, retire: { _ in }, notify: { _ in })

    XCTAssertEqual(harness.snapshotState.released.count, 1)
    XCTAssertTrue(harness.snapshotState.snapshots.isEmpty)
  }
}
