import FuzzCore
import TRFSJournal

/// Oracle for the power-cut wrapper. Counts deliberately mirror the wrapper's
/// public one-based ordinal contract rather than the journal implementation:
/// an operation cut before it runs does not receive that ordinal, while one
/// cut after it does.
struct JournalPowerOracle {
  /// 0 none, 1 before-write, 2 after-write, 3 before-flush, 4 after-flush,
  /// 5 before-durable, 6 after-durable.
  var cutKind = 0
  var cutOrdinal: UInt64 = 1
  var writeCount: UInt64 = 0
  var flushCount: UInt64 = 0
  var durableWriteCount: UInt64 = 0
  var readCount: UInt64 = 0
  var powerIsCut = false
  var durableWritesThenFails = false

  mutating func read() -> Bool {
    readCount += 1
    return !powerIsCut
  }

  mutating func write() -> Bool {
    let ordinal = writeCount + 1
    if cutKind == 1, ordinal == cutOrdinal { powerIsCut = true }
    guard !powerIsCut else { return false }
    writeCount = ordinal
    if cutKind == 2, ordinal == cutOrdinal { powerIsCut = true }
    return true
  }

  mutating func flush() -> Bool {
    let ordinal = flushCount + 1
    if cutKind == 3, ordinal == cutOrdinal { powerIsCut = true }
    guard !powerIsCut else { return false }
    flushCount = ordinal
    if cutKind == 4, ordinal == cutOrdinal { powerIsCut = true }
    return true
  }

  mutating func durableWrite() -> Bool {
    let ordinal = durableWriteCount + 1
    if cutKind == 5, ordinal == cutOrdinal { powerIsCut = true }
    guard !powerIsCut else { return false }
    durableWriteCount = ordinal
    if cutKind == 6, ordinal == cutOrdinal { powerIsCut = true }
    return !durableWritesThenFails
  }

  mutating func reboot() {
    writeCount = 0
    flushCount = 0
    durableWriteCount = 0
    readCount = 0
    powerIsCut = false
    cutKind = 0
  }
}

/// Independent state machine of ordered TRFS publication. Its inputs are the
/// same operation and the oracle power machine's low-level outcome; its
/// high-water mark is never rewound by an uncertain publication.
struct JournalCommitterOracle {
  let volumeSectors: UInt64
  var power: JournalPowerOracle
  var anchor: TRFSJournalAnchor?
  var highWater: UInt64 = 2
  var transactionStart: UInt64?
  var transactionNext: UInt64 = 2
  var fenced = false
  var transactionWrites: [UInt64: UInt8] = [:]
  var flushedWrites: [UInt64: [UInt64: UInt8]] = [:]

  init(volumeSectors: UInt64, power: JournalPowerOracle) {
    self.volumeSectors = volumeSectors
    self.power = power
  }

  mutating func abandon() {
    transactionStart = nil
    transactionNext = highWater
    transactionWrites.removeAll()
  }

  mutating func recover(slot0: [UInt8], slot1: [UInt8]) -> TRFSJournalRecovery {
    var selected: TRFSJournalAnchor?
    for (slot, bytes) in [(UInt64(0), slot0), (UInt64(1), slot1)] {
      guard power.read() else { return .mediaFailure }
      switch oracleDecodeJournalAnchor(bytes, slot: slot, volumeSectors: volumeSectors) {
      case .blank, .torn:
        continue
      case .malformed:
        return .malformed
      case .valid(let candidate):
        if let older = selected {
          if candidate.generation == older.generation { return .malformed }
          let higher = candidate.generation > older.generation ? candidate : older
          let lower = candidate.generation > older.generation ? older : candidate
          if higher.firstUnused < lower.firstUnused { return .malformed }
        }
        if candidate.generation > (selected?.generation ?? 0) { selected = candidate }
      }
    }
    guard let recovered = selected else { return .blank }
    guard transactionStart == nil, recovered.firstUnused >= 2,
      recovered.firstUnused <= volumeSectors, recovered.firstUnused >= highWater
    else { return .malformed }
    highWater = recovered.firstUnused
    transactionNext = recovered.firstUnused
    anchor = recovered
    return .selected(recovered)
  }

  mutating func formatBlank(slot0: [UInt8], slot1: [UInt8]) -> Bool {
    guard !fenced, anchor == nil else { return false }
    guard power.read() else { return false }
    guard slot0.allSatisfy({ $0 == 0 }) else { return false }
    guard power.read() else { return false }
    guard slot1.allSatisfy({ $0 == 0 }) else { return false }
    guard power.durableWrite() else {
      fenced = true
      return false
    }
    anchor = TRFSJournalAnchor(
      generation: 1, firstUnused: 2, volumeSectors: volumeSectors, head: .empty)
    highWater = 2
    transactionStart = nil
    transactionNext = 2
    return true
  }

  mutating func beginTransaction() -> Bool {
    guard !fenced, anchor != nil, highWater != volumeSectors, transactionStart == nil else {
      return false
    }
    transactionStart = highWater
    transactionNext = highWater
    transactionWrites.removeAll()
    return true
  }

  mutating func appendSector(byteCount: Int, fill: UInt8) -> UInt64? {
    guard !fenced, byteCount == 4096, transactionStart != nil,
      transactionNext >= 2, transactionNext < volumeSectors
    else { return nil }
    let sector = transactionNext
    transactionNext += 1
    guard power.write() else { return nil }
    transactionWrites[sector] = fill
    return sector
  }

  mutating func reserveExtent(sectors count: UInt64) -> TRFSJournalExtentLease? {
    guard !fenced, transactionStart != nil, count != 0, count <= volumeSectors,
      transactionNext >= 2, transactionNext <= volumeSectors - count
    else { return nil }
    let lease = TRFSJournalExtentLease(first: transactionNext, sectors: count, mount: 1)
    transactionNext += count
    return lease
  }

  mutating func rebootWriter() {
    power.reboot()
    anchor = nil
    highWater = 2
    transactionStart = nil
    transactionNext = 2
    fenced = false
    transactionWrites.removeAll()
  }

  mutating func commit(headValid: Bool, head: TRFSJournalReference) -> Bool {
    guard !fenced, let base = anchor, base.generation < UInt64.max,
      transactionStart != nil, headValid
    else { return false }
    let nextGeneration = base.generation + 1
    guard power.flush() else {
      abandon()
      fenced = true
      return false
    }
    flushedWrites[nextGeneration] = transactionWrites
    guard power.durableWrite() else {
      abandon()
      fenced = true
      return false
    }
    highWater = transactionNext
    transactionStart = nil
    transactionWrites.removeAll()
    anchor = TRFSJournalAnchor(
      generation: nextGeneration, firstUnused: highWater,
      volumeSectors: volumeSectors, head: head)
    return true
  }
}

extension JournalFuzz {
  typealias JournalPowerMedia = TRFSJournalPowerCutMedia<JournalFuzzMedia>
  typealias JournalScriptCommitter = TRFSJournalCommitter<JournalPowerMedia>

  static func installScriptAnchor(
    media: JournalFuzzMedia, generation: UInt64, firstUnused: UInt64,
    defect: UInt64
  ) {
    let digest = JournalFuzzSHA256.hash([UInt8(truncatingIfNeeded: generation), 99])
    let headSector: UInt64 = firstUnused > 2 ? 2 : 0
    let headDigest = firstUnused > 2 ? digest : [UInt8](repeating: 0, count: 32)
    var bytes = makeJournalAnchorBytes(
      magic: 0x0001_0000_5346_5254, generation: generation, firstUnused: firstUnused,
      volumeSectors: media.sectors, headSector: headSector, headDigest: headDigest,
      rehash: true)
    switch defect {
    case 1:
      bytes[90] = 1
      rehashJournalAnchor(&bytes)
    case 2:
      bytes[300] ^= 1
    default:
      break
    }
    media.stable[Int(generation & 1)] = bytes
  }

  static func scriptHead(
    _ selector: UInt64, firstUnused: UInt64, volume: UInt64
  ) -> (TRFSJournalReference, Bool) {
    let zeroDigest = [UInt8](repeating: 0, count: 32)
    let nonzeroDigest = JournalFuzzSHA256.hash([UInt8(truncatingIfNeeded: selector), 17])
    func reference(_ sector: UInt64, _ digest: [UInt8]) -> TRFSJournalReference {
      journalReference(sector: sector, digest: digest)!
    }
    switch selector % 8 {
    case 0, 1:
      return (.empty, true)
    case 2:
      let sector = firstUnused > 2 ? firstUnused - 1 : 2
      return (reference(sector, nonzeroDigest), sector >= 2 && sector < firstUnused)
    case 3:
      return (reference(0, nonzeroDigest), false)
    case 4:
      return (reference(1, nonzeroDigest), false)
    case 5:
      return (reference(firstUnused, nonzeroDigest), false)
    case 6:
      let sector = firstUnused > 2 ? firstUnused - 1 : 2
      return (reference(sector, zeroDigest), false)
    default:
      return (reference(volume &+ 1, nonzeroDigest), false)
    }
  }

  static func committerScript(_ reader: inout FuzzBytes, shape: UInt8) -> FuzzEvaluation {
    let cutWord = reader.u64()
    let operationCount = min(20, Int(reader.u8()))
    let volume = [UInt64(4), 8, 16, 64][Int(shape % 4)]
    let media = JournalFuzzMedia(sectors: Int(volume))
    let initialKind = (shape >> 2) % 7

    switch initialKind {
    case 0:
      break
    case 1:
      installScriptAnchor(media: media, generation: 1, firstUnused: 2, defect: 0)
    case 2:
      installScriptAnchor(media: media, generation: 1, firstUnused: 2, defect: 0)
      installScriptAnchor(media: media, generation: 2, firstUnused: min(4, volume), defect: 0)
      for sector in 2..<Int(min(4, volume)) {
        media.stable[sector] = [UInt8](repeating: UInt8(40 + sector), count: 4096)
      }
    case 3:
      installScriptAnchor(media: media, generation: 1, firstUnused: 2, defect: 0)
      installScriptAnchor(media: media, generation: 2, firstUnused: min(4, volume), defect: 1)
    case 4:
      installScriptAnchor(media: media, generation: 1, firstUnused: 2, defect: 0)
      installScriptAnchor(media: media, generation: 2, firstUnused: min(4, volume), defect: 2)
    case 5:
      installScriptAnchor(media: media, generation: 1, firstUnused: min(4, volume), defect: 0)
      installScriptAnchor(media: media, generation: 2, firstUnused: 3, defect: 0)
    default:
      installScriptAnchor(media: media, generation: UInt64.max, firstUnused: 2, defect: 0)
    }

    var powerOracle = JournalPowerOracle()
    powerOracle.cutKind = Int(cutWord % 7)
    powerOracle.cutOrdinal = 1 + ((cutWord >> 8) % 3)
    powerOracle.durableWritesThenFails = (cutWord >> 16) % 5 == 1
    media.durableWritesThenFails = powerOracle.durableWritesThenFails

    return withJournalScratch { scratch in
      var evaluation = FuzzEvaluation(outcome: "committer")
      var power = JournalPowerMedia(base: media)
      func configurePower(_ power: JournalPowerMedia) {
        power.cutBeforeWrite = powerOracle.cutKind == 1 ? powerOracle.cutOrdinal : nil
        power.cutAfterWrite = powerOracle.cutKind == 2 ? powerOracle.cutOrdinal : nil
        power.cutBeforeFlush = powerOracle.cutKind == 3 ? powerOracle.cutOrdinal : nil
        power.cutAfterFlush = powerOracle.cutKind == 4 ? powerOracle.cutOrdinal : nil
        power.cutBeforeDurableWrite = powerOracle.cutKind == 5 ? powerOracle.cutOrdinal : nil
        power.cutAfterDurableWrite = powerOracle.cutKind == 6 ? powerOracle.cutOrdinal : nil
      }
      configurePower(power)
      guard var committer = JournalScriptCommitter(media: power, scratch: scratch, mount: 1) else {
        evaluation.fail("committer-result-differs")
        return evaluation
      }
      var model = JournalCommitterOracle(volumeSectors: volume, power: powerOracle)

      func compareState() {
        evaluation.require(committer.sectors.highWater == model.highWater, "committer-state-differs")
        evaluation.require(committer.sectors.transactionStart == model.transactionStart,
          "committer-state-differs")
        evaluation.require(committer.sectors.transactionNext == model.transactionNext,
          "committer-state-differs")
        evaluation.require(committer.fenced == model.fenced, "committer-fence-differs")
        evaluation.require(committer.anchor?.generation == model.anchor?.generation,
          "committer-state-differs")
        evaluation.require(committer.anchor?.firstUnused == model.anchor?.firstUnused,
          "committer-state-differs")
        evaluation.require(power.writeCount == model.power.writeCount, "committer-media-counts-differ")
        evaluation.require(power.flushCount == model.power.flushCount, "committer-media-counts-differ")
        evaluation.require(power.durableWriteCount == model.power.durableWriteCount,
          "committer-media-counts-differ")
        evaluation.require(power.readCount == model.power.readCount, "committer-media-counts-differ")
      }

      func recoverOnce(edge: String) {
        let expected = model.recover(slot0: media.stable[0], slot1: media.stable[1])
        let actual = committer.recover()
        evaluation.edge(edge)
        evaluation.require(actual == expected, "committer-recovery-differs")
        compareState()
      }

      // Recovery of the prepared image is part of the input. Even a blank or
      // damaged image must produce exactly the oracle's recovery verdict.
      recoverOnce(edge: "committer:initial-recover")

      for _ in 0..<operationCount {
        let op = reader.u8()
        let flavor = reader.u8()
        let a = reader.u64()
        let b = reader.u64()
        let wasFenced = model.fenced
        switch op % 8 {
        case 0:
          evaluation.edge("committer:begin")
          let expected = model.beginTransaction()
          let actual = committer.beginTransaction()
          evaluation.require(actual == expected, "committer-result-differs")
          if wasFenced && actual { evaluation.fail("committer-fenced-operation-ran") }
        case 1:
          evaluation.edge("committer:append")
          let lengths = [4096, 0, 1, 4095, 4097, 8192]
          let byteCount = lengths[Int(a % UInt64(lengths.count))]
          let fill = UInt8(truncatingIfNeeded: b)
          let bytes = [UInt8](repeating: fill, count: byteCount)
          let beforeEvents = media.events.count
          let expected = model.appendSector(byteCount: byteCount, fill: fill)
          let actual = bytes.withUnsafeBytes { committer.appendSector($0) }
          evaluation.require(actual == expected, "committer-result-differs")
          if wasFenced && actual != nil { evaluation.fail("committer-fenced-operation-ran") }
          if actual != nil {
            let suffix = Array(media.events[beforeEvents...])
            evaluation.require(suffix == ["write:\(actual!)"], "committer-publication-order-differs")
          }
        case 2:
          evaluation.edge("committer:reserve")
          let count = boundarySectorCount(a, volume: volume)
          let expected = model.reserveExtent(sectors: count)
          let actual = committer.reserveExtent(sectors: count)
          evaluation.require(actual == expected, "committer-result-differs")
          if wasFenced && actual != nil { evaluation.fail("committer-fenced-operation-ran") }
        case 3:
          evaluation.edge("committer:commit")
          let firstUnused = model.transactionStart == nil ? model.highWater : model.transactionNext
          let (head, valid) = scriptHead(a, firstUnused: firstUnused, volume: volume)
          let expected = model.commit(headValid: valid, head: head)
          let beforeEvents = media.events.count
          let actual = committer.commit(head: head)
          evaluation.require(actual == expected, "committer-result-differs")
          if wasFenced && actual { evaluation.fail("committer-fenced-operation-ran") }
          if actual {
            let suffix = Array(media.events[beforeEvents...])
            evaluation.require(suffix.count == 2 && suffix[0] == "flush"
              && suffix[1].hasPrefix("durable:"), "committer-publication-order-differs")
          }
        case 4:
          evaluation.edge("committer:abandon")
          model.abandon()
          committer.abandonTransaction()
        case 5:
          evaluation.edge("committer:recover")
          recoverOnce(edge: "committer:recover-op")
        case 6:
          evaluation.edge("committer:reboot")
          media.rebootInPlace()
          model.rebootWriter()
          power = JournalPowerMedia(base: media)
          committer = JournalScriptCommitter(media: power, scratch: scratch, mount: 1)!
          recoverOnce(edge: "committer:reboot-recover")
          if let anchor = committer.anchor,
            let writes = model.flushedWrites[anchor.generation]
          {
            for (sector, fill) in writes where sector < anchor.firstUnused {
              evaluation.require(
                media.stable[Int(sector)].allSatisfy { $0 == fill },
                "committer-unreachable-sector-committed")
            }
          }
        default:
          evaluation.edge("committer:format")
          let beforeEvents = media.events.count
          let expected = model.formatBlank(slot0: media.stable[0], slot1: media.stable[1])
          let actual = committer.formatBlank()
          evaluation.require(actual == expected, "committer-result-differs")
          if wasFenced && actual { evaluation.fail("committer-fenced-operation-ran") }
          if actual {
            let suffix = Array(media.events[beforeEvents...])
            evaluation.require(suffix.suffix(2).elementsEqual(["discard:2+\(volume - 2)", "durable:1"]),
              "committer-publication-order-differs")
          }
        }
        compareState()
        _ = flavor
        _ = b
      }

      evaluation.require(media.invalidWriteAttempts.isEmpty, "committer-media-write-out-of-range")
      evaluation.require(media.dataWriteSectors.allSatisfy { $0 >= 2 && $0 < volume },
        "committer-write-below-high-water")
      evaluation.require(media.durableWriteSectors.allSatisfy { $0 <= 1 },
        "committer-durable-not-anchor")

      evaluation.edge("committer:final-generation:\(model.anchor?.generation ?? 0)")
      evaluation.edge("committer:final-high-water:\(model.highWater)")
      return evaluation
    }
  }
}
