import Darwin
import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinFaultJoin
import TarwinObject
import XCTest

final class ControlFaultJoinTests: XCTestCase {
  private func site(_ table: [UInt64: UInt16]) -> (UInt64) -> UInt16? {
    { table[$0] }
  }

  /// Every §11.4-named non-memory cause joins exactly on each architecture:
  /// alignment, undefined instruction, breakpoint, control flow and shadow
  /// stack — plus aarch64's direct synchronous tag-check classification.
  func testNamedControlFaultsBecomeExactExceptionCauses() {
    for pc: UInt64 in [0x1000, 0xdead0000] {
      XCTAssertEqual(tarwinControlFaultCause(armFault: .alignment, at: pc), .alignment)
      XCTAssertEqual(tarwinControlFaultCause(armFault: .controlFlow, at: pc), .controlFlow)
      XCTAssertEqual(tarwinControlFaultCause(armFault: .shadowStack, at: pc), .shadowStack)
      XCTAssertEqual(tarwinControlFaultCause(armFault: .debug, at: pc), .breakpoint)
      XCTAssertEqual(tarwinControlFaultCause(armFault: .undefinedInstruction, at: pc), .undefinedInstruction)
    }
    XCTAssertEqual(tarwinControlFaultCause(armFault: ArmUserExceptionKind.tagCheck, at: 0x4000), .tagCheck)
  }

  /// A trap-capable fault at a registered `.tirtrap` site is the site's own
  /// TIR trap, never the plain architectural cause — on all three
  /// architectures and for both trap-instruction-capable kinds.
  func testTrapSiteLookupTakesPrecedenceOverPlainCause() {
    let table = site([0x5200: 12, 0x5300: 14, 0x5400: 77])
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.debug, at: 0x5200, trapSite: table),
      .tirTrap(code: 12))
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.undefinedInstruction, at: 0x5300, trapSite: table),
      .tirTrap(code: 14))
    XCTAssertEqual(
      tarwinControlFaultCause(x64Fault: X64UserExceptionKind.undefinedInstruction, at: 0x5400, trapSite: table),
      .tirTrap(code: 77))
    XCTAssertEqual(
      tarwinControlFaultCause(x64Fault: X64UserExceptionKind.debug, at: 0x5200, trapSite: table),
      .tirTrap(code: 12))
    XCTAssertEqual(
      tarwinControlFaultCause(rvFault: RvUserExceptionKind.debug, at: 0x5300, trapSite: table),
      .tirTrap(code: 14))
    XCTAssertEqual(
      tarwinControlFaultCause(rvFault: RvUserExceptionKind.undefinedInstruction, at: 0x5400, trapSite: table),
      .tirTrap(code: 77))
  }

  /// The lookup is exact: a program counter one byte off the site, or a
  /// trap-capable fault with no table at all, stays the plain cause.
  func testTrapSiteLookupIsExact() {
    let table = site([0x5200: 12])
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.debug, at: 0x5201, trapSite: table), .breakpoint)
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.debug, at: 0x51ff, trapSite: table), .breakpoint)
    XCTAssertEqual(tarwinControlFaultCause(armFault: ArmUserExceptionKind.debug, at: 0x5200), .breakpoint)
  }

  /// Non-trap-capable kinds never consult the table: a control-flow or
  /// shadow-stack fault whose program counter coincides with a registered
  /// trap site keeps its architectural cause.
  func testNonTrapKindsNeverConsultTrapTable() {
    let table = site([0x5200: 12])
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.controlFlow, at: 0x5200, trapSite: table),
      .controlFlow)
    XCTAssertEqual(
      tarwinControlFaultCause(x64Fault: X64UserExceptionKind.shadowStack, at: 0x5200, trapSite: table),
      .shadowStack)
    XCTAssertEqual(
      tarwinControlFaultCause(rvFault: RvUserExceptionKind.alignment, at: 0x5200, trapSite: table),
      .alignment)
  }

  /// A zero table code cannot name a TIR runtime check under the wire
  /// contract; it falls through to the plain architectural cause rather
  /// than producing malformed exception evidence.
  func testZeroTrapCodeFallsThroughToPlainCause() {
    let table = site([0x5200: 0])
    XCTAssertEqual(
      tarwinControlFaultCause(armFault: ArmUserExceptionKind.debug, at: 0x5200, trapSite: table), .breakpoint)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.undefinedInstruction, at: 0x5200, trapSite: table),
      .exception(.undefinedInstruction))
  }

  /// Memory faults must reach the memory manager, not this join: abort
  /// kinds are unmapped evidence here rather than a guessed cause, on all
  /// three architectures.
  func testMemoryFaultKindsAreMisroutedEvidence() {
    XCTAssertEqual(
      tarwinControlFaultResolution(armFault: ArmUserExceptionKind.instructionAbort, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(armFault: ArmUserExceptionKind.dataAbort, at: 0x1000), .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.instructionAbort, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.dataAbort, at: 0x1000), .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(rvFault: RvUserExceptionKind.instructionAbort, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(rvFault: RvUserExceptionKind.memoryAccess, at: 0x1000), .unmappedEvidence)
  }

  /// Architectural evidence outside §11.4's list is preserved as unmapped
  /// evidence rather than coerced into a named user exception.
  func testUnlistedKindsAreUnmappedEvidence() {
    XCTAssertEqual(
      tarwinControlFaultResolution(armFault: ArmUserExceptionKind.floatingPointAccess, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(armFault: ArmUserExceptionKind.unsupportedAArch32, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(armFault: ArmUserExceptionKind.unknown, at: 0x1000), .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.arithmeticTrap, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.securityViolation, at: 0x1000),
      .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.unknown, at: 0x1000), .unmappedEvidence)
    XCTAssertEqual(
      tarwinControlFaultResolution(rvFault: RvUserExceptionKind.unknown, at: 0x1000), .unmappedEvidence)
    // Even at a trap-site address: unlisted kinds never consult the table.
    let table = site([0x1000: 12])
    XCTAssertEqual(
      tarwinControlFaultResolution(x64Fault: X64UserExceptionKind.arithmeticTrap, at: 0x1000, trapSite: table),
      .unmappedEvidence)
  }

  /// The join is constant-time fixed work: no allocation, lookup table scan
  /// or dependence on history. CPU cost is printed rather than wall-gated.
  func testControlFaultJoinBenchmark() {
    var best = UInt64.max
    var accepted: UInt64 = 0
    let table = site([0x5000: 12])
    for _ in 0..<5 {
      let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      for index in 0..<65_536 {
        let pc = UInt64(0x1000 + (index & 0xfff) * 4)
        let kind: X64UserExceptionKind = index & 1 == 0 ? .debug : .controlFlow
        if case .exception = tarwinControlFaultResolution(x64Fault: kind, at: pc, trapSite: table) {
          accepted &+= 1
        }
      }
      best = min(best, clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
    }
    print("control-fault join: 65536 resolutions best \(best) ns, accepted \(accepted)")
    XCTAssertGreaterThan(accepted, 0)
  }
}
