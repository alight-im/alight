import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// The kernel's resources as boot leaves them: a sealed directory holding
/// the `Power` and the `Clock` resource.
struct Resources {
  let directory: UnsafePointer<ResourceDirectory>
  let power: UnsafePointer<ObjectHeader>
  let clock: UnsafePointer<ObjectHeader>

  init(_ host: Host) {
    let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
    for index in 0..<2 {
      (headers + index).initialize(
        to: ObjectHeader(
          source: host.koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
    }
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
      capacity: TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    let made = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    made.initialize(to: ResourceDirectory(slots: slots)!)
    XCTAssertEqual(made.pointee.register(headers[0], kind: .power), .created)
    XCTAssertEqual(made.pointee.register(headers[1], kind: .clock), .created)
    made.pointee.seal()
    directory = UnsafePointer(made)
    power = UnsafePointer(headers)
    clock = UnsafePointer(headers + 1)
  }
}

/// One listed wake lock, decoded from the version-1 record.
struct Listed: Equatable {
  var lock: UInt64, process: UInt64, kind: UInt64, scope: UInt64, device: UInt64
  var deadline: UInt64, reason: String
}

/// The power service: a process holding the `Power` resource.
struct Service {
  let host: Host
  var client: Client
  var calls: PowerServiceCalls<KernelPowerServiceContext<Host.Machine>>
  let power: UInt64
  static let buffer = Host.userBase + 512

  init(_ host: Host, _ resources: Resources, handles: Int = 32) {
    self.host = host
    client = Client(host, handles: handles)
    calls = PowerServiceCalls(
      context: KernelPowerServiceContext(
        calls: client.calls, space: UnsafePointer(host.power),
        thermal: UnsafePointer(host.thermal), policy: UnsafePointer(host.powerPolicy),
        wakeSources: UnsafePointer(host.wakeSources), energy: UnsafePointer(host.energy),
        page: UnsafePointer(host.powerPage), resources: resources.directory))
    power = client.install(resources.power, rights: ResourceDirectory.maximumRights)
  }

  /// One `Power.wakeLocks` call into `records` records of user memory.
  mutating func page(_ handle: UInt64? = nil, cursor: UInt64 = 0, records: Int = 16)
    -> (result: CallResult, listed: [Listed])
  {
    let result = calls.call(
      TarwinCall.powerWakeLocks,
      [handle ?? power, 1, cursor, Self.buffer, UInt64(records * WakeLockListing.recordBytes)])
    guard result.status == 0 else { return (result, []) }
    let bytes = host.bytes(
      at: Self.buffer, count: Int(result.first) * WakeLockListing.recordBytes)
    var listed: [Listed] = []
    for index in 0..<Int(result.first) {
      let at = index * WakeLockListing.recordBytes
      let length = Int(word(bytes, at + 40, 8))
      listed.append(
        Listed(
          lock: word(bytes, at, 8), process: word(bytes, at + 8, 8),
          kind: word(bytes, at + 16, 4), scope: word(bytes, at + 20, 4),
          device: word(bytes, at + 24, 8), deadline: word(bytes, at + 32, 8),
          reason: String(decoding: bytes[(at + 48)..<(at + 48 + length)], as: UTF8.self)))
    }
    return (result, listed)
  }

  /// Every page from the start; nil when a call failed.
  mutating func all(records: Int = 16) -> [Listed]? {
    var listed: [Listed] = []
    var cursor: UInt64 = 0
    repeat {
      let (result, page) = page(cursor: cursor, records: records)
      guard result.status == 0 else { return nil }
      listed += page
      cursor = result.second
    } while cursor != 0
    return listed
  }

  mutating func revoke(_ lock: UInt64, handle: UInt64? = nil) -> UInt64 {
    calls.call(TarwinCall.powerRevokeWakeLock, [handle ?? power, lock]).status
  }
}

final class PowerServiceCallTests: XCTestCase {
  private func prevents(_ host: Host) -> Bool {
    host.power.pointee.withState(machine: host.machine) { locks, _ in locks.preventsSystemSleep() }
  }

  /// §26.2: "each is attributed to its process, and the power service sees
  /// who holds what".
  func testTheServiceSeesEveryHolderWithItsProcessKindAndReason() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    XCTAssertEqual(service.all(), [], "nothing holds power yet")

    var backup = Client(host)
    var player = Client(host)
    host.read { $0.audio.insert(player.koid) }
    let port = host.port(packets: 8)
    let backupPort = backup.install(port)
    let playerPort = player.install(port)
    XCTAssertEqual(backup.acquire(kind: 0, reason: "backup", timeout: 500, port: backupPort), 0)
    let first = host.take(port)?.result0 ?? 0
    XCTAssertEqual(player.acquire(kind: 2, reason: "playback", port: playerPort), 0)
    XCTAssertNotNil(host.take(port))

    let listed = service.all() ?? []
    XCTAssertEqual(listed.count, 2)
    XCTAssertEqual(listed.map(\.process), [backup.koid, player.koid], "oldest first")
    XCTAssertEqual(listed.map(\.reason), ["backup", "playback"])
    XCTAssertEqual(listed.map(\.kind), [0, 2])
    // What the listing says is what the kernel's own table says.
    let audits = host.read { $0.audits }
    XCTAssertEqual(listed.map(\.lock), audits.map(\.id))
    XCTAssertEqual(listed.map(\.deadline), audits.map { $0.deadline ?? 0 })
    for (entry, holder) in zip(listed, audits) {
      switch holder.scope {
      case .system: XCTAssertEqual([entry.scope, entry.device], [0, 0])
      case .device(let device): XCTAssertEqual([entry.scope, entry.device], [1, device])
      }
    }

    // A lock that was released is no longer listed.
    backup.close(first)
    XCTAssertEqual(service.all()?.map(\.process), [player.koid])
  }

  func testALockPastItsDeadlineIsNotListed() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(timeout: 100, port: name), 0)
    XCTAssertNotNil(host.take(port))
    let deadline = service.all()?.first?.deadline ?? 0
    XCTAssertGreaterThan(deadline, host.read { $0.boot })
    host.read { $0.boot = deadline }
    XCTAssertEqual(service.all(), [], "an expired lock holds no power")
    XCTAssertFalse(prevents(host))
  }

  func testPagesFollowOneAnotherAndAStaleCursorIsRefused() {
    let host = Host(
      locks: 64, objects: 128, userWords: 512,
      policy: Host.policy(cpuDefault: 1 << 40, cpuMaximum: 1 << 41))
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host, handles: 64)
    let port = host.port(packets: 64)
    let name = client.install(port)
    var handles: [UInt64] = []
    for _ in 0..<40 {
      XCTAssertEqual(client.acquire(port: name), 0)
      handles.append(host.take(port)?.result0 ?? 0)
    }
    let whole = host.read { $0.audits }.map(\.id)

    // A call writes no more than its buffer holds and no more than a page.
    let (small, three) = service.page(records: 3)
    XCTAssertEqual(small.status, 0)
    XCTAssertEqual(three.map(\.lock), Array(whole[0..<3]))
    XCTAssertEqual(small.second, whole[2], "the cursor is where the next page starts")
    let (large, page) = service.page(records: 64)
    XCTAssertEqual(page.count, WakeLockListing.pageRecords)
    XCTAssertEqual(large.second, page.last?.lock)
    // The pages together are the list, each lock once, in order.
    XCTAssertEqual(service.all(records: 7)?.map(\.lock), whole)
    XCTAssertEqual(service.all(records: 64)?.map(\.lock), whole)
    // The last page says so.
    let (last, tail) = service.page(cursor: whole[38], records: 4)
    XCTAssertEqual(tail.map(\.lock), [whole[39]])
    XCTAssertEqual(last.second, 0)

    // A lock released behind the cursor does not disturb the next page.
    client.close(handles[0])
    XCTAssertEqual(service.page(cursor: whole[2], records: 2).listed.map(\.lock), [whole[3], whole[4]])
    // The lock the cursor names was released: its place is gone.
    client.close(handles[2])
    let stale = service.page(cursor: whole[2], records: 2)
    XCTAssertEqual(stale.result.status, status(23))
    XCTAssertEqual(service.page(cursor: 0xdead_beef, records: 2).result.status, status(23))
    XCTAssertEqual(service.all(records: 5)?.map(\.lock), whole.filter { $0 != whole[0] && $0 != whole[2] })
  }

  func testRevocationEndsTheLockForItsHolder() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(reason: "sync", port: name), 0)
    let handle = host.take(port)?.result0 ?? 0
    XCTAssertTrue(prevents(host))
    let lock = service.all()?.first?.lock ?? 0

    XCTAssertEqual(service.revoke(lock), 0)
    XCTAssertFalse(prevents(host), "a revoked lock holds no power")
    XCTAssertEqual(service.all(), [])
    // The holder learns of it on its handle.
    XCTAssertNotEqual(client.signals(handle) & TarwinSignal.peerClosed, 0)
    let info = client.info(handle)
    XCTAssertEqual(info.status, 0)
    XCTAssertEqual(word(info.record, 0, 4), UInt64(WakeLockState.revoked.rawValue))
    // Once is all there is to revoke, and no lock was ever named by these.
    XCTAssertEqual(service.revoke(lock), status(20))
    XCTAssertEqual(service.revoke(lock + 1_000_000), status(20))
    XCTAssertEqual(service.revoke(0), status(1))
    client.close(handle)
  }

  /// §9.4: only the holder of the `Power` resource asks.
  func testOnlyTheRegisteredPowerResourceIsAuthority() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name), 0)
    XCTAssertNotNil(host.take(port))
    let lock = host.read { $0.audits }.first?.id ?? 0

    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    let blind = service.client.install(resources.power, rights: TarwinRights.transfer)
    let memory = service.client.install(host.other(), rights: TarwinRights.inspect)
    let attempts: [(UInt64, UInt64)] = [
      (clock, 4), (blind, 4), (memory, 3), (0x7fff_0000, 2),
    ]
    // The buffer holds a marker that no refused call may overwrite.
    let marker = [UInt8](repeating: 0xa5, count: WakeLockListing.recordBytes)
    host.setBytes(marker, at: Service.buffer)
    for (handle, code) in attempts {
      XCTAssertEqual(service.page(handle).result.status, status(code))
      XCTAssertEqual(service.revoke(lock, handle: handle), status(code))
    }
    XCTAssertEqual(host.bytes(at: Service.buffer, count: marker.count), marker)
    XCTAssertTrue(prevents(host), "a refused revocation changes nothing")
    XCTAssertEqual(service.all()?.map(\.lock), [lock])
  }

  func testAMalformedListingIsRefusedWithNothingWritten() {
    let host = Host(userWords: 512)
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host)
    let port = host.port(packets: 4)
    let name = client.install(port)
    XCTAssertEqual(client.acquire(port: name), 0)
    XCTAssertNotNil(host.take(port))
    let record = UInt64(WakeLockListing.recordBytes)
    func call(_ words: [UInt64]) -> CallResult { service.calls.call(TarwinCall.powerWakeLocks, words) }
    // A version the kernel does not write.
    XCTAssertEqual(call([service.power, 2, 0, Service.buffer, record]).status, status(1))
    // A buffer outside user memory.
    XCTAssertEqual(call([service.power, 1, 0, 8, record]).status, status(1))
    // A buffer that cannot hold one record: the size is the answer.
    let short = call([service.power, 1, 0, Service.buffer, record - 1])
    XCTAssertEqual(short.status, status(7))
    XCTAssertEqual(short.detail, record)
    // The wrong number of words.
    XCTAssertEqual(call([service.power, 1, 0, Service.buffer]).status, status(1))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerRevokeWakeLock, [service.power]).status, status(1))
    // A number of another bank is not this provider's.
    XCTAssertNil(service.calls.argumentCount(for: TarwinCall.powerRead))
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one full page read from the middle of the list and for
  /// one revocation, with `population` locks holding power: the fastest of
  /// equal batches.
  private func measure(population: Int) -> (page: Double, revoke: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(
      locks: population + 264, alarms: 8, objects: population + 520, userWords: 512,
      policy: Host.policy(cpuDefault: 1 << 40, cpuMaximum: 1 << 41))
    host.recording = false
    let resources = Resources(host)
    var service = Service(host, resources)
    var client = Client(host, handles: population + 520)
    let port = host.port(packets: 8)
    let name = client.install(port)
    func acquire() -> UInt64? {
      guard client.powerCalls.call(TarwinCall.wakeLockAcquire, [0, 0, 0, 0, name, 1]).status == 0
      else { return nil }
      return host.take(port)?.result0
    }
    for _ in 0..<population where acquire() == nil {
      XCTFail("the standing population could not be built")
      return failed
    }
    // A cursor in the middle of the list: page by page to half way.
    var cursor: UInt64 = 0
    for _ in 0..<(population / (2 * WakeLockListing.pageRecords)) {
      let result = service.page(cursor: cursor).result
      guard result.status == 0, result.second != 0 else {
        XCTFail("the list ended early")
        return failed
      }
      cursor = result.second
    }
    let words: [UInt64] = [
      service.power, 1, cursor, Service.buffer,
      UInt64(WakeLockListing.pageRecords * WakeLockListing.recordBytes),
    ]
    let batches = 12
    let rounds = 200
    var page = UInt64.max
    var revoke = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard service.calls.call(TarwinCall.powerWakeLocks, words).first == UInt64(WakeLockListing.pageRecords) else {
          XCTFail("the page was not read")
          return failed
        }
      }
      page = min(page, Self.nanoseconds() - start)
      // The newest locks are revoked, so the cursor's place stays.
      var newest: [UInt64] = []
      var opened: [UInt64] = []
      for _ in 0..<rounds {
        guard let handle = acquire() else {
          XCTFail("no lock to revoke")
          return failed
        }
        opened.append(handle)
      }
      host.power.pointee.withState(machine: host.machine) { locks, _ in
        var seen = 0
        locks.forEachHolder { holder in
          if seen >= population { newest.append(holder.id) }
          seen += 1
        }
      }
      start = Self.nanoseconds()
      for lock in newest {
        guard service.calls.call(TarwinCall.powerRevokeWakeLock, [service.power, lock]).status == 0
        else {
          XCTFail("the lock was not revoked")
          return failed
        }
      }
      revoke = min(revoke, Self.nanoseconds() - start)
      // The revoked objects are still handles of the client: close them.
      for handle in opened { client.close(handle) }
      // One step ends the grace period of the batch before, the next starts this one's.
      host.power.pointee.reclaim()
      host.power.pointee.reclaim()
    }
    return (Double(page) / Double(rounds), Double(revoke) / Double(rounds))
  }

  func testAPageAndARevocationDoNotSlowDownWithTheNumberOfLocks() {
    let small = measure(population: 32)
    let large = measure(population: 4096)
    print(
      "power service ns/op with 32 and 4096 locks holding power: "
        + "page \(small.page) \(large.page), revoke \(small.revoke) \(large.revoke)")
    // 128 times the population; a walk to the cursor would cost far more.
    XCTAssertLessThan(large.page, small.page * 6 + 2_000)
    XCTAssertLessThan(large.revoke, small.revoke * 6 + 2_000)
  }
}
