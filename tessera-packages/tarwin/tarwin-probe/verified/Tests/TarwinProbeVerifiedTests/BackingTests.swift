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
    return cpus == 2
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

@Test func backingRangesSurviveBalancedInsertAndDeleteOrders() {
  let ports = BackingPort()
  var ranges = [ProbeVerifiedRangeSlot](repeating: ProbeVerifiedRangeSlot(), count: 128)
  var pins = [ProbeVerifiedPinSlot](repeating: ProbeVerifiedPinSlot(), count: 1)
  ranges.withUnsafeMutableBufferPointer { rangeStorage in
    pins.withUnsafeMutableBufferPointer { pinStorage in
      let backing = ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: rangeStorage, pinStorage: pinStorage)!
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
      defer { memory.deallocate() }

      var insertion: [Int] = []
      for step in 0..<64 { insertion.append((step * 37) % 64) }
      for index in insertion {
        let text = UnsafeMutableRawBufferPointer(
          start: memory.baseAddress!.advanced(by: index * 4096), count: 128)
        let sealed = backing.sealVerifiedProbeText(text)
        #expect(sealed)
      }
      #expect(backing.rangeCount == 64)
      let spanning = UnsafeMutableRawBufferPointer(start: memory.baseAddress, count: 8192)
      let spanningSealed = backing.sealVerifiedProbeText(spanning)
      #expect(!spanningSealed)
      #expect(backing.rangeCount == 64)

      for index in insertion.reversed() {
        let text = UnsafeMutableRawBufferPointer(
          start: memory.baseAddress!.advanced(by: index * 4096), count: 128)
        backing.unsealVerifiedProbeText(text)
      }
      #expect(backing.rangeCount == 0)
      #expect(backing.failureCount == 0)

      // Deletion returned every physical slot, including slots removed through
      // two-child AVL successor moves, so the full population can be admitted
      // again without depending on insertion history.
      for step in 0..<64 {
        let index = (step * 19) % 64
        let text = UnsafeMutableRawBufferPointer(
          start: memory.baseAddress!.advanced(by: index * 4096), count: 128)
        let sealedAgain = backing.sealVerifiedProbeText(text)
        #expect(sealedAgain)
      }
      #expect(backing.rangeCount == 64)
    }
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

    // A recycled slot must mint a fresh token. The stale token names no live
    // pin even while that same slot backs a later attachment.
    let replacement = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 128)
    #expect(replacement != nil)
    #expect(replacement?.token != pin?.token)
    backing.unpinVerifiedProbeMap(pin?.token ?? 0)
    #expect(backing.pinCount == 1)
    backing.unpinVerifiedProbeMap(replacement?.token ?? 0)
    backing.unpinVerifiedProbeMap(replacement?.token ?? 0)
    let pinFailures = backing.failureCount
    let key = backing.verifiedProbeMapKey()
    #expect(activeAfterUnpin == 0)
    #expect(pinFailures == 2)
    #expect(ports.events == ["pin:128", "unpin:128:256", "pin:128", "unpin:128:256"])
    #expect(key == (17, 23))
  }
}

@Test func backingPinCapacityIsExactAndFreeSlotsRecycle() {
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

    var tokens: [UInt64] = []
    for _ in 0..<4 {
      let pin = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 64)
      #expect(pin != nil)
      if let pin { tokens.append(pin.token) }
    }
    let beyondCapacity = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 64)
    #expect(beyondCapacity == nil)
    #expect(backing.pinCount == 4)

    backing.unpinVerifiedProbeMap(tokens[0])
    let recycled = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 64)
    #expect(recycled != nil)
    #expect(recycled?.token != tokens[0])
    if let recycled { tokens.append(recycled.token) }
    for token in tokens.dropFirst() { backing.unpinVerifiedProbeMap(token) }
    #expect(backing.pinCount == 0)
  }
}

@Test func backingForwardsInstructionMeterEvidenceExactly() {
  withBacking { backing, ports in
    let one = backing.verifiedProbeInstructionMetersArmed(cpus: 1)
    let two = backing.verifiedProbeInstructionMetersArmed(cpus: 2)
    let three = backing.verifiedProbeInstructionMetersArmed(cpus: 3)
    #expect(!one)
    #expect(two)
    #expect(!three)
    #expect(ports.events == ["meters:1", "meters:2", "meters:3"])
  }
}
