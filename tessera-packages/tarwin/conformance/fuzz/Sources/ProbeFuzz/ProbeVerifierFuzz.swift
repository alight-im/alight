import FuzzCore
import ProbeAnalysis
import TarwinProbe

/// Negative-input harness for the probe verifier of the compile service
/// (Tarwin section 27.2 and the "Probes" suite of section 34.1).
///
/// Byte 0 picks the surface:
///
///   0  a term graph given to the verifier, judged by the harness's own
///      reading of the profile, and carried through the verification artifact
///   1  the bytes of a verification artifact, written and then damaged
///   2  the image the compile service emits, against the kernel's parser
public enum ProbeVerifierFuzz: FuzzTarget {
  public static let name = "probe-verifier"
  public static let surface = "probe-verifier-artifact-emitter"
  public static let maximumInputBytes = 256
  public static let failureVocabulary = [
    "verified-forbidden-construct", "verified-unbounded", "verified-over-instruction-limit",
    "verified-cost-undercounts", "verified-cost-differs", "verified-context-outside-lanes",
    "verified-map-access-outside-map", "verified-effect-outside-hook", "verified-recursive-graph",
    "verified-empty-probe", "sound-probe-refused", "artifact-not-canonical",
    "read-outside-artifact", "artifact-result-differs", "artifact-not-written",
    "emitted-image-differs", "emitted-image-kernel-refuses", "sound-image-not-emitted",
    "emitted-after-failed-write",
  ]

  typealias Core = ProbeFuzz

  /// The maps a fuzzed probe declares, in manifest order.
  static let declared: [ProbeMapShape] = [
    ProbeMapShape(kind: .arrayMap, capacity: 8, elementSize: 16),
    ProbeMapShape(kind: .hashTable, capacity: 64, elementSize: 24),
    ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8),
    ProbeMapShape(kind: .ring, capacity: 64, elementSize: 16),
  ]

  /// What the harness holds about one term: the property an accepting
  /// verifier would violate, and whether the term is plainly inside the
  /// profile, so that refusing a graph of such terms is a defect.
  struct Judgement {
    var violation: String?
    var sound = true
    /// Worst-case instructions, nil once past the limit.
    var cost: UInt64? = 1
  }

  static func capped(_ value: UInt64?) -> UInt64? {
    guard let value, value <= Core.instructionLimit else { return nil }
    return value
  }

  static func judge(
    _ term: ProbeTerm, at index: Int, _ earlier: [Judgement], _ hook: ProbeHook,
    _ maps: [ProbeMapShape]
  ) -> Judgement {
    var out = Judgement()
    let filter = !Core.writesMaps(hook)
    func refuse(_ violation: String?) {
      out.violation = violation
      out.sound = false
    }
    func before(_ edge: Int) -> Judgement? {
      guard edge >= 0, edge < index else {
        // A reference forward or to itself is a cycle: recursion, or a loop
        // nothing bounds.
        refuse("verified-recursive-graph")
        return nil
      }
      return earlier[edge]
    }
    func direct(_ access: MapAccess, writing: Bool) {
      if filter && writing { return refuse("verified-effect-outside-hook") }
      guard access.map >= 0, access.map < maps.count,
        maps[access.map].kind == .arrayMap || maps[access.map].kind == .perCpu,
        access.elementBound <= maps[access.map].capacity,
        access.elementOffset <= maps[access.map].elementSize,
        access.width <= maps[access.map].elementSize - access.elementOffset
      else { return refuse("verified-map-access-outside-map") }
      if access.elementBound == 0 || access.width == 0 { return refuse(nil) }
    }
    switch term {
    case .definedScalar: break
    case .context(let read):
      let bytes = 8 * ProbeContextLayout.lanes(for: hook)
      if read.offset > bytes || read.width > bytes - read.offset {
        refuse("verified-context-outside-lanes")
      } else if read.width != 8 || read.offset % 8 != 0 {
        refuse(nil)
      }
    case .packet(let access):
      if !filter {
        refuse("verified-effect-outside-hook")
      } else if ![1, 2, 4, 8].contains(access.width) {
        refuse(nil)
      }
    case .helper(let effect):
      switch effect {
      case .pass, .drop: if !filter { refuse("verified-effect-outside-hook") }
      case .redirect, .mark: if hook != .packet { refuse("verified-effect-outside-hook") }
      case .mapAccess, .ringWrite: refuse(filter ? "verified-effect-outside-hook" : nil)
      case .mapRead, .readContext: refuse(nil)
      }
    case .mapHelper(let access):
      if filter && access.operation != .hashLookup {
        refuse("verified-effect-outside-hook")
      } else if access.map < 0 || access.map >= maps.count
        || maps[access.map].kind != (access.operation == .ringEmit ? .ring : .hashTable)
      {
        refuse("verified-map-access-outside-map")
      }
    case .mapLoad(let access): direct(access, writing: false)
    case .mapStore(let access): direct(access, writing: true)
    case .sequence(let edges):
      if let a = before(edges.a), let b = before(edges.b), let x = a.cost, let y = b.cost {
        out.cost = capped(x + y)
      } else {
        out.cost = nil
      }
    case .choice(let edges):
      if let a = before(edges.a), let b = before(edges.b), let x = a.cost, let y = b.cost {
        out.cost = capped(1 + max(x, y))
      } else {
        out.cost = nil
      }
    case .directCall(let callee):
      out.cost = capped(before(callee)?.cost.map { $0 + 1 })
    case .counted(let loop):
      // One instruction to enter, then the body and its back edge each turn.
      if let body = before(loop.body)?.cost {
        let (turns, overflow) = (body + 1).multipliedReportingOverflow(by: loop.bound)
        out.cost = overflow ? nil : capped(turns == UInt64.max ? nil : turns + 1)
        if body == Core.instructionLimit { out.sound = false }
      } else {
        out.cost = nil
      }
    case .unprovenLoop: refuse("verified-unbounded")
    case .recursiveCall, .assembly, .targetIntrinsic, .rawPointerConversion,
      .unmanagedInstruction, .heapAllocation, .indirectCall, .unsupported:
      refuse("verified-forbidden-construct")
    }
    if out.cost == nil && out.violation == nil {
      // Over the limit, or resting on a term that is.
      out.violation = "verified-over-instruction-limit"
      out.sound = false
    }
    return out
  }

  static func term(_ bytes: inout FuzzBytes, at index: Int) -> ProbeTerm {
    func edge(_ bytes: inout FuzzBytes) -> Int {
      let raw = bytes.u8()
      if raw < 0xe0 { return index - 1 - Int(raw % 8) }
      return raw < 0xf0 ? index + Int(raw & 0xf) : -1 - Int(raw & 0xf)
    }
    func access(_ bytes: inout FuzzBytes) -> MapAccess {
      MapAccess(
        map: Int(bytes.u8() % 6) - 1, elementBound: Core.word(&bytes),
        elementOffset: Core.word(&bytes), width: Core.word(&bytes))
    }
    let effects: [ProbeEffect] = [
      .readContext, .mapRead, .mapAccess, .ringWrite, .pass, .drop, .redirect, .mark,
    ]
    let operations: [ProbeMapHelperOperation] = [.hashLookup, .hashInsert, .hashErase, .ringEmit]
    let tag = bytes.u8()
    switch tag % 20 {
    case 0: return .definedScalar
    case 1: return .context(ByteRead(offset: Core.word(&bytes), width: Core.word(&bytes)))
    case 2: return .packet(PacketAccess(width: Core.word(&bytes)))
    case 3: return .helper(effects[Int(bytes.u8()) % effects.count])
    case 4:
      return .mapHelper(
        MapHelperAccess(map: Int(bytes.u8() % 6) - 1, operation: operations[Int(bytes.u8() % 4)]))
    case 5: return .mapLoad(access(&bytes))
    case 6: return .mapStore(access(&bytes))
    case 7: return .sequence(Edges(a: edge(&bytes), b: edge(&bytes)))
    case 8: return .choice(Edges(a: edge(&bytes), b: edge(&bytes)))
    case 9: return .counted(Bound(body: edge(&bytes), bound: Core.word(&bytes)))
    case 10: return .directCall(edge(&bytes))
    case 11: return .recursiveCall
    case 12: return .assembly
    case 13: return .targetIntrinsic
    case 14: return .rawPointerConversion
    case 15: return .unmanagedInstruction
    case 16: return .heapAllocation
    case 17: return .indirectCall
    case 18: return .unprovenLoop
    default: return .unsupported
    }
  }

  static func outcome(_ result: Result<UInt64, AnalysisFailure>) -> String {
    switch result {
    case .success(let cost): return "verified:\(cost)"
    case .failure(let failure): return "refused:\(failure)"
    }
  }

  /// The canonical artifact of `terms`, or nil when the writer refuses them
  /// or does not write each byte once, in order.
  static func artifact(_ terms: [ProbeTerm]) -> (bytes: [UInt8]?, ordered: Bool) {
    var out: [UInt8] = []
    var ordered = true
    let wrote = writeProbeVerificationArtifact(terms) { index, byte in
      if index == UInt64(out.count) {
        out.append(byte)
      } else if index < UInt64(out.count) {
        out[Int(index)] = byte
      } else {
        ordered = false
      }
      return true
    }
    return (wrote ? out : nil, ordered)
  }

  static func terms(_ bytes: inout FuzzBytes) -> (hook: ProbeHook, maps: [ProbeMapShape], terms: [ProbeTerm]) {
    let hook = Core.hooks[Int(bytes.u8()) % Core.hooks.count]
    let maps = Array(declared.prefix(Int(bytes.u8() % 5)))
    let count = Int(bytes.u8() % 40)
    var terms: [ProbeTerm] = []
    while terms.count < count && !bytes.exhausted { terms.append(term(&bytes, at: terms.count)) }
    return (hook, maps, terms)
  }

  static func verify(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "verify")
    let (hook, maps, terms) = terms(&bytes)
    var judgements: [Judgement] = []
    for (index, term) in terms.enumerated() {
      judgements.append(judge(term, at: index, judgements, hook, maps))
    }
    let result = worstCase(terms, hook, maps: maps)
    switch result {
    case .success(let cost):
      evaluation.outcome = "verify:verified"
      evaluation.edge("outcome:verify:verified")
      evaluation.require(!terms.isEmpty, "verified-empty-probe")
      for judgement in judgements {
        if let violation = judgement.violation { evaluation.fail(violation) }
      }
      if let exact = judgements.last?.cost {
        evaluation.require(cost >= exact, "verified-cost-undercounts")
        evaluation.require(cost <= exact, "verified-cost-differs")
      }
      evaluation.require(cost >= 1 && cost <= Core.instructionLimit, "verified-over-instruction-limit")
      evaluation.edge("verify:cost:\(cost == Core.instructionLimit ? "limit" : cost > 1000 ? "large" : "small")")
      evaluation.edge("verify:hook:\(Core.writesMaps(hook) ? "observer" : "\(hook)")")
    case .failure(let failure):
      evaluation.outcome = "verify:refused"
      evaluation.edge("outcome:verify:refused")
      evaluation.require(
        terms.isEmpty || judgements.contains { !$0.sound }, "sound-probe-refused")
      evaluation.edge("verify:refused:\(failure)")
      if let violation = judgements.first(where: { $0.violation != nil })?.violation {
        evaluation.edge("verify:refused-for:\(violation)")
      }
    }

    // The artifact carries the same graph: what it parses to verifies the
    // same way, and writes back to the same bytes.
    let written = artifact(terms)
    evaluation.require(written.ordered, "artifact-not-written")
    if let image = written.bytes {
      evaluation.require(image.count == 16 + 40 * terms.count, "artifact-not-written")
      if let parsed = parseProbeVerificationArtifact(
        length: UInt64(image.count), byte: { $0 < UInt64(image.count) ? image[Int($0)] : 0 })
      {
        evaluation.require(
          outcome(worstCase(parsed, hook, maps: maps)) == outcome(result) && artifact(parsed).bytes == image,
          "artifact-result-differs")
        evaluation.edge("verify:artifact:carried")
      } else {
        evaluation.fail("artifact-result-differs")
      }
    } else {
      evaluation.edge("verify:artifact:not-writable")
    }
    return evaluation
  }

  static func damaged(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "artifact")
    let raw = bytes.u8() & 1 == 1
    var presented: [UInt8]
    if raw {
      presented = bytes.rest()
    } else {
      let (_, _, terms) = terms(&bytes)
      presented = artifact(terms).bytes ?? []
      for _ in 0..<Int(bytes.u8() % 5) {
        let at = Int(bytes.u16())
        let change = bytes.u8()
        if !presented.isEmpty { presented[at % presented.count] ^= change }
      }
      switch bytes.u8() % 4 {
      case 1: presented.removeLast(min(presented.count, 1 + Int(bytes.u8() % 48)))
      case 2: presented += [UInt8](repeating: bytes.u8(), count: 1 + Int(bytes.u8() % 48))
      default: break
      }
    }
    var outside = false
    let parsed = parseProbeVerificationArtifact(length: UInt64(presented.count)) { index in
      guard index < UInt64(presented.count) else {
        outside = true
        return 0
      }
      return presented[Int(index)]
    }
    evaluation.require(!outside, "read-outside-artifact")
    guard let parsed else {
      evaluation.outcome = "artifact:refused"
      evaluation.edge("outcome:artifact:refused")
      evaluation.edge("artifact:refused:\(presented.count < 16 ? "short" : (presented.count - 16) % 40 == 0 ? "content" : "length")")
      return evaluation
    }
    evaluation.outcome = "artifact:accepted"
    evaluation.edge("outcome:artifact:accepted")
    // One graph has one spelling: hidden bytes would be analysis input the
    // verifier never judged.
    evaluation.require(
      artifact(parsed).bytes == presented && presented.count == 16 + 40 * parsed.count,
      "artifact-not-canonical")
    evaluation.edge("artifact:accepted:\(min(parsed.count, 4))")
    return evaluation
  }

  static func emitted(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "emit")
    let architecture = Core.architectures[Int(bytes.u8() % 3)]
    let units = Int(bytes.u8() % 12)
    let entrySelector = bytes.u8()
    let padSelector = bytes.u8()
    let flags = bytes.u8() & 0xc0 == 0xc0 ? Core.word(&bytes) | 1 : 0
    let manifestMode = bytes.u8()
    let failing = bytes.u8()
    var text = (0..<(units * 4)).map { UInt8(truncatingIfNeeded: 0x33 &+ $0 &* 5) }
    let entryOffset = entrySelector < 0x80 ? Int(entrySelector) % max(units, 1) * 4 : Int(entrySelector & 0x7f)
    var padded = false
    if entryOffset + 4 <= text.count && padSelector % 4 != 3 {
      let pads = Core.landingPads(architecture)
      text.replaceSubrange(entryOffset..<(entryOffset + 4), with: pads[Int(padSelector % 4) % pads.count])
      padded = Core.entryAlignmentValid(architecture, entryOffset)
    }
    let maps = (0..<Int(manifestMode % 3)).map { _ in MapDeclaration(kind: 1, capacity: 8, elementSize: 8) }
    var manifest = Core.soundManifest(architecture, hook: .sysEnter, maps: maps)
    switch manifestMode >> 4 {
    case 1: manifest.removeLast(1 + Int(manifestMode % 8))
    case 2: manifest = []
    case 3: manifest += [UInt8](repeating: 0, count: 24 * 64)
    default: break
    }
    let manifestSized = manifest.count >= 40 && manifest.count <= 40 + 64 * 24
    let inputSound = flags == 0 && !text.isEmpty && entryOffset < text.count && manifestSized

    var image: [UInt8] = []
    var ordered = true
    var writes: UInt64 = 0
    var refused = false
    let stop: UInt64? = failing & 0x80 == 0 ? nil : UInt64(failing & 0x7f) * 37
    let count = emitProbeELFImage(
      architecture: architecture, codeBytes: UInt64(text.count),
      codeByte: { $0 < UInt64(text.count) ? text[Int($0)] : 0xee }, entryOffset: UInt64(entryOffset),
      elfFlags: flags, manifestBytes: UInt64(manifest.count),
      manifestByte: { $0 < UInt64(manifest.count) ? manifest[Int($0)] : 0xee },
      write: { index, byte in
        if writes == stop {
          refused = true
          return false
        }
        writes += 1
        if index == UInt64(image.count) { image.append(byte) } else if index < UInt64(image.count) { image[Int(index)] = byte } else { ordered = false }
        return true
      })
    guard count != 0 else {
      evaluation.outcome = "emit:none"
      evaluation.edge("outcome:emit:none")
      evaluation.require(!inputSound || refused, "sound-image-not-emitted")
      evaluation.edge("emit:none:\(!inputSound ? (flags != 0 ? "flags" : !manifestSized ? "manifest" : "entry") : "write")")
      return evaluation
    }
    evaluation.outcome = "emit:image"
    evaluation.edge("outcome:emit:image")
    evaluation.require(!refused, "emitted-after-failed-write")
    guard inputSound, ordered, count == UInt64(image.count) else {
      evaluation.fail("emitted-image-differs")
      return evaluation
    }
    evaluation.require(
      image == Core.canonicalImage(architecture, text: text, entry: UInt64(0x1000 + entryOffset), manifest: manifest),
      "emitted-image-differs")
    // The kernel takes what the compile service emits whenever the entry is
    // a landing pad and the manifest is one it would take alone.
    let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
    let read: (UInt64) -> UInt8 = { $0 < UInt64(image.count) ? image[Int($0)] : 0 }
    let layout = parseProbeELFImage(length: count, architecture: architecture, read: read)
    let whole = parseProbeImageManifest(
      length: count, architecture: architecture, hardening: hardening, train: Core.train, read: read)
    let manifestSound = manifestMode >> 4 == 0 || manifestMode >> 4 > 3
    if padded {
      evaluation.require(layout != nil && (!manifestSound || whole != nil), "emitted-image-kernel-refuses")
    }
    evaluation.edge("emit:kernel:\(layout != nil ? "takes" : "refuses"):\(whole != nil)")
    return evaluation
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 3 {
    case 0: return verify(&bytes)
    case 1: return damaged(&bytes)
    default: return emitted(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // hook, declared maps, term count, terms.
    func graph(_ hook: UInt8, _ terms: [[UInt8]], maps: UInt8 = 4) -> [UInt8] {
      [0, hook, maps, UInt8(terms.count)] + terms.flatMap { $0 }
    }
    let scalar: [UInt8] = [0]
    for hook in [0, 4, 8, 9] as [UInt8] {
      // Every kind of term the profile allows somewhere.
      out.append(graph(hook, [scalar, [1, 8, 8], [7, 0, 1], [8, 0, 1], [9, 0, 9], [10, 0]]))
      out.append(graph(hook, [[5, 1, 8, 8, 8], [6, 3, 4, 0, 8], [4, 2, 0], [4, 2, 1], [4, 2, 2], [4, 4, 3], [7, 0, 1]]))
      out.append(graph(hook, [[2, 1], [2, 2], [2, 4], [2, 8], [3, 3], [3, 4], [3, 5], [3, 6], [7, 0, 1]]))
      for forbidden in 11..<20 as Range<UInt8> { out.append(graph(hook, [scalar, [forbidden]])) }
    }
    out.append(graph(0, []))
    out.append(graph(0, [scalar, [9, 0, 0x9b]]))  // a million turns of two instructions
    out.append(graph(0, [scalar, [9, 0, 0x9a], [7, 0, 0]]))
    out.append(graph(0, [scalar, [7, 0, 0], [7, 0, 0], [7, 0, 0], [9, 0, 0x98], [9, 0, 2], [9, 0, 2]]))
    // Exactly the limit: 499,999 turns of two, the entry, and one more.
    out.append(graph(0, [scalar, [9, 0, 0xc0, 0x1f, 0xa1, 0x07, 0, 0, 0, 0, 0], [7, 0, 1]]))
    out.append(graph(0, [scalar, [9, 0, 0xc0, 0x1f, 0xa1, 0x07, 0, 0, 0, 0, 0], [7, 0, 1], [7, 0, 2]]))
    out.append(graph(0, [scalar, [9, 0, 0xa9]]))  // a bound of 2^64 - 1
    out.append(graph(0, [scalar, [7, 0, 0xe0]]))  // an edge to itself
    out.append(graph(0, [scalar, [10, 0xe1]]))  // a call forward
    out.append(graph(0, [scalar, [9, 0xf0, 2]]))  // a body before the graph
    out.append(graph(0, [[1, 0x10 + 24, 8]]))  // the lane after the last
    out.append(graph(0, [[1, 4, 8]]))  // across two lanes
    out.append(graph(0, [[1, 0, 4]]))  // half a lane
    out.append(graph(0, [[1, 0xa8, 8]]))  // an offset that wraps
    out.append(graph(0, [[5, 1, 9, 0, 8]]))  // one element past the array
    out.append(graph(0, [[5, 1, 8, 9, 8]]))  // past the end of the element
    out.append(graph(0, [[5, 1, 8, 0, 0]]))  // no bytes at all
    out.append(graph(0, [[5, 1, 0, 0, 8]]))  // an index proven to be nothing
    out.append(graph(0, [[5, 2, 8, 0, 8]]))  // a direct load from a hash table
    out.append(graph(0, [[6, 4, 8, 0, 8]]))  // a direct store into a ring
    out.append(graph(0, [[5, 0, 8, 0, 8]]))  // no such map
    out.append(graph(0, [[5, 1, 8, 0, 8]], maps: 0))
    out.append(graph(0, [[4, 1, 0]]))  // a hash helper on an array
    out.append(graph(0, [[4, 2, 3]]))  // a ring helper on a hash table
    // Artifacts: written and damaged, and raw.
    let sample = graph(0, [scalar, [1, 8, 8], [5, 1, 8, 8, 8], [4, 2, 0], [7, 0, 1], [9, 0, 9]])
    out.append([1, 0] + sample.dropFirst() + [0, 0])
    out.append([1, 0] + sample.dropFirst() + [1, 0, 0, 1, 0])  // the magic
    out.append([1, 0] + sample.dropFirst() + [1, 4, 0, 1, 0])  // the version or mode
    out.append([1, 0] + sample.dropFirst() + [1, 17, 0, 1, 0])  // a reserved byte of a term
    out.append([1, 0] + sample.dropFirst() + [1, 16, 0, 0x40, 0])  // an unknown operation
    out.append([1, 0] + sample.dropFirst() + [0, 1, 0])  // cut short
    out.append([1, 0] + sample.dropFirst() + [0, 1, 39])  // one term short
    out.append([1, 0] + sample.dropFirst() + [0, 2, 0, 0])  // one byte long
    out.append([1, 0] + sample.dropFirst() + [0, 2, 0, 39])  // one zero term long
    out.append([1, 1])
    out.append([1, 1] + [UInt8](repeating: 0, count: 16))
    // Emission: architecture, text units, entry, pad, flags, manifest, write.
    for architecture in 0..<3 as Range<UInt8> {
      out.append([2, architecture, 3, 0, 0, 0, 2, 0])
      out.append([2, architecture, 5, 2, 1, 0, 0, 0])
      out.append([2, architecture, 3, 0, 3, 0, 0, 0])  // no landing pad
      out.append([2, architecture, 3, 0x82, 0, 0, 0, 0])  // even byte inside a word
      out.append([2, architecture, 3, 0x83, 0, 0, 0, 0])  // odd byte inside a word
      out.append([2, architecture, 3, 0xff, 0, 0, 0, 0])  // entry past the text
      out.append([2, architecture, 0, 0, 0, 0, 0, 0])  // no text
      out.append([2, architecture, 3, 0, 0, 0xc0, 5, 0, 0])  // processor flags
      out.append([2, architecture, 3, 0, 0, 0, 0x10, 0])  // manifest cut short
      out.append([2, architecture, 3, 0, 0, 0, 0x20, 0])  // no manifest
      out.append([2, architecture, 3, 0, 0, 0, 0x30, 0])  // manifest too long
      out.append([2, architecture, 3, 0, 0, 0, 0, 0x81])  // the output stops
      out.append([2, architecture, 3, 0, 0, 0, 0, 0xf0])  // the output stops near the end
    }
    return out
  }
}
