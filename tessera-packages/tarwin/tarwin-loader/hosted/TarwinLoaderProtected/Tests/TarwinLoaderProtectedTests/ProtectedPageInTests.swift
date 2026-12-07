import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderProtected
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

private final class Collected<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Value] = []
  func add(_ value: Value) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }
  var all: [Value] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

func protectedData(cpus: Int = 1, images: Int = 4) throws -> HostedProtectedData {
  let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
  let layout = try XCTUnwrap(
    ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
  // The protected record tables reserve backing slot zero as the
  // speculation-safe sacrificial record, so usable capacity is one less than
  // the backing the capacity arguments allocate. Ask for one backing slot
  // more than the records the test uses.
  return try XCTUnwrap(
    HostedProtectedData(
      machine: machine, imageCapacity: images + 1, processCapacity: 2, resources: layout))
}

func named(_ naming: CodeSigningNaming) throws -> CodeSigningReference {
  guard case .named(let reference) = naming else {
    XCTFail("\(naming)")
    throw CancellationError()
  }
  return reference
}

/// Sections 7.2, 25.2 and 25.3 on the hosted machine: a code page is
/// published only while the kernel's protected record says its image
/// instance is executable, and the first page that fails verification ends
/// that for the instance.
final class ProtectedPageInTests: XCTestCase {
  func testAnInstancePagesInOnlyBetweenMarkingAndTheFirstBadPage() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      let image = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(code.pageIn(code.pristine, image, in: data), .notExecutable)

      XCTAssertEqual(data.markExecutable(image), .written)
      XCTAssertEqual(code.pageIn(code.pristine, image, in: data), .prepared)
      XCTAssertEqual(code.pageIn(code.pristine, image, in: data), .prepared)

      XCTAssertEqual(
        code.pageIn(code.tampered, image, in: data), .invalidated(.codeSignatureInvalid))
      XCTAssertEqual(data.record(of: image)?.state, .invalid)
      XCTAssertEqual(code.pageIn(code.pristine, image, in: data), .notExecutable)
      XCTAssertEqual(code.pageIn(code.tampered, image, in: data), .notExecutable)
      XCTAssertFalse(data.machine.interruptsMasked)
      XCTAssertFalse(data.machine.protectedAliasOpen)
    }
  }

  func testALaterInstanceInTheSameSlotIsAnotherImage() throws {
    let code = try CodeImageFixture()
    let data = try protectedData(images: 1)
    try data.machine.run(cpu: 0) {
      let first = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(data.markExecutable(first), .written)
      XCTAssertEqual(
        code.pageIn(code.tampered, first, in: data), .invalidated(.codeSignatureInvalid))
      XCTAssertEqual(data.unload(first), .written)

      let second = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(second.slot, first.slot)
      XCTAssertEqual(data.markExecutable(second), .written)
      XCTAssertEqual(code.pageIn(code.pristine, first, in: data), .notExecutable)
      XCTAssertEqual(code.pageIn(code.pristine, second, in: data), .prepared)
    }
  }

  func testAPageOfOneImageIsNotPublishedUnderAnothersRecord() throws {
    let code = try CodeImageFixture()
    let other = try CodeImageFixture(variant: 0x5a)
    XCTAssertNotEqual(code.segment.codeSigningIdentity, other.segment.codeSigningIdentity)
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      let image = try named(data.nameImage(code.segment, train: 26))
      let otherImage = try named(data.nameImage(other.segment, train: 26))
      XCTAssertEqual(data.markExecutable(image), .written)
      XCTAssertEqual(data.markExecutable(otherImage), .written)

      // The other image's segment against this image's record: refused, and
      // neither record changes.
      XCTAssertEqual(other.pageIn(other.pristine, image, in: data), .notExecutable)
      // The other image's bytes offered as this image's page: this image
      // alone is invalidated.
      XCTAssertEqual(
        code.pageIn(other.pristine, image, in: data), .invalidated(.codeSignatureInvalid))
      XCTAssertEqual(data.record(of: otherImage)?.state, .executable)
      XCTAssertEqual(other.pageIn(other.pristine, otherImage, in: data), .prepared)
    }
  }

  func testAPageInNeedsACPUOfTheMachine() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    let image = try XCTUnwrap(
      data.machine.run(cpu: 0) { () -> CodeSigningReference in
        let image = try named(data.nameImage(code.segment, train: 26))
        XCTAssertEqual(data.markExecutable(image), .written)
        return image
      })
    XCTAssertEqual(code.pageIn(code.pristine, image, in: data), .notExecutable)
    XCTAssertEqual(code.pageIn(code.tampered, image, in: data), .notExecutable)
    XCTAssertEqual(data.record(of: image)?.state, .executable)
  }

  /// Several CPUs fault on the same image while one of them is handed a
  /// modified page: every modified page is refused, the instance ends up
  /// invalid, and no CPU publishes a page after it has seen a refusal.
  func testPageInsFromSeveralCPUsAgreeOnTheInstance() throws {
    let cpus = 4
    let rounds = 300
    let code = try CodeImageFixture()
    let data = try protectedData(cpus: cpus)
    let image = try XCTUnwrap(
      data.machine.run(cpu: 0) { () -> CodeSigningReference in
        let image = try named(data.nameImage(code.segment, train: 26))
        XCTAssertEqual(data.markExecutable(image), .written)
        return image
      })
    let failures = Collected<String>()
    let invalidations = Collected<Int>()
    var threads: [HostedCPUThread] = []
    for cpu in 0..<cpus {
      let thread = data.machine.start(cpu: cpu) {
        data.machine.restoreInterrupts(0)
        var refused = false
        for round in 0..<rounds {
          let bad = cpu == 1 && round >= rounds / 2
          let result = code.pageIn(bad ? code.tampered : code.pristine, image, in: data)
          switch result {
          case .prepared:
            if bad { failures.add("cpu \(cpu) published a modified page") }
            if refused { failures.add("cpu \(cpu) published after a refusal") }
          case .invalidated:
            if !bad { failures.add("cpu \(cpu) invalidated on a good page") }
            invalidations.add(cpu)
            refused = true
          case .notExecutable:
            refused = true
          case .invalidatedUnrecorded(_, let outcome):
            failures.add("cpu \(cpu): \(outcome)")
          }
        }
        if data.machine.interruptsMasked { failures.add("cpu \(cpu) left masked") }
        if !refused { failures.add("cpu \(cpu) never saw the invalidation") }
      }
      threads.append(try XCTUnwrap(thread))
    }
    for thread in threads { thread.join() }
    XCTAssertEqual(failures.all, [])
    XCTAssertEqual(invalidations.all, [1])
    XCTAssertEqual(data.record(of: image)?.state, .invalid)
    XCTAssertFalse(data.aliasLeftOpen)
  }
}
