import TarwinABI
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of-several thread-CPU time of `body`, so a preempted batch on a
/// shared machine does not decide the result. Prints nanoseconds per call.
private func report(_ name: String, calls: Int, _ body: () -> Void) {
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() - start)
  }
  print("DispatchBenchmarks.\(name): \(Double(best) / Double(calls)) ns per call")
}

/// A provider that owns one register-only call and one call with a tail.
private struct EchoProvider: CallProvider {
  var sum: UInt64 = 0

  func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.handleClose: 1
    case TarwinCall.handleCloseMany: 9
    default: nil
    }
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    for index in destination.indices { destination[index] = address &+ UInt64(index) }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    sum &+= words[words.count - 1]
    return CallResult(first: words[0])
  }
}

/// Section 10.2: the cost of one trap's dispatch, from the saved registers to
/// the provider and back, through the gate and through an architecture's
/// entry function.
final class DispatchBenchmarks: XCTestCase {
  private let calls = 2_000_000

  func testRegisterOnlyDispatchBenchmark() {
    var provider = EchoProvider()
    var scratch = [UInt64](repeating: 0, count: 16)
    var returned = 0
    let calls = calls
    report("registerOnly", calls: calls) {
      scratch.withUnsafeMutableBufferPointer { buffer in
        for index in 0..<calls {
          if case .returned(let result) = dispatchCall(
            isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x2000,
            userRange: 0x1_0000..<0x2_0000, number: TarwinCall.handleClose,
            registers: CallRegisters(UInt64(index)), scratch: buffer, provider: &provider),
            result.first == UInt64(index)
          {
            returned += 1
          }
        }
      }
    }
    XCTAssertEqual(returned % calls, 0)
    XCTAssertGreaterThan(returned, 0)
  }

  func testTailDispatchBenchmark() {
    var provider = EchoProvider()
    var scratch = [UInt64](repeating: 0, count: 16)
    var returned = 0
    let calls = calls
    report("tail", calls: calls) {
      scratch.withUnsafeMutableBufferPointer { buffer in
        for index in 0..<calls {
          if case .returned(let result) = dispatchCall(
            isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
            userRange: 0x1_0000..<0x2_0000, number: TarwinCall.handleCloseMany,
            registers: CallRegisters(UInt64(index), 2, 3, 4, 5, 0x1_0008), scratch: buffer,
            provider: &provider),
            result.first == UInt64(index)
          {
            returned += 1
          }
        }
      }
    }
    XCTAssertEqual(returned % calls, 0)
    XCTAssertGreaterThan(returned, 0)
  }

  /// The same register-only call with an observer that counts: the cost a
  /// trace class or an attached probe starts from.
  func testObservedDispatchBenchmark() {
    struct Counter: CallObserver {
      var entries = 0
      var exits = 0
      mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
        entries += 1
      }
      mutating func callExited(
        number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
      ) {
        exits += 1
      }
    }
    var provider = EchoProvider()
    var observer = Counter()
    var scratch = [UInt64](repeating: 0, count: 16)
    let calls = calls
    report("observed", calls: calls) {
      scratch.withUnsafeMutableBufferPointer { buffer in
        for index in 0..<calls {
          _ = dispatchCall(
            isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x2000,
            userRange: 0x1_0000..<0x2_0000, number: TarwinCall.handleClose,
            registers: CallRegisters(UInt64(index)), scratch: buffer, provider: &provider,
            observer: &observer)
        }
      }
    }
    XCTAssertEqual(observer.entries, observer.exits)
    XCTAssertGreaterThan(observer.entries, 0)
  }

  func testArm64TrapDispatchBenchmark() {
    var provider = EchoProvider()
    var scratch = [UInt64](repeating: 0, count: 16)
    var gprs = [UInt64](repeating: 0, count: 31)
    var resumed = 0
    let calls = calls
    report("arm64Trap", calls: calls) {
      scratch.withUnsafeMutableBufferPointer { buffer in
        gprs.withUnsafeMutableBufferPointer { registers in
          for index in 0..<calls {
            registers[0] = UInt64(index)
            registers[16] = TarwinCall.handleClose
            if dispatchArm64EL0(
              esr: 0x15 << 26 | 1 << 25, spsr: 0, elr: 0x1004, gprs: registers,
              libraryCode: 0x1000..<0x2000, userRange: 0x1_0000..<0x2_0000, scratch: buffer,
              provider: &provider) == .resumeEL0
            {
              resumed += 1
            }
          }
        }
      }
    }
    XCTAssertEqual(resumed % calls, 0)
    XCTAssertGreaterThan(resumed, 0)
  }

  /// Section 10.3: a large user copy through the single accessors and through
  /// a primitive's own copy routine, per byte copied.
  func testUserByteCopyBenchmark() {
    let size = 1 << 20
    let user = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 8)
    let kernel = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 8)
    defer {
      user.deallocate()
      kernel.deallocate()
    }
    for index in 0..<size { user[index] = UInt8(truncatingIfNeeded: index) }
    let base = UInt64(UInt(bitPattern: user.baseAddress!))
    let range = base..<(base + UInt64(size))
    let single = SingleAccessors(base: user.baseAddress!)
    let routine = CopyRoutine(base: user.baseAddress!)
    var copied = true
    report("copyFromUser single accessors, per byte", calls: size * 8) {
      for _ in 0..<8 {
        copied =
          copyBytesFromUser(from: base, into: kernel, range: range, primitive: single) && copied
      }
    }
    report("copyFromUser copy routine, per byte", calls: size * 8) {
      for _ in 0..<8 {
        copied =
          copyBytesFromUser(from: base, into: kernel, range: range, primitive: routine) && copied
      }
    }
    report("copyToUser copy routine, per byte", calls: size * 8) {
      for _ in 0..<8 {
        copied =
          copyBytesToUser(
            to: base, from: UnsafeRawBufferPointer(kernel), range: range, primitive: routine)
          && copied
      }
    }
    XCTAssertTrue(copied)
    XCTAssertEqual(kernel[size - 1], UInt8(truncatingIfNeeded: size - 1))
  }
}

/// User memory behind the byte and word accessors only.
private struct SingleAccessors: UserCopyPrimitive {
  let base: UnsafeMutableRawPointer
  func loadUserByte(from address: UInt64) -> UInt8? {
    UnsafeRawPointer(bitPattern: UInt(address))!.load(as: UInt8.self)
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    UnsafeMutableRawPointer(bitPattern: UInt(address))!.storeBytes(of: value, as: UInt8.self)
    return true
  }
  func loadUserWord(from address: UInt64) -> UInt64? {
    UnsafeRawPointer(bitPattern: UInt(address))!.loadUnaligned(as: UInt64.self)
  }
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    UnsafeMutableRawPointer(bitPattern: UInt(address))!.storeBytes(of: value, as: UInt64.self)
    return true
  }
}

/// The same memory behind a whole-copy routine, as an architecture supplies.
private struct CopyRoutine: UserCopyPrimitive {
  let base: UnsafeMutableRawPointer
  func loadUserByte(from address: UInt64) -> UInt8? {
    UnsafeRawPointer(bitPattern: UInt(address))!.load(as: UInt8.self)
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    UnsafeMutableRawPointer(bitPattern: UInt(address))!.storeBytes(of: value, as: UInt8.self)
    return true
  }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    destination.copyMemory(
      from: UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(address)), count: destination.count))
    return true
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: source.count
    ).copyMemory(from: source)
    return true
  }
}
