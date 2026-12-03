import TarwinDeviceKit
import UsbHost
import XCTest

/// The controller is hardware in the driver's slot. Whatever its registers
/// and its memory say, bring-up ends, in bounded time, without a trap.
final class HostileControllerTests: XCTestCase {
  private final class Script: MmioRegisterBackend, UsbDmaMemory, UsbDelay, @unchecked Sendable {
    var state: UInt64
    let fixed: UInt64?
    var byteCount: UInt64
    var accesses = 0
    var waited: UInt64 = 0
    var next: UInt64 = 0x1000
    /// Sound capability registers, so bring-up gets as far as the parts
    /// that trust nothing else.
    var plausible = false
    init(seed: UInt64, fixed: UInt64?, byteCount: UInt64) {
      state = seed
      self.fixed = fixed
      self.byteCount = byteCount
    }
    func random() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 11 | state << 53
    }
    func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<
      UInt64, DriverError
    > {
      accesses += 1
      precondition(offset + 4 <= byteCount, "read outside the register block")
      if plausible {
        switch offset {
        case 0x00: return .success(0x0100_0040)
        case 0x04: return .success(0x0400_0008)
        case 0x08: return .success(random() & 0xffff_ffff)
        case 0x10: return .success(random() & 0xffff_0004 | 1)
        case 0x14: return .success(0x2000)
        case 0x18: return .success(0x1000)
        default: break
        }
        // Reads alternate between everything-set and everything-clear often
        // enough that each bounded wait for a bit ends either way.
        switch random() % 4 {
        case 0: return .success(0)
        case 1: return .success(0xffff_ffff & ~(1 << 2 | 1 << 12))
        default: break
        }
      }
      return .success((fixed ?? random()) & 0xffff_ffff)
    }
    func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
      -> Result<Void, DriverError>
    {
      accesses += 1
      precondition(offset + 4 <= byteCount, "write outside the register block")
      return .success(())
    }
    func wait(microseconds: UInt64) { waited += microseconds }
    func allocate(bytes: Int) -> Result<UInt64, DriverError> {
      next += UInt64(bytes)
      return .success(next - UInt64(bytes))
    }
    func release(_ address: UInt64, bytes: Int) {}
    func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError> {
      .success((0..<count).map { _ in UInt8(truncatingIfNeeded: fixed ?? random()) })
    }
    func write(_ address: UInt64, _ bytes: [UInt8]) -> Result<Void, DriverError> { .success(()) }
  }

  func testArbitraryRegistersNeverTrapOrHang() {
    var cases: [Script] = [
      Script(seed: 0, fixed: 0, byteCount: 0x4000),
      Script(seed: 0, fixed: 0xffff_ffff, byteCount: 0x4000),
      Script(seed: 0, fixed: 0x0100_0040, byteCount: 0x40),
      Script(seed: 0, fixed: 0, byteCount: 8),
    ]
    for seed in 1...400 as ClosedRange<UInt64> {
      cases.append(Script(seed: seed, fixed: nil, byteCount: 0x400 << (seed % 8)))
    }
    for seed in 1...200 as ClosedRange<UInt64> {
      let script = Script(seed: seed &* 977, fixed: nil, byteCount: 0x4000)
      script.plausible = true
      cases.append(script)
    }
    var came = 0
    for script in cases {
      // Whether it comes up or not, it must then answer service calls
      // without trapping on what the "event ring" holds.
      if let controller = try? XHCIController(registers: script, memory: script, delay: script) {
        came += 1
        for _ in 0..<4 { _ = controller.service() }
        // Nor on what it reads while being put to sleep and woken.
        for slot in 1...4 as ClosedRange<UInt8> {
          _ = controller.suspend(slot: slot, remoteWakeup: true)
          _ = controller.resume(slot: slot)
        }
        for _ in 0..<2 {
          _ = controller.suspendController(
            wake: UsbWakePolicy(remoteWakeup: true, connection: true))
          _ = controller.resumeController()
          _ = controller.service()
        }
      }
      XCTAssertLessThan(script.accesses, 2_000_000)
    }
    XCTAssertGreaterThan(came, 0, "no script got past bring-up, so nothing after it was exercised")
  }
}
