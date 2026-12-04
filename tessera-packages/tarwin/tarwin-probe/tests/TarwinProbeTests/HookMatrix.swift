import Testing

@testable import TarwinProbe

@Test func hookEffectMatrixMatchesTheSpecTableExactly() {
  let observers: [ProbeHook] = [
    .tracepoint, .entry, .exit, .scheduler, .sysEnter, .sysExit, .block, .fileEvent, .audit,
  ]
  for hook in observers {
    #expect(effectAllowed(hook, .readContext))
    #expect(effectAllowed(hook, .mapRead))
    #expect(effectAllowed(hook, .mapAccess))
    #expect(effectAllowed(hook, .ringWrite))
    for verdict: ProbeEffect in [.pass, .drop, .redirect, .mark] {
      #expect(!effectAllowed(hook, verdict))
    }
    #expect(verdictAllowed(hook, .none))
    #expect(!verdictAllowed(hook, .pass))
    #expect(!verdictAllowed(hook, .drop))
    #expect(!verdictAllowed(hook, .redirect(1)))
    #expect(!verdictAllowed(hook, .mark(1)))
  }

  for action: ProbeEffect in [.pass, .drop, .redirect, .mark, .readContext] {
    #expect(effectAllowed(.packet, action))
  }
  #expect(effectAllowed(.packet, .mapRead))
  #expect(!effectAllowed(.packet, .mapAccess))
  #expect(!effectAllowed(.packet, .ringWrite))
  #expect(verdictAllowed(.packet, .pass))
  #expect(verdictAllowed(.packet, .drop))
  #expect(verdictAllowed(.packet, .redirect(7)))
  #expect(verdictAllowed(.packet, .mark(7)))
  #expect(!verdictAllowed(.packet, .none))

  #expect(effectAllowed(.endpoint, .readContext))
  #expect(effectAllowed(.endpoint, .mapRead))
  #expect(effectAllowed(.endpoint, .pass))
  #expect(effectAllowed(.endpoint, .drop))
  #expect(!effectAllowed(.endpoint, .redirect))
  #expect(!effectAllowed(.endpoint, .mark))
  #expect(!effectAllowed(.endpoint, .mapAccess))
  #expect(!effectAllowed(.endpoint, .ringWrite))
  #expect(verdictAllowed(.endpoint, .pass))
  #expect(verdictAllowed(.endpoint, .drop))
  #expect(!verdictAllowed(.endpoint, .redirect(7)))
  #expect(!verdictAllowed(.endpoint, .mark(7)))
  #expect(!verdictAllowed(.endpoint, .none))
}

@Test func hashHelperMaintainsLookupReachabilityAcrossATombstoneHeavyCollisionChain() {
  let capacity: UInt64 = 128
  var cells = [HashEntry](repeating: HashEntry(state: .empty, key: 0, value: 0), count: Int(capacity))
  func get(_ index: UInt64) -> HashEntry { cells[Int(index)] }
  func put(_ index: UInt64, _ entry: HashEntry) { cells[Int(index)] = entry }

  // Every key collides at slot zero. The helper owns insertion from an empty
  // map, so every present key must remain inside the bounded 64-slot proof window.
  var inserted: [UInt64] = []
  for key in UInt64(1)...64 {
    let reply = hashOperation(capacity, key, key * 10, 0, .insert, get, put)
    #expect(reply.status == .inserted)
    inserted.append(key)
  }
  #expect(hashOperation(capacity, 65, 650, 0, .insert, get, put).status == .full)

  // Delete every other key, then confirm no tombstone hides a survivor and no
  // reinserted key duplicates or displaces it.
  for key in inserted where key % 2 == 1 {
    #expect(hashOperation(capacity, key, 0, 0, .erase, get, put).status == .removed)
  }
  for key in inserted where key % 2 == 0 {
    #expect(hashOperation(capacity, key, 0, 0, .lookup, get, put).status == .found)
  }
  for key in inserted where key % 2 == 1 {
    #expect(hashOperation(capacity, key, key * 100, 0, .insert, get, put).status == .inserted)
  }
  var uniqueKeys = Set<UInt64>()
  for cell in cells where cell.state == .present {
    #expect(!uniqueKeys.contains(cell.key))
    uniqueKeys.insert(cell.key)
  }
  #expect(uniqueKeys.count == 64)
}

@Test func hashHelperDoesNotImposeAPowerOfTwoCapacity() {
  let capacity: UInt64 = 65
  var cells = [HashEntry](repeating: HashEntry(state: .empty, key: 0, value: 0), count: Int(capacity))
  func get(_ index: UInt64) -> HashEntry { cells[Int(index)] }
  func put(_ index: UInt64, _ entry: HashEntry) { cells[Int(index)] = entry }

  // hashes 64, 129 and 194 all start at slot 64. The second and third
  // insertions wrap to slots zero and one without losing reachability.
  #expect(hashOperation(capacity, 1, 10, 64, .insert, get, put).status == .inserted)
  #expect(hashOperation(capacity, 2, 20, 129, .insert, get, put).status == .inserted)
  #expect(hashOperation(capacity, 3, 30, 194, .insert, get, put).status == .inserted)
  #expect(hashOperation(capacity, 1, 0, 64, .lookup, get, put).value == 10)
  #expect(hashOperation(capacity, 2, 0, 129, .lookup, get, put).value == 20)
  #expect(hashOperation(capacity, 3, 0, 194, .lookup, get, put).value == 30)
  #expect(hashOperation(capacity, 2, 0, 129, .erase, get, put).status == .removed)
  #expect(hashOperation(capacity, 3, 0, 194, .lookup, get, put).value == 30)
}
