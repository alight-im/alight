import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinSyscall
import XCTest

/// Exact backing storage for one capture-space geometry. The allocations
/// stand for pinned kernel storage: the space never allocates or resizes.
final class CaptureSpaceStorage {
  let geometry: ChannelCaptureGeometry
  let names: UnsafeMutableBufferPointer<UInt64>
  let bytes: UnsafeMutableRawBufferPointer
  let leases: UnsafeMutableBufferPointer<UInt8>

  init?(slots: Int, nameWordsPerSlot: Int, bytesPerSlot: Int) {
    guard let geometry = ChannelCaptureGeometry(
      slots: slots, nameWordsPerSlot: nameWordsPerSlot, bytesPerSlot: bytesPerSlot)
    else { return nil }
    self.geometry = geometry
    names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.nameWords)
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: geometry.byteCount, alignment: 8)
    leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: slots)
    names.initialize(repeating: 0)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    leases.initialize(repeating: 0xff)
  }

  deinit {
    names.deinitialize()
    names.deallocate()
    bytes.deallocate()
    leases.deinitialize()
    leases.deallocate()
  }
}

final class CaptureSpaceTests: XCTestCase {
  private func putWord(_ word: UInt64, at offset: Int, in user: UserMemory) {
    for byte in 0..<8 {
      user.memory[offset + byte] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))
    }
  }

  func testGeometryHasExactTotalsAndRefusesInvalidShapes() {
    XCTAssertNil(ChannelCaptureGeometry(slots: 0, nameWordsPerSlot: 1, bytesPerSlot: 1))
    XCTAssertNil(ChannelCaptureGeometry(slots: 1, nameWordsPerSlot: -1, bytesPerSlot: 1))
    XCTAssertNil(ChannelCaptureGeometry(slots: 1, nameWordsPerSlot: 1, bytesPerSlot: -1))
    XCTAssertNil(
      ChannelCaptureGeometry(
        slots: Int.max / 2 + 1, nameWordsPerSlot: 2, bytesPerSlot: 0))
    let geometry = ChannelCaptureGeometry(slots: 3, nameWordsPerSlot: 7, bytesPerSlot: 11)
    XCTAssertEqual(geometry?.nameWords, 21)
    XCTAssertEqual(geometry?.byteCount, 33)
    let canonical = ChannelCaptureGeometry.canonical(slots: 2)
    XCTAssertEqual(canonical?.nameWordsPerSlot, 64)
    XCTAssertEqual(canonical?.bytesPerSlot, 65_536)
    XCTAssertEqual(canonical?.nameWords, 128)
    XCTAssertEqual(canonical?.byteCount, 131_072)
  }

  func testInitializationRefusesShortBackingStorage() {
    let storage = CaptureSpaceStorage(slots: 2, nameWordsPerSlot: 2, bytesPerSlot: 4)!
    let shortNames = UnsafeMutableBufferPointer(rebasing: storage.names.prefix(3))
    XCTAssertTrue(
      ChannelCaptureSpace(
        geometry: storage.geometry, names: shortNames, bytes: storage.bytes,
        leases: storage.leases) == nil)
    let shortBytes = UnsafeMutableRawBufferPointer(rebasing: storage.bytes.prefix(7))
    XCTAssertTrue(
      ChannelCaptureSpace(
        geometry: storage.geometry, names: storage.names, bytes: shortBytes,
        leases: storage.leases) == nil)
    let shortLeases = UnsafeMutableBufferPointer(rebasing: storage.leases.prefix(1))
    XCTAssertTrue(
      ChannelCaptureSpace(
        geometry: storage.geometry, names: storage.names, bytes: storage.bytes,
        leases: shortLeases) == nil)
    let space = ChannelCaptureSpace(
      geometry: storage.geometry, names: storage.names, bytes: storage.bytes,
      leases: storage.leases)!
    XCTAssertEqual(space.geometry.slots, 2)
  }

  func testSlotsCaptureThroughExactDisjointScratchSlices() {
    let storage = CaptureSpaceStorage(slots: 2, nameWordsPerSlot: 2, bytesPerSlot: 5)!
    let space = ChannelCaptureSpace(
      geometry: storage.geometry, names: storage.names, bytes: storage.bytes,
      leases: storage.leases)!
    let user = UserMemory(byteCount: 16 * 1024, base: 0x1_0000)
    let userRange = user.base..<(user.base + UInt64(user.memory.count))
    putWord(0x1111, at: 1024, in: user)
    putWord(0x2222, at: 2048, in: user)
    user.memory[512] = 0xa0
    user.memory[513] = 0xa1
    user.memory[768] = 0xb0

    var firstNames: [UInt64] = []
    var firstBytes: [UInt8] = []
    let firstLease = space.withInput(slot: 1, primitive: user, userRange: userRange) { input in
      let names = user.address(of: 1024)..<(user.address(of: 1024) + 8)
      let payload = user.address(of: 512)..<(user.address(of: 512) + 2)
      let captured = input.withCaptured(names: names, bytes: payload) { handles, bytes in
        firstNames = Array(handles)
        firstBytes = bytes.map { Array($0) } ?? []
        return CallResult()
      }
      return captured != nil
    }
    XCTAssertEqual(firstLease, true)
    XCTAssertEqual(firstNames, [0x1111])
    XCTAssertEqual(firstBytes, [0xa0, 0xa1])

    var secondNames: [UInt64] = []
    var secondBytes: [UInt8] = []
    let secondLease = space.withInput(slot: 0, primitive: user, userRange: userRange) { input in
      let names = user.address(of: 2048)..<(user.address(of: 2048) + 8)
      let payload = user.address(of: 768)..<(user.address(of: 768) + 1)
      let captured = input.withCaptured(names: names, bytes: payload) { handles, bytes in
        secondNames = Array(handles)
        secondBytes = bytes.map { Array($0) } ?? []
        return CallResult()
      }
      return captured != nil
    }
    XCTAssertEqual(secondLease, true)
    XCTAssertEqual(secondNames, [0x2222])
    XCTAssertEqual(secondBytes, [0xb0])

    // Slot zero occupies words/bytes 0..<2 and 0..<5; slot one begins exactly
    // after them. Unwritten parts of each exact slot remain zero.
    XCTAssertEqual(Array(storage.names.prefix(4)), [0x2222, 0, 0x1111, 0])
    XCTAssertEqual(Array(storage.bytes.prefix(10)), [0xb0, 0, 0, 0, 0, 0xa0, 0xa1, 0, 0, 0])
  }

  func testALeaseExcludesNestedUseOfOnlyItsOwnSlotAndIsReleased() {
    let storage = CaptureSpaceStorage(slots: 2, nameWordsPerSlot: 1, bytesPerSlot: 1)!
    let space = ChannelCaptureSpace(
      geometry: storage.geometry, names: storage.names, bytes: storage.bytes,
      leases: storage.leases)!
    let user = UserMemory(byteCount: 1024, base: 0x1_0000)
    let userRange = user.base..<(user.base + UInt64(user.memory.count))

    let result = space.withInput(slot: 0, primitive: user, userRange: userRange) { _ in
      let nestedSame = space.withInput(slot: 0, primitive: user, userRange: userRange) { _ in 10 }
      let nestedOther = space.withInput(slot: 1, primitive: user, userRange: userRange) { _ in 20 }
      XCTAssertNil(nestedSame)
      XCTAssertEqual(nestedOther, 20)
      return 30
    }
    XCTAssertEqual(result, 30)

    // Both nested leases and the outer lease were released at their exact
    // body exits, so the same slots can serve later calls.
    let again = space.withInput(slot: 0, primitive: user, userRange: userRange) { _ in 40 }
    let other = space.withInput(slot: 1, primitive: user, userRange: userRange) { _ in 50 }
    XCTAssertEqual(again, 40)
    XCTAssertEqual(other, 50)
    XCTAssertNil(space.withInput(slot: -1, primitive: user, userRange: userRange) { _ in 0 })
    XCTAssertNil(space.withInput(slot: 2, primitive: user, userRange: userRange) { _ in 0 })
  }

  func testChannelWriteUsesLeasedCaptureScratchEndToEnd() {
    let geometry = ChannelCaptureGeometry.canonical(slots: 1)!
    let storage = CaptureSpaceStorage(
      slots: 1, nameWordsPerSlot: geometry.nameWordsPerSlot,
      bytesPerSlot: geometry.bytesPerSlot)!
    let space = ChannelCaptureSpace(
      geometry: storage.geometry, names: storage.names, bytes: storage.bytes,
      leases: storage.leases)!
    let user = UserMemory(byteCount: 128 * 1024, base: 0x1_0000)
    let userRange = user.base..<(user.base + UInt64(user.memory.count))
    let owner = WritePair()
    let writer = owner.install(0, rights: 8)
    let payloadBytes: [UInt8] = [21, 22, 23, 24]
    for (index, byte) in payloadBytes.enumerated() { user.memory[900 + index] = byte }
    let payloadAddress = user.address(of: 900)

    let written = space.withInput(slot: 0, primitive: user, userRange: userRange) { input in
      var calls = ChannelWriteCalls(
        space: owner, memory: input, lifecycle: WriteEvents(),
        transfers: ChannelWriteNoPageTransfers())
      let arguments = [writer, payloadAddress, UInt64(payloadBytes.count), 0, 0]
      return arguments.withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.channelWrite, words: $0)
      }
    }
    XCTAssertEqual(written?.status, 0)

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
  }
}
