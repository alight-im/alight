import TarwinObject
import Testing

// Tarwin §34 massive-scale conformance over §32's handle populations: the
// per-process default of 65,536 and the job-policy maximum of 1,048,576
// handles sustained at once, with lookups, closes, generation reuse and
// drain correct at full population. Host component evidence; the on-target
// acceptance keys still require execution on Tarwin.

private final class HeaderStock {
  let koids = KoidSource()
  let base: UnsafeMutablePointer<ObjectHeader>
  let count: Int

  init(count: Int, kind: UInt32 = TarwinKind.port, maximumRights: UInt64 = 0xffff) {
    self.count = count
    base = .allocate(capacity: count)
    for i in 0..<count {
      base.advanced(by: i).initialize(
        to: ObjectHeader(source: koids, ownerJob: 1, kind: kind, maximumRights: maximumRights)!)
    }
  }

  func header(_ i: Int) -> UnsafePointer<ObjectHeader> {
    UnsafePointer(base.advanced(by: i))
  }

  /// Release the one reference construction left on every header. Each must
  /// already have been dropped by the table work that retained it.
  func releaseAll() -> Int {
    var destroyed = 0
    for i in 0..<count where base.advanced(by: i).pointee.release() == .destroy {
      destroyed += 1
    }
    return destroyed
  }

  func teardown() {
    base.deinitialize(count: count)
    base.deallocate()
  }
}

private func withHandleTable<T>(
  slots: Int, salt: UInt8, _ body: (inout HandleTable) -> T
) -> T {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: slots)
  let result = {
    var table = HandleTable(storage: cells, salt: salt)!
    return body(&table)
  }()
  cells.deinitialize()
  cells.deallocate()
  return result
}

private func pinsCorrectly(_ reader: HandleReadView, _ name: UInt64) -> Bool {
  switch reader.pinWithinEpoch(name, kind: TarwinKind.port, need: 4) {
  case .found(let grant):
    _ = grant.drop { _ in }
    return true
  default:
    return false
  }
}

@Test func defaultProcessHandleTableSustainsItsFullPopulation() {
  let slots = Int(HandleLayout.defaultSlots)
  let headers = HeaderStock(count: 512)
  withHandleTable(slots: slots, salt: 21) { table in
    var installed = 0
    var firstName: UInt64 = 0
    while installed < slots {
      guard
        case .installed(let name) = table.install(
          headers.header(installed % headers.count), rights: 7)
      else { break }
      if installed == 0 { firstName = name }
      installed += 1
    }
    #expect(installed == slots)
    #expect(table.count == slots)
    #expect(table.freeCount == 0)
    // One more handle beyond the full default population is a limit refusal,
    // never a partial install.
    guard case .limit = table.install(headers.header(0), rights: 7) else {
      Issue.record("install beyond a full default table was not .limit")
      return
    }
    // A live name pins through the epoch reader at full population.
    #expect(pinsCorrectly(table.reader, firstName))
    // Drain closes everything live; the table is exactly empty afterwards.
    table.drain { _ in Issue.record("retired beneath a live reference") }
    #expect(table.count == 0)
    #expect(table.freeCount == slots)
    // The drained names are dead: the first name must no longer resolve.
    #expect(!pinsCorrectly(table.reader, firstName))
  }
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func maximumPolicyHandleTableSustainsAMillionHandles() {
  let slots = Int(HandleLayout.maximumSlots)
  let headers = HeaderStock(count: 1024)
  withHandleTable(slots: slots, salt: 22) { table in
    var names = [UInt64]()
    names.reserveCapacity(slots)
    var installed = 0
    while installed < slots {
      guard
        case .installed(let name) = table.install(
          headers.header(installed % headers.count), rights: 7)
      else { break }
      names.append(name)
      installed += 1
    }
    #expect(installed == slots)
    #expect(table.count == slots)
    #expect(table.freeCount == 0)
    guard case .limit = table.install(headers.header(0), rights: 7) else {
      Issue.record("install beyond a full maximum table was not .limit")
      return
    }
    // Pin a stride sample through the reader at full population: kind and
    // rights checking must be exact for every live name.
    let reader = table.reader
    var pinned = 0
    var stride = 0
    while stride < slots {
      if pinsCorrectly(reader, names[stride]) { pinned += 1 } else {
        Issue.record("live name at full population did not pin")
      }
      stride += 32_767
    }
    #expect(pinned > 30)
    // Close the middle half by name; the stale names must stop resolving
    // while the survivors keep pinning.
    var closedNames = [UInt64]()
    var index = slots / 4
    while index < slots - slots / 4 {
      closedNames.append(names[index])
      let closed = table.close(names[index]) { _ in Issue.record("retired early") }
      #expect(closed)
      index += 1
    }
    #expect(table.count == slots / 2)
    for stale in closedNames.prefix(128) {
      #expect(!pinsCorrectly(reader, stale))
    }
    #expect(pinsCorrectly(reader, names[0]))
    #expect(pinsCorrectly(reader, names[slots - 1]))
    // Refill to full: reused slots publish fresh generations whose new names
    // pin correctly and never collide with the stale ones.
    var reinstalled = 0
    while reinstalled < slots / 2 {
      guard
        case .installed(let name) = table.install(
          headers.header(reinstalled % headers.count), rights: 7)
      else { break }
      #expect(pinsCorrectly(reader, name))
      reinstalled += 1
    }
    #expect(reinstalled == slots / 2)
    #expect(table.count == slots)
    #expect(table.freeCount == 0)
    table.drain { _ in Issue.record("retired beneath a live reference") }
    #expect(table.count == 0)
    #expect(table.freeCount == slots)
  }
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}

@Test func handleChurnAtScaleKeepsGenerationsAndCountsExact() {
  let slots = 65_536
  let headers = HeaderStock(count: 256)
  withHandleTable(slots: slots, salt: 23) { table in
    var names = [UInt64](repeating: 0, count: 4096)
    // Install a working set, then churn it: close the oldest and install
    // again, many times over. Counts and lookup exactness must survive slot
    // reuse through many generations.
    for i in 0..<names.count {
      guard case .installed(let name) = table.install(headers.header(i % 256), rights: 7)
      else { Issue.record("initial install refused"); return }
      names[i] = name
    }
    #expect(table.count == names.count)
    var cursor = 0
    var rounds = 0
    while rounds < 40 {
      for _ in 0..<1024 {
        let victim = names[cursor]
        let closed = table.close(victim) { _ in Issue.record("retired early") }
        #expect(closed)
        guard case .installed(let name) = table.install(headers.header(cursor % 256), rights: 7)
        else { Issue.record("churn install refused"); return }
        names[cursor] = name
        cursor = (cursor + 1) % names.count
      }
      rounds += 1
    }
    #expect(table.count == names.count)
    let reader = table.reader
    for name in names {
      #expect(pinsCorrectly(reader, name))
    }
    table.drain { _ in Issue.record("retired beneath a live reference") }
    #expect(table.count == 0)
    #expect(table.freeCount == slots)
  }
  #expect(headers.releaseAll() == headers.count)
  headers.teardown()
}
