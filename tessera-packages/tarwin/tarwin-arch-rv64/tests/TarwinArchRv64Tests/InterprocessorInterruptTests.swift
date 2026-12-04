import TarwinArchRv64
import Testing

private let all: [RvKernelIPI] = [.stop, .remoteCall, .reschedule]

/// A supervisor interrupt file as a 64-bit hart sees it: odd-numbered EIP and
/// EIE registers do not exist, a pending and enabled identity below the
/// threshold is delivered, lowest identity first.
private struct InterruptFile {
  var delivery: UInt64 = 0
  var threshold: UInt64 = 0
  var pending: [UInt32: UInt64] = [:]
  var enable: [UInt32: UInt64] = [:]
  var faulted = false

  mutating func write(_ select: UInt32, _ value: UInt64) {
    switch select {
    case RvIMSIC.deliverySelect: delivery = value
    case RvIMSIC.thresholdSelect: threshold = value
    case 0x80...0xbf where select & 1 == 0: pending[select] = value
    case 0xc0...0xff where select & 1 == 0: enable[select] = value
    default: faulted = true
    }
  }

  mutating func signal(_ message: UInt32) {
    guard let select = RvIMSIC.pendingSelect(for: message), let bit = RvIMSIC.bit(for: message)
    else { return }
    pending[select, default: 0] |= bit
  }

  /// The identity `stopei` would report, claiming it.
  mutating func claim() -> UInt32? {
    guard delivery == 1 else { return nil }
    for identity in UInt32(1)...RvIMSIC.maximumIdentity {
      if threshold != 0 && UInt64(identity) >= threshold { return nil }
      guard let select = RvIMSIC.pendingSelect(for: identity), let bit = RvIMSIC.bit(for: identity),
        pending[select, default: 0] & bit != 0,
        enable[RvIMSIC.enableSelect(for: identity)!, default: 0] & bit != 0
      else { continue }
      pending[select]! &= ~bit
      return identity
    }
    return nil
  }
}

private func installed(pending: UInt64 = 0, enable: UInt64 = 0) -> InterruptFile {
  var file = InterruptFile()
  file.pending[RvIMSIC.pendingSelectBase] = pending
  file.enable[RvIMSIC.enableSelectBase] = enable
  let plan = RvKernelIPIFilePlan(currentPending: pending, currentEnable: enable)
  var index = 0
  while let write = plan.write(at: index) {
    file.write(write.select, write.value)
    index += 1
  }
  #expect(index == RvKernelIPIFilePlan.writeCount)
  return file
}

@Test func everyKernelIPIIsDeliveredAndClassifiedAfterTheFilePlan() {
  for ipi in all {
    var file = installed()
    #expect(!file.faulted)
    #expect(file.claim() == nil)
    file.signal(ipi.message)
    let claimed = file.claim()
    #expect(claimed.flatMap { RvKernelIPI(acknowledged: $0) } == ipi)
    #expect(file.claim() == nil)
  }
}

@Test func theFilePlanDropsStaleIPIsAndKeepsOtherIdentities() {
  // A stale reschedule and a pending device identity that is already enabled.
  let device = RvKernelIPI.firstDeviceIdentity + 5
  let deviceBit = RvIMSIC.bit(for: device)!
  let stale = RvIMSIC.bit(for: RvKernelIPI.reschedule.identity)!
  var file = installed(pending: stale | deviceBit, enable: deviceBit)
  #expect(file.claim() == device)
  #expect(file.claim() == nil)
}

@Test func stopIsTakenFirstAndAloneSurvivesTheOrdinaryMask() {
  var file = installed()
  let device = RvKernelIPI.firstDeviceIdentity
  file.enable[RvIMSIC.enableSelectBase]! |= RvIMSIC.bit(for: device)!
  for ipi in all.reversed() { file.signal(ipi.message) }
  file.signal(device)
  #expect(file.claim().flatMap { RvKernelIPI(acknowledged: $0) } == .stop)

  file.signal(RvKernelIPI.stop.message)
  file.write(RvIMSIC.thresholdSelect, RvKernelIPI.ordinaryMaskThreshold)
  #expect(file.claim().flatMap { RvKernelIPI(acknowledged: $0) } == .stop)
  // Remote call, reschedule and the device stay pending behind the mask.
  #expect(file.claim() == nil)
  for ipi in all {
    #expect(ipi.deliveredWhileOrdinaryInterruptsMasked == (ipi == .stop))
  }
  file.write(RvIMSIC.thresholdSelect, 0)
  var rest: [UInt32] = []
  while let identity = file.claim() { rest.append(identity) }
  #expect(rest.count == 3 && rest.last == device)
  #expect(RvKernelIPI(acknowledged: device) == nil && RvKernelIPI(acknowledged: 0) == nil)
}

@Test func everyIdentityNamesARegisterASixtyFourBitHartHas() {
  var file = InterruptFile()
  for identity in UInt32(1)...RvIMSIC.maximumIdentity {
    file.write(RvIMSIC.enableSelect(for: identity)!, RvIMSIC.bit(for: identity)!)
    file.write(RvIMSIC.pendingSelect(for: identity)!, RvIMSIC.bit(for: identity)!)
    #expect(RvIMSIC.indirectSelectValid(RvIMSIC.enableSelect(for: identity)!))
  }
  #expect(!file.faulted)
  #expect(!RvIMSIC.indirectSelectValid(RvIMSIC.enableSelectBase + 1))
  #expect(!RvIMSIC.indirectSelectValid(RvIMSIC.pendingSelectBase + 1))
  // Distinct identities never share a register bit.
  var seen = Set<UInt64>()
  for identity in UInt32(1)...RvIMSIC.maximumIdentity {
    let key = UInt64(RvIMSIC.enableSelect(for: identity)!) << 8
      | UInt64(RvIMSIC.bit(for: identity)!.trailingZeroBitCount)
    #expect(seen.insert(key).inserted)
  }
}

@Test func kernelIPIPlansFormAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<1_000_000 {
      let plan = RvKernelIPIFilePlan(currentPending: UInt64(i), currentEnable: UInt64(i) << 4)
      var index = 0
      while let write = plan.write(at: index) {
        sum &+= write.value
        index += 1
      }
      if let ipi = RvKernelIPI(acknowledged: UInt32(i & 7)) { sum &+= UInt64(ipi.message) }
    }
  }
  #expect(sum != 0)
  print("rv64 kernel IPI: 1000000 file plans and classifications in \(elapsed)")
}

@Test func theOrdinaryMaskHoldsEverythingButStopAndRestoresWhatItFound() {
  let both = RvOrdinaryInterruptMask.heldSources
  // Nested: unmasked file, then the mask again, then a file an outer owner
  // closed completely (threshold 1 delivers nothing, not even stop).
  for (outer, sources) in [(UInt64(0), both), (2, 0), (1, Rv64InterruptEnable.timer), (40, both)] {
    var file = installed()
    file.write(RvIMSIC.thresholdSelect, outer)
    let masked = RvOrdinaryInterruptMask.threshold(whileMasked: outer)
    let global = outer == 1 ? 0 : Rv64SStatus.sie
    let token = RvOrdinaryInterruptMask.token(
      threshold: outer, enabledSources: sources, globalInterrupts: global)
    file.write(RvIMSIC.thresholdSelect, masked)
    for ipi in all { file.signal(ipi.message) }
    let taken = file.claim().flatMap { RvKernelIPI(acknowledged: $0) }
    #expect(taken == (outer == 1 ? nil : .stop))
    #expect(outer == 1 || file.claim() == nil)
    // Restoring gives back exactly the outer state.
    #expect(RvOrdinaryInterruptMask.threshold(restoring: token) == outer)
    #expect(RvOrdinaryInterruptMask.sources(restoring: token) == sources)
    #expect(RvOrdinaryInterruptMask.globalInterrupts(restoring: token) == global)
  }
  // The external enable is never one of the held sources: stop needs it.
  #expect(RvOrdinaryInterruptMask.heldSources & Rv64InterruptEnable.external == 0)
  #expect(
    RvOrdinaryInterruptMask.sources(
      restoring: RvOrdinaryInterruptMask.token(threshold: 0, enabledSources: ~0)) == both)
}

@Test func ordinaryMaskTokensFormAtScale() {
  let clock = ContinuousClock()
  var sum: UInt64 = 0
  let elapsed = clock.measure {
    for i in 0..<1_000_000 {
      let outer = UInt64(i & 63)
      let token = RvOrdinaryInterruptMask.token(
        threshold: outer, enabledSources: UInt64(i) & RvOrdinaryInterruptMask.heldSources,
        globalInterrupts: i & 1 == 0 ? Rv64SStatus.sie : 0)
      sum &+= RvOrdinaryInterruptMask.threshold(whileMasked: outer)
      sum &+= RvOrdinaryInterruptMask.threshold(restoring: token)
      sum &+= RvOrdinaryInterruptMask.sources(restoring: token)
      sum &+= RvOrdinaryInterruptMask.globalInterrupts(restoring: token)
    }
  }
  #expect(sum != 0)
  print("rv64 ordinary mask: 1000000 mask and restore computations in \(elapsed)")
}
