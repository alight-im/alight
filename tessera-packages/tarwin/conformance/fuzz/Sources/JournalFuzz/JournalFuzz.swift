import FuzzCore
import TRFSJournal

/// Malformed-input harness for the TRFS crash-consistency substrate (Tarwin
/// sections 20.3 and 34.1): anchor parsing and recovery, append-only
/// committed-sector admission, ordered publication, writer fencing and power
/// cuts. The implementation is driven only through `TRFSJournal`'s public
/// interface. Independent format and state-machine oracles decide what every
/// input must do; storage bytes are never re-parsed by the implementation to
/// judge itself.
///
/// Input layout: byte 0 selects the surface (anchor codec, recovery lattice,
/// committed-sector operations, committer script), byte 1 is its shape, and
/// the rest is a sequence of little-endian words or fixed-size operations.
public enum JournalFuzz: FuzzTarget {
  public static let name = "trfs-journal"
  public static let surface = "trfs-journal-anchors-publication-power-cut"
  public static let maximumInputBytes = 2 + 24 * 18 + 64
  public static let failureVocabulary = [
    "anchor-classification-differs", "anchor-roundtrip-differs", "anchor-encode-differs",
    "anchor-refusal-wrote-output", "anchor-fields-differ",
    "recovery-result-differs", "recovery-read-count-differs", "recovery-verify-calls-differ",
    "committed-init-differs", "committed-result-differs", "committed-state-differs",
    "committed-lease-differs", "committed-admission-differs",
    "committer-result-differs", "committer-state-differs", "committer-fence-differs",
    "committer-media-counts-differ", "committer-media-write-out-of-range",
    "committer-write-below-high-water", "committer-durable-not-anchor",
    "committer-publication-order-differs", "committer-recovery-differs",
    "committer-unreachable-sector-committed", "committer-fenced-operation-ran",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let mode = reader.u8() % 4
    let shape = reader.u8()
    switch mode {
    case 0: return anchorCodec(&reader, shape: shape)
    case 1: return recoveryLattice(&reader, shape: shape)
    case 2: return committedSectorScript(&reader, shape: shape)
    default: return committerScript(&reader, shape: shape)
    }
  }

  // MARK: anchor codec

  static func boundaryVolume(_ word: UInt64) -> UInt64 {
    switch word % 9 {
    case 0: return 0
    case 1: return 1
    case 2: return 3
    case 3, 4: return 4
    case 5: return 8
    case 6: return 16
    case 7: return 64
    default: return UInt64.max
    }
  }

  static func boundaryTail(_ word: UInt64, volume: UInt64) -> UInt64 {
    switch (word >> 8) % 10 {
    case 0: return 0
    case 1: return 1
    case 2, 3: return 2
    case 4: return 3
    case 5: return volume == 0 ? 0 : volume / 2
    case 6: return volume
    case 7: return volume &+ 1
    case 8: return UInt64.max
    default: return max(2, min(volume, word % 17))
    }
  }

  static func boundaryGeneration(_ word: UInt64, slot: UInt64) -> UInt64 {
    var generation: UInt64
    switch word % 9 {
    case 0: generation = 0
    case 1: generation = 1
    case 2: generation = 2
    case 3: generation = 3
    case 4: generation = 4
    case 5: generation = 0xffff
    case 6: generation = UInt64.max - 1
    case 7: generation = UInt64.max
    default: generation = word
    }
    if (word >> 8) % 3 != 0, generation != 0, generation & 1 != slot {
      generation = generation == UInt64.max ? generation - 1 : generation + 1
    }
    return generation
  }

  static func anchorCodec(_ reader: inout FuzzBytes, shape: UInt8) -> FuzzEvaluation {
    let volumeWord = reader.u64()
    let slotWord = reader.u64()
    let generationWord = reader.u64()
    let tailWord = reader.u64()
    let headWord = reader.u64()
    let defectWord = reader.u64()

    let volume = boundaryVolume(volumeWord)
    let slot: UInt64
    switch slotWord % 5 {
    case 0, 1, 2: slot = slotWord & 1
    case 3: slot = 2
    default: slot = UInt64.max
    }
    let generation = boundaryGeneration(generationWord, slot: slot & 1)
    let firstUnused = boundaryTail(tailWord, volume: volume)
    let encodedVolume = (defectWord & 0x40) == 0 ? volume : volume &+ UInt64(1 + (defectWord & 3))

    let zeroDigest = [UInt8](repeating: 0, count: 32)
    let nonzeroDigest = JournalFuzzSHA256.hash([UInt8](repeating: UInt8(truncatingIfNeeded: headWord), count: 4096))
    let headMode = (headWord >> 16) % 8
    let headSector: UInt64
    let headDigest: [UInt8]
    switch headMode {
    case 0, 1:
      headSector = 0
      headDigest = zeroDigest
    case 2:
      headSector = 0
      headDigest = nonzeroDigest
    case 3:
      headSector = 1
      headDigest = nonzeroDigest
    case 4:
      headSector = 2
      headDigest = nonzeroDigest
    case 5:
      headSector = firstUnused == 0 ? 0 : firstUnused - 1
      headDigest = nonzeroDigest
    case 6:
      headSector = firstUnused
      headDigest = nonzeroDigest
    default:
      headSector = volume &+ 1
      headDigest = (headWord & 0x100) == 0 ? nonzeroDigest : zeroDigest
    }

    let magic: UInt64
    switch defectWord % 6 {
    case 0, 1, 2, 3: magic = 0x0001_0000_5346_5254
    case 4: magic = 0
    default: magic = 0x0001_0000_5346_5254 ^ (UInt64(1) << UInt64((defectWord >> 8) & 63))
    }
    var reserved: [(offset: Int, value: UInt8)] = []
    if (defectWord & 0x80) != 0 {
      reserved.append((
        offset: 72 + Int((defectWord >> 12) % 3992),
        value: UInt8(truncatingIfNeeded: (defectWord >> 24) | 1)))
    }

    var bytes: [UInt8]
    if shape & 1 != 0 {
      bytes = [UInt8](repeating: 0, count: 4096)
    } else {
      bytes = makeJournalAnchorBytes(
        magic: magic, generation: generation, firstUnused: firstUnused,
        volumeSectors: encodedVolume, headSector: headSector, headDigest: headDigest,
        reserved: reserved, rehash: true)
      switch (defectWord >> 32) % 7 {
      case 0, 1, 2, 3:
        break
      case 4:
        bytes[100] ^= 1
      case 5:
        bytes[4064] ^= 1
      case 6:
        for index in 4064..<4096 { bytes[index] = 0 }
      default:
        break
      }
    }

    let expected = oracleDecodeJournalAnchor(bytes, slot: slot, volumeSectors: volume)
    let decoded = bytes.withUnsafeBytes { input in
      TRFSJournalAnchors.decode(input, slot: slot, volumeSectors: volume)
    }
    var evaluation = FuzzEvaluation(outcome: "anchor")
    switch expected {
    case .blank: evaluation.edge("anchor:blank")
    case .torn: evaluation.edge("anchor:torn")
    case .malformed: evaluation.edge("anchor:malformed")
    case .valid(let anchor):
      evaluation.edge("anchor:valid:head-empty:\(anchor.head.isEmpty)")
    }
    evaluation.require(decoded == expected, "anchor-classification-differs")
    if case .valid(let expectedAnchor) = expected, case .valid(let actualAnchor) = decoded {
      evaluation.require(actualAnchor == expectedAnchor, "anchor-fields-differ")
    }

    // Encoding is part of the same codec contract: a valid shape is the one
    // canonical spelling, and a refused shape writes nothing.
    if let reference = journalReference(sector: headSector, digest: headDigest) {
      let anchor = TRFSJournalAnchor(
        generation: generation, firstUnused: firstUnused,
        volumeSectors: encodedVolume, head: reference)
      let encodeExpected = generation != 0 && encodedVolume >= 4 && firstUnused >= 2
        && firstUnused <= encodedVolume
        && (reference.isEmpty || (reference.sector >= 2 && reference.sector < firstUnused
          && !headDigest.allSatisfy { $0 == 0 }))
      var output = [UInt8](repeating: 0xaa, count: 4096)
      let encoded = output.withUnsafeMutableBytes { destination in
        TRFSJournalAnchors.encode(anchor, into: destination)
      }
      evaluation.require(encoded == encodeExpected, "anchor-encode-differs")
      if !encoded {
        evaluation.require(output.allSatisfy { $0 == 0xaa }, "anchor-refusal-wrote-output")
      } else {
        let canonical = makeJournalAnchorBytes(
          magic: 0x0001_0000_5346_5254, generation: generation, firstUnused: firstUnused,
          volumeSectors: encodedVolume, headSector: headSector, headDigest: headDigest,
          rehash: true)
        evaluation.require(output == canonical, "anchor-roundtrip-differs")
      }
    }
    return evaluation
  }

  // MARK: two-anchor recovery

  static func recoveryAnchor(
    kind: UInt64, slot: UInt64, generationWord: UInt64, tailWord: UInt64, volume: UInt64
  ) -> [UInt8] {
    let generation = boundaryGeneration(generationWord, slot: slot)
    let tail = boundaryTail(tailWord, volume: volume)
    let digest = JournalFuzzSHA256.hash([UInt8(truncatingIfNeeded: generationWord), UInt8(slot), 77])
    let headSector: UInt64 = tail > 2 ? 2 : 0
    let headDigest = tail > 2 ? digest : [UInt8](repeating: 0, count: 32)
    var valid = makeJournalAnchorBytes(
      magic: 0x0001_0000_5346_5254, generation: generation, firstUnused: tail,
      volumeSectors: volume, headSector: headSector, headDigest: headDigest,
      rehash: true)
    switch kind % 7 {
    case 0:
      return [UInt8](repeating: 0, count: 4096)
    case 1, 2, 3:
      return valid
    case 4:
      valid[80] = 1
      rehashJournalAnchor(&valid)
      return valid
    case 5:
      journalPutLE(0, into: &valid, at: 8)
      rehashJournalAnchor(&valid)
      return valid
    default:
      valid[200] ^= 1
      return valid
    }
  }

  static func oracleRecoverySequence(
    slot0: [UInt8], slot1: [UInt8], volume: UInt64, readFailureOrdinals: Set<Int>,
    verifyAccepts: (TRFSJournalReference) -> Bool
  ) -> (TRFSJournalRecovery, Int, [TRFSJournalReference]) {
    guard volume >= 4 else { return (.malformed, 0, []) }
    var selected: TRFSJournalAnchor?
    var reads = 0
    var verify: [TRFSJournalReference] = []
    for (slot, bytes) in [(UInt64(0), slot0), (UInt64(1), slot1)] {
      reads += 1
      if readFailureOrdinals.contains(reads) { return (.mediaFailure, reads, verify) }
      switch oracleDecodeJournalAnchor(bytes, slot: slot, volumeSectors: volume) {
      case .blank, .torn:
        continue
      case .malformed:
        return (.malformed, reads, verify)
      case .valid(let anchor):
        if let older = selected {
          if anchor.generation == older.generation { return (.malformed, reads, verify) }
          let higher = anchor.generation > older.generation ? anchor : older
          let lower = anchor.generation > older.generation ? older : anchor
          if higher.firstUnused < lower.firstUnused { return (.malformed, reads, verify) }
        }
        if anchor.generation > (selected?.generation ?? 0) { selected = anchor }
      }
    }
    guard let anchor = selected else { return (.blank, reads, verify) }
    if !anchor.head.isEmpty {
      verify.append(anchor.head)
      if !verifyAccepts(anchor.head) { return (.headInvalid(anchor), reads, verify) }
    }
    return (.selected(anchor), reads, verify)
  }

  static func recoveryLattice(_ reader: inout FuzzBytes, shape: UInt8) -> FuzzEvaluation {
    let volumeWord = reader.u64()
    let volume = min(UInt64(64), boundaryVolume(volumeWord))
    let words = (0..<8).map { _ in reader.u64() }
    let mediaCount = max(0, min(64, Int(volume)))
    let media = JournalFuzzMedia(sectors: mediaCount)
    let slot0 = recoveryAnchor(
      kind: words[0], slot: 0, generationWord: words[1], tailWord: words[2], volume: volume)
    let slot1 = recoveryAnchor(
      kind: words[3], slot: 1, generationWord: words[4], tailWord: words[5], volume: volume)
    if mediaCount > 0 { media.stable[0] = slot0 }
    if mediaCount > 1 { media.stable[1] = slot1 }
    let readOrdinal = Int(words[6] % 5)
    if readOrdinal != 0 { media.readFailureOrdinals = [readOrdinal] }
    let verifyMode = words[7] % 4

    func accepts(_ reference: TRFSJournalReference) -> Bool {
      switch verifyMode {
      case 0, 1, 2: return true
      default: return reference.sector != 2
      }
    }
    let expected = oracleRecoverySequence(
      slot0: slot0, slot1: slot1, volume: volume,
      readFailureOrdinals: media.readFailureOrdinals, verifyAccepts: accepts)

    var actualVerify: [TRFSJournalReference] = []
    let actual = withJournalScratch { scratch in
      TRFSJournalAnchors.recover(media: media, scratch: scratch) { reference in
        actualVerify.append(reference)
        return accepts(reference)
      }
    }
    var evaluation = FuzzEvaluation(outcome: "recovery")
    switch actual {
    case .blank: evaluation.edge("recovery:blank")
    case .selected(let anchor): evaluation.edge("recovery:selected:\(anchor.generation)")
    case .mediaFailure: evaluation.edge("recovery:media")
    case .malformed: evaluation.edge("recovery:malformed")
    case .headInvalid: evaluation.edge("recovery:head-invalid")
    }
    evaluation.require(actual == expected.0, "recovery-result-differs")
    evaluation.require(media.readOrdinal == expected.1, "recovery-read-count-differs")
    evaluation.require(actualVerify == expected.2, "recovery-verify-calls-differ")
    evaluation.edge("shape:\(shape & 3)")
    return evaluation
  }

  // MARK: committed-sector admission state machine

  struct CommittedModel {
    let volumeSectors: UInt64
    private(set) var highWater: UInt64
    private(set) var transactionStart: UInt64?
    private(set) var transactionNext: UInt64

    init?(volumeSectors: UInt64, highWater: UInt64) {
      guard volumeSectors >= 4, highWater >= 2, highWater <= volumeSectors else { return nil }
      self.volumeSectors = volumeSectors
      self.highWater = highWater
      self.transactionNext = highWater
    }

    mutating func beginTransaction() -> Bool {
      guard transactionStart == nil else { return false }
      transactionStart = highWater
      transactionNext = highWater
      return true
    }

    mutating func allocateAppend() -> UInt64? {
      guard transactionStart != nil, transactionNext >= 2, transactionNext < volumeSectors else { return nil }
      let sector = transactionNext
      transactionNext += 1
      return sector
    }

    mutating func allocateExtent(sectors: UInt64, mount: UInt64) -> TRFSJournalExtentLease? {
      guard transactionStart != nil, sectors != 0, sectors <= volumeSectors,
        transactionNext >= 2, transactionNext <= volumeSectors - sectors
      else { return nil }
      let lease = TRFSJournalExtentLease(first: transactionNext, sectors: sectors, mount: mount)
      transactionNext += sectors
      return lease
    }

    mutating func commitTransaction() -> Bool {
      guard transactionStart != nil else { return false }
      highWater = transactionNext
      transactionStart = nil
      return true
    }

    mutating func abandonTransaction() {
      transactionStart = nil
      transactionNext = highWater
    }

    mutating func installRecoveredHighWater(_ recovered: UInt64) -> Bool {
      guard recovered >= 2, recovered <= volumeSectors, transactionStart == nil,
        recovered >= highWater
      else { return false }
      highWater = recovered
      transactionNext = recovered
      return true
    }

    func admitsAnchorWrite(_ sector: UInt64) -> Bool {
      sector <= 1 && volumeSectors >= 2
    }

    func admitsTransactionWrite(_ sector: UInt64) -> Bool {
      guard let start = transactionStart else { return false }
      return sector >= start && sector < transactionNext && sector >= 2 && sector < volumeSectors
    }

    func admitsReservedWrite(sector: UInt64, lease: TRFSJournalExtentLease, mount: UInt64) -> Bool {
      lease.wellFormed && lease.mount == mount && lease.end <= highWater && lease.contains(sector)
    }

    func admitsUncommittedOverwrite(_ sector: UInt64) -> Bool {
      if admitsAnchorWrite(sector) { return false }
      if transactionStart != nil { return admitsTransactionWrite(sector) }
      return sector >= highWater && sector < volumeSectors
    }

    func admitsDiscard(first: UInt64, count: UInt64) -> Bool {
      count != 0 && first >= highWater && first >= 2 && first <= volumeSectors
        && count <= volumeSectors - first && transactionStart == nil
    }
  }

  static func boundarySectorCount(_ word: UInt64, volume: UInt64) -> UInt64 {
    switch word % 10 {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return volume / 2
    case 4: return volume
    case 5: return volume &+ 1
    case 6: return UInt64.max
    default:
      let modulus = volume > UInt64.max - 2 ? UInt64(67) : volume + 2
      return word % modulus
    }
  }

  static func boundarySector(_ word: UInt64, volume: UInt64) -> UInt64 {
    switch word % 11 {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return volume == 0 ? 0 : volume - 1
    case 4: return volume
    case 5: return volume &+ 1
    case 6: return UInt64.max
    default:
      if volume == 0 { return word }
      let modulus = volume > UInt64.max - 2 ? UInt64(67) : volume + 2
      return word % modulus
    }
  }

  static func committedSectorScript(_ reader: inout FuzzBytes, shape: UInt8) -> FuzzEvaluation {
    let volumeWord = reader.u64()
    let highWord = reader.u64()
    let operationCount = min(22, Int(reader.u8()))
    let volume = boundaryVolume(volumeWord)
    let highWater = boundaryTail(highWord, volume: volume)
    var actual = TRFSJournalCommittedSectors(volumeSectors: volume, highWater: highWater)
    var model = CommittedModel(volumeSectors: volume, highWater: highWater)
    var evaluation = FuzzEvaluation(outcome: "committed")
    evaluation.require((actual != nil) == (model != nil), "committed-init-differs")
    guard actual != nil, model != nil else { return evaluation }
    var leases: [TRFSJournalExtentLease] = []

    func compareState() {
      evaluation.require(actual!.highWater == model!.highWater, "committed-state-differs")
      evaluation.require(actual!.transactionStart == model!.transactionStart, "committed-state-differs")
      evaluation.require(actual!.transactionNext == model!.transactionNext, "committed-state-differs")
    }

    for _ in 0..<operationCount {
      let op = reader.u8()
      let flavor = reader.u8()
      let a = reader.u64()
      let b = reader.u64()
      switch op % 8 {
      case 0:
        evaluation.edge("committed:begin")
        evaluation.require(actual!.beginTransaction() == model!.beginTransaction(), "committed-result-differs")
      case 1:
        evaluation.edge("committed:append")
        evaluation.require(actual!.allocateAppend() == model!.allocateAppend(), "committed-result-differs")
      case 2:
        evaluation.edge("committed:extent")
        let count = boundarySectorCount(a, volume: volume)
        let mount = b % 5 == 0 ? 0 : 1 + (b % 4)
        let got = actual!.allocateExtent(sectors: count, mount: mount)
        let expected = model!.allocateExtent(sectors: count, mount: mount)
        evaluation.require(got == expected, "committed-lease-differs")
        if let got { leases.append(got) }
      case 3:
        evaluation.edge("committed:commit")
        evaluation.require(actual!.commitTransaction() == model!.commitTransaction(), "committed-result-differs")
      case 4:
        evaluation.edge("committed:abandon")
        actual!.abandonTransaction()
        model!.abandonTransaction()
      case 5:
        evaluation.edge("committed:install")
        let recovered = boundaryTail(a, volume: volume)
        evaluation.require(
          actual!.installRecoveredHighWater(recovered) == model!.installRecoveredHighWater(recovered),
          "committed-result-differs")
      case 6:
        evaluation.edge("committed:admission")
        let sector = boundarySector(a, volume: volume)
        evaluation.require(actual!.admitsAnchorWrite(sector) == model!.admitsAnchorWrite(sector),
          "committed-admission-differs")
        evaluation.require(actual!.admitsTransactionWrite(sector) == model!.admitsTransactionWrite(sector),
          "committed-admission-differs")
        evaluation.require(actual!.admitsUncommittedOverwrite(sector) == model!.admitsUncommittedOverwrite(sector),
          "committed-admission-differs")
        let first = boundarySector(b, volume: volume)
        let count = boundarySectorCount(a >> 16, volume: volume)
        evaluation.require(actual!.admitsDiscard(first: first, count: count)
          == model!.admitsDiscard(first: first, count: count), "committed-admission-differs")
      default:
        evaluation.edge("committed:reserved")
        let lease: TRFSJournalExtentLease
        if !leases.isEmpty, flavor & 1 == 0 {
          lease = leases[Int(a % UInt64(leases.count))]
        } else {
          lease = TRFSJournalExtentLease(
            first: boundarySector(a, volume: volume), sectors: boundarySectorCount(b, volume: volume),
            mount: 1 + ((a >> 8) % 4))
        }
        let sector = boundarySector(b >> 16, volume: volume)
        let mount = (a >> 32) % 6
        evaluation.require(
          actual!.admitsReservedWrite(sector, lease: lease, mount: mount)
            == model!.admitsReservedWrite(sector: sector, lease: lease, mount: mount),
          "committed-admission-differs")
      }
      compareState()
    }
    return evaluation
  }

  public static func seeds() -> [[UInt8]] {
    func word(_ value: UInt64) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u64(value)
      return writer.bytes
    }
    func script(_ mode: UInt8, _ shape: UInt8, _ body: [[UInt8]]) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(mode)
      writer.u8(shape)
      for part in body { writer.append(part) }
      return writer.bytes
    }
    func operation(_ op: UInt8, _ flavor: UInt8 = 0, a: UInt64 = 0, b: UInt64 = 0) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(op)
      writer.u8(flavor)
      writer.u64(a)
      writer.u64(b)
      return writer.bytes
    }

    // Anchor codec: a valid generation-2 slot-0 anchor, its torn form, a
    // checksum-valid malformed reserved byte, and the blank anchor.
    let validAnchor = script(0, 0, [
      word(5), word(0), word(2), word(2 << 8), word(4 << 16), word(0),
    ])
    let tornAnchor = script(0, 0, [
      word(5), word(0), word(2), word(2 << 8), word(4 << 16), word(4 << 32),
    ])
    let malformedAnchor = script(0, 0, [
      word(5), word(0), word(2), word(2 << 8), word(4 << 16), word(0x80),
    ])
    let blankAnchor = script(0, 1, [word(5), word(0), word(2), word(2 << 8), word(4 << 16), word(0)])

    // Recovery: generation 2 valid in slot 0, slot 1 blank; then a checksum-
    // valid malformed newer anchor; then a read failure at the second anchor.
    var recoveryValidBody = [word(5)]
    recoveryValidBody += [word(1), word(2), word(2 << 8), word(0), word(1), word(2 << 8), word(0), word(0)]
    let recoveryValid = script(1, 0, recoveryValidBody)
    var recoveryMalformedBody = recoveryValidBody
    recoveryMalformedBody[4] = word(4)  // slot-1 kind: checksum-valid malformed
    let recoveryMalformed = script(1, 0, recoveryMalformedBody)
    var recoveryReadFailBody = recoveryValidBody
    recoveryReadFailBody[7] = word(2)
    let recoveryReadFail = script(1, 0, recoveryReadFailBody)

    // Committed sectors: begin, append and publish on an eight-sector volume.
    let committed = script(2, 0, [
      word(5), word(2 << 8), [3], operation(0), operation(1), operation(3),
    ])

    // Committer: format a blank volume, publish one sector and reboot into
    // it; then the same publication cut before flush, after flush, before the
    // durable anchor and after it. Shape 0 is volume 4/blank; shape 5 is
    // volume 8/preformatted generation 1.
    func committerSeed(shape: UInt8, cut: UInt64, operations: [[UInt8]]) -> [UInt8] {
      var body = [word(cut), [UInt8(operations.count)]]
      body += operations
      return script(3, shape, body)
    }
    let formatPublish = committerSeed(shape: 0, cut: 0, operations: [
      operation(7), operation(0), operation(1), operation(3), operation(6),
    ])
    let publishFormatted = committerSeed(shape: 5, cut: 0, operations: [
      operation(0), operation(1), operation(3), operation(6),
    ])
    let cutBeforeFlush = committerSeed(shape: 5, cut: 3, operations: [
      operation(0), operation(1), operation(3), operation(6),
    ])
    let cutAfterFlush = committerSeed(shape: 5, cut: 4, operations: [
      operation(0), operation(1), operation(3), operation(6),
    ])
    let cutBeforeDurable = committerSeed(shape: 5, cut: 5, operations: [
      operation(0), operation(1), operation(3), operation(6),
    ])
    let cutAfterDurable = committerSeed(shape: 5, cut: 6, operations: [
      operation(0), operation(1), operation(3), operation(6),
    ])

    return [
      validAnchor, tornAnchor, malformedAnchor, blankAnchor,
      recoveryValid, recoveryMalformed, recoveryReadFail,
      committed,
      formatPublish, publishFormatted, cutBeforeFlush, cutAfterFlush,
      cutBeforeDurable, cutAfterDurable,
    ]
  }
}
