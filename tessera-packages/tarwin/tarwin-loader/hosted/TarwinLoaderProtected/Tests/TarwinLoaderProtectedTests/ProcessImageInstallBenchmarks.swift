import Foundation
import TarwinLoader
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Opening a framework for a process, installing it (cache hold, placement,
/// TLS block, binding, mapping) and closing it again costs that image's own pages and records, whatever
/// the number of images the process already has open (Tarwin.md section
/// 7.2; repository performance rule). Each figure is the best of several
/// repetitions, so another process's time slice does not fail the
/// comparison.
final class ProcessImageInstallBenchmarks: XCTestCase {
  /// Nanoseconds for `operations` opens, installs and closes of one framework in a
  /// process that has `live` other frameworks loaded.
  private func cost(live: Int, operations: Int) throws -> UInt64 {
    let kernel = try InstallKernel(instances: live + 2, loads: live + 2)
    for n in 0..<live {
      // Each is another build: the variant byte and the export's name.
      try kernel.framework(
        "F\(n)", variant: UInt8(truncatingIfNeeded: n), exports: ["value\(n)"])
    }
    try kernel.framework("Plugin", variant: 255, exports: ["plugin"])
    let protected = try protectedData(images: live + 2)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected, images: live + 1)
      for n in 0..<live {
        guard case .loaded = process.loadLater("F\(n)").load else {
          return XCTFail("framework \(n) not loaded")
        }
      }
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          let opened = Array("Plugin".utf8).withUnsafeBytes {
            process.installer.open(module: $0)
          }
          guard case .opened(let image, _) = opened else { continue }
          let none = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
          if process.installer.install(image, imports: none) != nil { done += 1 }
          process.installer.close(image)
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
      XCTAssertEqual(process.installer.openCount, live)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
    return best
  }

  func testLoadingAFrameworkCostDoesNotGrowWithTheImagesTheProcessHasOpen() throws {
    let operations = 100
    _ = try cost(live: 4, operations: operations)
    let small = try cost(live: 4, operations: operations)
    let large = try cost(live: 200, operations: operations)
    print(
      "framework open+install+close through the installer: \(small / UInt64(operations)) ns beside 4 "
        + "open images, \(large / UInt64(operations)) ns beside 200")
    XCTAssertLessThan(large, small * 4, "the cost grew with the images the process has open")
  }
}
