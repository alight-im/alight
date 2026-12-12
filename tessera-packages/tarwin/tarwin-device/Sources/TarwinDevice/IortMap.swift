import KCore

/// Whether the eight memory-access property bytes of an IORT node use only
/// architectural values: cache coherency is exactly zero or one, the two
/// reserved bytes are zero, and the allocation-hint and memory-attribute
/// bytes use only their defined low bits. This is table-shape validation,
/// not an interpretation of what the hints mean.
func validFirmwareIortMemoryProperties(_ value: UInt64) -> Bool {
  (value & 0xffff_ffff) <= 1
    && (value & 0x00ff_ff00_0000_0000) == 0
    && ((value >> 32) & 0xf0) == 0
    && ((value >> 56) & 0xf8) == 0
}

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
  /// The node's raw flags, proximity-domain field and device-ID mapping
  /// index. Their architectural interpretation belongs to the unit owner;
  /// preserving them here prevents enumeration from rereading mutable table
  /// bytes or dropping firmware evidence it does not yet consume.
  public let flags: UInt32
  public let proximityDomain: UInt32
  public let deviceIdMappingIndex: UInt32
}

/// One validated ITS group node of the table. `offset` is the node's
/// table-relative start and therefore its exact identity inside this table;
/// `identifiers` are the GIC ITS hardware identifiers firmware grouped here.
/// The list preserves the node's order because multi-ITS routing composition,
/// not table parsing, chooses how identifiers are used.
public struct FirmwareIortItsGroup: Equatable, Sendable {
  public let offset: UInt64
  public let identifiers: [UInt32]

  public init(offset: UInt64, identifiers: [UInt32]) {
    self.offset = offset
    self.identifiers = identifiers
  }
}

/// One validated interrupt ID mapping row. The output target is always an ITS
/// group. These rows are not DMA rows: one input identifier may legitimately
/// appear once in DMA coverage and once in interrupt coverage. `outputBase`
/// is the output identifier at the row's input base; translation applies the
/// same exact displacement rule as DMA rows, and single rows cover exactly
/// their input base.
public struct FirmwareIortInterruptRow: Equatable, Sendable {
  public let inputBase: UInt32
  /// The number of consecutive identifiers the row covers. A single-mapping
  /// row covers exactly one: its input base.
  public let idCount: UInt32
  public let outputBase: UInt32
  public let itsGroup: UInt64
  public let single: Bool

  /// The first identifier above the row's coverage, for ordering and
  /// disjointness. Single rows cover exactly their input base.
  public var inputEnd: UInt64 {
    single ? UInt64(inputBase) &+ 1 : UInt64(inputBase) &+ UInt64(idCount)
  }
}

/// The result of translating one interrupt input identifier through firmware's
/// ITS-group mappings.
public enum FirmwareIortInterruptTranslation: Equatable, Sendable {
  /// Exactly one row covers the input identifier. `itsGroup` is the output
  /// node's table offset; `outputId` is the row's output base plus the input
  /// identifier's displacement inside the row. The interrupt-controller owner
  /// interprets that output identifier for the architecture's ITS programming.
  case output(itsGroup: UInt64, outputId: UInt32)
  /// No interrupt row covers the input identifier.
  case unrouted
  /// The table or this node's interrupt rows are malformed.
  case malformed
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

/// One output stream range a named component may generate through one of
/// its validated DMA rows. `count` is never zero: a single-ID mapping row
/// covers exactly its output base. Output ranges are table evidence in row
/// order after input sorting; they are not coalesced because coincident or
/// adjacent streams can still be distinct firmware decisions.
public struct FirmwareIortStreamRange: Equatable, Sendable {
  public let unit: UInt64
  public let outputBase: UInt32
  public let count: UInt32

  public init(unit: UInt64, outputBase: UInt32, count: UInt32) {
    self.unit = unit
    self.outputBase = outputBase
    self.count = count
  }

  /// The first stream identifier above the range. Output arithmetic was
  /// validated in the 32-bit identifier space when the table was parsed.
  public var end: UInt64 { UInt64(outputBase) + UInt64(count) }
}

/// One named-component node: the IORT's DMA evidence for one platform
/// device. `objectName` is the node's NUL-terminated object-name bytes with
/// the terminator removed, preserved as bytes rather than text so inventory
/// composition can compare the exact ACPI namespace path. `nodeFlags`,
/// `memoryProperties` and `memoryAddressSizeLimit` are the node's fixed
/// firmware fields; their platform interpretation belongs to the composition
/// consuming them. Rows are the
/// component's validated DMA mappings, sorted by input base. A malformed row
/// set refuses this component alone, exactly as malformed PCI rows refuse
/// only their root complex.
public struct FirmwareIortNamedComponent: Equatable, Sendable {
  // `malformed` implies `rows.isEmpty`: partial row evidence is never
  // published as attachable firmware fact.
  public let offset: UInt64
  public let objectName: [UInt8]
  public let nodeFlags: UInt32
  public let memoryProperties: UInt64
  public let memoryAddressSizeLimit: UInt8
  public let rows: [FirmwareIortRow]
  public let malformed: Bool
  /// Input-base-sorted interrupt mappings to ITS groups. These rows are
  /// independent of DMA rows: overlapping or overflowing interrupt evidence
  /// makes only interrupt routing malformed, while malformed DMA or object
  /// evidence still makes the component unusable as a whole.
  public let interruptRows: [FirmwareIortInterruptRow]
  public let interruptRowsMalformed: Bool

  public init(
    offset: UInt64, objectName: [UInt8], nodeFlags: UInt32, memoryProperties: UInt64,
    memoryAddressSizeLimit: UInt8, rows: [FirmwareIortRow], malformed: Bool,
    interruptRows: [FirmwareIortInterruptRow] = [], interruptRowsMalformed: Bool = false
  ) {
    self.offset = offset
    self.objectName = objectName
    self.nodeFlags = nodeFlags
    self.memoryProperties = memoryProperties
    self.memoryAddressSizeLimit = memoryAddressSizeLimit
    self.rows = malformed ? [] : rows
    self.malformed = malformed
    self.interruptRows = malformed || interruptRowsMalformed ? [] : interruptRows
    self.interruptRowsMalformed = interruptRowsMalformed
  }

  /// The component's cache-coherent attribute, using the same bit position
  /// as the root-complex memory-access properties this reader validates.
  public var coherent: Bool { (memoryProperties & 1) != 0 }

  /// Translate one device-local input identifier. Platform-device bindings
  /// that do not expose such an identifier use `streamRanges` instead: the
  /// complete output evidence firmware assigned the component.
  public func translation(for input: UInt32) -> FirmwareIortTranslation {
    guard !malformed else { return .malformed }
    var low = 0
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      let row = rows[middle]
      if UInt64(input) < UInt64(row.inputBase) {
        high = middle
      } else if UInt64(input) >= row.inputEnd {
        low = middle + 1
      } else {
        let displacement = row.single ? 0 : input &- row.inputBase
        return .stream(unit: row.unit, streamId: row.outputBase &+ displacement)
      }
    }
    return .untranslated
  }

  /// Translate one device-local interrupt input identifier. Platform-device
  /// bindings that do not expose such an identifier must not guess one; they
  /// can use `interruptRows` only as complete routing evidence.
  public func interruptTranslation(for input: UInt32) -> FirmwareIortInterruptTranslation {
    guard !malformed, !interruptRowsMalformed else { return .malformed }
    var low = 0
    var high = interruptRows.count
    while low < high {
      let middle = (low + high) / 2
      let row = interruptRows[middle]
      if UInt64(input) < UInt64(row.inputBase) {
        high = middle
      } else if UInt64(input) >= row.inputEnd {
        low = middle + 1
      } else {
        let displacement = row.single ? 0 : input &- row.inputBase
        return .output(itsGroup: row.itsGroup, outputId: row.outputBase &+ displacement)
      }
    }
    return .unrouted
  }

  /// Every output stream interval firmware assigns this component. These
  /// are the conservative attachment identities of a device whose binding
  /// cannot name which input identifier a transaction used.
  public var streamRanges: [FirmwareIortStreamRange] {
    guard !malformed else { return [] }
    return rows.map {
      FirmwareIortStreamRange(
        unit: $0.unit, outputBase: $0.outputBase, count: $0.single ? 1 : $0.idCount)
    }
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
  /// rows here because they carry interrupt-routing evidence instead.
  public let rows: [FirmwareIortRow]
  public let malformed: Bool
  /// Input-base-sorted interrupt mappings to ITS groups. They live beside,
  /// never inside, `rows` because a PCI requester identifier can legitimately
  /// have one DMA mapping and one interrupt mapping.
  public let interruptRows: [FirmwareIortInterruptRow]
  /// True when overlapping input coverage or impossible output arithmetic
  /// makes interrupt routing ambiguous. This evidence failure is separate
  /// from `malformed` DMA coverage: it never grants routing, but it also
  /// never discards exact DMA translation evidence.
  public let interruptRowsMalformed: Bool
  /// Raw fixed fields after the node header. Enumeration preserves them
  /// exactly; PASID and ATS feature composition interprets the architectural
  /// bit meanings under the device's own admission rules.
  public let memoryProperties: UInt64
  public let atsAttribute: UInt32
  public let memoryAddressSizeLimit: UInt8
  public let pasidCapabilities: UInt16
  /// Revision-4 root-complex flags. Zero both when the flag byte collection
  /// is absent in an earlier revision and when firmware states no support.
  public let flags: UInt32

  public init(
    segment: UInt16, coherent: Bool, rows: [FirmwareIortRow], malformed: Bool,
    memoryProperties: UInt64 = 0, atsAttribute: UInt32 = 0,
    memoryAddressSizeLimit: UInt8 = 0, pasidCapabilities: UInt16 = 0, flags: UInt32 = 0,
    interruptRows: [FirmwareIortInterruptRow] = [], interruptRowsMalformed: Bool = false
  ) {
    self.segment = segment
    self.coherent = coherent
    self.rows = rows
    self.malformed = malformed
    self.memoryProperties = memoryProperties
    self.atsAttribute = atsAttribute
    self.memoryAddressSizeLimit = memoryAddressSizeLimit
    self.pasidCapabilities = pasidCapabilities
    self.flags = flags
    self.interruptRows = interruptRowsMalformed ? [] : interruptRows
    self.interruptRowsMalformed = interruptRowsMalformed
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

  /// Translate one segment-local interrupt input identifier, normally a PCI
  /// requester identifier as firmware's MSI mapping names it. Binary search
  /// over the disjoint sorted interrupt rows; output displacement follows
  /// exactly the same mapping arithmetic as DMA rows.
  public func interruptTranslation(for input: UInt32) -> FirmwareIortInterruptTranslation {
    guard !interruptRowsMalformed else { return .malformed }
    var low = 0
    var high = interruptRows.count
    while low < high {
      let middle = (low + high) / 2
      let row = interruptRows[middle]
      if UInt64(input) < UInt64(row.inputBase) {
        high = middle
      } else if UInt64(input) >= row.inputEnd {
        low = middle + 1
      } else {
        let displacement = row.single ? 0 : input &- row.inputBase
        return .output(itsGroup: row.itsGroup, outputId: row.outputBase &+ displacement)
      }
    }
    return .unrouted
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
  /// Every validated ITS group, sorted by table offset. Interrupt mappings
  /// name groups by this exact table-relative offset rather than by array
  /// position inside one immutable table generation.
  public let itsGroups: [FirmwareIortItsGroup]
  /// Every validated root complex, sorted by segment.
  public let rootComplexes: [FirmwareIortRootComplex]
  /// Every named component in table order, with its own DMA rows indexed.
  public let namedComponents: [FirmwareIortNamedComponent]
  /// False when the table failed structural validation anywhere. No row is
  /// then trustworthy, however plausible it looked.
  public let valid: Bool
  /// Unique object names of usable components. The association itself is a
  /// table-validated exact key, so lookup never scans the node population.
  private let namedComponentIndex: [[UInt8]: Int]

  private init(
    units: [FirmwareIortUnit], itsGroups: [FirmwareIortItsGroup],
    rootComplexes: [FirmwareIortRootComplex],
    namedComponents: [FirmwareIortNamedComponent], valid: Bool
  ) {
    self.units = units
    self.itsGroups = itsGroups
    self.rootComplexes = rootComplexes
    self.namedComponents = namedComponents
    self.valid = valid
    var index: [[UInt8]: Int] = [:]
    for (position, component) in namedComponents.enumerated() where !component.malformed {
      index[component.objectName] = position
    }
    namedComponentIndex = index
  }

  /// The usable named component carrying exactly these object-name bytes,
  /// or nil when the table has none or the component is malformed. The key
  /// is byte exact: normalization or Unicode interpretation would make a
  /// different firmware object appear to be the same device.
  public func namedComponent(forObjectName objectName: [UInt8]) -> FirmwareIortNamedComponent? {
    guard valid, let position = namedComponentIndex[objectName] else { return nil }
    return namedComponents[position]
  }

  /// The ITS group at one exact node offset, by binary search. Interrupt rows
  /// carry offsets rather than array positions so this lookup is indexed.
  public func itsGroup(at offset: UInt64) -> FirmwareIortItsGroup? {
    guard valid else { return nil }
    var low = 0
    var high = itsGroups.count
    while low < high {
      let middle = (low + high) / 2
      let group = itsGroups[middle]
      if offset < group.offset {
        high = middle
      } else if offset > group.offset {
        low = middle + 1
      } else {
        return group
      }
    }
    return nil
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

  /// The interrupt-routing evidence of one segment. This is independent of
  /// DMA translation failure ownership: malformed interrupt rows refuse
  /// interrupt routing without pretending firmware's DMA coverage was absent,
  /// and exact DMA rows beside them remain DMA evidence.
  public func interruptTranslation(segment: UInt16, requester: UInt32)
    -> FirmwareIortInterruptTranslation
  {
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
        return complex.interruptTranslation(for: requester)
      }
    }
    return .unrouted
  }

  /// Parse and validate the complete table once. The parse never fails
  /// closed into absence: a malformed table is representable evidence whose
  /// every translation is `malformed`, so composition can keep enumerating
  /// the machine while refusing slots firmware cannot isolate.
  public init<S: ByteSource>(table: S) {
    func invalid() -> FirmwareIortSet {
      FirmwareIortSet(
        units: [], itsGroups: [], rootComplexes: [], namedComponents: [], valid: false)
    }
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
        guard validFirmwareIortMemoryProperties(le(at + 20, 8)),
          le(at + 16, 4) & ~UInt64(0x3f) == 0
        else { structurallyValid = false; break }
        var terminated = false
        for i in (at + 29)..<end where table.byteAt(i) == 0 { terminated = true }
        guard terminated else { structurallyValid = false; break }
      case 2:
        guard size >= 16 + 19 else { structurallyValid = false; break }
        let revision = table.byteAt(at + 3)
        let fixedEnd = revision >= 4 ? at + 40 : at + 35
        guard fixedEnd <= end else { structurallyValid = false; break }
        if revision >= 4 {
          // Byte 35 remains reserved zero; the flags word follows it.
          guard table.byteAt(at + 35) == 0, le(at + 36, 4) & ~UInt64(1) == 0
          else { structurallyValid = false; break }
        }
        let paddingEnd = mappingCount == 0 ? end : at + mappingOffset
        guard paddingEnd >= fixedEnd else { structurallyValid = false; break }
        for i in fixedEnd..<paddingEnd where table.byteAt(i) != 0 {
          structurallyValid = false; break
        }
        guard structurallyValid else { break }
        guard validFirmwareIortMemoryProperties(le(at + 16, 8)),
          le(at + 24, 4) & ~UInt64(7) == 0,
          le(at + 33, 2) & ~UInt64(0x1f) == 0
        else { structurallyValid = false; break }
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
    var itsGroups: [FirmwareIortItsGroup] = []
    for node in nodes {
      if node.type == 4 {
        units.append(
          FirmwareIortUnit(
            offset: node.at,
            registers: DeviceRange(base: le(node.at + 16, 8), length: 0x2_0000),
            eventGsiv: UInt32(le(node.at + 44, 4)), priGsiv: UInt32(le(node.at + 48, 4)),
            gerrGsiv: UInt32(le(node.at + 52, 4)), syncGsiv: UInt32(le(node.at + 56, 4)),
            flags: UInt32(le(node.at + 24, 4)), proximityDomain: UInt32(le(node.at + 60, 4)),
            deviceIdMappingIndex: UInt32(le(node.at + 64, 4))))
      } else if node.type == 0 {
        let count = le(node.at + 16, 4)
        var identifiers: [UInt32] = []
        identifiers.reserveCapacity(Int(count))
        for index in 0..<count {
          identifiers.append(UInt32(le(node.at + 20 + index * 4, 4)))
        }
        itsGroups.append(FirmwareIortItsGroup(offset: node.at, identifiers: identifiers))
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

    // DMA rows of one mapping-bearing node, validated whole and indexed:
    // overlapping input coverage makes the doubly claimed identifier
    // ambiguous firmware, so the owning node — never the table — is
    // malformed. Output arithmetic is validated eagerly so a translated
    // stream identifier can never leave the 32-bit space.
    func dmaRows(
      of node: (at: UInt64, type: UInt8, size: UInt64, mappingCount: UInt64, mappingOffset: UInt64)
    ) -> (rows: [FirmwareIortRow], malformed: Bool) {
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
      return (malformed ? [] : rows, malformed)
    }

    // Interrupt rows of one mapping-bearing node. They use the same bounded
    // input/output arithmetic as DMA rows but are indexed independently:
    // interrupt and DMA mappings may cover the same input identifiers, so
    // cross-kind adjacency or coincidence is not an overlap. Only ambiguity
    // inside interrupt coverage refuses interrupt routing for the owning
    // node.
    func interruptRows(
      of node: (at: UInt64, type: UInt8, size: UInt64, mappingCount: UInt64, mappingOffset: UInt64)
    ) -> (rows: [FirmwareIortInterruptRow], malformed: Bool) {
      var rows: [FirmwareIortInterruptRow] = []
      var malformed = false
      for m in 0..<node.mappingCount {
        let entry = node.at + node.mappingOffset + m * 20
        let reference = le(entry + 12, 4)
        guard nodeType(at: reference) == 0 else { continue }
        let inputBase = UInt32(le(entry, 4))
        let idCount = UInt32(le(entry + 4, 4))
        let outputBase = UInt32(le(entry + 8, 4))
        let single = le(entry + 16, 4) & 1 != 0
        if !single, UInt64(outputBase) + UInt64(idCount) - 1 >= (1 << 32) {
          malformed = true
          break
        }
        rows.append(
          FirmwareIortInterruptRow(
            inputBase: inputBase, idCount: idCount, outputBase: outputBase,
            itsGroup: reference, single: single))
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
      return (malformed ? [] : rows, malformed)
    }

    var complexes: [FirmwareIortRootComplex] = []
    for node in nodes where node.type == 2 {
      let segment = UInt16(le(node.at + 28, 4) & 0xffff)
      guard le(node.at + 28, 4) <= UInt64(UInt16.max) else { self = invalid(); return }
      let coherent = le(node.at + 16, 8) & 0xffff_ffff == 1
      let rows = dmaRows(of: node)
      let interrupts = interruptRows(of: node)
      complexes.append(
        FirmwareIortRootComplex(
          segment: segment, coherent: coherent, rows: rows.rows, malformed: rows.malformed,
          memoryProperties: le(node.at + 16, 8), atsAttribute: UInt32(le(node.at + 24, 4)),
          memoryAddressSizeLimit: UInt8(le(node.at + 32, 1)),
          pasidCapabilities: UInt16(le(node.at + 33, 2)),
          flags: table.byteAt(node.at + 3) >= 4 ? UInt32(le(node.at + 36, 4)) : 0,
          interruptRows: interrupts.rows, interruptRowsMalformed: interrupts.malformed))
    }

    // Named components are platform-device DMA evidence. Their object-name
    // bytes end at the first NUL inside the structurally validated node; an
    // empty name cannot be associated with one ACPI namespace device and is
    // malformed component evidence. Rows are indexed by the same complete
    // disjointness rule as PCI rows.
    var namedComponents: [FirmwareIortNamedComponent] = []
    for node in nodes where node.type == 1 {
      let end = node.at + node.size
      var nameEnd = node.at + 29
      while nameEnd < end, table.byteAt(nameEnd) != 0 { nameEnd += 1 }
      var objectName: [UInt8] = []
      objectName.reserveCapacity(Int(nameEnd - (node.at + 29)))
      for byte in (node.at + 29)..<nameEnd { objectName.append(table.byteAt(byte)) }
      let memoryProperties = le(node.at + 20, 8)
      let nodeFlags = UInt32(le(node.at + 16, 4))
      let rows = dmaRows(of: node)
      let interrupts = interruptRows(of: node)
      let malformed = objectName.isEmpty || rows.malformed
      namedComponents.append(
        FirmwareIortNamedComponent(
          offset: node.at, objectName: objectName, nodeFlags: nodeFlags,
          memoryProperties: memoryProperties,
          memoryAddressSizeLimit: UInt8(le(node.at + 28, 1)),
          rows: malformed ? [] : rows.rows, malformed: malformed,
          interruptRows: interrupts.rows, interruptRowsMalformed: interrupts.malformed))
    }
    // Two root complexes claiming one segment, or two named components
    // carrying one object name, make firmware's device association ambiguous
    // at the table level.
    var objectNames = Set<[UInt8]>()
    for component in namedComponents where !component.objectName.isEmpty {
      guard objectNames.insert(component.objectName).inserted else { self = invalid(); return }
    }
    let segments = complexes.map(\.segment)
    if Set(segments).count != segments.count { self = invalid(); return }
    complexes.sort { $0.segment < $1.segment }
    units.sort { $0.offset < $1.offset }
    itsGroups.sort { $0.offset < $1.offset }
    self = FirmwareIortSet(
      units: units, itsGroups: itsGroups, rootComplexes: complexes,
      namedComponents: namedComponents, valid: true)
  }
}
