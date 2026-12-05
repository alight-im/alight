import Foundation
import TarwinABI
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// One listed wake source, decoded from the version-1 record of
/// `Power.wakeSources`.
struct ListedSource: Equatable {
  var id: UInt64, owner: UInt64, device: UInt64, kind: UInt64, flags: UInt64
  var patternOffset: UInt64, patternBytes: UInt64
}

/// §26.2 and DeviceKit.md section 16.4: drivers declare wake events, and
/// the power service decides which are armed. These are the calls that carry
/// both sides over the service's `Power` resource (decision PW-114).
final class PowerWakeSourceCallTests: XCTestCase {
  private static func nanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
  private static let patternAddress = Host.userBase + 64

  private func fixture(_ host: Host) -> Service {
    Service(host, Resources(host))
  }

  private func put(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
    for index in 0..<8 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  private func patternWire(offset: UInt64 = 12, data: [UInt8], mask: [UInt8], version: UInt64 = 1)
    -> [UInt8]
  {
    var bytes = [UInt8](repeating: 0, count: WakePatternWire.recordBytes)
    put(version, into: &bytes, at: 0)
    put(offset, into: &bytes, at: 8)
    put(UInt64(data.count), into: &bytes, at: 16)
    for index in 0..<data.count { bytes[32 + index] = data[index] }
    for index in 0..<mask.count { bytes[160 + index] = mask[index] }
    return bytes
  }

  private func register(
    _ service: inout Service, owner: UInt64, device: UInt64 = 44, kind: UInt64 = 0,
    pattern: [UInt8]? = nil
  ) -> CallResult {
    if let pattern {
      service.host.setBytes(pattern, at: Self.patternAddress)
    }
    return service.calls.call(
      TarwinCall.powerRegisterWakeSource,
      [service.power, owner, device, kind, pattern == nil ? 0 : Self.patternAddress])
  }

  private func page(
    _ service: inout Service, cursor: UInt64 = 0, records: Int = 16
  ) -> (result: CallResult, listed: [ListedSource]) {
    let result = service.calls.call(
      TarwinCall.powerWakeSources,
      [service.power, 1, cursor, Service.buffer, UInt64(records * WakeSourceListing.recordBytes)])
    guard result.status == 0 else { return (result, []) }
    let bytes = service.host.bytes(
      at: Service.buffer, count: Int(result.first) * WakeSourceListing.recordBytes)
    var listed: [ListedSource] = []
    for index in 0..<Int(result.first) {
      let at = index * WakeSourceListing.recordBytes
      listed.append(
        ListedSource(
          id: word(bytes, at, 8), owner: word(bytes, at + 8, 8), device: word(bytes, at + 16, 8),
          kind: word(bytes, at + 24, 4), flags: word(bytes, at + 28, 4),
          patternOffset: word(bytes, at + 32, 8), patternBytes: word(bytes, at + 40, 8)))
    }
    return (result, listed)
  }

  private func all(_ service: inout Service, records: Int = 16) -> [ListedSource]? {
    var listed: [ListedSource] = []
    var cursor: UInt64 = 0
    repeat {
      let (result, page) = page(&service, cursor: cursor, records: records)
      guard result.status == 0 else { return nil }
      listed += page
      cursor = result.second
    } while cursor != 0
    return listed
  }

  func testADeclaredInterruptIsRegisteredListedAndRemovedWithItsOwner() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    let made = register(&service, owner: owner, device: 44, kind: 0)
    XCTAssertEqual(made.status, 0)
    XCTAssertNotEqual(made.first, 0)

    let listed = all(&service)
    XCTAssertEqual(
      listed,
      [ListedSource(
        id: made.first, owner: owner, device: 44, kind: 0, flags: 3,
        patternOffset: 0, patternBytes: 0)])

    // A device-originated kind cannot name device zero; that is a malformed
    // declaration, not a full registry.
    XCTAssertEqual(register(&service, owner: owner, device: 0, kind: 0).status, status(1))

    let wrongOwner = service.calls.call(
      TarwinCall.powerUnregisterWakeSource, [service.power, owner + 1, made.first])
    XCTAssertEqual(wrongOwner.status, status(20), "another owner's registration is not found")
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerUnregisterWakeSource, [service.power, owner, made.first])
        .status, 0)
    XCTAssertEqual(all(&service), [])
  }

  func testANetworkPatternCrossesInAndOutOfTheKernelAsFixedBytes() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    let data: [UInt8] = [0x08, 0x00, 0x45, 0x00, 0xc0, 0xa8]
    let mask: [UInt8] = [0xff, 0xff, 0xf0, 0x00, 0xff, 0xff]
    let made = register(
      &service, owner: owner, device: 77, kind: 2,
      pattern: patternWire(data: data, mask: mask))
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(all(&service)?.first?.patternOffset, 12)
    XCTAssertEqual(all(&service)?.first?.patternBytes, UInt64(data.count))

    let read = service.calls.call(
      TarwinCall.powerReadWakeSourcePattern, [service.power, made.first, Service.buffer])
    XCTAssertEqual(read.status, 0)
    let bytes = host.bytes(at: Service.buffer, count: WakePatternWire.recordBytes)
    XCTAssertEqual(word(bytes, 0, 8), 1)
    XCTAssertEqual(word(bytes, 8, 8), 12)
    XCTAssertEqual(word(bytes, 16, 8), UInt64(data.count))
    XCTAssertEqual(Array(bytes[32..<(32 + data.count)]), data)
    XCTAssertEqual(Array(bytes[160..<(160 + mask.count)]), mask)

    // A mask of zero matches everything and is refused; a non-network source
    // has no pattern to read.
    let empty = register(
      &service, owner: owner, device: 77, kind: 2,
      pattern: patternWire(data: [1], mask: [0]))
    XCTAssertEqual(empty.status, status(1))
    let interrupt = register(&service, owner: owner, device: 44, kind: 0)
    XCTAssertEqual(interrupt.status, 0)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerReadWakeSourcePattern, [service.power, interrupt.first, Service.buffer]
      ).status,
      status(3))
  }

  func testOwnerEnableAndServiceSelectionAreIndependentAndBothVisible() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    let made = register(&service, owner: owner, device: 44, kind: 0)
    XCTAssertEqual(made.status, 0)

    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetWakeSourceEnabled, [service.power, owner, made.first, 0]).status,
      0)
    XCTAssertEqual(all(&service)?.first?.flags, 2, "selected but owner-disabled")
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSelectWakeSource, [service.power, made.first, 0]).status,
      0)
    XCTAssertEqual(all(&service)?.first?.flags, 0, "neither side arms it")
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetWakeSourceEnabled, [service.power, owner, made.first, 1]).status,
      0)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSelectWakeSource, [service.power, made.first, 1]).status,
      0)
    XCTAssertEqual(all(&service)?.first?.flags, 3)

    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetWakeSourceEnabled, [service.power, owner + 1, made.first, 0]).status,
      status(20))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSelectWakeSource, [service.power, made.first, 2]).status,
      status(1), "a boolean is exactly zero or one")
  }

  func testAWholeSleepDispatcherUsesTheSpacesPinnedScratch() {
    let host = Host(wakeSources: 4)
    let interrupt = host.wakeSources.pointee.register(
      owner: 1, device: 44, kind: .interrupt, pattern: nil)
    XCTAssertNotEqual(interrupt, 0)
    let pattern = WakePattern(offset: 0, data: [0x45], mask: [0xff])!
    let packet = host.wakeSources.pointee.register(
      owner: 1, device: 77, kind: .networkPattern, pattern: pattern)
    XCTAssertNotEqual(packet, 0)

    var operationRan = false
    var pinnedWords = 0
    var armedRoutes: [UInt64] = []
    let armed = host.wakeSources.pointee.armForSleep(token: 9) { registry, scratch, sleep in
      operationRan = true
      pinnedWords = scratch.count
      return registry.armForSleep(
        token: sleep, scratch: scratch,
        arm: { source, _ in
          // A production dispatcher routes a kernel-matched network pattern
          // to its device table here and every other source to the board.
          armedRoutes.append(source.kind == .networkPattern ? 1 : 0)
          return true
        },
        disarm: { _, _ in })
    }
    XCTAssertTrue(armed)
    XCTAssertTrue(operationRan)
    XCTAssertEqual(pinnedWords, 4)
    XCTAssertEqual(armedRoutes, [0, 1])

    var disarmedRoutes: [UInt64] = []
    let disarmed = host.wakeSources.pointee.withRegistry { registry in
      registry.disarmForSleep(token: 9) { source, _ in
        disarmedRoutes.append(source.kind == .networkPattern ? 1 : 0)
        return true
      }
    }
    XCTAssertTrue(disarmed)
    XCTAssertEqual(disarmedRoutes, [0, 1])
  }

  func testAnArmedRegistrationCannotChangeUntilResumeDisarmDrains() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    let made = register(&service, owner: owner, device: 44, kind: 0)
    XCTAssertEqual(made.status, 0)
    let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    scratch.initialize(repeating: 0)
    defer {
      scratch.deinitialize()
      scratch.deallocate()
    }
    XCTAssertTrue(
      host.wakeSources.pointee.withRegistry {
        $0.armForSleep(
          token: 1, scratch: scratch,
          arm: { _, _ in true }, disarm: { _, _ in })
      })
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerUnregisterWakeSource, [service.power, owner, made.first])
        .status,
      status(23))
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetWakeSourceEnabled, [service.power, owner, made.first, 0]).status,
      status(23))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSelectWakeSource, [service.power, made.first, 0]).status,
      status(23))
    XCTAssertTrue(
      host.wakeSources.pointee.withRegistry { $0.disarmForSleep(token: 1) { _, _ in true } })
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerUnregisterWakeSource, [service.power, owner, made.first])
        .status,
      0)
  }

  func testRegistrationIsFailClosedOnTheMachineDeviceAnswer() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    host.admitWakeSources = false
    let refused = register(&service, owner: owner, device: 44, kind: 0)
    XCTAssertEqual(refused.status, status(4))
    XCTAssertEqual(all(&service), [])
  }

  func testOnlyTheRegisteredPowerResourceReachesTheRegistry() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    let owner = Client(host, handles: 4).koid
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    let result = service.calls.call(
      TarwinCall.powerRegisterWakeSource, [clock, owner, 44, 0, 0])
    XCTAssertEqual(result.status, status(4))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerWakeSources, [clock, 1, 0, Service.buffer, 48]).status,
      status(4))
    XCTAssertEqual(all(&service), [])
  }

  func testPagesAreOldestFirstAndAStaleCursorStartsTheReaderAgain() {
    let host = Host(userWords: 512, wakeSources: 32)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    var ids: [UInt64] = []
    for device in 1...20 {
      let made = register(&service, owner: owner, device: UInt64(device), kind: 0)
      XCTAssertEqual(made.status, 0)
      ids.append(made.first)
    }
    let listed = all(&service, records: 7)
    XCTAssertEqual(listed?.map(\.id), ids)
    XCTAssertEqual(listed?.count, 20)

    // A cursor whose registration has gone no longer has a place in the list:
    // the caller receives BadState rather than a silently missing page.
    let seventh = ids[6]
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerUnregisterWakeSource, [service.power, owner, seventh])
        .status,
      0)
    let stale = page(&service, cursor: seventh, records: 7)
    XCTAssertEqual(stale.result.status, status(23))
  }

  func testProcessTeardownDropsTheOwnersRegistrations() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    XCTAssertEqual(register(&service, owner: owner, device: 44, kind: 0).status, 0)
    host.wakeSources.pointee.processExited(owner)
    XCTAssertEqual(all(&service), [])
  }

  private typealias Timing = (
    register: Double, unregister: Double, enable: Double, select: Double, pattern: Double,
    page: Double
  )

  private var failedTiming: Timing {
    (.infinity, .infinity, .infinity, .infinity, .infinity, .infinity)
  }

  /// Nanoseconds for one call of every wake-source operation, the fastest
  /// of equal batches, with `sources` slots in the registry.
  private func measure(sources: Int) -> Timing {
    let host = Host(userWords: 512, wakeSources: sources)
    host.recording = false
    var service = fixture(host)
    let owner = Client(host, handles: 4).koid
    // Fill most of the registry, then repeatedly recycle the same slot. A
    // scan or capacity-dependent operation shows immediately in the large case.
    for device in 0..<(sources - 1) {
      let made = register(&service, owner: owner, device: UInt64(device + 1), kind: 0)
      guard made.status == 0 else { return failedTiming }
    }
    host.setBytes(
      patternWire(data: [0x08, 0x00, 0x45], mask: [0xff, 0xff, 0xf0]),
      at: Self.patternAddress)
    let rounds = 300
    var registerTime = UInt64.max
    var unregisterTime = UInt64.max
    var enableTime = UInt64.max
    var selectTime = UInt64.max
    var patternTime = UInt64.max
    var pageTime = UInt64.max
    for round in 0..<rounds {
      var start = Self.nanoseconds()
      let made = service.calls.call(
        TarwinCall.powerRegisterWakeSource,
        [service.power, owner, UInt64(sources + round), 2, Self.patternAddress])
      registerTime = min(registerTime, Self.nanoseconds() - start)
      guard made.status == 0 else { return failedTiming }

      start = Self.nanoseconds()
      let enabled = service.calls.call(
        TarwinCall.powerSetWakeSourceEnabled,
        [service.power, owner, made.first, UInt64(round & 1)])
      enableTime = min(enableTime, Self.nanoseconds() - start)
      guard enabled.status == 0 else { return failedTiming }

      start = Self.nanoseconds()
      let selected = service.calls.call(
        TarwinCall.powerSelectWakeSource, [service.power, made.first, UInt64(round & 1)])
      selectTime = min(selectTime, Self.nanoseconds() - start)
      guard selected.status == 0 else { return failedTiming }

      start = Self.nanoseconds()
      let exported = service.calls.call(
        TarwinCall.powerReadWakeSourcePattern, [service.power, made.first, Service.buffer])
      patternTime = min(patternTime, Self.nanoseconds() - start)
      guard exported.status == 0 else { return failedTiming }

      start = Self.nanoseconds()
      let removed = service.calls.call(
        TarwinCall.powerUnregisterWakeSource, [service.power, owner, made.first])
      unregisterTime = min(unregisterTime, Self.nanoseconds() - start)
      guard removed.status == 0 else { return failedTiming }

      start = Self.nanoseconds()
      let listed = page(&service, records: 16)
      pageTime = min(pageTime, Self.nanoseconds() - start)
      guard listed.result.status == 0, listed.listed.count == 16 else { return failedTiming }
    }
    return (
      Double(registerTime), Double(unregisterTime), Double(enableTime), Double(selectTime),
      Double(patternTime), Double(pageTime)
    )
  }

  func testWakeSourceCallsDoNotSlowDownWithTableCapacity() {
    let small = measure(sources: 24)
    let large = measure(sources: 4096)
    print(
      "power wake-source ns/op with 24 and 4096 slots: register \(small.register)"
        + " \(large.register), unregister \(small.unregister) \(large.unregister), enable"
        + " \(small.enable) \(large.enable), select \(small.select) \(large.select), pattern"
        + " \(small.pattern) \(large.pattern), first page \(small.page) \(large.page)")
    XCTAssertLessThan(large.register, small.register * 6 + 2_000)
    XCTAssertLessThan(large.unregister, small.unregister * 6 + 2_000)
    XCTAssertLessThan(large.enable, small.enable * 6 + 2_000)
    XCTAssertLessThan(large.select, small.select * 6 + 2_000)
    XCTAssertLessThan(large.pattern, small.pattern * 6 + 2_000)
    XCTAssertLessThan(large.page, small.page * 6 + 2_000)
  }
}
