import FuzzCore
import Synchronization
import TarwinIPC

/// Malformed-input harness for rings whose other side is hostile (Tarwin
/// section 10.3 and Appendix A.4). The kernel end of a ring shares its
/// header, cursors and records with a process that may write any of them at
/// any moment. The script interleaves kernel steps with such writes.
///
/// Input layout: byte 0 picks the ring (request ring read by the kernel,
/// completion ring written by it, a port's submission drain, or a single
/// submission record), byte 1 the record size, then two header overrides
/// applied before the kernel attaches, then the script: one byte of
/// operation and four of argument per step.
///
/// The oracle keeps its own account of the ring from the format text: the
/// kernel's position, the last peer position it accepted, and whether the
/// peer has been caught. It also snapshots the whole mapping around every
/// kernel step, so a write outside the kernel's own cursor, idle word and
/// record slot is seen wherever it lands.
public enum RingPeerFuzz: FuzzTarget {
  public static let name = "ring-peer"
  public static let surface = "ring-hostile-peer"
  public static let maximumInputBytes = 12 + 5 * 80
  public static let failureVocabulary = [
    "attached-to-bad-header", "fresh-ring-refused", "step-differs-from-format",
    "transferred-after-invalid-peer", "record-differs-from-slot", "wrote-outside-own-words",
    "cursor-word-differs", "notify-differs-from-idle", "drain-over-budget",
    "drain-capture-differs", "refused-record-changed", "frame-not-canonical",
  ]

  static let guardWords = 16
  static let mappingWords = (4096 + 2 * 64 * 128) / 4
  static let guardValue: UInt32 = 0xa5a5_5a5a

  static func script(_ kind: UInt8, wide: Bool = false, header: [(UInt8, UInt32)] = [], _ steps: [(UInt8, UInt32)])
    -> [UInt8]
  {
    var writer = FuzzWriter()
    writer.u8(kind)
    writer.u8(wide ? 1 : 0)
    for index in 0..<2 {
      writer.u8(index < header.count ? header[index].0 : 0xff)
      writer.u32(index < header.count ? header[index].1 : 0)
    }
    for step in steps {
      writer.u8(step.0)
      writer.u32(step.1)
    }
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Reader: nothing published, then three records published and read.
    out.append(script(0, [(3, 0), (2, 0x11), (0, 3 << 2), (3, 0), (3, 0), (3, 0), (3, 0)]))
    out.append(script(0, wide: true, [(2, 0x21), (0, 2 << 2), (3, 0), (3, 0), (3, 0)]))
    // Reader: cursor runs backwards, jumps past the ring, is rewritten raw.
    out.append(script(0, [(0, 3 << 2), (3, 0), (0, 2), (3, 0), (0, 5 << 2), (3, 0)]))
    out.append(script(0, [(0, 70 << 2), (3, 0), (3, 0)]))
    out.append(script(0, [(0, 0xffff_ff01), (3, 0)]))
    out.append(script(0, [(0, 64 << 2), (3, 0), (1, 32 | 0x77 << 16), (1, 2 | 9 << 16), (3, 0)]))
    // Writer: fill the ring, peer consumes, peer claims more than produced.
    out.append(script(1, (0..<66).map { _ in (3, 0x31) } + [(0, 2 << 2), (3, 0x32)]))
    out.append(script(1, [(3, 1), (3, 2), (0, 2 << 2), (3, 3), (0, 9 << 2), (3, 4), (3, 5)]))
    out.append(script(1, wide: true, [(3, 1), (1, 144 | 1 << 16), (3, 2), (0, 1 << 2), (3, 3)]))
    // Drain: budget, a full queue behind it, a refused record rewritten.
    out.append(script(2, [(2, 0x41), (2, 0x42 | 1 << 8), (0, 5 << 2), (4, 3 | 7 << 8), (4, 70 | 7 << 8)]))
    out.append(script(2, [(2, 0x41), (0, 2 << 2), (4, 9 | 0 << 8), (2, 0x99), (4, 9 | 7 << 8)]))
    out.append(script(2, [(0, 2), (4, 4 | 7 << 8)]))
    out.append(script(2, wide: true, [(4, 4)]))
    // Attach: each header word wrong, then a used ring.
    for (word, value) in [(0, 0x474e_5255), (1, 2), (1, 0x1_0001), (2, 48), (2, 0x2_0000), (3, 96), (16, 1), (32, 1)]
      as [(UInt8, UInt32)]
    {
      out.append(script(0, header: [(word, value)], [(3, 0)]))
    }
    out.append(script(1, header: [(80, 4)], [(3, 0)]))
    out.append(script(0, header: [(2, 128)], [(0, 100 << 2), (3, 0)]))
    // A submission record, well formed and not.
    let frame = PortSubmissionFrame(
      key: 9, opcode: 0x0100_0001, object: 0x0d00_0000_0010_0001, deadline: .max, argument0: 1,
      argument1: 2, argument2: 3, argument3: 4)
    var writer = FuzzWriter()
    writer.u8(3)
    writer.u8(0)
    let record = frame.record()
    for index in 0..<16 { writer.u32(record.words[index]) }
    out.append(writer.bytes)
    out.append([3, 0] + [UInt8](repeating: 0xff, count: 64))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let kind = reader.u8() % 4
    let wide = reader.u8() & 1 != 0
    if kind == 3 { return frame(&reader) }
    return ring(&reader, kind: kind, stride: wide ? 128 : 64)
  }

  static func frame(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var record = RingRecord()
    for index in 0..<16 { record.words[index] = reader.u32() }
    guard let frame = PortSubmissionFrame(record: record) else {
      return FuzzEvaluation(outcome: "frame-refused")
    }
    var result = FuzzEvaluation(outcome: "frame-accepted")
    let again = frame.record()
    var same = true
    for index in 0..<32 where again.words[index] != record.words[index] { same = false }
    result.require(same, "frame-not-canonical")
    result.edge("frame:namespace:\(min(PortSubmissionOpcode.namespace(frame.opcode), 8))")
    return result
  }

  /// The harness's own account of one kernel end.
  struct Account {
    var position: UInt32 = 0
    var lastPeer: UInt32 = 0
    var caught = false
  }
  enum Expected: Equatable { case transfer, wait, invalid }

  static func ring(_ reader: inout FuzzBytes, kind: UInt8, stride: UInt32) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ring")
    let total = mappingWords + 2 * guardWords
    let raw = UnsafeMutableRawPointer.allocate(byteCount: total * 4, alignment: 4096)
    defer { raw.deallocate() }
    let all = raw.bindMemory(to: Atomic<UInt32>.self, capacity: total)
    for index in 0..<total { (all + index).initialize(to: Atomic(guardValue)) }
    // The mapping sits between two guard runs, still on a 64-byte boundary.
    let cells = UnsafeBufferPointer(start: UnsafePointer(all + guardWords), count: mappingWords)
    for index in 0..<mappingWords { cells[index].store(0, ordering: .relaxed) }
    func word(_ index: Int) -> UInt32 { all[index].load(ordering: .relaxed) }
    func image() -> [UInt32] { (0..<total).map { word($0) } }

    // Appendix A.4 header: magic "TRNG", version 1 with no flags, a
    // power-of-two record count, 64- or 128-byte records from byte 4096,
    // request control at byte 64 and completion control at byte 320.
    let count: UInt32 = 64
    cells[0].store(0x474e_5254, ordering: .relaxed)
    cells[1].store(1, ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(stride, ordering: .relaxed)
    var headerTouched = false
    for _ in 0..<2 {
      let index = Int(reader.u8())
      let value = reader.u32()
      if index < 160 {
        cells[index].store(value, ordering: .relaxed)
        headerTouched = true
      }
    }
    let completion = kind == 1
    let seenCount = cells[2].load(ordering: .relaxed)
    let seenStride = cells[3].load(ordering: .relaxed)
    let control = completion ? 80 : 16
    let headerSound =
      cells[0].load(ordering: .relaxed) == 0x474e_5254 && cells[1].load(ordering: .relaxed) == 1
      && seenCount >= 64 && seenCount <= 65536 && seenCount & (seenCount &- 1) == 0
      && (seenStride == 64 || seenStride == 128)
      && 4096 + 2 * UInt64(seenCount) * UInt64(seenStride) <= UInt64(mappingWords) * 4
      && (0..<4).allSatisfy { cells[control + 16 * $0].load(ordering: .relaxed) == 0 }
      && (kind != 2 || seenStride == 64)

    var endpoint: RingEndpoint?
    var drain: PortSubmissions?
    if kind == 2 {
      drain = PortSubmissions(fresh: cells)
    } else {
      endpoint = RingEndpoint(fresh: cells, completion: completion, producer: completion)
    }
    let attached = endpoint != nil || drain != nil
    result.require(!attached || headerSound, "attached-to-bad-header")
    result.require(attached || headerTouched || !headerSound, "fresh-ring-refused")
    guard attached else {
      result.outcome = "attach-refused"
      result.edge("outcome:attach-refused")
      return result
    }
    result.outcome = kind == 0 ? "reader" : kind == 1 ? "writer" : "drain"
    result.edge("outcome:" + result.outcome)

    let recordWords = Int(seenStride / 4)
    let ownCursor = guardWords + control + (completion ? 0 : 16)
    let peerCursor = guardWords + control + (completion ? 16 : 0)
    let ownIdle = ownCursor + 32
    let peerIdle = peerCursor + 32
    func slot(_ position: UInt32) -> Int {
      guardWords + 1024 + (completion ? Int(seenCount) * recordWords : 0)
        + Int(position & (seenCount - 1)) * recordWords
    }
    var account = Account()
    var held: [UInt32]?
    var tags = Set<String>()

    /// What the format says the kernel end does next, given the peer cursor.
    func next(_ account: inout Account) -> Expected {
      if account.caught { return .invalid }
      let seen = word(peerCursor)
      let sound =
        completion
        ? seen >= account.lastPeer && seen <= account.position
        : seen >= account.lastPeer && seen >= account.position && seen - account.position <= seenCount
      guard sound else {
        account.caught = true
        return .invalid
      }
      account.lastPeer = seen
      let room = completion ? account.position - seen < seenCount : seen > account.position
      return room ? .transfer : .wait
    }
    /// Everything outside the kernel's own words must be as it was.
    func checkWrites(_ before: [UInt32], slotAt: Int?, _ result: inout FuzzEvaluation) {
      let after = image()
      for index in 0..<total where after[index] != before[index] {
        let own = index == ownCursor || index == ownIdle
        let inSlot = slotAt.map { index >= $0 && index < $0 + recordWords } ?? false
        if !own && !inSlot { result.fail("wrote-outside-own-words") }
      }
      result.require(after[ownIdle] == before[ownIdle] || after[ownIdle] <= 1, "wrote-outside-own-words")
    }

    var steps = 0
    while !reader.exhausted && steps < 80 {
      steps += 1
      let op = reader.u8() % 5
      let argument = reader.u32()
      switch op {
      case 0:
        // The peer moves its cursor: forward from the kernel's position,
        // backwards, or to any value at all.
        let value: UInt32
        switch argument & 3 {
        case 0: value = account.position &+ (argument >> 2) % 80
        case 1: value = word(peerCursor) &+ (argument >> 2) % 80
        case 2: value = word(peerCursor) &- 1 &- (argument >> 2) % 4
        default: value = argument
        }
        all[peerCursor].store(value, ordering: .relaxed)
        tags.insert("peer-cursor:\(argument & 3)")
      case 1:
        // The peer scribbles on any header or control word, the kernel's
        // own cursor and idle words included.
        let index = Int(argument & 0x3ff)
        all[guardWords + index].store(argument >> 16, ordering: .relaxed)
        tags.insert(index < 4 ? "scribble:header" : index == ownCursor - guardWords ? "scribble:own-cursor" : "scribble:control")
      case 2:
        // The peer fills a record slot of the kernel's ring side.
        let at = slot(account.position &+ ((argument >> 8) & 3))
        for index in 0..<recordWords {
          all[at + index].store((argument & 0xff) &* 0x0101_0101 &+ UInt32(index), ordering: .relaxed)
        }
      case 3 where kind != 2:
        let expected = next(&account)
        let before = image()
        let peerWasIdle = before[peerIdle] != 0
        let at = slot(account.position)
        var record = RingRecord()
        let step: RingStep
        if completion {
          for index in 0..<recordWords { record.words[index] = argument &+ UInt32(index) &* 0x10001 }
          step = endpoint!.push(record)
        } else {
          step = endpoint!.pop(into: &record)
        }
        switch (step, expected) {
        case (.transferred(let notify), .transfer):
          account.position += 1
          result.require(notify == peerWasIdle, "notify-differs-from-idle")
          result.require(word(ownCursor) == account.position, "cursor-word-differs")
          for index in 0..<recordWords {
            let stored = completion ? word(at + index) : before[at + index]
            if record.words[index] != stored { result.fail("record-differs-from-slot") }
          }
          tags.insert("step:transferred")
        case (.wait, .wait): tags.insert("step:wait")
        case (.invalidPeer, .invalid): tags.insert("step:invalid-peer")
        case (.transferred, .invalid): result.fail("transferred-after-invalid-peer")
        default: result.fail("step-differs-from-format")
        }
        checkWrites(before, slotAt: completion && expected == .transfer ? at : nil, &result)
      case 4 where kind == 2:
        let budget = argument & 0xff
        let refuseAt = Int((argument >> 8) & 7)
        // The account of this drain: what is offered, in which order.
        var offered: [[UInt32]] = []
        var expectedCount: UInt32 = 0
        var expectedStop = SubmissionStop.budget
        var trial = account
        var trialHeld = held
        while expectedCount < min(budget, 64) {
          let expected = next(&trial)
          if expected != .transfer {
            expectedStop = expected == .wait ? .idle : .invalidPeer
            break
          }
          let at = slot(trial.position)
          let record = trialHeld ?? (0..<recordWords).map { word(at + $0) }
          offered.append(record)
          if refuseAt != 7 && offered.count - 1 == refuseAt {
            trialHeld = record
            expectedStop = .capacity
            break
          }
          trialHeld = nil
          trial.position += 1
          expectedCount += 1
        }
        let before = image()
        var captured: [[UInt32]] = []
        let batch = drain!.drain(budget: budget) { record in
          captured.append((0..<recordWords).map { record.words[$0] })
          return refuseAt == 7 || captured.count - 1 != refuseAt
        }
        result.require(batch.count <= min(budget, 64), "drain-over-budget")
        if held != nil, let first = captured.first, first != held! { result.fail("refused-record-changed") }
        result.require(captured == offered && batch.count == expectedCount, "drain-capture-differs")
        result.require(batch.stop == expectedStop, "step-differs-from-format")
        if expectedStop == .invalidPeer && batch.count > expectedCount {
          result.fail("transferred-after-invalid-peer")
        }
        account = trial
        held = trialHeld
        result.require(word(ownCursor) == account.position || expectedCount == 0, "cursor-word-differs")
        checkWrites(before, slotAt: nil, &result)
        tags.insert("drain:\(batch.stop):held:\(held != nil):some:\(batch.count != 0)")
      default:
        break
      }
    }
    for tag in tags { result.edge("\(result.outcome):\(tag)") }
    result.edge("\(result.outcome):stride:\(seenStride):position:\(min(account.position, 3)):caught:\(account.caught)")
    return result
  }
}
