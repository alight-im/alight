@testable import TarwinLoader
import XCTest

// Scale benchmark for eager import binding (Tarwin.md section 7.2 step 3):
// binding an import costs a lookup in the module's export index, not a walk
// of its dynamic symbols, so the cost of binding a fixed set of imports stays
// flat as the frameworks they bind against grow, and binding a whole image
// grows with its imports alone. Costs are the best of several repetitions
// and compared against each other, never against a wall-clock constant.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

private func framework(exports: Int) -> FrameworkImage {
  FrameworkImage(
    exports: (0..<exports).map {
      FrameworkExport(name: "symbol_\($0)_of_the_module", tag: UInt32($0 + 1) << 12 | 1)
    })
}

final class ImageImportBindingBenchmarkTests: XCTestCase {
  func testBindingCostFollowsTheImportsNotTheExports() throws {
    let importCount = 2_000
    var costs: [Int: UInt64] = [:]
    for exportCount in [2_000, 64_000] {
      let image = framework(exports: exportCount)
      let exports = PinnedExports(image)
      XCTAssertEqual(exports.index?.count, exportCount)
      let modules = TestProcessModules(capacity: 1)
      XCTAssertEqual(modules.load("big", exports, base: 0x7_0000_0000), .bound)
      // Imports spread over the whole export table.
      let imports = (0..<importCount).map { index -> TestImport in
        let export = index * (exportCount / importCount)
        return TestImport(
          module: "big", symbol: "symbol_\(export)_of_the_module",
          tag: UInt32(export + 1) << 12 | 1, uuid: nil)
      }
      let section = importSection(imports)
      var addresses = [UInt64](repeating: 0, count: importCount)
      section.withUnsafeBytes { raw in
        let directory = inspectLoaderRecords(raw, addressLimit: 1 << 32)!
        addresses.withUnsafeMutableBufferPointer { out in
          costs[exportCount] = bestOf(5) {
            XCTAssertEqual(modules.table.resolve(directory, section: raw, addresses: out), .resolved)
          }
        }
      }
      for (index, entry) in imports.enumerated() {
        XCTAssertEqual(addresses[index], 0x7_0000_0000 + image.addresses[entry.symbol]!)
      }
    }
    // Thirty-two times the exports: a walk per import would cost thirty-two
    // times as much; the index costs five more comparisons per lookup.
    let small = try XCTUnwrap(costs[2_000])
    let large = try XCTUnwrap(costs[64_000])
    XCTAssertLessThan(large, small * 6, "small \(small) ns, large \(large) ns")
  }

  func testIndexingAnImageIsNearLinearInItsExports() throws {
    var costs: [Int: UInt64] = [:]
    for exportCount in [4_000, 64_000] {
      let image = framework(exports: exportCount)
      costs[exportCount] = bestOf(3) {
        XCTAssertEqual(PinnedExports(image).index?.count, exportCount)
      }
    }
    // Sixteen times the exports sorts in sixteen times the work and a
    // logarithmic factor; a quadratic pass would cost 256 times.
    let small = try XCTUnwrap(costs[4_000])
    let large = try XCTUnwrap(costs[64_000])
    XCTAssertLessThan(large, small * 64, "small \(small) ns, large \(large) ns")
  }

  func testModuleLookupStaysFlatAsAProcessLoadsMoreModules() throws {
    let image = FrameworkImage(exports: [.init(name: "run", tag: 0x0111_2222)])
    let exports = PinnedExports(image)
    var costs: [Int: UInt64] = [:]
    for moduleCount in [16, 4_096] {
      let modules = TestProcessModules(capacity: moduleCount)
      for index in 0..<moduleCount {
        XCTAssertEqual(modules.load("module.\(index)", exports, base: UInt64(index) << 32), .bound)
      }
      let imports = (0..<2_000).map { index in
        TestImport(
          module: "module.\(index * 7 % moduleCount)", symbol: "run", tag: 0x0111_2222, uuid: nil)
      }
      let section = importSection(imports)
      var addresses = [UInt64](repeating: 0, count: imports.count)
      section.withUnsafeBytes { raw in
        let directory = inspectLoaderRecords(raw, addressLimit: 1 << 32)!
        addresses.withUnsafeMutableBufferPointer { out in
          costs[moduleCount] = bestOf(5) {
            XCTAssertEqual(modules.table.resolve(directory, section: raw, addresses: out), .resolved)
          }
        }
      }
      XCTAssertEqual(addresses[3], UInt64(21 % moduleCount) << 32 + image.addresses["run"]!)
    }
    let small = try XCTUnwrap(costs[16])
    let large = try XCTUnwrap(costs[4_096])
    XCTAssertLessThan(large, small * 8, "small \(small) ns, large \(large) ns")
  }
}
