import TarwinObject
import TarwinProbeVerified
import Testing

private final class BackingLayoutPort: ProbeVerifiedBackingPorts {
  func synchronizeVerifiedProbeInstructions(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextExecutable(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextWritable(_ text: UnsafeMutableRawBufferPointer) {}
  func makeVerifiedProbeVectorReadOnly(_ page: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeVectorWritable(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMemory(
    object: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> UnsafeMutableRawBufferPointer? { nil }
  func unpinVerifiedProbeMemory(
    object: UInt64, bytes: UInt64, memory: UnsafeMutableRawBufferPointer
  ) {}
  func verifiedProbeMapEntropy() -> (UInt64, UInt64) { (1, 2) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) { (3, 4) }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { true }
}

@Test func verifiedBackingLayoutSizesExactBootMemory() throws {
  typealias Layout = ProbeVerifiedBackingStorageLayout<BackingLayoutPort>
  #expect(Layout(probeSlots: 0) == nil)
  let layout = try #require(Layout(probeSlots: 3))
  #expect(layout.rangeCapacity == 6)
  #expect(layout.pinCapacity == 192)
  #expect(layout.totalBytes % 4096 == 0)
  #expect(layout.rangesOffset % MemoryLayout<ProbeVerifiedRangeSlot>.alignment == 0)
  #expect(layout.pinsOffset % MemoryLayout<ProbeVerifiedPinSlot>.alignment == 0)
  #expect(layout.pinsOffset >= layout.rangesOffset)
  #expect(Layout(probeSlots: 1)?.totalBytes ?? 0 <= layout.totalBytes)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  #expect(layout.valid(storage: storage))
  let ranges = try #require(layout.ranges(in: storage))
  let pins = try #require(layout.pins(in: storage))
  #expect(ranges.count == 6)
  #expect(pins.count == 192)
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress!.advanced(by: 1), count: layout.totalBytes)))
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress, count: layout.totalBytes - 1)))
}

@Test func verifiedBackingLayoutInstallsOnlyDisjointLiveBacking() throws {
  typealias Layout = ProbeVerifiedBackingStorageLayout<BackingLayoutPort>
  typealias Store = ProbeVerifiedBackingStore<BackingLayoutPort>
  let layout = try #require(Layout(probeSlots: 2))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }

  // Object storage inside the table extent would be overwritten by exclusive
  // table initialization, so installation must reject it.
  let inside = storage.baseAddress!.assumingMemoryBound(to: Store.self)
  #expect(layout.install(storage: storage, backingStoreAt: inside, ports: BackingLayoutPort()) == nil)

  let outside = UnsafeMutablePointer<Store>.allocate(capacity: 1)
  defer { outside.deallocate() }
  let backing = try #require(layout.install(
    storage: storage, backingStoreAt: outside, ports: BackingLayoutPort()))
  #expect(backing == outside)
  defer { outside.deinitialize(count: 1) }

  // Two resident probes have exactly two protection ranges each. The
  // installed store accepts all four disjoint ranges and then refuses a
  // fifth rather than silently exceeding boot capacity.
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 4096, alignment: 4096)
  defer { memory.deallocate() }
  for probe in 0..<2 {
    let vector = UnsafeMutableRawBufferPointer(
      start: memory.baseAddress!.advanced(by: probe * 2 * 4096), count: 4096)
    let text = UnsafeMutableRawBufferPointer(
      start: memory.baseAddress!.advanced(by: probe * 2 * 4096 + 4096), count: 96)
    let vectorSealed = backing.pointee.sealVerifiedProbeHelperVector(vector)
    let textSealed = backing.pointee.sealVerifiedProbeText(text)
    #expect(vectorSealed)
    #expect(textSealed)
  }
  let extra = UnsafeMutableRawBufferPointer(
    start: memory.baseAddress!.advanced(by: 4 * 4096), count: 96)
  let extraSealed = backing.pointee.sealVerifiedProbeText(extra)
  #expect(!extraSealed)
  #expect(backing.pointee.rangeCount == 4)
}
