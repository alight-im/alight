import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinSyscall
import XCTest

/// A frame-granular user memory model for output-pinning tests. Physical
/// frames are separate host allocations; the page table maps user frame
/// numbers to physical frames with writable and copy-on-write-shared state.
/// Because host memory cannot alias the way a kernel virtual window does,
/// the model publishes a pin by copying each frame into the window and
/// tears it down by copying the window back: correct uses write only
/// through the window aliases, so copy-back is exactly their write-through.
final class PinnableMemory: ChannelOutputPinning {
  static let frameBytes = 4096
  struct Entry {
    var physical: Int
    var writable: Bool
    var shared: Bool
  }
  /// Physical frame contents by physical frame number.
  var frames: [UnsafeMutableRawBufferPointer] = []
  /// User frame number (relative to `base`) to translation; absent is
  /// unmapped.
  var table: [Int: Entry] = [:]
  /// Physical frames available for copy-on-write resolution copies.
  var freeFrames: [Int] = []
  /// Live pin count of each physical frame.
  var pins: [Int: Int] = [:]
  /// Total simultaneous pins the model admits before refusing.
  var pinCapacity = 64
  /// Ordered pin/unpin events of physical frame numbers.
  var events: [String] = []
  let base: UInt64 = 0x1_0000

  init(frameCount: Int, freeCount: Int) {
    for _ in 0..<(frameCount + freeCount) {
      let frame = UnsafeMutableRawBufferPointer.allocate(
        byteCount: Self.frameBytes, alignment: Self.frameBytes)
      frame.initializeMemory(as: UInt8.self, repeating: 0)
      frames.append(frame)
    }
    freeFrames = Array(frameCount..<(frameCount + freeCount))
  }

  deinit {
    for frame in frames { frame.deallocate() }
  }

  var frameBytes: UInt64 { UInt64(Self.frameBytes) }

  var userRange: Range<UInt64> { base..<(base + UInt64(256 * Self.frameBytes)) }

  /// Map the user frame at byte offset `userFrame * 4096` within the range.
  func map(userFrame: Int, physical: Int, writable: Bool = true, shared: Bool = false) {
    table[userFrame] = Entry(physical: physical, writable: writable, shared: shared)
  }

  func writeUserByte(_ value: UInt8, userFrame: Int, offset: Int) {
    guard let entry = table[userFrame] else { return }
    frames[entry.physical][offset] = value
  }

  func readUserByte(userFrame: Int, offset: Int) -> UInt8? {
    guard let entry = table[userFrame] else { return nil }
    return frames[entry.physical][offset]
  }

  func address(userFrame: Int, offset: Int = 0) -> UInt64 {
    base + UInt64(userFrame * Self.frameBytes + offset)
  }

  private var livePins: Int { pins.values.reduce(0, +) }

  func pinWritable(
    span: Range<UInt64>,
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    let first = Int((span.lowerBound - base) / UInt64(Self.frameBytes))
    let last = Int((span.upperBound - 1 - base) / UInt64(Self.frameBytes))
    let userFrames = Array(first...last)
    // Validate the whole span before mutating anything, exactly as a
    // fail-closed primitive must: no partial pin is ever observable.
    for userFrame in userFrames {
      guard let entry = table[userFrame], entry.writable else { return nil }
    }
    let copiesNeeded = userFrames.filter { table[$0]?.shared == true }.count
    guard copiesNeeded <= freeFrames.count,
      livePins + userFrames.count <= pinCapacity
    else { return nil }
    var index = 0
    for userFrame in userFrames {
      guard var entry = table[userFrame] else { return nil }
      if entry.shared {
        let replacement = freeFrames.removeFirst()
        frames[replacement].copyMemory(from: UnsafeRawBufferPointer(frames[entry.physical]))
        entry.physical = replacement
        entry.shared = false
        table[userFrame] = entry
      }
      pins[entry.physical, default: 0] += 1
      frameNumbers[index] = UInt64(entry.physical)
      let windowFrame = UnsafeMutableRawBufferPointer(
        rebasing: window[(index * Self.frameBytes)..<((index + 1) * Self.frameBytes)])
      windowFrame.copyMemory(from: UnsafeRawBufferPointer(frames[entry.physical]))
      events.append("pin \(entry.physical)")
      index += 1
    }
    return userFrames.count
  }

  func unpinWritable(
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeBufferPointer<UInt64>
  ) {
    for index in 0..<frameNumbers.count {
      let physical = Int(frameNumbers[index])
      let windowFrame = UnsafeMutableRawBufferPointer(
        rebasing: window[(index * Self.frameBytes)..<((index + 1) * Self.frameBytes)])
      frames[physical].copyMemory(from: UnsafeRawBufferPointer(windowFrame))
      pins[physical, default: 1] -= 1
      if pins[physical] == 0 { pins.removeValue(forKey: physical) }
      events.append("unpin \(physical)")
    }
  }
}

/// Exact backing storage for one output-space geometry. The allocations
/// stand for pinned kernel storage; the window allocation is frame-aligned
/// exactly as the composition's kernel virtual windows are.
final class OutputSpaceStorage {
  let geometry: ChannelOutputGeometry
  let windows: UnsafeMutableRawBufferPointer
  let frames: UnsafeMutableBufferPointer<UInt64>
  let leases: UnsafeMutableBufferPointer<UInt8>

  init?(slots: Int, frameBytes: Int, byteCapacity: Int, nameCapacity: Int) {
    guard let geometry = ChannelOutputGeometry(
      slots: slots, frameBytes: frameBytes,
      byteCapacityPerSlot: byteCapacity, nameCapacityPerSlot: nameCapacity)
    else { return nil }
    self.geometry = geometry
    windows = UnsafeMutableRawBufferPointer.allocate(
      byteCount: geometry.windowBytes, alignment: frameBytes)
    frames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.frameWords)
    leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: slots)
    windows.initializeMemory(as: UInt8.self, repeating: 0)
    frames.initialize(repeating: 0)
    leases.initialize(repeating: 0xff)
  }

  deinit {
    windows.deallocate()
    frames.deinitialize()
    frames.deallocate()
    leases.deinitialize()
    leases.deallocate()
  }
}

final class CaptureOutputTests: XCTestCase {
  func testGeometryComputesExactWorstCaseShapesAndRefusesInvalid() {
    XCTAssertNil(ChannelOutputGeometry(slots: 0, frameBytes: 4096, byteCapacityPerSlot: 1, nameCapacityPerSlot: 1))
    XCTAssertNil(ChannelOutputGeometry(slots: 1, frameBytes: 0, byteCapacityPerSlot: 1, nameCapacityPerSlot: 1))
    XCTAssertNil(ChannelOutputGeometry(slots: 1, frameBytes: 4095, byteCapacityPerSlot: 1, nameCapacityPerSlot: 1))
    XCTAssertNil(ChannelOutputGeometry(slots: 1, frameBytes: 4096, byteCapacityPerSlot: -1, nameCapacityPerSlot: 1))
    XCTAssertNil(
      ChannelOutputGeometry(
        slots: Int.max / 2 + 1, frameBytes: 4096, byteCapacityPerSlot: 4096, nameCapacityPerSlot: 8))

    let small = ChannelOutputGeometry(
      slots: 2, frameBytes: 4096, byteCapacityPerSlot: 4096, nameCapacityPerSlot: 8)
    // One frame of payload capacity straddles into two; even eight name
    // bytes can straddle one frame boundary at the worst offset.
    XCTAssertEqual(small?.byteFramesPerSlot, 2)
    XCTAssertEqual(small?.nameFramesPerSlot, 2)
    XCTAssertEqual(small?.windowBytesPerSlot, 4 * 4096)
    XCTAssertEqual(small?.windowBytes, 8 * 4096)
    XCTAssertEqual(small?.frameWords, 8)

    let canonical = ChannelOutputGeometry.canonical(slots: 3, frameBytes: 4096)
    XCTAssertEqual(canonical?.byteFramesPerSlot, 17)
    XCTAssertEqual(canonical?.nameFramesPerSlot, 2)
    XCTAssertEqual(canonical?.windowBytesPerSlot, 19 * 4096)
    XCTAssertEqual(canonical?.windowBytes, 57 * 4096)
    XCTAssertEqual(canonical?.frameWords, 57)

    // A one-byte capacity touches exactly one frame, and zero capacity
    // admits only empty spans.
    let tiny = ChannelOutputGeometry(
      slots: 1, frameBytes: 4096, byteCapacityPerSlot: 1, nameCapacityPerSlot: 0)
    XCTAssertEqual(tiny?.byteFramesPerSlot, 1)
    XCTAssertEqual(tiny?.nameFramesPerSlot, 0)
    // 16 KiB frames hold the whole payload worst case in fewer frames.
    let wide = ChannelOutputGeometry.canonical(slots: 1, frameBytes: 16 * 1024)
    XCTAssertEqual(wide?.byteFramesPerSlot, 5)
  }

  func testInitializationRefusesShortOrMisalignedBacking() {
    let storage = OutputSpaceStorage(
      slots: 2, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let shortWindows = UnsafeMutableRawBufferPointer(rebasing: storage.windows.prefix(16))
    XCTAssertTrue(
      ChannelOutputSpace(
        geometry: storage.geometry, windows: shortWindows,
        frames: storage.frames, leases: storage.leases) == nil)
    let shortFrames = UnsafeMutableBufferPointer(rebasing: storage.frames.prefix(1))
    XCTAssertTrue(
      ChannelOutputSpace(
        geometry: storage.geometry, windows: storage.windows,
        frames: shortFrames, leases: storage.leases) == nil)
    let shortLeases = UnsafeMutableBufferPointer(rebasing: storage.leases.prefix(1))
    XCTAssertTrue(
      ChannelOutputSpace(
        geometry: storage.geometry, windows: storage.windows,
        frames: storage.frames, leases: shortLeases) == nil)
    let misaligned = UnsafeMutableRawBufferPointer(
      start: storage.windows.baseAddress?.advanced(by: 8), count: storage.windows.count - 8)
    XCTAssertTrue(
      ChannelOutputSpace(
        geometry: storage.geometry, windows: misaligned,
        frames: storage.frames, leases: storage.leases) == nil)
    let valid = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!
    XCTAssertEqual(valid.geometry.slots, 2)
  }

  func testPinningWritesThroughExactStraddledAliasesAndReversesInOrder() {
    let storage = OutputSpaceStorage(
      slots: 2, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let memory = PinnableMemory(frameCount: 32, freeCount: 4)
    memory.map(userFrame: 0, physical: 0)
    memory.map(userFrame: 1, physical: 1)
    memory.map(userFrame: 2, physical: 2)

    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!

    var pinsInside = 0
    let leased = space.withOutput(
      slot: 1, pinning: memory, userRange: memory.userRange
    ) { output in
      // A straddling payload of 300 bytes beginning 3,900 bytes into user
      // frame zero touches frames 0 and 1; the names sit inside frame 2.
      let bytes = memory.address(userFrame: 0, offset: 3900)..<memory.address(userFrame: 1, offset: 104)
      let names = memory.address(userFrame: 2, offset: 16)..<memory.address(userFrame: 2, offset: 24)
      let result = output.withWritable(bytes: bytes, names: names) { b, h in
        pinsInside = memory.pins.values.reduce(0, +)
        XCTAssertEqual(b.count, 300)
        XCTAssertEqual(h.count, 1)
        b[0] = 0x11
        b[299] = 0x22
        h[0] = 0xed
        return CallResult()
      }
      XCTAssertNotNil(result)
      return true
    }
    XCTAssertEqual(leased, true)
    XCTAssertEqual(pinsInside, 3)
    // The writes reached the physical frames at exactly the user's
    // straddled offsets: the payload's first byte is byte 3,900 of user
    // frame zero, its last byte 103 of user frame one, and the handle
    // name's low byte sits at offset 16 of frame two.
    XCTAssertEqual(memory.readUserByte(userFrame: 0, offset: 3900), 0x11)
    XCTAssertEqual(memory.readUserByte(userFrame: 1, offset: 103), 0x22)
    XCTAssertEqual(memory.readUserByte(userFrame: 2, offset: 16), 0xed)
    // Every pin was released after the body: the name span's pin, taken
    // last, is reversed before the payload span's, whose frames the
    // primitive releases in its own window order.
    XCTAssertTrue(memory.pins.isEmpty)
    XCTAssertEqual(
      memory.events,
      ["pin 0", "pin 1", "pin 2", "unpin 2", "unpin 0", "unpin 1"])
  }

  func testCopyOnWriteIsResolvedBeforeTheBodyAndTheSharedFrameIsUntouched() {
    let storage = OutputSpaceStorage(
      slots: 1, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 0)!
    let memory = PinnableMemory(frameCount: 8, freeCount: 2)
    // User frame zero shares physical frame zero copy-on-write.
    memory.map(userFrame: 0, physical: 0, writable: true, shared: true)
    memory.writeUserByte(0x5a, userFrame: 0, offset: 7)
    let sharedBefore = memory.frames[0][7]

    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!
    let leased = space.withOutput(
      slot: 0, pinning: memory, userRange: memory.userRange
    ) { output in
      let bytes = memory.address(userFrame: 0, offset: 4)..<memory.address(userFrame: 0, offset: 12)
      let result = output.withWritable(bytes: bytes, names: 0..<0) { b, _ in
        // Inside the body the write reaches the resolved private copy.
        XCTAssertNotEqual(memory.table[0]?.physical, 0)
        b[3] = 0x33
        return CallResult()
      }
      XCTAssertNotNil(result)
      return true
    }
    XCTAssertEqual(leased, true)
    // The shared original keeps its contents; the private copy carries the
    // write beside the copied original bytes.
    XCTAssertEqual(memory.frames[0][7], sharedBefore)
    let privateFrame = memory.table[0]?.physical
    XCTAssertNotNil(privateFrame)
    XCTAssertNotEqual(privateFrame, 0)
    if let privateFrame {
      XCTAssertEqual(memory.frames[privateFrame][7], 0x33)
      XCTAssertEqual(memory.frames[privateFrame][5], 0)
    }
    XCTAssertTrue(memory.pins.isEmpty)
  }

  func testUnmappedNonWritableAndAliasedSpansAreRefusedBeforeTheBodyRuns() {
    let storage = OutputSpaceStorage(
      slots: 1, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let memory = PinnableMemory(frameCount: 8, freeCount: 2)
    memory.map(userFrame: 0, physical: 0)
    memory.map(userFrame: 1, physical: 1, writable: false)
    memory.map(userFrame: 2, physical: 2)

    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!
    func attempt(
      bytes: Range<UInt64>, names: Range<UInt64>
    ) -> Bool {
      space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { output in
        var ran = false
        let result = output.withWritable(bytes: bytes, names: names) { _, _ in
          ran = true
          return CallResult()
        }
        XCTAssertNil(result)
        XCTAssertFalse(ran)
        return true
      } ?? false
    }

    let unmapped = memory.address(userFrame: 5)..<memory.address(userFrame: 5, offset: 8)
    let readonly = memory.address(userFrame: 1)..<memory.address(userFrame: 1, offset: 8)
    let good = memory.address(userFrame: 0)..<memory.address(userFrame: 0, offset: 8)
    let names = memory.address(userFrame: 2, offset: 8)..<memory.address(userFrame: 2, offset: 16)
    // Unmapped and read-only payloads refuse; so does either span outside
    // the user range entirely.
    XCTAssertTrue(attempt(bytes: unmapped, names: names))
    XCTAssertTrue(attempt(bytes: readonly, names: names))
    XCTAssertTrue(attempt(bytes: 4..<12, names: names))
    XCTAssertTrue(attempt(bytes: good, names: memory.userRange.upperBound..<(memory.userRange.upperBound + 8)))
    // Names at a non-multiple-of-eight byte count or unaligned address are
    // malformed before any pinning.
    XCTAssertTrue(attempt(bytes: good, names: memory.address(userFrame: 2)..<memory.address(userFrame: 2, offset: 4)))
    XCTAssertTrue(attempt(bytes: good, names: memory.address(userFrame: 2, offset: 4)..<memory.address(userFrame: 2, offset: 12)))
    // Virtual overlap of the two output spans is rejected before pinning.
    XCTAssertTrue(attempt(bytes: good, names: memory.address(userFrame: 0, offset: 4)..<memory.address(userFrame: 0, offset: 12)))
    // Nothing was ever pinned for a refused span.
    XCTAssertTrue(memory.pins.isEmpty)
    XCTAssertTrue(memory.events.isEmpty)

    // A physical alias across VA-disjoint spans: user frames 3 and 4 share
    // physical frame 3.
    memory.map(userFrame: 3, physical: 3)
    memory.map(userFrame: 4, physical: 3)
    let aliasBytes = memory.address(userFrame: 3)..<memory.address(userFrame: 3, offset: 8)
    let aliasNames = memory.address(userFrame: 4, offset: 8)..<memory.address(userFrame: 4, offset: 16)
    XCTAssertTrue(attempt(bytes: aliasBytes, names: aliasNames))
    // The refusal still reversed both pins exactly.
    XCTAssertTrue(memory.pins.isEmpty)
    XCTAssertEqual(
      memory.events,
      ["pin 3", "pin 3", "unpin 3", "unpin 3"])
  }

  func testEmptySpansNeedNoMappingAndLeaseExcludesItsOwnSlot() {
    let storage = OutputSpaceStorage(
      slots: 2, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let memory = PinnableMemory(frameCount: 8, freeCount: 2)
    memory.map(userFrame: 0, physical: 0)

    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!
    // Both spans empty: the body runs with empty buffers and no pin at all,
    // even though the empty addresses are garbage.
    let ran = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { output in
      let result = output.withWritable(bytes: 0..<0, names: 0..<0) { b, h in
        XCTAssertEqual(b.count, 0)
        XCTAssertEqual(h.count, 0)
        return CallResult(first: 9)
      }
      return result?.first == 9
    }
    XCTAssertEqual(ran, true)
    XCTAssertTrue(memory.events.isEmpty)

    // A nested lease of the same slot refuses immediately; a distinct slot
    // proceeds independently beside it.
    let nested = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { _ in
      let same = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { _ in 1 }
      let other = space.withOutput(slot: 1, pinning: memory, userRange: memory.userRange) { _ in 2 }
      XCTAssertNil(same)
      XCTAssertEqual(other, 2)
      return 3
    }
    XCTAssertEqual(nested, 3)
    // An out-of-range slot is no lease at all.
    XCTAssertNil(space.withOutput(slot: 2, pinning: memory, userRange: memory.userRange) { _ in 0 })
  }

  func testPinningCapacityRefusalReversesTheFirstSpanExactly() {
    let storage = OutputSpaceStorage(
      slots: 1, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let memory = PinnableMemory(frameCount: 8, freeCount: 2)
    memory.map(userFrame: 0, physical: 0)
    memory.map(userFrame: 1, physical: 1)
    // Only one simultaneous pin: the payload pins, the name pin then fails
    // capacity and the payload pin must be reversed.
    memory.pinCapacity = 1

    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!
    let ran = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { output in
      let bytes = memory.address(userFrame: 0)..<memory.address(userFrame: 0, offset: 8)
      let names = memory.address(userFrame: 1, offset: 8)..<memory.address(userFrame: 1, offset: 16)
      var invoked = false
      let result = output.withWritable(bytes: bytes, names: names) { _, _ in
        invoked = true
        return CallResult()
      }
      XCTAssertNil(result)
      XCTAssertFalse(invoked)
      return true
    }
    XCTAssertEqual(ran, true)
    XCTAssertTrue(memory.pins.isEmpty)
    XCTAssertEqual(memory.events, ["pin 0", "unpin 0"])
  }
}

final class CaptureOutputEndToEndTests: XCTestCase {
  /// A complete channel read through the production receive provider: the
  /// message's payload and transferred handle reach user memory only
  /// through pinned frames, and a span that cannot be pinned leaves the
  /// message queued.
  func testChannelReadThroughPinnedOutputEndToEnd() {
    let owner = WritePair()
    let reader = owner.install(1, rights: 4)
    let sent = [UInt8(3), 7, 9].withUnsafeBytes { data in
      [UInt64]().withUnsafeBufferPointer { handles in
        owner.pair.send(
          from: .a, data, names: handles, table: &owner.table,
          invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() },
          notify: { _ in })
      }
    }
    XCTAssertEqual(sent, .ok)

    let storage = OutputSpaceStorage(
      slots: 1, frameBytes: 4096, byteCapacity: 4096, nameCapacity: 8)!
    let memory = PinnableMemory(frameCount: 8, freeCount: 2)
    memory.map(userFrame: 0, physical: 0)
    memory.map(userFrame: 1, physical: 1)
    let space = ChannelOutputSpace(
      geometry: storage.geometry, windows: storage.windows,
      frames: storage.frames, leases: storage.leases)!

    let read = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { output in
      var calls = ChannelReceiveCalls(space: owner, memory: output)
      let bytes = memory.address(userFrame: 0, offset: 100)
      let names = memory.address(userFrame: 1, offset: 8)
      return [reader, bytes, 8, names, 0].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelRead, words: $0)
      }
    }
    XCTAssertEqual(read?.status, 0)
    XCTAssertEqual(read?.first, 3)
    // The payload reached the physical frame at the user's exact offset.
    XCTAssertEqual(memory.readUserByte(userFrame: 0, offset: 100), 3)
    XCTAssertEqual(memory.readUserByte(userFrame: 0, offset: 101), 7)
    XCTAssertEqual(memory.readUserByte(userFrame: 0, offset: 102), 9)
    // The message was consumed and every pin released.
    XCTAssertNil(owner.pair.peek(at: .b))
    XCTAssertTrue(memory.pins.isEmpty)

    // A read whose payload span is not writable is refused before the
    // channel lock: nothing is pinned and a queued message stays queued.
    let sentAgain = [UInt8(5)].withUnsafeBytes { data in
      [UInt64]().withUnsafeBufferPointer { handles in
        owner.pair.send(
          from: .a, data, names: handles, table: &owner.table,
          invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() },
          notify: { _ in })
      }
    }
    XCTAssertEqual(sentAgain, .ok)
    memory.map(userFrame: 2, physical: 2, writable: false)
    let eventsBefore = memory.events.count
    let refused = space.withOutput(slot: 0, pinning: memory, userRange: memory.userRange) { output in
      var calls = ChannelReceiveCalls(space: owner, memory: output)
      let bytes = memory.address(userFrame: 2, offset: 100)
      return [reader, bytes, 8, 0, 0].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelRead, words: $0)
      }
    }
    XCTAssertEqual(refused?.code, 1)
    XCTAssertEqual(owner.pair.peek(at: .b)?.bytes, 1)
    XCTAssertEqual(memory.events.count, eventsBefore)
    XCTAssertTrue(memory.pins.isEmpty)
  }
}
