import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCLarge
import TarwinObject
import TarwinObjectCalls
import TarwinMM
import TarwinSyscall
import XCTest

/// Serialization that runs immediately because this one-threaded host harness
/// has no memory-manager mutex. The ordering-sensitive owner is still the
/// production large-message provider shape.
private struct ImmediateLargeSerialization: LargeMessageSerialization {
  func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? { body() }
}

/// Host-backed unprivileged copy primitive used to exercise the production
/// capture boundary in the composition tests. The addresses it receives in
/// these tests are valid host allocations; it is test evidence, not kernel
/// fault recovery.
private struct HostUserCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? {
    guard let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
    return pointer.load(as: UInt8.self)
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return false }
    pointer.storeBytes(of: value, as: UInt8.self)
    return true
  }
}

/// End-to-end evidence for the production output direction: a queued
/// copy-on-write channel message is consumed into kernel aliases of the
/// receiver's own memory-manager frames, with the aliases and backing pins
/// reversed before the call returns.
final class PinnedChannelReceiveTests: XCTestCase {
  private func address(of pointer: UnsafeRawPointer?) -> UInt64 {
    UInt64(UInt(bitPattern: pointer))
  }

  func testCopyOnWriteReadConsumesIntoPinnedWritableUserFrames() {
    let payloadBytes = 16 * 1024
    let channel = LargeChannelHarness()
    channel.snapshotState.pageSize = UInt64(outputPinPageBytes)
    let transfers = SnapshotTransfers(state: channel.snapshotState)
    let writeEnd = channel.handle(0)
    let readEnd = channel.handle(1)
    let memoryHandle = channel.handle(2)

    let source = UnsafeMutableRawBufferPointer.allocate(
      byteCount: payloadBytes, alignment: outputPinPageBytes)
    defer { source.deallocate() }
    for index in source.indices { source[index] = UInt8(index % 251) }

    let geometry = ChannelOutputGeometry(
      slots: 1, frameBytes: outputPinPageBytes,
      byteCapacityPerSlot: payloadBytes, nameCapacityPerSlot: 8)!
    let outputHarness = OutputPinningHarness(
      objects: 4, frames: 32,
      windowPages: geometry.windowBytesPerSlot / outputPinPageBytes)
    let object = outputHarness.makeObject()
    let userBase: UInt64 = 0x1_6000_0000
    outputHarness.map(object, at: userBase, pages: 8)
    let frameNumbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.frameWords)
    let leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: geometry.slots)
    let outputSpace = ChannelOutputSpace(
      geometry: geometry, windows: outputHarness.window, frames: frameNumbers, leases: leases)!
    let pinRecords = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(
      capacity: geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
    let pinning = makePinning(harness: outputHarness, records: pinRecords)

    let captureNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
    captureNames.initialize(repeating: 0)
    let captureBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: ChannelCaptureGeometry.maximumPayloadBytes, alignment: 8)
    captureBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let userRange: Range<UInt64> = 0..<(UInt64(1) << 47)
    let captureInput = ChannelCaptureInput(
      primitive: HostUserCopy(), userRange: userRange,
      names: captureNames, bytes: captureBytes)

    let invocation: CallResult?? = outputSpace.withOutput(
      slot: 0, pinning: pinning, userRange: userRange
    ) { output in
      guard
        let joined = LargeChannelUserMemory(input: captureInput, output: output)
      else { return nil }
      var calls = LargeChannelCalls(
        write: ChannelWriteCalls(
          space: channel, memory: joined,
          lifecycle: LargeChannelHarness.Lifecycle(), transfers: transfers),
        receive: LargeChannelReceiveCalls(
          space: channel, memory: joined, transfers: transfers),
        serialization: ImmediateLargeSerialization())
      let writeResult = [memoryHandle].withUnsafeBufferPointer { handles in
        [
          writeEnd, address(of: source.baseAddress), UInt64(source.count),
          address(of: handles.baseAddress), UInt64(handles.count),
        ].withUnsafeBufferPointer { calls.invoke(number: TarwinCall.channelWrite, words: $0) }
      }
      XCTAssertEqual(writeResult.status, 0)
      XCTAssertEqual(channel.snapshotState.captures.count, 1)

      // The snapshot, not the sender's later bytes, is what the pinned
      // output must receive.
      source[100] = 0xaa

      let namesBase = userBase + UInt64(5 * outputPinPageBytes)
      return [
        readEnd, userBase, UInt64(payloadBytes), namesBase, 1,
      ].withUnsafeBufferPointer { calls.invoke(number: TarwinCall.channelRead, words: $0) }
    }

    guard let pinned = invocation, let readResult = pinned else {
      XCTFail("the production pinning output refused a writable channel receive")
      return
    }
    XCTAssertEqual(readResult.status, 0)
    XCTAssertEqual(readResult.first, UInt64(payloadBytes))
    XCTAssertEqual(readResult.second, 1)
    XCTAssertEqual(outputHarness.readByte(object, offset: 100), UInt8(100 % 251))
    XCTAssertEqual(
      outputHarness.readByte(object, offset: payloadBytes - 1), UInt8((payloadBytes - 1) % 251))
    var receivedName: UInt64 = 0
    let receivedNameOffset = 5 * outputPinPageBytes
    for byte in 0..<8 {
      guard let value = outputHarness.readByte(object, offset: receivedNameOffset + byte)
      else {
        XCTFail("the pinned output handle word was not written")
        return
      }
      receivedName |= UInt64(value) << UInt64(byte * 8)
    }
    XCTAssertEqual(channel.object(of: receivedName), 2)
    XCTAssertEqual(channel.snapshotState.released.count, 1)
    XCTAssertTrue(channel.snapshotState.snapshots.isEmpty)

    let pinnedFrames = (payloadBytes + outputPinPageBytes - 1) / outputPinPageBytes
    XCTAssertEqual(Array(outputHarness.events.suffix(4)), [
      .unmap(position: geometry.byteFramesPerSlot, count: 1),
      .settle,
      .unmap(position: 0, count: pinnedFrames),
      .settle,
    ])
    for page in 0..<pinnedFrames {
      XCTAssertEqual(outputHarness.pagePinned(object, page: page), false)
    }
  }

  func testPinnedReadDoesNotConsumeAMessageWhenOutputCannotBePinned() {
    let payloadBytes = 16 * 1024
    let channel = LargeChannelHarness()
    channel.snapshotState.pageSize = UInt64(outputPinPageBytes)
    let transfers = SnapshotTransfers(state: channel.snapshotState)
    var writer = ChannelWriteCalls(
      space: channel, memory: LargeChannelHarness.Memory(),
      lifecycle: LargeChannelHarness.Lifecycle(), transfers: transfers)
    let writeEnd = channel.handle(0)
    let readEnd = channel.handle(1)

    let source = UnsafeMutableRawBufferPointer.allocate(
      byteCount: payloadBytes, alignment: outputPinPageBytes)
    defer { source.deallocate() }
    for index in source.indices { source[index] = UInt8(index % 249) }
    let noHandles = [UInt64]()
    let writeResult = noHandles.withUnsafeBufferPointer { handles in
      [
        writeEnd, address(of: source.baseAddress), UInt64(source.count),
        address(of: handles.baseAddress), 0,
      ].withUnsafeBufferPointer { writer.invoke(number: TarwinCall.channelWrite, words: $0) }
    }
    XCTAssertEqual(writeResult.status, 0)

    let geometry = ChannelOutputGeometry(
      slots: 1, frameBytes: outputPinPageBytes,
      byteCapacityPerSlot: payloadBytes, nameCapacityPerSlot: 0)!
    let outputHarness = OutputPinningHarness(
      objects: 4, frames: 32,
      windowPages: geometry.windowBytesPerSlot / outputPinPageBytes)
    let object = outputHarness.makeObject()
    let userBase: UInt64 = 0x1_7000_0000
    outputHarness.map(object, at: userBase, pages: 1, protection: .read)
    let frameNumbers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.frameWords)
    let leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: geometry.slots)
    let outputSpace = ChannelOutputSpace(
      geometry: geometry, windows: outputHarness.window, frames: frameNumbers, leases: leases)!
    let pinRecords = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(
      capacity: geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
    let pinning = makePinning(harness: outputHarness, records: pinRecords)

    let invocation: CallResult?? = outputSpace.withOutput(
      slot: 0, pinning: pinning, userRange: 0..<(UInt64(1) << 47)
    ) { output in
      var reader = LargeChannelReceiveCalls(
        space: channel, memory: output, transfers: transfers)
      return [
        readEnd, userBase, UInt64(payloadBytes), 0, 0,
      ].withUnsafeBufferPointer { reader.invoke(number: TarwinCall.channelRead, words: $0) }
    }

    guard let pinned = invocation, let readResult = pinned else {
      XCTFail("the output lease itself was refused")
      return
    }
    XCTAssertEqual(readResult.status, syscallStatus(1, 1))

    var size = ChannelSize()
    XCTAssertEqual(channel.pair.peek(at: .b, size: &size), .ok)
    XCTAssertEqual(size.bytes, payloadBytes)
    XCTAssertEqual(size.handles, 0)
    XCTAssertEqual(channel.snapshotState.released.count, 0)
    XCTAssertEqual(channel.snapshotState.snapshots.count, 1)
  }
}
