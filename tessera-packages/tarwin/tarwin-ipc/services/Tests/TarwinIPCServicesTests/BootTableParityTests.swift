import TarwinIPCServices
import XCTest

/// Parity of the hash-chained registry against a trivial model: random
/// sequences of register, withdraw, consume and lookup must agree with a
/// plain dictionary in every observable answer — what is found, what is
/// refused, and what generation-checked tokens still name. The model scans;
/// the table chains; only the answers may be compared, never the shape.
final class BootTableParityTests: XCTestCase {

  private struct Model {
    var byName: [String: (token: UInt64, process: UInt64, endpoint: UInt64)] = [:]
  }

  /// A small deterministic generator; the test's randomness must be
  /// reproducible when it fails.
  private struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
  }

  func testRandomOperationSequencesAgreeWithTheModel() {
    var random = Random(state: 0x243F_6A88_85A3_08D3)
    for generation in 0..<40 {
      let capacity = 4 + Int(random.next() % 60)
      let storage = TableStorage(count: capacity)
      var table = storage.makeTable()
      var model = Model()
      var tokens: [String: UInt64] = [:]
      var heldEndpoints: [String: UInt64] = [:]
      let pool = (0..<12).map { "parity.svc.\(generation).\($0)" }
      var steps = 0

      for _ in 0..<400 {
        steps += 1
        let pick = pool[Int(random.next() % UInt64(pool.count))]
        let name = nameBytes(pick)
        switch random.next() % 5 {
        case 0, 1:
          // Register: agree on duplicate, invalid and success.
          let process = random.next() | 1
          let endpoint = random.next() | 1
          let outcome = table.register(name: name, process: process, endpoint: endpoint)
          switch outcome {
          case .registered(let registration):
            // Duplicate refusal applies to live registrations; a withdrawn
            // name registers again under a fresh generation (IP-098).
            XCTAssertNil(model.byName[pick], "\(pick) registered twice at step \(steps)")
            model.byName[pick] = (registration.token, process, endpoint)
            tokens[pick] = registration.token
            heldEndpoints[pick] = endpoint
          case .duplicate:
            XCTAssertNotNil(
              model.byName[pick],
              "duplicate of a non-live name at step \(steps)")
          case .invalidName:
            XCTFail("generated names are always valid")
          case .conflictingObject:
            XCTAssertTrue(
              model.byName.values.contains { $0.process == process }
                || heldEndpoints.values.contains(endpoint),
              "object conflict without a live holder at step \(steps)")
          case .noSpace:
            XCTAssertEqual(table.count, capacity)
            // The model must agree the table is full.
            XCTAssertEqual(model.byName.count, capacity)
          case .bootWindowClosed:
            XCTFail("the parity sequence never performs the supervision handoff")
          }
        case 2:
          // Withdraw a live token when one exists.
          guard model.byName[pick] != nil, let token = tokens[pick] else { continue }
          XCTAssertTrue(table.withdraw(token: token))
          model.byName.removeValue(forKey: pick)
          heldEndpoints.removeValue(forKey: pick)
          // Withdrawn once: a second withdrawal of the same token fails.
          XCTAssertFalse(table.withdraw(token: token))
        case 3:
          // Discovery by name agrees exactly.
          let found = table.lookup(name: name)
          switch (found, model.byName[pick]) {
          case (.some(let registration), .some(let entry)):
            XCTAssertEqual(registration.process, entry.process)
            XCTAssertEqual(registration.endpoint, entry.endpoint)
          case (.none, .none):
            break
          default:
            XCTFail("lookup of \(pick) disagrees with the model at step \(steps)")
          }
        default:
          // Consume the endpoint: exactly once, then the endpoint reverse
          // lookup is retired while the process registration stays live.
          guard let live = model.byName[pick], let token = tokens[pick], live.endpoint != 0
          else { continue }
          XCTAssertTrue(table.consumeEndpoint(token: token))
          XCTAssertFalse(table.consumeEndpoint(token: token))
          XCTAssertNil(table.lookupEndpoint(live.endpoint))
          XCTAssertNotNil(table.lookupProcess(live.process))
          model.byName[pick] = (live.token, live.process, 0)
        }
      }
      // Final agreement: every live registration of the model is found by
      // name, by process and — while unconsumed — by endpoint.
      for (name, entry) in model.byName {
        let bytes = nameBytes(name)
        guard let registration = table.lookup(name: bytes) else {
          XCTFail("live model registration \(name) not found")
          continue
        }
        XCTAssertEqual(registration.process, entry.process)
        if entry.endpoint != 0 {
          XCTAssertEqual(table.lookupEndpoint(entry.endpoint)?.process, entry.process)
        }
        XCTAssertEqual(table.lookupProcess(entry.process)?.token, registration.token)
      }
      XCTAssertEqual(table.count, model.byName.count)

      // The handoff census is exactly the model population and consumed-end
      // count, after which every shape of discovery is inert even though the
      // census remains frozen rather than scanned or withdrawn away.
      let handoff = table.endBootWindow()
      XCTAssertEqual(handoff.registrations, model.byName.count)
      XCTAssertEqual(handoff.consumedEndpoints, model.byName.values.filter { $0.endpoint == 0 }.count)
      XCTAssertTrue(handoff.newlyEnded)
      for (name, entry) in model.byName {
        XCTAssertNil(table.lookup(name: nameBytes(name)))
        XCTAssertNil(table.lookupProcess(entry.process))
      }
      XCTAssertEqual(table.count, model.byName.count)
      XCTAssertEqual(table.endBootWindow().newlyEnded, false)
      storage.destroy()
    }
  }
}
