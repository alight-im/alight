import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance over §9's object population: hundreds
// of thousands of live object headers at once, koid uniqueness across the
// population, reference and handle counting exact under churn, signals exact
// per object. Host component evidence; the on-target acceptance keys still
// require execution on Tarwin.

@Test func hundredsOfThousandsOfObjectsStayExactAtOnce() {
  let count = 262_144
  let koids = KoidSource()
  let base = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: count)
  // Every object constructs with a distinct koid; none may repeat across
  // the whole population.
  var constructed = 0
  for i in 0..<count {
    guard
      let header = ObjectHeader(
        source: koids, ownerJob: UInt64(1 + i % 1024), kind: TarwinKind.port,
        maximumRights: 0xffff)
    else { break }
    base.advanced(by: i).initialize(to: header)
    constructed += 1
  }
  #expect(constructed == count)
  var seen = Set<UInt64>()
  seen.reserveCapacity(count)
  var duplicates = 0
  for i in stride(from: 0, to: count, by: 1) {
    let koid = base.advanced(by: i).pointee.koid
    if !seen.insert(koid).inserted { duplicates += 1 }
  }
  #expect(duplicates == 0)
  // Reference counting exact across the population: retainIfLive then
  // release returns the object to exactly one constructor reference.
  var countingFailures = 0
  for i in stride(from: 0, to: count, by: 97) {
    let header = base.advanced(by: i)
    if !header.pointee.retainIfLive() { countingFailures += 1 }
    if header.pointee.release() != .stillLive { countingFailures += 1 }
  }
  #expect(countingFailures == 0)
  // Signals are per-object exact at scale: setting distinct bits on strided
  // objects never leaks into their neighbors.
  var signalFailures = 0
  for i in stride(from: 0, to: count, by: 1_024) {
    let bits = UInt32(1 << (i / 1_024 % 8))
    _ = base.advanced(by: i).pointee.updateSignals(clear: 0, set: bits)
    if base.advanced(by: i).pointee.signals & bits != bits { signalFailures += 1 }
    let neighbor = min(i + 1, count - 1)
    if neighbor != i, base.advanced(by: neighbor).pointee.signals & bits != 0 {
      signalFailures += 1
    }
  }
  #expect(signalFailures == 0)
  // Teardown: the constructor reference destroys every object exactly once.
  var destroyed = 0
  for i in 0..<count where base.advanced(by: i).pointee.release() == .destroy {
    destroyed += 1
  }
  #expect(destroyed == count)
  base.deinitialize(count: count)
  base.deallocate()
}

@Test func objectChurnAtScaleKeepsKoidsAndCountsExact() {
  // Churn: a rolling window of objects constructed and destroyed thousands
  // of times over — koids never repeat across the churn, and every release
  // outcome is exact.
  let window = 4_096
  let rounds = 25
  let koids = KoidSource()
  let base = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: window)
  var initialized = 0
  defer {
    base.deinitialize(count: initialized)
    base.deallocate()
  }
  var allKoids = Set<UInt64>()
  var repeatedKoids = 0
  var outcomeFailures = 0
  for round in 0..<rounds {
    for i in 0..<window {
      guard
        let header = ObjectHeader(
          source: koids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)
      else { outcomeFailures += 1; continue }
      base.advanced(by: i).initialize(to: header)
    }
    initialized = window
    for i in stride(from: 0, to: window, by: 64) {
      if !allKoids.insert(base.advanced(by: i).pointee.koid).inserted { repeatedKoids += 1 }
    }
    // Destroy in reverse construction order within each round; every one
    // must be the last reference.
    for i in stride(from: window - 1, through: 0, by: -1) {
      let action = base.advanced(by: i).pointee.release()
      if action != .destroy { outcomeFailures += 1 }
      base.advanced(by: i).deinitialize(count: 1)
    }
    initialized = 0
    _ = round
  }
  #expect(repeatedKoids == 0)
  #expect(outcomeFailures == 0)
}

@Test func handleReferenceCountingIsExactAcrossThePopulation() {
  // Handle references count closeable capabilities, independent of object
  // destruction: the one-to-zero transition answers true exactly once per
  // object across the whole population, and an extra release never fires.
  let count = 65_536
  let koids = KoidSource()
  let base = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: count)
  var constructed = 0
  for i in 0..<count {
    guard
      let header = ObjectHeader(
        source: koids, ownerJob: 1, kind: TarwinKind.port, maximumRights: 0xffff)
    else { break }
    base.advanced(by: i).initialize(to: header)
    constructed += 1
  }
  #expect(constructed == count)
  var failures = 0
  for i in 0..<count {
    let header = base.advanced(by: i)
    // Two handle references each.
    if !header.pointee.retainHandle() { failures += 1 }
    if !header.pointee.retainHandle() { failures += 1 }
    if header.pointee.handleReferenceCount != 2 { failures += 1 }
    // The first release is not the transition; the second is exactly it;
    // a third against a zero count is a plain false, never a second fire.
    if header.pointee.releaseHandle() { failures += 1 }
    if header.pointee.handleReferenceCount != 1 { failures += 1 }
    if !header.pointee.releaseHandle() { failures += 1 }
    if header.pointee.releaseHandle() { failures += 1 }
  }
  #expect(failures == 0)
  // Destruction is by object reference: the constructor's one reference
  // released after the handle accounting destroys each object exactly once.
  var destroyed = 0
  for i in 0..<count where base.advanced(by: i).pointee.release() == .destroy {
    destroyed += 1
  }
  #expect(destroyed == count)
  base.deinitialize(count: count)
  base.deallocate()
}

private enum KindPinOutcome: Equatable {
  case found, wrongType, accessDenied, invalidHandle
}

private func kindPinOutcome(
  _ reader: HandleReadView, _ name: UInt64, kind: UInt32, need: UInt64
) -> KindPinOutcome {
  switch reader.pinWithinEpoch(name, kind: kind, need: need) {
  case .found(let grant):
    _ = grant.drop { _ in }
    return .found
  case .wrongType: return .wrongType
  case .accessDenied: return .accessDenied
  case .invalidHandle: return .invalidHandle
  }
}

@Test func everyObjectKindAtScaleKeepsHandleKindAndRightsExact() {
  // Every allocated object kind of §9, thousands of instances of each, live
  // behind handles in one table at once. Lookup must apply the object's own
  // kind and the handle's narrowed rights to every member of the population.
  let kinds: [UInt32] = Array(1...16) + Array(19...32)
  let perKind = 2_048
  let count = kinds.count * perKind
  let slots = Int(HandleLayout.defaultSlots)
  #expect(count < slots)

  let koids = KoidSource()
  let base = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: count)
  var constructed = 0
  defer {
    base.deinitialize(count: constructed)
    base.deallocate()
  }
  var maximumRights = [UInt64](repeating: 0, count: count)
  var constructionFailures = 0
  for (kindIndex, kind) in kinds.enumerated() {
    for member in 0..<perKind {
      let index = kindIndex * perKind + member
      var maximum = TarwinRights.genericMask
      if kind == TarwinKind.presence {
        maximum &= ~(TarwinRights.duplicate | TarwinRights.transfer)
      }
      guard
        let header = ObjectHeader(
          source: koids, ownerJob: UInt64(1 + kindIndex), kind: kind,
          maximumRights: maximum)
      else {
        constructionFailures += 1
        continue
      }
      base.advanced(by: index).initialize(to: header)
      maximumRights[index] = maximum
      constructed += 1
    }
  }
  #expect(constructionFailures == 0)
  #expect(constructed == count)

  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: slots)
  var table = HandleTable(storage: cells, salt: 24)!
  var names = [UInt64](repeating: 0, count: count)
  var installFailures = 0
  for index in 0..<count {
    let rights = maximumRights[index] & ~TarwinRights.grant
    guard
      case .installed(let name) = table.install(
        UnsafePointer(base.advanced(by: index)), rights: rights)
    else {
      installFailures += 1
      continue
    }
    names[index] = name
  }
  #expect(installFailures == 0)
  #expect(table.count == count)

  // The exact-kind lookup of every live handle succeeds with rights the
  // handle carries. The wrong-kind and missing-right views are checked over
  // a dense stride of the same population.
  let reader = table.reader
  var exactFailures = 0
  for index in 0..<count {
    let kind = kinds[index / perKind]
    if kindPinOutcome(reader, names[index], kind: kind, need: TarwinRights.read | TarwinRights.write)
      != .found
    {
      exactFailures += 1
    }
  }
  #expect(exactFailures == 0)

  var negativeFailures = 0
  for index in stride(from: 0, to: count, by: 97) {
    let kind = kinds[index / perKind]
    let wrongKind = kind == TarwinKind.port ? TarwinKind.event : TarwinKind.port
    if kindPinOutcome(reader, names[index], kind: wrongKind, need: 0) != .wrongType {
      negativeFailures += 1
    }
    if kindPinOutcome(reader, names[index], kind: kind, need: TarwinRights.grant)
      != .accessDenied
    {
      negativeFailures += 1
    }
  }
  #expect(negativeFailures == 0)

  // Drain removes the whole mixed-kind population exactly once. Constructor
  // references then destroy every object exactly once; no kind's ownership
  // path leaks or double-drops its reference.
  table.drain { _ in Issue.record("retired beneath a live constructor reference") }
  #expect(table.count == 0)
  #expect(table.freeCount == slots)
  for index in stride(from: 0, to: count, by: 997) {
    #expect(kindPinOutcome(reader, names[index], kind: 0, need: 0) == .invalidHandle)
  }
  var destroyed = 0
  for index in 0..<count where base.advanced(by: index).pointee.release() == .destroy {
    destroyed += 1
  }
  #expect(destroyed == count)
  cells.deinitialize()
  cells.deallocate()
}
