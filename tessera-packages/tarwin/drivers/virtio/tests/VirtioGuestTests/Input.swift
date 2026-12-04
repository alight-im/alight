import VirtioGuest
import XCTest

final class InputEventTests: XCTestCase {
  func testEventRoundTrip() {
    let event = InputEvent(type: 0x01, code: 0x6a, value: 1)
    XCTAssertEqual(InputEvent(bytes: event.bytes), event)
    XCTAssertNil(InputEvent(bytes: [UInt8](repeating: 0, count: 7)))
    XCTAssertNil(InputEvent(bytes: [UInt8](repeating: 0, count: 9)))
  }

  func testEventByteOrderIsLittleEndian() {
    let event = InputEvent(type: 0x0201, code: 0x0403, value: 0x08070605)
    XCTAssertEqual(event.bytes, [1, 2, 3, 4, 5, 6, 7, 8])
  }

  func testDecodeCountsOnlyCompleteRecords() {
    // Three full events plus a 5-byte tail: the tail is never an event.
    var backing = [UInt8](repeating: 0, count: 64)
    let first = InputEvent(type: 1, code: 2, value: 3).bytes
    let second = InputEvent(type: 4, code: 5, value: 6).bytes
    let third = InputEvent(type: 7, code: 8, value: 9).bytes
    for (at, event) in [(0, first), (8, second), (16, third)] {
      for (offset, byte) in event.enumerated() { backing[at + offset] = byte }
    }
    let events = decodeInputEvents(written: 29, bufferBytes: 64) { backing[$0] }
    XCTAssertEqual(events, [
      InputEvent(type: 1, code: 2, value: 3),
      InputEvent(type: 4, code: 5, value: 6),
      InputEvent(type: 7, code: 8, value: 9),
    ])
  }

  func testDecodeClampsWrittenToBuffer() {
    let backing = [UInt8](repeating: 0, count: 16)
    // The device claims more bytes than the buffer holds; the claim is
    // clamped before any decoding.
    let events = decodeInputEvents(written: 4096, bufferBytes: 16) { backing[$0] }
    XCTAssertEqual(events.count, 2)
  }
}

final class InputConfigurationTests: XCTestCase {
  private func harness(
    payload: [UInt8]
  ) -> (InputConfigSelect, UInt8) -> InputConfigValue? {
    return { item, sub in
      readInputConfiguration(
        item: item, subselection: sub,
        select: { _, _ in },
        byte: { index in index < payload.count ? payload[index] : 0 },
        size: { UInt8(payload.count) })
    }
  }

  func testNameRoundTrip() {
    let query = harness(payload: [UInt8]("keyboard".utf8))
    XCTAssertEqual(query(.name, 0), .string("keyboard"))
  }

  func testDeviceIDsDecode() {
    let query = harness(payload: [0x03, 0x00, 0x34, 0x12, 0x78, 0x56, 0x01, 0x00])
    XCTAssertEqual(
      query(.deviceIDs, 0),
      .ids(InputDeviceIDs(busType: 3, vendor: 0x1234, product: 0x5678, version: 1)))
  }

  func testAbsoluteInfoDecode() {
    var payload = [UInt8](repeating: 0, count: 20)
    payload[0] = 10
    payload[4] = 200
    payload[16] = 5
    let query = harness(payload: payload)
    XCTAssertEqual(
      query(.absoluteInfo, 6),
      .absolute(InputAbsoluteInfo(minimum: 10, maximum: 200, fuzz: 0, flat: 0, resolution: 5)))
  }

  func testTypedShapesRequireExactSizes() {
    // A short device-ids union is not a truncated-but-usable record.
    let short = harness(payload: [1, 2, 3])
    XCTAssertNil(short(.deviceIDs, 0))
    XCTAssertNil(short(.absoluteInfo, 0))
    // Bitmaps accept any size including zero.
    XCTAssertEqual(short(.eventBits, 1), .bits([1, 2, 3]))
  }

  func testSelectionIsWrittenBeforeSizeAndUnionReads() {
    var order: [String] = []
    var selector: (UInt8, UInt8)?
    let value = readInputConfiguration(
      item: .deviceIDs, subselection: 0,
      select: { select, subsel in
        selector = (select, subsel)
        order.append("select")
      },
      byte: { index in
        order.append("byte")
        XCTAssertTrue(selector?.0 == InputConfigSelect.deviceIDs.rawValue && selector?.1 == 0)
        return [3, 0, 0x34, 0x12, 0x78, 0x56, 1, 0][index]
      },
      size: {
        order.append("size")
        XCTAssertTrue(selector?.0 == InputConfigSelect.deviceIDs.rawValue && selector?.1 == 0)
        return 8
      })
    XCTAssertEqual(
      value, InputConfigValue.ids(InputDeviceIDs(busType: 3, vendor: 0x1234, product: 0x5678, version: 1)))
    XCTAssertEqual(order.first, "select")
    XCTAssertEqual(order.dropFirst().first, "size")
  }

  func testMalformedNameIsAbsentNotLossy() {
    let query = harness(payload: [0xc0, 0x80])
    XCTAssertNil(query(.name, 0))
  }

  func testUnsetSelectionYieldsNothing() {
    let query = harness(payload: [])
    XCTAssertNil(query(.unset, 0))
  }
}

final class InputDiscoveryTests: XCTestCase {
  private struct Key: Hashable {
    let select: UInt8
    let subselection: UInt8
  }

  private final class Harness {
    var values: [Key: [UInt8]] = [:]
    private(set) var selections: [(UInt8, UInt8)] = []
    private var current = Key(select: 0, subselection: 0)

    func set(_ select: InputConfigSelect, _ subselection: UInt8, _ bytes: [UInt8]) {
      values[Key(select: select.rawValue, subselection: subselection)] = bytes
    }

    func discover() -> Result<InputDeviceInventory, InputDiscoveryFailure> {
      discoverInputDevice(
        select: { select, subselection in
          self.selections.append((select, subselection))
          self.current = Key(select: select, subselection: subselection)
        },
        byte: { index in
          guard let bytes = self.values[self.current], index < bytes.count else { return 0 }
          return bytes[index]
        },
        size: {
          UInt8(self.values[self.current]?.count ?? 0)
        })
    }
  }

  private func absBytes(minimum: UInt32, maximum: UInt32, resolution: UInt32) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 20)
    func put(_ value: UInt32, _ at: Int) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
      bytes[at + 2] = UInt8(truncatingIfNeeded: value >> 16)
      bytes[at + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
    put(minimum, 0)
    put(maximum, 4)
    put(resolution, 16)
    return bytes
  }

  func testBitmapUsesEvdevLittleEndianBitOrder() {
    let bitmap = InputBitmap(bytes: [0x21, 0x80])
    XCTAssertTrue(bitmap.contains(code: 0))
    XCTAssertTrue(bitmap.contains(code: 5))
    XCTAssertTrue(bitmap.contains(code: 15))
    XCTAssertFalse(bitmap.contains(code: 1))
    XCTAssertFalse(bitmap.contains(code: 16))
    XCTAssertEqual(bitmap.setCodes, [0, 5, 15])
  }

  func testInventoryQueriesEveryEventTypeAndExactAbsoluteAxes() {
    let harness = Harness()
    harness.set(.name, 0, [UInt8]("keyboard".utf8))
    harness.set(.deviceIDs, 0, [3, 0, 0x34, 0x12, 0x78, 0x56, 1, 0])
    harness.set(.propertyBits, 0, [0x05])
    harness.set(.eventBits, 1, [0x11])
    harness.set(.eventBits, 2, [0x00])
    harness.set(.eventBits, inputEventTypeAbsolute, [0x21])
    harness.set(.absoluteInfo, 0, absBytes(minimum: 0, maximum: 100, resolution: 1))
    harness.set(.absoluteInfo, 5, absBytes(minimum: 10, maximum: 200, resolution: 2))

    let result = harness.discover()
    guard case .success(let inventory) = result else { return XCTFail("inventory refused: \(result)") }
    XCTAssertEqual(inventory.name, "keyboard")
    XCTAssertNil(inventory.serial)
    XCTAssertEqual(
      inventory.ids, InputDeviceIDs(busType: 3, vendor: 0x1234, product: 0x5678, version: 1))
    XCTAssertEqual(inventory.properties.setCodes, [0, 2])
    XCTAssertEqual(inventory.eventTypes.map(\.type), [1, inputEventTypeAbsolute])
    XCTAssertEqual(inventory.eventTypes[0].bitmap.setCodes, [0, 4])
    XCTAssertEqual(inventory.eventTypes[1].bitmap.setCodes, [0, 5])
    XCTAssertEqual(inventory.absoluteAxes.map(\.axis), [0, 5])
    XCTAssertEqual(inventory.absoluteAxes[1].info.minimum, 10)
    XCTAssertEqual(inventory.absoluteAxes[1].info.maximum, 200)
    XCTAssertEqual(inventory.absoluteAxes[1].info.resolution, 2)

    XCTAssertEqual(harness.selections.prefix(4).map { $0.0 }, [1, 2, 3, 0x10])
    XCTAssertEqual(harness.selections.count, 4 + 32 + 2)
    let typeQueries = harness.selections.dropFirst(4).prefix(32)
    XCTAssertEqual(typeQueries.map(\.0), Array(repeating: InputConfigSelect.eventBits.rawValue, count: 32))
    XCTAssertEqual(typeQueries.map(\.1), Array(UInt8(0)...inputEventTypeMaximum))
    XCTAssertEqual(harness.selections.suffix(2).map { $0.0 }, [0x12, 0x12])
    XCTAssertEqual(harness.selections.suffix(2).map { $0.1 }, [0, 5])
  }

  func testMalformedAndMissingInventoryEvidenceFailsClosed() {
    let invalidName = Harness()
    invalidName.set(.name, 0, [0xc0, 0x80])
    XCTAssertEqual(
      invalidName.discover(),
      .failure(.malformedConfiguration(select: InputConfigSelect.name.rawValue, subselection: 0)))

    let oversizedBits = Harness()
    oversizedBits.set(.eventBits, 7, [UInt8](repeating: 0, count: 129))
    XCTAssertEqual(
      oversizedBits.discover(),
      .failure(.malformedConfiguration(select: InputConfigSelect.eventBits.rawValue, subselection: 7)))

    let missingAbs = Harness()
    missingAbs.set(.eventBits, inputEventTypeAbsolute, [0x04])
    XCTAssertEqual(missingAbs.discover(), .failure(.missingAbsoluteInfo(2)))

    let indescribable = Harness()
    var bits = [UInt8](repeating: 0, count: 33)
    bits[32] = 1
    indescribable.set(.eventBits, inputEventTypeAbsolute, bits)
    XCTAssertEqual(indescribable.discover(), .failure(.indescribableAbsoluteAxis(256)))
  }

  func testDetailedReadSeparatesAbsenceFromMalformedEvidence() {
    let empty = readInputConfigurationState(
      item: .deviceIDs, subselection: 0,
      select: { _, _ in }, byte: { _ in 0 }, size: { 0 })
    XCTAssertEqual(empty, .absent)
    let short = readInputConfigurationState(
      item: .deviceIDs, subselection: 0,
      select: { _, _ in }, byte: { _ in 0 }, size: { 3 })
    XCTAssertEqual(short, .malformed)
    // The compatibility wrapper keeps its established nil result for both
    // unsupported and malformed typed records.
    XCTAssertNil(
      readInputConfiguration(
        item: .deviceIDs, subselection: 0,
        select: { _, _ in }, byte: { _ in 0 }, size: { 0 }))
  }
}

final class InputQueueTests: XCTestCase {
  private func makeOwner(_ kind: InputQueueOwner.Kind) -> InputQueueOwner {
    InputQueueOwner(kind: kind, count: 8)!
  }

  private func post(
    _ owner: inout InputQueueOwner, cookie: UInt64, iova: UInt64, bytes: UInt32,
    head: inout UInt16, index: inout UInt16
  ) -> Bool {
    let deviceWrites = owner.kind == .events
    return owner.submit(
      cookie: cookie, iova: iova, bytes: bytes,
      descriptor: { _, _, length, flags, _ in
        XCTAssertEqual(length, bytes)
        XCTAssertEqual(flags, deviceWrites ? 2 : 0)
      },
      available: { _, id in head = id }, publish: { index = $0 })
  }

  func testBufferLengthMustBeWholeRecords() {
    var owner = makeOwner(.events)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 0, head: &head, index: &index))
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 7, head: &head, index: &index))
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 9, head: &head, index: &index))
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 65544, head: &head, index: &index))
    XCTAssertEqual(index, 0)
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
  }

  func testEventCompletionHeldUntilDrained() {
    var owner = makeOwner(.events)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
    XCTAssertNil(owner.release(cookie: 1) { true })
    owner.poll(acquire: { index }, head: { _ in UInt32(head) }, written: { _ in 24 })
    // The drain has not happened: the buffer is not retired.
    XCTAssertNil(owner.release(cookie: 1) { false })
    XCTAssertEqual(owner.release(cookie: 1) { true }, 24)
    // Retirement is one-shot.
    XCTAssertNil(owner.release(cookie: 1) { true })
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
  }

  func testStatusCompletionRetiresWithoutByteCount() {
    var owner = makeOwner(.status)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x8000, bytes: 8, head: &head, index: &index))
    owner.poll(acquire: { index }, head: { _ in UInt32(head) }, written: { _ in 0 })
    XCTAssertEqual(owner.release(cookie: 1) { true }, 0)
  }

  func testStatusConsumedByteClaimIsDiscarded() {
    var owner = makeOwner(.status)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x8000, bytes: 8, head: &head, index: &index))
    // QEMU's virtio-input model reports the bytes it consumed rather than
    // the zero bytes it wrote into this read-only span. The count is not
    // input evidence and must retire as zero rather than poisoning a real
    // device model or becoming a fabricated write.
    XCTAssertEqual(
      owner.poll(acquire: { index }, head: { _ in UInt32(head) }, written: { _ in 8 }),
      InputQueueOwner.Completion(cookie: 1, written: 0))
    XCTAssertFalse(owner.broken)
    XCTAssertEqual(owner.release(cookie: 1) { true }, 0)
  }

  func testStopMakesOutstandingBufferReleasable() {
    var owner = makeOwner(.events)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
    owner.stop()
    // Even after stop, retirement still waits for the drain.
    XCTAssertNil(owner.release(cookie: 1) { false })
    XCTAssertEqual(owner.release(cookie: 1) { true }, 0)
    XCTAssertFalse(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
  }

  func testHonestCompletionDoesNotBreakQueue() {
    var owner = makeOwner(.events)
    var head: UInt16 = 0
    var index: UInt16 = 0
    XCTAssertTrue(post(&owner, cookie: 1, iova: 0x4000, bytes: 64, head: &head, index: &index))
    owner.poll(acquire: { index }, head: { _ in UInt32(head) }, written: { _ in 8 })
    XCTAssertFalse(owner.broken)
    XCTAssertEqual(owner.release(cookie: 1) { true }, 8)
  }

  func testMultipleLiveBuffersCompleteOutOfOrder() {
    var owner = makeOwner(.events)
    var descriptorHeads: [UInt64: UInt16] = [:]
    func postMulti(_ cookie: UInt64, _ iova: UInt64) -> Bool {
      owner.submit(
        cookie: cookie, iova: iova, bytes: 64,
        descriptor: { _, _, _, _, _ in },
        available: { _, head in descriptorHeads[cookie] = head },
        publish: { _ in })
    }
    XCTAssertTrue(postMulti(1, 0x4000))
    XCTAssertTrue(postMulti(2, 0x5000))
    XCTAssertTrue(postMulti(3, 0x6000))
    XCTAssertEqual(owner.liveBufferCount, 3)
    guard let first = descriptorHeads[1], let second = descriptorHeads[2],
      let third = descriptorHeads[3]
    else { return XCTFail("missing descriptor heads") }

    // Virtio does not promise used-ring order. Complete the middle buffer,
    // then the third, then the first; every exact cookie remains independent.
    let script: [(UInt16, UInt32)] = [(second, 16), (third, 8), (first, 24)]
    var usedIndex: UInt16 = 0
    var completions: [InputQueueOwner.Completion] = []
    for _ in script {
      usedIndex &+= 1
      if let completion = owner.poll(
        acquire: { usedIndex },
        head: { slot in UInt32(script[slot].0) },
        written: { slot in script[slot].1 })
      {
        completions.append(completion)
      }
    }
    XCTAssertEqual(completions, [
      InputQueueOwner.Completion(cookie: 2, written: 16),
      InputQueueOwner.Completion(cookie: 3, written: 8),
      InputQueueOwner.Completion(cookie: 1, written: 24),
    ])
    XCTAssertFalse(owner.broken)
    XCTAssertEqual(owner.release(cookie: 2) { true }, 16)
    XCTAssertEqual(owner.liveBufferCount, 2)
    XCTAssertEqual(owner.release(cookie: 1) { true }, 24)
    XCTAssertEqual(owner.release(cookie: 3) { true }, 8)
    XCTAssertEqual(owner.liveBufferCount, 0)
    // Descriptor and cookie lifetimes are independent after exact retirement.
    XCTAssertTrue(postMulti(2, 0x7000))
  }

  func testRepeatedDescriptorCompletionBreaksQueueButRetainsOtherPin() {
    var owner = makeOwner(.events)
    var descriptorHeads: [UInt64: UInt16] = [:]
    func postMulti(_ cookie: UInt64, _ iova: UInt64) -> Bool {
      owner.submit(
        cookie: cookie, iova: iova, bytes: 64,
        descriptor: { _, _, _, _, _ in },
        available: { _, head in descriptorHeads[cookie] = head },
        publish: { _ in })
    }
    XCTAssertTrue(postMulti(1, 0x4000))
    XCTAssertTrue(postMulti(2, 0x5000))
    guard let first = descriptorHeads[1] else { return XCTFail("missing descriptor head") }
    var usedIndex: UInt16 = 0
    usedIndex &+= 1
    XCTAssertEqual(
      owner.poll(
        acquire: { usedIndex }, head: { _ in UInt32(first) }, written: { _ in 8 }),
      InputQueueOwner.Completion(cookie: 1, written: 8))
    XCTAssertEqual(owner.release(cookie: 1) { true }, 8)

    // Reusing an already retired descriptor head is device corruption. The
    // queue breaks closed, while the unrelated live pin is not forgotten: it
    // becomes releasable only through the normal drain-first retirement.
    usedIndex &+= 1
    XCTAssertNil(
      owner.poll(acquire: { usedIndex }, head: { _ in UInt32(first) }, written: { _ in 8 }))
    XCTAssertTrue(owner.broken)
    XCTAssertNil(owner.release(cookie: 2) { false })
    XCTAssertEqual(owner.release(cookie: 2) { true }, 0)
    XCTAssertEqual(owner.liveBufferCount, 0)
  }

  func testUsedEntryWithNoLiveBufferBreaksQueue() {
    var owner = makeOwner(.events)
    // Device completion evidence is not made safe by the temporary absence of
    // driver buffers. An out-of-range head arriving now must poison the queue
    // now rather than lying latent for a later submission.
    XCTAssertNil(owner.poll(acquire: { 1 }, head: { _ in 8 }, written: { _ in 0 }))
    XCTAssertTrue(owner.broken)
  }
}
