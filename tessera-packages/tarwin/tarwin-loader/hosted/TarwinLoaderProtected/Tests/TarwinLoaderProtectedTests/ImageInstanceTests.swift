import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderProtected
import TarwinSecurity
import TarwinSecurityHosted
import TarwinSecurityKernel
import XCTest

/// A memory manager that records what the loader asked of it, in order,
/// and serves the image's code page from `storage`.
struct RecordingMemory: ImageInstanceMemory {
  enum Step: Equatable {
    case sealed, read(UInt64), published(UInt64), discarded, withdrawn
  }
  var steps: [Step] = []
  var storage: [UInt8]
  var sealSucceeds = true
  var publishSucceeds = true
  var readSucceeds = true
  /// What the record said when the data was sealed.
  var stateAtSeal: CodeSigningRecordState?
  var stateOf: () -> CodeSigningRecordState? = { nil }
  private(set) var mapped: [UInt64: [UInt8]] = [:]
  private var frames: [UnsafeMutableBufferPointer<UInt8>] = []

  init(storage: [UInt8]) { self.storage = storage }

  mutating func sealData(protections: UnsafeBufferPointer<UInt8>) -> Bool {
    steps.append(.sealed)
    stateAtSeal = stateOf()
    return sealSucceeds
  }

  mutating func readCodePage(fileOffset: UInt64) -> UnsafeMutableBufferPointer<UInt8>? {
    steps.append(.read(fileOffset))
    guard readSucceeds else { return nil }
    let frame = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: storage.count)
    _ = frame.update(fromContentsOf: storage)
    frames.append(frame)
    return frame
  }

  mutating func publishCodePage(pageRVA: UInt64, frame: UnsafeMutableBufferPointer<UInt8>) -> Bool {
    guard publishSucceeds else { return false }
    steps.append(.published(pageRVA))
    mapped[pageRVA] = Array(frame)
    return true
  }

  mutating func discardCodePage(_ frame: UnsafeMutableBufferPointer<UInt8>) {
    steps.append(.discarded)
  }

  mutating func withdraw() {
    steps.append(.withdrawn)
    mapped = [:]
  }

  mutating func free() {
    for frame in frames { frame.deallocate() }
    frames = []
  }
}

/// Sections 7.2 step 3 and 25.3 as the kernel runs them: the order in which
/// an image instance becomes executable, and what a fault on one of its
/// code pages does.
final class ImageInstanceTests: XCTestCase {
  private let readExecute: [UInt8] = [
    0, ImagePageProtection([.present, .read, .execute]).rawValue,
  ]

  private func fault(
    _ code: CodeImageFixture, _ image: CodeSigningReference, at pageRVA: UInt64? = nil,
    in data: HostedProtectedData, memory: inout RecordingMemory
  ) -> CodePageFault {
    var scratch = [UInt8](repeating: 0, count: 4096)
    return code.nodes.withUnsafeBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { bytes in
        data.kernel.codePageFault(
          code.segment, image: image, pageRVA: pageRVA ?? code.segment.rva, nodes: nodes,
          witnessScratch: bytes, memory: &memory)
      }
    }
  }

  private func executable(
    _ code: CodeImageFixture, in data: HostedProtectedData, memory: inout RecordingMemory
  ) throws -> CodeSigningReference {
    let load = readExecute.withUnsafeBufferPointer {
      data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
    }
    guard case .executable(let image) = load else {
      XCTFail("\(load)")
      throw CancellationError()
    }
    return image
  }

  func testDataIsSealedBeforeTheInstanceIsExecutableAndCodeArrivesOnlyByFault() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let image = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(memory.steps, [.sealed])
      XCTAssertEqual(data.record(of: image)?.state, .executable)
      XCTAssertTrue(memory.mapped.isEmpty)

      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .published)
      let offset = try XCTUnwrap(code.segment.fileOffset(pageRVA: code.segment.rva))
      XCTAssertEqual(memory.steps, [.sealed, .read(offset), .published(code.segment.rva)])
      // What is mapped is the file's page with the bytes past the segment
      // erased, not the storage frame as read.
      let page = try XCTUnwrap(memory.mapped[code.segment.rva])
      XCTAssertEqual(Array(page[..<0x100]), Array(code.pristine[..<0x100]))
      XCTAssertTrue(page[0x100...].allSatisfy { $0 == 0 })
    }
  }

  func testTheRecordIsStillLoadingWhileDataIsSealed() throws {
    let code = try CodeImageFixture()
    let data = try protectedData(images: 1)
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      // The only slot: whatever generation it was named under, its state is
      // read through the identity the gate checks.
      memory.stateOf = {
        for generation in UInt64(0)...4 {
          if let record = data.record(of: CodeSigningReference(slot: 0, generation: generation)) {
            return record.state
          }
        }
        return nil
      }
      _ = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(memory.stateAtSeal, .loading)
    }
  }

  func testAFailedSealLeavesNoRecordAndNoMapping() throws {
    let code = try CodeImageFixture()
    let data = try protectedData(images: 1)
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      memory.sealSucceeds = false
      let load = readExecute.withUnsafeBufferPointer {
        data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
      }
      XCTAssertEqual(load, .protectionFailed)
      XCTAssertEqual(memory.steps, [.sealed, .withdrawn])
      XCTAssertEqual(data.kernel.liveImageCount, 0)
      // The one slot is free again.
      memory.sealSucceeds = true
      _ = try executable(code, in: data, memory: &memory)
    }
  }

  func testAWritableExecutablePageIsNeverAskedOfTheMemoryManager() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      let plan: [UInt8] = [ImagePageProtection([.present, .read, .write, .execute]).rawValue]
      let load = plan.withUnsafeBufferPointer {
        data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
      }
      XCTAssertEqual(load, .protectionFailed)
      XCTAssertEqual(memory.steps, [])
      XCTAssertEqual(data.kernel.liveImageCount, 0)
    }
  }

  func testAPageChangedOnStorageAfterLoadEndsTheInstanceAtThatPage() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let image = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .published)

      memory.storage = code.tampered
      XCTAssertEqual(
        fault(code, image, in: data, memory: &memory),
        .terminate(.codeSignatureInvalid, recorded: true, .written))
      XCTAssertEqual(data.record(of: image)?.state, .invalid)
      // The page published earlier is gone with the instance.
      XCTAssertTrue(memory.mapped.isEmpty)
      XCTAssertEqual(Array(memory.steps.suffix(2)), [.discarded, .withdrawn])

      // Good storage does not bring it back, and nothing is read for it.
      memory.storage = code.pristine
      let before = memory.steps
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .notExecutable)
      XCTAssertEqual(memory.steps, before)
      XCTAssertFalse(data.machine.interruptsMasked)
      XCTAssertFalse(data.machine.protectedAliasOpen)
    }
  }

  func testAFaultOutsideTheCodeOrBeforeMarkingReadsNothing() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let loading = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(fault(code, loading, in: data, memory: &memory), .notExecutable)
      XCTAssertEqual(data.unload(loading), .written)

      let image = try executable(code, in: data, memory: &memory)
      memory.steps = []
      XCTAssertEqual(fault(code, image, at: 0, in: data, memory: &memory), .notCode)
      XCTAssertEqual(
        fault(code, image, at: code.segment.rva + 1, in: data, memory: &memory), .notCode)
      XCTAssertEqual(
        fault(code, image, at: code.segment.rva + code.segment.pageSize, in: data, memory: &memory),
        .notCode)
      XCTAssertEqual(memory.steps, [])
    }
  }

  func testStorageOrMappingFailureIsNotASignatureFailure() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let image = try executable(code, in: data, memory: &memory)
      memory.readSucceeds = false
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .unavailable)
      memory.readSucceeds = true
      memory.publishSucceeds = false
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .unavailable)
      XCTAssertEqual(data.record(of: image)?.state, .executable)
      memory.publishSucceeds = true
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .published)
    }
  }

  func testUnloadWithdrawsAndFreesTheRecord() throws {
    let code = try CodeImageFixture()
    let data = try protectedData(images: 1)
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let image = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .published)
      XCTAssertEqual(data.kernel.unloadInstance(image, memory: &memory), .written)
      XCTAssertTrue(memory.mapped.isEmpty)
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .notExecutable)
      let again = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(fault(code, again, in: data, memory: &memory), .published)
    }
  }

  func testAProcessIsRecordedOnlyOverAnAdmittedExecutableInstance() throws {
    let code = try CodeImageFixture()
    let data = try protectedData()
    try data.machine.run(cpu: 0) {
      var memory = RecordingMemory(storage: code.pristine)
      defer { memory.free() }
      let signed = KernelEntitlements(mask: 1 << UInt64(KernelEntitlement.hypervisor.rawValue))
      let admitted = LoaderExecutionAdmission.admitted(code.inspected, signed)

      let loading = try named(data.nameImage(code.segment, train: 26))
      XCTAssertEqual(
        data.kernel.prepareProcess(
          owner: 7, admission: admitted, jobCeiling: .max, executable: code.segment,
          image: loading), .notExecutable)
      XCTAssertEqual(data.kernel.liveProcessCount, 0)
      XCTAssertEqual(data.unload(loading), .written)

      let image = try executable(code, in: data, memory: &memory)
      XCTAssertEqual(
        data.kernel.prepareProcess(
          owner: 7, admission: .refused(.signatureInvalid), jobCeiling: .max,
          executable: code.segment, image: image), .imageRefused(.signatureInvalid))
      XCTAssertEqual(data.kernel.liveProcessCount, 0)

      guard
        case .ready(let prepared) = data.kernel.prepareProcess(
          owner: 7, admission: admitted, jobCeiling: .max, executable: code.segment, image: image)
      else { return XCTFail("not prepared") }
      XCTAssertEqual(prepared.image, image)
      XCTAssertTrue(data.kernel.granted(.hypervisor, to: prepared.entitlements))
      XCTAssertEqual(data.kernel.liveProcessCount, 1)
      XCTAssertEqual(data.kernel.discardProcess(prepared), .written)
      XCTAssertEqual(data.kernel.liveProcessCount, 0)
      XCTAssertFalse(data.kernel.granted(.hypervisor, to: prepared.entitlements))
      // The instance outlives the process that was not made.
      XCTAssertEqual(fault(code, image, in: data, memory: &memory), .published)

      // After a page of it failed, no new process is recorded over it.
      memory.storage = code.tampered
      _ = fault(code, image, in: data, memory: &memory)
      XCTAssertEqual(
        data.kernel.prepareProcess(
          owner: 8, admission: admitted, jobCeiling: .max, executable: code.segment, image: image),
        .notExecutable)
    }
  }
}

/// A code-page fault costs one page's read and proof whatever the number of
/// loaded images (repository performance rule).
final class ImageInstanceBenchmarks: XCTestCase {
  private func cost(live: Int, operations: Int, code: CodeImageFixture) throws -> UInt64 {
    let data = try protectedData(images: live + 1)
    var best = UInt64.max
    try data.machine.run(cpu: 0) {
      for n in 1...UInt64(live) {
        let other = try named(
          data.nameImage(
            source: .verifiedImage, identity: CodeSigningIdentity(n, 2, 3, 4),
            canonicalByteCount: 0x4000, train: 26))
        XCTAssertEqual(data.markExecutable(other), .written)
      }
      var memory = RecordingMemory(storage: code.pristine)
      let plan: [UInt8] = [0, ImagePageProtection([.present, .read, .execute]).rawValue]
      let load = plan.withUnsafeBufferPointer {
        data.kernel.makeExecutable(code.segment, train: 26, protections: $0, memory: &memory)
      }
      guard case .executable(let image) = load else { return XCTFail("\(load)") }
      var scratch = [UInt8](repeating: 0, count: 4096)
      code.nodes.withUnsafeBufferPointer { nodes in
        scratch.withUnsafeMutableBytes { bytes in
          for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            var published = 0
            for _ in 0..<operations {
              if data.kernel.codePageFault(
                code.segment, image: image, pageRVA: code.segment.rva, nodes: nodes,
                witnessScratch: bytes, memory: &memory) == .published
              {
                published += 1
              }
            }
            best = min(best, DispatchTime.now().uptimeNanoseconds - start)
            XCTAssertEqual(published, operations)
            memory.free()
            memory.steps = []
          }
        }
      }
    }
    return best
  }

  func testCodePageFaultCostDoesNotGrowWithTheLoadedImages() throws {
    let code = try CodeImageFixture()
    let operations = 100
    _ = try cost(live: 16, operations: operations, code: code)
    let small = try cost(live: 16, operations: operations, code: code)
    let large = try cost(live: 20_000, operations: operations, code: code)
    print("code fault: \(operations) pages beside 16 images \(small) ns, beside 20000 images \(large) ns")
    XCTAssertLessThan(large, small * 8 + 1_000_000)
  }
}
