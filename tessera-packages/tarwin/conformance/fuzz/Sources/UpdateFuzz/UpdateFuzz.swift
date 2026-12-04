import FuzzCore
import TarwinBoot
import TarwinUpdate

/// Malformed-input harness for the update path (Tarwin sections 29 and 33):
/// everything here arrives from a download server or lies on storage that a
/// power cut interrupted, before the update service has checked anything.
///
/// Byte 0 picks the surface:
///
///   0  a train manifest, decoded, re-encoded and asked for its update path
///   1  a system image delta stream
///   2  the delta writer, given an arbitrary extent and output size
///   3  a train installation with one artifact tampered and stores that fail
///   4  a download from a transport that stalls, lies and corrupts
///   5  slot volumes and boot-set partitions on tampered and interrupted media
///   6  the download record journal and its staging on tearing, faulting storage
///   7  the HTTP server a train is downloaded from
public enum UpdateFuzz: FuzzTarget {
  public static let name = "update"
  public static let surface = "train-manifest-delta-install-download-volumes-journal-http"
  public static let maximumInputBytes = 160
  public static let failureVocabulary = [
    "manifest-accepted-malformed", "sound-manifest-refused", "manifest-fields-differ",
    "manifest-not-canonical", "manifest-encode-wrote-outside", "update-path-differs",
    "delta-accepted-malformed", "sound-delta-refused", "delta-extent-differs",
    "delta-sectors-differ", "delta-visit-continued",
    "extent-validity-differs", "writer-accepted-bad-extent", "sound-writer-refused",
    "writer-finished-incomplete", "writer-finish-differs", "writer-overran",
    "writer-output-differs", "writer-wrote-outside",
    "installed-unverified", "slot-touched-before-verification", "running-slot-written",
    "pending-update-overwritten", "armed-without-snapshot", "armed-without-boot-set-readback",
    "corrupt-boot-set-readback-accepted", "fallback-slot-changed", "installed-unarmed",
    "sound-train-refused", "install-path-differs", "snapshot-extent-differs",
    "snapshot-written-outside-installation", "delta-sectors-misapplied",
    "snapshot-sealed-incomplete", "snapshot-published-unsealed", "installation-not-discarded",
    "unauthenticated-boot-set-undiagnosed", "rollback-undiagnosed",
    "download-accepted-tiny-staging", "transport-buffer-outside-staging",
    "download-chunk-exceeded", "download-offset-not-resumed", "transport-overclaim-accepted",
    "interruption-misreported", "download-complete-with-wrong-bytes", "staged-before-complete",
    "sound-download-not-completed", "unsigned-manifest-followed", "oversized-train-downloaded",
    "download-wrote-outside-staging", "download-refusal-differs",
    "download-asked-other-edition", "volume-formatted-for-delta", "download-read-before-asking",
    "volume-state-unhashed", "volume-state-outside-media", "volume-head-unauthenticated",
    "volume-older-snapshot-selected", "sound-volume-refused", "volume-buffer-misused",
    "append-onto-wrong-base", "present-without-target", "volume-scratch-accepted",
    "boot-set-read-differs", "boot-set-write-unreadable", "sound-boot-set-unreadable",
    "bystander-file-changed", "volume-walk-unbounded", "running-slot-media-written", "volume-neither-old-nor-new",
    "published-snapshot-incomplete", "boot-set-partition-mixed", "armed-before-durable",
    "sound-install-refused", "interrupted-install-not-retryable",
    "journal-staged-not-durable", "journal-generation-went-back", "journal-write-differs",
    "journal-load-differs", "journal-record-invented", "journal-backing-misused",
    "http-read-unbounded", "http-read-outside-buffer", "http-body-count-differs",
    "http-body-bytes-differ", "sound-read-differs", "http-failure-unreported",
    "http-write-outside-buffer", "http-source-refused-sound-arguments",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 8 {
    case 0: return manifestCase(&bytes)
    case 1: return deltaCase(&bytes)
    case 2: return writerCase(&bytes)
    case 3: return installCase(&bytes)
    case 4: return downloadCase(&bytes)
    case 5: return volumeCase(&bytes)
    case 6: return journalCase(&bytes)
    default: return httpCase(&bytes)
    }
  }

  // MARK: The train the harness ships

  static let kernel: [UInt8] = (0..<32).map { 0x40 + UInt8($0) }
  static let table: [UInt8] = (0..<32).map { 0x80 + UInt8($0) }
  static let signature: [UInt8] = (0..<64).map { UInt8(truncatingIfNeeded: 0xa5 ^ ($0 &* 7)) }

  /// One train's artifacts, built and hashed by the harness.
  struct Fixture: Sendable {
    let baseTail: UInt64 = 4
    /// Volume sectors 2 and 3; sector 3 is the base's head record.
    let baseSectors: [[UInt8]]
    let baseRoot: [UInt8]
    let sectors: [[UInt8]]
    let head: Int
    let targetRoot: [UInt8]
    let delta: [UInt8]
    let deltaDigest: [UInt8]
    let bootSet: [UInt8]
    let bootSetDigest: [UInt8]
    /// The detached signature stored beside the boot set's archive.
    let bootSignature: [UInt8]
    let bootSignatureDigest: [UInt8]
    let securityVersion: UInt64 = 7

    init(sectors count: Int, bootSetBytes: Int) {
      baseSectors = [UpdateFuzz.sector(0x10, 2), UpdateFuzz.sector(0x11, 3)]
      baseRoot = UpdateFuzz.sha256(baseSectors[1])
      sectors = (0..<count).map { UpdateFuzz.sector(0x20 + UInt8($0), 4 + UInt64($0)) }
      head = count - 1
      targetRoot = UpdateFuzz.sha256(sectors[head])
      delta = UpdateFuzz.delta(baseTail: 4, baseRoot: baseRoot, sectors: sectors, head: head)
      deltaDigest = UpdateFuzz.sha256(delta)
      bootSet = (0..<bootSetBytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
      bootSetDigest = UpdateFuzz.sha256(bootSet)
      bootSignature = (0..<72).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ bootSetBytes) }
      bootSignatureDigest = UpdateFuzz.sha256(bootSignature)
    }

    var targetTail: UInt64 { baseTail + UInt64(sectors.count) }

    /// The manifest of the train as it is published for `slot`.
    func manifest(flags: UInt8, window: [Train], slot: UInt8 = 1) -> [UInt8] {
      UpdateFuzz.manifest(
        flags: flags, window: window, securityVersion: securityVersion,
        bootSetSize: UInt64(bootSet.count), bootSetDigest: bootSetDigest,
        kernel: UpdateFuzz.kernel, table: UpdateFuzz.table, base: baseRoot, target: targetRoot,
        deltaSize: UInt64(delta.count), deltaDigest: deltaDigest,
        bootSignatureSize: UInt64(bootSignature.count), bootSignatureDigest: bootSignatureDigest,
        slot: slot)
    }
  }

  static let full = Fixture(sectors: 2, bootSetBytes: 5000)
  static let small = Fixture(sectors: 1, bootSetBytes: 300)

  static func window(start: Int, count: Int) -> [Train] {
    (0..<count).map { train(start + 1 + $0) }
  }

  /// A running system picked relative to a window that starts at `start`.
  static func running(_ selector: UInt8, start: Int, count: Int) -> Running {
    let steps: Int
    switch selector & 7 {
    case 1: steps = start + 1
    case 2: steps = start
    case 3: steps = start + count
    case 4: steps = start + count + 1
    default: steps = start + max(count, 1) - 1
    }
    var kernel = UpdateFuzz.kernel
    var table = UpdateFuzz.table
    if selector & 8 != 0 { kernel[5] ^= 1 }
    if selector & 16 != 0 { table[31] ^= 0x80 }
    return Running(
      train: train(steps), slot: selector & 64 != 0 ? 1 : 0, kernel: kernel, table: table,
      softReboot: selector & 32 == 0)
  }

  static func buffer<R>(_ bytes: [UInt8], _ body: (UnsafeRawBufferPointer) -> R) -> R {
    bytes.withUnsafeBytes(body)
  }

  // MARK: Surface 0: the train manifest

  static func manifestCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let flagByte = bytes.u8()
    let count = Int(bytes.u8() % 54)
    let start = Int(bytes.u8() % 8)
    let selector = bytes.u8()
    var m = small.manifest(
      flags: flagByte & 0x80 != 0 ? flagByte : flagByte & 7, window: window(start: start, count: count))
    let patches = Int(bytes.u8() % 4)
    for _ in 0..<patches {
      let field = manifestFields[Int(bytes.u8()) % manifestFields.count]
      put(&m, word(&bytes), at: field.at, width: field.width)
    }
    let cut = bytes.u8()
    switch cut >> 6 {
    case 1: m.removeLast(1 + Int(cut & 63) * 8)
    case 2: m += [UInt8](repeating: 0, count: 1 + Int(cut & 63))
    case 3: m += [UInt8](repeating: cut, count: 1 + Int(cut & 63))
    default: break
    }
    let rule = manifestRule(m)
    let decoded = buffer(m) { TrainManifest(decoding: $0) }
    guard let decoded else {
      var result = FuzzEvaluation(outcome: "manifest:refused")
      result.edge("manifest:refused:\(rule ?? "none")")
      result.require(rule != nil, "sound-manifest-refused")
      return result
    }
    var result = FuzzEvaluation(outcome: "manifest:accepted")
    guard rule == nil else {
      result.fail("manifest-accepted-malformed")
      result.edge("manifest:accepted:\(rule ?? "")")
      return result
    }
    let entries = Int(m[11])
    var same =
      decoded.train == version(manifestTrain(m, 8)) && decoded.window.count == entries
      && decoded.kernelChanged == (m[5] & 1 != 0) && decoded.firmwareChanged == (m[5] & 2 != 0)
      && decoded.tarbootChanged == (m[5] & 4 != 0)
      && decoded.securityVersion == little(m, 16, 8) && decoded.bootSetSize == little(m, 24, 8)
      && decoded.deltaSize == little(m, 192, 8) && decoded.slot.rawValue == m[15]
      && decoded.bootSetSignatureSize == little(m, 388, 4)
      && UpdateFuzz.bytes(decoded.bootSetSignatureDigest) == Array(m[392..<424])
      && UpdateFuzz.bytes(decoded.bootSetDigest) == Array(m[32..<64])
      && UpdateFuzz.bytes(decoded.kernelDigest) == Array(m[64..<96])
      && UpdateFuzz.bytes(decoded.systemCallTable) == Array(m[96..<128])
      && UpdateFuzz.bytes(decoded.baseRoot) == Array(m[128..<160])
      && UpdateFuzz.bytes(decoded.targetRoot) == Array(m[160..<192])
      && UpdateFuzz.bytes(decoded.deltaDigest) == Array(m[200..<232])
    if decoded.window.count == entries {
      for index in 0..<entries
      where decoded.window[index] != version(manifestTrain(m, 232 + 3 * index)) {
        same = false
      }
    }
    if entries >= 2 {
      same = same && decoded.previousTrain == version(manifestTrain(m, 12))
    } else {
      same = same && decoded.previousTrain == nil
    }
    result.require(same, "manifest-fields-differ")

    var out = [UInt8](repeating: 0xee, count: 512 + 32)
    let wrote = out.withUnsafeMutableBytes {
      decoded.encode(into: UnsafeMutableRawBufferPointer(rebasing: $0[16..<528]))
    }
    result.require(wrote && Array(out[16..<528]) == m, "manifest-not-canonical")
    let short = out.withUnsafeMutableBytes {
      decoded.encode(into: UnsafeMutableRawBufferPointer(rebasing: $0[16..<527]))
    }
    result.require(
      !short && zeroOrFill(out, 0..<16) && zeroOrFill(out, 528..<544)
        && Array(out[16..<528]) == m, "manifest-encode-wrote-outside")

    let run = running(selector, start: start, count: entries)
    if let system = runningSystem(run) {
      let expected = path(m, run)
      result.edge("manifest:path:\(expected):window\(min(entries, 3))")
      result.require(
        pathNumber(updatePath(manifest: decoded, running: system)) == expected,
        "update-path-differs")
    }
    return result
  }

  static func zeroOrFill(_ bytes: [UInt8], _ range: Range<Int>) -> Bool {
    for index in range where bytes[index] != 0xee { return false }
    return true
  }

  // MARK: Surface 1: the system image delta

  static func deltaCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let shape = bytes.u8()
    let count = 1 + Int(shape % 3)
    let head = Int(shape >> 2) % count
    let sectors = (0..<count).map { sector(0x30 + UInt8($0), 9 + UInt64($0)) }
    let tail = word(&bytes)
    var d = delta(
      baseTail: tail == 0 ? 4 : tail, baseRoot: shape & 0x80 != 0 ? zeroRoot : small.baseRoot,
      sectors: sectors, head: head)
    let patches = Int(bytes.u8() % 3)
    for _ in 0..<patches {
      let field = deltaFields[Int(bytes.u8()) % deltaFields.count]
      put(&d, word(&bytes), at: field.at, width: field.width)
    }
    let flip = bytes.u8()
    if flip != 0 {
      let at = Int(word(&bytes) % UInt64(d.count))
      d[at] ^= flip
    }
    let cut = bytes.u8()
    switch cut >> 5 {
    case 1: d.removeLast(min(d.count, 1 + Int(cut & 31)))
    case 2: d.removeLast(min(d.count, 4096))
    case 3: d += [UInt8](repeating: cut, count: 1 + Int(cut & 31))
    case 4: d += sector(cut, 77)
    case 5: d.removeLast(min(d.count, 96 + Int(cut & 31)))
    default: break
    }
    let rule = deltaRule(d)
    var result = FuzzEvaluation(outcome: "delta:pending")
    buffer(d) { raw in
      guard let view = SystemDelta(raw) else {
        result = FuzzEvaluation(outcome: "delta:refused")
        result.edge("delta:refused:\(rule ?? "none")")
        result.require(rule != nil, "sound-delta-refused")
        return
      }
      result = FuzzEvaluation(outcome: "delta:accepted")
      guard rule == nil else {
        result.fail("delta-accepted-malformed")
        result.edge("delta:accepted:\(rule ?? "")")
        return
      }
      let found = extent(d)
      result.edge("delta:sectors\(found.targetTail - found.baseTail)")
      result.require(
        view.extent == found.value && view.sectorCount == found.targetTail - found.baseTail
          && view.baseRoot == digest(found.baseRoot) && view.targetRoot == digest(found.targetRoot),
        "delta-extent-differs")
      var next = found.baseTail
      var same = true
      let all = view.forEachSector { index, sector in
        let at = 96 + Int(next - found.baseTail) * 4096
        if index != next || sector.count != 4096 || at + 4096 > d.count
          || Array(sector) != Array(d[at..<(at + 4096)])
        {
          same = false
          return false
        }
        next += 1
        return true
      }
      result.require(same && all && next == found.targetTail, "delta-sectors-differ")
      // A visitor that refuses sector `stop` sees nothing after it.
      let stop = Int(shape >> 4 & 3) % Int(found.targetTail - found.baseTail)
      var visits = 0
      let finished = view.forEachSector { _, _ in
        visits += 1
        return visits <= stop
      }
      result.require(!finished && visits == stop + 1, "delta-visit-continued")
    }
    return result
  }

  static let zeroRoot = [UInt8](repeating: 0, count: 32)

  // MARK: Surface 2: the delta writer

  static func writerCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let baseTail = word(&bytes)
    let length = word(&bytes)
    let headOffset = word(&bytes)
    let roots = bytes.u8()
    let sizing = bytes.u8()
    let targetTail = baseTail &+ length
    let count = length <= 3 ? Int(length) : 0
    let sectors = (0..<max(count, 1)).map { sector(0x50 + UInt8($0), 21 + UInt64($0)) }
    let head = baseTail &+ headOffset
    let trueRoot = headOffset < UInt64(count) ? sha256(sectors[Int(headOffset)]) : kernel
    let targetRoot: [UInt8]
    switch roots & 3 {
    case 1: targetRoot = zeroRoot
    case 2: targetRoot = small.baseRoot
    case 3: targetRoot = table
    default: targetRoot = trueRoot
    }
    let e = Extent(
      baseTail: baseTail, baseRoot: roots & 4 != 0 ? zeroRoot : small.baseRoot, head: head,
      targetRoot: targetRoot, targetTail: targetTail)
    var result = FuzzEvaluation(outcome: "writer:pending")
    let sound = e.rule == nil
    let fits = sound && length <= 3
    let exact = 96 + count * 4096
    var size = fits ? exact : 96
    switch sizing & 3 {
    case 1: size -= 1
    case 2: size += 1
    case 3: size = fits ? 96 : 96 + 4096
    default: break
    }
    result.require(e.value.valid == sound, "extent-validity-differs")
    if fits { result.require(e.value.byteCount == exact, "extent-validity-differs") }
    if !sound { result.require(e.value.byteCount == nil, "extent-validity-differs") }

    var storage = [UInt8](repeating: 0xee, count: size + 32)
    storage.withUnsafeMutableBytes { raw in
      let output = UnsafeMutableRawBufferPointer(rebasing: raw[16..<(16 + size)])
      guard var writer = SystemDeltaWriter(output: output, extent: e.value) else {
        result = FuzzEvaluation(outcome: "writer:refused", failures: result.failures)
        result.edge("writer:refused:\(e.rule ?? (fits ? "size" : "large"))")
        result.require(!(fits && size == exact), "sound-writer-refused")
        return
      }
      result = FuzzEvaluation(outcome: "writer:accepted", failures: result.failures)
      guard fits, size == exact else {
        result.fail("writer-accepted-bad-extent")
        return
      }
      var good = true
      for (index, sector) in sectors.enumerated() {
        good = good && !writer.finish() && writer.next == baseTail + UInt64(index)
        let cutSector = Array(sector.dropLast())
        good = good && !UpdateFuzz.buffer(cutSector) { writer.append($0) }
        good = good && UpdateFuzz.buffer(sector) { writer.append($0) }
      }
      result.require(good, "writer-finished-incomplete")
      result.require(
        !UpdateFuzz.buffer(sectors[0]) { writer.append($0) } && writer.nextSector() == nil,
        "writer-overran")
      let matches = targetRoot == trueRoot
      result.edge("writer:finished:\(matches)")
      result.require(writer.finish() == matches, "writer-finish-differs")
    }
    if result.outcome == "writer:accepted", fits, size == exact {
      var expected = delta(
        baseTail: baseTail, baseRoot: e.baseRoot, sectors: sectors, head: Int(headOffset))
      expected.replaceSubrange(56..<88, with: targetRoot)
      result.require(Array(storage[16..<(16 + size)]) == expected, "writer-output-differs")
    }
    result.require(
      zeroOrFill(storage, 0..<16) && zeroOrFill(storage, (16 + size)..<(size + 32)),
      "writer-wrote-outside")
    return result
  }

  // MARK: Seeds

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Manifests: flags, window count, start, running selector, patches, cut.
    for flags: UInt8 in [0, 1, 2, 4, 7] {
      for selector: UInt8 in [0, 1, 2, 3, 8, 16, 32, 34] {
        out.append([0, flags, 3, 2, selector, 0, 0])
      }
    }
    out.append([0, 1, 1, 0, 2, 0, 0])
    out.append([0, 0, 1, 0, 2, 0, 0])
    out.append([0, 1, 52, 0, 0, 0, 0])
    out.append([0, 1, 53, 0, 0, 0, 0])
    out.append([0, 1, 0, 0, 0, 0, 0])
    out.append([0, 0x88, 3, 0, 0, 0, 0])
    for field in 0..<manifestFields.count {
      out.append([0, 1, 3, 1, 0, 1, UInt8(field), 0, 0])
      out.append([0, 1, 3, 1, 0, 1, UInt8(field), 0x41, 0x07, 0])
      out.append([0, 1, 3, 1, 0, 1, UInt8(field), 0xa8, 0])
    }
    out.append([0, 1, 3, 1, 0, 0, 0x41])
    out.append([0, 1, 3, 1, 0, 0, 0x81])
    out.append([0, 1, 3, 1, 0, 0, 0xc1])
    // Deltas: shape, base tail, patches, flip, cut.
    for shape: UInt8 in [0, 1, 2, 5, 6, 0x80, 0x12, 0x26] {
      out.append([1, shape, 0, 0, 0, 0])
      out.append([1, shape, 2, 0, 0, 0])
      out.append([1, shape, 1, 0, 0, 0])
    }
    for field in 0..<deltaFields.count {
      out.append([1, 2, 0, 1, UInt8(field), 0, 0, 0])
      out.append([1, 2, 0, 1, UInt8(field), 5, 0, 0])
      out.append([1, 2, 0, 1, UInt8(field), 0xa8, 0, 0])
    }
    out.append([1, 2, 0, 0, 1, 0x40, 100, 0])
    out.append([1, 6, 0, 0, 1, 0x60, 100, 0])
    out.append([1, 1, 0, 0, 1, 0x50, 100, 0])
    for cut: UInt8 in [0x21, 0x40, 0x61, 0x80, 0xa1] { out.append([1, 2, 0, 0, 0, cut]) }
    // Writers: base tail, length, head offset, roots, sizing.
    for length: UInt8 in [0, 1, 2, 3, 4] {
      for sizing: UInt8 in [0, 1, 2, 3] { out.append([2, 4, length, 0, 0, sizing]) }
    }
    for roots: UInt8 in [1, 2, 3, 4] { out.append([2, 4, 2, 1, roots, 0]) }
    out.append([2, 1, 2, 0, 0, 0])
    out.append([2, 4, 2, 2, 0, 0])
    out.append([2, 0xa8, 2, 0, 0, 0])
    out.append([2, 4, 0xa8, 0, 0, 0])
    out.append([2, 4, 0xa3, 0, 0, 0])
    // The record journal: step count, then operations. Operation bytes are
    // 0,1 staged (start, length, fill follow), 2-5 a record, 6 a discard,
    // 7 a load (a cut choice follows), 8 a power cut, 9 a restart, anything
    // else a fault injection (a kind byte follows; a count byte for reads).
    // A record, then a load that answers it.
    out.append([6, 20, 2, 7, 0, 9])
    // A load of an empty journal.
    out.append([6, 20, 7, 0, 9])
    // A record, a discard, a load that finds the tombstone.
    out.append([6, 20, 2, 6, 7, 0, 9])
    // Staged bytes, then a record naming them.
    out.append([6, 20, 0, 4, 8, 0x55, 2, 9])
    // A failed write refuses the record.
    out.append([6, 20, 10, 1, 2, 9])
    // A failed flush leaves the write unflushed; the cut tears it byte by byte.
    out.append([6, 20, 10, 2, 2, 8, 4, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 9])
    // The same tear at a byte boundary and at sector granularity.
    out.append([6, 20, 10, 2, 2, 8, 2, 40, 9])
    out.append([6, 20, 10, 2, 2, 8, 3, 0, 9])
    // A cut between two generations: the older one answers the load.
    out.append([6, 20, 2, 2, 8, 1, 7, 0, 9])
    // A restart continues the generations.
    out.append([6, 20, 2, 9, 2, 7, 0, 9])
    // A faulted slot read skips the slot in the load.
    out.append([6, 20, 2, 10, 0, 0, 7, 0, 9])
    // Power cut between the operations of a download's life.
    out.append([6, 31, 0, 2, 12, 0x31, 8, 0, 2, 8, 2, 200, 9, 7, 0, 6, 7, 0, 9])
    // The HTTP server: object size, slot, asked offset, read length, then
    // the response templates, fragments, faults and reads of the case.
    // The sound answer fragmented three ways and read whole.
    out.append([7, 40, 0, 0, 20, 3, 3, 3, 1, 1, 1, 0, 0, 20])
    // A wrong range, then a sound answer.
    out.append([7, 40, 0, 0, 20, 0, 0, 1, 1, 1, 0, 0, 20])
    // A mutated head.
    out.append([7, 40, 0, 0, 20, 4, 1, 5, 1, 1, 1, 0, 0, 20])
    // A coded answer, a missing object, a wrong status.
    out.append([7, 40, 0, 0, 20, 7, 1, 3, 5, 1, 1, 1, 0, 0, 20])
    // A body that ends early, then reads past the object's end.
    out.append([7, 40, 0, 0, 20, 6, 3, 2, 2, 1, 1, 1, 0, 0, 20])
    // Faults in open, send and receive.
    out.append([7, 40, 0, 0, 20, 3, 3, 3, 1, 1, 1, 3, 0, 20])
    out.append([7, 40, 0, 0, 20, 3, 3, 3, 1, 1, 1, 2, 0, 20])
    out.append([7, 40, 0, 0, 20, 3, 3, 3, 1, 1, 1, 1, 1, 20])
    // A sound read and then one the server says there is no object for.
    out.append([7, 40, 0, 0, 10, 3, 1, 3, 0, 1, 1, 1, 0, 0, 1, 0, 0, 5, 0])
    out += installSeeds() + downloadSeeds() + volumeSeeds()
    return out
  }
}
