@testable import TarwinLoader
import XCTest

// Tarwin.md sections 7.2, 10.1 and 11.2 meet at the first user-thread edge:
// initializers finish, LibTessera's system-call interval exists, and the
// startup PC is the fixed-tag landing pad in a page the final plan executes.

private func startupEntryImage(entry: UInt64 = 0x1010, tag: UInt32 = TarwinProcessEntry.typeTag)
  -> (bytes: [UInt8], image: InspectedImage)
{
  var file = [UInt8](repeating: 0, count: 0x3000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for index in 0..<bytes {
      file[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(1, 20, 4)
  put(entry, 24, 8)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(1, 56, 2)

  put(1, 64, 4)
  put(5, 68, 4)
  put(0x1000, 72, 8)
  put(0x1000, 80, 8)
  put(0x100, 96, 8)
  put(0x100, 104, 8)
  put(0x1000, 112, 8)

  let pc = Int(entry)
  file[pc - 5] = 0xb8
  put(UInt64(tag), pc - 4, 4)
  put(0xfa1e_0ff3, pc, 4)
  return (file, InspectedImage(
    entry: entry, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil))
}

private func startupProtections(executable: Bool = true) -> [UInt8] {
  // The test image's headers occupy image page zero; its executable segment
  // and entry occupy page one.
  executable
    ? [0, ImagePageProtection.present.rawValue | ImagePageProtection.read.rawValue
      | ImagePageProtection.execute.rawValue]
    : [0, ImagePageProtection.present.rawValue | ImagePageProtection.read.rawValue]
}

final class UserProcessEntryTests: XCTestCase {
  private func makeProcess(initializers: [(entry: UInt64, priority: UInt16, index: UInt32)] = [])
    -> SetProcess
  {
    let process = SetProcess()
    process.installer.systemCallRangeForExecutables = true
    process.installer.add(SetImage(name: "app", initializers: initializers, executable: true))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 1))
    return process
  }

  private func admit(
    _ process: SetProcess, bytes: [UInt8], image: InspectedImage,
    protections: [UInt8]? = nil, index: Int = 0
  ) -> UserProcessEntryAdmission {
    let plan = protections ?? startupProtections()
    return bytes.withUnsafeBytes { file in
      plan.withUnsafeBufferPointer { protection in
        process.loaded.admitInitialProcessEntry(
          executable: index, image: image, file: file, machine: ElfMachine.x64,
          finalProtections: protection, bootstrapChannel: 77)
      }
    }
  }

  func testEntryIsRefusedUntilMainThreadInitializersFinishThenCarriesExactStartupFacts() {
    let process = makeProcess(initializers: [(entry: 0x10, priority: 3, index: 5)])
    let fixture = startupEntryImage()
    guard case .refused(.initializersIncomplete) = admit(
      process, bytes: fixture.bytes, image: fixture.image)
    else { return XCTFail("an outstanding main-thread initializer blocks entry") }

    let drained = process.initializers(on: .processMainThread)
    XCTAssertEqual(drained.run, ["app:3"])
    XCTAssertEqual(drained.last, .done)
    guard case .admitted(let entry) = admit(process, bytes: fixture.bytes, image: fixture.image)
    else { return XCTFail("the completed process closure admits its startup entry") }
    let base = process.loaded.base(of: 0)!
    XCTAssertEqual(entry.pc, base + 0x1010)
    XCTAssertEqual(entry.argument, 77)
    XCTAssertEqual(entry.systemCallRange, (base + 0x1000)..<(base + 0x1100))
  }

  func testAFrameworkInitializerOfTheClosureAlsoBlocksEntry() {
    let process = SetProcess()
    process.installer.systemCallRangeForExecutables = true
    process.installer.add(SetImage(
      name: "app",
      imports: [TestImport(module: "core", symbol: "alloc", tag: 0x0abc_0001, uuid: nil)],
      executable: true))
    process.installer.add(SetImage(
      name: "core", exports: [FrameworkExport(name: "alloc", tag: 0x0abc_0001)],
      initializers: [(entry: 0x20, priority: 2, index: 4)]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
    let fixture = startupEntryImage()
    XCTAssertEqual(
      admit(process, bytes: fixture.bytes, image: fixture.image, index: 1),
      .refused(.initializersIncomplete))
    let drained = process.initializers(on: .processMainThread)
    XCTAssertEqual(drained.run, ["core:2"])
    XCTAssertEqual(drained.last, .done)
    guard case .admitted = admit(process, bytes: fixture.bytes, image: fixture.image, index: 1)
    else { return XCTFail("entry opens after the closure's framework initializer finishes") }
  }

  func testEntryRequiresRegisteredSystemCallRangeAndFinalExecutablePage() {
    let missingRange = SetProcess()
    missingRange.installer.add(SetImage(name: "app", executable: true))
    XCTAssertEqual(missingRange.load("app"), .loaded(first: 0, count: 1))
    let fixture = startupEntryImage()
    XCTAssertEqual(
      admit(missingRange, bytes: fixture.bytes, image: fixture.image),
      .refused(.systemCallRangeMissing))

    let process = makeProcess()
    XCTAssertEqual(
      admit(process, bytes: fixture.bytes, image: fixture.image,
        protections: startupProtections(executable: false)),
      .refused(.entryNotExecutable))
  }

  func testAFrameworkIndexIsNotTheProcessExecutable() {
    let process = SetProcess()
    process.installer.systemCallRangeForExecutables = true
    process.installer.add(SetImage(
      name: "app",
      imports: [TestImport(module: "core", symbol: "alloc", tag: 0x0abc_0001, uuid: nil)],
      executable: true))
    process.installer.add(SetImage(
      name: "core", exports: [FrameworkExport(name: "alloc", tag: 0x0abc_0001)]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
    let fixture = startupEntryImage()
    XCTAssertEqual(
      admit(process, bytes: fixture.bytes, image: fixture.image, index: 0),
      .refused(.unknownExecutableImage))
    guard case .admitted(let entry) = admit(
      process, bytes: fixture.bytes, image: fixture.image, index: 1)
    else { return XCTFail("the executable at the end of its closure is admitted") }
    XCTAssertEqual(entry.pc, process.loaded.base(of: 1)! + 0x1010)
  }

  func testEntryMustBeTheFixedTagLandingPadOfTheAuthenticatedImage() {
    let process = makeProcess()
    let valid = startupEntryImage()
    XCTAssertEqual(
      admit(process, bytes: valid.bytes, image: valid.image, index: 3),
      .refused(.unknownExecutableImage))

    let wrongTag = startupEntryImage(tag: TarwinProcessEntry.typeTag ^ 1)
    XCTAssertEqual(
      admit(process, bytes: wrongTag.bytes, image: wrongTag.image), .refused(.invalidEntry))

    var noPad = valid.bytes
    noPad[0x1010] ^= 1
    XCTAssertEqual(
      admit(process, bytes: noPad, image: valid.image), .refused(.invalidEntry))

    let unaligned = startupEntryImage(entry: 0x1014)
    XCTAssertEqual(
      admit(process, bytes: unaligned.bytes, image: unaligned.image), .refused(.invalidEntry))
  }

  func testFinalProtectionsMustExactlyCoverTheReservationOutsideImageBytes() {
    let process = makeProcess()
    let fixture = startupEntryImage()
    XCTAssertEqual(
      admit(process, bytes: fixture.bytes, image: fixture.image,
        protections: [startupProtections()[0]]),
      .refused(.entryNotExecutable))
    XCTAssertEqual(
      admit(process, bytes: fixture.bytes, image: fixture.image,
        protections: startupProtections() + [0]),
      .refused(.entryNotExecutable))

    // Even a correctly sized plan is not kernel protection evidence when its
    // bytes are part of the signed image it claims to describe.
    var aliased = fixture.bytes
    let planAt = aliased.count - 2
    aliased[planAt] = 0
    aliased[planAt + 1] = ImagePageProtection.present.rawValue
      | ImagePageProtection.read.rawValue | ImagePageProtection.execute.rawValue
    let outcome = aliased.withUnsafeBytes { file -> UserProcessEntryAdmission in
      let start = file.baseAddress!.advanced(by: planAt).assumingMemoryBound(to: UInt8.self)
      return process.loaded.admitInitialProcessEntry(
        executable: 0, image: fixture.image, file: file, machine: ElfMachine.x64,
        finalProtections: UnsafeBufferPointer(start: start, count: 2), bootstrapChannel: 77)
    }
    XCTAssertEqual(outcome, .refused(.entryNotExecutable))
  }
}
