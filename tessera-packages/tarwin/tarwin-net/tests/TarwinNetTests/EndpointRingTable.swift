import TarwinNetIPv6
import TarwinIPC
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The ring-operation table over storage the test owns, against a plain
/// model: a dictionary of ticket to entry and the per-port order.
final class EndpointRingTableTests: XCTestCase {
  /// Real operations, since the table carries them opaquely.
  private var slab: UnsafeMutableBufferPointer<PortSlot>!
  private var port: UnsafeMutablePointer<CompletionPort>!

  override func setUp() {
    slab = .allocate(capacity: 4_096)
    slab.initialize(repeating: PortSlot())
    port = .allocate(capacity: 1)
    port.initialize(to: CompletionPort(storage: slab)!)
  }

  override func tearDown() {
    port.deinitialize(count: 1)
    port.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }

  private func operation(attachment: UInt64) -> PortOperation {
    port.pointee.reserve(object: 1 << 62, key: 1, kind: 7, attachment: attachment)!
  }

  private func entry(port: UInt64, call: UInt64, key: UInt64, ticket: UInt64) -> EndpointRingEntry {
    EndpointRingEntry(
      port: port, operation: operation(attachment: ticket), call: call, key: key,
      operand0: ticket &+ 1, operand1: 0, operand2: 0, operand3: 0, operand4: 0,
      started: false)
  }

  private func withTable(_ capacity: Int, _ body: (EndpointRingTable) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: EndpointRingTable.storageWords(capacity: capacity)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(EndpointRingTable(formatting: words, capacity: capacity)!)
  }

  private func tickets(of table: EndpointRingTable, port: UInt64) -> [UInt64] {
    var out: [UInt64] = []
    var name = table.firstOfPort(port)
    while let current = name {
      out.append(table.ticket(of: current)!)
      name = table.nextInPortChain(current)
    }
    return out
  }

  func testOperationsAreFoundByTicketAndRetire() {
    withTable(8) { table in
      XCTAssertEqual(table.count, 0)
      XCTAssertNil(table.number(of: 1))
      let first = entry(port: 100, call: 40, key: 7, ticket: 1)
      let second = entry(port: 100, call: 42, key: 8, ticket: 2)
      XCTAssertNotNil(table.insert(first, ticket: 1))
      XCTAssertNotNil(table.insert(second, ticket: 2))
      XCTAssertEqual(table.count, 2)
      let name = table.number(of: 2)!
      let found = table.entry(name)!
      XCTAssertEqual(found.port, 100)
      XCTAssertEqual(found.call, 42)
      XCTAssertEqual(found.key, 8)
      XCTAssertEqual(found.operand0, 3)
      XCTAssertFalse(found.started)
      XCTAssertEqual(found.operation, table.entry(name)!.operation)
      // Started is mutable in place; the rest of the entry is not touched.
      XCTAssertTrue(table.markStarted(name))
      XCTAssertTrue(table.entry(name)!.started)
      XCTAssertFalse(table.markStarted(0))
      // Retirement returns exactly what was admitted.
      let removed = table.remove(name)!
      XCTAssertEqual(removed.operation, second.operation)
      XCTAssertTrue(removed.started)
      XCTAssertNil(table.number(of: 2))
      XCTAssertNil(table.remove(name))
      XCTAssertEqual(table.count, 1)
    }
  }

  func testAFullTableRefusesAndTheMoveKeepsEveryOperation() {
    withTable(2) { table in
      XCTAssertNotNil(table.insert(entry(port: 100, call: 40, key: 1, ticket: 1), ticket: 1))
      XCTAssertNotNil(table.insert(entry(port: 200, call: 40, key: 2, ticket: 2), ticket: 2))
      XCTAssertNil(table.insert(entry(port: 100, call: 40, key: 3, ticket: 3), ticket: 3))
      XCTAssertEqual(table.count, 2)
      // Move into larger storage: names are kept, so both still answer.
      let needed = EndpointRingTable.storageWords(capacity: 8)!
      let larger = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
      larger.initialize(repeating: 0)
      defer { larger.deallocate() }
      let moved = EndpointRingTable(formatting: larger, capacity: 8)!
      XCTAssertTrue(table.move(into: moved))
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(moved.count, 2)
      XCTAssertEqual(moved.entry(moved.number(of: 1)!)!.key, 1)
      XCTAssertEqual(moved.entry(moved.number(of: 2)!)!.port, 200)
      // The larger table admits again.
      XCTAssertNotNil(moved.insert(entry(port: 100, call: 40, key: 3, ticket: 3), ticket: 3))
      XCTAssertEqual(tickets(of: moved, port: 100), [3, 1])
    }
  }

  func testMoveAfterRetirementsKeepsNamesTicketsAndPortChains() {
    withTable(8) { table in
      for ticket: UInt64 in 1...6 {
        let port = UInt64(100 + (ticket - 1) % 3 * 100)
        XCTAssertNotNil(table.insert(entry(port: port, call: 40, key: ticket, ticket: ticket), ticket: ticket))
      }
      _ = table.remove(table.number(of: 2)!)
      _ = table.remove(table.number(of: 4)!)
      XCTAssertNotNil(table.insert(entry(port: 100, call: 40, key: 7, ticket: 7), ticket: 7))
      let names = Dictionary(uniqueKeysWithValues: (UInt64(1)...7).compactMap { ticket in
        table.number(of: ticket).map { (ticket, $0) }
      })
      XCTAssertEqual(names.count, 5)

      let needed = EndpointRingTable.storageWords(capacity: 16)!
      let larger = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
      larger.initialize(repeating: 0)
      defer { larger.deallocate() }
      let moved = EndpointRingTable(formatting: larger, capacity: 16)!
      XCTAssertTrue(table.move(into: moved))
      XCTAssertEqual(moved.count, 5)
      for (ticket, name) in names {
        XCTAssertEqual(moved.number(of: ticket), name)
        XCTAssertEqual(moved.ticket(of: name), ticket)
        XCTAssertEqual(moved.entry(name)?.key, ticket)
      }
      XCTAssertEqual(tickets(of: moved, port: 100), [7, 1])
      XCTAssertEqual(tickets(of: moved, port: 200), [5])
      XCTAssertEqual(tickets(of: moved, port: 300), [6, 3])
      // The free chain holds both the records retirements returned and the
      // records the larger storage adds: the moved table fills exactly.
      for ticket: UInt64 in 8...18 {
        XCTAssertNotNil(
          moved.insert(entry(port: 100, call: 40, key: ticket, ticket: ticket), ticket: ticket))
      }
      XCTAssertEqual(moved.count, 16)
      XCTAssertNil(moved.insert(entry(port: 100, call: 40, key: 19, ticket: 19), ticket: 19))
      for ticket: UInt64 in 8...18 {
        XCTAssertEqual(moved.entry(moved.number(of: ticket)!)?.key, ticket)
      }
      XCTAssertEqual(Array(tickets(of: moved, port: 100).prefix(3)), [18, 17, 16])
    }
  }

  func testPortChainsWalkOnlyThePortsOwnOperations() {
    withTable(16) { table in
      for ticket: UInt64 in 1...6 {
        let port: UInt64 = ticket % 2 == 0 ? 200 : 100
        XCTAssertNotNil(table.insert(entry(port: port, call: 40, key: ticket, ticket: ticket), ticket: ticket))
      }
      // Newest first: each admission joins the head of its port's chain.
      XCTAssertEqual(tickets(of: table, port: 100), [5, 3, 1])
      XCTAssertEqual(tickets(of: table, port: 200), [6, 4, 2])
      XCTAssertNil(table.firstOfPort(300))
      // Removing the head and the tail leaves the chain whole.
      _ = table.remove(table.number(of: 5)!)
      _ = table.remove(table.number(of: 1)!)
      XCTAssertEqual(tickets(of: table, port: 100), [3])
      _ = table.remove(table.number(of: 3)!)
      XCTAssertNil(table.firstOfPort(100))
      // The other port's chain never changed.
      XCTAssertEqual(tickets(of: table, port: 200), [6, 4, 2])
      // And the emptied port indexes again once it admits.
      XCTAssertNotNil(table.insert(entry(port: 100, call: 40, key: 7, ticket: 7), ticket: 7))
      XCTAssertEqual(tickets(of: table, port: 100), [7])
    }
  }

  func testChurnAgainstAModel() {
    withTable(32) { table in
      var state: UInt64 = 99
      func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
      }
      var model: [UInt64: (port: UInt64, key: UInt64)] = [:]
      var ticket: UInt64 = 0
      for _ in 0..<4_000 {
        if model.count < 24, next(3) != 0 {
          ticket += 1
          let port = UInt64(100 + next(4) * 100)
          XCTAssertNotNil(
            table.insert(entry(port: port, call: 40, key: ticket, ticket: ticket), ticket: ticket))
          model[ticket] = (port, ticket)
        } else if !model.isEmpty {
          let victim = model.keys.sorted()[next(model.count)]
          let name = table.number(of: victim)
          XCTAssertNotNil(name)
          let removed = table.remove(name!)!
          XCTAssertEqual(removed.key, model[victim]!.key)
          model[victim] = nil
        }
        XCTAssertEqual(table.count, model.count)
      }
      // Whatever survived is found with its own facts, on its own port only.
      for (ticket, facts) in model {
        let name = table.number(of: ticket)
        XCTAssertNotNil(name)
        XCTAssertEqual(table.entry(name!)!.port, facts.port)
        XCTAssertTrue(tickets(of: table, port: facts.port).contains(ticket))
      }
      for port: UInt64 in [100, 200, 300, 400] {
        for found in tickets(of: table, port: port) {
          XCTAssertEqual(model[found]?.port, port)
        }
      }
    }
  }

  func testAttachingStorageHoldsTheSameTable() {
    let needed = EndpointRingTable.storageWords(capacity: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let formatted = EndpointRingTable(formatting: words, capacity: 4)!
    XCTAssertNotNil(formatted.insert(entry(port: 100, call: 40, key: 1, ticket: 1), ticket: 1))
    // A copy of the value names the same storage.
    let copy = formatted
    XCTAssertEqual(copy.count, 1)
    XCTAssertNotNil(copy.number(of: 1))
    // An attach over the same words reads what formatting wrote.
    let attached = EndpointRingTable(attaching: words)!
    XCTAssertEqual(attached.count, 1)
    XCTAssertEqual(attached.entry(attached.number(of: 1)!)!.key, 1)
    // Too-short or unformatted storage does not attach.
    let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    short.initialize(repeating: 0)
    defer { short.deallocate() }
    XCTAssertNil(EndpointRingTable(attaching: short))
    XCTAssertNil(EndpointRingTable.storageWords(capacity: 0))
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for finding a port's chain and walking its four operations
  /// with `unrelated` operations of other ports in the table.
  private func portWalkCost(unrelated: Int) -> Double {
    let capacity = unrelated + 8
    let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: capacity)
    slab.initialize(repeating: PortSlot())
    defer {
      slab.deinitialize()
      slab.deallocate()
    }
    let completion = UnsafeMutablePointer<CompletionPort>.allocate(capacity: 1)
    completion.initialize(to: CompletionPort(storage: slab)!)
    defer {
      completion.deinitialize(count: 1)
      completion.deallocate()
    }
    let needed = EndpointRingTable.storageWords(capacity: capacity)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let table = EndpointRingTable(formatting: words, capacity: capacity)!
    func makeEntry(port: UInt64, ticket: UInt64) -> EndpointRingEntry {
      EndpointRingEntry(
        port: port,
        operation: completion.pointee.reserve(object: 1 << 62, key: 1, kind: 7, attachment: ticket)!,
        call: 40, key: ticket, operand0: 0, operand1: 0, operand2: 0, operand3: 0,
        operand4: 0, started: false)
    }
    // The chain being closed has four operations; everything else belongs to
    // other ports and must not be walked.
    for ticket: UInt64 in 1...4 {
      XCTAssertNotNil(table.insert(makeEntry(port: 77, ticket: ticket), ticket: ticket))
    }
    for index in 0..<unrelated {
      let ticket = UInt64(100 + index)
      let otherPort = UInt64(1_000 + index % 97)
      XCTAssertNotNil(table.insert(makeEntry(port: otherPort, ticket: ticket), ticket: ticket))
    }

    let rounds = 20_000
    var best = Double.infinity
    for _ in 0..<5 {
      var seen = 0
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        var count = 0
        var name = table.firstOfPort(77)
        while let current = name {
          count += 1
          name = table.nextInPortChain(current)
        }
        seen += count
      }
      precondition(seen == rounds * 4)
      best = min(best, Double(Self.nanoseconds() - start) / Double(rounds))
    }
    return best
  }

  func testPortChainCostDoesNotGrowWithUnrelatedOperations() {
    let small = portWalkCost(unrelated: 64)
    let large = portWalkCost(unrelated: 32_768)
    print("EndpointRingTable: \(Int(small)) ns/port walk beside 64 unrelated, \(Int(large)) ns beside 32768")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}
