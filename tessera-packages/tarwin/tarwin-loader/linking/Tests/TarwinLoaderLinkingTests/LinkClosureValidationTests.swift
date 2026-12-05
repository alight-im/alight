import XCTest
@testable import TarwinLoaderLinking
import TarwinLoader

// Whole-closure linkage validation (Tarwin.md section 7.2 step 3): no image
// of a closure is written before every image's write set is proved and the
// closure's dependency order is proved to exist.

final class LinkClosureValidationTests: XCTestCase {
  private let reservationBytes: UInt64 = 0x10000 + 16384

  private final class Pinned {
    var buffers: [UnsafeMutableRawBufferPointer] = []

    func name(_ string: String) -> UnsafeRawBufferPointer {
      let copy = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(string.utf8.count, 1))
      copy.initialize(repeating: 0)
      for (at, byte) in string.utf8.enumerated() { copy[at] = byte }
      let raw = UnsafeMutableRawBufferPointer(copy)
      buffers.append(raw)
      return UnsafeRawBufferPointer(raw)
    }

    deinit { buffers.forEach { $0.deallocate() } }
  }

  private func run(
    _ inputs: [(fixture: ClosureFixture, name: String, loaded: Bool)],
    edgeCapacity: Int? = nil
  ) -> (LinkClosureValidation, [LoaderImageLoadStep]) {
    // Pin file bytes and names in unmanaged memory for the whole call, as
    // the kernel's pinned image and module-name storage would be.
    var allocations: [UnsafeMutableRawBufferPointer] = []
    defer { allocations.forEach { $0.deallocate() } }
    func pin(_ bytes: [UInt8]) -> UnsafeRawBufferPointer {
      let copy = UnsafeMutableRawBufferPointer.allocate(
        byteCount: max(bytes.count, 1), alignment: 1)
      bytes.withUnsafeBytes { copy.copyMemory(from: $0) }
      allocations.append(copy)
      return UnsafeRawBufferPointer(copy)
    }
    func pinName(_ string: String) -> UnsafeRawBufferPointer {
      let copy = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(string.utf8.count, 1))
      copy.initialize(repeating: 0)
      for (at, byte) in string.utf8.enumerated() { copy[at] = byte }
      let raw = UnsafeMutableRawBufferPointer(copy)
      allocations.append(raw)
      return UnsafeRawBufferPointer(start: raw.baseAddress, count: string.utf8.count)
    }
    var elements: [LinkClosureInput] = []
    for input in inputs {
      let file = pin(input.fixture.bytes)
      let name = pinName(input.name)
      guard let inspected = input.fixture.inspect() else { return (.invalid, []) }
      elements.append(
        LinkClosureInput(
          image: inspected, file: file, machine: ElfMachine.x64,
          reservationBytes: reservationBytes, name: name, alreadyLoaded: input.loaded))
    }
    var result: LinkClosureValidation = .invalid
    var orderOut = [LoaderImageLoadStep](
      repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: inputs.count)
    var validated = [LinkValidatedImage?](repeating: nil, count: inputs.count)
    var edges = [LoaderDependencyEdge](
      repeating: LoaderDependencyEdge(dependent: 0, dependency: 0),
      count: edgeCapacity ?? max(inputs.count * 2, 1))
    var nodes = [LoaderDependencyNode](
      repeating: LoaderDependencyNode(alreadyLoaded: false), count: inputs.count)
    var indegree = [UInt32](repeating: 0, count: inputs.count)
    var queue = [UInt32](repeating: 0, count: inputs.count)
    var starts = [UInt32](repeating: 0, count: inputs.count + 1)
    var scratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 64)
    let moduleStorage = UnsafeMutableBufferPointer<LinkModuleImage>.allocate(
      capacity: inputs.count)
    defer { moduleStorage.deallocate() }
    elements.withUnsafeBufferPointer { inputBuffer in
      validated.withUnsafeMutableBufferPointer { validatedBuffer in
        edges.withUnsafeMutableBufferPointer { edgeBuffer in
          nodes.withUnsafeMutableBufferPointer { nodeBuffer in
            orderOut.withUnsafeMutableBufferPointer { orderBuffer in
              indegree.withUnsafeMutableBufferPointer { indegreeBuffer in
                queue.withUnsafeMutableBufferPointer { queueBuffer in
                  starts.withUnsafeMutableBufferPointer { startsBuffer in
                    scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                      result = validateLinkClosure(
                        inputs: inputBuffer, validated: validatedBuffer,
                        edgeStorage: edgeBuffer, nodeStorage: nodeBuffer,
                        order: orderBuffer, indegree: indegreeBuffer,
                        queue: queueBuffer, edgeStarts: startsBuffer,
                        writeScratch: scratchBuffer, moduleImages: moduleStorage)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return (result, orderOut)
  }


  func testWellFormedClosureValidatesAndPlansDependencyFirst() {
    // Sorted input order: the empty-named root first, then the framework.
    let root = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = ClosureFixture(imports: [], exports: ["object"])
    let (result, order) = run([
      (root, "", false),
      (framework, "framework", false),
    ])
    guard case .planned = result else {
      XCTFail("well-formed closure refused: \(result)")
      return
    }
    // The framework (index 1) is the dependency and loads before the root.
    XCTAssertEqual(order.first?.image, 1)
    XCTAssertEqual(order.last?.image, 0)
  }

  func testImageWithRelocationIntoReadOnlySegmentFailsAtItsIndex() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.base + UInt64(LinkFixtureImage.roAt)]
    _ = records
    // Build the same invalid write set in a ClosureFixture by hand: an import
    // slot outside the RW segment cannot be expressed, so use a TLS-free
    // relocation through the LinkFixtureImage-style record: the closure
    // fixture's slots are its imports, and an import slot outside the
    // writable segment fails validation.
    let bad = ClosureFixture(
      imports: [(ClosureFixture.base + UInt64(ClosureFixture.textAt), "framework", "object")])
    let framework = ClosureFixture(imports: [], exports: ["object"])
    let (result, _) = run([
      (bad, "", false),
      (framework, "framework", false),
    ])
    guard case .invalidImage(let index) = result else {
      XCTFail("an image writing executable memory validated: \(result)")
      return
    }
    XCTAssertEqual(index, 0)
  }

  func testImportOfAbsentModuleIsMissingModule() {
    let root = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "absent", "object")])
    let (result, _) = run([(root, "", false)])
    guard case .missingModule(let image) = result else {
      XCTFail("an import of an absent module planned: \(result)")
      return
    }
    XCTAssertEqual(image, 0)
  }

  func testDependencyCycleHasNoOrder() {
    let first = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "b", "object")], exports: ["object"])
    let second = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "a", "object")], exports: ["object"])
    let (result, _) = run([
      (first, "a", false),
      (second, "b", false),
    ])
    guard case .cyclic = result else {
      XCTFail("a dependency cycle planned: \(result)")
      return
    }
  }
}
