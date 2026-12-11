import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCServices
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Pinned storage for a boot startup object directory in the host tests.
private struct ObjectDirectoryStorage {
  let slots: UnsafeMutableBufferPointer<BootStartupObjectSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init(count: Int) {
    slots = .allocate(capacity: count)
    slots.initialize(repeating: BootStartupObjectSlot())
    buckets = .allocate(capacity: count)
    buckets.initialize(repeating: -1)
  }

  func makeDirectory() -> BootStartupObjectDirectory {
    BootStartupObjectDirectory(slots: slots, buckets: buckets)!
  }

  func makePinnedDirectory() -> UnsafeMutablePointer<BootStartupObjectDirectory> {
    let pointer = UnsafeMutablePointer<BootStartupObjectDirectory>.allocate(capacity: 1)
    pointer.initialize(to: makeDirectory())
    return pointer
  }

  func destroyPinnedDirectory(_ pointer: UnsafeMutablePointer<BootStartupObjectDirectory>) {
    pointer.deinitialize(count: 1)
    pointer.deallocate()
  }

  func destroy() {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

final class BootStartupObjectTests: XCTestCase {
  private func identity() -> StartupIdentity {
    StartupIdentity(flags: 1, app: 7, process: 42, job: 9)!
  }

  func testDirectoryRegistersLooksUpAndWithdrawsObjectCapabilities() {
    let fixture = StartupChannelFixture()
    let storage = ObjectDirectoryStorage(count: 4)
    defer { storage.destroy() }
    var directory = storage.makeDirectory()
    let object = UnsafePointer(fixture.headers + 2)

    XCTAssertTrue(directory.register(object, rights: TarwinRights.read | TarwinRights.write))
    XCTAssertEqual(directory.count, 1)
    let found = directory.lookup(object.pointee.koid)
    XCTAssertEqual(found?.header, object)
    XCTAssertEqual(found?.rights, TarwinRights.read | TarwinRights.write)
    XCTAssertFalse(directory.register(object, rights: TarwinRights.read))
    XCTAssertTrue(directory.unregister(object.pointee.koid))
    XCTAssertNil(directory.lookup(object.pointee.koid))
    XCTAssertEqual(directory.count, 0)
  }

  func testObjectIdentifiedStartupWriteCarriesTwoCapabilitiesToOneObject() {
    let fixture = StartupChannelFixture()
    let storage = ObjectDirectoryStorage(count: 4)
    defer { storage.destroy() }
    let directory = storage.makePinnedDirectory()
    defer { storage.destroyPinnedDirectory(directory) }
    let object = UnsafePointer(fixture.headers + 2)
    XCTAssertTrue(directory.pointee.register(object, rights: TarwinRights.read | TarwinRights.write))
    var transport = BootStartupChannelWrite(owner: fixture, end: .b, objects: UnsafePointer(directory))
    let token = object.pointee.koid
    var authorized: [UInt64] = []
    var scratch = [UInt8](repeating: 0, count: 128)
    let outcome = scratch.withUnsafeMutableBytes { bytes in
      [UInt32(13), UInt32(14)].withUnsafeBufferPointer { tags in
        [token, token].withUnsafeBufferPointer { handles in
          StartupWritePlan.write(
            identity: identity(), tags: tags, handles: handles,
            scratch: bytes, authority: {
              authorized.append($0)
              return true
            }, transport: &transport)
        }
      }
    }

    guard case .written = outcome else { return XCTFail("object startup write refused") }
    XCTAssertEqual(authorized, [token, token])
    XCTAssertEqual(fixture.sender.count, 0)
    XCTAssertEqual(fixture.pair.peek(at: .a)?.handles, 2)

    var receivedBytes = [UInt8](repeating: 0, count: 128)
    var receivedNames = [UInt64](repeating: 0, count: 2)
    var size = ChannelSize()
    let status = receivedBytes.withUnsafeMutableBytes { bytes in
      receivedNames.withUnsafeMutableBufferPointer { names in
        fixture.pair.receive(
          at: .a, into: bytes, names: names, table: &fixture.receiver, size: &size,
          notify: { _ in })
      }
    }
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(size.handles, 2)
    XCTAssertNotEqual(receivedNames[0], receivedNames[1])
    for index in 0..<2 {
      switch fixture.receiver.reader.pinWithinEpoch(
        receivedNames[index], kind: TarwinKind.port, need: TarwinRights.read)
      {
      case .found(let grant):
        XCTAssertEqual(grant.header, object)
        grant.drop { _ in XCTFail("fixture object unexpectedly retired") }
      default:
        XCTFail("moved object capability did not arrive")
      }
    }
  }

  func testUnknownObjectRefusesBeforeStagingOrPublishing() {
    let fixture = StartupChannelFixture()
    let storage = ObjectDirectoryStorage(count: 4)
    defer { storage.destroy() }
    let directory = storage.makePinnedDirectory()
    defer { storage.destroyPinnedDirectory(directory) }
    var transport = BootStartupChannelWrite(owner: fixture, end: .b, objects: UnsafePointer(directory))
    var scratch = [UInt8](repeating: 0, count: 128)
    let outcome = scratch.withUnsafeMutableBytes { bytes in
      [UInt32(13)].withUnsafeBufferPointer { tags in
        [UInt64(0xdead_beef)].withUnsafeBufferPointer { handles in
          StartupWritePlan.write(
            identity: identity(), tags: tags, handles: handles,
            scratch: bytes, authority: { _ in true }, transport: &transport)
        }
      }
    }

    XCTAssertEqual(outcome, .noSpace)
    XCTAssertEqual(fixture.sender.count, 0)
    XCTAssertNil(fixture.pair.peek(at: .a))
  }

  func testWithdrawClosesEveryStagedCapabilityAndPublishesNothing() {
    let fixture = StartupChannelFixture()
    let storage = ObjectDirectoryStorage(count: 4)
    defer { storage.destroy() }
    let directory = storage.makePinnedDirectory()
    defer { storage.destroyPinnedDirectory(directory) }
    let object = UnsafePointer(fixture.headers + 2)
    XCTAssertTrue(directory.pointee.register(object, rights: TarwinRights.read))
    var transport = BootStartupChannelWrite(owner: fixture, end: .b, objects: UnsafePointer(directory))
    let token = object.pointee.koid
    let reservation = [token, token].withUnsafeBufferPointer {
      transport.reserve(byteCount: 56, handles: $0)
    }

    guard let reservation else { return XCTFail("object startup reservation refused") }
    XCTAssertEqual(fixture.sender.count, 2)
    transport.withdraw(reservation)
    XCTAssertEqual(fixture.sender.count, 0)
    XCTAssertNil(fixture.pair.peek(at: .a))
  }
}

/// Registration and lookup walk one hash chain, never the object slots. The
/// benchmark proves that shape with unrelated registrations live.
final class BootStartupObjectBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(preload: Int, iterations: Int) -> (lookup: UInt64, cycle: UInt64) {
    let capacity = preload + 1
    let storage = ObjectDirectoryStorage(count: capacity)
    defer { storage.destroy() }
    var directory = storage.makeDirectory()
    let koids = KoidSource()
    let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: capacity)
    for index in 0..<capacity {
      (headers + index).initialize(
        to: ObjectHeader(
          source: koids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 15)!)
    }
    defer {
      for index in 0..<capacity {
        XCTAssertEqual((headers + index).pointee.release(), .destroy)
        _ = (headers + index).move()
      }
      headers.deallocate()
    }

    for index in 0..<preload {
      XCTAssertTrue(directory.register(UnsafePointer(headers + index), rights: 15))
    }
    let probe = UnsafePointer(headers + preload / 2)
    var start = Self.nanoseconds()
    var found = 0
    for _ in 0..<iterations {
      if directory.lookup(probe.pointee.koid) != nil { found += 1 }
    }
    let lookup = (Self.nanoseconds() - start) / UInt64(iterations)
    XCTAssertEqual(found, iterations)

    let scratch = UnsafePointer(headers + preload)
    start = Self.nanoseconds()
    for _ in 0..<iterations {
      XCTAssertTrue(directory.register(scratch, rights: 15))
      XCTAssertTrue(directory.unregister(scratch.pointee.koid))
    }
    let cycle = (Self.nanoseconds() - start) / UInt64(iterations)
    return (lookup, cycle)
  }

  func testDirectoryCostIsFlatInUnrelatedObjects() {
    let iterations = 2_000
    let small = measure(preload: 16, iterations: iterations)
    let large = measure(preload: 16_384, iterations: iterations)
    print("object lookup: \(small.lookup) ns at 16 live, \(large.lookup) ns at 16,384 live")
    print("object register+unregister: \(small.cycle) ns at 16 live, \(large.cycle) ns at 16,384 live")
    XCTAssertLessThanOrEqual(
      large.lookup, max(small.lookup * 8, 200),
      "object discovery cost grew with unrelated registrations")
    XCTAssertLessThanOrEqual(
      large.cycle, max(small.cycle * 8, 400),
      "object register/unregister cost grew with unrelated registrations")
  }
}
