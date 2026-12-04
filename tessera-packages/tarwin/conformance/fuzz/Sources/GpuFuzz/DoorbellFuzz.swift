import FuzzCore
import TarwinGPU

/// Malformed-input harness for the kernel's GPU doorbell grants (Tarwin.md
/// section 22.3 and the GPU row of section 34.1: doorbell attributes and
/// revocation). A doorbell mapping is write-only, uncached and never
/// executable, and a platform unable to enforce all three refuses the grant
/// instead of substituting a readable mapping.
///
/// An input is the shape of one aperture's designated-offset storage (sound
/// and unsound) and a script of enforcement decisions and grant attempts
/// against it. The oracle restates the rules independently: `decide` is a
/// total decision function, so the verdict is compared exactly, with
/// leniency only for which of several simultaneously broken rules a refusal
/// names; a grant reaches the platform's mapping hook only when every rule
/// passes, with exactly the grant's process, page, the aperture's page size
/// and the live epoch.
public enum GpuDoorbellFuzz: FuzzTarget {
  public static let name = "gpu-doorbells"
  public static let surface = "gpu-doorbell-validation"
  public static let maximumInputBytes = 2 + 4 * 48
  public static let failureVocabulary = [
    "decision-differs", "refusal-names-sound-rule", "pageset-sound-refused",
    "pageset-unsound-accepted", "pageset-membership-differs", "grant-differs",
    "hook-reached-against-rule", "hook-not-reached", "hook-arguments-differ",
    "grant-succeeded-after-hook-refusal",
  ]

  public static func seeds() -> [[UInt8]] { DoorbellSeeds.all() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let shape = bytes.u8()
    var result = FuzzEvaluation(outcome: "ran")

    // The aperture shape: a page size, an aperture size and up to five
    // designated offsets, with defects the input chooses.
    let pageBytes: UInt64 = [0x1000, 0x4000, 0x1000, 0x1_0000][Int(shape & 3)]
    let pagesInAperture: UInt64 = 4 + UInt64((shape >> 2) & 3)
    let apertureBytes = pageBytes * pagesInAperture
    let offsetCount = 1 + Int((shape >> 4) & 3)
    let defect = shape >> 6
    var offsets: [UInt64] = []
    for i in 0..<offsetCount {
      offsets.append(UInt64(i * 2) * pageBytes)
    }
    switch defect {
    case 1:
      // Misaligned: one offset off the page grid.
      if !offsets.isEmpty { offsets[offsets.count - 1] += pageBytes / 2 }
    case 2:
      // Out of the aperture.
      if !offsets.isEmpty { offsets[offsets.count - 1] = apertureBytes + pageBytes * 2 }
    case 3:
      // Not strictly ascending: two adjacent offsets equal where room allows.
      if offsets.count >= 2 { offsets[1] = offsets[0] }
    default:
      break
    }
    // Soundness is judged from the offsets themselves, not from the defect
    // the input asked for: a defect that does not apply (a duplicate pair in
    // a one-offset list) leaves the storage sound.
    var soundShape = !offsets.isEmpty
    var previousOffset: UInt64? = nil
    for offset in offsets {
      if offset % pageBytes != 0 || offset > apertureBytes - pageBytes { soundShape = false }
      if let last = previousOffset, last >= offset { soundShape = false }
      previousOffset = offset
    }
    // Stable storage for the evaluation: the shaped list and, separately, a
    // reference list that is always sound, so grant and membership probes
    // run against sound storage whatever defect the shape carries.
    let reference = (0..<offsetCount).map { UInt64($0) * pageBytes }
    let backing = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: offsetCount * 2 + 1)
    backing.initialize(repeating: 0)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }
    for (i, offset) in offsets.enumerated() { backing[i] = offset }
    for (i, offset) in reference.enumerated() { backing[offsetCount + i] = offset }
    let shapedStorage = UnsafeBufferPointer(start: backing.baseAddress, count: offsetCount)
    let referenceStorage = UnsafeBufferPointer(
      start: backing.baseAddress.map { $0 + offsetCount }, count: offsetCount)

    let built = DoorbellPageSet(
      storage: shapedStorage, apertureBytes: apertureBytes, pageBytes: pageBytes)
    if soundShape {
      result.require(built != nil, "pageset-sound-refused")
      result.edge("pageset:sound")
    } else {
      result.require(built == nil, "pageset-unsound-accepted")
      result.edge("pageset:unsound")
    }

    // Unsound construction shapes must also be refused: page sizes that are
    // not powers of two and an aperture smaller than one page.
    if shape & 3 == 0 {
      let bad = DoorbellPageSet(
        storage: referenceStorage, apertureBytes: apertureBytes, pageBytes: pageBytes * 3)
      result.require(bad == nil, "pageset-unsound-accepted")
      let short = DoorbellPageSet(
        storage: referenceStorage, apertureBytes: pageBytes / 2, pageBytes: pageBytes)
      result.require(short == nil, "pageset-unsound-accepted")
      result.edge("pageset:negative-construction")
    }

    guard let pageSet = DoorbellPageSet(
      storage: referenceStorage, apertureBytes: apertureBytes, pageBytes: pageBytes)
    else {
      result.fail("pageset-sound-refused")
      return result
    }
    let membershipOffsets = reference

    while bytes.remaining >= 4 {
      let op = bytes.u8()
      let a = bytes.u8()
      let b = bytes.u8()
      let c = bytes.u8()
      switch op % 3 {
      case 0:
        // An enforcement decision for facts and a backing the input chooses.
        let facts = DoorbellTranslationFacts(
          writeWithoutRead: a & 1 != 0, uncached: a & 2 != 0, neverExecutable: a & 4 != 0)
        let backing: DoorbellBacking =
          b & 1 == 0
          ? .memoryMapped
          : .trapped(loadsFault: b & 2 != 0, fetchesFault: b & 4 != 0)
        let decision = DoorbellEnforcement.decide(translation: facts, backing: backing)
        result.edge("decide:facts-\(a & 7)-backing-\(b & 7)")
        // The oracle: every one of the three attributes must hold, loads kept
        // out by the leaf or by a device model that faults both.
        var soundRules: [String] = []
        if !facts.uncached { soundRules.append("cached") }
        if !facts.neverExecutable { soundRules.append("executable") }
        var expectedGrant = false
        var expectedMechanism: UInt8 = 0  // 0 refused, 1 translation, 2 device model
        if facts.uncached && facts.neverExecutable {
          if facts.writeWithoutRead {
            expectedGrant = true
            expectedMechanism = 1
          } else {
            switch backing {
            case .memoryMapped:
              soundRules.append("readable")
            case .trapped(let loadsFault, let fetchesFault):
              if !loadsFault { soundRules.append("readable") }
              if !fetchesFault { soundRules.append("executable") }
              if loadsFault && fetchesFault {
                expectedGrant = true
                expectedMechanism = 2
              }
            }
          }
        }
        switch decision {
        case .translation:
          result.require(expectedGrant && expectedMechanism == 1, "decision-differs")
        case .deviceModel:
          result.require(expectedGrant && expectedMechanism == 2, "decision-differs")
        case .refused(let refusal):
          result.require(!expectedGrant, "decision-differs")
          // With several rules broken at once which one is named is open,
          // but it must be one that is broken.
          let named: String
          switch refusal {
          case .readable: named = "readable"
          case .cached: named = "cached"
          case .executable: named = "executable"
          }
          result.require(soundRules.contains(named), "refusal-names-sound-rule")
        }
        result.edge(decision.granted ? "decision:granted" : "decision:refused")

      case 1:
        // A grant attempt against the page set.
        let liveEpoch: UInt64 = 9
        let page: UInt64
        switch a % 6 {
        case 0, 1:
          // A designated offset exactly.
          page = reference.isEmpty ? 0 : reference[Int(b) % reference.count]
        case 2:
          // Off the grid within the aperture.
          page = UInt64(b) * pageBytes / 4
        case 3:
          // Past the end of the aperture.
          page = apertureBytes + UInt64(b) * pageBytes
        case 4:
          // A designated offset nudged by one byte.
          page = (reference.isEmpty ? 0 : reference[Int(b) % reference.count]) &+ 1
        default:
          page = UInt64(b) << 12 | UInt64(c) << 32
        }
        let process: UInt64 = a & 0x40 != 0 ? 0 : 77
        let epoch: UInt64 = [liveEpoch, 0, liveEpoch &+ 1, liveEpoch][Int(c & 3)]
        // The enforcement input selects a decision the caller supplies:
        // granted by translation, granted by device model or one of the
        // refusals, whatever the facts would decide — the grant path must
        // trust the decision it is handed, which the script varies.
        let enforcement: DoorbellEnforcement
        switch b % 5 {
        case 0: enforcement = .translation
        case 1: enforcement = .deviceModel
        case 2: enforcement = .refused(.readable)
        case 3: enforcement = .refused(.cached)
        default: enforcement = .refused(.executable)
        }
        let hookAnswers = c & 0x80 == 0
        var hookCalls: [(process: UInt64, page: UInt64, bytes: UInt64, epoch: UInt64)] = []
        let granted = grantDoorbell(
          pageSet, DoorbellGrant(process: process, page: page, slotEpoch: epoch), liveEpoch,
          enforcement: enforcement
        ) { p, pg, bytes, epoch in
          hookCalls.append((p, pg, bytes, epoch))
          return hookAnswers
        }
        let designated = reference.contains(page)
        let sound =
          enforcement.granted && epoch == liveEpoch && process != 0 && designated
        result.edge(designated ? "grant:designated" : "grant:not-designated")
        result.edge(enforcement.granted ? "grant:enforcement-ok" : "grant:enforcement-refused")
        // The hook is reached exactly when every rule passes, and then the
        // grant is the hook's answer.
        if sound {
          result.require(!hookCalls.isEmpty, "hook-not-reached")
          result.require(granted == hookAnswers, "grant-differs")
          if !hookAnswers { result.edge("grant:hook-refused") }
        } else {
          result.require(hookCalls.isEmpty, "hook-reached-against-rule")
          result.require(!granted, "grant-differs")
        }
        for call in hookCalls {
          result.require(
            call.process == process && call.page == page && call.bytes == pageBytes
              && call.epoch == liveEpoch,
            "hook-arguments-differ")
        }
        if !hookAnswers && !hookCalls.isEmpty {
          result.require(!granted, "grant-succeeded-after-hook-refusal")
        }

      default:
        // Membership probes against the page set.
        let probe: UInt64
        switch a % 4 {
        case 0:
          probe = reference.isEmpty ? 0 : reference[Int(b) % reference.count]
        case 1:
          probe = UInt64(b) * pageBytes
        case 2:
          probe = UInt64(b) * pageBytes + pageBytes / 2
        default:
          probe = apertureBytes &- UInt64(b)
        }
        let answer = pageSet.contains(probe)
        result.require(answer == reference.contains(probe), "pageset-membership-differs")
        result.edge(answer ? "membership:hit" : "membership:miss")
      }
    }
    _ = membershipOffsets
    return result
  }
}

/// Starting inputs for `GpuDoorbellFuzz`.
enum DoorbellSeeds {
  private static func op(_ op: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8) -> [UInt8] {
    [op, a, b, c]
  }

  static func all() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    // Every enforcement fact pattern against both backings.
    var facts: [UInt8] = []
    for pattern: UInt8 in [0, 1, 2, 3, 4, 5, 6, 7] {
      for backing: UInt8 in [0, 1, 3, 7, 5] {
        facts.append(contentsOf: op(0, pattern, backing, 0))
      }
    }
    seeds.append([0] + facts)
    // Grants: designated and undesignated pages, epochs and processes wrong
    // in every way, each enforcement, hook refusing.
    seeds.append(
      [0]
        + op(1, 0, 0, 0) + op(1, 1, 0, 0) + op(1, 2, 0, 0) + op(1, 3, 0, 0) + op(1, 4, 0, 0)
        + op(1, 0, 1, 1) + op(1, 0, 2, 2) + op(1, 0x40, 0, 0) + op(1, 0, 3, 0)
        + op(1, 0, 4, 0) + op(1, 0, 0, 0x80) + op(1, 1, 1, 0x81))
    // Membership probes.
    seeds.append(
      [0]
        + op(2, 0, 0, 0) + op(2, 1, 1, 0) + op(2, 2, 2, 0) + op(2, 3, 0, 0) + op(2, 0, 1, 0))
    // Unsound shapes: misaligned, outside the aperture, duplicated.
    seeds.append([64] + op(1, 0, 0, 0) + op(2, 0, 0, 0))
    seeds.append([128] + op(1, 0, 0, 0))
    seeds.append([192 | 16] + op(1, 0, 0, 0) + op(2, 0, 1, 0))
    return seeds
  }
}
