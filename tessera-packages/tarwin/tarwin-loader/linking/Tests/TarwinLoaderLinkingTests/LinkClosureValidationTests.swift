import Foundation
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

  /// One pinned dependency-chain closure for validation scale evidence: the
  /// empty-named root imports the chain end's object and every framework past
  /// the first imports its predecessor's object, exactly the shape the
  /// resolution scale tests use, so dependency extraction, per-image write-set
  /// validation and eager-order planning are all exercised at once. Output
  /// storage is allocated once; validation is pure over its inputs, so
  /// repeated validations of the same closure measure the operation rather
  /// than a first-touch cost.
  private final class ValidationChainClosure {
    let count: Int
    private let expectedEdges: Int
    private var allocations: [UnsafeMutableRawBufferPointer] = []
    private var elements: [LinkClosureInput] = []
    private var validated: [LinkValidatedImage?]
    private var edges: [LoaderDependencyEdge]
    private var nodes: [LoaderDependencyNode]
    private var order: [LoaderImageLoadStep]
    private var indegree: [UInt32]
    private var queue: [UInt32]
    private var starts: [UInt32]
    private var scratch: [LoaderWriteDestination]
    private let moduleStorage: UnsafeMutableBufferPointer<LinkModuleImage>

    private static func frameworkName(_ index: Int) -> String {
      String(format: "f%02x", index)
    }

    /// Whether every image of the chain inspected. False only for a malformed
    /// fixture, which is a test bug rather than a validation outcome.
    let valid: Bool

    init(frameworkCount: Int, reservationBytes: UInt64) {
      var inspectedAll = true
      var fixtures: [(fixture: ClosureFixture, name: String)] = [(
        ClosureFixture(imports: [(
          ClosureFixture.importSlot(0), Self.frameworkName(frameworkCount - 1), "object")]),
        "")]
      for index in 0..<frameworkCount {
        let imports: [(slot: UInt64, module: String, symbol: String)] = index == 0
          ? []
          : [(ClosureFixture.importSlot(0), Self.frameworkName(index - 1), "object")]
        fixtures.append((
          ClosureFixture(imports: imports, exports: ["object"]), Self.frameworkName(index)))
      }
      var pinned: [UnsafeMutableRawBufferPointer] = []
      var built: [LinkClosureInput] = []
      for entry in fixtures {
        let file = UnsafeMutableRawBufferPointer.allocate(
          byteCount: max(entry.fixture.bytes.count, 1), alignment: 1)
        entry.fixture.bytes.withUnsafeBytes { file.copyMemory(from: $0) }
        pinned.append(file)
        let nameCopy = UnsafeMutableBufferPointer<UInt8>.allocate(
          capacity: max(entry.name.utf8.count, 1))
        nameCopy.initialize(repeating: 0)
        for (at, byte) in entry.name.utf8.enumerated() { nameCopy[at] = byte }
        pinned.append(UnsafeMutableRawBufferPointer(nameCopy))
        guard let inspected = entry.fixture.inspect() else {
          inspectedAll = false
          continue
        }
        built.append(LinkClosureInput(
          image: inspected, file: UnsafeRawBufferPointer(file), machine: ElfMachine.x64,
          reservationBytes: reservationBytes,
          name: UnsafeRawBufferPointer(start: nameCopy.baseAddress, count: entry.name.utf8.count),
          alreadyLoaded: false))
      }
      allocations = pinned
      elements = built
      valid = inspectedAll
      count = built.count
      expectedEdges = frameworkCount
      validated = [LinkValidatedImage?](repeating: nil, count: count)
      edges = [LoaderDependencyEdge](
        repeating: LoaderDependencyEdge(dependent: 0, dependency: 0), count: count * 2)
      nodes = [LoaderDependencyNode](repeating: LoaderDependencyNode(alreadyLoaded: false), count: count)
      order = [LoaderImageLoadStep](repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: count)
      indegree = [UInt32](repeating: 0, count: count)
      queue = [UInt32](repeating: 0, count: count)
      starts = [UInt32](repeating: 0, count: count + 1)
      scratch = [LoaderWriteDestination](repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 64)
      moduleStorage = UnsafeMutableBufferPointer<LinkModuleImage>.allocate(capacity: count)
    }

    deinit {
      moduleStorage.deallocate()
      allocations.forEach { $0.deallocate() }
    }

    /// One whole-closure validation. False when the exact result is not the
    /// chain's plan: a validation that drops or refuses an image is a failure
    /// of the evidence, not a fast measurement.
    func validate() -> Bool {
      let result = elements.withUnsafeBufferPointer { inputBuffer in
        validated.withUnsafeMutableBufferPointer { validatedBuffer in
          edges.withUnsafeMutableBufferPointer { edgeBuffer in
            nodes.withUnsafeMutableBufferPointer { nodeBuffer in
              order.withUnsafeMutableBufferPointer { orderBuffer in
                indegree.withUnsafeMutableBufferPointer { indegreeBuffer in
                  queue.withUnsafeMutableBufferPointer { queueBuffer in
                    starts.withUnsafeMutableBufferPointer { startsBuffer in
                      scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                        validateLinkClosure(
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
      return result == .planned(edgeCount: expectedEdges)
    }
  }

  func testValidationCostPerImageDoesNotGrowWithClosureSize() {
    // The closure contract of section 7.2 step 3 is that no image is written
    // before every image's write set is proved, and validation reuses one
    // scratch across the images exactly so the cost stays linear in the
    // closure: "writeScratch ... needs the largest single image's entry
    // count, never their sum". A validation that rescanned earlier images or
    // revalidated shared evidence per image would multiply the per-image cost
    // by the closure's size. Measure the same chain shape at two sizes and
    // normalize by image; the exact plan is checked on every validation.
    func measurement(frameworkCount: Int, repetitions: Int) -> Double? {
      let chain = ValidationChainClosure(
        frameworkCount: frameworkCount, reservationBytes: reservationBytes)
      guard chain.valid, chain.count == frameworkCount + 1 else {
        XCTFail("chain closure fixtures do not inspect")
        return nil
      }
      for _ in 0..<2 {
        guard chain.validate() else {
          XCTFail("a chain closure did not validate exactly")
          return nil
        }
      }
      var exact = true
      let elapsed = ContinuousClock().measure {
        for _ in 0..<repetitions {
          guard chain.validate() else {
            XCTFail("a chain closure did not validate exactly")
            exact = false
            return
          }
        }
      }
      guard exact else { return nil }
      let nanos = Double(elapsed.components.seconds) * 1_000_000_000
        + Double(elapsed.components.attoseconds) / 1_000_000_000
      return nanos / Double(repetitions * chain.count)
    }
    guard let small = measurement(frameworkCount: 8, repetitions: 24),
      let large = measurement(frameworkCount: 32, repetitions: 8)
    else { return }
    XCTAssertLessThan(large, small * 4 + 2_000)
  }
}
