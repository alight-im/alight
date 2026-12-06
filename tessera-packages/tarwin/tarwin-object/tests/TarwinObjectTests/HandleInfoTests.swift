import XCTest
@testable import TarwinObject

private func makeInfoObject(_ rights: UInt64 = TarwinRights.defaultCreated)
  -> UnsafeMutablePointer<ObjectHeader>
{
  let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  object.initialize(
    to: ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: TarwinKind.eventPair, maximumRights: rights)!)
  return object
}

private func littleEndian(_ value: UInt64, bytes: Int) -> [UInt8] {
  var encoded: [UInt8] = []
  for i in 0..<bytes { encoded.append(UInt8(truncatingIfNeeded: value >> UInt64(i * 8))) }
  return encoded
}

final class HandleInfoTests: XCTestCase {
  func testInfoCopiesExactMetadataWithoutTypeOrRightsAdmission() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0x49)!
    let object = makeInfoObject()
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    let rights = TarwinRights.write | TarwinRights.manage
    guard case .installed(let name) = table.install(UnsafePointer(object), rights: rights)
    else { return XCTFail("handle installation failed") }

    switch table.reader.infoWithinEpoch(name) {
    case .found(let info):
      XCTAssertEqual(
        info, ObjectHandleInfo(kind: TarwinKind.eventPair, rights: rights, objectID: object.pointee.koid))
    case .invalidHandle:
      XCTFail("a live handle did not produce information")
    }
  }

  func testInfoRejectsZeroWrongSaltAndStaleGenerationAfterSlotReuse() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x4a)!
    let object = makeInfoObject()
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let first) = table.install(
      UnsafePointer(object), rights: TarwinRights.read)
    else { return XCTFail("first installation failed") }
    XCTAssertEqual(table.reader.infoWithinEpoch(0), .invalidHandle)
    XCTAssertEqual(table.reader.infoWithinEpoch(first ^ (1 << 56)), .invalidHandle)
    XCTAssertTrue(table.close(first) { _ in })
    XCTAssertEqual(table.reader.infoWithinEpoch(first), .invalidHandle)

    guard case .installed(let reused) = table.install(
      UnsafePointer(object), rights: TarwinRights.write)
    else { return XCTFail("slot reuse failed") }
    XCTAssertEqual(handleIndex(reused), handleIndex(first))
    XCTAssertNotEqual(reused, first)
    XCTAssertEqual(table.reader.infoWithinEpoch(first), .invalidHandle)
    guard case .found(let info) = table.reader.infoWithinEpoch(reused) else {
      return XCTFail("the reused generation did not produce information")
    }
    XCTAssertEqual(info.rights, TarwinRights.write)
    XCTAssertEqual(info.objectID, object.pointee.koid)
  }

  func testInfoDescribesPermanentBorrowedKernelHandles() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x77)!
    let object = makeInfoObject()
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let name) = table.installBorrowed(
      UnsafePointer(object), rights: TarwinRights.inspect)
    else { return XCTFail("borrowed kernel handle installation failed") }
    guard case .found(let info) = table.reader.infoWithinEpoch(name) else {
      return XCTFail("a permanent borrowed kernel handle did not produce information")
    }
    XCTAssertEqual(info.kind, TarwinKind.eventPair)
    XCTAssertEqual(info.rights, TarwinRights.inspect)
    XCTAssertEqual(info.objectID, object.pointee.koid)
  }

  func testHandleInfoWireIsTheExact32ByteLittleEndianRecord() {
    let info = ObjectHandleInfo(
      kind: TarwinKind.virtualCpu, rights: 0x8102_5537,
      objectID: 0x0102_0304_0506_0708)
    var bytes = [UInt8](repeating: 0xa5, count: 40)
    let wrote = bytes.withUnsafeMutableBytes { raw in
      info.writeWire(into: UnsafeMutableRawBufferPointer(rebasing: raw[3..<35]))
    }
    XCTAssertTrue(wrote)

    var expected = littleEndian(UInt64(TarwinKind.virtualCpu), bytes: 4)
    expected += [0, 0, 0, 0]
    expected += littleEndian(0x8102_5537, bytes: 8)
    expected += littleEndian(0x0102_0304_0506_0708, bytes: 8)
    expected += [0, 0, 0, 0, 0, 0, 0, 0]
    XCTAssertEqual(Array(bytes[3..<35]), expected)
    XCTAssertEqual(bytes[2], 0xa5)
    XCTAssertEqual(bytes[35], 0xa5)
  }

  func testHandleInfoWireRefusesAShortBufferWithoutPartialPublication() {
    let info = ObjectHandleInfo(kind: TarwinKind.port, rights: TarwinRights.read, objectID: 9)
    var bytes = [UInt8](repeating: 0xa5, count: ObjectHandleInfo.wireByteCount - 1)
    let wrote = bytes.withUnsafeMutableBytes { raw in
      info.writeWire(into: raw)
    }
    XCTAssertFalse(wrote)
    XCTAssertEqual(bytes, [UInt8](repeating: 0xa5, count: ObjectHandleInfo.wireByteCount - 1))
  }
}
