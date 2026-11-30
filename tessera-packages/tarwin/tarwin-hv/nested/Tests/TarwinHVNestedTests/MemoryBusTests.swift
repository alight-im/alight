import XCTest
@testable import TarwinHVNested

final class MemoryBusTests: XCTestCase {
  func testPageSpanningStoreIsLittleEndianAcrossBothPages() {
    let (memory, stage2) = makeIdentityMachine()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)

    XCTAssertNil(bus.store(address: 0xffe, width: 8, value: 0x1122_3344_5566_7788))

    XCTAssertEqual(
      Array(memory.bytes[0xffe...0x1005]),
      [0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
  }

  func testFailedSecondHalfOfGuestStoreRestoresTheFirstHalf() {
    let (memory, stage2) = makeIdentityMachine()
    memory.writeInstruction(0, .move(register: 0, value: 0x1122_3344_5566_7788))
    memory.writeInstruction(16, .move(register: 1, value: 0xffc))
    memory.writeInstruction(32, .store(register: 0, base: 1, offset: 0, width: 8))
    memory.writeInstruction(48, .shutdown)
    let original: [UInt8] = [0xa0, 0xa1, 0xa2, 0xa3, 0xb0, 0xb1, 0xb2, 0xb3]
    memory.writeBytes(0xffc, original)
    memory.failingByteStores.insert(0x1000)

    var state = TVISAGuestState()
    var hardware = TestHardware()
    var interpreter = TVISAInterpreter()
    let bus = NestedTranslatedMemoryBus(mode: .direct, memory: memory, stage2: stage2)
    let exit = interpreter.run(state: &state, memory: bus, hardware: &hardware)

    guard case .memoryFault(let fault) = exit else {
      XCTFail("expected the span's second-page memory fault, got \(exit)")
      return
    }
    XCTAssertEqual(fault.address, 0x1000)
    XCTAssertEqual(fault.operation, .write)
    XCTAssertEqual(fault.width, 8)
    XCTAssertEqual(fault.register, 0)
    XCTAssertEqual(fault.value, 0x1122_3344_5566_7788)
    XCTAssertEqual(Array(memory.bytes[0xffc...0x1003]), original)
    XCTAssertEqual(state.pc, 32)
    XCTAssertEqual(state.executed, 2)
  }
}
