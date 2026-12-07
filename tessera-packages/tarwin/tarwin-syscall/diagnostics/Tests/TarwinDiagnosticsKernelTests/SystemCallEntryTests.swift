import Darwin
import TarwinABI
import TarwinDiagnosticsKernel
import TarwinSyscall
import XCTest

private struct EntryProvider: CallProvider {
  var invoked = 0

  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.handleClose || number == TarwinCall.processExit ? 0 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult()
  }
}

private struct EntryObserver: CallObserver {
  var entries = 0
  var exits = 0
  var numbers: [UInt64] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    entries += 1
    numbers.append(number)
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    exits += 1
    numbers.append(number)
  }
}

final class SystemCallEntryTests: XCTestCase {
  private let library: Range<UInt64> = 0x1_0000..<0x2_0000
  private let user: Range<UInt64> = 0x4_0000..<0x8_0000

  private func makeLog(
    capacity: UInt64 = 64
  ) -> (KernelDiagnosticsLog, UnsafeMutableRawBufferPointer) {
    let bytes = KernelDiagnosticsLog.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    let log = KernelDiagnosticsLog(
      storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace))!
    return (log, storage)
  }

  private func reports(_ log: borrowing KernelDiagnosticsLog) -> [TarwinDiagnosticReport] {
    var service = KernelLogServiceRing(mapping: log.serviceRingRegion)!
    var reports: [TarwinDiagnosticReport] = []
    while service.step({ entry in
      if let report = entry.diagnosticReport { reports.append(report) }
      return true
    }) == .progress {}
    return reports
  }

  /// Bad origins on all three exact architecture entries produce exactly one
  /// canonical TARWIN-S0001 diagnostic carrying the process and exact instruction address.
  func testBadOriginOnEveryArchitectureReachesCanonicalLog() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var arm = [UInt64](repeating: 0, count: 31)
      arm[16] = TarwinCall.handleClose
      arm.withUnsafeMutableBufferPointer { frame in
        let outcome = dispatchExactArm64EL0WithDiagnostics(
          esr: UInt64(0x15) << 26 | (1 << 25), spsr: 0, elr: 0x5004,
          gprs: frame, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, diagnostics: log, process: 0x1234, cpu: 0, at: { 40 })
        XCTAssertEqual(outcome, .terminateBadOrigin)
      }

      var x64 = X64SyscallFrame()
      x64.rax = TarwinCall.handleClose
      x64.rcx = 0x5002
      let xOutcome = dispatchExactX64SyscallWithDiagnostics(
        frame: &x64, libraryCode: library, userRange: user, scratch: words,
        provider: &provider, diagnostics: log, process: 0x1234, cpu: 0, at: { 41 })
      XCTAssertEqual(xOutcome, .terminateBadOrigin)

      var rv = [UInt64](repeating: 0, count: 32)
      rv[17] = TarwinCall.handleClose
      rv.withUnsafeMutableBufferPointer { frame in
        let outcome = dispatchExactRv64EL0WithDiagnostics(
          scause: 8, sstatus: 0, sepc: 0x5000,
          gprs: frame, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, diagnostics: log, process: 0x1234, cpu: 0, at: { 42 })
        XCTAssertEqual(outcome, .terminateBadOrigin)
      }
    }

    XCTAssertEqual(provider.invoked, 0)
    XCTAssertEqual(reports(log), [
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 0x1234, detail: 0x5000)!,
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 0x1234, detail: 0x5000)!,
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 0x1234, detail: 0x5000)!,
    ])
  }

  /// Valid calls keep the exact observer contract and leave the diagnostics
  /// ring empty. The adapter adds evidence only at the termination edge.
  func testValidObservedCallReportsObserverPairAndNoDiagnostic() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var observer = EntryObserver()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var x64 = X64SyscallFrame()
      x64.rax = TarwinCall.handleClose
      x64.rcx = library.lowerBound + 2
      let outcome = dispatchExactX64SyscallWithDiagnostics(
        frame: &x64, libraryCode: library, userRange: user, scratch: words,
        provider: &provider, observer: &observer,
        diagnostics: log, process: 7, cpu: 0, at: { 50 })
      XCTAssertEqual(outcome, .resumeUser)
      XCTAssertEqual(x64.rax, 0)
    }
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(observer.entries, 1)
    XCTAssertEqual(observer.exits, 1)
    XCTAssertEqual(observer.numbers, [TarwinCall.handleClose, TarwinCall.handleClose])
    XCTAssertTrue(reports(log).isEmpty)
  }

  /// A saved PC too malformed to reconstruct still terminates and is logged
  /// as raw evidence rather than being silently aligned into a false address.
  func testMalformedSavedPCIsRawDiagnosticEvidence() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var arm = [UInt64](repeating: 0, count: 31)
      arm[16] = TarwinCall.handleClose
      arm.withUnsafeMutableBufferPointer { frame in
        let outcome = dispatchExactArm64EL0WithDiagnostics(
          esr: UInt64(0x15) << 26 | (1 << 25), spsr: 0, elr: 0x5001,
          gprs: frame, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, diagnostics: log, process: 8, cpu: 0, at: { 45 })
        XCTAssertEqual(outcome, .terminateBadOrigin)
      }
    }
    XCTAssertEqual(reports(log), [
      TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 8, detail: 0x5001)!
    ])
  }

  /// Successful terminal exit is not an error diagnostic even though it
  /// consumes the caller, and non-system synchronous exceptions are outside
  /// the system-call diagnostic contract entirely.
  func testTerminalExitAndNonSystemExceptionsWriteNoDiagnostic() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var x64 = X64SyscallFrame()
      x64.rax = TarwinCall.processExit
      x64.rcx = library.lowerBound + 2
      let terminal = dispatchExactX64SyscallWithDiagnostics(
        frame: &x64, libraryCode: library, userRange: user, scratch: words,
        provider: &provider, diagnostics: log, process: 7, cpu: 0, at: { 60 })
      XCTAssertEqual(terminal, .stopCaller)

      var arm = [UInt64](repeating: 0, count: 31)
      arm.withUnsafeMutableBufferPointer { frame in
        let other = dispatchExactArm64EL0WithDiagnostics(
          esr: 0, spsr: 0, elr: 0x5004,
          gprs: frame, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, diagnostics: log, process: 7, cpu: 0, at: { 61 })
        XCTAssertEqual(other, .otherSynchronousException)
      }
    }
    XCTAssertTrue(reports(log).isEmpty)
  }

  /// Scale evidence for the mandatory termination path: reporting remains
  /// bounded detached-ring work and the adapter itself performs no unbounded
  /// scan or allocation as bad-origin traps accumulate. This prints best CPU
  /// cost rather than enforcing shared-machine wall time.
  func testBadOriginDiagnosticEntryBenchmark() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    XCTAssertTrue(log.loggerDetached(cpu: 0))
    var provider = EntryProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    var x64 = X64SyscallFrame()
    x64.rax = TarwinCall.handleClose
    x64.rcx = 0x5002

    var best = UInt64.max
    for _ in 0..<5 {
      let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      scratch.withUnsafeMutableBufferPointer { words in
        for index in 0..<2_048 {
          x64.rcx = 0x5002 + UInt64(index & 1) * 2
          _ = dispatchExactX64SyscallWithDiagnostics(
            frame: &x64, libraryCode: library, userRange: user, scratch: words,
            provider: &provider, diagnostics: log, process: 7, cpu: 0,
            at: { UInt64(index) })
        }
      }
      best = min(best, clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
    }
    print("SystemCallEntryTests.badOriginDiagnostics: \(Double(best) / 2_048) ns per trap")
    XCTAssertEqual(provider.invoked, 0)
  }

  /// Production architecture entries share the exact entries' mandatory
  /// diagnostic edge while bootstrap and trap evidence migrate to exact
  /// dispatch: every out-of-library call writes one report and invokes nothing.
  func testProductionBadOriginOnEveryArchitectureReachesCanonicalLog() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var arm = [UInt64](repeating: 0, count: 31)
      arm[16] = TarwinCall.handleClose
      arm.withUnsafeMutableBufferPointer { frame in
        XCTAssertEqual(
          dispatchArm64EL0WithDiagnostics(
            esr: UInt64(0x15) << 26 | (1 << 25), spsr: 0, elr: 0x5004,
            gprs: frame, libraryCode: library, userRange: user, scratch: words,
            provider: &provider, diagnostics: log, process: 0x2345, cpu: 0, at: { 70 }),
          .terminateBadOrigin)
      }

      var x64 = X64SyscallFrame()
      x64.rax = TarwinCall.handleClose
      x64.rcx = 0x5002
      XCTAssertEqual(
        dispatchX64SyscallWithDiagnostics(
          frame: &x64, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, diagnostics: log, process: 0x2345, cpu: 0, at: { 71 }),
        .terminateBadOrigin)

      var rv = [UInt64](repeating: 0, count: 32)
      rv[17] = TarwinCall.handleClose
      rv.withUnsafeMutableBufferPointer { frame in
        XCTAssertEqual(
          dispatchRv64EL0WithDiagnostics(
            scause: 8, sstatus: 0, sepc: 0x5000,
            gprs: frame, libraryCode: library, userRange: user, scratch: words,
            provider: &provider, diagnostics: log, process: 0x2345, cpu: 0, at: { 72 }),
          .terminateBadOrigin)
      }
    }
    XCTAssertEqual(provider.invoked, 0)
    XCTAssertEqual(reports(log).count, 3)
    XCTAssertTrue(reports(log).allSatisfy {
      $0.diagnostic == .systemCallOutsideLibTessera && $0.subject == 0x2345 && $0.detail == 0x5000
    })
  }

  /// An observed valid production call keeps its observer pair and result
  /// mutation, and a non-system production trap writes no diagnostic. The
  /// adapters never broaden evidence beyond the terminal origin edge.
  func testProductionObservedCallAndNonSystemTrapWriteNoDiagnostic() {
    let (log, storage) = makeLog()
    defer { storage.deallocate() }
    var provider = EntryProvider()
    var observer = EntryObserver()
    var scratch = [UInt64](repeating: 0, count: 8)
    scratch.withUnsafeMutableBufferPointer { words in
      var x64 = X64SyscallFrame()
      x64.rax = TarwinCall.handleClose
      x64.rcx = library.lowerBound + 2
      XCTAssertEqual(
        dispatchX64SyscallWithDiagnostics(
          frame: &x64, libraryCode: library, userRange: user, scratch: words,
          provider: &provider, observer: &observer,
          diagnostics: log, process: 9, cpu: 0, at: { 80 }),
        .resumeUser)
      XCTAssertEqual(x64.rax, 0)

      var rv = [UInt64](repeating: 0, count: 32)
      rv.withUnsafeMutableBufferPointer { frame in
        XCTAssertEqual(
          dispatchRv64EL0WithDiagnostics(
            scause: 2, sstatus: 0, sepc: 0x5000,
            gprs: frame, libraryCode: library, userRange: user, scratch: words,
            provider: &provider, observer: &observer,
            diagnostics: log, process: 9, cpu: 0, at: { 81 }),
          .otherSynchronousException)
      }
    }
    XCTAssertEqual(provider.invoked, 1)
    XCTAssertEqual(observer.entries, 1)
    XCTAssertEqual(observer.exits, 1)
    XCTAssertTrue(reports(log).isEmpty)
  }
}
