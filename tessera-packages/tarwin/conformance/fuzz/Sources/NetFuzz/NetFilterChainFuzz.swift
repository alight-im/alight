import FuzzCore
import TarwinNet

/// Malformed-input harness for packet-filter attachment identity and lifetime
/// (Tarwin sections 21.3, 27.3 and 34.1). The probe machinery owns authority;
/// once it asks the network worker to attach or detach a hook, however, the
/// token lattice itself is a hostile-input boundary: zero, duplicate and
/// cross-direction tokens, missing detachments and the fixed chain bound must
/// each be refused without disturbing live filters.
///
/// Input layout: a sequence of nine-byte operations. Byte 0 selects attach or
/// detach, ingress or egress, and the token-shaping mode; the following eight
/// bytes are the raw little-endian token word. Shaped modes keep mutations on
/// the interesting small-token lattice, while raw mode preserves full 64-bit
/// hostile tokens.
public enum NetFilterChainFuzz: FuzzTarget {
  public static let name = "net-filter-chain"
  public static let surface = "network-filter-attachment-lattice"
  static let scriptOperationLimit = 2 * NetWorker.packetFilterLimit + 2
  public static let maximumInputBytes = scriptOperationLimit * 9
  public static let failureVocabulary = [
    "attach-zero-accepted", "duplicate-token-accepted", "over-limit-accepted",
    "valid-attach-refused", "detach-missing-accepted", "live-detach-refused",
    "direction-count-differs", "final-chain-not-empty",
  ]

  struct Model {
    var directionByToken: [UInt64: PacketFilterDirection] = [:]
    var order: [UInt64] = []
    var ingress = 0
    var egress = 0

    mutating func attach(_ token: UInt64, _ direction: PacketFilterDirection) -> Bool {
      guard token != 0, directionByToken[token] == nil,
        order.count < NetWorker.packetFilterLimit
      else { return false }
      directionByToken[token] = direction
      order.append(token)
      switch direction {
      case .ingress: ingress += 1
      case .egress: egress += 1
      }
      return true
    }

    mutating func detach(_ token: UInt64) -> Bool {
      guard let direction = directionByToken.removeValue(forKey: token),
        let position = order.firstIndex(of: token)
      else { return false }
      order.remove(at: position)
      switch direction {
      case .ingress: ingress -= 1
      case .egress: egress -= 1
      }
      return true
    }
  }

  static func input(_ operations: [(UInt8, UInt64)]) -> [UInt8] {
    var writer = FuzzWriter()
    for (op, token) in operations {
      writer.u8(op)
      writer.u64(token)
    }
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Attach one hook in each direction, detach both, and try to detach the
    // first a second time.
    out.append(input([
      (0, 1), (2, 2), (1, 1), (3, 2), (1, 1),
    ]))
    // Zero is never an attachment identity, in either direction.
    out.append(input([(0, 0), (2, 0)]))
    // The same token is one identity across both directions: raw mode makes
    // the egress attach a duplicate of the ingress attachment.
    out.append(input([(0, 7), (2, 7), (1, 7)]))
    // Dense-token mode reaches duplicates, live detaches and missing detaches
    // under ordinary small mutations.
    out.append(input([
      (0 | 4, 1), (2 | 4, 2), (1 | 4, 3), (1 | 4, 9), (0 | 4, 1),
    ]))
    // Live-token mode reuses an attachment for both duplicate refusal and
    // exact detach; the trailing byte is a partial operation that the script
    // must ignore without disturbing prior state.
    out.append(input([
      (0 | 12, 2), (0 | 12, 2), (1 | 12, 2),
    ]) + [0xaa])
    // Fill the owner-fixed lattice, then prove one further nonzero unique
    // token is refused and every live hook still detaches exactly once.
    var fill: [(UInt8, UInt64)] = []
    for token in 1...UInt64(NetWorker.packetFilterLimit) {
      fill.append((token & 1 == 0 ? 2 : 0, token))
    }
    fill.append((0, UInt64(NetWorker.packetFilterLimit) + 1))
    for token in 1...UInt64(NetWorker.packetFilterLimit) { fill.append((1, token)) }
    fill.append((1, 1))
    out.append(input(fill))
    return out
  }

  static func shapedToken(raw: UInt64, mode: UInt8, model: Model) -> UInt64 {
    switch mode & 3 {
    case 1:
      // Dense nonzero identities make duplicate and live-detach cases cheap.
      return raw % 8 + 1
    case 2:
      // Dense identities including zero.
      return raw % 8
    case 3:
      // Half of these operations reuse a live identity when one exists;
      // attach then tests duplicate refusal and detach tests exact lifetime.
      if !model.order.isEmpty, raw & 1 == 0 {
        return model.order[Int(raw % UInt64(model.order.count))]
      }
      return raw % 8 + 1
    default:
      return raw
    }
  }

  static func checkCounts(
    _ result: inout FuzzEvaluation, worker: NetWorker, model: Model
  ) {
    result.require(
      worker.packetFilterCount(.ingress) == model.ingress
        && worker.packetFilterCount(.egress) == model.egress,
      "direction-count-differs")
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let worker = NetWorker(capacity: 4, interface: 9, epoch: 0x6675) { (0x5eed_0001, nil) }
    var model = Model()
    var result = FuzzEvaluation(outcome: "filter-chain")
    result.edge("operations:\(min(input.count / 9 / 16, 4)):partial:\(input.count % 9 != 0)")

    var operations = 0
    while reader.remaining >= 9, operations < Self.scriptOperationLimit {
      let op = reader.u8()
      let rawToken = reader.u64()
      let attach = op & 1 == 0
      let direction: PacketFilterDirection = op & 2 == 0 ? .ingress : .egress
      let mode = op >> 2 & 3
      let token = shapedToken(raw: rawToken, mode: mode, model: model)
      operations += 1

      if attach {
        let duplicate = model.directionByToken[token] != nil
        let full = model.order.count >= NetWorker.packetFilterLimit
        let expected = token != 0 && !duplicate && !full
        result.edge(
          "attach:direction:\(direction == .ingress ? "ingress" : "egress"):mode:\(mode):zero:\(token == 0):duplicate:\(duplicate):full:\(full):expect:\(expected)"
        )
        let got = worker.attachPacketFilter(
          hookToken: token, direction: direction) { _ in .pass }
        if got != expected {
          if expected {
            result.fail("valid-attach-refused")
          } else if token == 0 {
            result.fail("attach-zero-accepted")
          } else if duplicate {
            result.fail("duplicate-token-accepted")
          } else {
            result.fail("over-limit-accepted")
          }
        }
        if expected, got {
          _ = model.attach(token, direction)
        } else if !expected, got {
          // The lattice is already wrong. Keep the oracle aligned enough to
          // report following independent corruption rather than trapping.
          _ = model.attach(token, direction)
        }
      } else {
        let live = model.directionByToken[token] != nil
        result.edge("detach:mode:\(mode):zero:\(token == 0):live:\(live)")
        let got = worker.detachPacketFilter(hookToken: token)
        if got != live {
          result.fail(live ? "live-detach-refused" : "detach-missing-accepted")
        }
        if live, got { _ = model.detach(token) }
      }
      checkCounts(&result, worker: worker, model: model)
    }

    // A generation ends with no hidden filter state: every token the oracle
    // still holds detaches once, in attachment order, and both directional
    // counts return to zero.
    for token in model.order {
      result.require(worker.detachPacketFilter(hookToken: token), "live-detach-refused")
    }
    result.require(
      worker.packetFilterCount(.ingress) == 0 && worker.packetFilterCount(.egress) == 0,
      "final-chain-not-empty")
    return result
  }
}
