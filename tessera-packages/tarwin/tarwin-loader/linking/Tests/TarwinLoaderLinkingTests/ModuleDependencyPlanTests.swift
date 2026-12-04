import Foundation
import XCTest
@testable import TarwinLoaderLinking
import TarwinLoader

private func le16(_ value: Int) -> [UInt8] {
  [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
}

private func le32(_ value: Int) -> [UInt8] {
  (0..<4).map { UInt8((value >> ($0 * 8)) & 0xff) }
}

private func le64(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
}

private func wireText(_ text: String) -> [UInt8] {
  le16(text.utf8.count) + Array(text.utf8)
}

private func importRecord(module: String, symbol: String) -> [UInt8] {
  le64(0x1000) + [1, 1] + [UInt8](repeating: 0, count: 16) + le32(0)
    + wireText(module) + wireText(symbol)
}

private func tld1(imports: [(module: String, symbol: String)]) -> [UInt8] {
  var payloads = [[UInt8]](repeating: [], count: 8)
  payloads[2] = imports.flatMap { importRecord(module: $0.module, symbol: $0.symbol) }
  payloads[6] = le32(0)
  var offset = 144
  var bytes = Array("TLD1".utf8) + le16(1) + le16(8) + le32(0) + le32(0)
  for table in 0..<8 {
    bytes += le32(offset) + le32(payloads[table].count)
    bytes += le32(table == 2 ? imports.count : (table == 6 ? 1 : 0)) + le32(0)
    offset += payloads[table].count
  }
  let total = offset
  for index in 0..<4 { bytes[8 + index] = UInt8((total >> (index * 8)) & 0xff) }
  for table in 0..<8 { bytes += payloads[table] }
  return bytes
}

private func staticName(_ name: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount)
}

private struct PlannedGraph {
  let result: ModuleDependencyOrder
  let order: [LoaderImageLoadStep]
  let edges: [LoaderDependencyEdge]
}

private func planGraph(
  _ input: [(name: StaticString, imports: [(String, String)], loaded: Bool)],
  edgeCapacity: Int? = nil
) -> PlannedGraph {
  var allocations: [UnsafeMutableRawBufferPointer] = []
  var images: [LinkModuleImage] = []
  for image in input {
    let bytes = tld1(imports: image.imports.map { (module: $0.0, symbol: $0.1) })
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
    bytes.withUnsafeBytes { storage.copyMemory(from: $0) }
    allocations.append(storage)
    let section = UnsafeRawBufferPointer(start: storage.baseAddress, count: storage.count)
    let directory = inspectLoaderRecords(section, addressLimit: 0x2000)!
    images.append(LinkModuleImage(
      name: staticName(image.name), directory: directory, section: section,
      alreadyLoaded: image.loaded))
  }
  defer { for allocation in allocations { allocation.deallocate() } }

  let edgeCount = edgeCapacity ?? max(1, input.reduce(0) { $0 + $1.imports.count })
  var edges = [LoaderDependencyEdge](
    repeating: LoaderDependencyEdge(dependent: 0, dependency: 0), count: edgeCount)
  var nodes = [LoaderDependencyNode](repeating: LoaderDependencyNode(alreadyLoaded: false), count: images.count)
  var order = [LoaderImageLoadStep](
    repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: images.count)
  var indegree = [UInt32](repeating: 0, count: images.count)
  var queue = [UInt32](repeating: 0, count: images.count)
  var starts = [UInt32](repeating: 0, count: images.count + 1)
  let result = images.withUnsafeBufferPointer { imageBuffer in
    edges.withUnsafeMutableBufferPointer { edgeBuffer in
      nodes.withUnsafeMutableBufferPointer { nodeBuffer in
        order.withUnsafeMutableBufferPointer { orderBuffer in
          indegree.withUnsafeMutableBufferPointer { indegreeBuffer in
            queue.withUnsafeMutableBufferPointer { queueBuffer in
              starts.withUnsafeMutableBufferPointer { startBuffer in
                planModuleDependencyOrder(
                  images: imageBuffer, edgeStorage: edgeBuffer, nodeStorage: nodeBuffer,
                  order: orderBuffer, indegree: indegreeBuffer, queue: queueBuffer,
                  edgeStarts: startBuffer)
              }
            }
          }
        }
      }
    }
  }
  return PlannedGraph(result: result, order: order, edges: edges)
}

final class ModuleDependencyPlanTests: XCTestCase {
  func testDependenciesAreExtractedFromImportsAndOrderedBeforeDependents() {
    let planned = planGraph([
      ("", [("A", "object")], false),
      ("A", [("B", "object")], false),
      ("B", [], false),
    ])
    XCTAssertEqual(planned.result, .planned(edgeCount: 2))
    XCTAssertEqual(planned.order.map(\.image), [2, 1, 0])
    XCTAssertEqual(planned.edges[0], LoaderDependencyEdge(dependent: 0, dependency: 1))
    XCTAssertEqual(planned.edges[1], LoaderDependencyEdge(dependent: 1, dependency: 2))
  }

  func testRepeatedImportsOfOneModuleMakeOneDependencyEdge() {
    let planned = planGraph([
      ("", [("A", "first"), ("A", "second")], false),
      ("A", [], false),
    ], edgeCapacity: 1)
    XCTAssertEqual(planned.result, .planned(edgeCount: 1))
    XCTAssertEqual(planned.edges[0], LoaderDependencyEdge(dependent: 0, dependency: 1))
  }

  func testRepetitionSuppressionDoesNotCrossDependents() {
    let planned = planGraph([
      ("", [("A", "object"), ("B", "first"), ("B", "second")], false),
      ("A", [("B", "object")], false),
      ("B", [], false),
    ], edgeCapacity: 3)
    XCTAssertEqual(planned.result, .planned(edgeCount: 3))
    XCTAssertEqual(planned.order.map(\.image), [2, 1, 0])
    XCTAssertEqual(planned.edges[0], LoaderDependencyEdge(dependent: 0, dependency: 1))
    XCTAssertEqual(planned.edges[1], LoaderDependencyEdge(dependent: 0, dependency: 2))
    XCTAssertEqual(planned.edges[2], LoaderDependencyEdge(dependent: 1, dependency: 2))
  }

  func testSelfImportIsADependencyCycle() {
    let planned = planGraph([
      ("A", [("A", "object")], false)
    ])
    XCTAssertEqual(planned.result, .cyclic)
  }

  func testMissingModuleRefusesTheWholeClosure() {
    let planned = planGraph([
      ("", [("Absent", "object")], false),
      ("A", [], false),
    ])
    XCTAssertEqual(planned.result, .missingModule(image: 0))
  }

  func testDependencyCycleHasNoEagerOrder() {
    let planned = planGraph([
      ("", [("A", "object")], false),
      ("A", [("B", "object")], false),
      ("B", [("A", "object")], false),
    ])
    XCTAssertEqual(planned.result, .cyclic)
  }

  func testAlreadyLoadedDependenciesStayInOrderAsReuseSteps() {
    let planned = planGraph([
      ("", [("A", "object")], false),
      ("A", [], true),
    ])
    XCTAssertEqual(planned.result, .planned(edgeCount: 1))
    XCTAssertEqual(planned.order.map(\.image), [1, 0])
    XCTAssertEqual(planned.order.map(\.reuseExisting), [true, false])
  }

  func testEdgeStorageFullIsReported() {
    let planned = planGraph([
      ("", [("A", "object")], false),
      ("A", [], false),
    ], edgeCapacity: 0)
    XCTAssertEqual(planned.result, .edgeStorageFull)
  }

  func testUnsortedOrDuplicateModuleNamesAreInvalid() {
    let planned = planGraph([
      ("B", [], false),
      ("A", [], false),
    ])
    XCTAssertEqual(planned.result, .invalid)
  }

  func testPlanningCostDoesNotGrowWithEarlierLargeClosurePlans() {
    let imageCount = 512
    var sections: [[UInt8]] = []
    var names: [[UInt8]] = []
    for image in 0..<imageCount {
      let name = String(format: "%08x", image)
      names.append(Array(name.utf8))
      sections.append(tld1(imports: image == 0 ? [] : [(String(format: "%08x", image - 1), "object")]))
    }
    var sectionBytes: [UInt8] = []
    var sectionRanges: [Range<Int>] = []
    for section in sections {
      let start = sectionBytes.count
      sectionBytes += section
      sectionRanges.append(start..<sectionBytes.count)
    }
    var nameBytes: [UInt8] = []
    var nameRanges: [Range<Int>] = []
    for name in names {
      let start = nameBytes.count
      nameBytes += name
      nameRanges.append(start..<nameBytes.count)
    }
    sectionBytes.withUnsafeBytes { sectionStorage in
      nameBytes.withUnsafeBytes { nameStorage in
        var images: [LinkModuleImage] = []
        for image in 0..<imageCount {
          let section = UnsafeRawBufferPointer(rebasing: sectionStorage[sectionRanges[image]])
          images.append(LinkModuleImage(
            name: UnsafeRawBufferPointer(rebasing: nameStorage[nameRanges[image]]),
            directory: inspectLoaderRecords(section, addressLimit: 0x2000)!,
            section: section, alreadyLoaded: false))
        }
        var edges = [LoaderDependencyEdge](
          repeating: LoaderDependencyEdge(dependent: 0, dependency: 0), count: imageCount)
        var nodes = [LoaderDependencyNode](repeating: LoaderDependencyNode(alreadyLoaded: false), count: imageCount)
        var order = [LoaderImageLoadStep](
          repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: imageCount)
        var indegree = [UInt32](repeating: 0, count: imageCount)
        var queue = [UInt32](repeating: 0, count: imageCount)
        var starts = [UInt32](repeating: 0, count: imageCount + 1)
        func round(_ repetitions: Int) -> Duration {
          ContinuousClock().measure {
            for _ in 0..<repetitions {
              let result = images.withUnsafeBufferPointer { imageBuffer in
                edges.withUnsafeMutableBufferPointer { edgeBuffer in
                  nodes.withUnsafeMutableBufferPointer { nodeBuffer in
                    order.withUnsafeMutableBufferPointer { orderBuffer in
                      indegree.withUnsafeMutableBufferPointer { indegreeBuffer in
                        queue.withUnsafeMutableBufferPointer { queueBuffer in
                          starts.withUnsafeMutableBufferPointer { startBuffer in
                            planModuleDependencyOrder(
                              images: imageBuffer, edgeStorage: edgeBuffer,
                              nodeStorage: nodeBuffer, order: orderBuffer,
                              indegree: indegreeBuffer, queue: queueBuffer,
                              edgeStarts: startBuffer)
                          }
                        }
                      }
                    }
                  }
                }
              }
              XCTAssertEqual(result, .planned(edgeCount: imageCount - 1))
            }
          }
        }
        let early = round(50)
        for _ in 0..<5 { _ = round(50) }
        let late = round(50)
        XCTAssertLessThan(late, early * 4 + .milliseconds(50))
      }
    }
  }

  func testDependencyExtractionCostPerImageDoesNotGrowWithClosureSize() {
    // Import extraction may use the planner's indegree scratch to suppress
    // repeated dependency edges, but it may not re-zero a closure-sized bitset
    // for every image: that would make even an edgeless closure cost images²/32.
    // Measure the same edgeless shape at two sizes and normalize by image. The
    // exact result is checked in every round; a plan that drops an image is a
    // failure of the evidence, not a fast measurement.
    func measurement(imageCount: Int, repetitions: Int) -> Double? {
      var sections: [[UInt8]] = []
      var names: [[UInt8]] = []
      for image in 0..<imageCount {
        names.append(Array(String(format: "%08x", image).utf8))
        sections.append(tld1(imports: []))
      }
      var sectionBytes: [UInt8] = []
      var sectionRanges: [Range<Int>] = []
      for section in sections {
        let start = sectionBytes.count
        sectionBytes += section
        sectionRanges.append(start..<sectionBytes.count)
      }
      var nameBytes: [UInt8] = []
      var nameRanges: [Range<Int>] = []
      for name in names {
        let start = nameBytes.count
        nameBytes += name
        nameRanges.append(start..<nameBytes.count)
      }
      var perImageNanos: Double?
      sectionBytes.withUnsafeBytes { sectionStorage in
        nameBytes.withUnsafeBytes { nameStorage in
          var images: [LinkModuleImage] = []
          for image in 0..<imageCount {
            let section = UnsafeRawBufferPointer(rebasing: sectionStorage[sectionRanges[image]])
            images.append(LinkModuleImage(
              name: UnsafeRawBufferPointer(rebasing: nameStorage[nameRanges[image]]),
              directory: inspectLoaderRecords(section, addressLimit: 0x2000)!,
              section: section, alreadyLoaded: false))
          }
          var edges = [LoaderDependencyEdge](
            repeating: LoaderDependencyEdge(dependent: 0, dependency: 0), count: 1)
          var nodes = [LoaderDependencyNode](repeating: LoaderDependencyNode(alreadyLoaded: false), count: imageCount)
          var order = [LoaderImageLoadStep](
            repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: imageCount)
          var indegree = [UInt32](repeating: 0, count: imageCount)
          var queue = [UInt32](repeating: 0, count: imageCount)
          var starts = [UInt32](repeating: 0, count: imageCount + 1)
          func planOnce() -> Bool {
            images.withUnsafeBufferPointer { imageBuffer in
              edges.withUnsafeMutableBufferPointer { edgeBuffer in
                nodes.withUnsafeMutableBufferPointer { nodeBuffer in
                  order.withUnsafeMutableBufferPointer { orderBuffer in
                    indegree.withUnsafeMutableBufferPointer { indegreeBuffer in
                      queue.withUnsafeMutableBufferPointer { queueBuffer in
                        starts.withUnsafeMutableBufferPointer { startBuffer in
                          planModuleDependencyOrder(
                            images: imageBuffer, edgeStorage: edgeBuffer,
                            nodeStorage: nodeBuffer, order: orderBuffer,
                            indegree: indegreeBuffer, queue: queueBuffer,
                            edgeStarts: startBuffer) == .planned(edgeCount: 0)
                        }
                      }
                    }
                  }
                }
              }
            }
          }
          guard planOnce(), planOnce() else {
            XCTFail("an edgeless closure did not plan exactly")
            return
          }
          var exact = true
          let elapsed = ContinuousClock().measure {
            for _ in 0..<repetitions {
              if !planOnce() {
                exact = false
                break
              }
            }
          }
          guard exact else {
            XCTFail("an edgeless closure did not plan exactly")
            return
          }
          let nanos = Double(elapsed.components.seconds) * 1_000_000_000
            + Double(elapsed.components.attoseconds) / 1_000_000_000
          perImageNanos = nanos / Double(repetitions * imageCount)
        }
      }
      return perImageNanos
    }

    guard let small = measurement(imageCount: 256, repetitions: 160),
      let large = measurement(imageCount: 4_096, repetitions: 12)
    else { return }
    XCTAssertLessThan(large, small * 4 + 500)
  }
}
