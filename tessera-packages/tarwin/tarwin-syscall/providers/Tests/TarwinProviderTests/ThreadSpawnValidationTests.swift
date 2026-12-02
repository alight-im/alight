import XCTest
import TarwinABI
import TarwinKernelCalls
import TarwinSyscall

private final class SpawnNameFixture: ThreadSpawnContext {
  let userRange: Range<UInt64> = 0x1000..<0x10000
  var memory = [UInt8](repeating: 0, count: 0xf000)
  var spawns = 0

  func readBytes(from address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard address >= userRange.lowerBound,
      address - userRange.lowerBound + UInt64(bytes.count) <= UInt64(memory.count)
    else { return false }
    let offset = Int(address - userRange.lowerBound)
    for i in bytes.indices { bytes[i] = memory[offset + i] }
    return true
  }

  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome {
    spawns += 1
    return .spawned(91)
  }

  func writeOptions(nameBytes: [UInt8]) {
    let options = 0
    let nameAddress: UInt64 = 0x2000
    var fields: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 2, nameAddress, UInt64(nameBytes.count))
    withUnsafeBytes(of: &fields) { raw in
      for i in 0..<40 { memory[options + i] = raw[i] }
    }
    let nameOffset = Int(nameAddress - userRange.lowerBound)
    for i in 0..<64 { memory[nameOffset + i] = 0 }
    for (i, byte) in nameBytes.enumerated() { memory[nameOffset + i] = byte }
  }
}

final class ThreadSpawnValidationTests: XCTestCase {
  func testSpawnNameMustBeValidUTF8BeforeCreation() {
    let fixture = SpawnNameFixture()
    fixture.writeOptions(nameBytes: [0xff])
    var calls = ThreadSpawnCalls(context: fixture)
    let invalid = [UInt64(0x4000), 0, 0x1000].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadSpawn, words: $0)
    }
    XCTAssertEqual(invalid.code, 1)
    XCTAssertEqual(fixture.spawns, 0)

    fixture.writeOptions(nameBytes: Array("hé☃".utf8))
    let valid = [UInt64(0x4000), 0, 0x1000].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.threadSpawn, words: $0)
    }
    XCTAssertEqual(valid.status, 0)
    XCTAssertEqual(valid.first, 91)
    XCTAssertEqual(fixture.spawns, 1)
  }
}
