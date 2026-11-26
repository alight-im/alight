import Foundation
import TarwinLoader
import TarwinLoaderMemory
import TarwinMM
import XCTest

/// Direct writer for the late-TLS benchmark: the pinned host allocations are
/// the model's user memory, and no per-write bookkeeping is part of the
/// measured operation.
private struct BenchmarkTLSWriter: LateTLSUserWriter {
  mutating func writeUser(address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard address <= UInt64(UInt.max), bytes.count > 0,
      let target = UnsafeMutableRawPointer(bitPattern: UInt(address)), let source = bytes.baseAddress
    else { return false }
    target.copyMemory(from: source, byteCount: bytes.count)
    return true
  }
}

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

  /// Nanoseconds for `operations` late-TLS initializations of one loaded
  /// image in a process with `threads` existing threads. The copy itself is
  /// linear in the threads; validation is the ordered O(n log n) pass.
  private func lateTLSCost(threads: Int, operations: Int) throws -> UInt64 {
    let kernel = try InstallKernel()
    try kernel.framework("LateTLSPlugin", variant: 9, tls: true)
    let executable = try kernel.executable()
    let protected = try protectedData(images: 8)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      guard case .loaded = process.launch(executable).load else { return XCTFail("launch") }
      XCTAssertTrue(process.layout.pointee.reserveSurplus())
      for _ in 0..<threads { process.state.addThread() }
      let made = process.loadLater("LateTLSPlugin")
      guard case .loaded = made.load else { return XCTFail("late load") }
      let image = try XCTUnwrap(made.image)
      let tls = try XCTUnwrap(process.installer.threadLocals(of: image))
      let pinned = InstallPins()
      let orderStorage = pinned.buffer(max(threads, 1), 0)
      let order = UnsafeMutableBufferPointer(start: orderStorage.baseAddress, count: threads)
      let scratch = pinned.bytes(4096)
      defer { withExtendedLifetime(pinned) {} }
      var writer = BenchmarkTLSWriter()
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          let result = process.state.threadPointers.withUnsafeBufferPointer { threadPointers in
            ProcessLateTLS.initialize(
              layout: process.layout.pointee, image: tls, threadPointers: threadPointers,
              objects: UnsafePointer(kernel.objects), scratch: scratch, orderScratch: order,
              writer: &writer)
          }
          if result == .initialized { done += 1 }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
    return best
  }

  func testLateTLSInitializationCostIsOrderedNotQuadraticInTheThreads() throws {
    let operations = 100
    _ = try lateTLSCost(threads: 8, operations: operations)
    let small = try lateTLSCost(threads: 8, operations: operations)
    let large = try lateTLSCost(threads: 64, operations: operations)
    print(
      "late TLS initialization: \(small / UInt64(operations)) ns for 8 threads, "
        + "\(large / UInt64(operations)) ns for 64")
    // Eight times the threads may cost their copies plus the log factor of
    // the ordering pass, not the threads squared (which would be 64 times).
    XCTAssertLessThan(large, small * 24, "the cost grew quadratically in the process's threads")
  }
}
