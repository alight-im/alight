import TarwinHVNested
import Testing

@testable import TarwinHV

private struct IdentityStageTwo: NestedStageTwoSpace {
  func translate(
    intermediateAddress: UInt64,
    operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome {
    .translated(hostAddress: intermediateAddress, permissions: .all)
  }
}

private func withDirectMapMemory(
  _ body: (UInt64, UInt64, NestedDirectMapMemory<NestedKernelAtomicOperations>, UnsafeMutableRawPointer) -> Void
) {
  let physicalBase = UInt64(0x40_0000)
  let bytes = 8192
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
  unsafe allocation.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
  defer { unsafe allocation.deallocate() }
  let directMapBase = UInt(bitPattern: allocation)
  guard let memory = NestedDirectMapMemory(
    directMapBase: directMapBase,
    physicalBase: physicalBase,
    physicalEnd: physicalBase + UInt64(bytes),
    atomics: NestedKernelAtomicOperations())
  else {
    Issue.record("valid direct-map memory was refused")
    return
  }
  body(physicalBase, physicalBase + UInt64(bytes), memory, allocation)
}

@Test func nestedDirectMapMemoryChecksWordAccessesAgainstWindow() {
  withDirectMapMemory { physicalBase, physicalEnd, memory, _ in
    #expect(memory.load64(physicalBase) == 0)
    #expect(memory.store64(physicalBase + 8, 0x1122_3344_5566_7788))
    #expect(memory.load64(physicalBase + 8) == 0x1122_3344_5566_7788)

    #expect(memory.load64(physicalBase + 4) == nil)
    #expect(!memory.store64(physicalBase + 4, 1))
    #expect(memory.load64(physicalBase - 4096) == nil)
    #expect(memory.load64(physicalEnd) == nil)
    #expect(!memory.store64(physicalEnd - 4, 1))
  }
}

@Test func nestedDirectMapMemoryByteAccessesAreLittleEndianAndAllInWindow() {
  withDirectMapMemory { physicalBase, physicalEnd, memory, allocation in
    let host = physicalBase + 3
    #expect(memory.storeBytes(host, width: 8, value: 0x0807_0605_0403_0201))
    #expect(memory.loadBytes(host, width: 8) == 0x0807_0605_0403_0201)
    let bytes = unsafe allocation.assumingMemoryBound(to: UInt8.self)
    for index in 0..<8 {
      let actual = unsafe bytes[3 + index]
      #expect(actual == UInt8(index + 1))
    }

    #expect(memory.loadBytes(host, width: 0) == nil)
    #expect(memory.loadBytes(host, width: 9) == nil)
    #expect(!memory.storeBytes(physicalEnd - 4, width: 5, value: 0xaa))
    #expect(memory.loadBytes(physicalEnd - 4, width: 4) == 0)
  }
}

@Test func nestedDirectMapMemoryUsesAtomicOperationsForTableUpdates() {
  withDirectMapMemory { physicalBase, physicalEnd, memory, _ in
    let host = physicalBase + 16
    #expect(memory.store64(host, 0x21))
    #expect(memory.atomicOr64(host, 0x84))
    #expect(memory.load64(host) == 0xa5)
    #expect(memory.atomicUpdate64(host, setBits: 0x10, clearBits: 0x81))
    #expect(memory.load64(host) == 0x34)

    #expect(!memory.atomicOr64(host + 4, 1))
    #expect(!memory.atomicUpdate64(physicalEnd, setBits: 1, clearBits: 0))
  }
}

@Test func nestedDirectMapMemoryComposesWithTranslatedMemoryBus() {
  withDirectMapMemory { physicalBase, _, memory, _ in
    let bus = NestedTranslatedMemoryBus(
      mode: .direct, memory: memory, stage2: IdentityStageTwo())
    let address = physicalBase + 4093
    #expect(bus.store(address: address, width: 8, value: 0x0102_0304_0506_0708) == nil)
    #expect(bus.load(address: address, width: 8, operation: .read) == .success(0x0102_0304_0506_0708))
  }
}

@Test func nestedDirectMapMemoryRejectsMalformedMappingContracts() {
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { unsafe allocation.deallocate() }
  let directMapBase = UInt(bitPattern: allocation)
  let atomics = NestedKernelAtomicOperations()

  #expect(
    NestedDirectMapMemory(
      directMapBase: directMapBase, physicalBase: 0x2000, physicalEnd: 0x2000,
      atomics: atomics) == nil)
  #expect(
    NestedDirectMapMemory(
      directMapBase: directMapBase, physicalBase: 0x2001, physicalEnd: 0x3000,
      atomics: atomics) == nil)
  #expect(
    NestedDirectMapMemory(
      directMapBase: directMapBase + 1, physicalBase: 0x2000, physicalEnd: 0x3000,
      atomics: atomics) == nil)
}

private final class NestedAtomicOperationCounts {
  var loads = 0
  var stores = 0
  var ors = 0
  var updates = 0
}

private struct RecordingNestedAtomicOperations: NestedDirectMapAtomicOperations {
  let counts: NestedAtomicOperationCounts
  private var operations = NestedKernelAtomicOperations()

  init(counts: NestedAtomicOperationCounts) {
    self.counts = counts
  }

  @unsafe func atomicLoad64(directMapAddress: UInt) -> UInt64 {
    counts.loads += 1
    return unsafe operations.atomicLoad64(directMapAddress: directMapAddress)
  }

  @unsafe func atomicStore64(directMapAddress: UInt, value: UInt64) {
    counts.stores += 1
    unsafe operations.atomicStore64(directMapAddress: directMapAddress, value: value)
  }

  @unsafe func atomicOr64(directMapAddress: UInt, bits: UInt64) {
    counts.ors += 1
    unsafe operations.atomicOr64(directMapAddress: directMapAddress, bits: bits)
  }

  @unsafe func atomicUpdate64(directMapAddress: UInt, setBits: UInt64, clearBits: UInt64) {
    counts.updates += 1
    unsafe operations.atomicUpdate64(
      directMapAddress: directMapAddress, setBits: setBits, clearBits: clearBits)
  }
}

@Test func nestedDirectMapMemoryUsesAtomicFormsForEveryWordAccess() {
  let physicalBase = UInt64(0x80_0000)
  let allocation = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  unsafe allocation.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
  defer { unsafe allocation.deallocate() }
  let counts = NestedAtomicOperationCounts()
  guard let memory = NestedDirectMapMemory(
    directMapBase: UInt(bitPattern: allocation),
    physicalBase: physicalBase,
    physicalEnd: physicalBase + 4096,
    atomics: RecordingNestedAtomicOperations(counts: counts))
  else {
    Issue.record("valid direct-map memory was refused")
    return
  }

  #expect(memory.store64(physicalBase, 0x55))
  #expect(memory.load64(physicalBase) == 0x55)
  #expect(memory.atomicOr64(physicalBase, 0x20))
  #expect(memory.atomicUpdate64(physicalBase, setBits: 0x80, clearBits: 0x40))
  #expect(counts.loads == 1)
  #expect(counts.stores == 1)
  #expect(counts.ors == 1)
  #expect(counts.updates == 1)
}
