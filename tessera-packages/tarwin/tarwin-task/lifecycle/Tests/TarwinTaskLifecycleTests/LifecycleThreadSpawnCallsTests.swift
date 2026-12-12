import TarwinABI
import TarwinKernelCalls
import TarwinSyscall
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private func putSpawnWire32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private func putSpawnWire64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private struct CapturedThreadSpawn {
  var entry: UInt64
  var argument: UInt64
  var stackSize: UInt64
  var guardSize: UInt64
  var qos: UInt32
  var detached: Bool
  var name: [UInt8]
}

private final class ThreadSpawnBoundaryContext {
  var memory = [UInt8](repeating: 0, count: 4096)
  var reads: [(address: UInt64, count: Int)] = []
  var spawns: [CapturedThreadSpawn] = []
  var outcome: ThreadSpawnOutcome = .spawned(77)
}

extension ThreadSpawnBoundaryContext: ThreadSpawnContext {
  var userRange: Range<UInt64> { 0..<UInt64(memory.count) }

  func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    reads.append((address, output.count))
    guard address <= UInt64(memory.count), output.count <= memory.count - Int(address) else {
      return false
    }
    for index in 0..<output.count {
      output[index] = memory[Int(address) + index]
    }
    return true
  }

  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome {
    spawns.append(CapturedThreadSpawn(
      entry: entry,
      argument: argument,
      stackSize: stackSize,
      guardSize: guardSize,
      qos: qos,
      detached: detached,
      name: Array(name)))
    return outcome
  }
}

private enum SpawnBoundaryLayout {
  static let options = 128
  static let name = 1024
}

private func writeThreadOptions(
  into memory: inout [UInt8],
  stackSize: UInt64 = 0,
  guardSize: UInt64 = 0,
  qos: UInt32 = 2,
  flags: UInt32 = 0,
  nameAddress: UInt64 = UInt64(SpawnBoundaryLayout.name),
  nameCount: UInt64 = 4
) {
  putSpawnWire64(stackSize, into: &memory, at: SpawnBoundaryLayout.options)
  putSpawnWire64(guardSize, into: &memory, at: SpawnBoundaryLayout.options + 8)
  putSpawnWire32(qos, into: &memory, at: SpawnBoundaryLayout.options + 16)
  putSpawnWire32(flags, into: &memory, at: SpawnBoundaryLayout.options + 20)
  putSpawnWire64(nameAddress, into: &memory, at: SpawnBoundaryLayout.options + 24)
  putSpawnWire64(nameCount, into: &memory, at: SpawnBoundaryLayout.options + 32)
}

private func validThreadSpawnMemory() -> [UInt8] {
  var memory = [UInt8](repeating: 0, count: 4096)
  writeThreadOptions(into: &memory)
  memory[SpawnBoundaryLayout.name] = UInt8(ascii: "w")
  memory[SpawnBoundaryLayout.name + 1] = UInt8(ascii: "o")
  memory[SpawnBoundaryLayout.name + 2] = UInt8(ascii: "r")
  memory[SpawnBoundaryLayout.name + 3] = UInt8(ascii: "k")
  return memory
}

private func invokeThreadSpawn(
  _ calls: inout LifecycleThreadSpawnCalls<ThreadSpawnBoundaryContext>,
  entry: UInt64 = 11,
  argument: UInt64 = 22,
  optionsAddress: UInt64 = UInt64(SpawnBoundaryLayout.options)
) -> CallResult {
  let words: [UInt64] = [entry, argument, optionsAddress]
  return words.withUnsafeBufferPointer { buffer in
    calls.invoke(number: TarwinCall.threadSpawn, words: buffer)
  }
}

final class LifecycleThreadSpawnCallsTests: XCTestCase {
  func testSpawnResolvesZeroSelectorsAndForwardsExactCopiedName() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    context.memory[SpawnBoundaryLayout.name + 2] = 0
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 1024 * 1024)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 77)
    XCTAssertEqual(context.reads.map(\.count), [40, 4])
    XCTAssertEqual(context.spawns.count, 1)
    let spawn = context.spawns[0]
    XCTAssertEqual(spawn.entry, 11)
    XCTAssertEqual(spawn.argument, 22)
    XCTAssertEqual(spawn.stackSize, 1024 * 1024)
    XCTAssertEqual(spawn.guardSize, 16 * 1024)
    XCTAssertEqual(spawn.qos, 2)
    XCTAssertFalse(spawn.detached)
    XCTAssertEqual(spawn.name, [UInt8(ascii: "w"), UInt8(ascii: "o"), 0, UInt8(ascii: "k")])
  }

  func testSpawnResolvesDefaultGuardForEveryTargetISA() {
    let expectations: [(TaskISA, UInt64)] = [(.aarch64, 16 * 1024), (.x64, 4096), (.rv64, 4096)]
    for (isa, guardSize) in expectations {
      let context = ThreadSpawnBoundaryContext()
      context.memory = validThreadSpawnMemory()
      var calls = LifecycleThreadSpawnCalls(
        context: context, isa: isa, defaultStackSize: 8192)

      let result = invokeThreadSpawn(&calls)

      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(context.spawns.first?.guardSize, guardSize)
    }
  }

  func testExplicitSizesNeedNoDefaultEvidenceAndDetachedIsForwarded() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(
      into: &context.memory,
      stackSize: 32 * 1024,
      guardSize: 8192,
      qos: 4,
      flags: 1)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .x64, defaultStackSize: 0)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.spawns.first?.stackSize, 32 * 1024)
    XCTAssertEqual(context.spawns.first?.guardSize, 8192)
    XCTAssertEqual(context.spawns.first?.qos, 4)
    XCTAssertEqual(context.spawns.first?.detached, true)
  }

  func testMalformedFixedRecordNeverCopiesTheNameOrSpawns() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(into: &context.memory, flags: 2)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.reads.map(\.count), [40])
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testOutOfDomainQoSNeverCopiesTheNameOrSpawns() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(into: &context.memory, qos: 6)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.reads.map(\.count), [40])
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testMalformedUTF8NeverSpawns() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    context.memory[SpawnBoundaryLayout.name] = 0xff
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.reads.map(\.count), [40, 4])
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testAbsentDefaultStackEvidenceRefusesOnlyTheZeroSelector() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 0)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testEmptyNameDoesNotRequireANameAddressOrCopy() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(into: &context.memory, nameAddress: 0, nameCount: 0)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .rv64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.reads.map(\.count), [40])
    XCTAssertEqual(context.spawns.first?.name, [])
  }

  func testNonemptyZeroNameAddressIsMalformedBeforeCopying() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(into: &context.memory, nameAddress: 0, nameCount: 1)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.reads.map(\.count), [40])
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testMaximumSixtyFourByteNameIsCopiedExactly() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(into: &context.memory, nameCount: 64)
    for index in 0..<64 {
      context.memory[SpawnBoundaryLayout.name + index] = UInt8(ascii: "a")
    }
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.reads.map(\.count), [40, 64])
    XCTAssertEqual(context.spawns.first?.name.count, 64)
  }

  func testNameOutsideUserMemoryNeverSpawns() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    writeThreadOptions(
      into: &context.memory,
      nameAddress: UInt64(context.memory.count - 2),
      nameCount: 4)
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.reads.map(\.count), [40])
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testZeroEntryIsRefusedBeforeCopyingOptions() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls, entry: 0)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.reads.isEmpty)
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testByteGranularOptionsAddressReachesTheCopyEdgeExactly() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    let fixed = Array(context.memory[SpawnBoundaryLayout.options..<SpawnBoundaryLayout.options + 40])
    for index in 0..<40 {
      context.memory[SpawnBoundaryLayout.options + 1 + index] = fixed[index]
    }
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(
      &calls, optionsAddress: UInt64(SpawnBoundaryLayout.options + 1))

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.reads.first?.address, UInt64(SpawnBoundaryLayout.options + 1))
    XCTAssertEqual(context.reads.first?.count, 40)
    XCTAssertEqual(context.spawns.count, 1)
  }

  func testOptionsExtentOutsideUserMemoryIsRefusedBeforeCopyingOrSpawning() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls, optionsAddress: UInt64(context.memory.count - 39))

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.reads.isEmpty)
    XCTAssertTrue(context.spawns.isEmpty)
  }

  func testExactFinalOptionsExtentReachesTheCopyEdge() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    let finalBase = context.memory.count - 40
    let fixed = Array(context.memory[SpawnBoundaryLayout.options..<SpawnBoundaryLayout.options + 40])
    for index in 0..<40 {
      context.memory[finalBase + index] = fixed[index]
    }
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls, optionsAddress: UInt64(finalBase))

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.reads.first?.address, UInt64(finalBase))
    XCTAssertEqual(context.spawns.count, 1)
  }

  func testSpawnOutcomeMappingIsPreserved() {
    let context = ThreadSpawnBoundaryContext()
    context.memory = validThreadSpawnMemory()
    context.outcome = .quotaExceeded
    var calls = LifecycleThreadSpawnCalls(
      context: context, isa: .aarch64, defaultStackSize: 8192)

    let result = invokeThreadSpawn(&calls)

    XCTAssertEqual(result.code, 32)
    XCTAssertEqual(context.spawns.count, 1)
  }
}
