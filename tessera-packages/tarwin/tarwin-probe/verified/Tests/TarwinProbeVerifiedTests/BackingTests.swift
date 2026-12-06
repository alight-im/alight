import TarwinObject
import TarwinProbeVerified
import Testing

private final class BackingPort: ProbeVerifiedBackingPorts {
  var events: [String] = []
  var pinnedMemory: UnsafeMutableRawBufferPointer?
  var failText = false
  var failSynchronization = false

  func synchronizeVerifiedProbeInstructions(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    events.append("text-sync:\(text.count)")
    return !failSynchronization
  }

  func makeVerifiedProbeTextExecutable(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    events.append("text-x:\(text.count)")
    return !failText
  }
  func makeVerifiedProbeTextWritable(_ text: UnsafeMutableRawBufferPointer) {
    events.append("text-w:\(text.count)")
  }
  func makeVerifiedProbeVectorReadOnly(_ page: UnsafeMutableRawBufferPointer) -> Bool {
    events.append("vector-r:\(page.count)")
    return true
  }
  func makeVerifiedProbeVectorWritable(_ page: UnsafeMutableRawBufferPointer) {
    events.append("vector-w:\(page.count)")
  }
  func pinVerifiedProbeMemory(
    object: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> UnsafeMutableRawBufferPointer? {
    events.append("pin:\(bytes)")
    guard let pinnedMemory, pinnedMemory.count >= Int(bytes) else { return nil }
    return pinnedMemory
  }
  func unpinVerifiedProbeMemory(
    object: UInt64, bytes: UInt64, memory: UnsafeMutableRawBufferPointer
  ) {
    events.append("unpin:\(bytes):\(memory.count)")
  }
  func verifiedProbeMapEntropy() -> (UInt64, UInt64) { (17, 23) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) {
    (guard: 0x1122_3344_5566_7700, failure: 0x9000)
  }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool {
    events.append("meters:\(cpus)")
    return cpus <= 2
  }
}

private func withBacking<R>(_ body: (borrowing ProbeVerifiedBackingStore<BackingPort>, BackingPort) -> R) -> R {
  let ports = BackingPort()
  var ranges = [ProbeVerifiedRangeSlot](repeating: ProbeVerifiedRangeSlot(), count: 4)
  var pins = [ProbeVerifiedPinSlot](repeating: ProbeVerifiedPinSlot(), count: 4)
  return ranges.withUnsafeMutableBufferPointer { rangeStorage in
    pins.withUnsafeMutableBufferPointer { pinStorage in
      let backing = ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: rangeStorage, pinStorage: pinStorage)!
      return body(backing, ports)
    }
  }
}

@Test func backingSealsExactNonoverlappingSpansAndReversesThemOnce() {
  withBacking { backing, ports in
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
    defer { memory.deallocate() }
    let vector = UnsafeMutableRawBufferPointer(start: memory.baseAddress, count: 4096)
    let text = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4096, count: 100)
    let overlapping = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4096, count: 4096)
    let distinct = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 8192, count: 4)

    let vectorSealed = backing.sealVerifiedProbeHelperVector(vector)
    let textSealed = backing.sealVerifiedProbeText(text)
    let overlapRefused = !backing.sealVerifiedProbeText(overlapping)
    let distinctSealed = backing.sealVerifiedProbeText(distinct)
    let sealedRangeCount = backing.rangeCount
    #expect(vectorSealed)
    #expect(textSealed)
    #expect(overlapRefused)
    #expect(distinctSealed)
    #expect(sealedRangeCount == 3)

    backing.unsealVerifiedProbeText(text)
    backing.unsealVerifiedProbeText(text)
    backing.unsealVerifiedProbeHelperVector(vector)
    backing.unsealVerifiedProbeText(distinct)
    let finalRangeCount = backing.rangeCount
    let rangeFailures = backing.failureCount
    #expect(finalRangeCount == 0)
    #expect(rangeFailures == 1)
    #expect(ports.events == [
      "vector-r:4096", "text-sync:100", "text-x:100", "text-sync:4", "text-x:4",
      "text-w:100", "vector-w:4096", "text-w:4",
    ])
  }
}

@Test func instructionSynchronizationFailureLeavesTextUnsealed() {
  withBacking { backing, ports in
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { memory.deallocate() }
    let text = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4096, count: 100)
    ports.failSynchronization = true

    let failedSeal = backing.sealVerifiedProbeText(text)
    let rangesAfterFailure = backing.rangeCount
    #expect(!failedSeal)
    #expect(rangesAfterFailure == 0)
    #expect(ports.events == ["text-sync:100"])

    ports.failSynchronization = false
    let coherentSeal = backing.sealVerifiedProbeText(text)
    let rangesAfterSeal = backing.rangeCount
    #expect(coherentSeal)
    #expect(rangesAfterSeal == 1)
    backing.unsealVerifiedProbeText(text)
    #expect(ports.events == [
      "text-sync:100", "text-sync:100", "text-x:100", "text-w:100",
    ])
  }
}

@Test func backingPinTokensReleaseExactlyTheirLivePin() throws {
  withBacking { backing, ports in
    let mapMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    defer { mapMemory.deallocate() }
    ports.pinnedMemory = mapMemory

    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: ObjectHeader(
      source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory, maximumRights: 0)!)
    defer {
      header.deinitialize(count: 1)
      header.deallocate()
      koids.deinitialize(count: 1)
      koids.deallocate()
    }

    let pin = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 128)
    let activeAfterPin = backing.pinCount
    #expect(pin != nil)
    #expect(activeAfterPin == 1)
    #expect(pin?.bytes.count == 256)
    backing.unpinVerifiedProbeMap(pin?.token ?? 0)
    let activeAfterUnpin = backing.pinCount
    backing.unpinVerifiedProbeMap(pin?.token ?? 0)
    let pinFailures = backing.failureCount
    let key = backing.verifiedProbeMapKey()
    #expect(activeAfterUnpin == 0)
    #expect(pinFailures == 1)
    #expect(ports.events == ["pin:128", "unpin:128:256"])
    #expect(key == (17, 23))
  }
}

@Test func backingForwardsInstructionMeterEvidenceExactly() {
  withBacking { backing, ports in
    let two = backing.verifiedProbeInstructionMetersArmed(cpus: 2)
    let three = backing.verifiedProbeInstructionMetersArmed(cpus: 3)
    #expect(two)
    #expect(!three)
    #expect(ports.events == ["meters:2", "meters:3"])
  }
}
