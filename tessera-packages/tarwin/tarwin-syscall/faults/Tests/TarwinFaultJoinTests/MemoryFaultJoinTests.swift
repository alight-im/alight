import Darwin
import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinFaultJoin
import TarwinMM
import TarwinMMVirt
import TarwinObject
import XCTest

final class MemoryFaultJoinTests: XCTestCase {
  /// The architecture ports and TarwinMM agree behaviorally: every decoded
  /// access/origin/cause enters the canonical fault unchanged rather than
  /// being re-decoded or guessed in the composition.
  func testArchitectureFaultTuplesJoinTarwinMMExactly() {
    let arm = ArmMemoryFault(
      address: 0x1234_5000, access: .write, origin: .kernelUserCopy, cause: .tagCheck,
      guardedControlStack: true, copyFixup: 0xabcd)
    XCTAssertEqual(
      tarwinPageFault(arm),
      PageFault(address: 0x1234_5000, access: .write, origin: .kernelUserCopy, cause: .tagCheck))

    let x64 = X64MemoryFault(
      address: 0x2234_6000, access: .execute, origin: .user, cause: .permission,
      shadowStack: true, protectionKey: true, copyFixup: 0)
    XCTAssertEqual(
      tarwinPageFault(x64),
      PageFault(address: 0x2234_6000, access: .execute, origin: .user, cause: .permission))

    let rv = RvMemoryFault(
      address: 0x3234_7000, access: .read, origin: .kernel, cause: .translation,
      shadowStack: false, copyFixup: 0)
    XCTAssertEqual(
      tarwinPageFault(rv),
      PageFault(address: 0x3234_7000, access: .read, origin: .kernel, cause: .translation))
  }

  /// Ordinary memory failures become the exact §11.4 memory causes; only a
  /// guard below the faulting thread's own stack is stack overflow, while a
  /// guard of any other mapping remains an unmapped access.
  func testMemoryExceptionKindsBecomeExactExceptionCauses() {
    let address: UInt64 = 0x4000
    XCTAssertEqual(
      tarwinExceptionCause(for: PageFaultException(kind: .pageNotMapped, address: address)),
      .pageNotMapped)
    XCTAssertEqual(
      tarwinExceptionCause(for: PageFaultException(kind: .permission, address: address)),
      .permission)
    XCTAssertEqual(
      tarwinExceptionCause(for: PageFaultException(kind: .tagCheck, address: address)),
      .tagCheck)
    XCTAssertEqual(
      tarwinExceptionCause(
        for: PageFaultException(kind: .guardBelow, address: address, guardedMappingBase: 0x8000),
        guardedMappingIsFaultingThreadStack: true),
      .stackOverflowGuard)
    XCTAssertEqual(
      tarwinExceptionCause(
        for: PageFaultException(kind: .guardBelow, address: address, guardedMappingBase: 0x8000),
        guardedMappingIsFaultingThreadStack: false),
      .pageNotMapped)
    XCTAssertEqual(
      tarwinExceptionCause(for: PageFaultException(kind: .guardAbove, address: address)),
      .pageNotMapped)
  }

  /// The production virt coordinator's parallel exception encoding is
  /// revalidated rather than copied blindly, and then follows the same guard
  /// ownership behavior as the canonical memory-manager form.
  func testVirtFaultExceptionJoinsCanonicalCause() {
    let virt = VirtFaultException(kind: .guardBelow, address: 0x6100, guardedMappingBase: 0x8000)
    XCTAssertEqual(
      tarwinPageFaultException(virt),
      PageFaultException(kind: .guardBelow, address: 0x6100, guardedMappingBase: 0x8000))
    XCTAssertEqual(
      tarwinExceptionCause(forVirt: virt, guardedMappingIsFaultingThreadStack: true),
      .stackOverflowGuard)
    XCTAssertNil(tarwinExceptionCause(forVirt: VirtFaultException(kind: .backingFailure, address: 1)))
  }

  /// Architecture control-stack evidence refines the outcome on every port.
  /// It is never erased by the memory manager's more general permission or
  /// unmapped classification.
  func testShadowStackEvidenceTakesPrecedenceOnEveryArchitecture() {
    let exception = PageFaultException(kind: .permission, address: 0x9000)
    let arm = ArmMemoryFault(
      address: 0x9000, access: .write, origin: .user, cause: .permission,
      guardedControlStack: true)
    let x64 = X64MemoryFault(
      address: 0x9000, access: .write, origin: .user, cause: .permission,
      shadowStack: true)
    let rv = RvMemoryFault(
      address: 0x9000, access: .write, origin: .user, cause: .permission,
      shadowStack: true)
    XCTAssertEqual(tarwinExceptionCause(for: exception, armFault: arm), .shadowStack)
    XCTAssertEqual(tarwinExceptionCause(for: exception, x64Fault: x64), .shadowStack)
    XCTAssertEqual(tarwinExceptionCause(for: exception, rvFault: rv), .shadowStack)
  }

  /// A backing failure is neither coerced into a false user-memory exception
  /// nor conflated with malformed evidence: it remains a distinct policy
  /// outcome for the composition's backing-error or memory-error owner.
  func testBackingFailureIsNotAUserExceptionCause() {
    let failure = PageFaultException(kind: .backingFailure, address: 0x5000)
    XCTAssertEqual(tarwinExceptionResolution(for: failure), .backingFailure)
    XCTAssertNil(tarwinExceptionCause(for: failure))
  }

  /// The join is constant-time fixed work even when faults are processed at
  /// scale: no allocation, lookup table, scan or dependence on history. This
  /// prints CPU cost rather than enforcing shared-machine wall time.
  func testFaultJoinBenchmark() {
    var best = UInt64.max
    var accepted: UInt64 = 0
    for _ in 0..<5 {
      let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      for index in 0..<65_536 {
        let fault = X64MemoryFault(
          address: 0x1000 + UInt64(index & 0xfff) * 4096,
          access: index & 1 == 0 ? .read : .write,
          origin: .user,
          cause: index & 2 == 0 ? .translation : .permission,
          shadowStack: index & 3 == 3)
        if let pageFault = tarwinPageFault(fault) {
          let exception = PageFaultException(
            kind: pageFault.cause == .translation ? .pageNotMapped : .permission,
            address: pageFault.address)
          if tarwinExceptionCause(for: exception, x64Fault: fault) != nil { accepted += 1 }
        }
      }
      best = min(best, clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
    }
    print("MemoryFaultJoinTests.joinCost: \(Double(best) / 65_536) ns per fault")
    XCTAssertGreaterThan(accepted, 0)
  }
}
