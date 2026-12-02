import TarwinMM

func pressureTests() -> Bool {
  if footprint(7, compressedStored: 8, gpu: 9, kernel: 10) != 34
    || footprint(0xffff_ffff_ffff_ffff, compressedStored: 0, gpu: 0, kernel: 1)
      != 0xffff_ffff_ffff_ffff
  {
    return false
  }
  var best = noCandidate()
  best = selectVictim(best, next: PressureCandidate(koid: 3, band: 6, bytes: 1000))
  if best.koid != 0 { return false }
  best = selectVictim(best, next: PressureCandidate(koid: 3, band: 2, bytes: 999))
  best = selectVictim(best, next: PressureCandidate(koid: 4, band: 0, bytes: 2))
  best = selectVictim(best, next: PressureCandidate(koid: 7, band: 0, bytes: 3))
  best = selectVictim(best, next: PressureCandidate(koid: 5, band: 0, bytes: 3))
  if best.koid != 5 || exceedsFootprint(6, bytes: 2, limit: 1)
    || !exceedsFootprint(0, bytes: 2, limit: 1)
  {
    return false
  }
  var purge = PurgeState(isVolatile: false, lost: false)
  if mayDiscard(purge, pinCount: 0) { return false }
  makeVolatile(&purge)
  if mayDiscard(purge, pinCount: 1) || !mayDiscard(purge, pinCount: 0) { return false }
  noteDiscard(&purge)
  makeVolatile(&purge)
  if makeNonvolatile(&purge) || mayDiscard(purge, pinCount: 0) { return false }
  makeVolatile(&purge)
  if !makeNonvolatile(&purge) { return false }
  if pressureSignalRank(0) != 0 || pressureSignalRank(1) != 1
    || pressureSignalRank(2) != 2 || pressureSignalRank(3) != 3
    || pressureSignalRank(4) != 4 || pressureSignalRank(5) != 5
    || pressureSignalRank(6) != nil || pressureSignalRank(7) != nil
  {
    return false
  }
  if jetsamAction(
    freeMemory: 20, criticalThreshold: 10,
    victim: PressureCandidate(koid: 9, band: 0, bytes: 100)) != .none
  {
    return false
  }
  if jetsamAction(
    freeMemory: 9, criticalThreshold: 10,
    victim: PressureCandidate(koid: 9, band: 0, bytes: 100)) != .terminate(9)
  {
    return false
  }
  if jetsamAction(
    freeMemory: 10, criticalThreshold: 10,
    victim: PressureCandidate(koid: 8, band: 0, bytes: 100)) != .terminate(8)
  {
    return false
  }
  if jetsamAction(freeMemory: 9, criticalThreshold: 10, victim: noCandidate())
    != .panicMisconfigured
  {
    return false
  }
  var events = [JetsamEvent](repeating: JetsamEvent(), count: 2)
  let boundedLedgerValid = events.withUnsafeMutableBufferPointer { table in
    var ledger = JetsamEventLedger(entries: table)
    guard let first = ledger.record(koid: 9, band: 0, bytes: 100, reason: .memoryPressure),
      let second = ledger.record(koid: 4, band: 2, bytes: 200, reason: .footprintLimit)
    else { return false }
    if ledger.record(koid: 5, band: 5, bytes: 50, reason: .memoryPressure) != nil
      || ledger.record(koid: 0, band: 5, bytes: 50, reason: .memoryPressure) != nil
      || ledger.record(koid: 5, band: 0, bytes: 50, reason: .memoryPressure) != nil
      || ledger.count() != 2
    {
      return false
    }
    guard let a = ledger.event(first), let b = ledger.event(second) else { return false }
    return first == 1 && second == 2 && a.koid == 9 && a.reason == .memoryPressure
      && b.koid == 4 && b.reason == .footprintLimit && ledger.event(99) == nil
  }
  guard boundedLedgerValid else { return false }

  // Lookup remains correct when the ledger carries substantial accumulated
  // history. Because serials are contiguous append-only evidence, every one of
  // these reads is a direct indexed lookup rather than a scan over prior events.
  var scaledEvents = [JetsamEvent](repeating: JetsamEvent(), count: 512)
  return scaledEvents.withUnsafeMutableBufferPointer { table in
    var ledger = JetsamEventLedger(entries: table)
    for i in 0..<512 {
      guard ledger.record(
        koid: UInt64(i + 1), band: UInt8(i % 6), bytes: UInt64(i * 4096),
        reason: i % 2 == 0 ? .memoryPressure : .footprintLimit) == UInt64(i + 1)
      else { return false }
    }
    for i in 0..<512 {
      guard let event = ledger.event(UInt64(i + 1)), event.koid == UInt64(i + 1),
        event.band == UInt8(i % 6), event.bytes == UInt64(i * 4096)
      else { return false }
    }
    return ledger.event(0) == nil && ledger.event(513) == nil && ledger.count() == 512
  }
}
