import XCTest
@testable import TarwinDeviceKit

private enum TestLayout: RegisterLayout { static let byteCount: UInt64 = 0x40 }

private final class RegisterBackend: MmioRegisterBackend, @unchecked Sendable {
  let byteCount: UInt64
  var loads: [(UInt64, MmioAccessWidth, MmioOrdering)] = []
  var stores: [(UInt64, MmioAccessWidth, UInt64, MmioOrdering)] = []
  init(byteCount: UInt64 = 0x40) { self.byteCount = byteCount }
  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    loads.append((offset, width, ordering))
    return .success(0x1234)
  }
  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    stores.append((offset, width, value, ordering))
    return .success(())
  }
}

private final class ConfigBackend: ConfigSpaceBackend, @unchecked Sendable {
  var reads: [(UInt16, ConfigSpaceAccessWidth)] = []
  var writes: [(UInt16, ConfigSpaceAccessWidth, UInt32)] = []
  func read(offset: UInt16, width: ConfigSpaceAccessWidth) -> Result<UInt32, DriverError> {
    reads.append((offset, width))
    return .success(0xa5a5)
  }
  func write(
    offset: UInt16, width: ConfigSpaceAccessWidth, value: UInt32
  ) -> Result<Void, DriverError> {
    writes.append((offset, width, value))
    return .success(())
  }
}

private final class PoolBackend: DmaPoolBackend, @unchecked Sendable {
  let coherent = false
  var nextIOVA: UInt64 = 0x1800
  var nextBytes: UInt64?
  var allocated: [DmaBufferDescriptor] = []
  var prepared = 0
  var completed = 0
  var released: [UInt64] = []
  var failPrepare = false

  func allocate(
    bytes: UInt64, constraints: DmaAllocationConstraints, direction: DmaTransferDirection
  ) -> Result<DmaBufferDescriptor, DriverError> {
    let descriptor = DmaBufferDescriptor(
      memory: MemoryObjectHandle(rawValue: 50)!, iova: nextIOVA, bytes: nextBytes ?? bytes)
    allocated.append(descriptor)
    return .success(descriptor)
  }
  func prepareForDevice(_ descriptor: DmaBufferDescriptor) -> Result<Void, DriverError> {
    if failPrepare { return .failure(.deviceNotResponding) }
    prepared += 1
    return .success(())
  }
  func completeFromDevice(_ descriptor: DmaBufferDescriptor) -> Result<Void, DriverError> {
    completed += 1
    return .success(())
  }
  func release(_ descriptor: DmaBufferDescriptor) { released.append(descriptor.iova) }
}

private final class InterruptBackend: InterruptSourceBackend, @unchecked Sendable {
  var binds: [(UInt64, UInt64)] = []
  var completions = 0
  var failComplete = false
  var moderation: InterruptModeration?
  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    binds.append((port, key))
    return .success(())
  }
  func complete() -> Result<Void, DriverError> {
    if failComplete { return .failure(.deviceNotResponding) }
    completions += 1
    return .success(())
  }
  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    self.moderation = moderation
    return .success(())
  }
}

private func expectVoidSuccess(_ result: Result<Void, DriverError>, _ message: String) {
  if case .failure(let error) = result { XCTFail("\(message): \(error)") }
}

private func expectVoidFailure(
  _ result: Result<Void, DriverError>, _ expected: DriverError, _ message: String
) {
  guard case .failure(let error) = result, error == expected else {
    return XCTFail(message)
  }
}

private final class VectorBackend: InterruptVectorBackend, @unchecked Sendable {
  var result: [InterruptHandle] = []
  func allocateVectors(count: UInt32) -> Result<[InterruptHandle], DriverError> {
    .success(result)
  }
}

final class DeviceKitDeviceAccessTests: XCTestCase {
  func testRegisterDefinitionsRequireNaturalAlignment() {
    XCTAssertNil(RegisterDefinition(offset: 2, width: .u32, access: .readWrite))
    XCTAssertNotNil(RegisterDefinition(offset: 4, width: .u32, access: .readWrite))
  }

  func testRegistersValidateBoundsDirectionWidthAndOrdering() {
    let backend = RegisterBackend()
    let registers = Registers<TestLayout>(backend: backend)!
    let status = RegisterDefinition(offset: 8, width: .u32, access: .readOnly, ordering: .acquire)!
    XCTAssertEqual(registers.read32(status), .success(0x1234))
    XCTAssertEqual(backend.loads.first?.0, 8)
    XCTAssertEqual(backend.loads.first?.2, .acquire)
    if case .success = registers.write32(status, 1) { XCTFail("read-only write accepted") }

    let control = RegisterDefinition(offset: 12, width: .u32, access: .writeOnly, ordering: .release)!
    expectVoidSuccess(registers.write32(control, 7), "valid register write failed")
    XCTAssertEqual(backend.stores.first?.1, .u32)
    XCTAssertEqual(backend.stores.first?.2, 7)
    XCTAssertEqual(backend.stores.first?.3, .release)
    if case .success = registers.read32(control) { XCTFail("write-only read accepted") }

    let outside = RegisterDefinition(offset: 64, width: .u64, access: .readWrite)!
    if case .success = registers.read64(outside) { XCTFail("out-of-layout read accepted") }
    let wrongWidth = RegisterDefinition(offset: 0, width: .u16, access: .readWrite)!
    if case .success = registers.read32(wrongWidth) { XCTFail("wrong-width read accepted") }
    let badReadOrdering = RegisterDefinition(
      offset: 0, width: .u32, access: .readWrite, ordering: .release)!
    if case .success = registers.read32(badReadOrdering) { XCTFail("release read accepted") }
    let badWriteOrdering = RegisterDefinition(
      offset: 0, width: .u32, access: .readWrite, ordering: .acquire)!
    if case .success = registers.write32(badWriteOrdering, 0) { XCTFail("acquire write accepted") }
    XCTAssertNil(Registers<TestLayout>(backend: RegisterBackend(byteCount: 0x20)))
  }

  func testVolatileMmioBackendPerformsExactlyWidthAccessesAndValidatesRange() {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    let base = UInt(bitPattern: memory)
    let backend = VolatileMmioRegisterBackend(baseAddress: base, byteCount: 64)!

    expectVoidSuccess(
      backend.store(offset: 0, width: .u8, value: 0x1aa, ordering: .relaxed),
      "volatile byte store failed")
    XCTAssertEqual(memory.load(as: UInt8.self), 0xaa)
    XCTAssertEqual(memory.advanced(by: 1).load(as: UInt8.self), 0)
    XCTAssertEqual(backend.load(offset: 0, width: .u8, ordering: .acquire), .success(0xaa))

    expectVoidSuccess(
      backend.store(offset: 2, width: .u16, value: 0xffff, ordering: .release),
      "volatile half-word store failed")
    XCTAssertEqual(memory.advanced(by: 2).load(as: UInt8.self), 0xff)
    XCTAssertEqual(memory.advanced(by: 3).load(as: UInt8.self), 0xff)
    XCTAssertEqual(memory.advanced(by: 4).load(as: UInt8.self), 0)

    expectVoidSuccess(
      backend.store(offset: 8, width: .u32, value: 0xffff_ffff, ordering: .ordered),
      "volatile word store failed")
    for byte in 8..<12 {
      XCTAssertEqual(memory.advanced(by: byte).load(as: UInt8.self), 0xff)
    }
    XCTAssertEqual(memory.advanced(by: 12).load(as: UInt8.self), 0)
    XCTAssertEqual(backend.load(offset: 8, width: .u32, ordering: .ordered), .success(0xffff_ffff))

    expectVoidSuccess(
      backend.store(offset: 16, width: .u64, value: UInt64.max, ordering: .ordered),
      "volatile double-word store failed")
    for byte in 16..<24 {
      XCTAssertEqual(memory.advanced(by: byte).load(as: UInt8.self), 0xff)
    }
    XCTAssertEqual(
      backend.load(offset: 16, width: .u64, ordering: .relaxed), .success(UInt64.max))

    if case .success = backend.load(offset: 1, width: .u16, ordering: .relaxed) {
      XCTFail("unaligned volatile read accepted")
    }
    if case .success = backend.store(offset: 60, width: .u64, value: 0, ordering: .relaxed) {
      XCTFail("range-crossing volatile write accepted")
    }
    if case .success = backend.load(offset: 0, width: .u8, ordering: .release) {
      XCTFail("release volatile read accepted")
    }
    if case .success = backend.store(offset: 0, width: .u8, value: 0, ordering: .acquire) {
      XCTFail("acquire volatile write accepted")
    }
    XCTAssertNil(VolatileMmioRegisterBackend(baseAddress: 0, byteCount: 64))
    XCTAssertNil(VolatileMmioRegisterBackend(baseAddress: UInt.max - 1, byteCount: 3))
  }

  func testConfigSpaceValidatesAlignmentAndExtendedBounds() {
    let backend = ConfigBackend()
    let config = ConfigSpace(backend: backend)
    XCTAssertEqual(config.read32(0x10), .success(0xa5a5))
    XCTAssertEqual(backend.reads.first?.1, .doubleWord)
    expectVoidSuccess(config.write16(0x1000 - 2, 0x55aa), "valid config write failed")
    if case .success = config.read32(2) { XCTFail("unaligned config read accepted") }
    if case .success = config.read32(0x1000 - 2) { XCTFail("overlapping-end read accepted") }
    if case .success = config.write16(0x1000 - 1, 0) { XCTFail("out-of-range write accepted") }
  }

  func testDmaScatterSplitsEveryBoundaryExactlyOnce() {
    let constraints = DmaAllocationConstraints(alignment: 0x100, boundary: 0x1000)
    let segments = dmaScatterSegments(iova: 0x1800, bytes: 0x2000, constraints: constraints)
    XCTAssertEqual(
      segments,
      [
        DmaScatterSegment(iova: 0x1800, bytes: 0x800),
        DmaScatterSegment(iova: 0x2000, bytes: 0x1000),
        DmaScatterSegment(iova: 0x3000, bytes: 0x800),
      ])
    XCTAssertEqual(
      dmaScatterSegments(
        iova: 0x2000, bytes: 0x200, constraints: DmaAllocationConstraints()),
      [DmaScatterSegment(iova: 0x2000, bytes: 0x200)])
    XCTAssertNil(dmaScatterSegments(iova: 0x1801, bytes: 0x100, constraints: constraints))
    XCTAssertEqual(
      dmaScatterSegments(iova: 0x1000, bytes: 0x1001, constraints: constraints),
      [
        DmaScatterSegment(iova: 0x1000, bytes: 0x1000),
        DmaScatterSegment(iova: 0x2000, bytes: 1),
      ])
    XCTAssertNil(
      dmaScatterSegments(
        iova: UInt64.max - 3, bytes: 8, constraints: DmaAllocationConstraints()))
  }

  func testDmaPoolValidatesBackendAnswerAndOwnershipSequence() {
    let backend = PoolBackend()
    let pool = DmaPool(backend: backend)
    let constraints = DmaAllocationConstraints(alignment: 0x100, boundary: 0x1000)
    guard case .success(let allocation) = pool.allocate(
      bytes: 0x800, constraints: constraints, direction: .bidirectional)
    else { return XCTFail("valid allocation failed") }
    XCTAssertEqual(allocation.scatter.count, 1)
    if case .success = allocation.completeFromDevice() {
      XCTFail("completion before prepare accepted")
    }
    backend.failPrepare = true
    expectVoidFailure(
      allocation.prepareForDevice(), .deviceNotResponding, "prepare failure was not preserved")
    backend.failPrepare = false
    expectVoidSuccess(allocation.prepareForDevice(), "prepare retry failed")
    if case .success = allocation.prepareForDevice() { XCTFail("double prepare accepted") }
    if case .success = allocation.release() { XCTFail("device-owned release accepted") }
    expectVoidSuccess(allocation.completeFromDevice(), "completion failed")
    expectVoidSuccess(allocation.release(), "release failed")
    XCTAssertEqual(backend.prepared, 1)
    XCTAssertEqual(backend.completed, 1)
    XCTAssertEqual(backend.released, [0x1800])
    if case .success = allocation.release() { XCTFail("second release accepted") }
  }

  func testDmaPoolRejectsMalformedBackendMappingAndReleasesIt() {
    let backend = PoolBackend()
    backend.nextIOVA = 0x1804
    let pool = DmaPool(backend: backend)
    let result = pool.allocate(
      bytes: 0x100, constraints: DmaAllocationConstraints(alignment: 0x100),
      direction: .toDevice)
    guard case .failure(.invalidRequest) = result else {
      return XCTFail("misaligned backend IOVA accepted")
    }
    XCTAssertEqual(backend.released, [0x1804])
  }

  func testInterruptSourcePairsOneDeliveryWithOneCompletion() {
    let backend = InterruptBackend()
    let interrupt = InterruptSource(interrupt: InterruptHandle(rawValue: 9)!, backend: backend)
    XCTAssertEqual(interrupt.noteDelivery(), .unbound)
    if case .success = interrupt.bind(port: 0, key: 1) { XCTFail("zero port accepted") }
    expectVoidSuccess(interrupt.bind(port: 3, key: 4), "interrupt bind failed")
    XCTAssertEqual(backend.binds.count, 1)
    XCTAssertEqual(backend.binds[0].0, 3)
    XCTAssertEqual(backend.binds[0].1, 4)
    if case .success = interrupt.complete() { XCTFail("completion without delivery accepted") }
    XCTAssertEqual(interrupt.noteDelivery(), .pending)
    XCTAssertEqual(interrupt.noteDelivery(), .coalesced)
    backend.failComplete = true
    expectVoidFailure(
      interrupt.complete(), .deviceNotResponding, "completion failure was not preserved")
    backend.failComplete = false
    expectVoidSuccess(interrupt.complete(), "completion retry failed")
    XCTAssertEqual(backend.completions, 1)
    if case .success = interrupt.bind(port: 3, key: 4) { XCTFail("rebind accepted") }
  }

  func testInterruptModerationAndVectorBatchValidation() {
    XCTAssertNil(InterruptModeration.coalescing(intervalNanoseconds: 0, maximumBurst: 1))
    XCTAssertNil(InterruptModeration.coalescing(intervalNanoseconds: 1, maximumBurst: 0))
    XCTAssertEqual(
      InterruptModeration.coalescing(intervalNanoseconds: 100, maximumBurst: 2),
      .coalesce(intervalNanoseconds: 100, maximumBurst: 2))

    let vectors = VectorBackend()
    vectors.result = [InterruptHandle(rawValue: 1)!, InterruptHandle(rawValue: 2)!]
    XCTAssertEqual(allocateInterruptVectors(count: 2, backend: vectors), .success(vectors.result))
    if case .success = allocateInterruptVectors(count: 0, backend: vectors) {
      XCTFail("zero vector allocation accepted")
    }
    vectors.result = [InterruptHandle(rawValue: 1)!, InterruptHandle(rawValue: 1)!]
    if case .success = allocateInterruptVectors(count: 2, backend: vectors) {
      XCTFail("duplicate vector batch accepted")
    }
  }
}
