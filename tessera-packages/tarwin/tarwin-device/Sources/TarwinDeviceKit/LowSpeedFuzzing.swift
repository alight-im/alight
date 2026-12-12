// GPIO family-protocol fuzz adapter (DeviceKit.md section 20.4). The
// deterministic campaign engine in Fuzzing.swift owns mutation and corpus
// evidence; this target owns the GPIO meaning of those bytes. Inputs are
// scripts of four-byte operations. Operation zero acquires, one configures,
// two arms or disarms an interrupt, three releases and four revokes a
// consumer. The second byte selects one of three consumer identities, the
// third selects a line and the fourth is the operation parameter. A short
// final record is zero padded, so every byte of an input participates in
// exactly one operation.
//
// The hardware fixture is eight lines whose capabilities alternate through
// four shapes: fully capable, output without open-drain or level interrupts,
// input only, and output only without interrupts. The consumers are two live
// bindings plus a replacement epoch of the first node. None of this is a
// wire format or a device specification: it is a deterministic hostile
// client oracle for the family's admission and ownership state machine.

/// One execution of the GPIO fuzz oracle. A fresh target is used for every
/// input so state never leaks between campaign iterations. The broker under
/// test is compared after every operation with an independent model written
/// only in terms of the family's ownership contract; acceptance, refusal
/// ordering, exact grant state and replacement-epoch separation all have to
/// agree.
public struct DeviceKitGpioFuzzTarget: Sendable {
  private typealias Consumer = GpioLineBroker.Consumer

  private struct OracleLine {
    var owner: Consumer? = nil
    var direction: GpioDirection? = nil
    var trigger: GpioInterruptTrigger? = nil
  }

  private struct Oracle {
    var lines: [OracleLine]

    init(count: Int) {
      lines = [OracleLine](repeating: OracleLine(), count: count)
    }

    mutating func acquire(line: Int, consumer: Consumer) -> Result<Void, GpioRefusal> {
      guard line < lines.count else { return .failure(.outOfRange) }
      guard lines[line].owner == nil else { return .failure(.alreadyOwned) }
      lines[line].owner = consumer
      lines[line].direction = nil
      lines[line].trigger = nil
      return .success(())
    }

    mutating func configure(
      line: Int, consumer: Consumer, direction: GpioDirection,
      capabilities: GpioLineCapabilities
    ) -> Result<Void, GpioRefusal> {
      guard line < lines.count else { return .failure(.outOfRange) }
      guard lines[line].owner == consumer else { return .failure(.notOwner) }
      let supported = switch direction {
      case .input: capabilities.input
      case .outputPushPull: capabilities.output
      case .outputOpenDrain: capabilities.output && capabilities.openDrain
      }
      guard supported else { return .failure(.directionUnsupported) }
      lines[line].direction = direction
      lines[line].trigger = nil
      return .success(())
    }

    mutating func arm(
      line: Int, consumer: Consumer, trigger: GpioInterruptTrigger?,
      capabilities: GpioLineCapabilities
    ) -> Result<Void, GpioRefusal> {
      guard line < lines.count else { return .failure(.outOfRange) }
      guard lines[line].owner == consumer else { return .failure(.notOwner) }
      guard let trigger else {
        lines[line].trigger = nil
        return .success(())
      }
      guard lines[line].direction == .input else { return .failure(.interruptOnOutput) }
      guard capabilities.interrupts.contains(trigger)
      else { return .failure(.interruptUnsupported) }
      lines[line].trigger = trigger
      return .success(())
    }

    mutating func release(line: Int, consumer: Consumer) -> Result<Void, GpioRefusal> {
      guard line < lines.count else { return .failure(.outOfRange) }
      guard lines[line].owner == consumer else { return .failure(.notOwner) }
      lines[line].owner = nil
      lines[line].direction = nil
      lines[line].trigger = nil
      return .success(())
    }

    mutating func revoke(consumer: Consumer) -> [UInt32] {
      var revoked: [UInt32] = []
      for index in lines.indices where lines[index].owner == consumer {
        revoked.append(UInt32(index))
        lines[index].owner = nil
        lines[index].direction = nil
        lines[index].trigger = nil
      }
      return revoked
    }
  }

  private enum Operation: UInt8 {
    case acquire = 0
    case configure = 1
    case arm = 2
    case release = 3
    case revoke = 4
  }

  /// Invariant numbers carried in `DeviceKitFuzzViolation.invariant`. They
  /// identify which comparison broke, while the input itself remains the
  /// exact reproduction artifact. They are not a client-facing diagnostic.
  private enum Invariant: UInt64 {
    case outcomeMismatch = 1
    case grantShapeMismatch = 2
    case ownershipVisibilityMismatch = 3
  }

  public static var lineCount: Int { 8 }

  /// The deterministic hardware fixture's per-line capabilities.
  private static func capabilities(line: Int) -> GpioLineCapabilities {
    switch line & 3 {
    case 0:
      return GpioLineCapabilities(
        input: true, output: true, openDrain: true,
        interrupts: Set(GpioInterruptTrigger.allCases))
    case 1:
      return GpioLineCapabilities(
        input: true, output: true, openDrain: false,
        interrupts: [.risingEdge, .fallingEdge, .bothEdges])
    case 2:
      return GpioLineCapabilities(
        input: true, output: false, openDrain: false,
        interrupts: Set(GpioInterruptTrigger.allCases))
    default:
      return GpioLineCapabilities(
        input: false, output: true, openDrain: false, interrupts: [])
    }
  }

  /// The three exact consumer identities the script may name. Consumer two
  /// is a newer epoch of consumer zero's node, so fuzzing covers the
  /// replacement rule rather than only unrelated nodes.
  private static func consumer(selector: Int) -> Consumer {
    return switch selector % 3 {
    case 0: Consumer(node: 0x1001, epoch: 1)
    case 1: Consumer(node: 0x1002, epoch: 1)
    default: Consumer(node: 0x1001, epoch: 2)
    }
  }

  public init() {}

  private static func direction(_ parameter: UInt8) -> GpioDirection {
    return switch parameter % 3 {
    case 0: .input
    case 1: .outputPushPull
    default: .outputOpenDrain
    }
  }

  private static func trigger(_ parameter: UInt8) -> GpioInterruptTrigger? {
    return switch parameter % 6 {
    case 1: .risingEdge
    case 2: .fallingEdge
    case 3: .bothEdges
    case 4: .levelHigh
    case 5: .levelLow
    default: nil
    }
  }

  private static func sameOutcome(
    _ left: Result<Void, GpioRefusal>, _ right: Result<Void, GpioRefusal>
  ) -> Bool {
    return switch (left, right) {
    case (.success(_), .success(_)): true
    case (.failure(let leftRefusal), .failure(let rightRefusal)): leftRefusal == rightRefusal
    default: false
    }
  }

  private static func refusalEdge(_ refusal: GpioRefusal) -> UInt64 {
    return switch refusal {
    case .outOfRange: 1
    case .alreadyOwned: 2
    case .notOwner: 3
    case .directionUnsupported: 4
    case .interruptUnsupported: 5
    case .interruptOnOutput: 6
    }
  }

  /// Line bytes zero through fifteen are used directly, exercising the
  /// eight-line boundary exactly; larger bytes wrap into the real line
  /// population so long scripts keep mutating owned state.
  private static func line(_ byte: UInt8) -> Int {
    byte < 16 ? Int(byte) : Int(byte) % lineCount
  }

  private static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  /// Execute one input. Every decoded operation consumes one unit of the
  /// cooperative budget, so a long script is a hang when the campaign budget
  /// cannot finish it. Coverage edges name the operation/result shapes and
  /// final ownership configurations; their numeric values are local to this
  /// target build, as section 20.4 requires.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    let capabilities = (0..<Self.lineCount).map { Self.capabilities(line: $0) }
    guard var broker = GpioLineBroker(capabilities: capabilities) else {
      return .violation(.invariant(0))
    }
    var oracle = Oracle(count: Self.lineCount)
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + 3) / 4)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * 4
      guard let operation = Operation(rawValue: Self.byte(input, at: base) % 5) else {
        return .violation(.invariant(0))
      }
      let consumer = Self.consumer(selector: Int(Self.byte(input, at: base + 1)))
      let line = Self.line(Self.byte(input, at: base + 2))
      let parameter = Self.byte(input, at: base + 3)
      let expected: Result<Void, GpioRefusal>
      let actual: Result<Void, GpioRefusal>
      switch operation {
      case .acquire:
        expected = oracle.acquire(line: line, consumer: consumer)
        actual = broker.acquire(line: UInt32(line), consumer: consumer)
      case .configure:
        let direction = Self.direction(parameter)
        if line < Self.lineCount {
          expected = oracle.configure(
            line: line, consumer: consumer, direction: direction,
            capabilities: capabilities[line])
        } else {
          expected = .failure(.outOfRange)
        }
        actual = broker.configure(
          line: UInt32(line), consumer: consumer, direction: direction)
      case .arm:
        let trigger = Self.trigger(parameter)
        if line < Self.lineCount {
          expected = oracle.arm(
            line: line, consumer: consumer, trigger: trigger,
            capabilities: capabilities[line])
        } else {
          expected = .failure(.outOfRange)
        }
        actual = broker.armInterrupt(
          line: UInt32(line), consumer: consumer, trigger: trigger)
      case .release:
        expected = oracle.release(line: line, consumer: consumer)
        actual = broker.release(line: UInt32(line), consumer: consumer)
      case .revoke:
        let expectedRevocation = oracle.revoke(consumer: consumer)
        let actualRevocation = broker.revoke(consumer: consumer)
        guard actualRevocation == expectedRevocation else {
          return .violation(.invariant(Invariant.outcomeMismatch.rawValue))
        }
        expected = .success(())
        actual = .success(())
      }
      guard Self.sameOutcome(actual, expected) else {
        return .violation(.invariant(Invariant.outcomeMismatch.rawValue))
      }

      // Coverage separates successful operations and each exact refusal
      // class without making those numbers a persistent contract.
      let operationEdge = UInt64(operation.rawValue) << 8
      switch actual {
      case .success(_):
        coverage.insert(operationEdge | 1)
      case .failure(let refusal):
        coverage.insert(operationEdge | 2)
        coverage.insert(operationEdge | 0x80 | Self.refusalEdge(refusal))
      }

      for line in 0..<Self.lineCount {
        let model = oracle.lines[line]
        for selector in 0..<3 {
          let identity = Self.consumer(selector: selector)
          let visible = broker.grant(line: UInt32(line), consumer: identity)
          if model.owner == identity {
            guard case .success(let grant) = visible,
              grant.line == UInt32(line),
              grant.direction == model.direction,
              grant.trigger == model.trigger
            else {
              return .violation(.invariant(Invariant.grantShapeMismatch.rawValue))
            }
          } else {
            guard case .failure(let refusal) = visible, refusal == .notOwner else {
              return .violation(.invariant(Invariant.ownershipVisibilityMismatch.rawValue))
            }
          }
        }
        if model.owner != nil {
          coverage.insert(0x1_0000 | UInt64(line))
          if model.direction != nil { coverage.insert(0x2_0000 | UInt64(line)) }
          if model.trigger != nil { coverage.insert(0x3_0000 | UInt64(line)) }
        }
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for a campaign closure. State is intentionally
/// constructed inside the call: reproduction of one input never depends on
/// campaign iteration history.
public func executeDeviceKitGpioFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitGpioFuzzTarget().execute(input: input, budget: &budget)
}
