import XCTest

@testable import TarwinPanic

final class BacktraceTests: XCTestCase {
  private var memory: [UInt64: UInt64] = [:]
  private var reads: [UInt64] = []

  /// Lay a frame record down: caller's frame pointer, then return address.
  private func record(at address: UInt64, next: UInt64, returnAddress: UInt64) {
    memory[address] = next
    memory[address + 8] = returnAddress
  }

  private func walk(
    pc: UInt64 = 0x100, fp: UInt64, stack: StackBounds, interrupted: StackBounds? = nil,
    layout: FrameRecordLayout = .atFramePointer, limit: Int = 64,
    strip: (UInt64) -> UInt64 = { $0 }
  ) -> (pcs: [UInt64], result: BacktraceResult) {
    var pcs: [UInt64] = []
    reads = []
    let result = walkFrames(
      pc: pc, framePointer: fp, stack: stack, interrupted: interrupted, layout: layout,
      limit: limit, strip: strip,
      read: {
        self.reads.append($0)
        return self.memory[$0] ?? 0xdead_dead_dead_dead
      },
      emit: {
        pcs.append($0)
        return true
      })
    return (pcs, result)
  }

  private let stack = StackBounds(low: 0x1_0000, high: 0x1_4000)!
  private let thread = StackBounds(low: 0x8_0000, high: 0x8_4000)!

  private func assertReadsStayInside(_ bounds: [StackBounds], line: UInt = #line) {
    for address in reads {
      XCTAssertTrue(
        bounds.contains { address >= $0.low && address + 8 <= $0.high },
        "read of \(String(address, radix: 16)) outside the stacks", line: line)
    }
  }

  func testWalksAChainToItsTerminator() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100, next: 0x1_1200, returnAddress: 0x300)
    record(at: 0x1_1200, next: 0, returnAddress: 0)
    let (pcs, result) = walk(fp: 0x1_1000, stack: stack)
    XCTAssertEqual(pcs, [0x100, 0x200, 0x300])
    XCTAssertEqual(result, BacktraceResult(frames: 3, truncated: false))
  }

  func testAFramePointerOutsideTheStackIsNeverDereferenced() {
    for fp in [0, 0x9_0000, 0x1_0000 - 8, 0x1_4000 - 8, 0x1_1004, UInt64.max - 7] as [UInt64] {
      let (pcs, result) = walk(fp: fp, stack: stack)
      XCTAssertEqual(pcs, [0x100])
      XCTAssertFalse(result.truncated)
      XCTAssertTrue(reads.isEmpty, "fp \(String(fp, radix: 16))")
    }
  }

  func testACorruptLinkEndsTheWalkInsideTheStack() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100, next: 0x7777_0000, returnAddress: 0x300)
    let (pcs, _) = walk(fp: 0x1_1000, stack: stack)
    XCTAssertEqual(pcs, [0x100, 0x200, 0x300])
    assertReadsStayInside([stack])
  }

  func testALoopingChainTerminates() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100, next: 0x1_1000, returnAddress: 0x300)
    let (pcs, result) = walk(fp: 0x1_1000, stack: stack, limit: 1000)
    XCTAssertEqual(pcs, [0x100, 0x200, 0x300])
    XCTAssertFalse(result.truncated)
    record(at: 0x1_2000, next: 0x1_2000, returnAddress: 0x400)
    XCTAssertEqual(walk(fp: 0x1_2000, stack: stack, limit: 1000).pcs, [0x100, 0x400])
  }

  func testCrossesOnceFromTheInterruptStackToTheInterruptedStack() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100, next: 0x8_1000, returnAddress: 0x300)
    record(at: 0x8_1000, next: 0x8_1100, returnAddress: 0x400)
    // A link back to the interrupt stack is not followed.
    record(at: 0x8_1100, next: 0x1_3000, returnAddress: 0x500)
    record(at: 0x1_3000, next: 0, returnAddress: 0x600)
    let (pcs, _) = walk(fp: 0x1_1000, stack: stack, interrupted: thread)
    XCTAssertEqual(pcs, [0x100, 0x200, 0x300, 0x400, 0x500])
    assertReadsStayInside([stack, thread])
  }

  func testStartsOnTheInterruptedStackWhenTheFramePointerIsThere() {
    record(at: 0x8_1000, next: 0, returnAddress: 0x400)
    record(at: 0, next: 0, returnAddress: 0x999)
    XCTAssertEqual(walk(fp: 0x8_1000, stack: stack, interrupted: thread).pcs, [0x100, 0x400])
  }

  func testTheLimitTruncatesAndSaysSo() {
    var fp: UInt64 = 0x1_1000
    for index in 0..<20 as Range<UInt64> {
      record(at: fp, next: fp + 0x40, returnAddress: 0x1000 + index)
      fp += 0x40
    }
    let (pcs, result) = walk(fp: 0x1_1000, stack: stack, limit: 5)
    XCTAssertEqual(pcs.count, 5)
    XCTAssertEqual(result, BacktraceResult(frames: 5, truncated: true))
    XCTAssertEqual(walk(fp: 0x1_1000, stack: stack, limit: 0).pcs, [])
  }

  func testASinkThatFillsStopsTheWalk() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100, next: 0x1_1200, returnAddress: 0x300)
    var kept: [UInt64] = []
    let result = walkFrames(
      pc: 0x100, framePointer: 0x1_1000, stack: stack, layout: .atFramePointer, limit: 64,
      read: { self.memory[$0] ?? 0 },
      emit: {
        guard kept.count < 2 else { return false }
        kept.append($0)
        return true
      })
    XCTAssertEqual(kept, [0x100, 0x200])
    XCTAssertEqual(result, BacktraceResult(frames: 2, truncated: true))
  }

  func testRecordBelowTheFramePointerLayout() {
    // rv64: the record sits below the address the frame pointer holds.
    record(at: 0x1_1000 - 16, next: 0x1_1100, returnAddress: 0x200)
    record(at: 0x1_1100 - 16, next: 0, returnAddress: 0x300)
    let (pcs, _) = walk(fp: 0x1_1000, stack: stack, layout: .belowFramePointer)
    XCTAssertEqual(pcs, [0x100, 0x200, 0x300])
    XCTAssertEqual(walk(fp: 8, stack: stack, layout: .belowFramePointer).pcs, [0x100])
    // The topmost record may end exactly at the top of the stack.
    record(at: 0x1_4000 - 16, next: 0, returnAddress: 0x700)
    XCTAssertEqual(
      walk(fp: 0x1_4000, stack: stack, layout: .belowFramePointer).pcs, [0x100, 0x700])
    assertReadsStayInside([stack])
  }

  func testReturnAddressesAreStrippedOfTheirSignature() {
    record(at: 0x1_1000, next: 0x1_1100, returnAddress: 0xab00_0000_0000_0200)
    record(at: 0x1_1100, next: 0, returnAddress: 0xcd00_0000_0000_0000)
    let (pcs, _) = walk(fp: 0x1_1000, stack: stack, strip: { $0 & 0x00ff_ffff_ffff_ffff })
    // A return address that is null once stripped ends the chain.
    XCTAssertEqual(pcs, [0x100, 0x200])
  }

  func testStackBoundsMustBeAnAlignedNonEmptyRange() {
    XCTAssertNil(StackBounds(low: 0x2000, high: 0x2000))
    XCTAssertNil(StackBounds(low: 0x3000, high: 0x2000))
    XCTAssertNil(StackBounds(low: 0x2001, high: 0x3000))
    XCTAssertNil(StackBounds(low: 0x2000, high: 0x3004))
  }

  func testAStackTooSmallForAFrameRecordIsNeverDereferenced() {
    let tiny = StackBounds(low: 0, high: 8)!
    let (pcs, result) = walk(fp: 0, stack: tiny)
    XCTAssertEqual(pcs, [0x100])
    XCTAssertFalse(result.truncated)
    XCTAssertTrue(reads.isEmpty)
  }

  /// A deep chain: the walk reads two words per frame and nothing else.
  func testWalkBenchmarkAtFullStackDepth() {
    let deep = StackBounds(low: 0x10_0000, high: 0x10_0000 + 16 * 4096)!
    var table = [UInt64](repeating: 0, count: 2 * 4096)
    for frame in 0..<4095 {
      table[frame * 2] = deep.low + UInt64(frame + 1) * 16
      table[frame * 2 + 1] = 0x4000 + UInt64(frame)
    }
    measure {
      var total = 0
      for _ in 0..<200 {
        total += walkFrames(
          pc: 1, framePointer: deep.low, stack: deep, layout: .atFramePointer, limit: 4096,
          read: { table[Int(($0 - deep.low) / 8)] }, emit: { _ in true }
        ).frames
      }
      XCTAssertEqual(total, 200 * 4096)
    }
  }
}
