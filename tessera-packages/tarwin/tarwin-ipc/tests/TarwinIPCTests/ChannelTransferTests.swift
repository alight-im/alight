import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

private struct SnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var captures: [(address: UInt64, byteCount: Int)] = []
  var released: [UInt64] = []
  var failCapture = false
  var captureFailure: ChannelCaptureResult = .internalFailure
  var failRead = false

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures.append((address, byteCount))
    if failCapture { return captureFailure }
    guard byteCount >= 0,
      let base = UnsafeRawPointer(bitPattern: UInt(address))
    else { return .invalidUser }
    let token = next
    next += 1
    snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard !failRead, byteCount >= 0, output.count >= byteCount,
      let snapshot = snapshots[token], snapshot.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    XCTAssertNotNil(snapshots.removeValue(forKey: token))
    released.append(token)
  }
}

private final class TransferFixture {
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 4)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 20 * 1024, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 4 * 64)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  var provider = SnapshotTransfers()
  var src: HandleTable
  var dst: HandleTable
  var queue: ChannelQueue

  init() {
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    src = HandleTable(storage: sendCells, salt: 9)!
    dst = HandleTable(storage: receiveCells, salt: 10)!
    queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants, transfers: transferSlots)!
    header.initialize(
      to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: TarwinKind.port, maximumRights: 7)!)
  }

  deinit {
    queue.closeReceiver(transfers: &provider) { _ in XCTFail("caller still live") }
    src.drain { _ in XCTFail() }
    dst.drain { _ in XCTFail() }
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
    sendCells.deinitialize()
    sendCells.deallocate()
    receiveCells.deinitialize()
    receiveCells.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    grants.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
  }

  func name(_ rights: UInt64 = 7) -> UInt64 {
    guard case .installed(let name) = src.install(header, rights: rights) else {
      XCTFail()
      return 0
    }
    return name
  }

  func writeTransfer(
    address: UInt64, byteCount: Int, names: [UInt64] = [],
    invalidate: (UInt64) -> Void = { _ in }, retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
  ) -> ChannelStatus {
    names.withUnsafeBufferPointer { names in
      queue.writeCopyOnWrite(
        address: address, byteCount: byteCount, names: names, transfers: &provider,
        from: &src, invalidate: invalidate, retire: retire)
    }
  }

  func writeCopy(_ bytes: [UInt8]) -> ChannelStatus {
    bytes.withUnsafeBytes { bytes in
      let names = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      return queue.write(bytes, names: names, from: &src, invalidate: { _ in }) { _ in XCTFail() }
    }
  }

  func readTransfer(_ byteCapacity: Int) -> (ChannelStatus, [UInt8], ChannelSize) {
    var output = [UInt8](repeating: 0xcc, count: byteCapacity)
    var size = ChannelSize()
    let status = output.withUnsafeMutableBytes { bytes in
      let names = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
      return queue.read(
        into: bytes, names: names, to: &dst, size: &size, transfers: &provider)
    }
    return (status, output, size)
  }

  func close() {
    queue.closeReceiver(transfers: &provider) { _ in XCTFail() }
  }
}

final class ChannelTransferTests: XCTestCase {
  private func alignedSource(_ byteCount: Int, fill: UInt8 = 0) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: fill)
    XCTAssertEqual(UInt(bitPattern: memory.baseAddress!) & 4095, 0)
    return memory
  }

  func testCopyOnWriteEligibilityUses16KiBAndTheArchitecturePage() {
    XCTAssertTrue(channelCopyOnWriteEligible(address: 4096, byteCount: 16 * 1024, pageSize: 4096))
    XCTAssertTrue(channelCopyOnWriteEligible(address: 16 * 1024, byteCount: 65_536, pageSize: 16 * 1024))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 4096, byteCount: 16 * 1024 - 1, pageSize: 4096))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 8192, byteCount: 16 * 1024, pageSize: 4096 + 1))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 4100, byteCount: 16 * 1024, pageSize: 4096))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 0, byteCount: 16 * 1024, pageSize: 4096))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 4096, byteCount: 65_537, pageSize: 4096))
    XCTAssertFalse(channelCopyOnWriteEligible(address: 4096, byteCount: 16 * 1024, pageSize: 24))
  }

  func testTransferReadUsesSnapshotAndDoesNotConsumeTheCopyBuffer() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount)
    for index in 0..<byteCount { source[index] = UInt8(truncatingIfNeeded: index * 17 + 3) }
    let original = Array(UnsafeRawBufferPointer(source))
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }

    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount), .ok)
    XCTAssertEqual(fixture.provider.captures.count, 1)
    XCTAssertEqual(fixture.provider.captures[0].address, address)
    XCTAssertEqual(fixture.provider.captures[0].byteCount, byteCount)
    XCTAssertEqual(fixture.queue.usedBytes, byteCount)
    source.initializeMemory(as: UInt8.self, repeating: 0xaa)

    let copied = [UInt8](repeating: 77, count: 4097)
    XCTAssertEqual(fixture.writeCopy(copied), .shouldWait)
    XCTAssertEqual(fixture.writeCopy(Array(copied.dropLast())), .ok)

    let first = fixture.readTransfer(byteCount)
    XCTAssertEqual(first.0, .ok)
    XCTAssertEqual(Array(first.1.prefix(first.2.bytes)), original)
    XCTAssertEqual(fixture.provider.released, [1])

    let second = fixture.readTransfer(copied.count - 1)
    XCTAssertEqual(second.0, .ok)
    XCTAssertEqual(Array(second.1.prefix(second.2.bytes)), Array(copied.dropLast()))
    XCTAssertEqual(fixture.queue.usedBytes, 0)
  }

  func testBufferTooSmallKeepsTheCaptureUntilAnAdequateRead() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount, fill: 91)
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }
    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount), .ok)

    let small = fixture.readTransfer(128)
    XCTAssertEqual(small.0, .bufferTooSmall(bytes: byteCount, handles: 0))
    XCTAssertTrue(small.1.allSatisfy { $0 == 0xcc })
    XCTAssertEqual(fixture.provider.snapshots.count, 1)
    XCTAssertTrue(fixture.provider.released.isEmpty)

    let read = fixture.readTransfer(byteCount)
    XCTAssertEqual(read.0, .ok)
    XCTAssertTrue(read.1.prefix(read.2.bytes).allSatisfy { $0 == 91 })
    XCTAssertEqual(fixture.provider.released, [1])
  }

  /// Looking at the head of the queue takes nothing: neither a captured
  /// message nor a copied one is consumed, released or reordered by it.
  func testPeekingTheHeadLeavesCapturedAndCopiedMessagesQueued() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount)
    for index in 0..<byteCount { source[index] = UInt8(truncatingIfNeeded: index * 5 + 1) }
    let original = Array(UnsafeRawBufferPointer(source))
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }
    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount), .ok)
    XCTAssertEqual(fixture.writeCopy([1, 2, 3, 4, 5]), .ok)

    let header = UnsafeMutableRawBufferPointer.allocate(byteCount: 24, alignment: 8)
    defer { header.deallocate() }
    XCTAssertEqual(fixture.queue.peekPrefix(into: header, transfers: &fixture.provider), 24)
    XCTAssertEqual(Array(header), Array(original.prefix(24)))
    XCTAssertTrue(fixture.provider.released.isEmpty)
    XCTAssertEqual(fixture.queue.usedBytes, byteCount + 5)

    let first = fixture.readTransfer(byteCount)
    XCTAssertEqual(first.0, .ok)
    XCTAssertEqual(Array(first.1.prefix(first.2.bytes)), original)

    // A message shorter than the window yields exactly its own bytes.
    XCTAssertEqual(fixture.queue.peekPrefix(into: header, transfers: &fixture.provider), 5)
    XCTAssertEqual(Array(header.prefix(5)), [1, 2, 3, 4, 5])
    let second = fixture.readTransfer(5)
    XCTAssertEqual(second.0, .ok)
    XCTAssertEqual(Array(second.1.prefix(second.2.bytes)), [1, 2, 3, 4, 5])
    XCTAssertNil(fixture.queue.peekPrefix(into: header, transfers: &fixture.provider))
  }

  func testReceiverCloseReleasesEveryUnreadCaptureExactlyOnce() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount, fill: 44)
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }
    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount), .ok)
    fixture.close()
    XCTAssertEqual(fixture.provider.released, [1])
    XCTAssertTrue(fixture.provider.snapshots.isEmpty)
    XCTAssertEqual(fixture.queue.usedBytes, 0)
  }

  func testCaptureFailureConsumesTransferableHandlesAndCaptureRollbackIsExact() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount, fill: 12)
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }

    let denied = fixture.name(7 & ~TarwinRights.transfer)
    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount, names: [denied]), .accessDenied)
    XCTAssertEqual(fixture.provider.released, [1])
    XCTAssertTrue(fixture.src.close(denied) { _ in XCTFail() })

    fixture.provider.failCapture = true
    let moved = fixture.name()
    var invalidated: [UInt64] = []
    var retired = 0
    XCTAssertEqual(
      fixture.writeTransfer(
        address: address, byteCount: byteCount, names: [moved],
        invalidate: { invalidated.append($0) }, retire: { _ in retired += 1 }),
      .transferFailed)
    XCTAssertEqual(invalidated, [moved])
    // The handle reference is consumed; the object itself still has its
    // creator reference, so final retirement does not happen in this fixture.
    XCTAssertEqual(retired, 0)
    XCTAssertFalse(fixture.src.close(moved) { _ in XCTFail() })
    XCTAssertEqual(fixture.provider.released, [1])
    XCTAssertEqual(fixture.queue.usedBytes, 0)
  }

  func testUserCaptureFaultIsDistinguishedFromInternalSnapshotFailure() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount, fill: 12)
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }
    fixture.provider.failCapture = true
    fixture.provider.captureFailure = .invalidUser
    XCTAssertEqual(
      fixture.writeTransfer(address: address, byteCount: byteCount),
      .invalidArgument)
    XCTAssertEqual(fixture.queue.count, 0)
  }

  func testSnapshotReadFailureLeavesMessageAndHandlesQueued() {
    let fixture = TransferFixture()
    let byteCount = 16 * 1024
    let source = alignedSource(byteCount, fill: 63)
    let address = UInt64(UInt(bitPattern: source.baseAddress!))
    defer { source.deallocate() }
    let handle = fixture.name()
    XCTAssertEqual(fixture.writeTransfer(address: address, byteCount: byteCount, names: [handle]), .ok)

    fixture.provider.failRead = true
    var failedOutput = [UInt8](repeating: 0xcc, count: byteCount)
    var failedNames = [UInt64](repeating: 0, count: 1)
    var failedSize = ChannelSize()
    let failedStatus = failedOutput.withUnsafeMutableBytes { bytes in
      failedNames.withUnsafeMutableBufferPointer { names in
        fixture.queue.read(
          into: bytes, names: names, to: &fixture.dst, size: &failedSize,
          transfers: &fixture.provider)
      }
    }
    XCTAssertEqual(failedStatus, .transferFailed)
    XCTAssertEqual(failedNames, [0])
    XCTAssertTrue(failedOutput.allSatisfy { $0 == 0xcc })
    XCTAssertTrue(fixture.provider.released.isEmpty)
    XCTAssertEqual(fixture.queue.nextSize?.bytes, byteCount)

    fixture.provider.failRead = false
    var output = [UInt8](repeating: 0, count: byteCount)
    var names = [UInt64](repeating: 0, count: 1)
    var size = ChannelSize()
    let status = output.withUnsafeMutableBytes { bytes in
      names.withUnsafeMutableBufferPointer { names in
        fixture.queue.read(
          into: bytes, names: names, to: &fixture.dst, size: &size,
          transfers: &fixture.provider)
      }
    }
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(size.handles, 1)
    XCTAssertEqual(fixture.provider.released, [1])
    XCTAssertTrue(fixture.dst.close(names[0]) { _ in XCTFail() })
  }
}
