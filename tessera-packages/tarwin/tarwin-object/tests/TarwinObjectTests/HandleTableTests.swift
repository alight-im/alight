import Dispatch
import Synchronization
import XCTest

@testable import TarwinObject

private func object(_ source: borrowing KoidSource, kind: UInt32, rights: UInt64)
  -> UnsafeMutablePointer<ObjectHeader>
{
  let p = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  p.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return p
}

private func installed(_ result: HandleMutation) -> UInt64 {
  if case .installed(let name) = result { return name }
  XCTFail("expected installed handle")
  return 0
}

final class HandleTableTests: XCTestCase {
  /// A pinned reference minted into a capability is a handle of its own:
  /// it keeps the object open after the handle it came from is closed, in
  /// whichever table it is installed.
  func testAPinnedReferenceBecomesAHandleForAnotherTable() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let other = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0x11)!
    var receiver = HandleTable(storage: other, salt: 0x22)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 7)
    defer {
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
      other.deinitialize()
      other.deallocate()
    }
    let name = installed(table.install(port, rights: 6))
    XCTAssertEqual(port.pointee.release(), .stillLive)
    guard case .found(let pin) = table.reader.pinWithinEpoch(name, kind: 0, need: 0) else {
      return XCTFail("pin")
    }
    guard let minted = pin.mintingHandle(retire: { _ in XCTFail("retired") }) else {
      return XCTFail("mint")
    }
    XCTAssertEqual(minted.rights, 6)
    guard case .installed(let carried) = receiver.installMoved(minted) else {
      return XCTFail("install")
    }
    // The first handle goes; the object stays, open, for the second.
    XCTAssertTrue(table.close(name) { _ in XCTFail("the carried handle holds it") })
    guard case .found(let seen) = receiver.reader.pinWithinEpoch(carried, kind: TarwinKind.port, need: 6)
    else { return XCTFail("carried") }
    seen.drop { _ in XCTFail("still held") }
    var retired = 0
    let closed = receiver.closeDetailed(carried, invalidate: { _ in }, retire: { _ in retired += 1 })
    XCTAssertTrue(closed.closed)
    XCTAssertTrue(closed.lastHandle)
    XCTAssertEqual(retired, 1)
  }

  func testFullTableReplacementAndReferenceLifetime() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0xd3)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 7)
    defer {
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    let view = table.reader
    let name = installed(table.install(port, rights: 7))
    XCTAssertEqual(name, 0xd300_0000_0010_0000)
    let duplicate = installed(table.derive(name, rights: .max, duplicate: true))
    if case .limit = table.derive(name, rights: 7, duplicate: true) {
    } else {
      XCTFail("over quota")
    }
    if case .accessDenied = table.derive(name, rights: 8, duplicate: false) {
    } else {
      XCTFail("escalated")
    }
    if case .wrongType = view.pinWithinEpoch(name, kind: TarwinKind.thread, need: 1) {
    } else {
      XCTFail("wrong type")
    }
    if case .found(let pin) = view.pinWithinEpoch(name, kind: TarwinKind.port, need: 7) {
      XCTAssertEqual(port.pointee.release(), .stillLive)
      let narrow = installed(table.derive(name, rights: 4, duplicate: false))
      XCTAssertNotEqual(name, narrow)
      if case .invalidHandle = view.pinWithinEpoch(name, kind: 0, need: 0) {
      } else {
        XCTFail("stale")
      }
      if case .accessDenied = view.pinWithinEpoch(narrow, kind: 0, need: 2) {
      } else {
        XCTFail("rights")
      }
      if case .accessDenied = table.derive(narrow, rights: .max, duplicate: true) {
      } else {
        XCTFail("duplicate right")
      }
      XCTAssertTrue(table.close(duplicate) { _ in XCTFail("premature retirement") })
      table.drain { _ in XCTFail("pin must outlive table") }
      XCTAssertEqual(table.freeCount, 2)
      var retired = false
      pin.drop { p in
        XCTAssertEqual(p, UnsafePointer(port))
        retired = true
      }
      XCTAssertTrue(retired)
      XCTAssertFalse(port.pointee.retainIfLive())
    } else {
      XCTFail("pin missing")
    }
  }

  /// Replacement evidence is published only by the successful replacement
  /// edge and captures the masks exactly as they were substituted. Duplicate
  /// and refused derivation must not produce evidence because neither one
  /// invalidates the source generation.
  func testReplacementPublicationEvidenceIsExact() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
    var table = HandleTable(storage: storage, salt: 0x61)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 0xf)
    defer {
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    let sourceRights = TarwinRights.duplicate | TarwinRights.transfer
      | TarwinRights.read | TarwinRights.write
    let original = installed(table.install(port, rights: sourceRights))
    XCTAssertEqual(port.pointee.release(), .stillLive)

    var evidence: HandleReplacementPublication?
    var publications = 0
    if case .accessDenied = table.derive(
      original, rights: sourceRights | TarwinRights.map, duplicate: false,
      replacementPublished: {
        evidence = $0
        publications += 1
      })
    {} else {
      XCTFail("expanding replacement was accepted")
    }
    XCTAssertNil(evidence)
    XCTAssertEqual(publications, 0)

    _ = installed(table.derive(
      original, rights: TarwinRights.same, duplicate: true,
      replacementPublished: {
        evidence = $0
        publications += 1
      }))
    XCTAssertNil(evidence)
    XCTAssertEqual(publications, 0)

    let replacementRights = TarwinRights.read | TarwinRights.transfer
    let mutation = table.derive(
      original, rights: replacementRights, duplicate: false,
      replacementPublished: {
        evidence = $0
        publications += 1
      })
    guard case .installed(let replacement) = mutation else {
      return XCTFail("replacement was refused")
    }
    XCTAssertEqual(publications, 1)
    XCTAssertEqual(evidence, HandleReplacementPublication(
      oldName: original, replacementName: replacement,
      sourceRights: sourceRights, replacementRights: replacementRights))
    XCTAssertEqual(
      evidence?.revokedRights,
      TarwinRights.duplicate | TarwinRights.write)
    if case .invalidHandle = table.reader.pinWithinEpoch(original, kind: 0, need: 0) {
    } else {
      XCTFail("old replacement generation stayed live")
    }

    var retired = 0
    table.drain { _ in retired += 1 }
    XCTAssertEqual(retired, 1)
  }

  func testTransfersAreValidatedBeforeAnythingMoves() {
    let s = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let d = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var src = HandleTable(storage: s, salt: 8)!
    var dst = HandleTable(storage: d, salt: 9)!
    let ids = KoidSource()
    let port = object(ids, kind: TarwinKind.port, rights: 7)
    let presence = object(ids, kind: TarwinKind.presence, rights: 4)
    defer {
      src.drain { _ in XCTFail("caller still owns object") }
      dst.drain { _ in XCTFail("caller still owns object") }
      XCTAssertEqual(port.pointee.release(), .destroy)
      XCTAssertEqual(presence.pointee.release(), .destroy)
      port.deinitialize(count: 1)
      port.deallocate()
      presence.deinitialize(count: 1)
      presence.deallocate()
      s.deinitialize()
      s.deallocate()
      d.deinitialize()
      d.deallocate()
    }
    let a = installed(src.install(port, rights: 6))
    let b = installed(src.install(port, rights: 2))
    let p = installed(src.install(presence, rights: 4))
    for (batch, expected) in [
      ([a, p], HandleCheck.accessDenied), ([a, a], .invalidHandle), ([a, 0], .invalidHandle),
    ] {
      batch.withUnsafeBufferPointer { names in
        XCTAssertEqual(src.moveForChannel(names) { _ in XCTFail("partial move") }, expected)
      }
      XCTAssertEqual(src.freeCount, 1)
    }
    var names = [UInt64]()
    var closed = 0
    [a, b].withUnsafeBufferPointer { batch in
      XCTAssertEqual(
        src.moveForChannel(batch) { (g: consuming ObjectGrant) in
          switch dst.installMoved(g) {
          case .installed(let name): names.append(name)
          case .limit(let held):
            held.drop { _ in XCTFail("caller still owns object") }
            closed += 1
          }
        }, .allowed)
    }
    XCTAssertEqual(names.count, 1)
    XCTAssertEqual(closed, 1)
    XCTAssertEqual(src.freeCount, 3)
    XCTAssertFalse(src.close(a) { _ in XCTFail() })
    guard case .found(let pin) = dst.reader.pinWithinEpoch(names[0], kind: TarwinKind.port, need: 6)
    else { return XCTFail("rights lost") }
    XCTAssertEqual(pin.rights, 6)
    pin.drop { _ in XCTFail("table still owns object") }
  }

  func testMovedResourceHandleCannotBeForwardedAgain() {
    let sourceStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    let targetStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var source = HandleTable(storage: sourceStorage, salt: 31)!
    var target = HandleTable(storage: targetStorage, salt: 32)!
    let resource = object(
      KoidSource(), kind: TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    defer {
      source.drain { _ in XCTFail("creator reference remains") }
      target.drain { _ in XCTFail("creator reference remains") }
      XCTAssertEqual(resource.pointee.release(), .destroy)
      resource.deinitialize(count: 1)
      resource.deallocate()
      sourceStorage.deinitialize()
      sourceStorage.deallocate()
      targetStorage.deinitialize()
      targetStorage.deallocate()
    }
    func noRetire(_: UnsafePointer<ObjectHeader>) { XCTFail("creator reference remains") }

    let initial = installed(source.install(resource, rights: ResourceDirectory.maximumRights))
    guard case .found(let bootPin) = source.reader.pinWithinEpoch(
      initial, kind: TarwinKind.resource, need: TarwinRights.transfer)
    else { return XCTFail("boot resource cannot make its one service transfer") }
    XCTAssertEqual(bootPin.rights, ResourceDirectory.maximumRights)
    bootPin.drop(retire: noRetire)

    var movedName: UInt64 = 0
    [initial].withUnsafeBufferPointer { batch in
      XCTAssertEqual(
        source.moveForChannel(batch) { (grant: consuming ObjectGrant) in
          guard case .installed(let name) = target.installMoved(grant) else {
            return XCTFail("target had reserved capacity")
          }
          movedName = name
        }, .allowed)
    }
    XCTAssertNotEqual(movedName, 0)

    guard case .found(let servicePin) = target.reader.pinWithinEpoch(
      movedName, kind: TarwinKind.resource, need: TarwinRights.inspect)
    else { return XCTFail("service lost the resource's inspection capability") }
    XCTAssertEqual(servicePin.rights, TarwinRights.inspect)
    servicePin.drop(retire: noRetire)
    if case .accessDenied = target.reader.pinWithinEpoch(
      movedName, kind: TarwinKind.resource, need: TarwinRights.transfer)
    {} else {
      XCTFail("a service resource handle remained forwardable")
    }
    [movedName].withUnsafeBufferPointer { batch in
      XCTAssertEqual(
        target.moveForChannel(batch) { _ in XCTFail("resource authority forwarded") },
        .accessDenied)
    }
  }

  func testHostileRandomDerivationAndClosePreservesNamesRightsAndReferences() {
    final class Box {
      var state: UInt64 = 0x853c_49e6_748f_e9c5
      var allowRetire = false
      var premature: [UInt64] = []
      var retired: [UInt64] = []
      func random(_ bound: UInt64) -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return bound == 0 ? 0 : state % bound
      }
    }
    let box = Box()
    let cellCount = 7
    let objectCount = 5
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: cellCount)
    var table = HandleTable(storage: storage, salt: 0x5a)!
    let ids = KoidSource()
    var objects: [UnsafeMutablePointer<ObjectHeader>] = []
    var maximums: [UInt64] = []
    for i in 0..<objectCount {
      let maximum = UInt64(0x3ff) - UInt64(i * 17)
      maximums.append(maximum)
      objects.append(object(ids, kind: TarwinKind.port, rights: maximum))
    }
    var live: [UInt64: (object: Int, rights: UInt64)] = [:]
    var stale: [UInt64] = []

    func retire(_ header: UnsafePointer<ObjectHeader>) {
      let koid = header.pointee.koid
      if box.allowRetire { box.retired.append(koid) } else { box.premature.append(koid) }
    }
    func expectLookup(_ name: UInt64) {
      switch table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
      case .invalidHandle:
        XCTAssertNil(live[name], "live model handle missing from table")
      case .wrongType:
        XCTFail("kind-zero lookup cannot produce type failure")
      case .accessDenied:
        XCTFail("kind-zero lookup cannot produce rights failure")
      case .found(let grant):
        guard let model = live[name] else {
          grant.drop(retire: retire)
          XCTFail("stale handle revived")
          return
        }
        XCTAssertEqual(grant.header, UnsafePointer(objects[model.object]))
        XCTAssertEqual(grant.rights, model.rights)
        grant.drop(retire: retire)
      }
    }

    for step in 0..<1200 {
      let choice = box.random(100)
      if choice < 24 || live.isEmpty {
        let objectIndex = Int(box.random(UInt64(objectCount)))
        let requested = box.random(0x400)
        let rightsLegal = (requested & maximums[objectIndex]) == requested
        let hadFree = table.freeCount > 0
        let result = table.install(objects[objectIndex], rights: requested)
        if rightsLegal && hadFree {
          let name = installed(result)
          XCTAssertNil(live[name])
          live[name] = (objectIndex, requested)
        } else if !rightsLegal {
          if case .accessDenied = result {} else { XCTFail("install escaped maximum rights") }
        } else if case .limit = result {} else {
          XCTFail("install result inconsistent with table capacity")
        }
      } else if choice < 50 {
        let names = live.keys.sorted()
        let source = names[Int(box.random(UInt64(names.count)))]
        let model = live[source]!
        let requested = box.random(3) == 0 ? UInt64.max : box.random(0x400)
        let rights = requested == .max ? model.rights : requested
        let rightsLegal = (model.rights & 1) != 0
          && (requested == .max || (model.rights & requested) == requested)
        let hadFree = table.freeCount > 0
        let result = table.derive(source, rights: requested, duplicate: true)
        if !rightsLegal {
          if case .accessDenied = result {} else { XCTFail("duplicate expanded rights") }
        } else if !hadFree {
          if case .limit = result {} else { XCTFail("duplicate beat table capacity") }
        } else {
          let name = installed(result)
          XCTAssertNil(live[name])
          live[name] = (model.object, rights)
        }
      } else if choice < 72 {
        let names = live.keys.sorted()
        let source = names[Int(box.random(UInt64(names.count)))]
        let model = live[source]!
        let requested = box.random(0x400)
        let subset = (model.rights & requested) == requested
        let result = table.derive(source, rights: requested, duplicate: false)
        if !subset || requested == .max {
          if case .accessDenied = result {} else { XCTFail("replace expanded rights") }
        } else {
          let replacement = installed(result)
          XCTAssertNotEqual(source, replacement)
          live.removeValue(forKey: source)
          stale.append(source)
          XCTAssertNil(live[replacement])
          live[replacement] = (model.object, requested)
        }
      } else if choice < 90 {
        let names = live.keys.sorted()
        let victim = names[Int(box.random(UInt64(names.count)))]
        XCTAssertTrue(table.close(victim, retire: retire))
        live.removeValue(forKey: victim)
        stale.append(victim)
        XCTAssertFalse(table.close(victim, retire: retire))
      } else {
        let victim = stale.isEmpty
          ? UInt64(box.random(1 << 40))
          : stale[Int(box.random(UInt64(stale.count)))]
        XCTAssertFalse(table.close(victim, retire: retire))
      }
      XCTAssertEqual(table.count, live.count, "count diverged at step \(step)")
      XCTAssertEqual(table.freeCount, cellCount - live.count, "free count diverged at step \(step)")
      for name in live.keys {
        XCTAssertTrue(table.contains(name))
        expectLookup(name)
      }
      if step % 37 == 0 {
        for name in stale.suffix(8) {
          if case .invalidHandle = table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
          } else {
            XCTFail("stale handle resolved")
          }
        }
      }
    }
    table.drain(retire: retire)
    XCTAssertTrue(box.premature.isEmpty, "objects retired while creator references remain")
    box.allowRetire = true
    for p in objects {
      XCTAssertEqual(p.pointee.release(), .destroy)
      retire(UnsafePointer(p))
    }
    XCTAssertEqual(box.retired.count, objectCount)
    for p in objects {
      p.deinitialize(count: 1)
      p.deallocate()
    }
    storage.deinitialize()
    storage.deallocate()
  }

  func testCloseInvalidatesBeforeDroppingFinalObjectReference() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 23)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 0xff)
    defer {
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    let name = installed(table.install(port, rights: 0xff))
    XCTAssertEqual(port.pointee.release(), .stillLive, "the table holds the final reference")
    var invalidated: [UInt64] = []
    var retireSawInvalidation = false
    let outcome = table.closeDetailed(
      name,
      invalidate: { invalidated.append($0) },
      retire: { header in
        XCTAssertEqual(header, UnsafePointer(port))
        retireSawInvalidation = invalidated == [name]
      })
    XCTAssertTrue(outcome.closed)
    XCTAssertTrue(outcome.lastHandle)
    XCTAssertEqual(invalidated, [name])
    XCTAssertTrue(
      retireSawInvalidation,
      "cancellation of in-flight operations must be visible before final object retirement")
  }

  func testHandleCapabilityCountSurvivesTransferAndEndsOnlyOnFinalClose() {
    let sourceStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let targetStorage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var source = HandleTable(storage: sourceStorage, salt: 21)!
    var target = HandleTable(storage: targetStorage, salt: 22)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 0xff)
    defer {
      source.drain { _ in XCTFail("creator reference remains") }
      target.drain { _ in XCTFail("creator reference remains") }
      XCTAssertEqual(port.pointee.handleReferenceCount, 0)
      XCTAssertTrue(port.pointee.release() == .destroy)
      port.deinitialize(count: 1)
      port.deallocate()
      sourceStorage.deinitialize()
      sourceStorage.deallocate()
      targetStorage.deinitialize()
      targetStorage.deallocate()
    }
    func noRetire(_: UnsafePointer<ObjectHeader>) { XCTFail("creator reference remains") }

    let original = installed(source.install(port, rights: 0xff))
    XCTAssertEqual(port.pointee.handleReferenceCount, 1)
    let duplicate = installed(source.derive(original, rights: .max, duplicate: true))
    XCTAssertEqual(port.pointee.handleReferenceCount, 2)
    let firstClose = source.closeDetailed(original, retire: noRetire)
    XCTAssertTrue(firstClose.closed)
    XCTAssertFalse(firstClose.lastHandle)
    XCTAssertEqual(port.pointee.handleReferenceCount, 1)

    var movedName: UInt64 = 0
    [duplicate].withUnsafeBufferPointer { batch in
      XCTAssertEqual(
        source.moveForChannel(batch) { (grant: consuming ObjectGrant) in
          XCTAssertEqual(port.pointee.handleReferenceCount, 1, "an in-transit handle still counts")
          guard case .installed(let name) = target.installMoved(grant) else {
            return XCTFail("target had reserved capacity")
          }
          movedName = name
        }, .allowed)
    }
    XCTAssertNotEqual(movedName, 0)
    XCTAssertEqual(port.pointee.handleReferenceCount, 1)
    let finalClose = target.closeDetailed(movedName, retire: noRetire)
    XCTAssertTrue(finalClose.closed)
    XCTAssertTrue(finalClose.lastHandle)
    XCTAssertEqual(finalClose.koid, port.pointee.koid)
    XCTAssertEqual(finalClose.kind, TarwinKind.port)
    XCTAssertEqual(port.pointee.handleReferenceCount, 0)

    let replaceable = installed(source.install(port, rights: 0xfe))
    XCTAssertEqual(port.pointee.handleReferenceCount, 1)
    let replacement = installed(source.derive(replaceable, rights: 2, duplicate: false))
    XCTAssertEqual(port.pointee.handleReferenceCount, 1, "replacement is one capability, not close plus create")
    var droppedInTransit = false
    [replacement].withUnsafeBufferPointer { batch in
      XCTAssertEqual(
        source.moveForChannel(batch) { (grant: consuming ObjectGrant) in
          droppedInTransit = grant.drop(retire: noRetire)
        }, .allowed)
    }
    XCTAssertTrue(droppedInTransit, "dropping an in-transit capability is its final close")
    XCTAssertEqual(port.pointee.handleReferenceCount, 0)
  }

  func testDrainVisitsExactlyLiveHandlesAfterSparseChurn() {
    let capacity = 256
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x44)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 0xff)
    defer {
      XCTAssertEqual(port.pointee.release(), .destroy)
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var live: [UInt64] = []
    for _ in 0..<37 {
      live.append(installed(table.install(port, rights: 0xff)))
    }
    // Remove heads, tails and interior live-list nodes in an order that would
    // corrupt a one-sided or stale link. Replacements additionally exercise
    // remove+publish of the same slot while the table still has free slots.
    for victim in [live[0], live[10], live[36], live[11], live[1]] {
      XCTAssertTrue(table.close(victim) { _ in XCTFail("creator reference remains") })
      live.removeAll { $0 == victim }
    }
    for index in [0, 7, live.count - 1] {
      let replacement = installed(table.derive(live[index], rights: 0xfe, duplicate: false))
      XCTAssertNotEqual(replacement, live[index])
      live[index] = replacement
    }

    var invalidated: [UInt64] = []
    var lastHandleReports = 0
    table.drainDetailed(
      invalidate: { invalidated.append($0) },
      retire: { _ in XCTFail("creator reference remains") },
      lastHandle: { koid, kind in
        XCTAssertEqual(koid, port.pointee.koid)
        XCTAssertEqual(kind, TarwinKind.port)
        lastHandleReports += 1
      })
    XCTAssertEqual(Set(invalidated), Set(live))
    XCTAssertEqual(invalidated.count, live.count)
    XCTAssertEqual(lastHandleReports, 1)
    XCTAssertEqual(table.count, 0)
    XCTAssertEqual(table.freeCount, capacity)
    XCTAssertEqual(port.pointee.handleReferenceCount, 0)
  }


  func testDuplicateOfBorrowedHandlePreservesBorrowingAndPermanence() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0x61)!
    let port = object(KoidSource(), kind: TarwinKind.port, rights: 0xff)
    defer {
      XCTAssertEqual(port.pointee.release(), .destroy)
      port.deinitialize(count: 1)
      port.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    let original = installed(table.installBorrowed(port, rights: 0xff))
    let duplicate = installed(table.derive(original, rights: .max, duplicate: true))
    XCTAssertNotEqual(original, duplicate)
    XCTAssertEqual(port.pointee.handleReferenceCount, 0)
    XCTAssertFalse(table.close(original) { _ in XCTFail("creator reference remains") })
    XCTAssertFalse(table.close(duplicate) { _ in XCTFail("creator reference remains") })
    var invalidated: [UInt64] = []
    table.drainDetailed(
      invalidate: { invalidated.append($0) },
      retire: { _ in XCTFail("creator reference remains") },
      lastHandle: { _, _ in XCTFail("borrowed handles are not closeable capabilities") })
    XCTAssertEqual(Set(invalidated), [original, duplicate])
    XCTAssertEqual(port.pointee.handleReferenceCount, 0)
  }

}
