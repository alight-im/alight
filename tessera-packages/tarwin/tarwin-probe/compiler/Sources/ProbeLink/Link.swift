import TarwinProbe

// §27.4 rule 1, between the verifier and the image emitter: the probe linker.
// The Swift compiler's object for a verified probe module still has
// relocations, calls to the kernel helpers by name and whatever else the
// compiler put in the object. This turns it into the "fully linked" text the
// canonical image carries (PR-016): position independent, no relocation left,
// nothing writable, nothing the entry does not reach (PR-039, PR-040).
//
// Layout of the text:
//
//     0    entry veneer: the landing pad, then a jump to `tarwin_probe_entry`
//     16   eight helper stubs of 16 bytes, in `ProbeHelper` order; each jumps
//          to the address in its slot of the helper vector below the text
//     144  the stack-protector failure stub, which jumps to the failure entry
//          in the vector; compiler frame checks never name a load address
//     160  the sections the entry reaches, in the order they are reached

public enum ProbeLinkRefusal: Equatable, Sendable {
  /// Not a little-endian ELF64 relocatable object for the architecture, or
  /// its tables do not lie inside the file.
  case malformed
  /// No global function `tarwin_probe_entry` in an executable section.
  case entryMissing
  /// The entry reaches a symbol that is neither in the object nor a helper.
  case unresolved(String)
  /// The entry reaches a section that is writable, has no file bytes, is
  /// thread-local or is not loaded at all.
  case section(String)
  /// A relocation kind the linker does not apply: anything that needs the
  /// load address, a table the image does not have, or bytes removed.
  case relocation(section: String, kind: UInt32)
  /// A relocation's place or target is outside its section, misaligned or out
  /// of the instruction's reach.
  case reach(section: String, offset: UInt64)
  /// A function of the text does not begin with the target's landing pad:
  /// the object was not compiled under the kernel target's forward-edge
  /// hardening (PR-056), whatever its source or the compile flags said.
  case hardening(section: String, offset: UInt64)
  /// An aarch64 function of the text that calls does not sign its return
  /// address at entry, or returns without authenticating it first (PR-062):
  /// the object was not compiled under the target's backward-edge hardening,
  /// whatever its source or the compile flags said. The offset is the
  /// function's own for an unsigned entry, the returning instruction's for
  /// an unauthenticated return.
  case returnSigning(section: String, offset: UInt64)
  /// The object lacks the architecture's control-flow compatibility note:
  /// x64 text must be marked for both indirect-branch tracking and the CET
  /// shadow stack, and rv64 text for both Zicfilp landing pads and the
  /// Zicfiss shadow stack. The machine-code audits below still judge the
  /// instructions themselves; this note is the processor-mode compatibility
  /// evidence no instruction pattern can express on x64.
  case controlFlowProperty
  /// The linked text is larger than a probe may be.
  case tooLarge
}

public enum ProbeLinkResult: Equatable, Sendable {
  case linked(code: [UInt8], entryOffset: UInt64)
  case refused(ProbeLinkRefusal)
}

extension ProbeHelper {
  /// The symbol a probe module calls (PR-035).
  public var symbol: String {
    switch self {
    case .mapLoad: return "tarwin_probe_map_load"
    case .mapStore: return "tarwin_probe_map_store"
    case .hashLookup: return "tarwin_probe_hash_lookup"
    case .hashInsert: return "tarwin_probe_hash_insert"
    case .hashErase: return "tarwin_probe_hash_erase"
    case .ringEmit: return "tarwin_probe_ring_emit"
    case .packetRead: return "tarwin_probe_packet_read"
    case .ringEmitWide: return "tarwin_probe_ring_emit_wide"
    }
  }
}

public enum ProbeLinkLayout {
  /// Bytes of the entry veneer and of each helper stub.
  public static let stubBytes: UInt64 = 16
  /// The synthetic stub through which a compiler-generated frame check enters
  /// the kernel's nonreturning stack-protector failure path.
  public static let stackFailureStubOffset: UInt64 = stubBytes * (1 + ProbeHelperVector.slots)
  /// Where the first reached section starts.
  public static let headerBytes: UInt64 = stackFailureStubOffset + stubBytes
  /// Largest linked text. Every stub and veneer reaches its target within
  /// this distance on all three architectures.
  public static let maximumBytes: UInt64 = 1 << 20

  public static func stubOffset(_ helper: ProbeHelper) -> UInt64 {
    stubBytes * (1 + helper.rawValue)
  }
}

private struct Section {
  var name: String
  var type: UInt32
  var flags: UInt64
  var offset: UInt64
  var size: UInt64
  var alignment: UInt64
  var link: UInt32
  var info: UInt32
  var entrySize: UInt64
}

private struct Symbol {
  var name: UInt32
  var info: UInt8
  var section: UInt16
  var value: UInt64
}

private struct Relocation {
  var offset: UInt64
  var kind: UInt32
  var symbol: UInt32
  var addend: Int64
}

private struct Refused: Error {
  let refusal: ProbeLinkRefusal
}

private struct Linker {
  let object: [UInt8]
  let architecture: ProbeArchitecture
  var sections: [Section] = []
  var symbols: [Symbol] = []
  var strings: (offset: UInt64, size: UInt64) = (0, 0)
  /// Relocations of each section, by section index.
  var relocations: [Int: [Relocation]] = [:]
  /// Where each reached section starts in the text.
  var placed: [Int: UInt64] = [:]
  var order: [Int] = []
  var text: [UInt8] = []
  /// The helper each undefined symbol's name offset stands for.
  var helperNames: [UInt32: ProbeHelper] = [:]
  /// Undefined compiler runtime symbols the vector supplies: the stack
  /// protector's guard value and nonreturning failure entry.
  var stackGuardNames: Set<UInt32> = []
  var stackFailureNames: Set<UInt32> = []

  init(_ object: [UInt8], _ architecture: ProbeArchitecture) {
    self.object = object
    self.architecture = architecture
  }

  // MARK: Reading the object

  func inside(_ offset: UInt64, _ size: UInt64) -> Bool {
    offset <= UInt64(object.count) && size <= UInt64(object.count) - offset
  }

  func read(_ at: UInt64, _ bytes: UInt64) -> UInt64 {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      value |= UInt64(object[Int(at + index)]) << (index * 8)
      index += 1
    }
    return value
  }

  func string(_ table: (offset: UInt64, size: UInt64), _ at: UInt64) -> String {
    guard at < table.size else { return "" }
    var end = at
    while end < table.size && object[Int(table.offset + end)] != 0 { end += 1 }
    return String(
      decoding: object[Int(table.offset + at)..<Int(table.offset + end)], as: UTF8.self)
  }

  mutating func parse() throws(Refused) {
    let malformed = Refused(refusal: .malformed)
    guard object.count >= 64, read(0, 4) == 0x464c_457f, object[4] == 2, object[5] == 1,
      read(16, 2) == 1, read(18, 2) == probeELFMachine(architecture), read(58, 2) == 64
    else { throw malformed }
    let table = read(40, 8)
    let count = read(60, 2)
    let names = read(62, 2)
    guard count != 0, names < count, inside(table, count * 64) else { throw malformed }
    var index: UInt64 = 0
    while index < count {
      let at = table + index * 64
      let section = Section(
        name: "", type: UInt32(read(at + 4, 4)), flags: read(at + 8, 8),
        offset: read(at + 24, 8), size: read(at + 32, 8), alignment: read(at + 48, 8),
        link: UInt32(read(at, 4)), info: UInt32(read(at + 44, 4)), entrySize: read(at + 56, 8))
      // A section without file bytes (NOBITS) names no range of the file.
      if section.type != 8 && !inside(section.offset, section.size) { throw malformed }
      sections.append(section)
      index += 1
    }
    let nameTable = (offset: sections[Int(names)].offset, size: sections[Int(names)].size)
    guard sections[Int(names)].type == 3 else { throw malformed }
    index = 0
    while index < count {
      // `link` was read from the name field above; restore the real link.
      let at = table + index * 64
      sections[Int(index)].name = string(nameTable, UInt64(sections[Int(index)].link))
      sections[Int(index)].link = UInt32(read(at + 40, 4))
      index += 1
    }
    for section in sections {
      if section.type == 2 {
        guard symbols.isEmpty, section.entrySize == 24, section.size % 24 == 0,
          Int(section.link) < sections.count, sections[Int(section.link)].type == 3
        else { throw malformed }
        strings = (sections[Int(section.link)].offset, sections[Int(section.link)].size)
        var at = section.offset
        while at < section.offset + section.size {
          symbols.append(
            Symbol(
              name: UInt32(read(at, 4)), info: object[Int(at + 4)],
              section: UInt16(read(at + 6, 2)), value: read(at + 8, 8)))
          at += 24
        }
      } else if section.type == 4 {
        guard section.entrySize == 24, section.size % 24 == 0,
          Int(section.info) < sections.count, relocations[Int(section.info)] == nil
        else { throw malformed }
        var list: [Relocation] = []
        list.reserveCapacity(Int(section.size / 24))
        var at = section.offset
        while at < section.offset + section.size {
          let info = read(at + 8, 8)
          // An addend beyond any text offset names nothing in a probe.
          let addend = Int64(bitPattern: read(at + 16, 8))
          guard addend >= -(1 << 32), addend <= 1 << 32, read(at, 8) <= 1 << 32 else {
            throw malformed
          }
          list.append(
            Relocation(
              offset: read(at, 8), kind: UInt32(info & 0xffff_ffff), symbol: UInt32(info >> 32),
              addend: Int64(bitPattern: read(at + 16, 8))))
          at += 24
        }
        relocations[Int(section.info)] = list
      } else if section.type == 9 {
        // REL relocations carry their addends in the instruction; none of
        // the three targets uses them.
        throw malformed
      }
    }
  }

  // MARK: Reachability and layout

  /// The helper a symbol names, when it is undefined in the object.
  func helper(_ symbol: Symbol) -> ProbeHelper? { helperNames[symbol.name] }

  /// Resolve the undefined symbols that name helpers or the two compiler
  /// stack-protector runtime symbols, once.
  mutating func findHelpers() {
    for symbol in symbols where symbol.section == 0 && helperNames[symbol.name] == nil {
      let name = string(strings, UInt64(symbol.name))
      if name == "__stack_chk_guard" {
        stackGuardNames.insert(symbol.name)
        continue
      }
      if name == "__stack_chk_fail" {
        stackFailureNames.insert(symbol.name)
        continue
      }
      for helper in ProbeHelper.allCases where helper.symbol == name {
        helperNames[symbol.name] = helper
      }
    }
  }

  mutating func place(_ index: Int) throws(Refused) {
    if placed[index] != nil { return }
    let section = sections[index]
    // Loaded, with file bytes, not writable, not thread-local.
    guard section.type == 1, section.flags & 2 != 0, section.flags & 1 == 0,
      section.flags & 0x400 == 0
    else { throw Refused(refusal: .section(section.name)) }
    let alignment = max(section.alignment, architecture == .x64 ? 1 : 2)
    guard alignment & (alignment - 1) == 0, alignment <= 0x1000 else {
      throw Refused(refusal: .section(section.name))
    }
    let start = (UInt64(text.count) + alignment - 1) & ~(alignment - 1)
    guard start + section.size <= ProbeLinkLayout.maximumBytes else {
      throw Refused(refusal: .tooLarge)
    }
    pad(to: start)
    text.append(contentsOf: object[Int(section.offset)..<Int(section.offset + section.size)])
    placed[index] = start
    order.append(index)
  }

  /// Fill with instructions that trap, so padding is never a way through.
  mutating func pad(to offset: UInt64) {
    while UInt64(text.count) < offset { text.append(architecture == .x64 ? 0xcc : 0) }
  }

  mutating func reach(from entry: Int) throws(Refused) {
    try place(entry)
    var next = 0
    while next < order.count {
      let index = order[next]
      next += 1
      guard let list = relocations[index] else { continue }
      for relocation in list {
        guard Int(relocation.symbol) < symbols.count else { throw Refused(refusal: .malformed) }
        let symbol = symbols[Int(relocation.symbol)]
        if ignored(relocation.kind) { continue }
        if symbol.section == 0 {
          if helper(symbol) == nil, !stackGuardNames.contains(symbol.name),
            !stackFailureNames.contains(symbol.name)
          {
            throw Refused(refusal: .unresolved(string(strings, UInt64(symbol.name))))
          }
        } else if symbol.section >= 0xff00 || Int(symbol.section) >= sections.count {
          throw Refused(refusal: .unresolved(string(strings, UInt64(symbol.name))))
        } else {
          try place(Int(symbol.section))
        }
      }
    }
  }

  /// Relocations that only permit an optimisation the linker does not make.
  /// R_RISCV_ALIGN (43) names padding the assembler already emitted for the
  /// aligner a relaxing linker may move; nothing here relaxes, so the bytes
  /// are already exactly where the code model wants them.
  func ignored(_ kind: UInt32) -> Bool {
    switch architecture {
    case .rv64: return kind == 51 || kind == 0 || kind == 43
    case .aarch64: return kind == 0 || kind == 256  // R_AARCH64_NONE
    case .x64: return kind == 0  // R_X86_64_NONE
    }
  }

  /// Signed text-relative position a symbol stands for. Defined symbols and
  /// synthetic stubs are positive text offsets; the vector is at negative
  /// offsets because it lies directly below the text. Signedness matters for
  /// the stack guard, whose compiler-generated frame checks load the guard
  /// value itself from `ProbeHelperVector.guardSlot`.
  func address(_ symbol: Symbol) -> Int64? {
    if symbol.section == 0 {
      if let helper = helper(symbol) { return Int64(ProbeLinkLayout.stubOffset(helper)) }
      if stackGuardNames.contains(symbol.name) {
        return -Int64(ProbeHelperVector.distanceBelowText(slot: ProbeHelperVector.guardSlot))
      }
      if stackFailureNames.contains(symbol.name) {
        return Int64(ProbeLinkLayout.stackFailureStubOffset)
      }
      return nil
    }
    guard let base = placed[Int(symbol.section)],
      symbol.value <= sections[Int(symbol.section)].size,
      base + symbol.value <= UInt64(Int64.max)
    else { return nil }
    return Int64(base + symbol.value)
  }

  // MARK: Writing instructions

  func word(_ at: UInt64, _ bytes: UInt64) -> UInt64 {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < bytes {
      value |= UInt64(text[Int(at + index)]) << (index * 8)
      index += 1
    }
    return value
  }

  mutating func put(_ at: UInt64, _ value: UInt64, _ bytes: UInt64) {
    var index: UInt64 = 0
    while index < bytes {
      text[Int(at + index)] = UInt8((value >> (index * 8)) & 255)
      index += 1
    }
  }

  /// `value` as a signed field of `bits` bits, nil when it does not fit.
  func signed(_ value: Int64, bits: Int64) -> UInt64? {
    let limit = Int64(1) << (bits - 1)
    guard value >= -limit, value < limit else { return nil }
    return UInt64(bitPattern: value) & ((UInt64(1) << UInt64(bits)) - 1)
  }

  mutating func header(entry: UInt64) throws(Refused) {
    let far = Refused(refusal: .reach(section: "", offset: 0))
    text = [UInt8](repeating: architecture == .x64 ? 0xcc : 0, count: Int(ProbeLinkLayout.headerBytes))
    func slot(_ slot: UInt64, from place: UInt64) -> Int64 {
      -Int64(ProbeHelperVector.distanceBelowText(slot: slot)) - Int64(place)
    }
    func helperSlot(_ helper: ProbeHelper, from place: UInt64) -> Int64 {
      slot(helper.rawValue, from: place)
    }
    switch architecture {
    case .x64:
      // endbr64; jmp entry
      put(0, 0xfa1e_0ff3, 4)
      guard let distance = signed(Int64(entry) - 9, bits: 32) else { throw far }
      put(4, 0xe9, 1)
      put(5, distance, 4)
      for helper in ProbeHelper.allCases {
        // jmp *slot(%rip)
        let at = ProbeLinkLayout.stubOffset(helper)
        guard let distance = signed(helperSlot(helper, from: at + 6), bits: 32) else { throw far }
        put(at, 0x25ff, 2)
        put(at + 2, distance, 4)
      }
      let failure = ProbeLinkLayout.stackFailureStubOffset
      guard let failureDistance = signed(
        slot(ProbeHelperVector.failureSlot, from: failure + 6), bits: 32)
      else { throw far }
      put(failure, 0x25ff, 2)
      put(failure + 2, failureDistance, 4)
    case .aarch64:
      // bti c; b entry
      put(0, 0xd503_245f, 4)
      guard entry & 3 == 0, let distance = signed((Int64(entry) - 4) >> 2, bits: 26) else {
        throw far
      }
      put(4, 0x1400_0000 | distance, 4)
      for helper in ProbeHelper.allCases {
        // ldr x16, slot; br x16
        let at = ProbeLinkLayout.stubOffset(helper)
        guard let distance = signed(helperSlot(helper, from: at) >> 2, bits: 19) else { throw far }
        put(at, 0x5800_0010 | distance << 5, 4)
        put(at + 4, 0xd61f_0200, 4)
      }
      let failure = ProbeLinkLayout.stackFailureStubOffset
      guard let failureDistance = signed(
        slot(ProbeHelperVector.failureSlot, from: failure) >> 2, bits: 19)
      else { throw far }
      put(failure, 0x5800_0010 | failureDistance << 5, 4)
      put(failure + 4, 0xd61f_0200, 4)
    case .rv64:
      // lpad 0; jal x0, entry
      put(0, 0x17, 4)
      guard entry & 1 == 0, let distance = signed(Int64(entry) - 4, bits: 21) else { throw far }
      put(4, 0x6f | jType(distance), 4)
      for helper in ProbeHelper.allCases {
        // auipc t2, hi; ld t2, lo(t2); jr t2
        let at = ProbeLinkLayout.stubOffset(helper)
        let distance = helperSlot(helper, from: at)
        let high = (distance + 0x800) >> 12
        let low = distance - high << 12
        guard let upper = signed(high, bits: 20), let lower = signed(low, bits: 12) else {
          throw far
        }
        put(at, 0x0000_0397 | upper << 12, 4)
        put(at + 4, 0x0003_b383 | lower << 20, 4)
        put(at + 8, 0x0003_8067, 4)
      }
      let failure = ProbeLinkLayout.stackFailureStubOffset
      let failureDistance = slot(ProbeHelperVector.failureSlot, from: failure)
      let failureHigh = (failureDistance + 0x800) >> 12
      let failureLow = failureDistance - failureHigh << 12
      guard let failureUpper = signed(failureHigh, bits: 20),
        let failureLower = signed(failureLow, bits: 12)
      else { throw far }
      put(failure, 0x0000_0397 | failureUpper << 12, 4)
      put(failure + 4, 0x0003_b383 | failureLower << 20, 4)
      put(failure + 8, 0x0003_8067, 4)
    }
  }

  func jType(_ field: UInt64) -> UInt64 {
    ((field >> 20) & 1) << 31 | ((field >> 1) & 0x3ff) << 21 | ((field >> 11) & 1) << 20
      | ((field >> 12) & 0xff) << 12
  }

  // MARK: Relocations

  mutating func relocate() throws(Refused) {
    for index in order {
      guard let list = relocations[index], let base = placed[index] else { continue }
      let section = sections[index]
      // rv64: the high-part relocation at each offset, for its low parts.
      var highParts: [UInt64: Relocation] = [:]
      if architecture == .rv64 {
        for relocation in list where relocation.kind == 23 { highParts[relocation.offset] = relocation }
      }
      for relocation in list where !ignored(relocation.kind) {
        func refuse() -> Refused {
          Refused(refusal: .reach(section: section.name, offset: relocation.offset))
        }
        let unknown = Refused(
          refusal: .relocation(section: section.name, kind: relocation.kind))
        guard relocation.offset <= section.size,
          let target = address(symbols[Int(relocation.symbol)])
        else { throw refuse() }
        let place = base + relocation.offset
        let value = target &+ relocation.addend
        let room = section.size - relocation.offset
        func field(_ value: Int64, _ bits: Int64) throws(Refused) -> UInt64 {
          guard let field = signed(value, bits: bits) else { throw refuse() }
          return field
        }
        switch architecture {
        case .x64:
          // R_X86_64_PC32, R_X86_64_PLT32
          guard relocation.kind == 2 || relocation.kind == 4 else { throw unknown }
          guard room >= 4 else { throw refuse() }
          put(place, try field(value - Int64(place), 32), 4)

        case .aarch64:
          guard room >= 4, place & 3 == 0 else { throw refuse() }
          let instruction = word(place, 4)
          switch relocation.kind {
          case 282, 283:  // JUMP26, CALL26
            guard value & 3 == 0 else { throw refuse() }
            put(place, instruction & 0xfc00_0000 | (try field((value - Int64(place)) >> 2, 26)), 4)
          case 280:  // CONDBR19
            guard value & 3 == 0 else { throw refuse() }
            put(
              place,
              instruction & 0xff00_001f | (try field((value - Int64(place)) >> 2, 19)) << 5, 4)
          case 274, 275:  // ADR_PREL_LO21, ADR_PREL_PG_HI21
            // The text is loaded at a page boundary, so pages of text offsets
            // are pages of addresses.
            let distance =
              relocation.kind == 274
              ? value - Int64(place) : (value >> 12) - (Int64(place) >> 12)
            let bits = try field(distance, 21)
            put(place, instruction & 0x9f00_001f | (bits & 3) << 29 | (bits >> 2) << 5, 4)
          case 277, 278, 284, 285, 286, 299:  // ADD and LDST{8,16,32,64,128}_ABS_LO12_NC
            let scale: Int64
            switch relocation.kind {
            case 284: scale = 1
            case 285: scale = 2
            case 286: scale = 3
            case 299: scale = 4
            default: scale = 0
            }
            let low = value & 0xfff
            guard low & ((1 << scale) - 1) == 0 else { throw refuse() }
            put(place, instruction & 0xffc0_03ff | UInt64(low >> scale) << 10, 4)
          default: throw unknown
          }

        case .rv64:
          switch relocation.kind {
          case 18, 19:  // CALL, CALL_PLT: auipc and jalr
            guard room >= 8 else { throw refuse() }
            let distance = value - Int64(place)
            let high = (distance + 0x800) >> 12
            let upper = try field(high, 20)
            let lower = try field(distance - high << 12, 12)
            put(place, word(place, 4) & 0xfff | upper << 12, 4)
            put(place + 4, word(place + 4, 4) & 0xf_ffff | lower << 20, 4)
          case 16:  // BRANCH
            guard room >= 4, value & 1 == 0 else { throw refuse() }
            let bits = try field(value - Int64(place), 13)
            put(
              place,
              word(place, 4) & 0x01ff_f07f | ((bits >> 12) & 1) << 31 | ((bits >> 5) & 0x3f) << 25
                | ((bits >> 1) & 0xf) << 8 | ((bits >> 11) & 1) << 7, 4)
          case 17:  // JAL
            guard room >= 4, value & 1 == 0 else { throw refuse() }
            put(place, word(place, 4) & 0xfff | jType(try field(value - Int64(place), 21)), 4)
          case 44:  // RVC_BRANCH
            guard room >= 2, value & 1 == 0 else { throw refuse() }
            let bits = try field(value - Int64(place), 9)
            put(
              place,
              word(place, 2) & 0xe383 | ((bits >> 8) & 1) << 12 | ((bits >> 3) & 3) << 10
                | ((bits >> 6) & 3) << 5 | ((bits >> 1) & 3) << 3 | ((bits >> 5) & 1) << 2, 2)
          case 45:  // RVC_JUMP
            guard room >= 2, value & 1 == 0 else { throw refuse() }
            let bits = try field(value - Int64(place), 12)
            put(
              place,
              word(place, 2) & 0xe003 | ((bits >> 11) & 1) << 12 | ((bits >> 4) & 1) << 11
                | ((bits >> 8) & 3) << 9 | ((bits >> 10) & 1) << 8 | ((bits >> 6) & 1) << 7
                | ((bits >> 7) & 1) << 6 | ((bits >> 1) & 7) << 3 | ((bits >> 5) & 1) << 2, 2)
          case 23:  // PCREL_HI20
            guard room >= 4 else { throw refuse() }
            let high = (value - Int64(place) + 0x800) >> 12
            put(place, word(place, 4) & 0xfff | (try field(high, 20)) << 12, 4)
          case 24, 25:  // PCREL_LO12_I, PCREL_LO12_S
            // The symbol is the label of the instruction holding the high
            // part, in this section; the low part belongs to that distance.
            let label = symbols[Int(relocation.symbol)]
            guard room >= 4, Int(label.section) == index, relocation.addend == 0,
              let high = highParts[label.value],
              let far = address(symbols[Int(high.symbol)])
            else { throw refuse() }
            let distance = Int64(far) &+ high.addend - Int64(base + high.offset)
            let low = try field(distance - ((distance + 0x800) >> 12) << 12, 12)
            if relocation.kind == 24 {
              put(place, word(place, 4) & 0xf_ffff | low << 20, 4)
            } else {
              put(place, word(place, 4) & 0x01ff_f07f | (low >> 5) << 25 | (low & 0x1f) << 7, 4)
            }
          default: throw unknown
          }
        }
      }
    }
  }

  // MARK: Hardening audit (PR-056)

  /// Whether the four bytes at `at` in the linked text are the architecture's
  /// call-compatible landing pad. These are the same first instructions the
  /// image emitter accepts at the probe entry (`probeEntryLandingPadValid`):
  /// the pad is a property of the machine code, proven here for every
  /// function the object names rather than asserted from the compile flags.
  func landingPad(at: UInt64) -> Bool {
    guard at <= UInt64(text.count), UInt64(4) <= UInt64(text.count) - at else { return false }
    let at = Int(at)
    switch architecture {
    case .x64:
      // endbr64
      return text[at] == 0xf3 && text[at + 1] == 0x0f
        && text[at + 2] == 0x1e && text[at + 3] == 0xfa
    case .aarch64:
      guard at & 3 == 0 else { return false }
      var word: UInt64 = 0
      var index = 0
      while index < 4 {
        word |= UInt64(text[at + index]) << (index * 8)
        index += 1
      }
      // bti c; paciasp and pacibsp are architecturally compatible pads.
      return word == 0xd503_245f || word == 0xd503_233f || word == 0xd503_237f
    case .rv64:
      // The code model has the C extension: every instruction, the LPAD
      // included, needs only even alignment, and the compiler places the pad
      // at the function's entry wherever that entry lies.
      guard at & 1 == 0 else { return false }
      var word: UInt64 = 0
      var index = 0
      while index < 4 {
        word |= UInt64(text[at + index]) << (index * 8)
        index += 1
      }
      // Zicfilp LPAD with label zero.
      return word == 0x17
    }
  }

  /// Relocations whose target is reached by a direct branch or call: the
  /// target of one needs no landing pad under the target's tracking, because
  /// indirect-branch tracking constrains where indirect control transfers
  /// land, never direct ones.
  func controlFlow(_ kind: UInt32) -> Bool {
    switch architecture {
    case .x64: return kind == 4  // R_X86_64_PLT32, the direct call/jump form
    case .aarch64: return kind == 280 || kind == 282 || kind == 283  // CONDBR19, JUMP26, CALL26
    case .rv64: return kind == 16 || kind == 17 || kind == 18 || kind == 19
      || kind == 44 || kind == 45  // BRANCH, JAL, CALL, CALL_PLT, RVC_BRANCH, RVC_JUMP
    }
  }

  /// Every function symbol the entry reaches whose bytes an indirect control
  /// transfer can name — the complete indirectly callable surface of the
  /// text, because sections nothing reaches are dropped before this point —
  /// must begin with the target's landing pad. That surface is exact: the
  /// image is sealed, so a function is reached indirectly only when it is
  /// global (the entry the kernel transfers into above all), or a relocation
  /// that is not a direct branch materializes its address. A local function
  /// every reference to which is a direct call or jump — a merged duplicate
  /// the compiler emits without a pad, for example — can never be the target
  /// of an indirect transfer inside the image, so its missing pad proves
  /// nothing about the compile. Any other function without the pad is proof
  /// the object was not compiled under the kernel target's forward-edge
  /// hardening, and the link refuses it no matter what its manifest would go
  /// on to declare.
  mutating func auditHardening() throws(Refused) {
    // Sections a non-control-flow relocation of the link references. The
    // compile gives every function a section of its own, so this is the
    // function granularity the object carries.
    var indirectSections: Set<Int> = []
    for (index, list) in relocations where placed[index] != nil {
      for relocation in list where !ignored(relocation.kind) && !controlFlow(relocation.kind) {
        let target = symbols[Int(relocation.symbol)]
        guard target.section != 0, target.section < 0xff00 else { continue }
        indirectSections.insert(Int(target.section))
      }
    }
    for symbol in symbols
    where symbol.info & 0xf == 2 && symbol.section != 0 && symbol.section < 0xff00
    {
      guard let base = placed[Int(symbol.section)] else { continue }
      let global = symbol.info >> 4 != 0
      guard global || indirectSections.contains(Int(symbol.section)) else { continue }
      let at = base + symbol.value
      guard landingPad(at: at) else {
        throw Refused(
          refusal: .hardening(
            section: sections[Int(symbol.section)].name, offset: symbol.value))
      }
    }
  }

  // MARK: Control-flow compatibility notes

  /// Whether one ELF GNU property note section contains the architecture's
  /// required control-flow properties. The note is small and fixed-layout:
  /// ELF64 note fields and property entries are eight-byte aligned, the note
  /// name is exactly `GNU\\0`, and the x86/RISC-V feature property carries
  /// one little-endian UInt32 bitset. Malformed notes are not skipped as
  /// absence: they are evidence the object is outside the compiler shape the
  /// linker knows, so the link refuses them as malformed input.
  func controlFlowPropertiesValid() throws(Refused) -> Bool {
    let expectedType: UInt32
    let requiredBits: UInt32
    switch architecture {
    case .x64:
      expectedType = 0xc000_0002  // GNU_PROPERTY_X86_FEATURE_1_AND
      requiredBits = 3  // IBT and SHSTK
    case .rv64:
      expectedType = 0xc000_0000  // GNU_PROPERTY_RISCV_FEATURE_1_AND
      requiredBits = 3  // unlabeled Zicfilp landing pads and Zicfiss
    case .aarch64:
      // PAC/BTI presence is proved directly in every reached instruction
      // stream below; AArch64 needs no processor-mode property here.
      return true
    }

    var found = false
    for section in sections where section.name == ".note.gnu.property" {
      guard inside(section.offset, section.size) else {
        throw Refused(refusal: .malformed)
      }
      var at = section.offset
      let end = section.offset + section.size
      while at < end {
        guard end - at >= 12 else { throw Refused(refusal: .malformed) }
        let nameBytes = read(at, 4)
        let descriptionBytes = read(at + 4, 4)
        let noteType = read(at + 8, 4)
        at += 12
        guard noteType == 5, nameBytes == 4, descriptionBytes <= end - at,
          at + 4 <= end,
          object[Int(at)] == 0x47, object[Int(at + 1)] == 0x4e,
          object[Int(at + 2)] == 0x55, object[Int(at + 3)] == 0
        else { throw Refused(refusal: .malformed) }
        // GNU property notes align their fixed four-byte owner name to the
        // note's four-byte record alignment. Property entries inside the
        // descriptor remain eight-byte aligned on ELF64.
        at += 4
        guard at <= end, descriptionBytes <= end - at else {
          throw Refused(refusal: .malformed)
        }
        let descriptionEnd = at + descriptionBytes
        while at < descriptionEnd {
          guard descriptionEnd - at >= 8 else { throw Refused(refusal: .malformed) }
          let propertyType = UInt32(read(at, 4))
          let dataBytes = read(at + 4, 4)
          at += 8
          guard dataBytes <= descriptionEnd - at else {
            throw Refused(refusal: .malformed)
          }
          if propertyType == expectedType {
            guard dataBytes == 4 else { throw Refused(refusal: .malformed) }
            if UInt32(read(at, 4)) & requiredBits == requiredBits { found = true }
          }
          at += (dataBytes + 7) & ~7
        }
        // Padding after the descriptor belongs to the note and must not be
        // interpreted as another property entry.
        at = descriptionEnd
      }
    }
    return found
  }

  /// Require the object processor-mode compatibility note before trusting
  /// any linked instruction bytes. x64's CET shadow-stack protection needs
  /// no instruction inside an ordinary frame, so the object property is the
  /// only compiler-emitted evidence that the text is intended for that mode;
  /// rv64's note additionally binds shadow-stack mode to the unlabeled
  /// landing-pad scheme the entry pads already use. The rv64 instruction
  /// audit below still proves the software assistance operations themselves.
  mutating func auditControlFlowProperties() throws(Refused) {
    guard try controlFlowPropertiesValid() else {
      throw Refused(refusal: .controlFlowProperty)
    }
  }

  // MARK: Backward-edge audit (PR-062)

  /// aarch64 instructions of the return-address signing discipline, as
  /// little-endian words: `paciasp` and `pacibsp` sign the return address in
  /// the frame's prologue, `autiasp` and `autibsp` authenticate it before
  /// the return, and `retaa`/`retab` are the fused authenticating returns.
  /// Every one of them is an architecturally compatible hint where the
  /// hardware or the kernel's key setup is absent, so the bytes are safe in
  /// the image on every machine and active protection where the kernel arms
  /// pointer authentication.
  static let paciasp: UInt64 = 0xd503_233f
  static let pacibsp: UInt64 = 0xd503_237f
  static let autiasp: UInt64 = 0xd503_23bf
  static let autibsp: UInt64 = 0xd503_23ff
  static let retaa: UInt64 = 0xd65f_0bff
  static let retab: UInt64 = 0xd65f_0fff

  /// Prove the backward-edge discipline from machine evidence. On aarch64 a
  /// function that makes a call — its own return address is live across a
  /// transfer into other code — must sign it with `paciasp` or `pacibsp` as
  /// its first instruction (which is then also the pad PR-056 accepts), and
  /// every return of such a function must authenticate it: an
  /// `autiasp`/`autibsp` immediately before the `ret`, or the fused
  /// `retaa`/`retab` instead. On rv64 the equivalent caller shape is Zicfiss
  /// software assistance: `sspush x1` immediately after the entry pad and
  /// `sspopchk x1` immediately before every return. A leaf function's return
  /// address never leaves the link register while other code runs, so it
  /// needs neither operation. aarch64 instructions are fixed-width; rv64's
  /// probe code model includes compressed instructions, so the rv64 scan
  /// walks two- and four-byte instruction lengths exactly. x64 needs no
  /// instruction-pattern scan here because CET shadow-stack comparison is
  /// the processor's own on every `ret`; its exact evidence is the required
  /// object compatibility property audited before linking.
  mutating func auditBackwardEdge() throws(Refused) {
    guard architecture == .aarch64 || architecture == .rv64 else { return }
    for symbol in symbols
    where symbol.info & 0xf == 2 && symbol.section != 0 && symbol.section < 0xff00
    {
      guard let base = placed[Int(symbol.section)] else { continue }
      let section = sections[Int(symbol.section)]
      let start = base + symbol.value
      let end = base + section.size
      guard start + 4 <= end else { continue }
      var calls = false
      var unauthenticated: UInt64?

      if architecture == .aarch64 {
        var at = start
        while at + 4 <= end {
          let instruction = word(at, 4)
          // bl is 100101 in its top six bits; blr is 0xd63f0000 in its register
          // field. Either makes the function a caller.
          if instruction & 0xfc00_0000 == 0x9400_0000
            || instruction & 0xffff_fc1f == 0xd63f_0000
          {
            calls = true
          }
          // ret on any register, the fused authenticating returns excepted.
          if instruction & 0xffff_fc1f == 0xd65f_0000 {
            let before = at - 4 >= start ? word(at - 4, 4) : 0
            if before != Linker.autiasp && before != Linker.autibsp {
              if unauthenticated == nil { unauthenticated = at - base }
            }
          }
          at += 4
        }
        guard calls else { continue }
        let first = word(start, 4)
        if first != Linker.paciasp && first != Linker.pacibsp {
          throw Refused(
            refusal: .returnSigning(section: section.name, offset: symbol.value))
        }
        if let unauthenticated {
          throw Refused(
            refusal: .returnSigning(section: section.name, offset: unauthenticated))
        }
        continue
      }

      // rv64 Zicfiss: instructions are two or four bytes under the probe's
      // C-enabled code model, so scan by instruction length rather than by
      // fixed-width words. LLVM emits `sspush x1` immediately after the
      // landing pad in a frame whose return address is live across a call
      // and `sspopchk x1` immediately before every epilogue return. The
      // uncompressed push is 0xce104073; its Zcmop form is 0x6081. LLVM
      // deliberately uses the uncompressed pop-check 0xcdc0c073 because x1
      // has no compressed pop-check form. A leaf function needs neither.
      let rvSSPush: UInt64 = 0xce10_4073
      let rvCompressedSSPush: UInt64 = 0x6081
      let rvSSPopCheck: UInt64 = 0xcdc0_c073
      var at = start
      var cursor = start
      var pushed = false
      if cursor + 4 <= end && word(cursor, 4) == 0x17 { cursor += 4 }
      if cursor + 2 <= end && word(cursor, 2) == rvCompressedSSPush {
        pushed = true
      } else if cursor + 4 <= end && word(cursor, 4) == rvSSPush {
        pushed = true
      }
      var previousWasPopCheck = false
      while at + 2 <= end {
        let half = word(at, 2)
        let length: UInt64 = half & 3 == 3 ? 4 : 2
        guard at + length <= end else { break }
        let instruction = length == 4 ? word(at, 4) : half
        if length == 4 {
          let opcode = instruction & 0x7f
          let destination = (instruction >> 7) & 0x1f
          let source = (instruction >> 15) & 0x1f
          let funct3 = (instruction >> 12) & 7
          // jal/jalr with a nonzero link register makes this frame's return
          // address live across a call. jal x0 is a jump, not a call.
          if (opcode == 0x6f && destination != 0)
            || (opcode == 0x67 && funct3 == 0 && destination != 0)
          {
            calls = true
          }
          // jalr x0, imm(x1) is a return. Compiler output normally uses the
          // canonical zero immediate; accepting any immediate is the exact
          // architectural shape rather than one assembler spelling.
          if opcode == 0x67 && funct3 == 0 && destination == 0 && source == 1 {
            if !previousWasPopCheck, unauthenticated == nil { unauthenticated = at - base }
          }
        } else {
          // c.jalr rs1 (bit twelve set, register operand nonzero) is a call;
          // c.jr x1 is the compressed return.
          if half & 0xf07f == 0x9002 && (half >> 7) & 0x1f != 0 { calls = true }
          if half == 0x8082, !previousWasPopCheck, unauthenticated == nil {
            unauthenticated = at - base
          }
        }
        previousWasPopCheck = length == 4 && instruction == rvSSPopCheck
        at += length
      }
      guard calls else { continue }
      if !pushed {
        throw Refused(
          refusal: .returnSigning(section: section.name, offset: symbol.value))
      }
      if let unauthenticated {
        throw Refused(
          refusal: .returnSigning(section: section.name, offset: unauthenticated))
      }
    }
  }

  // MARK: The whole link

  mutating func link() throws(Refused) -> UInt64 {
    try parse()
    findHelpers()
    var entry: Symbol?
    for symbol in symbols
    where symbol.info >> 4 == 1 && symbol.info & 0xf == 2 && symbol.section != 0
      && symbol.section < 0xff00 && string(strings, UInt64(symbol.name)) == "tarwin_probe_entry"
    {
      entry = symbol
    }
    guard let entry, Int(entry.section) < sections.count,
      sections[Int(entry.section)].flags & 4 != 0,
      entry.value < sections[Int(entry.section)].size
    else { throw Refused(refusal: .entryMissing) }
    try auditControlFlowProperties()
    text = [UInt8](repeating: 0, count: Int(ProbeLinkLayout.headerBytes))
    try reach(from: Int(entry.section))
    let body = text
    let target = ProbeLinkLayout.headerBytes + entry.value
    try header(entry: target)
    text.append(contentsOf: body[Int(ProbeLinkLayout.headerBytes)...])
    try relocate()
    try auditHardening()
    try auditBackwardEdge()
    // The image emitter and the kernel both want whole instructions.
    pad(to: (UInt64(text.count) + 15) & ~15)
    return 0
  }
}

/// Link the object LLVM emitted for the exact verified probe module
/// (`probeLLVMBackendArguments`) into the text of its image.
/// The entry is always at offset zero of the result.
public func linkProbeObject(_ object: [UInt8], architecture: ProbeArchitecture) -> ProbeLinkResult {
  var linker = Linker(object, architecture)
  do {
    let entry = try linker.link()
    return .linked(code: linker.text, entryOffset: entry)
  } catch {
    return .refused(error.refusal)
  }
}
