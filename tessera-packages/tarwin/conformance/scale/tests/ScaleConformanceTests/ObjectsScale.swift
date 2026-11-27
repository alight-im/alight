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
