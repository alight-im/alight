import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// A byte-granular user memory model: reads and writes inside the allocation
/// succeed, everything outside it faults, and the word and block hooks
/// exercise the fallback composition over the byte primitives exactly as a
/// correctness-first architecture port would.
private final class UserMemory: UserCopyPrimitive {
  let memory: UnsafeMutableRawBufferPointer
  var base: UInt64
  var reads = 0
  /// Addresses inside the allocation that fault anyway, standing for user
  /// range pages with no readable mapping behind them.
  var hole: Range<UInt64>?
  init(byteCount: Int, base: UInt64) {
    memory = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    self.base = base
  }
  deinit { memory.deallocate() }
  private func offset(of address: UInt64) -> Int? {
    if let hole, hole.contains(address) { return nil }
    guard address >= base, address - base < UInt64(memory.count) else { return nil }
    return Int(address - base)
  }
  func loadUserByte(from address: UInt64) -> UInt8? {
    guard let index = offset(of: address) else { return nil }
    reads += 1
    return memory[index]
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard let index = offset(of: address) else { return false }
    memory[index] = value
    return true
  }
  func address(of index: Int) -> UInt64 { base + UInt64(index) }
}

private final class CaptureFixture {
  let user = UserMemory(byteCount: 128 * 1024, base: 0x1_0000)
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 8)
  init() {
    names.initialize(repeating: 0)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
  }
  deinit {
    names.deinitialize()
    names.deallocate()
    bytes.deallocate()
  }
  var userRange: Range<UInt64> { user.base..<(user.base + UInt64(user.memory.count)) }
  func makeInput() -> ChannelCaptureInput<UserMemory> {
    ChannelCaptureInput(primitive: user, userRange: userRange, names: names, bytes: bytes)
  }
}

private final class WritePair {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 4096)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  var pair: ChannelPair, table: HandleTable
  init() {
    let ids = KoidSource()
    for i in 0..<2 {
      (heads + i).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    lengths.initialize(repeating: .init())
    transferSlots.initialize(repeating: 0)
    table = HandleTable(storage: cells, salt: 4)!
    let lengths = self.lengths, payload = self.payload
    let grants = self.grants, transferSlots = self.transferSlots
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
    for i in 0..<2 { XCTAssertEqual((heads + i).pointee.release(), .destroy) }
    cells.deinitialize()
    cells.deallocate()
    heads.deinitialize(count: 2)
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
  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    body(&pair, &table) { _ in }
  }
}

extension WritePair: ChannelNamespace {}

private struct WriteEvents: HandleRetirement {
  var removed: [UInt64] = []
  mutating func invalidate(_ name: UInt64) { removed.append(name) }
  func retire(_ header: UnsafePointer<ObjectHeader>) { XCTFail("fixture holds a reference") }
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {}
}

final class CaptureInputTests: XCTestCase {
  func testCaptureCopiesNamesAndPayloadExactly() {
    let fixture = CaptureFixture()
    fixture.user.memory[16] = 0x11
    fixture.user.memory[17] = 0x22
    fixture.user.memory[18] = 0x33
    let handleWords: [UInt64] = [0xaaaa, 0xbbbb]
    for (index, word) in handleWords.enumerated() {
      for byte in 0..<8 {
        fixture.user.memory[4096 + index * 8 + byte] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))
      }
    }
    let input = fixture.makeInput()
    let names = fixture.user.address(of: 4096)..<(fixture.user.address(of: 4096) + 16)
    let payload = fixture.user.address(of: 16)..<(fixture.user.address(of: 16) + 3)
    var seen: ([UInt64], [UInt8]?) = ([], nil)
    var invoked = 0
    let result = input.withCaptured(names: names, bytes: payload) { handles, data in
      invoked += 1
      seen = (Array(handles), data.map { Array($0) })
      return CallResult(first: 42)
    }
    XCTAssertEqual(result?.first, 42)
    XCTAssertEqual(invoked, 1)
    XCTAssertEqual(seen.0, handleWords)
    XCTAssertEqual(seen.1, [0x11, 0x22, 0x33])
  }

  func testNameFaultReturnsNilBeforeTheBody() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    var invoked = 0
    let outside = fixture.user.address(of: fixture.user.memory.count)..<(fixture.user.address(of: fixture.user.memory.count) + 8)
    let result = input.withCaptured(names: outside, bytes: nil) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNil(result)
    XCTAssertEqual(invoked, 0)
    // Misalignment is a capture refusal before any user access.
    let misaligned = input.withCaptured(
      names: (fixture.user.address(of: 7))..<(fixture.user.address(of: 7) + 8), bytes: nil
    ) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNil(misaligned)
    XCTAssertEqual(invoked, 0)
    XCTAssertEqual(fixture.user.reads, 0)
  }

  func testPayloadFaultInvokesTheBodyWithNilData() {
    let fixture = CaptureFixture()
    for byte in 0..<8 {
      fixture.user.memory[4096 + byte] = UInt8(0xa0 + byte)
    }
    let input = fixture.makeInput()
    let names = fixture.user.address(of: 4096)..<(fixture.user.address(of: 4096) + 8)
    // The payload range passes validation but crosses a page with no
    // readable mapping: the copy faults two bytes in.
    let holeBase = fixture.user.address(of: 8194)
    fixture.user.hole = holeBase..<(holeBase + 2)
    let payload = fixture.user.address(of: 8192)..<(fixture.user.address(of: 8192) + 8)
    var sawNames: [UInt64] = []
    var sawData = true
    var invoked = 0
    let result = input.withCaptured(names: names, bytes: payload) { handles, data in
      invoked += 1
      sawNames = Array(handles)
      sawData = data != nil
      return CallResult()
    }
    XCTAssertNotNil(result)
    XCTAssertEqual(invoked, 1)
    XCTAssertEqual(sawNames, [0xa7a6a5a4a3a2a1a0])
    XCTAssertFalse(sawData)
  }

  func testAbsentPayloadSpanInvokesTheBodyWithNilData() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    var invoked = 0
    let result = input.withCaptured(names: 0..<0, bytes: nil) { handles, data in
      invoked += 1
      XCTAssertTrue(handles.isEmpty)
      XCTAssertNil(data)
      return CallResult(first: 1)
    }
    XCTAssertEqual(result?.first, 1)
    XCTAssertEqual(invoked, 1)
  }

  func testEmptySpansNeedNoUserAccess() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    var invoked = 0
    let result = input.withCaptured(names: 0..<0, bytes: 0..<0) { handles, data in
      invoked += 1
      XCTAssertTrue(handles.isEmpty)
      XCTAssertEqual(data?.count, 0)
      return CallResult()
    }
    XCTAssertNotNil(result)
    XCTAssertEqual(invoked, 1)
    XCTAssertEqual(fixture.user.reads, 0)
  }

  func testSpansBeyondScratchCapacityRefuseBeforeAnyAccess() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    var invoked = 0
    // 65 names of 64 slots of scratch.
    let tooManyNames = fixture.user.address(of: 4096)..<(fixture.user.address(of: 4096) + 65 * 8)
    let namesResult = input.withCaptured(names: tooManyNames, bytes: nil) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNil(namesResult)
    // 16 KiB + 1 payload bytes of 16 KiB of scratch.
    let bigPayload = fixture.user.address(of: 0)..<(fixture.user.address(of: 0) + UInt64(16 * 1024 + 1))
    let payloadResult = input.withCaptured(names: 0..<0, bytes: bigPayload) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNil(payloadResult)
    XCTAssertEqual(invoked, 0)
    XCTAssertEqual(fixture.user.reads, 0)
  }

  func testCaptureNeverReadsOutsideTheUserRange() {
    let fixture = CaptureFixture()
    // The span is inside the model memory but outside a narrowed user range.
    let narrow = ChannelCaptureInput(
      primitive: fixture.user, userRange: fixture.user.base..<(fixture.user.base + 4096),
      names: fixture.names, bytes: fixture.bytes)
    var invoked = 0
    let names = fixture.user.address(of: 8192)..<(fixture.user.address(of: 8192) + 8)
    let result = narrow.withCaptured(names: names, bytes: nil) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNil(result)
    XCTAssertEqual(invoked, 0)
  }

  func testSpanEndingExactlyAtTheUserRangeEndCaptures() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    // The last byte of the span is the last byte of the user range.
    let end = fixture.user.base + UInt64(fixture.user.memory.count)
    fixture.user.memory[fixture.user.memory.count - 1] = 0x5a
    let payload = (end - 1)..<end
    var captured: [UInt8]? = nil
    let result = input.withCaptured(names: 0..<0, bytes: payload) { _, data in
      captured = data.map { Array($0) }
      return CallResult()
    }
    XCTAssertNotNil(result)
    XCTAssertEqual(captured, [fixture.user.memory[fixture.user.memory.count - 1]])
    // One byte past the end fails the copy's range validation before any
    // access, so the body runs with nil data as for any payload fault.
    let pastEnd = (end - 1)..<(end + 1)
    var invoked = 0
    let refused = input.withCaptured(names: 0..<0, bytes: pastEnd) { _, _ in
      invoked += 1
      return CallResult()
    }
    XCTAssertNotNil(refused, "a payload fault still invokes the body with nil data")
    XCTAssertEqual(invoked, 1)
  }

  func testCapturedSlicesAreExactPrefixesOfTheScratch() {
    let fixture = CaptureFixture()
    let input = fixture.makeInput()
    for byte in 0..<8 {
      fixture.user.memory[4096 + byte] = UInt8(0x30 + byte)
    }
    let names = fixture.user.address(of: 4096)..<(fixture.user.address(of: 4096) + 8)
    let payload = fixture.user.address(of: 4096)..<(fixture.user.address(of: 4096) + 1)
    let result = input.withCaptured(names: names, bytes: payload) { handles, data in
      // One captured word of a 64-word scratch, one byte of 16 KiB.
      XCTAssertEqual(handles.count, 1)
      XCTAssertEqual(data?.count, 1)
      return CallResult(first: UInt64(handles.count))
    }
    XCTAssertEqual(result?.first, 1)
  }

  func testTailCopyRunsThroughTheCaptureBoundary() {
    let fixture = CaptureFixture()
    let tail: [UInt64] = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    for (index, word) in tail.enumerated() {
      for byte in 0..<8 {
        fixture.user.memory[2048 + index * 8 + byte] = UInt8(
          truncatingIfNeeded: word >> UInt64(byte * 8))
      }
    }
    var input = fixture.makeInput()
    let destination = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 9)
    destination.initialize(repeating: 0)
    defer {
      destination.deinitialize()
      destination.deallocate()
    }
    let copied = input.copyUserWordsThroughImmutableInput(
      from: fixture.user.address(of: 2048), into: destination)
    XCTAssertTrue(copied)
    XCTAssertEqual(Array(destination), tail)
    let faulting = input.copyUserWordsThroughImmutableInput(
      from: fixture.user.address(of: fixture.user.memory.count), into: destination)
    XCTAssertFalse(faulting)
  }

  func testChannelWriteCapturesUserPayloadAndNamesEndToEnd() {
    let fixture = CaptureFixture()
    let owner = WritePair()
    let writer = owner.install(0, rights: 8)
    // The payload bytes and the transferred handle list live only in the
    // model user memory; the kernel never aliases them.
    let payloadBytes: [UInt8] = [9, 8, 7, 6, 5]
    for (index, byte) in payloadBytes.enumerated() {
      fixture.user.memory[512 + index] = byte
    }
    let payloadAddress = fixture.user.address(of: 512)
    let input = fixture.makeInput()
    var calls = ChannelWriteCalls(
      space: owner, memory: input, lifecycle: WriteEvents(),
      transfers: ChannelWriteNoPageTransfers())
    let written = [writer, payloadAddress, UInt64(payloadBytes.count), 0, 0]
      .withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelWrite, words: $0)
      }
    XCTAssertEqual(written.status, 0)
    var size = ChannelSize()
    let received = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
    defer { received.deallocate() }
    let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    names.initialize(repeating: 0)
    defer {
      names.deinitialize()
      names.deallocate()
    }
    XCTAssertEqual(
      owner.pair.receive(
        at: .b, into: received, names: .init(start: names.baseAddress, count: 0),
        table: &owner.table, size: &size, notify: { _ in }),
      .ok)
    XCTAssertEqual(size.bytes, payloadBytes.count)
    XCTAssertEqual(Array(received.prefix(payloadBytes.count)), payloadBytes)
    // A payload whose span passes validation but reaches an unmapped page
    // inside the user range consumes no message and reports InvalidArgument.
    let holeBase = fixture.user.address(of: 8192)
    fixture.user.hole = holeBase..<(holeBase + 4096)
    let fault = [writer, holeBase, UInt64(8), 0, 0]
      .withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelWrite, words: $0)
      }
    XCTAssertEqual(fault.code, 1)
    XCTAssertNil(owner.pair.peek(at: .b))
  }
}
