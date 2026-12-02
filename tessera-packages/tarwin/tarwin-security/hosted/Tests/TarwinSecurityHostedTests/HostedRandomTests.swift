import Foundation
import TarwinABI
import TarwinArchHostedMachine
import TarwinBoot
import TarwinRandomCalls
import TarwinRandomCore
import TarwinSyscall
import XCTest

@testable import TarwinSecurityHosted

/// Section 31 on the hosted machine: the kernel generator is seeded by the
/// machine's checked entropy, refuses restored state until a fresh sample,
/// and seeds a process only through the exact copy-out boundary.
final class HostedRandomTests: XCTestCase {
  private func bootSeed(_ body: (UnsafeRawBufferPointer) -> Void) {
    var seed = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<64 { seed[index] = UInt8(truncatingIfNeeded: index * 11 + 7) }
    withUnsafeBytes(of: &seed) { body($0) }
  }

  private func ownedBootSeed() -> BootEntropySeed {
    func word(at offset: Int) -> UInt64 {
      var value: UInt64 = 0
      for byte in 0..<8 {
        value |= UInt64(UInt8(truncatingIfNeeded: (offset + byte) * 11 + 7)) << UInt64(byte * 8)
      }
      return value
    }
    return BootEntropySeed(
      entropy0: word(at: 0), entropy1: word(at: 8), entropy2: word(at: 16),
      entropy3: word(at: 24), entropy4: word(at: 32), entropy5: word(at: 40),
      entropy6: word(at: 48), entropy7: word(at: 56))
  }

  private func machineRandom(
    machine: HostedMachine,
    generation: RandomEpoch = .virtualMachine(low: 9, high: 10),
    generationPageBytes: Int? = nil
  ) throws -> HostedKernelRandom {
    var made: HostedKernelRandom?
    bootSeed { seed in
      _ = machine.run(cpu: 0) {
        made = HostedKernelRandom(
          machine: machine, bootSeed: seed, generation: generation,
          generationPageBytes: generationPageBytes)
      }
    }
    return try XCTUnwrap(made)
  }

  private func userMemory(
    space: HostedAddressSpace, address: UInt, writable: Bool = true
  ) throws -> UnsafeMutableRawPointer {
    let page = space.pageBytes
    let memory = UnsafeMutableRawPointer.allocate(byteCount: page, alignment: page)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: page)
    XCTAssertTrue(
      space.map(address, host: memory, pageCount: 1, access: writable ? [.read, .write] : [.read]))
    return memory
  }

  private func invoke(
    _ context: HostedRandomCallContext, address: UInt64
  ) -> CallResult {
    var calls = RandomCalls(context: context)
    let words = [address]
    return words.withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.randomFill, words: $0)
    }
  }

  func testConsumingBootSeedEstablishesHostedRandomExactlyOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var seed = ownedBootSeed()
    var service: HostedKernelRandom?
    _ = machine.run(cpu: 0) {
      service = HostedKernelRandom.establish(
        machine: machine, consumingBootSeed: &seed,
        generation: .virtualMachine(low: 9, high: 10))
    }
    XCTAssertNotNil(service)
    XCTAssertTrue(seed.isZero)
    XCTAssertEqual(service?.generation, .virtualMachine(low: 9, high: 10))

    _ = machine.run(cpu: 0) {
      XCTAssertNil(
        HostedKernelRandom.establish(
          machine: machine, consumingBootSeed: &seed,
          generation: .virtualMachine(low: 9, high: 10)),
        "an erased owner cannot seed a replacement service")
    }
    XCTAssertTrue(seed.isZero)
  }

  func testRefusedHostedConstructionConsumesBootSeed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var seed = ownedBootSeed()
    _ = machine.run(cpu: 0) {
      XCTAssertNil(
        HostedKernelRandom.establish(
          machine: machine, consumingBootSeed: &seed,
          generation: .virtualMachine(low: 9, high: 10), generationPageBytes: 8192))
    }
    XCTAssertTrue(seed.isZero, "even terminal construction refusal consumes the exact-once owner")
  }

  func testRandomFillUsesMachineEntropyAndExactUserCopy() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let random = try machineRandom(machine: machine)
    let space = HostedAddressSpace(machine: machine)
    let address: UInt = 0x40000
    let memory = try userMemory(space: space, address: address)
    defer { memory.deallocate() }
    let context = HostedRandomCallContext(random: random, machine: machine)

    _ = machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      let first = invoke(context, address: UInt64(address))
      XCTAssertEqual(first.status, 0)
      XCTAssertEqual(first.first, 9)
      XCTAssertEqual(first.second, 10)
      let firstBytes = UnsafeRawBufferPointer(start: memory, count: 32)
      let firstSeed = Array(firstBytes)
      XCTAssertNotEqual(firstSeed, [UInt8](repeating: 0, count: 32))

      memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
      let second = invoke(context, address: UInt64(address))
      XCTAssertEqual(second.status, 0)
      XCTAssertNotEqual(Array(UnsafeRawBufferPointer(start: memory, count: 32)), firstSeed)

      // A target without write permission is an exact copy failure: the
      // caller receives an error, no epoch and no partial seed bytes.
      memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
      XCTAssertTrue(space.protect(address, pageCount: 1, access: [.read]))
      XCTAssertNotEqual(invoke(context, address: UInt64(address)).status, 0)
      XCTAssertEqual(Array(UnsafeRawBufferPointer(start: memory, count: 32)), [UInt8](repeating: 0, count: 32))
    }
  }

  func testGenerationPageIsPublishedAtSharedAddressAndMappedReadOnly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let random = try machineRandom(machine: machine, generationPageBytes: space.pageBytes)
    guard let reader = random.generationPageReader(), let address = random.generationPageAddress
    else {
      XCTFail("an enabled random service publishes its generation page")
      return
    }

    XCTAssertEqual(reader.current(), .virtualMachine(low: 9, high: 10))
    XCTAssertEqual(
      address,
      UInt64(HostedAddressSpace.userLimit) - (UInt64(1) << 36) + UInt64(space.pageBytes))

    _ = machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      XCTAssertTrue(random.mapGenerationPage(into: space))
      let copy = HostedUserCopy(machine: machine)
      XCTAssertNotNil(copy.loadUserWord(from: address))
      XCTAssertFalse(copy.storeUserWord(1, to: address))
    }
  }

  func testGenerationPageFollowsRestorePublicationExactly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let random = try machineRandom(machine: machine, generationPageBytes: space.pageBytes)
    guard let reader = random.generationPageReader() else {
      XCTFail("an enabled random service publishes its generation page")
      return
    }

    XCTAssertEqual(reader.current(), .virtualMachine(low: 9, high: 10))
    random.noteMachineRestored(to: .virtualMachine(low: 0x51, high: 0x7a))
    XCTAssertNil(reader.current())

    _ = machine.run(cpu: 0) {
      XCTAssertEqual(random.reseed(), .reseeded)
    }
    XCTAssertEqual(reader.current(), .virtualMachine(low: 0x51, high: 0x7a))

    random.noteGenerationLost()
    XCTAssertNil(reader.current())
    _ = machine.run(cpu: 0) {
      XCTAssertEqual(random.reseed(), .generationUnavailable)
    }
    XCTAssertNil(reader.current())
  }

  func testRoutineReseedDoesNotOpenTheGenerationPage() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let random = try machineRandom(machine: machine, generationPageBytes: space.pageBytes)
    guard let address = random.generationPageAddress else {
      XCTFail("an enabled random service has a generation page address")
      return
    }

    _ = machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      XCTAssertTrue(random.mapGenerationPage(into: space))
      let copy = HostedUserCopy(machine: machine)
      guard let before = copy.loadUserWord(from: address) else {
        XCTFail("the mapped generation sequence is readable")
        return
      }
      XCTAssertEqual(random.reseed(), .reseeded)
      XCTAssertEqual(copy.loadUserWord(from: address), before)
    }
  }

  func testGenerationPageMapsOnlyTheOwningMachineAndOnlyOncePerSpace() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let otherSpace = HostedAddressSpace(machine: other)
    let random = try machineRandom(machine: machine, generationPageBytes: space.pageBytes)

    XCTAssertFalse(random.mapGenerationPage(into: otherSpace))
    XCTAssertTrue(random.mapGenerationPage(into: space))
    XCTAssertFalse(random.mapGenerationPage(into: space))
  }

  func testRestoredGenerationRefusesOutputUntilFreshReseed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let random = try machineRandom(machine: machine)
    let space = HostedAddressSpace(machine: machine)
    let address: UInt = 0x50000
    let memory = try userMemory(space: space, address: address)
    defer { memory.deallocate() }
    let context = HostedRandomCallContext(random: random, machine: machine)

    _ = machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      XCTAssertEqual(invoke(context, address: UInt64(address)).status, 0)

      random.noteMachineRestored(to: .virtualMachine(low: 0x51, high: 0x7a))
      let refused = invoke(context, address: UInt64(address))
      XCTAssertNotEqual(refused.status, 0)
      XCTAssertEqual(refused.first, 0)
      XCTAssertEqual(refused.second, 0)

      XCTAssertEqual(random.reseed(), .reseeded)
      let restored = invoke(context, address: UInt64(address))
      XCTAssertEqual(restored.status, 0)
      XCTAssertEqual(restored.first, 0x51)
      XCTAssertEqual(restored.second, 0x7a)

      random.noteGenerationLost()
      XCTAssertNotEqual(invoke(context, address: UInt64(address)).status, 0)
      XCTAssertEqual(random.reseed(), .generationUnavailable)
    }
  }

  func testFreshSeedCostAtScaleIsLinearAndReseedIsBounded() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let random = try machineRandom(machine: machine)
    var seed = InlineArray<32, UInt8>(repeating: 0)

    func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
      var result = UInt64.max
      for _ in 0..<repetitions {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        result = min(result, DispatchTime.now().uptimeNanoseconds - start)
      }
      return result
    }

    _ = machine.run(cpu: 0) {
      let one = withUnsafeMutableBytes(of: &seed) { bytes in
        best(9) { XCTAssertNotNil(random.freshSeed(into: bytes)) }
      }
      let sixteen = withUnsafeMutableBytes(of: &seed) { bytes in
        best(7) {
          for _ in 0..<16 { XCTAssertNotNil(random.freshSeed(into: bytes)) }
        }
      }
      XCTAssertLessThan(sixteen, one * 32 + 1_000_000)
      let reseed = best(7) { XCTAssertEqual(random.reseed(), .reseeded) }
      XCTAssertLessThan(reseed, 1_000_000)
    }
    withUnsafeMutableBytes(of: &seed) { volatileZeroBytes($0) }
  }

  func testEntropyStarvationIsTransientAndFailureIsLatched() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    XCTAssertTrue(
      machine.installEntropySource(HostedEntropySource(capacityWords: 4, refillTicksPerWord: 100)))
    let random = try machineRandom(machine: machine)
    XCTAssertEqual(machine.entropyWordCount, 4)

    _ = machine.run(cpu: 0) {
      XCTAssertEqual(random.reseed(), .starved)
      machine.advanceCounter(by: 400)
      XCTAssertEqual(random.reseed(), .reseeded)
      XCTAssertFalse(random.entropySourceFailed)

      machine.failEntropySource()
      XCTAssertEqual(random.reseed(), .failed)
      XCTAssertTrue(random.entropySourceFailed)
      XCTAssertEqual(random.reseed(), .failed, "the failed source is not asked again as if transient")
    }
  }
}
