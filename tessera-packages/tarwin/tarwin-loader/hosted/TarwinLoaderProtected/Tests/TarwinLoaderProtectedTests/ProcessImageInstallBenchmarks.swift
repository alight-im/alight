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
      XCTAssertTrue(process.layout.pointee.hasSurplus)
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

  /// Best nanoseconds of one repeated loading-thread transition proof in a
  /// process that has `images` late frameworks in addition to its initial
  /// executable and LibTessera. Setup is outside the measurement. Reproof is
  /// expected to inspect each process initializer cursor once, never pairwise
  /// or by rescanning image bytes beyond the executable's fixed entry facts.
  private func loadingThreadStartCost(images: Int, operations: Int) throws -> UInt64 {
    let kernel = try InstallKernel(instances: images + 4, loads: images + 4)
    try kernel.framework("LibTessera", variant: 7)
    let executable = try kernel.executable(imports: [("LibTessera", "value")])
    for n in 0..<images {
      try kernel.framework(
        "TransitionF\(n)", variant: UInt8(truncatingIfNeeded: n), exports: ["value\(n)"])
    }
    let protected = try protectedData(images: images + 4)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected, images: images + 2)
      guard case .loaded = process.launch(executable).load else { return XCTFail("launch") }
      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: 1 << 43,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536,
        stackBase: (1 << 43) + (1 << 30), stack: stack, scratch: pins.bytes(4096),
        bootstrapChannel: 0x71
      ) { _ in true }
      guard case .prepared(let initial) = prepared else {
        return XCTFail("startup was not prepared: \(prepared)")
      }
      guard
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: initial,
          area: UnsafePointer(area), stack: UnsafePointer(stack)) == .started
      else { return XCTFail("loading-thread transition did not start") }

      for n in 0..<images {
        guard case .loaded = process.loadLater("TransitionF\(n)").load else {
          return XCTFail("framework \(n) not loaded")
        }
      }

      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          if process.installer.startLoadingThreadImages(
            process: process.images, executable: 1, initial: initial,
            area: UnsafePointer(area), stack: UnsafePointer(stack)) == .alreadyStarted
          { done += 1 }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }

      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      XCTAssertTrue(
        process.installer.discardInitialThread(
          process: &process.images, area: area, stack: stack, machine: &machine).isComplete)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
    return best
  }

  func testLoadingThreadStartProofCostIsLinearInTheProcessesOwnImages() throws {
    let operations = 100
    _ = try loadingThreadStartCost(images: 4, operations: 10)
    let small = try loadingThreadStartCost(images: 4, operations: operations)
    let large = try loadingThreadStartCost(images: 32, operations: operations)
    print(
      "loading-thread transition reproof: \(small / UInt64(operations)) ns with 6 images, "
        + "\(large / UInt64(operations)) ns with 34")
    // Eight times the process's images may cost one cursor inspection apiece
    // plus fixed entry validation. A pairwise interaction would approach
    // sixty-four times.
    XCTAssertLessThan(large, small * 20, "transition reproof grew quadratically in process images")
  }

  /// Best nanoseconds of one complete initial-thread teardown for a process
  /// holding `images` frameworks in addition to its executable. Setup is
  /// outside the measurement; the measured edge is the stack discard, area
  /// discard and newest-first process unload together.
  private func initialThreadTeardownCost(images: Int, repetitions: Int) throws -> UInt64 {
    let kernel = try InstallKernel(instances: images + 2, loads: images + 2)
    for n in 0..<images {
      try kernel.framework(
        "TeardownF\(n)", variant: UInt8(truncatingIfNeeded: n), exports: ["value\(n)"])
    }
    let executable = try kernel.executable()
    let protected = try protectedData(images: images + 2)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      for _ in 0..<repetitions {
        let process = try InstallProcess(kernel, in: protected, images: images + 1)
        guard case .loaded = process.launch(executable).load else { return XCTFail("launch") }
        for n in 0..<images {
          guard case .loaded = process.loadLater("TeardownF\(n)").load else {
            return XCTFail("framework \(n) not loaded")
          }
        }
        let firstImage = try XCTUnwrap(process.images.image(at: 0))
        let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
        let pins = InstallPins()
        let evidence = pins.buffer(1, firstEvidence)
        let area = pins.pointer(ProcessThreadArea())
        let stack = pins.pointer(ProcessThreadStack())
        let scratch = pins.bytes(4096)
        let areaResult = process.installer.makeMainThreadArea(
          process: process.images, imageScratch: evidence, space: process.state.space,
          base: 1 << 44, objects: kernel.objects, area: area, scratch: scratch)
        guard case .made = areaResult else { return XCTFail("no area: \(areaResult)") }
        XCTAssertEqual(
          ProcessMainThreadStack.make(
            requestedBytes: 0, defaultBytes: 65536, space: process.state.space,
            base: (1 << 44) + (1 << 30), objects: kernel.objects, stack: stack),
          .made)

        let startupLog = ImageMachineLog(storage: [])
        var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
        let start = DispatchTime.now().uptimeNanoseconds
        let outcome = process.installer.discardInitialThread(
          process: &process.images, area: area, stack: stack, machine: &machine)
        let cost = DispatchTime.now().uptimeNanoseconds - start
        XCTAssertTrue(outcome.isComplete)
        XCTAssertTrue(process.isEmpty)
        best = min(best, cost)
      }
    }
    XCTAssertEqual(kernel.cache.holds, 0)
    return best
  }

  func testInitialThreadTeardownCostIsLinearInTheProcessesOwnImages() throws {
    _ = try initialThreadTeardownCost(images: 4, repetitions: 1)
    let small = try initialThreadTeardownCost(images: 4, repetitions: 3)
    let large = try initialThreadTeardownCost(images: 32, repetitions: 3)
    print(
      "initial-thread teardown: \(small) ns with 5 images, \(large) ns with 33")
    // Eight times the images may cost their own teardown (about eight times),
    // plus the two constant-time initial-thread objects and measurement noise.
    // A scan or pairwise interaction would approach sixty-four times.
    XCTAssertLessThan(large, small * 20, "teardown grew quadratically in the process's images")
  }
}
