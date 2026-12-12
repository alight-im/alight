import FuzzCore
import TarwinProbe

extension ProbeFuzz {
  // MARK: Attachment

  /// What the attaching service presents for one declared map.
  private struct Presented {
    var declared: MapDeclaration?
    var object: UInt64
    var shape: MapDeclaration?
  }

  /// Bytes one map occupies, or nil when the product leaves 64 bits.
  private static func mapBytes(_ map: MapDeclaration, cpus: UInt64) -> UInt64? {
    let copies = map.kind == 3 ? cpus : 1
    let (entries, first) = copies.multipliedReportingOverflow(by: map.capacity)
    let (bytes, second) = entries.multipliedReportingOverflow(by: map.elementSize)
    return first || second ? nil : bytes
  }

  private static func verdict(_ selector: UInt8, _ operand: UInt64) -> ProbeVerdict {
    switch selector % 5 {
    case 0: return .none
    case 1: return .pass
    case 2: return .drop
    case 3: return .redirect(operand)
    default: return .mark(operand)
    }
  }

  /// Section 27.3, the "Effect allowed" column.
  static func verdictInsideEffects(_ hook: ProbeHook, _ verdict: ProbeVerdict, resolves: Bool) -> Bool {
    switch (hook, verdict) {
    case (.packet, .pass), (.packet, .drop), (.packet, .mark), (.endpoint, .pass), (.endpoint, .drop):
      return true
    case (.packet, .redirect(let endpoint)): return endpoint != 0 && resolves
    case (.packet, .none), (.endpoint, _): return false
    case (_, .none): return true
    default: return false
    }
  }

  static func attach(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "attach")
    let flags = bytes.u8()
    let resource = flags & 1 == 0
    let network = flags & 8 == 0
    let spuriousNetwork = flags & 16 != 0
    let verified: UInt64 = flags & 2 == 0 ? 77 : 0
    let publishes = flags & 4 == 0
    let module = UInt64(bytes.u8())
    let token = UInt64(bytes.u8())
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let declaredHook = hooks[Int(bytes.u8()) % hooks.count]
    let cost = word(&bytes)
    let cpus = word(&bytes)
    let quota = word(&bytes)
    let mapCount = UInt64(bytes.u8() % 70)
    let failingPin = Int(bytes.u8())
    var maps: [Presented] = []
    for index in 0..<min(Int(mapCount), 6) {
      let declared = MapDeclaration(
        kind: 1 + bytes.u8() % 4, capacity: word(&bytes), elementSize: word(&bytes))
      var presented = Presented(declared: declared, object: UInt64(100 + index), shape: declared)
      switch bytes.u8() % 8 {
      case 1: presented.shape?.capacity &+= 1
      case 2: presented.shape?.elementSize &+= 8
      case 3: presented.shape?.kind = declared.kind % 4 + 1
      case 4: presented.object = 0
      case 5: presented.object = 100
      case 6: presented.shape = nil
      case 7: presented.declared = nil
      default: break
      }
      maps.append(presented)
    }
    // More maps than descriptions: the rest are distinct plain arrays.
    for index in maps.count..<max(maps.count, Int(min(mapCount, 66))) {
      let plain = MapDeclaration(kind: 1, capacity: 1, elementSize: 8)
      maps.append(Presented(declared: plain, object: UInt64(100 + index), shape: plain))
    }

    // The harness's own reading of section 27.4 rule 2.
    var mapsMatch = mapCount <= 64 && cpus >= 1 && cpus <= 4096
    var plain = true
    var total: UInt64? = 0
    var seen: Set<UInt64> = []
    if mapsMatch {
      for map in maps.prefix(Int(mapCount)) {
        guard let declared = map.declared, let shape = map.shape, declared == shape,
          map.object != 0, seen.insert(map.object).inserted, declared.capacity >= 1,
          declared.capacity <= mapEntryLimit, declared.elementSize >= 1
        else {
          mapsMatch = false
          break
        }
        plain = plain && declared.plain
        if let sum = total, let bytes = mapBytes(declared, cpus: cpus),
          !sum.addingReportingOverflow(bytes).overflow
        {
          total = sum + bytes
        } else {
          total = nil
        }
      }
    }
    let insideQuota = total.map { $0 <= quota } ?? false
    let filter = hook == .packet || hook == .endpoint
    // The state machine's boolean is the complete authority fact after the
    // object boundary: Probe for every hook, conjoined with Network exactly
    // for a traffic-filter hook. The exactness is part of the shape: Network
    // authority supplied for an observing hook is refusal evidence, not a
    // harmless extra capability.
    let authority = resource && (!filter || network) && (filter || !spuriousNetwork)
    let requestSound =
      authority && module != 0 && token != 0 && hook == declaredHook && cost >= 1
      && cost <= instructionLimit && mapsMatch && insideQuota
    let pinsSucceed = failingPin >= Int(mapCount)

    var pinned: [UInt64] = []
    var unpinned: [UInt64] = []
    var verifications = 0
    var verifiedArguments = true
    var publications = 0
    var publishedUnverified = false
    var imageUnpins = 0
    var attachment = ProbeAttachment()
    func run(_ attachment: inout ProbeAttachment) -> Bool {
      attachment.attach(
        authority,
        ProbeAttachmentRequest(
          module: module, hookToken: token, hook: hook, declaredHook: declaredHook,
          worstCaseCost: cost, mapCount: mapCount, cpus: cpus, byteQuota: quota),
        { $0 < UInt64(maps.count) ? maps[Int($0)].declared?.shape : nil },
        { index in
          guard index < UInt64(maps.count), let shape = maps[Int(index)].shape?.shape else {
            return nil
          }
          return ProbeMapObject(object: maps[Int(index)].object, shape: shape)
        },
        { object in
          if pinned.count == failingPin { return 0 }
          pinned.append(object + 1000)
          return object + 1000
        },
        { unpinned.append($0) },
        { verifiedModule, verifiedToken in
          verifications += 1
          verifiedArguments = verifiedArguments && verifiedModule == module && verifiedToken == token
          return verified
        },
        { publishedToken, image in
          publications += 1
          if verifications != 1 || verified == 0 || image != verified || publishedToken != token {
            publishedUnverified = true
          }
          return publishes
        },
        { image in if image == verified { imageUnpins += 1 } else { imageUnpins += 100 } })
    }
    let attached = run(&attachment)
    evaluation.require(!publishedUnverified && verifications <= 1 && verifiedArguments, "published-unverified")

    guard attached else {
      evaluation.outcome = "attach:refused"
      evaluation.edge("outcome:attach:refused")
      evaluation.require(
        !(requestSound && plain && pinsSucceed && verified != 0 && publishes), "sound-attach-refused")
      evaluation.require(
        pinned.sorted() == unpinned.sorted()
          && imageUnpins == (verifications == 1 && verified != 0 ? 1 : 0), "pins-leaked")
      evaluation.require(!(publications > 0 && publishes), "failed-attach-left-published")
      evaluation.require(attachment.image == 0 && attachment.mapPinCount == 0, "failed-attach-left-published")
      let reason =
        !resource ? "resource"
        : filter && !network ? "network"
        : !filter && spuriousNetwork ? "network-spurious"
        : hook != declaredHook ? "hook"
        : cost == 0 || cost > instructionLimit ? "cost"
        : !mapsMatch ? "maps"
        : !insideQuota ? "quota"
        : !pinsSucceed ? "pin" : verified == 0 ? "verify" : !publishes ? "publish" : "other"
      evaluation.edge("attach:refused:\(reason)")
      return evaluation
    }
    evaluation.outcome = "attach:attached"
    evaluation.edge("outcome:attach:attached")
    evaluation.edge("attach:maps:\(min(mapCount, 3)):\(mapCount == 64)")
    evaluation.require(resource, "attached-without-resource")
    evaluation.require(!filter || network, "attached-filter-without-network")
    evaluation.require(filter || !spuriousNetwork, "attached-observer-with-network")
    evaluation.require(hook == declaredHook && token != 0 && module != 0, "attached-wrong-hook")
    evaluation.require(cost >= 1 && cost <= instructionLimit, "attached-over-instruction-limit")
    evaluation.require(mapsMatch, "attached-maps-differ")
    evaluation.require(!mapsMatch || insideQuota, "attached-over-quota")
    evaluation.require(
      verifications == 1 && verified != 0 && publications == 1 && publishes
        && attachment.image == verified, "attached-unverified")
    var pinsHeld = pinned.count == Int(mapCount) && unpinned.isEmpty
      && attachment.mapPinCount == mapCount
    for index in 0..<min(Int(mapCount), pinned.count) {
      pinsHeld = pinsHeld && attachment.pinnedMap(UInt64(index)) == pinned[index]
        && pinned[index] == maps[index].object + 1000
    }
    evaluation.require(pinsHeld && imageUnpins == 0, "attached-unpinned-map")

    // An attached probe is not attached again.
    let callbacks = (pinned.count, verifications, publications)
    let again = run(&attachment)
    evaluation.require(
      !again && callbacks == (pinned.count, verifications, publications), "attached-twice")

    // Hits: the hook and token select the probe, the instruction meter
    // bounds it, and the verdict stays inside the hook's effects.
    let before = word(&bytes)
    let spent = word(&bytes)
    let returned = verdict(bytes.u8(), word(&bytes))
    let resolves = bytes.u8() & 1 == 0
    var entered = 0
    let other = hooks[(hooks.firstIndex(of: hook)! + 1) % hooks.count]
    _ = runProbe(attachment, other, token, { 0 }, { entered += 1; return .none })
    _ = runProbe(attachment, hook, token &+ 1, { 0 }, { entered += 1; return .none })
    evaluation.require(entered == 0, "entered-wrong-hook")
    var readings = 0
    let result = runProbe(
      attachment, hook, token,
      {
        readings += 1
        return readings == 1 ? before : before &+ spent
      },
      { entered += 1; return returned }, redirectEndpointValid: { _ in resolves })
    let wrapped = before &+ spent < before
    if case .completed(let completed) = result {
      evaluation.require(!wrapped && spent <= cost && spent <= instructionLimit, "over-budget-hit-completed")
      evaluation.require(
        verdictInsideEffects(hook, completed, resolves: resolves), "verdict-outside-hook-effects")
      evaluation.edge("attach:hit:completed:\(writesMaps(hook))")
    } else {
      evaluation.edge("attach:hit:\(wrapped || spent > cost ? "budget" : "verdict")")
    }

    // Detach releases nothing while hits are in flight, then everything once.
    let busy = attachment.detach({ _, _ in false }, { _ in imageUnpins += 1 }, { unpinned.append($0) })
    evaluation.require(
      !busy && imageUnpins == 0 && unpinned.isEmpty && attachment.image == verified,
      "detach-released-undrained")
    var drained: [UInt64] = []
    let detached = attachment.detach(
      { drainedToken, image in
        drained = [drainedToken, image]
        return true
      }, { image in imageUnpins += image == verified ? 1 : 100 }, { unpinned.append($0) })
    evaluation.require(
      detached && drained == [token, verified] && imageUnpins == 1
        && unpinned.sorted() == pinned.sorted() && attachment.image == 0, "detach-pins-differ")
    entered = 0
    _ = runProbe(attachment, hook, token, { 0 }, { entered += 1; return .none })
    _ = runProbe(attachment, .tracepoint, 0, { 0 }, { entered += 1; return .none })
    evaluation.require(entered == 0, "entered-detached-probe")
    return evaluation
  }

  static func attachSeeds() -> [[UInt8]] {
    // flags, module, token, hook, declared hook, cost, CPUs, quota, map count,
    // failing pin; per map kind, capacity, element size, variation; then the
    // hit: meter, instructions spent, verdict, operand, resolver.
    let quota: [UInt8] = [0x99]  // 65,536 bytes
    func seed(
      flags: UInt8 = 0, hook: UInt8 = 0, declared: UInt8? = nil, cost: [UInt8] = [0x9b],
      cpus: [UInt8] = [4], maps: [[UInt8]], failing: UInt8 = 255, hit: [UInt8] = [5, 9, 0, 0, 0]
    ) -> [UInt8] {
      [2, flags, 3, 9, hook, declared ?? hook] + cost + cpus + quota + [UInt8(maps.count), failing]
        + maps.flatMap { $0 } + hit
    }
    let array: [UInt8] = [0, 16, 8, 0]
    let table: [UInt8] = [1, 0x90, 24, 0]
    let perCPU: [UInt8] = [2, 8, 16, 0]
    let ring: [UInt8] = [3, 0x90, 32, 0]
    var out = [
      seed(maps: [array, table, perCPU, ring]),
      seed(maps: []),
      seed(flags: 1, maps: [array]),  // no Probe resource
      seed(flags: 8, hook: 8, maps: []),  // no Network resource for a packet filter
      seed(flags: 8, hook: 9, maps: []),  // no Network resource for an endpoint filter
      seed(flags: 16, hook: 0, maps: [array]),  // Network authority supplied for a tracepoint
      seed(flags: 2, maps: [array, table]),  // signature not verified
      seed(flags: 4, maps: [array, table]),  // hook already taken
      seed(hook: 0, declared: 1, maps: [array]),  // signed for another hook
      seed(cost: [0x9c], maps: [array]),  // one instruction over
      seed(cost: [0], maps: [array]),
      seed(cpus: [0x97], maps: [perCPU]),  // 4,097 CPUs
      seed(cpus: [0x96], maps: [[2, 1, 8, 0]]),  // 4,096 CPUs
      seed(maps: [array, perCPU], failing: 1),  // second map cannot be pinned
      seed(maps: [[0, 0x99, 8, 0]]),  // eight times the quota
      seed(maps: [[0, 0x9e, 0xa5, 0]]),  // 2^24 entries of 2^56 bytes
      seed(maps: [[0, 0x9f, 1, 0]]),  // one entry over section 32
      // The hit: over budget, a wrapped meter, and each verdict.
      seed(hook: 8, maps: [], hit: [5, 0x9c, 1, 0, 0]),
      seed(hook: 8, maps: [], hit: [0xa9, 9, 1, 0, 0]),
      seed(hook: 8, maps: [], hit: [5, 9, 3, 7, 0]),
      seed(hook: 8, maps: [], hit: [5, 9, 3, 7, 1]),
      seed(hook: 8, maps: [], hit: [5, 9, 3, 0, 0]),
      seed(hook: 8, maps: [], hit: [5, 9, 4, 7, 0]),
      seed(hook: 8, maps: [], hit: [5, 9, 0, 0, 0]),
      seed(hook: 9, maps: [], hit: [5, 9, 1, 0, 0]),
      seed(hook: 9, maps: [], hit: [5, 9, 4, 7, 0]),
      seed(hook: 4, maps: [array], hit: [5, 9, 2, 0, 0]),
    ]
    for variation in 1...7 as ClosedRange<UInt8> {
      out.append(seed(maps: [array, [0, 16, 8, variation]]))
    }
    // 64 maps attach; 65 do not.
    out.append([2, 0, 3, 9, 0, 0, 0x9b, 4, 0x99, 64, 255, 0, 1, 8, 0])
    out.append([2, 0, 3, 9, 0, 0, 0x9b, 4, 0x99, 65, 255, 0, 1, 8, 0])
    return out
  }
}
