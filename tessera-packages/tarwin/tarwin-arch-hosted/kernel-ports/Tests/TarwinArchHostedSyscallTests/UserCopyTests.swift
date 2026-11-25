import TarwinABI
import TarwinArchHostedMachine
import TarwinSyscall
import XCTest

@testable import TarwinArchHostedSyscall

/// A provider whose tail copy must come from `UserCopyProvider`'s hosted
/// primitive, never from the provider itself.
private struct EchoProvider: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? { number == 42 ? 2 : nil }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult(detail: number, first: words[0], second: words[1])
  }
}

/// Section 10.3's copy boundary as it is composed on the hosted machine:
/// the system-call layer's own helpers and provider adapter use the hosted
/// address space, and a faulting user address is an error value.
final class HostedUserCopyTests: XCTestCase {
  /// One user page and the machine it is mapped into. The page granule is
  /// the space's own public one, so the backing allocation is correct on a
  /// 4 KiB or a 16 KiB host.
  private func fixture() throws -> (
    machine: HostedMachine, space: HostedAddressSpace, memory: UnsafeMutableRawPointer
  ) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let memory = UnsafeMutableRawPointer.allocate(
      byteCount: space.pageBytes, alignment: space.pageBytes)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
    do {
      _ = try XCTUnwrap(space.map(0x1_0000, host: memory, pageCount: 1, access: [.read, .write]) ? true : nil)
    } catch {
      memory.deallocate()
      throw error
    }
    return (machine, space, memory)
  }

  func testCopyWordsUsesTheHostedAddressSpaceAndZeroesAfterAFault() throws {
    let (machine, space, memory) = try fixture()
    defer { memory.deallocate() }
    memory.storeBytes(of: UInt64(0x1122_3344_5566_7788).littleEndian, as: UInt64.self)
    memory.advanced(by: 8).storeBytes(of: UInt64(0x99aa_bbcc_ddee_ff00).littleEndian, as: UInt64.self)
    let primitive = HostedUserCopy(machine: machine)

    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      var words = [UInt64](repeating: 0, count: 2)
      words.withUnsafeMutableBufferPointer { destination in
        XCTAssertTrue(
          copyWordsFromUser(
            from: 0x1_0000, into: destination,
            range: 0..<UInt64(HostedAddressSpace.userLimit), primitive: primitive))
      }
      XCTAssertEqual(words, [0x1122_3344_5566_7788, 0x99aa_bbcc_ddee_ff00])

      var failed = [UInt64](repeating: 0xaaaa, count: 2)
      failed.withUnsafeMutableBufferPointer { destination in
        XCTAssertFalse(
          copyWordsFromUser(
            from: 0x1_0000 + UInt64(space.pageBytes) - 8, into: destination,
            range: 0..<UInt64(HostedAddressSpace.userLimit), primitive: primitive),
          "the second word crosses into an unmapped page")
      }
      XCTAssertEqual(failed, [0, 0], "a fault never leaves a partial argument block")
    })
  }

  func testUserCopyProviderCopiesTheTailThroughTheHostedPrimitive() throws {
    let (machine, space, memory) = try fixture()
    defer { memory.deallocate() }
    memory.storeBytes(of: UInt64(7).littleEndian, as: UInt64.self)
    memory.advanced(by: 8).storeBytes(of: UInt64(9).littleEndian, as: UInt64.self)

    var provider = UserCopyProvider(
      domain: EchoProvider(), primitive: HostedUserCopy(machine: machine),
      userRange: 0..<UInt64(HostedAddressSpace.userLimit))
    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      var copied = [UInt64](repeating: 0, count: 2)
      copied.withUnsafeMutableBufferPointer { destination in
        XCTAssertTrue(provider.copyUserWords(from: 0x1_0000, into: destination))
      }
      let result = copied.withUnsafeBufferPointer { provider.invoke(number: 42, words: $0) }
      XCTAssertEqual(result.detail, 42)
      XCTAssertEqual(result.first, 7)
      XCTAssertEqual(result.second, 9)
    })
  }

  func testBulkCopiesAreThePrimitiveTheSystemCallLayerReceives() throws {
    let (machine, space, memory) = try fixture()
    defer { memory.deallocate() }
    let primitive = HostedUserCopy(machine: machine)
    let input = [UInt8](0..<64).map { UInt8($0 ^ 0x5a) }
    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      let written = input.withUnsafeBytes { primitive.storeUserBytes($0, to: 0x1_0020) }
      XCTAssertTrue(written)
      var output = [UInt8](repeating: 0, count: input.count)
      let read = output.withUnsafeMutableBytes { primitive.loadUserBytes(from: 0x1_0020, into: $0) }
      XCTAssertTrue(read)
      XCTAssertEqual(output, input)

      memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
      let outOfRange = input.withUnsafeBytes { primitive.storeUserBytes($0, to: 0x1_0000 + UInt64(space.pageBytes) - 2) }
      XCTAssertFalse(outOfRange, "the store stops at the unmapped second page")
      XCTAssertEqual(memory.load(fromByteOffset: space.pageBytes - 2, as: UInt8.self), input[0])
      XCTAssertEqual(memory.load(fromByteOffset: space.pageBytes - 1, as: UInt8.self), input[1],
        "a hardware-style bulk store may leave the prefix before the fault")
    })
  }
}
