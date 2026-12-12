import FuzzCore
import TarwinProbe

/// One declared map as the harness writes and reads it.
struct MapDeclaration: Equatable {
  var kind: UInt8
  var capacity: UInt64
  var elementSize: UInt64

  /// Valid under every reading: inside section 32 and inside the package's
  /// own shape decisions (PR-007 and the ring record sizes).
  var plain: Bool {
    guard capacity >= 1, capacity <= ProbeFuzz.mapEntryLimit, elementSize >= 1 else { return false }
    switch kind {
    case 1, 3: return true
    case 2: return elementSize == 24
    case 4:
      return capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
        && [8, 16, 24, 32].contains(elementSize)
    default: return false
    }
  }

  var shape: ProbeMapShape? {
    guard let kind = ProbeMapKind(rawValue: kind) else { return nil }
    return ProbeMapShape(kind: kind, capacity: capacity, elementSize: elementSize)
  }
}

extension ProbeFuzz {
  // MARK: Manifest bytes

  static func manifestBytes(
    hook: UInt8, architecture: UInt8, year: UInt8, month: UInt8, week: UInt8, hardening: UInt64,
    cost: UInt64, identifier: UInt64, mapCount: UInt8, maps: [MapDeclaration]
  ) -> [UInt8] {
    var out = FuzzWriter()
    out.append([84, 80, 77, 70, 1, hook, architecture, mapCount, year, month, week, 0])
    out.u64(hardening)
    out.u64(cost)
    out.u64(identifier)
    out.u32(0)
    for map in maps {
      out.append([map.kind, 0, 0, 0, 0, 0, 0, 0])
      out.u64(map.capacity)
      out.u64(map.elementSize)
    }
    return out.bytes
  }

  static func declarations(_ manifest: [UInt8]) -> [MapDeclaration] {
    var out: [MapDeclaration] = []
    var at = 40
    while at + 24 <= manifest.count {
      out.append(
        MapDeclaration(
          kind: manifest[at], capacity: little(manifest, at + 8, 8),
          elementSize: little(manifest, at + 16, 8)))
      at += 24
    }
    return out
  }

  /// The harness's own reading of a manifest: the property an accepted one
  /// would violate, and whether a refusal of it is a defect.
  static func manifestVerdict(
    _ m: [UInt8], architecture: ProbeArchitecture, hardening: UInt64
  ) -> (violation: String?, sound: Bool) {
    guard m.count >= 40, m[0] == 84, m[1] == 80, m[2] == 77, m[3] == 70, m[4] == 1,
      m[5] >= 1, m[5] <= 11, m[11] == 0, m[36] | m[37] | m[38] | m[39] == 0, m[7] <= 64,
      m.count == 40 + 24 * Int(m[7]), little(m, 28, 8) != 0, little(m, 20, 8) != 0
    else { return ("manifest-not-canonical", false) }
    if m[6] != architecture.rawValue || m[8] != train.year || m[9] != train.month
      || m[10] != train.week || little(m, 12, 8) != hardening
    {
      return ("manifest-wrong-target", false)
    }
    if little(m, 20, 8) > instructionLimit { return ("manifest-over-instruction-limit", false) }
    var sound = true
    for (index, map) in declarations(m).enumerated() {
      let at = 40 + 24 * index
      if map.kind < 1 || map.kind > 4 || m[(at + 1)..<(at + 8)].contains(where: { $0 != 0 })
        || map.capacity == 0 || map.elementSize == 0
      {
        return ("manifest-not-canonical", false)
      }
      if map.capacity > mapEntryLimit { return ("manifest-map-over-capacity", false) }
      if !map.plain { sound = false }
    }
    return (nil, sound)
  }

  static func checkManifest(
    _ m: [UInt8], architecture: ProbeArchitecture, hardening: UInt64,
    _ evaluation: inout FuzzEvaluation
  ) -> ProbeManifest? {
    let verdict = manifestVerdict(m, architecture: architecture, hardening: hardening)
    let read: (UInt64) -> UInt8 = { $0 < UInt64(m.count) ? m[Int($0)] : 0 }
    guard
      let parsed = parseProbeManifest(
        UInt64(m.count), read, architecture: architecture, hardening: hardening, train: train)
    else {
      evaluation.require(!verdict.sound, "valid-manifest-refused")
      evaluation.edge("manifest:refused:\(verdict.violation ?? "shape")")
      return nil
    }
    if let violation = verdict.violation {
      evaluation.fail(violation)
      return parsed
    }
    let maps = declarations(m)
    var same =
      parsed.hook.rawValue == m[5] && parsed.architecture == architecture
      && parsed.hookIdentifier == little(m, 28, 8) && parsed.worstCaseCost == little(m, 20, 8)
      && parsed.hardening == hardening && parsed.mapCount == UInt64(maps.count)
      && parsed.byteCount == UInt64(m.count) && parsed.train == train
      && parsed.map(UInt64(maps.count), read: read) == nil
    for (index, map) in maps.enumerated() {
      same = same && parsed.map(UInt64(index), read: read) == map.shape
    }
    evaluation.require(same, "manifest-fields-differ")
    evaluation.edge("manifest:accepted:maps:\(min(maps.count, 3)):\(Set(maps.map(\.kind)).sorted())")
    return parsed
  }

  static func manifest(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "manifest")
    let mode = bytes.u8()
    let architecture = architectures[Int(bytes.u8() % 3)]
    let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
    var m: [UInt8]
    if mode & 1 == 1 {
      m = bytes.rest()
    } else {
      let hook = bytes.u8()
      let target = bytes.u8()
      let year = bytes.u8()
      let month = bytes.u8()
      let week = bytes.u8()
      let flip = bytes.u8()
      let cost = word(&bytes)
      let identifier = word(&bytes)
      let count = mode & 2 == 0 ? bytes.u8() % 6 : bytes.u8() % 70
      var described: [MapDeclaration] = []
      for _ in 0..<min(Int(count), 6) {
        described.append(
          MapDeclaration(kind: bytes.u8(), capacity: word(&bytes), elementSize: word(&bytes)))
      }
      var maps: [MapDeclaration] = []
      for index in 0..<Int(count) where !described.isEmpty {
        maps.append(described[index % described.count])
      }
      m = manifestBytes(
        hook: hook, architecture: target, year: year, month: month, week: week,
        hardening: flip == 0 ? hardening : hardening ^ (1 << UInt64(flip % 64)), cost: cost,
        identifier: identifier, mapCount: count, maps: maps)
      if mode & 4 != 0 { m.removeLast(min(m.count, Int(bytes.u8() % 8) + 1)) }
      if mode & 8 != 0 { m += [UInt8](repeating: 0, count: Int(bytes.u8() % 8) + 1) }
    }
    if m.count > 2048 { m.removeLast(m.count - 2048) }
    if checkManifest(m, architecture: architecture, hardening: hardening, &evaluation) != nil {
      evaluation.outcome = "manifest:accepted"
      evaluation.edge("outcome:manifest:accepted")
    } else {
      evaluation.outcome = "manifest:refused"
      evaluation.edge("outcome:manifest:refused")
    }
    return evaluation
  }

  static func soundManifest(
    _ architecture: ProbeArchitecture, hook: ProbeHook = .tracepoint, cost: UInt64 = 1000,
    identifier: UInt64 = 7, maps: [MapDeclaration] = []
  ) -> [UInt8] {
    manifestBytes(
      hook: hook.rawValue, architecture: architecture.rawValue, year: train.year,
      month: train.month, week: train.week,
      hardening: ProbeHardeningPolicy.minimumWord(for: architecture), cost: cost,
      identifier: identifier, mapCount: UInt8(maps.count), maps: maps)
  }

  static func manifestSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    let maps = [
      MapDeclaration(kind: 1, capacity: 16, elementSize: 8),
      MapDeclaration(kind: 2, capacity: 64, elementSize: 24),
      MapDeclaration(kind: 3, capacity: 4, elementSize: 16),
      MapDeclaration(kind: 4, capacity: 64, elementSize: 32),
    ]
    for (index, architecture) in architectures.enumerated() {
      // Raw bytes: a sound manifest for mutation to damage.
      out.append([0, 1, UInt8(index)] + soundManifest(architecture, hook: .packet, maps: maps))
      out.append([0, 1, UInt8(index)] + soundManifest(architecture))
      // Fields: hook, target, train, hardening flip, cost, identifier, maps.
      let target = architecture.rawValue
      func fields(_ mode: UInt8, _ rest: [UInt8]) -> [UInt8] { [0, mode, UInt8(index)] + rest }
      out.append(fields(0, [5, target, 26, 11, 1, 0, 0x9b, 9, 1, 1, 16, 8]))  // cost 1,000,000
      out.append(fields(0, [5, target, 26, 11, 1, 0, 0x9c, 9, 1, 1, 16, 8]))  // one over
      out.append(fields(0, [5, target, 26, 11, 1, 0, 0, 9, 0]))  // no cost
      out.append(fields(0, [5, target, 26, 11, 1, 0, 40, 0, 0]))  // no hook identifier
      out.append(fields(0, [5, target, 26, 11, 1, 0, 40, 9, 1, 1, 0x9e, 8]))  // 2^24 entries
      out.append(fields(0, [5, target, 26, 11, 1, 0, 40, 9, 1, 1, 0x9f, 8]))  // one over
      out.append(fields(0, [5, target, 26, 11, 1, 0, 40, 9, 1, 1, 0, 8]))  // no capacity
      out.append(fields(0, [5, target, 26, 11, 1, 0, 40, 9, 1, 9, 16, 8]))  // unknown kind
      out.append(fields(0, [5, target, 26, 11, 2, 0, 40, 9, 0]))  // another train
      out.append(fields(0, [5, target % 3 + 1, 26, 11, 1, 0, 40, 9, 0]))  // another target
      out.append(fields(0, [5, target, 26, 11, 1, 3, 40, 9, 0]))  // another hardening word
      out.append(fields(0, [12, target, 26, 11, 1, 0, 40, 9, 0]))  // unknown hook
      out.append(fields(2, [5, target, 26, 11, 1, 0, 40, 9, 64, 1, 16, 8]))  // 64 maps
      out.append(fields(2, [5, target, 26, 11, 1, 0, 40, 9, 65, 1, 16, 8]))  // 65 maps
      out.append(fields(4, [5, target, 26, 11, 1, 0, 40, 9, 1, 1, 16, 8, 0]))  // cut short
      out.append(fields(8, [5, target, 26, 11, 1, 0, 40, 9, 1, 1, 16, 8, 0]))  // trailing bytes
    }
    return out
  }

  // MARK: Native image

  static func machine(_ architecture: ProbeArchitecture) -> UInt16 {
    switch architecture {
    case .aarch64: return 183
    case .x64: return 62
    case .rv64: return 243
    }
  }

  /// The forward-edge landing pads of each architecture: `bti c`, `paciasp`
  /// and `pacibsp`; `endbr64`; `lpad 0`.
  static func landingPads(_ architecture: ProbeArchitecture) -> [[UInt8]] {
    switch architecture {
    case .aarch64: return [[0x5f, 0x24, 0x03, 0xd5], [0x3f, 0x23, 0x03, 0xd5], [0x7f, 0x23, 0x03, 0xd5]]
    case .x64: return [[0xf3, 0x0f, 0x1e, 0xfa]]
    case .rv64: return [[0x17, 0, 0, 0]]
    }
  }

  /// The entry alignment of the target's code model: x64's variable-length
  /// entry needs none, AArch64's fixed-width instructions need a word, and
  /// RV64's compressed-instruction model needs only an even byte (PR-056).
  static func entryAlignmentValid(_ architecture: ProbeArchitecture, _ offset: Int) -> Bool {
    switch architecture {
    case .x64: return true
    case .aarch64: return offset % 4 == 0
    case .rv64: return offset % 2 == 0
    }
  }

  static func landsOnPad(_ image: [UInt8], at offset: Int, _ architecture: ProbeArchitecture) -> Bool {
    guard offset >= 0, offset + 4 <= image.count else { return false }
    if !entryAlignmentValid(architecture, offset) { return false }
    return landingPads(architecture).contains(Array(image[offset..<(offset + 4)]))
  }

  /// The one image the compile service emits for this text, entry and
  /// manifest: headers, zero padding to the text at 0x1000, the manifest on
  /// the next eight-byte boundary, the section names, and the section table.
  static func canonicalImage(
    _ architecture: ProbeArchitecture, text: [UInt8], entry: UInt64, manifest: [UInt8]
  ) -> [UInt8] {
    let names = [UInt8]("\0.text\0.tarwin.probe\0.shstrtab\0".utf8)
    let textEnd = 0x1000 + text.count
    let manifestOffset = (textEnd + 7) & ~7
    let namesOffset = manifestOffset + manifest.count
    let sectionOffset = (namesOffset + names.count + 7) & ~7
    var out = FuzzWriter(count: sectionOffset + 4 * 64)
    out.bytes.replaceSubrange(0..<7, with: [0x7f, 69, 76, 70, 2, 1, 1])
    out.put(3, at: 16, width: 2)
    out.put(UInt64(machine(architecture)), at: 18, width: 2)
    out.put(1, at: 20, width: 4)
    out.put(entry, at: 24, width: 8)
    out.put(64, at: 32, width: 8)
    out.put(UInt64(sectionOffset), at: 40, width: 8)
    out.put(64, at: 52, width: 2)
    out.put(56, at: 54, width: 2)
    out.put(1, at: 56, width: 2)
    out.put(64, at: 58, width: 2)
    out.put(4, at: 60, width: 2)
    out.put(3, at: 62, width: 2)
    // The one load: read and execute, file bytes equal to memory bytes.
    out.put(1, at: 64, width: 4)
    out.put(5, at: 68, width: 4)
    out.put(0x1000, at: 72, width: 8)
    out.put(0x1000, at: 80, width: 8)
    out.put(UInt64(text.count), at: 96, width: 8)
    out.put(UInt64(text.count), at: 104, width: 8)
    out.put(0x1000, at: 112, width: 8)
    out.bytes.replaceSubrange(0x1000..<textEnd, with: text)
    out.bytes.replaceSubrange(manifestOffset..<namesOffset, with: manifest)
    out.bytes.replaceSubrange(namesOffset..<(namesOffset + names.count), with: names)
    func section(
      _ index: Int, name: UInt64, type: UInt64, flags: UInt64, address: UInt64, offset: Int,
      size: Int, alignment: UInt64
    ) {
      let at = sectionOffset + 64 * index
      out.put(name, at: at, width: 4)
      out.put(type, at: at + 4, width: 4)
      out.put(flags, at: at + 8, width: 8)
      out.put(address, at: at + 16, width: 8)
      out.put(UInt64(offset), at: at + 24, width: 8)
      out.put(UInt64(size), at: at + 32, width: 8)
      out.put(alignment, at: at + 48, width: 8)
    }
    section(1, name: 1, type: 1, flags: 6, address: 0x1000, offset: 0x1000, size: text.count, alignment: 16)
    section(2, name: 7, type: 1, flags: 0, address: 0, offset: manifestOffset, size: manifest.count, alignment: 8)
    section(3, name: 21, type: 3, flags: 0, address: 0, offset: namesOffset, size: names.count, alignment: 1)
    return out.bytes
  }

  static func image(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var evaluation = FuzzEvaluation(outcome: "image")
    let architecture = architectures[Int(bytes.u8() % 3)]
    let units = 1 + Int(bytes.u8() % 16)
    let entrySelector = bytes.u8()
    let padSelector = bytes.u8()
    let hook = hooks[Int(bytes.u8()) % hooks.count]
    let cost = 1 + word(&bytes) % instructionLimit
    let identifier = word(&bytes) | 1
    let mapCount = Int(bytes.u8() % 3)
    let maps = (0..<mapCount).map {
      MapDeclaration(kind: $0 == 0 ? 1 : 3, capacity: 8, elementSize: 8)
    }
    let manifest = soundManifest(
      architecture, hook: hook, cost: cost, identifier: identifier, maps: maps)

    var text = (0..<(units * 4)).map { UInt8(truncatingIfNeeded: 0x21 &+ $0 &* 7) }
    let entryOffset = entrySelector < 0x80 ? Int(entrySelector) % units * 4 : Int(entrySelector & 0x7f)
    let pads = landingPads(architecture)
    var padded = false
    if entryOffset + 4 <= text.count {
      switch padSelector % 5 {
      case 0, 1, 2:
        text.replaceSubrange(entryOffset..<(entryOffset + 4), with: pads[Int(padSelector % 5) % pads.count])
        padded = entryAlignmentValid(architecture, entryOffset)
      case 3: break
      default:
        let other = architectures[(Int(architecture.rawValue)) % 3]
        text.replaceSubrange(entryOffset..<(entryOffset + 4), with: landingPads(other)[0])
      }
    }
    let entry = UInt64(0x1000 + entryOffset)
    let canonical = canonicalImage(architecture, text: text, entry: entry, manifest: manifest)
    var presented = canonical
    for _ in 0..<Int(bytes.u8() % 6) {
      let at = Int(bytes.u16())
      let change = bytes.u8()
      if at < presented.count { presented[at] ^= change }
    }
    switch bytes.u8() % 4 {
    case 1: presented.removeLast(min(presented.count, Int(bytes.u8()) + 1))
    case 2: presented += [UInt8](repeating: bytes.u8(), count: Int(bytes.u8() % 16) + 1)
    default: break
    }

    var outside = false
    let read: (UInt64) -> UInt8 = { index in
      guard index < UInt64(presented.count) else {
        outside = true
        return 0
      }
      return presented[Int(index)]
    }
    let layout = parseProbeELFImage(
      length: UInt64(presented.count), architecture: architecture, read: read)
    evaluation.require(!outside, "read-outside-image")
    let hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
    let whole = parseProbeImageManifest(
      length: UInt64(presented.count), architecture: architecture, hardening: hardening,
      train: train, read: read)
    evaluation.require(!outside, "read-outside-image")

    guard let layout else {
      evaluation.require(!(padded && presented == canonical), "valid-image-refused")
      evaluation.require(whole == nil, "image-manifest-differs")
      evaluation.outcome = "image:refused"
      evaluation.edge("outcome:image:refused")
      evaluation.edge(presented == canonical ? "image:refused:entry" : "image:refused:damaged")
      return evaluation
    }
    evaluation.outcome = "image:accepted"
    evaluation.edge("outcome:image:accepted")
    evaluation.edge("image:accepted:\(architecture):\(presented == canonical ? "canonical" : "changed")")

    let length = UInt64(presented.count)
    guard layout.executableBytes >= 4, layout.executableBytes <= length,
      0x1000 <= length - layout.executableBytes, layout.manifestLength <= length,
      layout.manifestOffset <= length - layout.manifestLength,
      layout.manifestOffset >= 0x1000 + layout.executableBytes
    else {
      evaluation.fail("image-layout-differs")
      return evaluation
    }
    let textEnd = 0x1000 + layout.executableBytes
    if layout.entry < 0x1000 || layout.entry >= textEnd {
      evaluation.fail("entry-outside-text")
    } else {
      evaluation.require(
        landsOnPad(presented, at: Int(layout.entry), architecture)
          && layout.entry + 4 <= textEnd, "entry-without-landing-pad")
    }
    // Section 13 forbids writable-and-executable memory; a probe is kernel
    // code, so no load of an accepted image may be both.
    let programOffset = little(presented, 32, 8)
    for index in 0..<min(little(presented, 56, 2), 16) {
      let at = programOffset &+ index &* 56
      guard at <= length, 56 <= length - at else { break }
      let flags = little(presented, Int(at) + 4, 4)
      if little(presented, Int(at), 4) == 1 && flags & 3 == 3 {
        evaluation.fail("accepted-writable-code")
      }
    }
    let acceptedManifest = Array(
      presented[Int(layout.manifestOffset)..<Int(layout.manifestOffset + layout.manifestLength)])
    let rebuilt = canonicalImage(
      architecture, text: Array(presented[0x1000..<Int(textEnd)]), entry: layout.entry,
      manifest: acceptedManifest)
    evaluation.require(rebuilt == presented, "accepted-noncanonical-image")
    if presented == canonical {
      evaluation.require(
        layout
          == ProbeImageLayout(
            entry: entry, executableBytes: UInt64(text.count),
            manifestOffset: UInt64((0x1000 + text.count + 7) & ~7),
            manifestLength: UInt64(manifest.count)), "image-layout-differs")
    }
    var inner = FuzzEvaluation(outcome: "inner")
    let alone = checkManifest(acceptedManifest, architecture: architecture, hardening: hardening, &inner)
    evaluation.failures.formUnion(inner.failures)
    evaluation.require(alone == whole, "image-manifest-differs")

    // The signed bytes are the purpose, the exact length and the exact image.
    if padSelector & 0x40 != 0 {
      var signed: [UInt8] = []
      let wrote = writeProbeSigningInput(
        imageLength: length, imageByte: read,
        write: { index, byte in
          guard index == UInt64(signed.count) else { return false }
          signed.append(byte)
          return true
        })
      var empty: [UInt8] = []
      _ = writeProbeSigningInput(
        imageLength: 0, imageByte: { _ in 0 },
        write: { _, byte in
          empty.append(byte)
          return true
        })
      let stop = UInt64(padSelector) * 31 % (length + 30)
      var written: UInt64 = 0
      let cut = writeProbeSigningInput(
        imageLength: length, imageByte: read,
        write: { index, _ in
          if index == stop { return false }
          written += 1
          return true
        })
      evaluation.require(
        wrote && signed.count == presented.count + 30 && empty.count == 30
          && Array(signed[..<22]) == Array(empty[..<22]) && little(signed, 22, 8) == length
          && little(empty, 22, 8) == 0 && Array(signed[30...]) == presented && !cut
          && written == stop && probeSigningInputBytes(length) == length + 30
          && probeSigningInputBytes(UInt64.max - 29) == nil, "signing-input-differs")
      evaluation.edge("image:signing-input")
    }
    return evaluation
  }

  static func imageSeeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    for index in 0..<3 as Range<UInt8> {
      // architecture, text units, entry, pad, hook, cost, identifier, maps,
      // patches, tail.
      out.append([1, index, 3, 0, 0x41, 0, 40, 9, 2, 0, 0])
      out.append([1, index, 7, 2, 1, 8, 0x9b, 9, 0, 0, 0])  // entry at word 2
      out.append([1, index, 3, 0, 3, 0, 40, 9, 0, 0, 0])  // no landing pad
      out.append([1, index, 3, 0, 4, 0, 40, 9, 0, 0, 0])  // another target's pad
      out.append([1, index, 3, 0x82, 0, 0, 40, 9, 0, 0, 0])  // even byte inside a word
      out.append([1, index, 3, 0x83, 0, 0, 40, 9, 0, 0, 0])  // odd byte inside a word
      out.append([1, index, 3, 0xff, 0, 0, 40, 9, 0, 0, 0])  // entry past the text
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 1, 68, 0, 2, 0])  // load made writable
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 1, 0x80, 0, 1, 0])  // padding byte set
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 1, 18, 0, 1, 0])  // another machine
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 1, 16, 0, 1, 0])  // executable, not shared
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 1, 0x10, 0x10, 4, 0])  // manifest version
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 0, 1, 0])  // one byte short
      out.append([1, index, 3, 0, 0, 0, 40, 9, 0, 0, 2, 0, 0])  // one byte long
    }
    return out
  }
}
