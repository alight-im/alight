import XCTest
@testable import TarwinLoader

final class ImageSharingTests: XCTestCase {
  private func fixture() -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 0x5000)
    func put(_ value: UInt64, at offset: Int, count: Int) {
      for byte in 0..<count {
        file[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
    put(UInt64(ElfMachine.x64), at: 18, count: 2)
    func segment(_ index: Int, flags: UInt64, offset: UInt64, address: UInt64, bytes: UInt64) {
      let at = 64 + index * 56
      put(1, at: at, count: 4)
      put(flags, at: at + 4, count: 4)
      put(offset, at: at + 8, count: 8)
      put(address, at: at + 16, count: 8)
      put(bytes, at: at + 32, count: 8)
      put(bytes, at: at + 40, count: 8)
      put(0x1000, at: at + 48, count: 8)
    }
    segment(0, flags: 5, offset: 0x1000, address: 0, bytes: 0x1000)
    segment(1, flags: 4, offset: 0x2000, address: 0x1000, bytes: 0x800)
    segment(2, flags: 6, offset: 0x3000, address: 0x2000, bytes: 0x1000)
    return file
  }

  private func classify(_ file: [UInt8], reservation: Int = 0x4000, outputCount: Int = 4)
    -> [UInt8]?
  {
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<232,
      loaderRecords: nil)
    var output = [UInt8](repeating: 0xaa, count: outputCount)
    let ok = file.withUnsafeBytes { bytes in
      output.withUnsafeMutableBufferPointer { classifyImageSharing(
        image, file: bytes, machine: ElfMachine.x64, reservationBytes: reservation,
        output: $0) }
    }
    return ok ? output : nil
  }

  func testSharingFollowsWriteAuthorityAndLeavesHolesUnmapped() {
    XCTAssertEqual(classify(fixture()), [
      ImagePageSharing.sharedReadOnly.rawValue,
      ImagePageSharing.sharedReadOnly.rawValue,
      ImagePageSharing.copyOnWrite.rawValue,
      ImagePageSharing.unmapped.rawValue,
    ])
  }

  func testInvalidGeometryOrStorageIsRejected() {
    var file = fixture()
    func put(_ value: UInt64, at offset: Int) {
      for byte in 0..<8 { file[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8)) }
    }
    XCTAssertNil(classify(file, reservation: 0x3001, outputCount: 4))
    XCTAssertNil(classify(file, outputCount: 3))
    put(0x2001, at: 64 + 2 * 56 + 40)
    XCTAssertNil(classify(file), "unaligned memory extent must fail")
    put(0x1000, at: 64 + 2 * 56 + 40)
    put(7, at: 64 + 2 * 56 + 4)
    XCTAssertNil(classify(file), "writable executable loads must fail")
  }

  func testOutputMayNotOverlapImmutableImage() {
    let file = fixture()
    var shared = file
    let before = shared
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<232,
      loaderRecords: nil)
    let result = shared.withUnsafeMutableBytes { memory in
      classifyImageSharing(
        image, file: UnsafeRawBufferPointer(rebasing: memory[..<file.count]),
        machine: ElfMachine.x64, reservationBytes: 0x4000,
        output: UnsafeMutableBufferPointer<UInt8>(start: memory.baseAddress?.assumingMemoryBound(to: UInt8.self), count: 4))
    }
    XCTAssertFalse(result)
    XCTAssertEqual(shared, before)
  }
  func testSharingKeyCombinesVerifiedImageAndCurrentTrain() {
    var file = [UInt8](repeating: 0, count: 96)
    file[32..<41] = [1, 1, 1, 26, 11, 1, 27, 4, 1]
    let image = BlakeCv(w0: 1, w1: 2, w2: 3, w3: 4, w4: 5, w5: 6, w6: 7, w7: 8)
    let key = file.withUnsafeBytes { ImageSharingKey(buildID: image, trainNote: 32..<41, file: $0) }
    XCTAssertEqual(key?.trainYear, 26)
    XCTAssertEqual(key?.trainMonth, 11)
    XCTAssertEqual(key?.trainWeek, 1)
    XCTAssertTrue(key?.matches(key!) == true)

    let otherImage = BlakeCv(w0: 9, w1: 2, w2: 3, w3: 4, w4: 5, w5: 6, w6: 7, w7: 8)
    let other = file.withUnsafeBytes { ImageSharingKey(buildID: otherImage, trainNote: 32..<41, file: $0) }
    XCTAssertFalse(key?.matches(other!) == true)

    file[35] = 2
    let wrongTrain = file.withUnsafeBytes { ImageSharingKey(buildID: image, trainNote: 32..<41, file: $0) }
    XCTAssertFalse(key?.matches(wrongTrain!) == true)
    file[35] = 0
    XCTAssertNil(file.withUnsafeBytes { ImageSharingKey(buildID: image, trainNote: 32..<41, file: $0) })
    XCTAssertNil(file.withUnsafeBytes { ImageSharingKey(buildID: image, trainNote: nil, file: $0) })
    XCTAssertNil(file.withUnsafeBytes { ImageSharingKey(buildID: image, trainNote: 32..<40, file: $0) })
  }

}
