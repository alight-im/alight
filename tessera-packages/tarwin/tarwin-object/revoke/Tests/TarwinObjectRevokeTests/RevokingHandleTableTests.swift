import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private func testObject(
  _ source: borrowing KoidSource, kind: UInt32 = TarwinKind.port,
  rights: UInt64 = TarwinRights.defaultCreated
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return pointer
}

private func installedName(_ result: HandleMutation) -> UInt64? {
  if case .installed(let name) = result { return name }
  return nil
}

private struct CountingLifecycle: ObjectRevocationLifecycle {
  var retirements = 0
  var closes = 0
  var downgrades = 0
  var transfers = 0
  var lastHandles = 0

  mutating func retireObject(_ header: UnsafePointer<ObjectHeader>) {
    retirements += 1
  }

  mutating func handleClosed(process: UInt64, name: UInt64, processExit: Bool) {
    closes += 1
  }

  mutating func handleDowngraded(
    process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64
  ) {
    downgrades += 1
  }

  mutating func handleTransferred(process: UInt64, name: UInt64) {
    transfers += 1
  }

  mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
    lastHandles += 1
  }
}

private final class RecordingLifecycle: ObjectRevocationLifecycle {
  enum Event: Equatable {
    case retired
    case closed(process: UInt64, name: UInt64, processExit: Bool)
    case downgraded(process: UInt64, name: UInt64, replacement: UInt64, rights: UInt64)
    case transferred(process: UInt64, name: UInt64)
    case lastHandle(koid: UInt64, kind: UInt32)
  }

  var events: [Event] = []

  func retireObject(_ header: UnsafePointer<ObjectHeader>) {
    events.append(.retired)
  }

  func handleClosed(process: UInt64, name: UInt64, processExit: Bool) {
    events.append(.closed(process: process, name: name, processExit: processExit))
  }

  func handleDowngraded(process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64) {
    events.append(.downgraded(process: process, name: name, replacement: replacement, rights: revokedRights))
  }

  func handleTransferred(process: UInt64, name: UInt64) {
    events.append(.transferred(process: process, name: name))
  }

  func lastHandleClosed(koid: UInt64, kind: UInt32) {
    events.append(.lastHandle(koid: koid, kind: kind))
  }
}

final class RevokingHandleTableTests: XCTestCase {
  func testClosePropagatesExactHandleWithdrawalBeforeRetirement() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = RevokingHandleTable(storage: storage, salt: 0x31, process: 77)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    guard let name = installedName(table.install(object, rights: TarwinRights.read))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)
    let outcome = table.closeDetailed(name, lifecycle: &lifecycle)
    XCTAssertTrue(outcome.closed)
    XCTAssertTrue(outcome.lastHandle)
    XCTAssertEqual(lifecycle.events, [
      .closed(process: 77, name: name, processExit: false),
      .retired,
      .lastHandle(koid: outcome.koid, kind: TarwinKind.port),
    ])
  }

  func testDuplicateDoesNotRevokeAndReplacementUsesOnlyTheDowngradeLane() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    var table = RevokingHandleTable(storage: storage, salt: 0x32, process: 78)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    let full = TarwinRights.duplicate | TarwinRights.read | TarwinRights.write
    guard let original = installedName(table.install(object, rights: full))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)
    guard installedName(table.duplicate(original, rights: TarwinRights.same)) != nil
    else { return XCTFail("duplicate") }
    XCTAssertTrue(lifecycle.events.isEmpty)
    if case .accessDenied = table.replace(
      original, rights: full | TarwinRights.transfer, lifecycle: &lifecycle)
    {} else {
      XCTFail("amplifying replacement was accepted")
    }
    XCTAssertTrue(lifecycle.events.isEmpty)

    guard let replacement = installedName(table.replace(
      original, rights: TarwinRights.read, lifecycle: &lifecycle))
    else { return XCTFail("replace") }
    XCTAssertNotEqual(original, replacement)
    XCTAssertEqual(lifecycle.events, [
      .downgraded(
        process: 78, name: original, replacement: replacement,
        rights: TarwinRights.duplicate | TarwinRights.write),
    ])
    if case .invalidHandle = table.reader.pinWithinEpoch(original, kind: 0, need: 0) {
    } else {
      XCTFail("replaced name remained live")
    }
    if case .found(let pin) = table.reader.pinWithinEpoch(
      replacement, kind: TarwinKind.port, need: TarwinRights.read)
    {
      pin.drop { _ in XCTFail("the table still owns the object") }
    } else {
      XCTFail("replacement missing")
    }

    table.drain(lifecycle: &lifecycle)
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(lifecycle.events.contains(.retired))
  }

  func testTransferReportsAdmissionWithdrawalWithoutCloseRevocation() {
    let sourceStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let receiverStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var source = RevokingHandleTable(storage: sourceStorage, salt: 0x41, process: 81)!
    var receiver = RevokingHandleTable(storage: receiverStorage, salt: 0x42, process: 82)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      receiver.drain(lifecycle: &lifecycle)
      source.drain(lifecycle: &lifecycle)
      sourceStorage.deinitialize()
      sourceStorage.deallocate()
      receiverStorage.deinitialize()
      receiverStorage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    let rights = TarwinRights.transfer | TarwinRights.read
    guard let name = installedName(source.install(object, rights: rights))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)

    var received: UInt64 = 0
    [name].withUnsafeBufferPointer { names in
      let result = source.moveForChannel(names, lifecycle: &lifecycle) { grant in
        switch receiver.installMoved(grant) {
        case .installed(let installed): received = installed
        case .limit(let returned):
          returned.drop { _ in XCTFail("receiver unexpectedly owns the final reference") }
        }
      }
      XCTAssertEqual(result, .allowed)
    }
    XCTAssertNotEqual(received, 0)
    XCTAssertEqual(lifecycle.events, [.transferred(process: 81, name: name)])
    if case .invalidHandle = source.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    } else {
      XCTFail("transferred name remained live in the source")
    }
    if case .found(let pin) = receiver.reader.pinWithinEpoch(
      received, kind: TarwinKind.port, need: TarwinRights.read)
    {
      pin.drop { _ in XCTFail("receiver table still owns the object") }
    } else {
      XCTFail("receiver missing moved handle")
    }
  }

  func testCloseManyContinuesPastInvalidNamesAndRevokesEveryValidOne() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
    var table = RevokingHandleTable(storage: storage, salt: 0x61, process: 97)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    let rights = TarwinRights.duplicate | TarwinRights.read
    guard let first = installedName(table.install(object, rights: rights)),
      let second = installedName(table.duplicate(first, rights: TarwinRights.same))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)

    let allClosed = [first, 0, second].withUnsafeBufferPointer { names in
      table.closeMany(names, lifecycle: &lifecycle)
    }
    XCTAssertFalse(allClosed)
    XCTAssertEqual(table.count, 0)
    XCTAssertEqual(lifecycle.events, [
      .closed(process: 97, name: first, processExit: false),
      .closed(process: 97, name: second, processExit: false),
      .retired,
      .lastHandle(koid: object.pointee.koid, kind: TarwinKind.port),
    ])
  }

  func testLaunchMoveIsAtomicBehindAdmissionAndUsesTransferWithdrawal() {
    let sourceStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let receiverStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var source = RevokingHandleTable(storage: sourceStorage, salt: 0x62, process: 98)!
    var receiver = RevokingHandleTable(storage: receiverStorage, salt: 0x63, process: 99)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      receiver.drain(lifecycle: &lifecycle)
      source.drain(lifecycle: &lifecycle)
      sourceStorage.deinitialize()
      sourceStorage.deallocate()
      receiverStorage.deinitialize()
      receiverStorage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    let rights = TarwinRights.transfer | TarwinRights.read
    guard let name = installedName(source.install(object, rights: rights))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)

    var moved = false
    [name].withUnsafeBufferPointer { names in
      XCTAssertEqual(
        source.moveForLaunch(names, lifecycle: &lifecycle, admit: { false }) { _, grant in
          moved = true
          grant.drop { _ in }
        },
        .accessDenied)
    }
    XCTAssertFalse(moved)
    XCTAssertTrue(lifecycle.events.isEmpty)
    if case .found(let pin) = source.reader.pinWithinEpoch(name, kind: 0, need: 0) {
      pin.drop { _ in XCTFail("source table still owns the object") }
    } else {
      XCTFail("refused launch move consumed the handle")
    }

    var received: UInt64 = 0
    [name].withUnsafeBufferPointer { names in
      XCTAssertEqual(
        source.moveForLaunch(names, lifecycle: &lifecycle) { index, grant in
          XCTAssertEqual(index, 0)
          switch receiver.installMoved(grant) {
          case .installed(let installed): received = installed
          case .limit(let returned): returned.drop { _ in }
          }
        },
        .allowed)
    }
    XCTAssertNotEqual(received, 0)
    XCTAssertEqual(lifecycle.events, [.transferred(process: 98, name: name)])
  }

  func testKernelTakeRevalidatesTheExactObjectAndUsesTransferWithdrawal() {
    let sourceStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let receiverStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var source = RevokingHandleTable(storage: sourceStorage, salt: 0x64, process: 100)!
    var receiver = RevokingHandleTable(storage: receiverStorage, salt: 0x65, process: 101)!
    let ids = KoidSource()
    let object = testObject(ids)
    let other = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      receiver.drain(lifecycle: &lifecycle)
      source.drain(lifecycle: &lifecycle)
      sourceStorage.deinitialize()
      sourceStorage.deallocate()
      receiverStorage.deinitialize()
      receiverStorage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
      other.deinitialize(count: 1)
      other.deallocate()
    }

    // Kernel authority rather than the Transfer right authorizes this move:
    // the exact object and needed rights are what the single-name edge proves.
    guard let name = installedName(source.install(object, rights: TarwinRights.read))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)

    if let unexpected = source.takeForKernel(
      name, object: other, need: TarwinRights.read, lifecycle: &lifecycle)
    {
      unexpected.drop { _ in XCTFail("wrong-object take retired the object") }
      XCTFail("take accepted a different object")
    }
    if let unexpected = source.takeForKernel(
      name, object: object, need: TarwinRights.write, lifecycle: &lifecycle)
    {
      unexpected.drop { _ in XCTFail("weak-rights take retired the object") }
      XCTFail("take accepted missing rights")
    }
    XCTAssertTrue(lifecycle.events.isEmpty)
    if case .found(let pin) = source.reader.pinWithinEpoch(name, kind: 0, need: 0) {
      pin.drop { _ in XCTFail("source table still owns the object") }
    } else {
      XCTFail("refused kernel take consumed the handle")
    }

    guard let grant = source.takeForKernel(
      name, object: object, need: TarwinRights.read, lifecycle: &lifecycle)
    else { return XCTFail("kernel take") }
    XCTAssertEqual(lifecycle.events, [.transferred(process: 100, name: name)])
    if case .invalidHandle = source.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    } else {
      XCTFail("kernel-taken name remained live in the source")
    }
    switch receiver.installMoved(grant) {
    case .installed:
      break
    case .limit(let returned):
      returned.drop { _ in XCTFail("receiver unexpectedly owns the final reference") }
      XCTFail("receiver refused moved grant")
    }
  }

  func testProcessDrainUsesCloseRevocationForEveryLiveNameAndReportsLastHandleOnce() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
    var table = RevokingHandleTable(storage: storage, salt: 0x51, process: 91)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = RecordingLifecycle()
    defer {
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    let rights = TarwinRights.duplicate | TarwinRights.read
    guard let first = installedName(table.install(object, rights: rights))
    else { return XCTFail("install") }
    XCTAssertEqual(object.pointee.release(), .stillLive)
    guard let second = installedName(table.duplicate(first, rights: TarwinRights.same))
    else { return XCTFail("duplicate") }

    table.drain(lifecycle: &lifecycle)
    let closes = lifecycle.events.compactMap { event -> RecordingLifecycle.Event? in
      if case .closed = event { return event }
      return nil
    }
    XCTAssertEqual(closes.count, 2)
    XCTAssertTrue(lifecycle.events.contains(.closed(process: 91, name: first, processExit: true)))
    XCTAssertTrue(lifecycle.events.contains(.closed(process: 91, name: second, processExit: true)))
    XCTAssertEqual(
      lifecycle.events.filter { if case .retired = $0 { return true }; return false }.count, 1)
    XCTAssertEqual(
      lifecycle.events.filter { if case .lastHandle = $0 { return true }; return false }.count, 1)
  }

  /// Batch close revocation is exact per valid handle even with a nearly full
  /// process table. The lifecycle edge is counted rather than recorded here so
  /// the repeated measurement itself performs no unbounded test allocation;
  /// behaviour is still checked on every close batch.
  func testCloseManyRevocationBenchmarkAtScale() {
    let capacity = 4096
    let batchCount = 64
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = RevokingHandleTable(storage: storage, salt: 0x64, process: 100)!
    let ids = KoidSource()
    let object = testObject(ids)
    var lifecycle = CountingLifecycle()
    var drained = false
    defer {
      if !drained { table.drain(lifecycle: &lifecycle) }
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for index in 0..<capacity {
      guard let name = installedName(table.install(object, rights: TarwinRights.defaultCreated))
      else { return XCTFail("closeMany revocation benchmark table filled early at \(index)") }
      names.append(name)
    }
    XCTAssertEqual(object.pointee.release(), .stillLive)
    var batch = Array(names.prefix(batchCount))

    measureKernelOperations {
      for _ in 0..<128 {
        let closesBefore = lifecycle.closes
        XCTAssertTrue(batch.withUnsafeBufferPointer { closing in
          table.closeMany(closing, lifecycle: &lifecycle)
        })
        XCTAssertEqual(lifecycle.closes - closesBefore, batchCount)
        XCTAssertEqual(table.freeCount, batchCount)
        for index in 0..<batchCount {
          guard let name = installedName(table.install(object, rights: TarwinRights.defaultCreated))
          else { return XCTFail("closeMany revocation benchmark repopulation failed") }
          names[index] = name
          batch[index] = name
        }
      }
    }
    XCTAssertEqual(lifecycle.retirements, 0)
    XCTAssertEqual(lifecycle.lastHandles, 0)

    table.drain(lifecycle: &lifecycle)
    drained = true
    XCTAssertEqual(lifecycle.retirements, 1)
    XCTAssertEqual(lifecycle.lastHandles, 1)
  }
}
