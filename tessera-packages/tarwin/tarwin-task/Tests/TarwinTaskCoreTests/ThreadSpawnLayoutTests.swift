import TarwinTaskCore
import XCTest

final class ThreadSpawnLayoutTests: XCTestCase {
  func testSpawnLayoutRoundsAndRaisesGuardWithoutInventingDefaults() {
    XCTAssertNil(ThreadSpawnLayout(isa: .aarch64, stackSize: 0, guardSize: 65_536))
    XCTAssertNil(ThreadSpawnLayout(isa: .aarch64, stackSize: 65_536, guardSize: 0))
    let small = ThreadSpawnLayout(isa: .aarch64, stackSize: 1, guardSize: 16_384)
    XCTAssertEqual(small?.userStackBytes, 16_384)
    XCTAssertEqual(small?.userGuardBytes, 65_536)
    XCTAssertEqual(small?.shadowStackBytes, 16_384)
    XCTAssertEqual(small?.threadControlBytes, 16_384)
    XCTAssertEqual(small?.mappedBytes, 32_768)
    XCTAssertEqual(small?.reservedBytes, 98_304)

    let large = ThreadSpawnLayout(isa: .aarch64, stackSize: 8 * 16_384, guardSize: 65_536)
    XCTAssertEqual(large?.userStackBytes, 8 * 16_384)
    XCTAssertEqual(large?.shadowStackBytes, 16_384)
    let bigger = ThreadSpawnLayout(isa: .aarch64, stackSize: 9 * 16_384, guardSize: 65_536)
    XCTAssertEqual(bigger?.shadowStackBytes, 32_768)
  }

  func testContractUsesGuardStackTcbLayoutAndClearsNoAuthorityIntoFrame() {
    let layout = ThreadSpawnLayout(isa: .aarch64, stackSize: 65_536, guardSize: 65_536)
    let contract = layout?.contract(regionBase: 0x10_0000, entry: 0x4000, argument: 99)
    XCTAssertNotNil(contract)
    XCTAssertEqual(contract?.phase, .suspended)
    XCTAssertEqual(contract?.entry, 0x4000)
    XCTAssertEqual(contract?.argument, 99)
    XCTAssertEqual(contract?.userGuardBytes, 65_536)
    XCTAssertEqual(contract?.userStackBase, 0x11_0000)
    XCTAssertEqual(contract?.stackPointer, 0x12_0000)
    XCTAssertEqual(contract?.tcb, 0x12_0000)
    XCTAssertEqual(contract?.userStackBytes, 65_536)

    let x64 = ThreadSpawnLayout(isa: .x64, stackSize: 65_536, guardSize: 65_536)?
      .contract(regionBase: 0x10_0000, entry: 0x4000, argument: 99)
    XCTAssertEqual(x64?.stackPointer, 0x12_0000 - 8)
    XCTAssertEqual(x64?.tcb, 0x12_0000)
  }

  func testMalformedPlacementAndOverflowAreRejected() {
    let layout = ThreadSpawnLayout(isa: .aarch64, stackSize: 65_536, guardSize: 65_536)
    XCTAssertNil(layout?.contract(regionBase: 8, entry: 1, argument: 2))
    XCTAssertNil(layout?.contract(regionBase: UInt64.max - 16_384, entry: 1, argument: 2))
    XCTAssertNil(ThreadSpawnLayout(isa: .aarch64, stackSize: .max, guardSize: 65_536))
  }
}
