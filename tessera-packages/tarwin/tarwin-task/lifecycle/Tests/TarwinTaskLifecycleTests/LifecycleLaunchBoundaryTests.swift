import TarwinABI
import TarwinKernelCalls
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private func putWire32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private func putWire64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func loadWire64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

private final class CreationBoundaryContext {
  var memory = [UInt8](repeating: 0, count: 4096)
  var preflights: [(launch: UInt64, job: UInt64)] = []
  var createdRequests: [ProcessCreateRequest] = []
  var createOutcome: ProcessCreateOutcome = .created(handle: 77, id: 88)
  var started: [UInt64] = []
  var startOutcome: ProcessStartOutcome = .started
}

extension CreationBoundaryContext: ProcessCreationContext {
  var userRange: Range<UInt64> { 0..<UInt64(memory.count) }

  func readWords(from address: UInt64, into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard address == 128, output.count == 8 else { return false }
    for index in 0..<8 {
      output[index] = loadWire64(memory, at: Int(address) + index * 8)
    }
    return true
  }

  func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome? {
    preflights.append((launch, job))
    return nil
  }

  func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome {
    createdRequests.append(request)
    return createOutcome
  }

  func startProcess(named process: UInt64) -> ProcessStartOutcome {
    started.append(process)
    return startOutcome
  }
}

private func makeCreationCalls(
  _ context: CreationBoundaryContext,
  defaultStackSize: UInt64
) -> LifecycleProcessCreationCalls<CreationBoundaryContext> {
  LifecycleProcessCreationCalls(
    context: context,
    defaultStackSize: defaultStackSize)
}

private struct CapturedLaunch {
  var executable: UInt64
  var name: [UInt8]
  var arguments: UInt64
  var initialEntries: [UInt8]
  var initialCount: UInt32
  var flags: UInt32
  var job: UInt64
  var stackSize: UInt64
  var port: UInt64
  var key: UInt64
}

private final class LaunchBoundaryContext {
  var memory = [UInt8](repeating: 0, count: 8192)
  var preflights: [(executable: UInt64, job: UInt64, port: UInt64)] = []
  var launches: [CapturedLaunch] = []
  var launchOutcome: ProcessLaunchOutcome = .submitted
  var preflightOutcome: ProcessLaunchOutcome?
  var readCount = 0
}

extension LaunchBoundaryContext: ProcessLaunchContext {
  var userRange: Range<UInt64> { 0..<UInt64(memory.count) }

  func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    readCount += 1
    guard address <= UInt64(memory.count), output.count <= memory.count - Int(address) else {
      return false
    }
    for index in 0..<output.count {
      output[index] = memory[Int(address) + index]
    }
    return true
  }

  func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? {
    preflights.append((executable, job, port))
    return preflightOutcome
  }

  func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    launches.append(CapturedLaunch(
      executable: executable,
      name: Array(name),
      arguments: arguments,
      initialEntries: Array(initialEntries),
      initialCount: initialCount,
      flags: flags,
      job: job,
      stackSize: stackSize,
      port: port,
      key: key))
    return launchOutcome
  }
}

private enum BoundaryLayout {
  static let options = 128
  static let entries = 1024
  static let name = 6144
}

private func writeLaunchOptions(
  into memory: inout [UInt8],
  nameCount: UInt64 = 4,
  entryCount: UInt32 = 2,
  flags: UInt32 = 7,
  job: UInt64 = 55,
  stackSize: UInt64 = 0,
  reserved: UInt64 = 0,
  entryAddress: UInt64 = UInt64(BoundaryLayout.entries),
  nameAddress: UInt64 = UInt64(BoundaryLayout.name)
) {
  putWire64(nameAddress, into: &memory, at: BoundaryLayout.options)
  putWire64(nameCount, into: &memory, at: BoundaryLayout.options + 8)
  putWire64(77, into: &memory, at: BoundaryLayout.options + 16)
  putWire64(entryAddress, into: &memory, at: BoundaryLayout.options + 24)
  putWire32(entryCount, into: &memory, at: BoundaryLayout.options + 32)
  putWire32(flags, into: &memory, at: BoundaryLayout.options + 36)
  putWire64(job, into: &memory, at: BoundaryLayout.options + 40)
  putWire64(stackSize, into: &memory, at: BoundaryLayout.options + 48)
  putWire64(reserved, into: &memory, at: BoundaryLayout.options + 56)
}

private func writeStartupEntry(
  into memory: inout [UInt8], index: Int, tag: UInt32, rights: UInt32, handle: UInt64
) {
  let at = BoundaryLayout.entries + index * 16
  putWire32(tag, into: &memory, at: at)
  putWire32(rights, into: &memory, at: at + 4)
  putWire64(handle, into: &memory, at: at + 8)
}

private func validLaunchMemory() -> [UInt8] {
  var memory = [UInt8](repeating: 0, count: 8192)
  writeLaunchOptions(into: &memory)
  writeStartupEntry(into: &memory, index: 0, tag: 9, rights: 0, handle: 101)
  writeStartupEntry(into: &memory, index: 1, tag: 4096, rights: 0x31, handle: 102)
  memory[BoundaryLayout.name] = UInt8(ascii: "t")
  memory[BoundaryLayout.name + 1] = UInt8(ascii: "e")
  memory[BoundaryLayout.name + 2] = UInt8(ascii: "s")
  memory[BoundaryLayout.name + 3] = UInt8(ascii: "t")
  return memory
}

private func invokeLaunch(
  _ calls: inout LifecycleProcessLaunchCalls<LaunchBoundaryContext>
) -> CallResult {
  let words: [UInt64] = [11, UInt64(BoundaryLayout.options), 22, 33]
  return words.withUnsafeBufferPointer { buffer in
    calls.invoke(number: TarwinCall.processLaunch, words: buffer)
  }
}

final class LifecycleLaunchBoundaryTests: XCTestCase {
  func testProcessCreateMalformedScalarGeometryIsRefusedBeforePreflightOrCopy() {
    for address in [129, 4096 - 56] {
      let context = CreationBoundaryContext()
      var calls = makeCreationCalls(context, defaultStackSize: 1024)
      let words: [UInt64] = [7, 9, UInt64(address)]

      let result = words.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.processCreate, words: buffer)
      }

      XCTAssertEqual(result.code, 1, "options address \(address) reached creation")
      XCTAssertTrue(context.preflights.isEmpty)
      XCTAssertTrue(context.createdRequests.isEmpty)
    }
  }

  func testProcessCreateAdmitsDefaultStackEvidenceAndForwardsCanonicalIdentity() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(11, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(33, into: &memory, at: 144)
    putWire64(44, into: &memory, at: 152)
    putWire64(55, into: &memory, at: 160)
    putWire64(0, into: &memory, at: 168)
    putWire32(1, into: &memory, at: 176)
    putWire32(2, into: &memory, at: 180)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 1024 * 1024)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 77)
    XCTAssertEqual(result.second, 88)
    XCTAssertEqual(context.preflights.count, 1)
    XCTAssertEqual(context.preflights[0].launch, 7)
    XCTAssertEqual(context.preflights[0].job, 9)
    XCTAssertEqual(context.createdRequests.count, 1)
    let request = context.createdRequests[0]
    XCTAssertEqual(request.executable, 11)
    XCTAssertEqual(request.bootstrap, 22)
    XCTAssertEqual(request.identity.appId, 33)
    XCTAssertEqual(request.identity.team, 44)
    XCTAssertEqual(request.identity.signingSource, 1)
    XCTAssertFalse(request.identity.developerMode)
    XCTAssertTrue(request.identity.isMain)
    XCTAssertEqual(request.entitlements, 55)
    XCTAssertEqual(request.stackSize, 0)
  }

  func testProcessCreateRefusesUnknownSignerBeforeCreation() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(11, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(4096, into: &memory, at: 168)
    putWire32(9, into: &memory, at: 176)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 1024)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.preflights.count, 1)
    XCTAssertTrue(context.createdRequests.isEmpty)
  }

  func testProcessCreateRefusesDeveloperSignatureWithoutDeveloperMode() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(11, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(4096, into: &memory, at: 168)
    putWire32(2, into: &memory, at: 176)
    putWire32(0, into: &memory, at: 180)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 1024)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.createdRequests.isEmpty)
  }

  func testProcessCreateRefusesZeroExecutableHandle() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(0, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(4096, into: &memory, at: 168)
    putWire32(1, into: &memory, at: 176)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 1024)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.createdRequests.isEmpty)
  }

  func testProcessCreateRefusesDefaultStackSelectorWithoutDefaultEvidence() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(11, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(0, into: &memory, at: 168)
    putWire32(1, into: &memory, at: 176)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 0)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.createdRequests.isEmpty)
  }

  func testProcessCreateAcceptsExplicitStackWithoutDefaultEvidence() {
    let context = CreationBoundaryContext()
    var memory = context.memory
    putWire64(11, into: &memory, at: 128)
    putWire64(22, into: &memory, at: 136)
    putWire64(4096, into: &memory, at: 168)
    putWire32(1, into: &memory, at: 176)
    context.memory = memory
    var calls = makeCreationCalls(context, defaultStackSize: 0)
    let words: [UInt64] = [7, 9, 128]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processCreate, words: buffer)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.createdRequests.first?.stackSize, 4096)
  }

  func testProcessStartKeepsExactObjectOwnerMapping() {
    let context = CreationBoundaryContext()
    var calls = makeCreationCalls(context, defaultStackSize: 1024)
    let words: [UInt64] = [77]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processStart, words: buffer)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.started, [77])
  }

  func testProcessStartMalformedScalarWidthIsRefusedBeforeDelegation() {
    for words in [[], [77, 77]] as [[UInt64]] {
      let context = CreationBoundaryContext()
      var calls = makeCreationCalls(context, defaultStackSize: 1024)

      let result = words.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.processStart, words: buffer)
      }

      XCTAssertEqual(result.code, 1)
      XCTAssertTrue(context.started.isEmpty)
    }
  }

  func testProcessLaunchForwardsValidatedBytesAndResolvedStack() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    let expectedEntries = Array(context.memory[BoundaryLayout.entries..<(BoundaryLayout.entries + 32)])
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024 * 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.preflights.count, 2)
    XCTAssertEqual(context.preflights[0].executable, 11)
    XCTAssertEqual(context.preflights[0].job, 0)
    XCTAssertEqual(context.preflights[0].port, 22)
    XCTAssertEqual(context.preflights[1].job, 55)
    XCTAssertEqual(context.launches.count, 1)
    let launch = context.launches[0]
    XCTAssertEqual(launch.executable, 11)
    XCTAssertEqual(launch.name, Array("test".utf8))
    XCTAssertEqual(launch.arguments, 77)
    XCTAssertEqual(launch.initialEntries, expectedEntries)
    XCTAssertEqual(launch.initialCount, 2)
    XCTAssertEqual(launch.flags, 7)
    XCTAssertEqual(launch.job, 55)
    XCTAssertEqual(launch.stackSize, 1024 * 1024)
    XCTAssertEqual(launch.port, 22)
    XCTAssertEqual(launch.key, 33)
  }

  func testProcessLaunchRefusesMisalignedNonemptyEntryVectorBeforeCopyingIt() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeLaunchOptions(
      into: &context.memory,
      entryCount: 1,
      entryAddress: UInt64(BoundaryLayout.entries + 2))
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.preflights.count, 1)
    XCTAssertEqual(context.readCount, 1)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchRefusesMalformedUTF8BeforeMovingEntries() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    context.memory[BoundaryLayout.name] = 0xff
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(context.preflights.count, 2)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchRefusesZeroEntryHandleBeforeLaunch() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeStartupEntry(into: &context.memory, index: 1, tag: 4096, rights: 0, handle: 0)
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchRefusesDuplicateEntryTag() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeStartupEntry(into: &context.memory, index: 1, tag: 9, rights: 0, handle: 102)
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchRefusesDuplicateEntryHandle() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeStartupEntry(into: &context.memory, index: 1, tag: 4096, rights: 0, handle: 101)
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchByteGranularAndExactFinalOptionsExtentReachTheCopyEdge() {
    for byteOffset in [1, 0] {
      let context = LaunchBoundaryContext()
      context.memory = validLaunchMemory()
      let finalBase = byteOffset == 1 ? BoundaryLayout.options + 1 : context.memory.count - 64
      let fixed = Array(context.memory[BoundaryLayout.options..<BoundaryLayout.options + 64])
      for index in 0..<64 {
        context.memory[finalBase + index] = fixed[index]
      }
      var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)
      let words: [UInt64] = [11, UInt64(finalBase), 22, 33]

      let result = words.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.processLaunch, words: buffer)
      }

      XCTAssertEqual(result.status, 0, "options offset \(byteOffset) was refused")
      XCTAssertEqual(context.launches.count, 1)
    }
  }

  func testProcessLaunchOptionsOutsideUserMemoryIsRefusedBeforePreflightOrCopy() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)
    let words: [UInt64] = [11, UInt64(context.memory.count - 63), 22, 33]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processLaunch, words: buffer)
    }

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.preflights.isEmpty)
    XCTAssertEqual(context.readCount, 0)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchEmptyVariableExtentsPerformNoUserAccessRegardlessOfAddress() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeLaunchOptions(
      into: &context.memory,
      nameCount: 0,
      entryCount: 0,
      entryAddress: UInt64.max - 3,
      nameAddress: UInt64.max - 7)
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.readCount, 1, "only the fixed options record may be copied")
    XCTAssertEqual(context.launches.count, 1)
    XCTAssertEqual(context.launches[0].name, [])
    XCTAssertEqual(context.launches[0].initialEntries, [])
    XCTAssertEqual(context.launches[0].initialCount, 0)
  }

  func testProcessLaunchRefusesAbsentDefaultStack() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 0)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertTrue(context.launches.isEmpty)
  }

  func testProcessLaunchAcceptsExplicitStackWithoutDefaultEvidence() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeLaunchOptions(into: &context.memory, stackSize: 4096)
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 0)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.launches.first?.stackSize, 4096)
  }

  func testProcessLaunchCopiesMaximumBoundedEntryVector() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    writeLaunchOptions(into: &context.memory, entryCount: 256)
    writeStartupEntry(into: &context.memory, index: 0, tag: 9, rights: 0, handle: 1000)
    writeStartupEntry(into: &context.memory, index: 1, tag: 10, rights: 0, handle: 1001)
    writeStartupEntry(into: &context.memory, index: 2, tag: 11, rights: 0, handle: 1002)
    for index in 3..<256 {
      writeStartupEntry(
        into: &context.memory,
        index: index,
        tag: 4096 + UInt32(index - 3),
        rights: 0,
        handle: UInt64(1000 + index))
    }
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)

    let result = invokeLaunch(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(context.launches.first?.initialCount, 256)
    XCTAssertEqual(context.launches.first?.initialEntries.count, 256 * 16)
  }

  func testProcessLaunchPreflightFailurePrecedesFixedCopy() {
    let context = LaunchBoundaryContext()
    context.memory = validLaunchMemory()
    context.preflightOutcome = .invalidHandle
    var calls = LifecycleProcessLaunchCalls(context: context, defaultStackSize: 1024)
    let words: [UInt64] = [11, UInt64(BoundaryLayout.options), 22, 33]

    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processLaunch, words: buffer)
    }

    XCTAssertEqual(result.code, 2)
    XCTAssertEqual(context.readCount, 0)
    XCTAssertTrue(context.launches.isEmpty)
  }
}
