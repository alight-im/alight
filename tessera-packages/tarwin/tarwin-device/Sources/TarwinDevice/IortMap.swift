import KCore

// Indexed whole-table ACPI IORT resolution (Tarwin.md section 19.1). Where
// `firmwareIortSmmuv3` answers one requester by bounded rescans, machine
// enumeration translates every requester of every host, so the table is
// validated and indexed here exactly once. The validation rules are the
// same: unknown node types, SMMUv1/v2 units, chained translation targets,
// malformed mappings and bad table structure poison the whole table rather
// than letting one device's translation be guessed.

/// One validated SMMUv3 unit node of the table. `offset` is the node's
/// table-relative start and is the unit's identity inside this table: two
/// units never share it, so a stream identifier paired with it names exactly
/// one translation unit.
public struct FirmwareIortUnit: Equatable, Sendable {
  public let offset: UInt64
  /// The architectural register space: page zero at the base, page one 64
  /// KiB into the window (ARM IHI0070 section 6).
  public let registers: DeviceRange
  public let eventGsiv: UInt32
  public let priGsiv: UInt32
  public let gerrGsiv: UInt32
  public let syncGsiv: UInt32
}

/// The result of translating one requester through one root complex's ID
/// mappings.
public enum FirmwareIortTranslation: Equatable, Sendable {
  /// Exactly one row covers the requester. `unit` is the translating
  /// SMMUv3 node's table offset; the stream identifier is the row's output
  /// base plus the requester's displacement inside the row.
  case stream(unit: UInt64, streamId: UInt32)
  /// No row covers the requester: firmware routes it nowhere, so it has no
  /// translated stream and must not be isolated by guessing.
  case untranslated
  /// The table or this root complex is malformed, so no requester is
  /// translatable through it.
  case malformed
}

/// One validated DMA ID mapping row of a PCI root complex. Rows are validated
/// whole at parse time: input and output arithmetic stay inside the 32-bit
/// identifier space and a row's output target is always a generic SMMUv3.
public struct FirmwareIortRow: Equatable, Sendable {
  public let inputBase: UInt32
  /// The number of consecutive identifiers the row covers. A single-mapping
  /// row covers exactly one: its input base.
  public let idCount: UInt32
  public let outputBase: UInt32
  public let unit: UInt64
  public let single: Bool

  /// The first identifier above the row's coverage, for ordering and
  /// disjointness. Single rows cover exactly their input base.
  public var inputEnd: UInt64 {
    single ? UInt64(inputBase) &+ 1 : UInt64(inputBase) &+ UInt64(idCount)
  }
}

/// One PCI root complex node's validated translation evidence. `malformed`
/// rows — overlapping input coverage, ambiguous firmware — refuse the whole
/// root complex rather than translating some requesters exactly, exactly as
/// a malformed device-tree nexus refuses its whole host.
public struct FirmwareIortRootComplex: Equatable, Sendable {
  public let segment: UInt16
  /// The root complex's cache-coherent attribute. A non-coherent device
  /// needs cache maintenance around DMA the platform does not snoop.
  public let coherent: Bool
  /// Input-base-sorted DMA mapping rows. Disjointness is a parse-time
  /// invariant; mappings that terminate interrupts at an ITS group are not
  /// rows here because the kernel remaps every interrupt itself.
  public let rows: [FirmwareIortRow]
  public let malformed: Bool

  public init(segment: UInt16, coherent: Bool, rows: [FirmwareIortRow], malformed: Bool) {
    self.segment = segment
    self.coherent = coherent
    self.rows = rows
    self.malformed = malformed
  }

  /// Translate one segment-local requester identifier. Binary search over
  /// the disjoint sorted rows; the output displacement is the requester's
  /// distance inside its row, or zero for a single mapping.
  public func translation(for requester: UInt32) -> FirmwareIortTranslation {
    guard !malformed else { return .malformed }
    var low = 0
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      let row = rows[middle]
      if UInt64(requester) < UInt64(row.inputBase) {
        high = middle
      } else if UInt64(requester) >= row.inputEnd {
        low = middle + 1
      } else {
        let displacement = row.single ? 0 : requester &- row.inputBase
        return .stream(unit: row.unit, streamId: row.outputBase &+ displacement)
      }
    }
    return .untranslated
  }
}

/// The validated, indexed translation evidence of one complete immutable
/// ACPI IORT. A structurally invalid table — bad signature, length or
/// checksum, malformed nodes, units this kernel does not drive, chained or
/// unresolvable mappings — is not partially trusted: every translation
/// answers `malformed`. A segment firmware does not describe at all answers
/// `untranslated`: firmware makes no isolation claim, so no function of the
/// segment may receive a slot.
public struct FirmwareIortSet: Equatable, Sendable {
  /// Every validated generic SMMUv3 unit, sorted by table offset. The
  /// platform reserves each unit's register window and programs the unit;
  /// enumeration only names them as translation targets.
  public let units: [FirmwareIortUnit]
  /// Every validated root complex, sorted by segment.
  public let rootComplexes: [FirmwareIortRootComplex]
  /// False when the table failed structural validation anywhere. No row is
  /// then trustworthy, however plausible it looked.
  public let valid: Bool

  private init(units: [FirmwareIortUnit], rootComplexes: [FirmwareIortRootComplex], valid: Bool) {
    self.units = units
    self.rootComplexes = rootComplexes
    self.valid = valid
  }

  /// The translation evidence of one segment. A malformed table or a
  /// malformed root complex answers `malformed` for every requester; a
  /// segment the table does not describe answers `untranslated`.
  public func translation(segment: UInt16, requester: UInt32) -> FirmwareIortTranslation {
    guard valid else { return .malformed }
    var low = 0
    var high = rootComplexes.count
    while low < high {
      let middle = (low + high) / 2
      let complex = rootComplexes[middle]
      if segment < complex.segment {
        high = middle
      } else if segment > complex.segment {
        low = middle + 1
      } else {
        return complex.translation(for: requester)
      }
    }
    return .untranslated
  }

  /// Parse and validate the complete table once. The parse never fails
  /// closed into absence: a malformed table is representable evidence whose
  /// every translation is `malformed`, so composition can keep enumerating
  /// the machine while refusing slots firmware cannot isolate.
  public init<S: ByteSource>(table: S) {
    func invalid() -> FirmwareIortSet { FirmwareIortSet(units: [], rootComplexes: [], valid: false) }
    let length = table.byteCount()
    guard length >= 48, length <= 1 << 20 else { self = invalid(); return }
    func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
      return value
    }
    guard le(0, 4) == 0x5452_4f49, le(4, 4) == length, le(44, 4) == 0 else {
      self = invalid(); return
    }
    var checksum: UInt8 = 0
    for i in 0..<length { checksum &+= table.byteAt(i) }
    guard checksum == 0 else { self = invalid(); return }
    let nodeCount = le(36, 4)
    let firstNode = le(40, 4)
    guard firstNode >= 48, firstNode < length, nodeCount != 0, nodeCount <= length / 16 else {
      self = invalid(); return
    }

    // One indexed structural pass over every node, with the same per-type
    // rules as the per-requester reader.
    var nodes: [(at: UInt64, type: UInt8, size: UInt64, mappingCount: UInt64, mappingOffset: UInt64)] = []
    var at = firstNode
    var counted: UInt64 = 0
    var structurallyValid = true
    while counted < nodeCount, structurallyValid {
      guard length - at >= 16 else { structurallyValid = false; break }
      let type = table.byteAt(at)
      let size = le(at + 1, 2)
      let mappingCount = le(at + 8, 4)
      let mappingOffset = le(at + 12, 4)
      guard size >= 16, size <= length - at else { structurallyValid = false; break }
      let end = at + size
      guard mappingCount <= 256 else { structurallyValid = false; break }
      if mappingCount != 0 {
        guard mappingOffset >= 16, mappingOffset + mappingCount * 20 <= size else {
          structurallyValid = false; break
        }
      }
      switch type {
      case 0:
        guard size >= 20, le(at + 16, 4) != 0, le(at + 16, 4) * 4 + 20 <= size else {
          structurallyValid = false; break
        }
      case 1:
        guard size >= 16 + 4 + 8 + 1 + 1 else { structurallyValid = false; break }
        var terminated = false
        for i in (at + 29)..<end where table.byteAt(i) == 0 { terminated = true }
        guard terminated else { structurallyValid = false; break }
      case 2:
        guard size >= 16 + 19 else { structurallyValid = false; break }
        let paddingEnd = mappingCount == 0 ? end : at + mappingOffset
        guard paddingEnd >= at + 35 else { structurallyValid = false; break }
        for i in (at + 35)..<paddingEnd where table.byteAt(i) != 0 {
          structurallyValid = false; break
        }
        guard structurallyValid else { break }
        let coherency = le(at + 16, 8) & 0xffff_ffff
        guard coherency <= 1 else { structurallyValid = false; break }
      case 3:
        // SMMUv1/v2: this kernel drives no such unit.
        structurallyValid = false
      case 4:
        guard size >= 68, le(at + 28, 4) == 0 else { structurallyValid = false; break }
        let base = le(at + 16, 8)
        guard base != 0, base & 0xfff == 0, base >> 52 == 0 else { structurallyValid = false; break }
        guard le(at + 40, 4) == 0 else { structurallyValid = false; break }
        let flags = le(at + 24, 4)
        guard flags & ~UInt64(0x1f) == 0 else { structurallyValid = false; break }
        if flags & 0x10 != 0 {
          guard le(at + 64, 4) < mappingCount else { structurallyValid = false; break }
        }
      case 5:
        guard size >= 16 + 16 else { structurallyValid = false; break }
      default:
        structurallyValid = false
      }
      if structurallyValid {
        nodes.append((at: at, type: type, size: size, mappingCount: mappingCount,
          mappingOffset: mappingOffset))
      }
      counted &+= 1
      at = end
    }
    guard structurallyValid, at <= length, counted == nodeCount else {
      self = invalid(); return
    }

    func nodeType(at reference: UInt64) -> UInt8? {
      for node in nodes where node.at == reference { return node.type }
      return nil
    }

    // Validate every ID mapping of every node: exact shape, in-table output
    // reference and an output type that can terminate the mapping.
    var units: [FirmwareIortUnit] = []
    for node in nodes {
      if node.type == 4 {
        units.append(
          FirmwareIortUnit(
            offset: node.at,
            registers: DeviceRange(base: le(node.at + 16, 8), length: 0x2_0000),
            eventGsiv: UInt32(le(node.at + 44, 4)), priGsiv: UInt32(le(node.at + 48, 4)),
            gerrGsiv: UInt32(le(node.at + 52, 4)), syncGsiv: UInt32(le(node.at + 56, 4))))
      }
      for m in 0..<node.mappingCount {
        let entry = node.at + node.mappingOffset + m * 20
        let inputBase = le(entry, 4)
        let idCount = le(entry + 4, 4)
        let flags = le(entry + 16, 4)
        guard flags & ~UInt64(1) == 0 else { self = invalid(); return }
        if flags & 1 == 0 {
          guard idCount != 0, inputBase + idCount - 1 < (1 << 32) else {
            self = invalid(); return
          }
        }
        guard let target = nodeType(at: le(entry + 12, 4)) else { self = invalid(); return }
        switch target {
        case 0, 4:
          break
        default:
          // Chained translation is refused rather than implemented by
          // guessing, exactly as in the per-requester reader.
          self = invalid(); return
        }
      }
    }

    // Each root complex's DMA rows, validated whole and indexed: overlapping
    // input coverage makes the doubly claimed requester ambiguous firmware,
    // so the root complex — never the table — is malformed. Output
    // arithmetic is validated eagerly so a translated stream identifier can
    // never leave the 32-bit space.
    var complexes: [FirmwareIortRootComplex] = []
    for node in nodes where node.type == 2 {
      let segment = UInt16(le(node.at + 28, 4) & 0xffff)
      guard le(node.at + 28, 4) <= UInt64(UInt16.max) else { self = invalid(); return }
      let coherent = le(node.at + 16, 8) & 0xffff_ffff == 1
      var rows: [FirmwareIortRow] = []
      var malformed = false
      for m in 0..<node.mappingCount {
        let entry = node.at + node.mappingOffset + m * 20
        let reference = le(entry + 12, 4)
        guard nodeType(at: reference) == 4 else { continue }
        let inputBase = UInt32(le(entry, 4))
        let idCount = UInt32(le(entry + 4, 4))
        let outputBase = UInt32(le(entry + 8, 4))
        let single = le(entry + 16, 4) & 1 != 0
        if !single, UInt64(outputBase) + UInt64(idCount) - 1 >= (1 << 32) {
          malformed = true
          break
        }
        rows.append(
          FirmwareIortRow(
            inputBase: inputBase, idCount: idCount, outputBase: outputBase,
            unit: reference, single: single))
      }
      if !malformed, rows.count > 1 {
        rows.sort {
          $0.inputBase != $1.inputBase ? $0.inputBase < $1.inputBase : $0.inputEnd < $1.inputEnd
        }
        for index in 1..<rows.count {
          if UInt64(rows[index].inputBase) < rows[index - 1].inputEnd {
            malformed = true
            break
          }
        }
      }
      complexes.append(
        FirmwareIortRootComplex(
          segment: segment, coherent: coherent, rows: malformed ? [] : rows, malformed: malformed))
    }
    // Two root complexes claiming one segment make the segment's translation
    // ambiguous at the table level.
    let segments = complexes.map(\.segment)
    if Set(segments).count != segments.count { self = invalid(); return }
    complexes.sort { $0.segment < $1.segment }
    units.sort { $0.offset < $1.offset }
    self = FirmwareIortSet(units: units, rootComplexes: complexes, valid: true)
  }
}
