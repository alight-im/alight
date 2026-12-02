import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

private final class PairOwner: ChannelNamespace {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 4)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 4096)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  var pair: ChannelPair, table: HandleTable
  init() {
    let ids = KoidSource()
    for i in 0..<4 {
      (heads + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1,
          kind: i == 3 ? TarwinKind.port : TarwinKind.channel, maximumRights: 15)!)
    }
    lengths.initialize(repeating: .init())
    transferSlots.initialize(repeating: 0)
    table = HandleTable(storage: cells, salt: 4)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    let transferSlots = self.transferSlots
    func fifo(_ i: Int) -> ChannelQueue {
      ChannelQueue(
        lengths: .init(rebasing: lengths[i...i]),
        bytes: .init(rebasing: payload[(64 * 1024 * i)..<(64 * 1024 * i + 64 * 1024)]),
        grants: .init(start: grants.baseAddress! + 64 * i, count: 64),
        transfers: .init(rebasing: transferSlots[i...i]))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: fifo(0), toB: fifo(1))!
  }
  deinit {
    pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    table.drain { _ in XCTFail() }
    for i in 0..<4 { XCTAssertEqual((heads + i).pointee.release(), .destroy) }
    cells.deinitialize()
    cells.deallocate()
    heads.deinitialize(count: 4)
    heads.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    grants.deallocate()
  }
  func install(_ index: Int, rights: UInt64) -> UInt64 {
    guard case .installed(let name) = table.install(.init(heads + index), rights: rights)
    else {
      XCTFail()
      return 0
    }
    return name
  }
  var notified: [UInt64] = []
  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    body(&pair, &table) { [self] in notified.append($0.pointee.koid) }
  }
}

private final class Output: ChannelUserOutput {
  let userRange: Range<UInt64> = 8..<0x3000
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  var calls = 0, permit = true
  init() { names.initialize(repeating: 0) }
  deinit {
    bytes.deallocate()
    names.deinitialize()
    names.deallocate()
  }
  func withWritable(
    bytes b: Range<UInt64>, names h: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    calls += 1
    guard permit,
      b.isEmpty || b.lowerBound == 0x1000 && b.count <= bytes.count,
      h.isEmpty || h == 0x2000..<0x2008
    else { return nil }
    return body(.init(rebasing: bytes.prefix(b.count)), .init(rebasing: names.prefix(h.count / 8)))
  }
}

private struct Capture: ChannelUserInput {
  let userRange: Range<UInt64> = 1..<0x20000
  var names: [UInt64] = [], data: [UInt8] = [3, 7]
  var fault = false
  var calls = 0
  mutating func withCaptured(
    names h: Range<UInt64>, bytes b: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    calls += 1
    guard h.count == names.count * 8, h.isEmpty || h.lowerBound == 0x2000 else { return nil }
    return names.withUnsafeBufferPointer { handles in
      guard !fault, let b, b.count == data.count else { return body(handles, nil) }
      return data.withUnsafeBytes { body(handles, $0) }
    }
  }
}

private final class CowTransfers: ChannelPageTransfers {
  var pageSize: UInt64 { 4096 }
  var captures: [(UInt64, Int)] = []
  var releases: [UInt64] = []
  func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures.append((address, byteCount))
    return .captured(UInt64(captures.count))
  }
  func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { true }
  func releaseCopyOnWrite(_ token: UInt64) { releases.append(token) }
}

private struct Events: HandleRetirement {
  var removed: [UInt64] = []
  mutating func invalidate(_ name: UInt64) { removed.append(name) }
  func retire(_ header: UnsafePointer<ObjectHeader>) { XCTFail("fixture holds a reference") }
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {}
}

final class WriteTests: XCTestCase {
  func testMoveOrDropOnlyAfterTransferAndEndpointPreflight() {
    let owner = PairOwner()
    let writer = owner.install(0, rights: 8)
    let readOnly = owner.install(1, rights: 4)
    let denied = owner.install(2, rights: 4)
    var calls = ChannelWriteCalls(space: owner, memory: Capture(), lifecycle: Events(), transfers: ChannelWriteNoPageTransfers())
    func send(_ name: UInt64, _ handles: [UInt64], length: UInt64 = 2, address: UInt64 = 0x2000)
      -> UInt32
    {
      calls.memory.names = handles
      return [name, 0x1000, length, address, UInt64(handles.count)].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelWrite, words: $0).code
      }
    }
    let first = owner.install(2, rights: 6)
    XCTAssertEqual(send(readOnly, [first]), 4)
    XCTAssertEqual(calls.memory.calls, 0)
    XCTAssertEqual(send(writer, [first, denied]), 4)
    XCTAssertEqual(send(writer, [first, first]), 2)
    XCTAssertEqual(send(writer, [first], address: 0x2008), 1)
    XCTAssertTrue(calls.lifecycle.removed.isEmpty)
    calls.memory.fault = true
    XCTAssertEqual(send(writer, [first]), 1)
    calls.memory.fault = false
    let second = owner.install(2, rights: 6)
    XCTAssertEqual(send(writer, [second], length: .max), 6)
    let accepted = owner.install(2, rights: 6)
    XCTAssertEqual(send(writer, [accepted]), 0)
    XCTAssertEqual(owner.pair.peek(at: .b)?.handles, 1)
    let full = owner.install(2, rights: 6)
    XCTAssertEqual(send(writer, [full]), 24)
    owner.pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
    let closed = owner.install(2, rights: 6)
    XCTAssertEqual(send(writer, [closed]), 27)
    XCTAssertEqual(calls.lifecycle.removed, [first, second, accepted, full, closed])
  }

  func testLargeAlignedWriteUsesCopyOnWriteWithoutPayloadCapture() {
    let owner = PairOwner()
    let writer = owner.install(0, rights: 8)
    let transfers = CowTransfers()
    var input = Capture()
    input.data = []
    var calls = ChannelWriteCalls(
      space: owner, memory: input, lifecycle: Events(), transfers: transfers)
    let invalid = [writer, 0x3_0000, UInt64(16 * 1024), 0, 0].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.channelWrite, words: $0)
    }
    XCTAssertEqual(invalid.code, 1)
    XCTAssertTrue(calls.transfers.captures.isEmpty)
    let result = [writer, 0x2000, UInt64(16 * 1024), 0, 0].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.channelWrite, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.transfers.captures.count, 1)
    XCTAssertEqual(calls.transfers.captures.first?.0, 0x2000)
    XCTAssertEqual(calls.transfers.captures.first?.1, 16 * 1024)
    XCTAssertEqual(owner.pair.peek(at: .b)?.bytes, 16 * 1024)
    var transferOwner = calls.transfers
    owner.pair.close(.b, transfers: &transferOwner, retire: { _ in XCTFail() }, notify: { _ in })
    XCTAssertEqual(transferOwner.releases.count, 1)
  }

  func testSendingEndpointItselfTransfersLikeAnyTransferableHandle() {
    let owner = PairOwner()
    let writer = owner.install(0, rights: 8)
    let endpoint = owner.install(0, rights: 2)
    var calls = ChannelWriteCalls(space: owner, memory: Capture(), lifecycle: Events(), transfers: ChannelWriteNoPageTransfers())
    calls.memory.names = [endpoint]
    let sent = [writer, 0x1000, 2, 0x2000, 1].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.channelWrite, words: $0)
    }
    XCTAssertEqual(sent.status, 0)
    XCTAssertEqual(calls.lifecycle.removed, [endpoint])
    XCTAssertEqual(owner.pair.peek(at: .b)?.handles, 1)
    if case .invalidHandle = owner.table.reader.pinWithinEpoch(endpoint, kind: 0, need: 0) {
    } else {
      XCTFail("sent endpoint name remained valid")
    }

    let reader = owner.install(1, rights: 4)
    let memory = Output()
    var reads = ChannelReceiveCalls(space: owner, memory: memory)
    let got = [reader, 0x1000, 8, 0x2000, 1].withUnsafeBufferPointer {
      reads.invoke(number: TarwinCall.channelRead, words: $0)
    }
    XCTAssertEqual(got.status, 0)
    guard
      case .found(let received) = owner.table.reader.pinWithinEpoch(
        memory.names[0], kind: TarwinKind.channel, need: 2)
    else { return XCTFail() }
    XCTAssertEqual(received.header, .init(owner.heads))
    XCTAssertEqual(received.rights, 2)
    received.drop { _ in XCTFail() }
  }
}

final class ReceiveTests: XCTestCase {
  func testReadAuthorityAndPeekState() {
    let owner = PairOwner()
    let memory = Output()
    var calls = ChannelReceiveCalls(space: owner, memory: memory)
    func peek(_ name: UInt64) -> UInt32 {
      [name].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelPeek, words: $0).code
      }
    }
    XCTAssertEqual(peek(0), 2)
    XCTAssertEqual(peek(owner.install(3, rights: 4)), 3)
    XCTAssertEqual(peek(owner.install(1, rights: 2)), 4)
    XCTAssertEqual(peek(owner.install(2, rights: 4)), 2)
    let unprivileged = owner.install(1, rights: 2)
    let deniedRead = [unprivileged, 0x1000, 8, 0x2000, 1].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.channelRead, words: $0)
    }
    XCTAssertEqual(deniedRead.code, 4)
    XCTAssertEqual(memory.calls, 0)
    let name = owner.install(1, rights: 4)
    XCTAssertEqual(peek(name), 24)
    owner.pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    XCTAssertEqual(peek(name), 27)
    XCTAssertTrue(owner.table.close(name) { _ in XCTFail() })
    XCTAssertEqual(peek(name), 2)
    XCTAssertEqual(memory.calls, 0)
  }

  func testFaultAndSmallOutputsLeaveMessageAndGrantQueued() {
    let owner = PairOwner()
    let memory = Output()
    let channel = owner.install(1, rights: 4)
    let grant = owner.install(3, rights: 6)
    let sent = [UInt8(3), 7].withUnsafeBytes { data in
      [grant].withUnsafeBufferPointer { handles in
        owner.pair.send(
          from: .a, data, names: handles, table: &owner.table,
          invalidate: { XCTAssertEqual($0, grant) }, retire: { _ in XCTFail() },
          notify: { _ in })
      }
    }
    XCTAssertEqual(sent, .ok)
    owner.pair.close(.a, retire: { _ in XCTFail() }, notify: { _ in })
    var calls = ChannelReceiveCalls(space: owner, memory: memory)
    func read(_ b: UInt64, _ n: UInt64, _ h: UInt64, _ k: UInt64) -> CallResult {
      [channel, b, n, h, k].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelRead, words: $0)
      }
    }
    XCTAssertEqual(read(.max, 3, 0, 0).code, 1)
    XCTAssertEqual(read(0, 3, 0, 0).code, 1)
    XCTAssertEqual(read(0x1000, 3, 0x2001, 1).code, 1)
    XCTAssertEqual(read(0x1000, 8, 0x1000, 1).code, 1)
    XCTAssertEqual(memory.calls, 0)
    memory.permit = false
    XCTAssertEqual(read(0x1000, 8, 0x2000, 1).code, 1)
    memory.permit = true
    let small = read(0x1000, 1, 0, 0)
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 2)
    XCTAssertEqual(owner.table.count, 1)
    XCTAssertEqual(memory.names[0], 0)
    let peek = [channel].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.channelPeek, words: $0)
    }
    XCTAssertEqual(peek.status, 0)
    XCTAssertEqual(peek.first, 2)
    XCTAssertEqual(peek.second, 1)
    let got = read(0x1000, 8, 0x2000, 1)
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(got.first, peek.first)
    XCTAssertEqual(got.second, peek.second)
    XCTAssertEqual(Array(memory.bytes.prefix(2)), [3, 7])
    XCTAssertNotEqual(memory.names[0], grant)
    guard
      case .found(let pin) = owner.table.reader.pinWithinEpoch(
        memory.names[0], kind: TarwinKind.port, need: 6)
    else { return XCTFail() }
    XCTAssertEqual(pin.header, .init(owner.heads + 3))
    pin.drop { _ in XCTFail() }
    XCTAssertEqual(read(0, 0, 0, 0).code, 27)
  }
}
