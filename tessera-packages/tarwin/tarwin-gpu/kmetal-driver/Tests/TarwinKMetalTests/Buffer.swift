import TarwinKMetal
import XCTest

private let read = KMetalBufferAccess.deviceRead
private let write = KMetalBufferAccess.deviceWrite
private let execute = KMetalBufferAccess.deviceExecute

private func withBuffers(
  capacity: Int = 16, spaceBytes: UInt64 = 1 << 24, granule: UInt64 = 0x1000,
  _ body: (inout KMetalBufferTable, inout KMetalAddressAllocator, inout KMetalContext) -> Void
) {
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: capacity)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity + 4)
  bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
    addressSlots.withUnsafeMutableBufferPointer { addressSlots in
      guard var buffers = KMetalBufferTable(slots: bufferSlots),
        var space = KMetalAddressAllocator(
          base: 0x4000_0000_0000, bytes: spaceBytes, granuleBytes: granule, slots: addressSlots),
        var context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.compute)
      else { return XCTFail("setup refused") }
      body(&buffers, &space, &context)
    }
  }
}

/// Buffers of a driver-managed GPU address space (Tarwin.md section 22,
/// 7, 8 and 9; Tarwin.md section 22.1 rule 3).
final class KMetalBufferTests: XCTestCase {
  func testEveryBufferHasItsOwnAddressesInTheSpace() {
    withBuffers { buffers, space, context in
      var ranges: [(UInt64, UInt64)] = []
      for bytes: UInt64 in [1, 0x1000, 0x1234, 0x9_0000, 77] {
        guard
          let buffer = buffers.create(
            context: context, space: &space, binding: 9, bytes: bytes, access: read),
          let description = buffers.resolve(buffer, context: context)
        else { return XCTFail() }
        XCTAssertEqual(description.bytes, bytes)
        XCTAssertGreaterThanOrEqual(description.address, space.base)
        XCTAssertLessThanOrEqual(description.address + bytes, space.base + space.bytes)
        for other in ranges {
          XCTAssertTrue(
            description.address + bytes <= other.0 || other.0 + other.1 <= description.address)
        }
        ranges.append((description.address, bytes))
      }
      XCTAssertEqual(buffers.count, 5)
      XCTAssertEqual(space.count, 5)
    }
  }

  func testATranslationThatCouldNotStandMakesNoBuffer() {
    withBuffers(spaceBytes: 0x4000) { buffers, space, context in
      func made(_ binding: UInt64, _ bytes: UInt64, _ access: UInt64) -> Bool {
        buffers.create(
          context: context, space: &space, binding: binding, bytes: bytes, access: access) != nil
      }
      XCTAssertFalse(made(0, 0x1000, read))
      XCTAssertFalse(made(3, 0, read))
      XCTAssertFalse(made(3, 0x1000, 0))
      XCTAssertFalse(made(3, 0x1000, 1 << 9))
      // Never both writable and executable, and an executable fetch is
      // device-read DMA access too (section 22.7 rule 3).
      XCTAssertFalse(made(3, 0x1000, write | execute))
      XCTAssertFalse(made(3, 0x1000, read | write | execute))
      XCTAssertFalse(made(3, 0x1000, execute))
      // Larger than the space.
      XCTAssertFalse(made(3, 0x5000, read))
      // A refusal kept neither a slot nor an address.
      XCTAssertEqual(buffers.count, 0)
      XCTAssertTrue(space.isEmpty)
      XCTAssertTrue(made(3, 0x4000, read | execute))
      XCTAssertFalse(made(3, 1, read))
      XCTAssertEqual(buffers.count, 1)
    }
  }

  func testACommandNamesOnlyBytesInsideOneBufferWithItsAccess() {
    withBuffers { buffers, space, context in
      guard
        let first = buffers.create(
          context: context, space: &space, binding: 11, bytes: 0x1800, access: read),
        let second = buffers.create(
          context: context, space: &space, binding: 12, bytes: 0x2000, access: read | write),
        let a = buffers.resolve(first, context: context)?.address,
        let b = buffers.resolve(second, context: context)?.address
      else { return XCTFail() }

      // As an object and an offset.
      let whole = buffers.range(of: first, offset: 0, bytes: 0x1800, access: read, context: context)
      XCTAssertEqual(whole?.address, a)
      XCTAssertEqual(whole?.binding, 11)
      let tail = buffers.range(
        of: first, offset: 0x17ff, bytes: 1, access: read, context: context)
      XCTAssertEqual(tail?.address, a + 0x17ff)
      XCTAssertNil(buffers.range(of: first, offset: 0x1800, bytes: 1, access: read, context: context))
      XCTAssertNil(buffers.range(of: first, offset: 0x1000, bytes: 0x801, access: read, context: context))
      XCTAssertNil(buffers.range(of: first, offset: 0, bytes: 0, access: read, context: context))
      XCTAssertNil(
        buffers.range(of: first, offset: 8, bytes: UInt64.max - 4, access: read, context: context))
      XCTAssertNil(buffers.range(of: first, offset: 0, bytes: 8, access: write, context: context))
      XCTAssertNil(buffers.range(of: first, offset: 0, bytes: 8, access: 0, context: context))
      XCTAssertNotNil(
        buffers.range(of: second, offset: 0, bytes: 8, access: read | write, context: context))
      XCTAssertNil(buffers.range(of: second, offset: 0, bytes: 8, access: execute, context: context))

      // As a GPU virtual address: the same answers, and the buffer it led to.
      let named = buffers.range(
        at: b + 0x40, bytes: 0x100, access: write, context: context, space: space)
      XCTAssertEqual(named?.buffer, second)
      XCTAssertEqual(named?.offset, 0x40)
      XCTAssertEqual(named?.binding, 12)
      XCTAssertEqual(
        named, buffers.range(of: second, offset: 0x40, bytes: 0x100, access: write, context: context))
      // The allocation was rounded up to the granule; the buffer was not.
      XCTAssertNotNil(space.allocation(holding: a + 0x1800, bytes: 0x800))
      XCTAssertNil(
        buffers.range(at: a + 0x1800, bytes: 1, access: read, context: context, space: space))
      XCTAssertNil(
        buffers.range(at: a + 0x17ff, bytes: 2, access: read, context: context, space: space))
      // Across two buffers, below the space, a free address, the wrong access.
      XCTAssertNil(
        buffers.range(at: a, bytes: 0x4000, access: read, context: context, space: space))
      XCTAssertNil(
        buffers.range(at: space.base - 8, bytes: 8, access: read, context: context, space: space))
      XCTAssertNil(
        buffers.range(at: b + 0x10_0000, bytes: 8, access: read, context: context, space: space))
      XCTAssertNil(
        buffers.range(at: a, bytes: 8, access: write, context: context, space: space))
      XCTAssertNil(
        buffers.range(at: b, bytes: UInt64.max, access: read, context: context, space: space))
    }
  }

  func testAnAddressTheDriverAllocatedForSomethingElseIsNoBuffer() {
    withBuffers { buffers, space, context in
      guard let other = space.allocate(bytes: 0x2000),
        let tagged = space.allocate(bytes: 0x2000, owner: 1 << 20 | 3)
      else { return XCTFail() }
      XCTAssertNil(buffers.range(at: other, bytes: 8, access: read, context: context, space: space))
      // An owner that looks like a buffer of the table but is none.
      XCTAssertNil(
        buffers.range(at: tagged, bytes: 8, access: read, context: context, space: space))
    }
  }

  func testABufferResolvesOnlyInItsOwnContextAndEpoch() {
    withBuffers { buffers, space, context in
      guard
        let buffer = buffers.create(
          context: context, space: &space, binding: 4, bytes: 0x1000, access: read),
        let address = buffers.resolve(buffer, context: context)?.address,
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.compute),
        let successor = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: KMetalOperation.compute)
      else { return XCTFail() }
      func refused(_ other: borrowing KMetalContext) {
        XCTAssertNil(buffers.resolve(buffer, context: other))
        XCTAssertNil(buffers.range(of: buffer, offset: 0, bytes: 8, access: read, context: other))
        XCTAssertNil(
          buffers.range(at: address, bytes: 8, access: read, context: other, space: space))
        XCTAssertFalse(buffers.beginUse(buffer, context: other))
      }
      refused(stranger)
      refused(successor)

      // The epoch ended: the buffer names nothing, and no new one is made.
      context.indicate(.reset)
      XCTAssertNil(buffers.resolve(buffer, context: context))
      XCTAssertNil(
        buffers.range(at: address, bytes: 8, access: read, context: context, space: space))
      XCTAssertNil(
        buffers.create(context: context, space: &space, binding: 4, bytes: 8, access: read))
      // Its memory is still released in order.
      XCTAssertEqual(
        buffers.close(buffer, space: &space, drained: { true }, invalidated: { true }), .released)
      XCTAssertTrue(space.isEmpty)
    }
  }

  func testAClosedBufferNamesNothingAndKeepsItsMemoryUntilEverythingDrained() {
    withBuffers { buffers, space, context in
      guard
        let buffer = buffers.create(
          context: context, space: &space, binding: 4, bytes: 0x3000, access: read | write),
        let address = buffers.resolve(buffer, context: context)?.address
      else { return XCTFail() }
      XCTAssertTrue(buffers.beginUse(buffer, context: context))
      XCTAssertTrue(buffers.beginUse(buffer, context: context))
      XCTAssertTrue(buffers.inUse(buffer))

      var askedDrained = 0, askedInvalidated = 0
      var mappingsDrained = false, translationsGone = false
      func close() -> KMetalBufferRelease {
        buffers.close(
          buffer, space: &space,
          drained: {
            askedDrained += 1
            return mappingsDrained
          },
          invalidated: {
            askedInvalidated += 1
            return translationsGone
          })
      }

      // Submitted work still names it: nothing else is even asked.
      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(askedDrained, 0)
      // The reference is closed all the same.
      XCTAssertNil(buffers.resolve(buffer, context: context))
      XCTAssertNil(buffers.range(of: buffer, offset: 0, bytes: 8, access: read, context: context))
      XCTAssertNil(
        buffers.range(at: address, bytes: 8, access: read, context: context, space: space))
      XCTAssertFalse(buffers.beginUse(buffer, context: context))
      // The addresses are not another buffer's meanwhile.
      XCTAssertEqual(space.allocation(holding: address, bytes: 0x3000), address)
      XCTAssertEqual(buffers.count, 1)

      // Work submitted before the close completes.
      buffers.endUse(buffer)
      XCTAssertEqual(close(), .draining)
      buffers.endUse(buffer)
      XCTAssertFalse(buffers.inUse(buffer))

      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(askedDrained, 1)
      XCTAssertEqual(askedInvalidated, 0)
      mappingsDrained = true
      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(askedInvalidated, 1)
      XCTAssertEqual(space.allocation(holding: address, bytes: 0x3000), address)

      translationsGone = true
      XCTAssertEqual(close(), .released)
      XCTAssertEqual(buffers.count, 0)
      XCTAssertTrue(space.isEmpty)
      // Released once.
      XCTAssertEqual(close(), .refused)

      // The next buffer may stand at the same addresses; the old reference
      // does not name it.
      guard
        let next = buffers.create(
          context: context, space: &space, binding: 5, bytes: 0x3000, access: read)
      else { return XCTFail() }
      XCTAssertEqual(buffers.resolve(next, context: context)?.address, address)
      XCTAssertNotEqual(next, buffer)
      XCTAssertNil(buffers.resolve(buffer, context: context))
      XCTAssertFalse(buffers.inUse(buffer))
      buffers.endUse(buffer)
      XCTAssertEqual(close(), .refused)
      XCTAssertEqual(buffers.resolve(next, context: context)?.binding, 5)
    }
  }

  func testABufferIsClosedOnlyThroughTheSpaceItStandsIn() {
    withBuffers { buffers, space, context in
      var otherSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 4)
      otherSlots.withUnsafeMutableBufferPointer { otherSlots in
        guard
          var other = KMetalAddressAllocator(
            base: space.base, bytes: space.bytes, granuleBytes: 0x1000, slots: otherSlots),
          let buffer = buffers.create(
            context: context, space: &space, binding: 4, bytes: 0x1000, access: read),
          other.allocate(bytes: 0x1000) != nil
        else { return XCTFail() }
        XCTAssertEqual(
          buffers.close(buffer, space: &other, drained: { true }, invalidated: { true }),
          .refused)
        // Refused, so still open and still placed.
        XCTAssertNotNil(buffers.resolve(buffer, context: context))
        XCTAssertEqual(other.count, 1)
        XCTAssertEqual(
          buffers.close(buffer, space: &space, drained: { true }, invalidated: { true }),
          .released)
      }
    }
  }

  func testChurnAgreesWithAModelOfTheLiveBuffers() {
    withBuffers(capacity: 48, spaceBytes: 1 << 22) { buffers, space, context in
      var state: UInt64 = 2026
      func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 24
      }
      var live: [(buffer: KMetalBuffer, address: UInt64, bytes: UInt64)] = []
      for _ in 0..<4000 {
        if live.count < 40, next() % 3 != 0 {
          let bytes = 1 + next() % 0x6000
          if let buffer = buffers.create(
            context: context, space: &space, binding: 1 + next() % 9, bytes: bytes, access: read)
          {
            guard let address = buffers.resolve(buffer, context: context)?.address
            else { return XCTFail() }
            live.append((buffer, address, bytes))
          }
        } else if !live.isEmpty {
          let victim = Int(next() % UInt64(live.count))
          XCTAssertEqual(
            buffers.close(
              live[victim].buffer, space: &space, drained: { true }, invalidated: { true }),
            .released)
          live.remove(at: victim)
        }
        // A probe address anywhere in the used part of the space.
        let probe = space.base + next() % (1 << 22)
        let length = 1 + next() % 0x2000
        let holder = live.first {
          $0.address <= probe && probe + length <= $0.address + $0.bytes
        }
        let answer = buffers.range(
          at: probe, bytes: length, access: read, context: context, space: space)
        XCTAssertEqual(answer?.buffer, holder?.buffer)
        if let holder { XCTAssertEqual(answer?.offset, probe - holder.address) }
        XCTAssertEqual(buffers.count, live.count)
      }
    }
  }
}

/// A command names buffers on every submission; creating, validating by
/// address and releasing may not cost more with the buffers a space holds.
final class KMetalBufferBenchmarkTests: XCTestCase {
  private func cost(live: Int) -> Double {
    var result = 0.0
    withBuffers(capacity: live + 8, spaceBytes: 1 << 44) { buffers, space, context in
      var held: [KMetalBuffer] = []
      var state: UInt64 = 91
      func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 24
      }
      for _ in 0..<live {
        guard
          let buffer = buffers.create(
            context: context, space: &space, binding: 3, bytes: 0x1000 + next() % 0x8000,
            access: read | write)
        else { return XCTFail() }
        held.append(buffer)
      }
      for index in stride(from: 0, to: live, by: 2) {
        guard
          buffers.close(held[index], space: &space, drained: { true }, invalidated: { true })
            == .released
        else { return XCTFail() }
      }
      var best = UInt64.max
      for _ in 0..<5 {
        let clock = ContinuousClock()
        let start = clock.now
        for index in stride(from: 1, to: live, by: 2).prefix(2000) {
          guard
            buffers.close(held[index], space: &space, drained: { true }, invalidated: { true })
              == .released,
            let buffer = buffers.create(
              context: context, space: &space, binding: 3, bytes: 0x1000 + next() % 0x8000,
              access: read | write),
            let address = buffers.resolve(buffer, context: context)?.address,
            buffers.range(
              at: address + 0x800, bytes: 0x800, access: write, context: context, space: space)?
              .buffer == buffer
          else { return XCTFail() }
          held[index] = buffer
        }
        let elapsed = clock.now - start
        best = min(
          best,
          UInt64(elapsed.components.seconds) * 1_000_000_000
            + UInt64(elapsed.components.attoseconds / 1_000_000_000))
      }
      result = Double(best) / 2000
    }
    return result
  }

  func testCreateValidateAndReleaseDoNotGrowWithLiveBuffers() {
    let small = cost(live: 4096)
    let large = cost(live: 262_144)
    print("kmetal buffer close+create+validate: \(small) ns at 4,096 live, \(large) ns at 262,144 live")
    // 64 times the buffers: a scan would cost 64 times as much.
    XCTAssertLessThan(large, small * 6 + 200)
  }
}
