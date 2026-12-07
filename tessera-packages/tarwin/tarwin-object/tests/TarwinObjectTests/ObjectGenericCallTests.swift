import XCTest
@testable import TarwinObject

private func genericCallObject(
  _ source: borrowing KoidSource, kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated
) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: ObjectHeader(
    source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return pointer
}

private func installedGenericCallHandle(_ result: HandleMutation) -> UInt64 {
  if case .installed(let name) = result { return name }
  XCTFail("expected installed handle")
  return 0
}

final class ObjectGenericCallTests: XCTestCase {
  private func withTableAndObject(
    kind: UInt32,
    rights: UInt64,
    _ body: (inout HandleTable, UnsafeMutablePointer<ObjectHeader>, UInt64) -> Void
  ) {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0x5c)!
    let object = genericCallObject(KoidSource(), kind: kind)
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
      object.deinitialize(count: 1)
      object.deallocate()
    }
    let name = installedGenericCallHandle(table.install(object, rights: rights))
    XCTAssertEqual(object.pointee.release(), .stillLive)
    body(&table, object, name)
  }

  func testSetNameRequiresSetPropertyValidatesInputAndPublishesAtomically() {
    withTableAndObject(
      kind: TarwinKind.port,
      rights: TarwinRights.defaultCreated & ~TarwinRights.setProperty
    ) { table, object, name in
      Array("denied".utf8).withUnsafeBytes { bytes in
        XCTAssertEqual(
          ObjectGenericCalls.setName(in: table.reader, name: name, bytes: bytes, retire: { _ in }),
          .accessDenied)
      }
      var output = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(output.withUnsafeMutableBytes {
        object.pointee.copyDiagnosticName(into: $0)
      }, 0)
    }

    withTableAndObject(kind: TarwinKind.port, rights: TarwinRights.defaultCreated) {
      table, object, name in
      Array("first".utf8).withUnsafeBytes { bytes in
        XCTAssertEqual(
          ObjectGenericCalls.setName(in: table.reader, name: name, bytes: bytes, retire: { _ in }),
          .published)
      }
      let malformed: [UInt8] = [0xed, 0xa0, 0x80]
      malformed.withUnsafeBytes { bytes in
        XCTAssertEqual(
          ObjectGenericCalls.setName(in: table.reader, name: name, bytes: bytes, retire: { _ in }),
          .invalidArgument)
      }
      var output = [UInt8](repeating: 0, count: 64)
      let length = output.withUnsafeMutableBytes {
        object.pointee.copyDiagnosticName(into: $0)
      }
      XCTAssertEqual(length, 5)
      XCTAssertEqual(Array(output.prefix(5)), Array("first".utf8))

      XCTAssertTrue(table.close(name, retire: { _ in }))
      Array("stale".utf8).withUnsafeBytes { bytes in
        XCTAssertEqual(
          ObjectGenericCalls.setName(in: table.reader, name: name, bytes: bytes, retire: { _ in }),
          .invalidHandle)
      }
    }
  }

  func testSignalAdmissionIsTypeThenRightsThenMaskAndPublicationKeepsPinLive() {
    withTableAndObject(kind: TarwinKind.port, rights: 0) { table, _, name in
      let outcome = ObjectGenericCalls.signal(
        in: table.reader, name: name, set: TarwinSignal.signaled, clear: 0,
        retire: { _ in }
      ) { _ -> UInt32 in
        XCTFail("wrong-type object reached publication")
        return 0
      }
      guard case .wrongType = outcome else { return XCTFail("wrong type was not distinguished") }
    }

    withTableAndObject(
      kind: TarwinKind.event,
      rights: TarwinRights.defaultCreated & ~TarwinRights.signal
    ) { table, _, name in
      let outcome = ObjectGenericCalls.signal(
        in: table.reader, name: name, set: TarwinSignal.signaled, clear: 0,
        retire: { _ in }
      ) { _ -> UInt32 in
        XCTFail("unauthorized signal reached publication")
        return 0
      }
      guard case .accessDenied = outcome else { return XCTFail("missing Signal was not distinguished") }
    }

    withTableAndObject(kind: TarwinKind.event, rights: TarwinRights.defaultCreated) {
      table, object, name in
      var publications = 0
      let invalid = ObjectGenericCalls.signal(
        in: table.reader, name: name, set: TarwinSignal.peerClosed, clear: 0,
        retire: { _ in }
      ) { _ -> UInt32 in
        publications += 1
        return 0
      }
      guard case .invalidArgument = invalid else { return XCTFail("foreign signal mask admitted") }
      XCTAssertEqual(publications, 0)

      let outcome = ObjectGenericCalls.signal(
        in: table.reader, name: name,
        set: TarwinSignal.signaled | TarwinSignal.user0, clear: TarwinSignal.userMask,
        retire: { _ in }
      ) { header -> UInt32 in
        publications += 1
        XCTAssertEqual(header, UnsafePointer(object))
        XCTAssertTrue(header.pointee.retainIfLive())
        XCTAssertEqual(header.pointee.release(), .stillLive)
        return 0x5151
      }
      guard case .admitted(let token) = outcome else { return XCTFail("valid signal not admitted") }
      XCTAssertEqual(token, 0x5151)
      XCTAssertEqual(publications, 1)
    }
  }

  func testInfoRequiresInspectAndTopicMatchBeforeObjectWrite() {
    withTableAndObject(
      kind: TarwinKind.process,
      rights: TarwinRights.defaultCreated & ~TarwinRights.inspect
    ) { table, _, name in
      var output = [UInt8](repeating: 0, count: 96)
      let outcome = output.withUnsafeMutableBytes { buffer in
        ObjectGenericCalls.info(
          in: table.reader, name: name, topic: TarwinKind.process, version: 1,
          output: buffer, retire: { _ in }
        ) { _, _, _ in
          XCTFail("uninspectable object reached topic writer")
          return .written(0)
        }
      }
      guard case .accessDenied = outcome else { return XCTFail("missing Inspect was not distinguished") }
    }

    withTableAndObject(kind: TarwinKind.process, rights: TarwinRights.defaultCreated) {
      table, object, name in
      var output = [UInt8](repeating: 0xaa, count: 96)
      var writes = 0
      let wrongTopic = output.withUnsafeMutableBytes { buffer in
        ObjectGenericCalls.info(
          in: table.reader, name: name, topic: TarwinKind.job, version: 1,
          output: buffer, retire: { _ in }
        ) { _, _, _ in
          writes += 1
          return .written(0)
        }
      }
      guard case .invalidTopic = wrongTopic else { return XCTFail("foreign topic admitted") }
      XCTAssertEqual(writes, 0)

      let small = output.withUnsafeMutableBytes { buffer in
        ObjectGenericCalls.info(
          in: table.reader, name: name, topic: TarwinKind.process, version: 1,
          output: buffer, retire: { _ in }
        ) { header, version, _ in
          writes += 1
          XCTAssertEqual(header, UnsafePointer(object))
          XCTAssertEqual(version, 1)
          return .bufferTooSmall(96)
        }
      }
      guard case .bufferTooSmall(let required) = small else {
        return XCTFail("short output did not carry required size")
      }
      XCTAssertEqual(required, 96)
      XCTAssertEqual(output, [UInt8](repeating: 0xaa, count: 96))

      let written = output.withUnsafeMutableBytes { buffer in
        ObjectGenericCalls.info(
          in: table.reader, name: name, topic: TarwinKind.process, version: 1,
          output: buffer, retire: { _ in }
        ) { _, _, destination in
          destination[0] = 7
          return .written(96)
        }
      }
      guard case .written(let bytes) = written else { return XCTFail("topic write was not admitted") }
      XCTAssertEqual(bytes, 96)
      XCTAssertEqual(output[0], 7)
    }
  }

  func testWaitAdmissionSeparatesRightsVocabularyAndSynchronousZeroMask() {
    withTableAndObject(
      kind: TarwinKind.event,
      rights: TarwinRights.defaultCreated & ~TarwinRights.wait
    ) { table, _, name in
      let outcome = ObjectGenericCalls.waitAsync(
        in: table.reader, name: name, signals: TarwinSignal.signaled,
        retire: { _ in }
      ) { _ -> UInt32 in
        XCTFail("unauthorized wait reached object arm")
        return 0
      }
      guard case .accessDenied = outcome else { return XCTFail("missing Wait was not distinguished") }
    }

    withTableAndObject(kind: TarwinKind.event, rights: TarwinRights.defaultCreated) {
      table, object, name in
      let foreign = ObjectGenericCalls.waitAsync(
        in: table.reader, name: name, signals: TarwinSignal.readable,
        retire: { _ in }
      ) { _ -> UInt32 in
        XCTFail("foreign signal reached object arm")
        return 0
      }
      guard case .invalidArgument = foreign else { return XCTFail("foreign wait mask admitted") }

      let zeroBlocking = ObjectGenericCalls.waitBlocking(
        in: table.reader, name: name, signals: 0,
        retire: { _ in }
      ) { _ -> UInt32 in
        XCTFail("zero synchronous wait reached object arm")
        return 0
      }
      guard case .invalidArgument = zeroBlocking else {
        return XCTFail("zero synchronous wait admitted")
      }

      let zeroAsync = ObjectGenericCalls.waitAsync(
        in: table.reader, name: name, signals: 0,
        retire: { _ in }
      ) { header -> UInt32 in
        XCTAssertEqual(header, UnsafePointer(object))
        return 44
      }
      guard case .admitted(let token) = zeroAsync else {
        return XCTFail("zero asynchronous observer mask diverged from the vocabulary model")
      }
      XCTAssertEqual(token, 44)

      let blocking = ObjectGenericCalls.waitBlocking(
        in: table.reader, name: name, signals: TarwinSignal.signaled,
        retire: { _ in }
      ) { _ -> UInt32 in 45 }
      guard case .admitted(let blockingToken) = blocking else {
        return XCTFail("valid synchronous wait was not admitted")
      }
      XCTAssertEqual(blockingToken, 45)
    }
  }

  func testHandleInfoSurfaceWritesExactlyOnceWithoutRightsOrPartialPublication() {
    withTableAndObject(kind: TarwinKind.port, rights: 0) { table, object, name in
      var short = [UInt8](repeating: 0xa5, count: 31)
      let shortOutcome = short.withUnsafeMutableBytes {
        ObjectGenericCalls.handleInfo(in: table.reader, name: name, output: $0)
      }
      XCTAssertEqual(shortOutcome, .bufferTooSmall(32))
      XCTAssertEqual(short, [UInt8](repeating: 0xa5, count: 31))

      var output = [UInt8](repeating: 0xa5, count: 40)
      let outcome = output.withUnsafeMutableBytes {
        ObjectGenericCalls.handleInfo(in: table.reader, name: name, output: $0)
      }
      XCTAssertEqual(outcome, .written(32))
      func u32(_ offset: Int) -> UInt32 {
        UInt32(output[offset]) | UInt32(output[offset + 1]) << 8
          | UInt32(output[offset + 2]) << 16 | UInt32(output[offset + 3]) << 24
      }
      func u64(_ offset: Int) -> UInt64 {
        var value = UInt64(0)
        for index in 0..<8 { value |= UInt64(output[offset + index]) << UInt64(index * 8) }
        return value
      }
      XCTAssertEqual(u32(0), TarwinKind.port)
      XCTAssertEqual(u32(4), 0)
      XCTAssertEqual(u64(8), 0)
      XCTAssertEqual(u64(16), object.pointee.koid)
      XCTAssertEqual(u64(24), 0)
      XCTAssertEqual(Array(output[32..<40]), [UInt8](repeating: 0xa5, count: 8))

      XCTAssertTrue(table.close(name, retire: { _ in }))
      let stale = output.withUnsafeMutableBytes {
        ObjectGenericCalls.handleInfo(in: table.reader, name: name, output: $0)
      }
      XCTAssertEqual(stale, .invalidHandle)
    }
  }

  func testCloseManyContinuesPastInvalidEntriesAndReportsLastHandleExactlyOnce() {
    withTableAndObject(kind: TarwinKind.port, rights: TarwinRights.defaultCreated) {
      table, object, name in
      let duplicateResult = ObjectGenericCalls.duplicate(
        in: &table, name: name, rights: TarwinRights.same)
      guard case .installed(let duplicate) = duplicateResult else {
        return XCTFail("RIGHTS_SAME duplicate was not installed")
      }
      XCTAssertNotEqual(duplicate, name)

      var invalidated: [UInt64] = []
      var lastHandleKoids: [UInt64] = []
      var lastHandleKinds: [UInt32] = []
      let batch = [duplicate, 0, name]
      let outcome = batch.withUnsafeBufferPointer {
        ObjectGenericCalls.closeMany(
          in: &table, names: $0,
          invalidate: { invalidated.append($0) },
          retire: { _ in },
          lastHandle: { koid, kind in
            lastHandleKoids.append(koid)
            lastHandleKinds.append(kind)
          })
      }
      XCTAssertEqual(outcome, .invalidHandle)
      XCTAssertEqual(invalidated, [duplicate, name])
      XCTAssertEqual(lastHandleKoids, [object.pointee.koid])
      XCTAssertEqual(lastHandleKinds, [TarwinKind.port])
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
    }

    withTableAndObject(kind: TarwinKind.port, rights: TarwinRights.defaultCreated) {
      table, _, name in
      let allValid = [name]
      let outcome = allValid.withUnsafeBufferPointer {
        ObjectGenericCalls.closeMany(in: &table, names: $0, retire: { _ in })
      }
      XCTAssertEqual(outcome, .closedAll)
    }
  }

  func testDuplicateAndReplaceSurfaceKeepsDerivationAtomicAndNonAmplifying() {
    withTableAndObject(kind: TarwinKind.port, rights: TarwinRights.defaultCreated) {
      table, object, name in
      let amplified = ObjectGenericCalls.duplicate(
        in: &table, name: name, rights: TarwinRights.defaultCreated | (1 << 20))
      guard case .accessDenied = amplified else {
        return XCTFail("duplicate amplified beyond the source and object ceiling")
      }

      let duplicateResult = ObjectGenericCalls.duplicate(
        in: &table, name: name, rights: TarwinRights.same)
      guard case .installed(let duplicate) = duplicateResult else {
        return XCTFail("RIGHTS_SAME duplicate was not installed")
      }
      XCTAssertEqual(object.pointee.handleReferenceCount, 2)

      let sameReplace = ObjectGenericCalls.replace(
        in: &table, name: duplicate, rights: TarwinRights.same)
      guard case .accessDenied = sameReplace else {
        return XCTFail("RIGHTS_SAME was accepted outside duplicate")
      }

      let narrowedRights = TarwinRights.inspect | TarwinRights.wait
      let replacementResult = ObjectGenericCalls.replaceDetailed(
        in: &table, name: duplicate, rights: narrowedRights)
      guard case .replaced(let publication) = replacementResult else {
        return XCTFail("narrowing replacement was not installed")
      }
      let replacement = publication.replacementName
      XCTAssertNotEqual(replacement, duplicate)
      XCTAssertEqual(publication.oldName, duplicate)
      XCTAssertEqual(publication.sourceRights, TarwinRights.defaultCreated)
      XCTAssertEqual(publication.replacementRights, narrowedRights)
      XCTAssertEqual(
        publication.revokedRights,
        TarwinRights.defaultCreated & ~narrowedRights & TarwinRights.validMask)
      XCTAssertEqual(object.pointee.handleReferenceCount, 2)
      XCTAssertEqual(table.reader.infoWithinEpoch(duplicate), .invalidHandle)
      guard case .found(let info) = table.reader.infoWithinEpoch(replacement) else {
        return XCTFail("replacement was not inspectable")
      }
      XCTAssertEqual(info.objectID, object.pointee.koid)
      XCTAssertEqual(info.rights, narrowedRights)
    }
  }

  func testGenericAdmissionBenchmarkAtHandleScale() {
    withTableAndObject(kind: TarwinKind.event, rights: TarwinRights.defaultCreated) {
      table, _, name in
      measureKernelOperations {
        var admitted = 0
        for _ in 0..<4096 {
          let outcome = ObjectGenericCalls.waitAsync(
            in: table.reader, name: name, signals: TarwinSignal.signaled,
            retire: { _ in }
          ) { _ -> UInt32 in 1 }
          if case .admitted = outcome { admitted += 1 }
        }
        XCTAssertEqual(admitted, 4096)
      }
    }
  }
}
