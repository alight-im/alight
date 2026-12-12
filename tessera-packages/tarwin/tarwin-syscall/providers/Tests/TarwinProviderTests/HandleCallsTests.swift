import XCTest
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

private final class Lifecycle: HandleRetirement {
  var invalidated: [UInt64] = []
  var replacements: [HandleReplacementPublication] = []
  var lastClosed: [UInt64] = []
  var lastClosedKinds: [UInt32] = []
  func retire(_: UnsafePointer<ObjectHeader>) {}
  func invalidate(_ name: UInt64) { invalidated.append(name) }
  func replaced(_ publication: HandleReplacementPublication) {
    replacements.append(publication)
    invalidate(publication.oldName)
  }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {
    lastClosed.append(koid)
    lastClosedKinds.append(kind)
  }
}

private final class HandleFixture: HandleCallContext {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x1000, alignment: 1)
  var userRange: Range<UInt64> {
    let base = UInt64(UInt(bitPattern: memory.baseAddress!))
    return base..<(base + UInt64(memory.count))
  }
  var lifecycle = Lifecycle()
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var table: HandleTable
  let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)

  init?() {
    guard let table = HandleTable(storage: cells, salt: 9) else { return nil }
    self.table = table
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.job,
        maximumRights: TarwinRights.defaultCreated)!)
  }

  deinit {
    table.drain { _ in }
    _ = object.pointee.release()
    object.deinitialize(count: 1)
    object.deallocate()
    cells.deinitialize()
    cells.deallocate()
    memory.deallocate()
  }

  func installObject() -> UInt64 {
    guard case .installed(let name) = table.install(
      UnsafePointer(object), rights: TarwinRights.defaultCreated)
    else { fatalError("test table capacity") }
    return name
  }

  func readWords(from _: UInt64, into _: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  func writeBytes(to address: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    let base = userRange.lowerBound
    guard address >= base, address - base <= UInt64(memory.count - src.count) else { return false }
    let offset = Int(address - base)
    for i in src.indices { memory[offset + i] = src[i] }
    return true
  }
  func withWriter<R>(_ body: (inout HandleTable, inout Lifecycle) -> R) -> R {
    body(&table, &lifecycle)
  }
  func withRead<R>(_ body: (HandleReadView, inout Lifecycle) -> R) -> R {
    body(table.reader, &lifecycle)
  }
}

final class HandleCallsTests: XCTestCase {
  func testLastCloseableHandleNotificationFiresExactlyAtOneToZero() {
    let fixture = HandleFixture()!
    var calls = HandleCalls(context: fixture)
    let original = fixture.installObject()
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    let duplicate = invoke(TarwinCall.handleDuplicate, [original, UInt64.max])
    XCTAssertEqual(duplicate.status, 0)
    XCTAssertNotEqual(duplicate.first, original)
    XCTAssertEqual(fixture.object.pointee.handleReferenceCount, 2)

    XCTAssertEqual(invoke(TarwinCall.handleClose, [original]).status, 0)
    XCTAssertEqual(fixture.lifecycle.lastClosed, [])
    XCTAssertEqual(fixture.object.pointee.handleReferenceCount, 1)

    XCTAssertEqual(invoke(TarwinCall.handleClose, [duplicate.first]).status, 0)
    XCTAssertEqual(fixture.lifecycle.invalidated, [original, duplicate.first])
    XCTAssertEqual(fixture.lifecycle.lastClosed, [fixture.object.pointee.koid])
    XCTAssertEqual(fixture.lifecycle.lastClosedKinds, [TarwinKind.job])
    XCTAssertEqual(fixture.object.pointee.handleReferenceCount, 0)

    XCTAssertEqual(invoke(TarwinCall.handleClose, [duplicate.first]).code, 2)
    XCTAssertEqual(fixture.lifecycle.lastClosed.count, 1, "the one-to-zero transition is not repeated")
  }

  /// Handle.replace: one atomic step gives a new name with reduced rights
  /// and ends the old name, without the object ever being unreferenced.
  func testReplaceReducesRightsAndInvalidatesTheOldName() {
    let fixture = HandleFixture()!
    var calls = HandleCalls(context: fixture)
    let original = fixture.installObject()
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
    }
    let reduced = TarwinRights.wait | TarwinRights.duplicate
    let replaced = invoke(TarwinCall.handleReplace, [original, reduced])
    XCTAssertEqual(replaced.status, 0)
    XCTAssertNotEqual(replaced.first, original)
    XCTAssertEqual(fixture.object.pointee.handleReferenceCount, 1)
    XCTAssertEqual(fixture.lifecycle.invalidated, [original])
    XCTAssertEqual(fixture.lifecycle.replacements, [
      HandleReplacementPublication(
        oldName: original, replacementName: replaced.first,
        sourceRights: TarwinRights.defaultCreated, replacementRights: reduced)
    ])
    XCTAssertEqual(fixture.lifecycle.lastClosed, [], "the object never lost its last handle")
    // The old name is dead for every call.
    XCTAssertEqual(invoke(TarwinCall.handleClose, [original]).code, 2)
    XCTAssertEqual(invoke(TarwinCall.handleReplace, [original, reduced]).code, 2)
    XCTAssertEqual(invoke(TarwinCall.handleDuplicate, [original, UInt64.max]).code, 2)

    // Rights only shrink: asking for one the handle no longer has is refused
    // and leaves the handle as it was.
    let wider = reduced | TarwinRights.write
    XCTAssertEqual(invoke(TarwinCall.handleReplace, [replaced.first, wider]).code, 4)
    XCTAssertEqual(invoke(TarwinCall.handleDuplicate, [replaced.first, wider]).code, 4)
    // "The same rights as the source" is valid only when duplicating, and
    // bits outside the object model are malformed wire input. Neither shape
    // reaches the table or perturbs the live handle.
    XCTAssertEqual(invoke(TarwinCall.handleReplace, [replaced.first, UInt64.max]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.handleDuplicate, [replaced.first, UInt64(1) << 32]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.handleReplace, [replaced.first, UInt64(1) << 32]).code, 1)
    XCTAssertEqual(fixture.lifecycle.invalidated, [original])
    let same = invoke(TarwinCall.handleReplace, [replaced.first, reduced])
    XCTAssertEqual(same.status, 0)
    XCTAssertNotEqual(same.first, replaced.first)
    XCTAssertEqual(invoke(TarwinCall.handleReplace, [same.first]).code, 1)

    // Replacing does not need a free slot: a full table can still narrow.
    var extra: [UInt64] = []
    while fixture.table.freeCount > 0 { extra.append(fixture.installObject()) }
    let full = invoke(TarwinCall.handleReplace, [same.first, TarwinRights.wait])
    XCTAssertEqual(full.status, 0)
    XCTAssertEqual(fixture.object.pointee.handleReferenceCount, UInt64(extra.count) + 1)

    XCTAssertEqual(invoke(TarwinCall.handleClose, [full.first]).status, 0)
    for name in extra { XCTAssertEqual(invoke(TarwinCall.handleClose, [name]).status, 0) }
    XCTAssertEqual(fixture.lifecycle.lastClosed, [fixture.object.pointee.koid])
  }

  func testHandleInfoSerializesExactWireRecordAtUnalignedAddress() {
    let fixture = HandleFixture()!
    var calls = HandleCalls(context: fixture)
    let name = fixture.installObject()
    for i in fixture.memory.indices { fixture.memory[i] = 0xa5 }
    let output = fixture.userRange.lowerBound + 13
    let result = [name, output].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.handleInfo, words: $0)
    }
    XCTAssertEqual(result.status, 0)

    let base = Int(output - fixture.userRange.lowerBound)
    func word(_ offset: Int) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<8 { value |= UInt64(fixture.memory[offset + i]) << UInt64(i * 8) }
      return value
    }
    XCTAssertEqual(word(base), UInt64(TarwinKind.job))
    XCTAssertEqual(word(base + 8), TarwinRights.defaultCreated)
    XCTAssertEqual(word(base + 16), fixture.object.pointee.koid)
    XCTAssertEqual(word(base + 24), 0)
    XCTAssertEqual(fixture.memory[base - 1], 0xa5)
    XCTAssertEqual(fixture.memory[base + 32], 0xa5)

    let overrun = [name, fixture.userRange.upperBound - 31].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.handleInfo, words: $0)
    }
    XCTAssertEqual(overrun.code, 1)
    let missing = [UInt64(0), output].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.handleInfo, words: $0)
    }
    XCTAssertEqual(missing.code, 2)
  }
}

