import FuzzCore
import TarwinPanic

/// Malformed-input harness for panics, watchdogs and recovery (Tarwin
/// section 30, with the panic record inputs of section 28.4).
///
/// Byte 0 picks the surface:
///
///   0  the canonical bytes of a panic cause, damaged or with the checksum
///      repaired so that the fields behind it are reached
///   1  a backtrace over a corrupted frame chain on one or two stacks
///   2  the per-CPU capture area, driven with CPU numbers and offsets
///      outside its geometry and with CPUs sealed while they write
///   3  a firmware watchdog action table, then the register accesses the
///      accepted table makes the kernel perform
///   4  a recovery session offered boot sets, credentials and erase steps
///   5  the panic sequence on a machine whose CPUs, clock and panic path fail
public enum PanicFuzz: FuzzTarget {
  public static let name = "panic"
  public static let surface = "panic-watchdog-recovery"
  public static let maximumInputBytes = 320
  public static let failureVocabulary = [
    "accepted-damaged-cause", "cause-not-canonical", "cause-fields-differ", "valid-cause-refused",
    "read-outside-stack", "frame-count-differs", "frames-over-limit", "walk-unbounded",
    "crossed-back-to-first-stack", "frame-not-above-callee", "emitted-differs-from-record",
    "truncation-misreported", "area-adopted-bad-storage", "capture-step-differs",
    "capture-read-differs", "wrote-outside-area", "accepted-damaged-table",
    "accepted-disabled-watchdog", "instructions-over-storage", "wrote-outside-storage",
    "register-access-outside-table", "unusable-register-accessed", "write-outside-mask",
    "countdown-shorter-than-asked", "countdown-over-hardware-range",
    "refused-table-touched-registers", "watchdog-range-overflows", "watchdog-range-differs", "recovery-outside-recovery-set",
    "slot-reset-without-valid-boot-set", "slot-reset-during-erase", "repair-after-erase",
    "valid-boot-set-refused", "erase-without-confirmed-credential", "erase-steps-out-of-order", "export-during-erase",
    "kernel-dump-on-release-image", "stop-honored-without-panic", "panic-ran-unmasked",
    "panic-not-owned", "record-not-written-once", "machine-not-reset", "record-names-later-cause",
    "reset-before-record", "record-before-others-stopped", "sequence-run-by-parked-cpu",
    "forced-stop-of-wrong-cpu", "dump-on-release-image", "watchdog-serviced-twice",
    "panic-wait-unbounded", "late-cpu-changed-record", "cpu-accounting-differs",
    "second-panic-role-differs",
  ]

  public static func seeds() -> [[UInt8]] {
    causeSeeds() + backtraceSeeds() + captureSeeds() + watchdogSeeds() + recoverySeeds()
      + sequenceSeeds()
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 6 {
    case 0: return cause(&bytes)
    case 1: return backtrace(&bytes)
    case 2: return capture(&bytes)
    case 3: return watchdog(&bytes)
    case 4: return recovery(&bytes)
    default: return sequence(&bytes)
    }
  }

  // MARK: Panic cause bytes

  static func crc32(_ bytes: [UInt8], skipping skipped: Range<Int>) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for (index, byte) in bytes.enumerated() where !skipped.contains(index) {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 != 0 ? crc >> 1 ^ 0xedb8_8320 : crc >> 1 }
    }
    return ~crc
  }

  private static func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(8 * index) }
    return value
  }

  private static func built(_ kind: UInt8, _ cpu: UInt32, _ a: UInt64, _ b: UInt64, _ c: UInt64)
    -> PanicCause
  {
    switch kind % 10 {
    case 0: return .kernelFault(cpu: cpu, pc: a, address: b, syndrome: c)
    case 1: return .assertion(cpu: cpu, pc: a, site: b)
    case 2: return .tagCheck(cpu: cpu, pc: a, address: b, syndrome: c)
    case 3: return .criticalProcessExited(cpu: cpu, process: a, terminationReason: b)
    case 4: return .criticalServiceNotRestarted(cpu: cpu, service: a, attempts: b)
    case 5: return .criticalProcessJetsam(cpu: cpu, process: a, footprint: b)
    case 6: return .uncorrectableMemoryError(cpu: cpu, physicalAddress: a, record: b)
    case 7: return .kernelTrap(cpu: cpu, pc: a, siteCode: UInt16(truncatingIfNeeded: b % 8))
    case 8: return .kernelTrap(cpu: cpu, pc: a, siteCode: UInt16(truncatingIfNeeded: b))
    default: return .assertion(cpu: cpu, pc: c, site: a)
    }
  }

  private static func encoded(_ cause: PanicCause, _ time: UInt64) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: PanicCauseEncoding.byteCount)
    PanicCauseEncoding.encode(cause, time: time) { out[$0] = $1 }
    return out
  }

  private static func causeSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    for kind in 0..<10 as Range<UInt8> {
      let bytes = encoded(built(kind, 3, 0xffff_8000_0010_0000, 0x1234, 0x9600_0045), 77)
      out.append([0, 0] + bytes)  // as written
      out.append([0, 1] + bytes)  // checksum recomputed
      var damaged = bytes
      damaged[24] ^= 1
      out.append([0, 0] + damaged)
      damaged[5] = 0x40
      out.append([0, 1] + damaged)
    }
    let sample = encoded(built(0, 1, 2, 3, 4), 5)
    out.append([0, 2] + sample)
    out.append([0, 4] + sample)
    out.append([0, 0] + Array(sample.dropLast()))
    out.append([0, 0])
    var wrong = sample
    wrong[4] = 2
    out.append([0, 1] + wrong)
    wrong = sample
    wrong[6] = 9
    out.append([0, 1] + wrong)
    wrong = sample
    wrong[6] = 2
    out.append([0, 1] + wrong)
    return out
  }

  private static func cause(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let flags = bytes.u8()
    var record = bytes.rest()
    if flags & 2 != 0 { record.append(0) }
    if flags & 4 != 0, !record.isEmpty { record.removeLast() }
    if flags & 1 != 0, record.count >= 16 {
      let crc = crc32(record, skipping: 12..<16)
      for index in 0..<4 { record[12 + index] = UInt8(truncatingIfNeeded: crc >> UInt32(8 * index)) }
    }
    let decoded = PanicCauseEncoding.decode(byteCount: record.count) {
      $0 >= 0 && $0 < record.count ? record[$0] : 0
    }
    var evaluation = FuzzEvaluation(outcome: decoded == nil ? "cause:refused" : "cause:accepted")
    let sound =
      record.count == 56 && Array(record[0..<4]) == [0x54, 0x50, 0x4e, 0x43]
      && UInt32(little(record, 12, 4)) == crc32(record, skipping: 12..<16)
    evaluation.edge("cause:\(sound ? "sound" : "damaged"):\(record.count < 56 ? "short" : record.count > 56 ? "long" : "exact")")
    guard let decoded else { return evaluation }
    evaluation.require(sound, "accepted-damaged-cause")
    guard sound else { return evaluation }
    let cause = decoded.cause
    evaluation.edge("cause:reason:\(cause.reason.rawValue):code:\(cause.code.rawValue)")
    evaluation.require(encoded(cause, decoded.time) == record, "cause-not-canonical")
    evaluation.require(
      UInt64(cause.reason.rawValue) == little(record, 5, 1)
        && UInt64(cause.code.rawValue) == little(record, 6, 2)
        && UInt64(cause.cpu) == little(record, 8, 4) && decoded.time == little(record, 16, 8)
        && cause.pc == little(record, 24, 8) && cause.address == little(record, 32, 8)
        && cause.subject == little(record, 40, 8) && cause.detail == little(record, 48, 8),
      "cause-fields-differ")
    // What the kernel can raise it can read back.
    let fresh = built(
      UInt8(truncatingIfNeeded: cause.pc), cause.cpu, cause.address, cause.subject, cause.detail)
    let again = encoded(fresh, decoded.time)
    let reread = PanicCauseEncoding.decode(byteCount: again.count) { again[$0] }
    evaluation.require(reread?.cause == fresh && reread?.time == decoded.time, "valid-cause-refused")
    return evaluation
  }

  // MARK: Backtraces

  static let stackLow: UInt64 = 0x1000
  static let otherLow: UInt64 = 0x2000
  static let stackWords = 24

  /// A 16-bit code for a stack word: an address in either stack (aligned or
  /// not, possibly just outside), a small value or a kernel-looking one.
  private static func word(_ code: UInt16) -> UInt64 {
    let low = UInt64(code & 0x0fff)
    switch code >> 12 & 3 {
    case 0: return stackLow &+ (low % 0x108) &- 16
    case 1: return otherLow &+ (low % 0x108) &- 16
    case 2: return low
    default: return 0xffff_8000_0000_0000 | UInt64(code) << 2 | UInt64(code >> 14) << 60
    }
  }

  private static func backtraceSeeds() -> [[UInt8]] {
    func make(_ flags: UInt8, _ limit: UInt8, _ refuse: UInt8, fp: UInt16, _ words: [(Int, UInt16)])
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u8(1)
      writer.u8(flags)
      writer.u8(limit)
      writer.u8(refuse)
      writer.u16(0x3123)
      writer.u16(fp)
      var memory = [UInt16](repeating: 0x2000, count: 2 * stackWords)
      for (index, code) in words { memory[index] = code }
      for code in memory { writer.u16(code) }
      return writer.bytes
    }
    // Codes: 0x0000 + 16 + offset names the first stack, 0x1000 + ... the second.
    func first(_ wordIndex: Int) -> UInt16 { UInt16(16 + 8 * wordIndex) }
    func other(_ wordIndex: Int) -> UInt16 { 0x1000 | UInt16(16 + 8 * wordIndex) }
    var out: [[UInt8]] = []
    let chain: [(Int, UInt16)] = [
      (2, first(6)), (3, 0x3001), (6, first(12)), (7, 0x3002), (12, 0x2000), (13, 0x3003),
    ]
    out.append(make(0, 16, 0xff, fp: first(2), chain))
    out.append(make(0, 2, 0xff, fp: first(2), chain))
    out.append(make(0, 16, 1, fp: first(2), chain))
    out.append(make(0, 0, 0xff, fp: first(2), chain))
    out.append(make(4, 16, 0xff, fp: first(2), chain))
    // A loop, a frame below its callee, a misaligned frame, a frame at the top.
    out.append(make(0, 16, 0xff, fp: first(2), [(2, first(2)), (3, 0x3001)]))
    out.append(make(0, 16, 0xff, fp: first(6), [(6, first(2)), (7, 0x3001), (2, first(6)), (3, 0x3002)]))
    out.append(make(0, 16, 0xff, fp: first(2), [(2, first(6) + 3), (3, 0x3001)]))
    out.append(make(0, 16, 0xff, fp: first(2), [(2, first(23)), (3, 0x3001)]))
    out.append(make(0, 16, 0xff, fp: first(23), []))
    out.append(make(0, 16, 0xff, fp: 0x2000, []))
    // Crossing to the interrupted stack once, and trying to come back.
    let crossing: [(Int, UInt16)] = [
      (2, other(4)), (3, 0x3001), (24 + 4, other(8)), (24 + 5, 0x3002), (24 + 8, first(10)),
      (24 + 9, 0x3003), (10, first(12)), (11, 0x3004),
    ]
    out.append(make(1, 16, 0xff, fp: first(2), crossing))
    out.append(make(0, 16, 0xff, fp: first(2), crossing))
    out.append(make(1, 16, 0xff, fp: other(4), crossing))
    // The same chains with the record below the frame pointer.
    out.append(make(2, 16, 0xff, fp: first(4), [(2, first(8)), (3, 0x3001), (6, first(14)), (7, 0x3002)]))
    out.append(make(3, 16, 0xff, fp: first(4), [(2, other(6)), (3, 0x3001), (24 + 4, 0x2000), (24 + 5, 0x3002)]))
    out.append(make(2, 16, 0xff, fp: 0x2008, []))
    return out
  }

  private static func backtrace(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let flags = bytes.u8()
    let limit = Int(bytes.u8() % 40)
    let refuseAt = Int(bytes.u8())
    let pc = word(bytes.u16())
    let framePointer = word(bytes.u16())
    var memory: [UInt64] = []
    for _ in 0..<(2 * stackWords) { memory.append(word(bytes.u16())) }
    let bytesPerStack = UInt64(stackWords * 8)
    guard let stack = StackBounds(low: stackLow, high: stackLow + bytesPerStack),
      let other = StackBounds(low: otherLow, high: otherLow + bytesPerStack)
    else { return FuzzEvaluation(outcome: "backtrace:no-stack") }
    let two = flags & 1 != 0
    let strips = flags & 4 != 0

    var reads: [UInt64] = []
    var emitted: [UInt64] = []
    var offered = 0
    let result = walkFrames(
      pc: pc, framePointer: framePointer, stack: stack, interrupted: two ? other : nil,
      layout: flags & 2 != 0 ? .belowFramePointer : .atFramePointer, limit: limit,
      strip: { strips ? $0 & 0x0000_ffff_ffff_ffff : $0 },
      read: { address in
        reads.append(address)
        if address >= stackLow && address < stackLow + bytesPerStack && address & 7 == 0 {
          return memory[Int((address - stackLow) / 8)]
        }
        if address >= otherLow && address < otherLow + bytesPerStack && address & 7 == 0 {
          return memory[stackWords + Int((address - otherLow) / 8)]
        }
        return 0xdead_dead_dead_dead
      },
      emit: { address in
        offered += 1
        guard offered - 1 != refuseAt else { return false }
        emitted.append(address)
        return true
      })

    var evaluation = FuzzEvaluation(
      outcome: "backtrace:\(result.truncated ? "truncated" : "ended"):\(min(result.frames, 5))")
    func index(_ address: UInt64) -> Int? {
      guard address & 7 == 0 else { return nil }
      if address >= stackLow && address < stackLow + bytesPerStack { return 0 }
      if two && address >= otherLow && address < otherLow + bytesPerStack { return 1 }
      return nil
    }
    var crossed = false
    var last: UInt64?
    for (position, address) in reads.enumerated() {
      guard let which = index(address) else {
        evaluation.fail("read-outside-stack")
        continue
      }
      if which == 1 { crossed = true } else if crossed { evaluation.fail("crossed-back-to-first-stack") }
      if position & 1 == 1 {
        evaluation.require(address == reads[position - 1] &+ 8, "emitted-differs-from-record")
      } else {
        if let last, index(last) == which { evaluation.require(address > last, "frame-not-above-callee") }
        last = address
      }
    }
    if crossed { evaluation.edge("backtrace:crossed") }
    evaluation.require(reads.count <= 4 * stackWords, "walk-unbounded")
    evaluation.require(result.frames == emitted.count, "frame-count-differs")
    evaluation.require(emitted.count <= limit && offered <= limit, "frames-over-limit")
    if !emitted.isEmpty { evaluation.require(emitted[0] == pc, "emitted-differs-from-record") }
    for (position, address) in emitted.enumerated().dropFirst() {
      let slot = 2 * (position - 1) + 1
      guard slot < reads.count, let which = index(reads[slot]) else {
        evaluation.fail("emitted-differs-from-record")
        continue
      }
      let base = which == 0 ? stackLow : otherLow
      let raw = memory[which * stackWords + Int((reads[slot] - base) / 8)]
      let expected = strips ? raw & 0x0000_ffff_ffff_ffff : raw
      evaluation.require(address == expected && address != 0, "emitted-differs-from-record")
    }
    // A walk cut short by the limit or by the sink says so.
    if limit == 0 || offered > emitted.count { evaluation.require(result.truncated, "truncation-misreported") }
    if result.truncated {
      evaluation.require(limit == 0 || offered > emitted.count || emitted.count == limit, "truncation-misreported")
    }
    return evaluation
  }
}
