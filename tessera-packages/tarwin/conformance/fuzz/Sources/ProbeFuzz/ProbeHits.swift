import FuzzCore
import TarwinProbe

extension ProbeFuzz {
  // MARK: Hook hits

  /// A context of `hook` built from arbitrary words the way its hook site
  /// builds one.
  static func context(_ hook: ProbeHook, _ words: [UInt64]) -> ProbeContext? {
    func at(_ index: UInt64) -> UInt64 { words[Int(index % UInt64(words.count))] }
    switch hook {
    case .tracepoint: return ProbeContext.tracepoint(wordCount: at(0) % 5, word: at)
    case .entry: return ProbeContext.functionEntry(argumentCount: at(0) % 7, argument: at)
    case .exit:
      return ProbeContext.functionExit(argumentCount: at(0) % 7, argument: at, result: at(1))
    case .scheduler:
      return ProbeContext.scheduler(.wakeUp, thread: at(0), cpu: at(1), sourceCPU: at(2), targetCPU: at(3))
    case .sysEnter: return ProbeContext.systemCallEntry(number: at(0), argument: at)
    case .sysExit:
      return ProbeContext.systemCallExit(
        number: at(0), argument: at, status: at(1), detail: at(2), first: at(3), second: at(4))
    case .block:
      return ProbeContext.block(
        .request, device: at(0), request: at(1), firstBlock: at(2), blockCount: at(3),
        quality: at(4), status: at(5))
    case .fileEvent:
      return ProbeContext.file(
        .completion, volume: at(0), node: at(1), request: at(2), operation: at(3), status: at(4))
    case .packet:
      return ProbeContext.packet(
        interface: at(0), direction: .ingress, byteCount: at(1), transportProtocol: at(2),
        flow: at(3))
    case .endpoint:
      return ProbeContext.endpoint(
        endpoint: at(0), byteCount: at(1), transportProtocol: at(2), flow: at(3))
    case .audit:
      return ProbeContext.audit(
        .entitlementCheck, process: at(0), object: at(1), right: at(2), result: at(3))
    }
  }

  private static func name(_ verdict: ProbeVerdict) -> String {
    switch verdict {
    case .none: return "none"
    case .pass: return "pass"
    case .drop: return "drop"
    case .redirect(let endpoint): return "redirect:\(endpoint)"
    case .mark(let mark): return "mark:\(mark)"
    }
  }

  private static func name(_ result: ProbeHitResult) -> String {
    switch result {
    case .inactive: return "inactive"
    case .wrongHook: return "wrong-hook"
    case .invalidVerdict: return "invalid-verdict"
    case .budgetExceeded: return "budget"
    case .completed(let verdict): return "completed:\(name(verdict))"
    }
  }

  /// The verdict a native return word spells, by the harness's own reading:
  /// the kind in the low byte, the operand above it, and no operand on a
  /// verdict that takes none.
  private static func spelled(_ word: UInt64) -> ProbeVerdict? {
    switch (word & 0xff, word >> 8) {
    case (0, 0): return ProbeVerdict.none
    case (1, 0): return .pass
    case (2, 0): return .drop
    case (3, let endpoint): return .redirect(endpoint)
    case (4, let mark): return .mark(mark)
    default: return nil
    }
  }

  static func hits(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "hits")
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let identifier = word(&bytes)
    guard let point = ProbeHookPoint(identifier: identifier, hook: hook) else {
      evaluation.require(identifier == 0, "point-state-differs")
      evaluation.outcome = "hits:no-point"
      evaluation.edge("outcome:hits:no-point")
      return evaluation
    }
    evaluation.require(identifier != 0, "point-with-zero-identifier")
    var owner: UInt64 = 0
    var published: UInt64 = 0
    var bound: UInt64 = 0
    var failures: UInt64 = 0
    var steps = 0
    while !bytes.exhausted && steps < 48 && evaluation.failures.isEmpty {
      steps += 1
      let kind = bytes.u8()
      switch kind % 6 {
      case 0:
        let image = UInt64(bytes.u8() % 4)
        let claimed = point.claim(image: image)
        let expected = image != 0 && owner == 0
        if expected { owner = image }
        evaluation.require(claimed == expected, "point-state-differs")
        evaluation.edge("hits:claim:\(expected)")
      case 1:
        let image = UInt64(bytes.u8() % 4)
        let cost = word(&bytes)
        let armed = point.arm(image: image, worstCaseCost: cost)
        let expected =
          image != 0 && cost >= 1 && cost <= instructionLimit && owner == image && published == 0
        if expected {
          published = image
          bound = cost
        }
        evaluation.require(armed == expected, cost > instructionLimit && armed ? "attached-over-instruction-limit" : "point-state-differs")
        evaluation.edge("hits:arm:\(expected)")
      case 2:
        let image = UInt64(bytes.u8() % 4)
        let drained = point.unpublishAndDrain(image: image)
        let expected = image != 0 && owner == image
        if expected {
          owner = 0
          published = 0
        }
        evaluation.require(drained == expected, "point-state-differs")
        evaluation.edge("hits:drain:\(expected)")
      default:
        let flags = bytes.u8()
        let cpu = word(&bytes)
        let before = word(&bytes)
        let spent = word(&bytes)
        let native = flags & 0x40 == 0 ? UInt64(bytes.u8() % 6) | word(&bytes) << 8 : bytes.u64()
        let resolves = flags & 1 == 0
        let contextHook = flags & 6 == 6 ? hooks[(hooks.firstIndex(of: hook)! + 1 + Int(flags >> 4) % 10) % hooks.count] : hook
        let supplied = flags & 6 == 2 ? nil : context(contextHook, [before, spent, native, cpu, identifier])
        let detaches = flags & 8 != 0
        var built = 0
        var entered: [UInt64] = []
        var readings = 0
        var drainedInFlight: Bool?
        var resolved: [UInt64] = []
        let makeContext: () -> ProbeContext? = {
          built += 1
          return supplied
        }
        let meter: () -> UInt64 = {
          readings += 1
          return readings == 1 ? before : before &+ spent
        }
        let enter: (UInt64, borrowing ProbeContext) -> UInt64 = { image, _ in
          entered.append(image)
          // A detach racing this hit sees it in flight and releases nothing.
          if detaches { drainedInFlight = point.unpublishAndDrain(image: image) }
          return native
        }
        let resolver: (UInt64) -> Bool = {
          resolved.append($0)
          return resolves
        }

        let expected: String
        var completed: ProbeVerdict?
        let wasPublished = published
        if published == 0 {
          expected = "inactive"
        } else if supplied == nil || contextHook != hook {
          expected = "wrong-hook"
          failures += 1
        } else {
          if detaches { published = 0 }
          if before &+ spent < before || spent > bound || spent > instructionLimit {
            expected = "budget"
            failures += 1
          } else if let verdict = spelled(native), verdictInsideEffects(hook, verdict, resolves: resolves) {
            expected = "completed:\(name(verdict))"
            completed = verdict
          } else {
            expected = "invalid-verdict"
            failures += 1
          }
        }

        let observed: String
        let api = kind % 6
        if hook == .packet && api == 4 {
          let decision = point.filterPacket(
            cpu: cpu, context: makeContext, meter: meter, enter: enter,
            redirectEndpointValid: resolver)
          // Section 27.3: the packet filter's verdict decides the packet. No
          // probe passes it; a probe that failed never passes it.
          let wanted: ProbePacketDecision
          switch (expected, completed) {
          case ("inactive", _), (_, .some(.pass)): wanted = .pass
          case (_, .some(.redirect(let endpoint))): wanted = .redirect(endpoint)
          case (_, .some(.mark(let mark))): wanted = .mark(mark)
          default: wanted = .drop
          }
          evaluation.require(decision == wanted, "filter-decision-differs")
          evaluation.edge("hits:packet:\(wanted == .pass ? "pass" : wanted == .drop ? "drop" : "steer")")
          observed = expected
        } else if hook == .endpoint && api == 4 {
          let delivered = point.filterEndpoint(cpu: cpu, context: makeContext, meter: meter, enter: enter)
          var wanted = expected == "inactive"
          if case .some(.pass) = completed { wanted = true }
          evaluation.require(delivered == wanted, "filter-decision-differs")
          evaluation.edge("hits:endpoint:\(wanted)")
          observed = expected
        } else if writesMaps(hook) && api == 4 {
          point.observe(cpu: cpu, context: makeContext, meter: meter, enter: enter)
          observed = expected
        } else {
          observed = name(
            point.hit(
              cpu: cpu, context: makeContext, meter: meter, enter: enter,
              redirectEndpointValid: resolver))
        }
        evaluation.require(observed == expected, "hit-result-differs")
        if wasPublished == 0 {
          evaluation.require(built == 0 && entered.isEmpty && readings == 0, "hit-entered-unarmed")
        } else if expected == "wrong-hook" {
          evaluation.require(entered.isEmpty, "hit-entered-wrong-context")
        } else {
          evaluation.require(entered == [wasPublished] && readings == 2, "hit-result-differs")
          evaluation.require(drainedInFlight != true, "detach-released-undrained")
        }
        if case .some(let verdict) = completed {
          evaluation.require(verdictInsideEffects(hook, verdict, resolves: resolves), "verdict-outside-hook-effects")
        }
        evaluation.require(resolved.allSatisfy { $0 != 0 && $0 == native >> 8 }, "hit-result-differs")
        evaluation.edge("hits:\(expected.prefix(while: { $0 != ":" })):\(writesMaps(hook) ? "observer" : "\(hook)")")
        if let completed { evaluation.edge("hits:verdict:\(name(completed).prefix(while: { $0 != ":" }))") }
      }
      evaluation.require(
        point.armed == (published != 0) && point.owned == (owner != 0)
          && point.failureCount == failures, "point-state-differs")
    }

    // The context a probe may read is the hook's lanes and nothing past them.
    if let lanes = context(hook, [identifier, 3, 5, 7, 11]) {
      let count = lanes.laneCount
      var inside = lanes.hook == hook && count >= 1 && count <= 11 && lanes.lane(count) == nil
        && lanes.lane(UInt64.max) == nil && lanes.withLanes { UInt64($0.count) } == count
      for offset in 0..<(8 * 12) as Range<UInt64> {
        for width in [1, 2, 4, 8, 16] as [UInt64]
        where ProbeContextLayout.contains(hook, offset: offset, width: width) {
          inside = inside && offset + width <= 8 * count && lanes.lane(offset / 8) != nil
        }
      }
      evaluation.require(inside, "context-exposes-extra-lanes")
    }
    evaluation.outcome = "hits:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:hits")
    return evaluation
  }

  static func hitSeeds() -> [[UInt8]] {
    // hook, identifier, then operations: claim image, arm image cost, drain
    // image, or a hit: kind, flags, CPU, meter, spent, verdict kind, operand.
    var out: [[UInt8]] = [[6, 0, 0], [6, 0, 5, 3, 0, 0, 5, 9, 0, 0]]  // no identifier; unarmed
    let arm: [UInt8] = [0, 1, 1, 1, 0x9b]
    for hook in 0..<11 as Range<UInt8> {
      for verdict in 0..<6 as Range<UInt8> {
        for resolves in 0..<2 as Range<UInt8> where verdict == 3 || resolves == 0 {
          let operand: UInt8 = verdict < 3 ? 0 : 7
          out.append([6, hook, 5] + arm + [3, resolves, 0, 5, 9, verdict, operand] + [4, resolves, 1, 5, 9, verdict, operand])
        }
      }
      out.append([6, hook, 5] + arm + [3, 0, 0, 5, 9, 3, 0])  // redirect to no endpoint
      out.append([6, hook, 5] + arm + [3, 0, 0, 5, 9, 1, 1])  // pass with an operand
      out.append([6, hook, 5] + arm + [3, 0, 0, 5, 0x9c, 1, 0])  // over the bound
      out.append([6, hook, 5] + arm + [3, 0, 0, 0xa9, 9, 1, 0])  // meter wrapped
      out.append([6, hook, 5] + arm + [4, 2, 0, 5, 9, 1, 0])  // no context
      out.append([6, hook, 5] + arm + [4, 6, 0, 5, 9, 1, 0])  // another hook's context
      out.append([6, hook, 5] + arm + [3, 8, 0, 5, 9, 1, 0, 2, 1, 3, 0, 0, 5, 9, 1, 0])  // detach in flight
    }
    // The point: two claims, arming unclaimed, over the limit, re-arming.
    out.append([6, 0, 5, 0, 1, 0, 2, 1, 2, 9, 1, 1, 0x9c, 1, 1, 0, 1, 1, 9, 1, 1, 9, 2, 2, 2, 1, 0, 2, 1, 2, 9])
    return out
  }

  // MARK: Packet reads, text extents and the cost algebra

  static func bounds(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "bounds")
    switch bytes.u8() % 3 {
    case 0:
      let hook = hooks[Int(bytes.u8()) % hooks.count]
      let packet = bytes.take(Int(bytes.u8() % 33))
      let filter = !writesMaps(hook)
      let storage = GuardedStorage(count: packet.count)
      storage.region.copyBytes(from: packet)
      guard let harness = HelperHarness([]) else {
        evaluation.fail("faulted-hit-not-failed")
        return evaluation
      }
      var expectedFaults: UInt64 = 0
      let hit = harness.hit(hook: hook, cpu: 3, packet: UnsafeRawBufferPointer(storage.region), returning: 1) { frame in
        for _ in 0..<8 where !bytes.exhausted {
          let index = word(&bytes)
          let width = word(&bytes)
          let value = frame.pointee.packetRead(index, width)
          var wanted: UInt64 = 0
          let shaped = [1, 2, 4, 8].contains(width)
          let inside = shaped && index <= UInt64(packet.count) && width <= UInt64(packet.count) - index
          if !filter || !shaped { expectedFaults += 1 }
          if filter && inside {
            for byte in packet[Int(index)..<Int(index + width)] { wanted = wanted << 8 | UInt64(byte) }
          }
          if value != wanted {
            evaluation.fail(inside ? "packet-read-differs" : "packet-read-outside-packet")
          }
          evaluation.edge("bounds:packet:\(filter ? (shaped ? (inside ? "read:\(width)" : "short") : "width") : "observer")")
          // The same read through the accessor, which must never ask for a
          // byte the packet does not hold.
          var outside = false
          let direct = probePacketRead(
            at: index, width: width, packetBytes: UInt64(packet.count),
            read: { at in
              guard at < UInt64(packet.count) else {
                outside = true
                return 0xff
              }
              return packet[Int(at)]
            })
          evaluation.require(!outside && (direct != nil) == inside, "packet-read-outside-packet")
          if let direct, inside {
            var whole: UInt64 = 0
            for byte in packet[Int(index)..<Int(index + width)] { whole = whole << 8 | UInt64(byte) }
            evaluation.require(direct == whole, "packet-read-differs")
          }
        }
      }
      evaluation.require(
        hit.map { $0.faults == expectedFaults && $0.word == (expectedFaults == 0 ? 1 : failedWord) } ?? false,
        "faulted-hit-not-failed")
      evaluation.require(storage.snapshot() == storage.expected(packet), "packet-read-outside-packet")
    case 1:
      let capacity = 1 + Int(bytes.u8() % 4)
      guard let size = ProbeImageExtents.storageBytes(capacity: UInt64(capacity)) else {
        evaluation.fail("extent-differs")
        return evaluation
      }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(size), alignment: 16)
      defer { storage.deallocate() }
      guard var extents = ProbeImageExtents(storage: storage) else {
        evaluation.fail("extent-differs")
        return evaluation
      }
      var model: [(base: UInt64, bytes: UInt64, image: UInt64)] = []
      var steps = 0
      while !bytes.exhausted && steps < 40 {
        steps += 1
        let kind = bytes.u8()
        switch kind % 3 {
        case 0:
          let image = UInt64(bytes.u8() % 5)
          let base = word(&bytes)
          let count = word(&bytes)
          let wraps = count > UInt64.max - base
          let overlaps = !wraps && model.contains { $0.base < base + count && base < $0.base + $0.bytes }
          let expected = image != 0 && count != 0 && !wraps && !overlaps && model.count < capacity
          let inserted = extents.insert(image: image, base: base, bytes: count)
          if expected { model.append((base, count, image)) }
          evaluation.require(inserted == expected, "extent-differs")
          evaluation.edge("bounds:extent:insert:\(expected ? "kept" : image == 0 || count == 0 ? "empty" : wraps ? "wraps" : overlaps ? "overlaps" : "full")")
        case 1:
          let image = UInt64(bytes.u8() % 5)
          let base = kind & 0x80 == 0 && !model.isEmpty ? model[Int(kind >> 3) % model.count].base : word(&bytes)
          let index = model.firstIndex { $0.base == base && $0.image == image }
          let removed = extents.remove(image: image, base: base)
          if let index { model.remove(at: index) }
          evaluation.require(removed == (index != nil), "extent-differs")
          evaluation.edge("bounds:extent:remove:\(index != nil)")
        default:
          var counters = [word(&bytes)]
          for extent in model {
            counters += [extent.base, extent.base &- 1, extent.base + extent.bytes - 1, extent.base &+ extent.bytes]
          }
          for counter in counters {
            let owner = model.first { counter >= $0.base && counter - $0.base < $0.bytes }?.image ?? 0
            evaluation.require(extents.image(containing: counter) == owner, "extent-differs")
            evaluation.edge("bounds:extent:lookup:\(owner != 0)")
          }
        }
        evaluation.require(extents.count == UInt64(model.count), "extent-differs")
      }
    default:
      // Section 27.2 rule 2: a cost within the limit is the exact count, and
      // a count over the limit is never reported as one within it.
      func check(_ reported: UInt64, _ exact: UInt64?, _ form: String, _ evaluation: inout FuzzEvaluation) {
        if let exact, exact <= instructionLimit {
          evaluation.require(reported >= exact, "cost-undercounts")
          evaluation.require(reported <= exact, "cost-differs")
          evaluation.edge("bounds:cost:\(form):exact")
        } else {
          evaluation.require(reported > instructionLimit, "cost-undercounts")
          evaluation.edge("bounds:cost:\(form):over")
        }
      }
      func sum(_ a: UInt64, _ b: UInt64?) -> UInt64? {
        guard let b else { return nil }
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : value
      }
      while !bytes.exhausted {
        let a = word(&bytes)
        let b = word(&bytes)
        check(sequentialCost(a, b), sum(a, b), "sequence", &evaluation)
        check(branchCost(a, b), sum(1, max(a, b)), "branch", &evaluation)
        let iteration = sum(a, 1)
        let product = iteration.flatMap { $0.multipliedReportingOverflow(by: b).overflow ? nil : $0 * b }
        if a < instructionLimit { check(loopCost(a, b), sum(1, product), "loop", &evaluation) }
      }
    }
    evaluation.outcome = "bounds:\(evaluation.failures.isEmpty ? "held" : "broken")"
    evaluation.edge("outcome:bounds")
    return evaluation
  }

  static func boundSeeds() -> [[UInt8]] {
    let packet: [UInt8] = [0x45, 0, 0, 20, 1, 2, 3, 4, 5, 6, 7, 8]
    var out: [[UInt8]] = []
    for hook in [8, 9, 0] as [UInt8] {
      // index, width pairs: each width, the last byte, one past, far past.
      out.append([7, 0, hook, 12] + packet + [0, 1, 0, 2, 0, 4, 4, 8, 11, 1, 12, 1, 9, 4, 0xa9, 8])
      out.append([7, 0, hook, 12] + packet + [0, 3, 0, 0, 0, 16])
      out.append([7, 0, hook, 0, 0, 1])
    }
    out.append([7, 1, 3, 0, 1, 0x96, 16, 0, 2, 0x96, 0x96, 2, 0, 3, 0x95, 8, 2, 0, 0, 0, 16, 16, 0, 0, 16, 0, 2, 0x99, 1, 0, 3, 0x99, 9, 1, 0x80, 1, 5, 1, 1, 2, 0])
    out.append([7, 1, 0, 0, 1, 5, 5, 0, 2, 20, 5, 2, 0])  // one extent of storage
    out.append([7, 1, 3, 0, 1, 0xa8, 16, 0, 1, 0xa9, 1, 0, 1, 0xa8, 8, 2, 0xa9])  // wraps the address space
    out.append([7, 2, 5, 9, 0x9a, 1, 0x9b, 0, 0x9b, 1, 0x9c, 0, 0, 0x9b, 0x9a, 0, 1, 0x9a, 0x9a, 1])
    out.append([7, 2, 0xa9, 0xa9, 0xa7, 0xa7, 0xa5, 2, 0x99, 0x99, 9, 0x99, 0x99, 9])
    return out
  }
}
