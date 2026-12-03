import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class MessageVectorTests: XCTestCase {
  func testVectorsAreAllocatedPerSlotAllOrNothing() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 3, messageVectorCount: 6))
    let free = machine.freeMessageVectorCount
    XCTAssertNil(machine.allocateMessageVectors(slot: 0, count: 1, target: 0), "no slot")
    XCTAssertNil(machine.allocateMessageVectors(slot: 7, count: 1, target: 2), "no such CPU")
    XCTAssertNil(machine.allocateMessageVectors(slot: 7, count: 0, target: 0))
    let first = try XCTUnwrap(machine.allocateMessageVectors(slot: 7, count: 4, target: 1))
    XCTAssertEqual(Set(first).count, 4)
    for line in first {
      XCTAssertTrue(machine.isMessageVector(line))
      XCTAssertEqual(machine.messageVectorOwner(line), 7)
      XCTAssertEqual(machine.messageVectorTarget(line), 1)
    }
    XCTAssertNil(
      machine.allocateMessageVectors(slot: 8, count: free - 3, target: 0), "more than the pool holds")
    XCTAssertEqual(machine.freeMessageVectorCount, free - 4, "a refused allocation takes nothing")
    let second = try XCTUnwrap(machine.allocateMessageVectors(slot: 8, count: free - 4, target: 0))
    XCTAssertTrue(Set(first).isDisjoint(with: second))
    XCTAssertEqual(machine.freeMessageVectorCount, 0)

    XCTAssertFalse(machine.releaseMessageVectors(slot: 8, [second[0], first[0]]), "one is another slot's")
    XCTAssertEqual(machine.messageVectorOwner(second[0]), 8, "a refused release releases nothing")
    XCTAssertFalse(machine.releaseMessageVectors(slot: 7, [0]), "a wired line is not a message vector")
    XCTAssertTrue(machine.releaseMessageVectors(slot: 7, [first[0], first[0], first[1]]))
    XCTAssertEqual(machine.freeMessageVectorCount, 2, "a vector named twice is released once")
    XCTAssertNil(machine.messageVectorOwner(first[0]))
    XCTAssertNil(machine.messageVectorTarget(first[0]))
    XCTAssertFalse(machine.releaseMessageVectors(slot: 7, [first[0]]), "released once")
    let third = try XCTUnwrap(machine.allocateMessageVectors(slot: 9, count: 2, target: 0))
    XCTAssertEqual(Set(third), [first[0], first[1]], "released vectors are allocated again")
  }

  func testWiredLineOperationsDoNotReachMessageVectors() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 2, messageVectorCount: 2))
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 1, count: 1, target: 0))[0]
    XCTAssertFalse(machine.raiseLine(vector))
    XCTAssertFalse(machine.setLineLevel(vector, asserted: true))
    XCTAssertFalse(machine.enableLine(vector, target: 0))
    XCTAssertFalse(machine.disableLine(vector))
    XCTAssertFalse(machine.signalMessage(from: 1, vector: 0), "a wired line takes no message")
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.count, 0)
  }

  func testAMessageIsDeliveredOnlyFromTheSlotThatHoldsTheVector() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, messageVectorCount: 4))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let mine = try XCTUnwrap(machine.allocateMessageVectors(slot: 11, count: 2, target: 0))
    let theirs = try XCTUnwrap(machine.allocateMessageVectors(slot: 12, count: 1, target: 0))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let blocked = machine.blockedMessageCount
      XCTAssertFalse(machine.signalMessage(from: 12, vector: mine[0]), "another device's vector")
      XCTAssertFalse(machine.signalMessage(from: 11, vector: theirs[0]))
      XCTAssertFalse(machine.signalMessage(from: 0, vector: mine[0]))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      XCTAssertEqual(machine.blockedMessageCount, blocked + 3)

      XCTAssertTrue(machine.signalMessage(from: 11, vector: mine[1]))
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.source), [.line(mine[1])])
      XCTAssertEqual(machine.blockedMessageCount, blocked + 3)

      // Section 18.2 item 1 holds for a message vector as for a wired line.
      XCTAssertTrue(machine.lineInService(mine[1]))
      machine.signalMessage(from: 11, vector: mine[1])
      machine.signalMessage(from: 11, vector: mine[1])
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1, "masked until completed")
      XCTAssertTrue(machine.completeLine(mine[1], sequence: seen.values[0].sequence))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2, "messages while masked collapse into one")
      XCTAssertTrue(machine.completeLine(mine[1], sequence: seen.values[1].sequence))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2)
    }
  }

  func testAMaskedVectorLatchesUntilUnmasked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, messageVectorCount: 1))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 3, count: 1, target: 0))[0]
    XCTAssertFalse(machine.setMessageVectorMasked(slot: 4, vector, masked: true), "not the holder")
    XCTAssertTrue(machine.setMessageVectorMasked(slot: 3, vector, masked: true))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.signalMessage(from: 3, vector: vector))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0)
      XCTAssertTrue(machine.setMessageVectorMasked(slot: 3, vector, masked: false))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1)
    }
  }

  func testAVectorFollowsItsRouteEvenWhilePending() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, messageVectorCount: 2))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { interrupt in
      seen.append(interrupt)
      if case .line(let line) = interrupt.source {
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
    }
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 5, count: 1, target: 0))[0]
    XCTAssertFalse(machine.routeMessageVector(slot: 6, vector, to: 1), "not the holder")
    XCTAssertFalse(machine.routeMessageVector(slot: 5, vector, to: 2), "no such CPU")
    let done = Flag()
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      while !done.isSet { machine.waitForInterrupt() }
    })
    machine.run(cpu: 0) {
      // Pending on CPU 0, which keeps interrupts masked, when the route moves.
      XCTAssertTrue(machine.signalMessage(from: 5, vector: vector))
      XCTAssertTrue(machine.routeMessageVector(slot: 5, vector, to: 1))
      XCTAssertEqual(machine.messageVectorTarget(vector), 1)
      while seen.count == 0 { hostedSpinPause() }
      XCTAssertEqual(seen.values.map(\.cpu), [1], "delivered where the vector is routed now")
      let spurious = machine.spuriousInterruptCount
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1, "one message is one delivery")
      XCTAssertEqual(machine.spuriousInterruptCount, spurious + 1, "what CPU 0 still held is dropped")

      XCTAssertTrue(machine.signalMessage(from: 5, vector: vector))
      while seen.count == 1 { hostedSpinPause() }
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.cpu), [1, 1])
    }
    done.set()
    machine.sendReschedule(to: 1)
    other.join()
  }

  func testAReleasedVectorDeliversNothingToItsNextHolder() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, messageVectorCount: 1))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 21, count: 1, target: 0))[0]
    machine.run(cpu: 0) {
      // Pending, undelivered, when its holder goes away.
      XCTAssertTrue(machine.signalMessage(from: 21, vector: vector))
      XCTAssertTrue(machine.releaseMessageVectors(slot: 21, [vector]))
      XCTAssertEqual(try? XCTUnwrap(machine.allocateMessageVectors(slot: 22, count: 1, target: 0)), [vector])
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0, "the earlier holder's message is not the next holder's interrupt")
      XCTAssertFalse(machine.signalMessage(from: 21, vector: vector), "the earlier holder lost the vector")

      // In service when its holder goes away: the completion is refused
      // and the next holder starts unmasked.
      XCTAssertTrue(machine.signalMessage(from: 22, vector: vector))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1)
      XCTAssertTrue(machine.releaseMessageVectors(slot: 22, [vector]))
      XCTAssertFalse(machine.completeLine(vector, sequence: seen.values[0].sequence))
      XCTAssertEqual(try? XCTUnwrap(machine.allocateMessageVectors(slot: 23, count: 1, target: 0)), [vector])
      XCTAssertFalse(machine.completeLine(vector, sequence: seen.values[0].sequence))
      XCTAssertTrue(machine.signalMessage(from: 23, vector: vector))
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 2)
      XCTAssertNotEqual(seen.values[0].sequence, seen.values[1].sequence)
    }
  }

  func testAWiredLineReroutedWhilePendingIsDeliveredOnItsNewCPU() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 1))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.enableLine(0, target: 0)
    machine.run(cpu: 0) {
      machine.raiseLine(0)
      machine.enableLine(0, target: 1)
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0, "no longer this CPU's line")
    }
    machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.values.map(\.cpu), [1], "the raise is not lost with the route")
  }
}

final class MessageVectorBenchmarks: XCTestCase {
  private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = hostMonotonicNanos()
      for _ in 0..<iterations { body() }
      best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  private func assertFlat(_ name: String, small: Double, large: Double) {
    print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with size")
  }

  func testSignalAndDeliveryDoNotGrowWithAllocatedVectors() throws {
    func measure(vectors: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, messageVectorCount: vectors))
      let held = try XCTUnwrap(machine.allocateMessageVectors(slot: 1, count: vectors, target: 0))
      let last = held[vectors - 1]
      machine.setInterruptHandler { interrupt in
        _ = machine.completeLine(last, sequence: interrupt.sequence)
      }
      return machine.run(cpu: 0) {
        machine.restoreInterrupts(0)
        return nanosPerOperation(20_000) {
          machine.signalMessage(from: 1, vector: last)
          machine.pollInterrupts()
        }
      }!
    }
    assertFlat(
      "signal+deliver+complete", small: try measure(vectors: 8),
      large: try measure(vectors: HostedMachine.maximumLineCount))
  }

  func testAllocationAndRoutingDoNotGrowWithAllocatedVectors() throws {
    func measure(held: Int) throws -> (Double, Double) {
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: 2, messageVectorCount: HostedMachine.maximumLineCount))
      if held > 0 {
        _ = try XCTUnwrap(machine.allocateMessageVectors(slot: 1, count: held, target: 0))
      }
      let cycle = nanosPerOperation(20_000) {
        if let vectors = machine.allocateMessageVectors(slot: 2, count: 4, target: 0) {
          machine.releaseMessageVectors(slot: 2, vectors)
        }
      }
      let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 3, count: 1, target: 0))[0]
      var cpu = 0
      let route = nanosPerOperation(50_000) {
        cpu ^= 1
        machine.routeMessageVector(slot: 3, vector, to: cpu)
      }
      return (cycle, route)
    }
    let small = try measure(held: 0)
    let large = try measure(held: HostedMachine.maximumLineCount - 8)
    assertFlat("allocate+release 4 vectors", small: small.0, large: large.0)
    assertFlat("route a vector", small: small.1, large: large.1)
  }
}
