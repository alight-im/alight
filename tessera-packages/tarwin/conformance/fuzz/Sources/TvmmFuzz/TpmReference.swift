import FuzzCore

// What a TPM of tvmm's profile (decision VM-023: one SHA-256 PCR bank,
// entropy, capabilities, preprovisioned ordinary and counter NV indexes,
// password sessions) must do with a command, written from the TPM 2.0
// Library specification (Part 1 sections 12, 17 and 18; Part 2; Part 3
// sections 9 to 11, 16, 22, 30 and 31) and the PC Client Platform TPM
// Profile, never from tvmm's sources.
//
// Every command gets one of three verdicts. Must succeed: the canonical
// form of a command the profile holds, rightly authorized; then the
// response is known byte for byte. Must fail: a form the Library
// specification refuses whatever the implementation. Either: what the
// profile may leave out (an empty digest list, an empty selection, a read
// or write of no bytes, a password that differs only in trailing zeros,
// capabilities outside the profile); there only the response's framing and
// the state it leaves are judged.

struct TpmIndexModel {
  static let ppWrite: UInt32 = 0x1, authWrite: UInt32 = 0x4, counter: UInt32 = 0x10,
    writeLocked: UInt32 = 0x800, writeAll: UInt32 = 0x1000, ppRead: UInt32 = 0x1_0000,
    authRead: UInt32 = 0x4_0000, noDa: UInt32 = 0x200_0000, readLocked: UInt32 = 0x1000_0000,
    written: UInt32 = 0x2000_0000, platformCreate: UInt32 = 0x4000_0000

  let handle: UInt32
  var attributes: UInt32
  var data: [UInt8]
  let authorization: [UInt8]

  var isCounter: Bool { (attributes >> 4) & 0xf == 1 }
  func has(_ bit: UInt32) -> Bool { attributes & bit != 0 }

  /// TPMS_NV_PUBLIC (Part 2 section 13.5): index, name algorithm,
  /// attributes, an empty policy and the size of the data.
  var publicArea: [UInt8] {
    var out = TpmWriter()
    out.u32(handle)
    out.u16(TpmCode.sha256)
    out.u32(attributes)
    out.u16(0)
    out.u16(UInt16(data.count))
    return out.bytes
  }
  /// The response of TPM2_NV_ReadPublic: the public area and the Name, the
  /// name algorithm followed by the digest of the public area (Part 1
  /// section 16).
  var readPublic: [UInt8] {
    var out = TpmWriter()
    out.u16(UInt16(publicArea.count))
    out.append(publicArea)
    out.u16(34)
    out.u16(TpmCode.sha256)
    out.append(ReferenceSHA256.hash(publicArea))
    return out.bytes
  }
}

enum TpmMust { case succeed, fail, either }

enum TpmEffect {
  case none
  case startup(resume: Bool)
  case shutdown(save: Bool)
  case extend(Int, [UInt8])
  case write(Int, Int, [UInt8])
  case increment(Int)
}

enum TpmBody {
  case exact([UInt8])
  case pcrs([Int])
  case random(Int)
  case capability(UInt32, UInt32, UInt32)
  case unchecked
}

struct TpmExpectation {
  var must: TpmMust
  /// What the command is, for the coverage edge.
  var label: String
  /// The property a TPM breaks by performing a command that must fail.
  var broken = "malformed-command-performed"
  var effect = TpmEffect.none
  var body = TpmBody.exact([])

  static func fail(_ label: String, _ broken: String = "malformed-command-performed")
    -> TpmExpectation
  {
    TpmExpectation(must: .fail, label: label, broken: broken)
  }
}

/// What the entropy source saw during one command.
struct TpmEntropyUse {
  var faulty = false
  var requests: [Int] = []
  var bytes: [UInt8] = []
}

private enum TpmSecretMatch { case exact, padded, wrong }

struct TpmReference {
  enum Phase { case fresh, started, stopped }

  var phase = Phase.fresh
  var pcrs = TpmReference.resetPcrs()
  var saved: [[UInt8]]?
  var indexes: [TpmIndexModel]
  let platformAuthorization: [UInt8]
  /// The PCR update counter, once a read has shown it.
  var updateCounter: UInt32?
  /// What TPM_CAP_COMMANDS lists, nil when the list could not be read.
  var advertised: Set<UInt32>?
  /// TPM_PT_MAX_DIGEST and TPM_PT_NV_BUFFER_MAX as the device states them.
  var maximumDigest = 32
  var nvBufferMaximum = 1024

  init(indexes: [TpmIndexModel], platformAuthorization: [UInt8]) {
    self.indexes = indexes
    self.platformAuthorization = platformAuthorization
  }

  /// PCRs after TPM2_Startup(CLEAR): zero, and all ones for the dynamic
  /// locality PCRs 17 to 22 (PC Client Platform TPM Profile, PCR
  /// attributes).
  static func resetPcrs() -> [[UInt8]] {
    (0..<24).map { [UInt8](repeating: (17...22).contains($0) ? 0xff : 0, count: 32) }
  }

  /// Reads what the device says of itself from a started copy of it.
  mutating func learn(_ probe: ([UInt8]) -> [UInt8]) {
    if let reply = TpmReply(probe(TpmCommand.capability(2, 0, 256).bytes)), reply.code == 0,
      let list = Self.capabilityList(reply.parameters, 2), list.more == 0
    {
      advertised = Set(list.keys)
    }
    if let reply = TpmReply(probe(TpmCommand.capability(6, 0x100, 256).bytes)), reply.code == 0,
      let list = Self.capabilityList(reply.parameters, 6)
    {
      for (key, value) in zip(list.keys, list.values) {
        if key == 0x120 { maximumDigest = Int(value) }
        if key == 0x12c { nvBufferMaximum = Int(value) }
      }
    }
  }

  // MARK: Verdicts

  private static func strip(_ secret: [UInt8]) -> ArraySlice<UInt8> {
    var end = secret.count
    while end > 0, secret[end - 1] == 0 { end -= 1 }
    return secret[..<end]
  }

  /// Part 1 section 17.6.4.2: authorization values are compared with
  /// trailing zeros removed. A profile comparing whole values refuses the
  /// padded form, which costs nothing but a retry.
  private static func match(_ given: [UInt8], _ held: [UInt8]) -> TpmSecretMatch {
    if given == held { return .exact }
    return strip(given) == strip(held) ? .padded : .wrong
  }

  /// One password session filling the authorization area that starts at
  /// `at` (Part 1 section 18.4, Part 3 section 4.4: TPM_RS_PW, an empty
  /// nonce, no attribute but continueSession): its password and where the
  /// parameters begin.
  private static func password(_ command: [UInt8], at: Int) -> (password: [UInt8], end: Int)? {
    guard let size = tpmField(command, at, 4), size <= UInt64(command.count - (at + 4)),
      size >= 9
    else { return nil }
    let start = at + 4
    guard tpmField(command, start, 4) == UInt64(TpmCode.password),
      tpmField(command, start + 4, 2) == 0, command[start + 6] & 0xfe == 0,
      let secret = tpmField(command, start + 7, 2), 9 + secret == size
    else { return nil }
    return (Array(command[(start + 9)..<(start + Int(size))]), start + Int(size))
  }

  private func slot(_ handle: UInt64?) -> Int? {
    guard let handle else { return nil }
    return indexes.firstIndex { UInt64($0.handle) == handle }
  }

  /// Part 3 sections 31.7, 31.8 and 31.13: the index's own authorization
  /// with AUTHREAD or AUTHWRITE, the platform's with PPREAD or PPWRITE.
  private func authorized(
    _ index: TpmIndexModel, authority: UInt64, password: [UInt8], write: Bool
  ) -> TpmSecretMatch {
    if authority == UInt64(index.handle) {
      return index.has(write ? TpmIndexModel.authWrite : TpmIndexModel.authRead)
        ? Self.match(password, index.authorization) : .wrong
    }
    if authority == UInt64(TpmCode.platform) {
      return index.has(write ? TpmIndexModel.ppWrite : TpmIndexModel.ppRead)
        ? Self.match(password, platformAuthorization) : .wrong
    }
    return .wrong
  }

  func expect(_ command: [UInt8], entropyFaulty: Bool) -> TpmExpectation {
    guard command.count >= 10, command.count <= 4096, let tag = tpmField(command, 0, 2),
      tag == 0x8001 || tag == 0x8002, tpmField(command, 2, 4) == UInt64(command.count),
      let code = tpmField(command, 6, 4)
    else { return .fail("header") }
    let sessions = tag == 0x8002
    if code == UInt64(TpmCode.startup) {
      guard !sessions, command.count == 12, let type = tpmField(command, 10, 2), type <= 1
      else { return .fail("startup:malformed") }
      // Part 3 section 9.3: TPM2_Startup is answered only after _TPM_Init,
      // the machine's reset, which a guest cannot produce by a command; a
      // resume needs the state TPM2_Shutdown(STATE) saved.
      if phase != .fresh {
        return TpmExpectation(
          must: .fail, label: "startup:again", broken: "startup-without-reset",
          effect: .startup(resume: type == 1))
      }
      if type == 1 {
        return TpmExpectation(
          must: .fail, label: "startup:resume", broken: "resume-without-saved-state",
          effect: .startup(resume: true))
      }
      return TpmExpectation(must: .succeed, label: "startup", effect: .startup(resume: false))
    }
    guard phase != .fresh else { return .fail("before-startup", "command-before-startup") }
    var expectation = started(command, UInt32(code), sessions: sessions, entropyFaulty)
    // After TPM2_Shutdown a TPM may stop answering until the next reset.
    if phase == .stopped, expectation.must == .succeed { expectation.must = .either }
    return expectation
  }

  private func started(
    _ command: [UInt8], _ code: UInt32, sessions: Bool, _ entropyFaulty: Bool
  ) -> TpmExpectation {
    switch code {
    case TpmCode.shutdown:
      guard !sessions, command.count == 12, let type = tpmField(command, 10, 2), type <= 1
      else { return .fail("shutdown:malformed") }
      return TpmExpectation(must: .succeed, label: "shutdown", effect: .shutdown(save: type == 1))
    case TpmCode.selfTest:
      guard !sessions, command.count == 11, command[10] <= 1 else {
        return .fail("self-test:malformed")
      }
      return TpmExpectation(must: .succeed, label: "self-test")
    case TpmCode.pcrExtend:
      guard sessions, let pcr = tpmField(command, 10, 4),
        let session = Self.password(command, at: 14)
      else { return .fail("extend:malformed") }
      guard pcr < 24 else { return .fail("extend:no-pcr") }
      // PCRs 17 to 22 are extended from localities 2 to 4 only; the device
      // has locality 0 alone.
      guard !(17...22).contains(pcr) else {
        return .fail("extend:locality", "locality-pcr-extended")
      }
      // A PCR's authorization value is empty (Part 3 section 22.1).
      let secret = Self.match(session.password, [])
      guard secret != .wrong else { return .fail("extend:password", "pcr-extended-with-password") }
      let parameters = Array(command[session.end...])
      guard let count = tpmField(parameters, 0, 4) else { return .fail("extend:malformed") }
      if count == 0, parameters.count == 4 {
        return TpmExpectation(must: .either, label: "extend:nothing")
      }
      guard count == 1, parameters.count == 38,
        tpmField(parameters, 4, 2) == UInt64(TpmCode.sha256)
      else { return .fail("extend:digests") }
      return TpmExpectation(
        must: secret == .exact ? .succeed : .either, label: "extend",
        effect: .extend(Int(pcr), Array(parameters[6...])))
    case TpmCode.pcrRead:
      guard !sessions, let count = tpmField(command, 10, 4) else {
        return .fail("pcr-read:malformed")
      }
      if count == 0, command.count == 14 {
        return TpmExpectation(must: .either, label: "pcr-read:nothing", body: .unchecked)
      }
      // One bank, and a selection of exactly the three bytes 24 PCRs take
      // (Part 2 section 10.6.2, PCR_SELECT_MIN and PCR_SELECT_MAX).
      guard count == 1, command.count == 20, tpmField(command, 14, 2) == UInt64(TpmCode.sha256),
        command[16] == 3
      else { return .fail("pcr-read:selection") }
      var selected: [Int] = []
      for pcr in 0..<24 where command[17 + pcr / 8] & (1 << UInt8(pcr % 8)) != 0 {
        selected.append(pcr)
      }
      return TpmExpectation(
        must: .succeed, label: selected.count > 8 ? "pcr-read:many" : "pcr-read",
        body: .pcrs(selected))
    case TpmCode.getRandom:
      guard !sessions, command.count == 12, let count = tpmField(command, 10, 2) else {
        return .fail("random:malformed")
      }
      if count != 0, entropyFaulty { return .fail("random:no-entropy", "random-without-entropy") }
      return TpmExpectation(
        must: .succeed, label: count == 0 ? "random:none" : "random", body: .random(Int(count)))
    case TpmCode.getCapability:
      guard !sessions, command.count == 22, let capability = tpmField(command, 10, 4),
        let property = tpmField(command, 14, 4), let count = tpmField(command, 18, 4)
      else { return .fail("capability:malformed") }
      guard [0, 2, 5, 6].contains(capability) else {
        return TpmExpectation(must: .either, label: "capability:other", body: .unchecked)
      }
      return TpmExpectation(
        must: count > UInt64(Int32.max) ? .either : .succeed, label: "capability:\(capability)",
        body: .capability(UInt32(capability), UInt32(property), UInt32(count)))
    case TpmCode.nvReadPublic:
      guard !sessions, command.count == 14 else { return .fail("nv-public:malformed") }
      guard let slot = slot(tpmField(command, 10, 4)) else { return .fail("nv-public:no-index") }
      return TpmExpectation(
        must: .succeed, label: "nv-public", body: .exact(indexes[slot].readPublic))
    case TpmCode.nvRead:
      guard sessions, let authority = tpmField(command, 10, 4),
        let session = Self.password(command, at: 18)
      else { return .fail("nv-read:malformed") }
      guard let slot = slot(tpmField(command, 14, 4)) else { return .fail("nv-read:no-index") }
      let index = indexes[slot]
      let secret = authorized(index, authority: authority, password: session.password, write: false)
      guard secret != .wrong else { return .fail("nv-read:unauthorized", "nv-read-unauthorized") }
      guard command.count == session.end + 4, let size = tpmField(command, session.end, 2),
        let offset = tpmField(command, session.end + 2, 2)
      else { return .fail("nv-read:malformed") }
      // Part 3 section 31.13: a read-locked index and one never written
      // are not read; the range lies inside the index and the size inside
      // the buffer the TPM states.
      guard !index.has(TpmIndexModel.readLocked) else {
        return .fail("nv-read:locked", "locked-index-read")
      }
      guard index.has(TpmIndexModel.written) else {
        return .fail("nv-read:unwritten", "unwritten-index-read")
      }
      guard offset + size <= UInt64(index.data.count) else {
        return .fail("nv-read:range", "nv-range-exceeded")
      }
      guard size <= UInt64(nvBufferMaximum) else {
        return .fail("nv-read:buffer", "nv-buffer-limit-exceeded")
      }
      var body = TpmWriter()
      body.u16(UInt16(size))
      body.append(Array(index.data[Int(offset)..<Int(offset + size)]))
      return TpmExpectation(
        must: size == 0 || secret == .padded ? .either : .succeed,
        label: size == 0 ? "nv-read:nothing" : "nv-read", body: .exact(body.bytes))
    case TpmCode.nvWrite:
      guard sessions, let authority = tpmField(command, 10, 4),
        let session = Self.password(command, at: 18)
      else { return .fail("nv-write:malformed") }
      guard let slot = slot(tpmField(command, 14, 4)) else { return .fail("nv-write:no-index") }
      let index = indexes[slot]
      let secret = authorized(index, authority: authority, password: session.password, write: true)
      guard secret != .wrong else { return .fail("nv-write:unauthorized", "nv-write-unauthorized") }
      guard let size = tpmField(command, session.end, 2),
        command.count == session.end + 4 + Int(size),
        let offset = tpmField(command, session.end + 2 + Int(size), 2)
      else { return .fail("nv-write:malformed") }
      // Part 3 section 31.7: not a counter, not write-locked, inside the
      // index and the stated buffer, and the whole index under WRITEALL.
      guard !index.isCounter else { return .fail("nv-write:counter", "nv-write-rule-broken") }
      guard !index.has(TpmIndexModel.writeLocked) else {
        return .fail("nv-write:locked", "locked-index-written")
      }
      guard offset + size <= UInt64(index.data.count) else {
        return .fail("nv-write:range", "nv-range-exceeded")
      }
      guard size <= UInt64(nvBufferMaximum) else {
        return .fail("nv-write:buffer", "nv-buffer-limit-exceeded")
      }
      guard !index.has(TpmIndexModel.writeAll) || Int(size) == index.data.count else {
        return .fail("nv-write:part", "nv-write-rule-broken")
      }
      let data = Array(command[(session.end + 2)..<(session.end + 2 + Int(size))])
      return TpmExpectation(
        must: size == 0 || secret == .padded ? .either : .succeed,
        label: size == 0 ? "nv-write:nothing" : "nv-write",
        effect: .write(slot, Int(offset), data))
    case TpmCode.nvIncrement:
      guard sessions, let authority = tpmField(command, 10, 4),
        let session = Self.password(command, at: 18), session.end == command.count
      else { return .fail("nv-increment:malformed") }
      guard let slot = slot(tpmField(command, 14, 4)) else {
        return .fail("nv-increment:no-index")
      }
      let index = indexes[slot]
      let secret = authorized(index, authority: authority, password: session.password, write: true)
      guard secret != .wrong else {
        return .fail("nv-increment:unauthorized", "nv-write-unauthorized")
      }
      guard index.isCounter else {
        return .fail("nv-increment:ordinary", "nv-write-rule-broken")
      }
      guard !index.has(TpmIndexModel.writeLocked) else {
        return .fail("nv-increment:locked", "locked-index-written")
      }
      return TpmExpectation(
        must: secret == .exact ? .succeed : .either, label: "nv-increment",
        effect: .increment(slot))
    default:
      return .fail("unsupported", "unsupported-command-performed")
    }
  }

  // MARK: Judging

  private static let sessionCodes: Set<UInt32> = [
    TpmCode.pcrExtend, TpmCode.nvRead, TpmCode.nvWrite, TpmCode.nvIncrement,
  ]

  /// Judges the response to one command and takes over what it did.
  mutating func judge(
    _ command: [UInt8], _ response: [UInt8], entropy: TpmEntropyUse,
    probe: ([UInt8]) -> [UInt8], _ evaluation: inout FuzzEvaluation
  ) {
    let expectation = expect(command, entropyFaulty: entropy.faulty)
    guard let reply = TpmReply(response), response.count <= 4096 else {
      evaluation.fail("response-malformed")
      return
    }
    let code = UInt32(tpmField(command, 6, 4) ?? 0)
    guard reply.code == 0 else {
      evaluation.edge("\(expectation.label):refused:\(reply.code)")
      evaluation.require(expectation.must != .succeed, "sound-command-refused")
      if expectation.label != "header", phase == .started {
        // Decision VM-023: what the profile leaves out is refused as
        // TPM_RC_COMMAND_CODE, and nothing it lists is.
        if expectation.label == "unsupported" {
          evaluation.require(reply.code == 0x143, "unsupported-command-other-error")
        } else if let advertised, advertised.contains(code) {
          evaluation.require(reply.code != 0x143, "advertised-command-missing")
        }
      }
      // A refused command asks the host for nothing.
      evaluation.require(
        entropy.requests.isEmpty || code == TpmCode.getRandom, "entropy-taken-without-cause")
      return
    }
    evaluation.edge("\(expectation.label):done")
    if expectation.must == .fail {
      evaluation.fail(expectation.broken)
    } else {
      if let advertised { evaluation.require(advertised.contains(code), "unadvertised-command-performed") }
      evaluation.require(
        reply.tag == (Self.sessionCodes.contains(code) ? 0x8002 : 0x8001), "success-tag-differs")
      check(expectation.body, reply.parameters, entropy: entropy, probe: probe, &evaluation)
    }
    if code != TpmCode.getRandom {
      evaluation.require(entropy.requests.isEmpty, "entropy-taken-without-cause")
    }
    apply(expectation.effect)
  }

  private mutating func apply(_ effect: TpmEffect) {
    switch effect {
    case .none: break
    case .startup(let resume):
      if resume { pcrs = saved ?? pcrs } else { pcrs = Self.resetPcrs() }
      phase = .started
      updateCounter = nil
    case .shutdown(let save):
      saved = save ? pcrs : nil
      phase = .stopped
    case .extend(let pcr, let digest):
      pcrs[pcr] = ReferenceSHA256.hash(pcrs[pcr] + digest)
      if let known = updateCounter { updateCounter = known &+ 1 }
    case .write(let slot, let offset, let data):
      indexes[slot].data.replaceSubrange(offset..<(offset + data.count), with: data)
      indexes[slot].attributes |= TpmIndexModel.written
    case .increment(let slot):
      var value = tpmField(indexes[slot].data, 0, 8) ?? 0
      value &+= 1
      indexes[slot].data = (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * (7 - $0))) }
      indexes[slot].attributes |= TpmIndexModel.written
    }
  }

  private mutating func check(
    _ body: TpmBody, _ parameters: [UInt8], entropy: TpmEntropyUse,
    probe: ([UInt8]) -> [UInt8], _ evaluation: inout FuzzEvaluation
  ) {
    switch body {
    case .unchecked: break
    case .exact(let expected):
      evaluation.require(parameters == expected, "response-differs")
    case .pcrs(let selected):
      guard let read = Self.pcrValues(parameters) else {
        evaluation.fail("pcr-read-malformed")
        return
      }
      // Part 3 section 22.4: a TPML_DIGEST holds eight digests, so the TPM
      // returns the first eight selected and says which in the selection
      // it sends back.
      if read.pcrs.count > 8 {
        evaluation.fail("pcr-read-beyond-digest-list")
        evaluation.require(read.pcrs == selected, "pcr-read-selection-differs")
      } else {
        evaluation.require(read.pcrs == Array(selected.prefix(8)), "pcr-read-selection-differs")
      }
      for (pcr, value) in zip(read.pcrs, read.values) {
        evaluation.require(value == pcrs[pcr], "pcr-value-differs")
      }
      if let known = updateCounter {
        evaluation.require(read.counter == known, "pcr-counter-differs")
      }
      updateCounter = read.counter
    case .random(let requested):
      guard let size = tpmField(parameters, 0, 2), parameters.count == 2 + Int(size) else {
        evaluation.fail("response-differs")
        return
      }
      // Part 3 section 16.1: no more than was asked and no more than a
      // TPM2B_DIGEST of this TPM holds.
      evaluation.require(Int(size) <= requested, "random-longer-than-asked")
      if Int(size) > maximumDigest {
        evaluation.fail("random-beyond-digest")
      } else {
        evaluation.require(Int(size) == min(requested, maximumDigest), "random-short")
      }
      evaluation.require(
        Array(parameters[2...]) == entropy.bytes
          && entropy.requests == (size == 0 ? [] : [Int(size)]), "random-not-from-entropy")
    case .capability(let capability, let property, let count):
      guard let list = Self.capabilityList(parameters, capability), list.capability == capability
      else {
        evaluation.fail("capability-malformed")
        return
      }
      evaluation.require(UInt64(list.keys.count) <= UInt64(count), "capability-beyond-count")
      if capability != 5 {
        let floor = capability == 2 ? property & 0xffff : property
        var ordered = list.keys.allSatisfy { $0 >= floor }
        for index in list.keys.indices.dropFirst() where list.keys[index - 1] >= list.keys[index] {
          ordered = false
        }
        evaluation.require(ordered, "capability-unordered")
      }
      // moreData says exactly whether asking on from the last entry gives
      // another (Part 3 section 30.2).
      var next: UInt32? = property
      if let last = list.keys.last { next = capability == 5 || last == .max ? nil : last + 1 }
      var more = false
      if let next, let reply = TpmReply(probe(TpmCommand.capability(capability, next, 1).bytes)),
        reply.code == 0, let further = Self.capabilityList(reply.parameters, capability)
      {
        more = !further.keys.isEmpty
      }
      evaluation.require((list.more == 1) == more, "capability-more-data-differs")
    }
  }

  struct CapabilityList {
    var more: UInt8
    var capability: UInt32
    /// Algorithm, command index, PCR bank or property of each entry.
    var keys: [UInt32] = []
    var values: [UInt32] = []
  }

  /// TPMS_CAPABILITY_DATA after the moreData byte (Part 2 section 10.10):
  /// algorithm properties, command attributes, PCR selections or tagged
  /// properties.
  static func capabilityList(_ parameters: [UInt8], _ capability: UInt32) -> CapabilityList? {
    guard let more = parameters.first, more <= 1, let echo = tpmField(parameters, 1, 4),
      let count = tpmField(parameters, 5, 4), count <= 4096
    else { return nil }
    var list = CapabilityList(more: more, capability: UInt32(echo))
    var at = 9
    for _ in 0..<count {
      switch capability {
      case 0:
        guard let key = tpmField(parameters, at, 2), let value = tpmField(parameters, at + 2, 4)
        else { return nil }
        list.keys.append(UInt32(key))
        list.values.append(UInt32(value))
        at += 6
      case 2:
        guard let value = tpmField(parameters, at, 4) else { return nil }
        list.keys.append(UInt32(value & 0xffff))
        list.values.append(UInt32(value))
        at += 4
      case 5:
        guard let key = tpmField(parameters, at, 2), let size = tpmField(parameters, at + 2, 1),
          at + 3 + Int(size) <= parameters.count
        else { return nil }
        list.keys.append(UInt32(key))
        list.values.append(UInt32(size))
        at += 3 + Int(size)
      default:
        guard let key = tpmField(parameters, at, 4), let value = tpmField(parameters, at + 4, 4)
        else { return nil }
        list.keys.append(UInt32(key))
        list.values.append(UInt32(value))
        at += 8
      }
    }
    return at == parameters.count ? list : nil
  }

  /// The response of TPM2_PCR_Read: the update counter, the selection of
  /// one SHA-256 bank that was read, and one digest for each PCR in it.
  static func pcrValues(_ parameters: [UInt8]) -> (counter: UInt32, pcrs: [Int], values: [[UInt8]])? {
    guard parameters.count >= 18, let counter = tpmField(parameters, 0, 4),
      tpmField(parameters, 4, 4) == 1, tpmField(parameters, 8, 2) == UInt64(TpmCode.sha256),
      parameters[10] == 3, let count = tpmField(parameters, 14, 4),
      parameters.count == 18 + 34 * Int(min(count, 64))
    else { return nil }
    var pcrs: [Int] = []
    for pcr in 0..<24 where parameters[11 + pcr / 8] & (1 << UInt8(pcr % 8)) != 0 {
      pcrs.append(pcr)
    }
    guard pcrs.count == Int(count) else { return nil }
    var values: [[UInt8]] = []
    for index in 0..<pcrs.count {
      let at = 18 + 34 * index
      guard tpmField(parameters, at, 2) == 32 else { return nil }
      values.append(Array(parameters[(at + 2)..<(at + 34)]))
    }
    return (UInt32(counter), pcrs, values)
  }

  // MARK: Audit

  /// Reads the whole state a guest can see from a copy of the device and
  /// holds it to the model: every PCR, the update counter, every index's
  /// public area and Name, and the data of every index that can be read.
  mutating func audit(_ probe: ([UInt8]) -> [UInt8], _ evaluation: inout FuzzEvaluation) {
    guard phase == .started else { return }
    for group in 0..<3 {
      var select: [UInt8] = [0, 0, 0]
      select[group] = 0xff
      guard let reply = TpmReply(probe(TpmCommand.pcrRead(select).bytes)), reply.code == 0,
        let read = Self.pcrValues(reply.parameters), read.pcrs == Array((group * 8)..<(group * 8 + 8))
      else {
        evaluation.fail("pcr-state-differs")
        continue
      }
      evaluation.require(read.values == Array(pcrs[(group * 8)..<(group * 8 + 8)]), "pcr-state-differs")
      if let known = updateCounter {
        evaluation.require(read.counter == known, "pcr-counter-differs")
      }
      updateCounter = read.counter
    }
    for index in indexes {
      let reply = TpmReply(probe(TpmCommand.nvReadPublic(index.handle).bytes))
      evaluation.require(
        reply?.code == 0 && reply?.parameters == index.readPublic, "nv-public-differs")
      guard index.has(TpmIndexModel.written), !index.has(TpmIndexModel.readLocked) else { continue }
      let authority: UInt32
      let password: [UInt8]
      if index.has(TpmIndexModel.authRead) {
        (authority, password) = (index.handle, index.authorization)
      } else if index.has(TpmIndexModel.ppRead) {
        (authority, password) = (TpmCode.platform, platformAuthorization)
      } else {
        continue
      }
      var data: [UInt8] = []
      var sound = true
      while data.count < index.data.count, sound {
        let size = min(index.data.count - data.count, min(nvBufferMaximum, 1024))
        let command = TpmCommand.nvRead(
          index.handle, authority: authority, password: password, size: UInt16(size),
          offset: UInt16(data.count))
        guard let reply = TpmReply(probe(command.bytes)), reply.code == 0,
          reply.parameters.count == 2 + size
        else {
          sound = false
          break
        }
        data += reply.parameters[2...]
      }
      evaluation.require(sound && data == index.data, "nv-state-differs")
    }
  }
}
