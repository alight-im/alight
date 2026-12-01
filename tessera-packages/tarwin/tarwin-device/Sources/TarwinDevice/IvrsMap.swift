import KCore

// Indexed whole-table ACPI IVRS coverage (Tarwin.md section 19.1). The
// per-requester reader answers one function by scanning the conservative
// table shape; machine enumeration asks that question of every function of
// a host. The immutable table is therefore validated once here, its device
// entries are normalized into ordered coverage rows, and translation is a
// binary search rather than a scan whose cost repeats for every function.
// The accepted subset is exactly `firmwareAmdVi`'s: IVHD blocks, endpoint
// and alias entries, special-device entries, no unity-mapped memory blocks,
// no unknown entries and no pass-through settings on endpoint coverage.

/// The result of translating one PCI requester through one segment's
/// validated AMD IOMMU coverage.
public enum FirmwareIvrsTranslation: Equatable, Sendable {
  /// Exactly one unit covers the requester. `unit` is the table-relative
  /// offset of the first IVHD block describing that unit; `requester` is the
  /// device-table index transactions arrive under — the function's own
  /// requester identifier or the alias firmware names. Functions arriving
  /// under one `(unit, requester)` pair are inseparable.
  case translated(unit: UInt64, requester: UInt16)
  /// Firmware makes no endpoint coverage claim for this requester, or the
  /// device-table index is explicitly firmware's interrupt-source index.
  case untranslated
  /// The table, or this requester's coverage in it, is ambiguous or unsafe.
  case malformed
}

/// One accepted IVHD hardware-unit description. A unit may be described by
/// both a legacy and an extended block; `unit` is the first description's
/// table-relative offset and is the identity translation uses for both.
public struct FirmwareIvrsUnit: Equatable, Sendable {
  public let unit: UInt64
  /// This description's own table-relative offset.
  public let offset: UInt64
  public let segment: UInt16
  /// The architectural register window. The trusted platform memory map
  /// owns reserving it before the unit is programmed.
  public let registers: DeviceRange
  /// The unit forwards address-translation-cache traffic (PCIe ATS).
  public let ats: Bool
  /// The IVHD type of this description.
  public let type: UInt8
}

private enum IvrsCoverage: Equatable, Sendable {
  case uncovered
  /// Coverage whose device-table index is the input requester itself.
  case identity
  /// Coverage whose device-table index is the constant alias firmware named.
  case constant(UInt16)
  case malformed
}

private struct IvrsCoverageRow: Equatable, Sendable {
  var start: UInt32
  /// Exclusive end in the 0...65,536 requester domain.
  var end: UInt32
  var coverage: IvrsCoverage
}

private struct IvrsCoverageEntry: Equatable, Sendable {
  var start: UInt32
  var end: UInt32
  var order: UInt32
  /// Nil means the input requester is its own device-table index.
  var alias: UInt16?
}

private struct IvrsCoverageEvent: Equatable, Sendable {
  var coordinate: UInt32
  var order: UInt32
  var starting: Bool
}

private struct IvrsOrderHeap: Sendable {
  private var values: [UInt32] = []

  var minimum: UInt32? { values.first }

  mutating func push(_ value: UInt32) {
    values.append(value)
    var child = values.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard values[child] < values[parent] else { return }
      values.swapAt(child, parent)
      child = parent
    }
  }

  mutating func popMinimum() {
    guard !values.isEmpty else { return }
    let last = values.removeLast()
    guard !values.isEmpty else { return }
    values[0] = last
    var parent = 0
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      guard left < values.count else { return }
      let child = right < values.count && values[right] < values[left] ? right : left
      guard values[child] < values[parent] else { return }
      values.swapAt(child, parent)
      parent = child
    }
  }
}

private struct IvrsParsedBlock: Equatable, Sendable {
  var offset: UInt64
  var unit: UInt64
  var segment: UInt16
  var base: UInt64
  var ats: Bool
  var type: UInt8
  var rows: [IvrsCoverageRow]
}

private struct IvrsSegmentEvidence: Equatable, Sendable {
  var segment: UInt16
  /// Device-table indices claimed by firmware interrupt sources. A claim is
  /// explicit non-endpoint use, so the input requester is never slot coverage.
  var excludedRequesters: [UInt16]
  /// Endpoint entries whose settings pass traffic this kernel does not pass
  /// through. For exactly the input requester they name, coverage is malformed;
  /// unrelated requesters do not inherit the failure.
  var malformedRequesters: [UInt16]
}

private struct IvrsUnitKey: Hashable, Sendable {
  var segment: UInt16
  var base: UInt64
}

private struct IvrsPendingBlock: Sendable {
  var offset: UInt64
  var segment: UInt16
  var base: UInt64
  var ats: Bool
  var type: UInt8
  var entries: [IvrsCoverageEntry]
  var firstAllOrder: UInt32?
  var malformedRequesters: [UInt16]
  var excludedRequesters: [UInt16]
}

private func sortedContains(_ values: [UInt16], _ value: UInt16) -> Bool {
  var low = 0
  var high = values.count
  while low < high {
    let middle = (low + high) / 2
    if value < values[middle] {
      high = middle
    } else if value > values[middle] {
      low = middle + 1
    } else {
      return true
    }
  }
  return false
}

/// Normalize one block's coverage entries into disjoint rows over the whole
/// 16-bit requester domain.
///
/// The row normalization preserves the per-requester scanner's ordering
/// rule exactly. An endpoint or range match after earlier coverage makes the
/// input ambiguous, except that an all-endpoints entry is idempotent: it
/// covers a requester only when no endpoint or range entry matched before
/// it, and it makes a later matching endpoint or range entry ambiguous. A
/// range therefore takes the position of its closing entry in this ordering,
/// because that is where the scanner first knows the range matches.
private func normalizeIvrsCoverage(
  entries: [IvrsCoverageEntry], firstAllOrder: UInt32?
) -> [IvrsCoverageRow] {
  var events: [IvrsCoverageEvent] = []
  events.reserveCapacity(entries.count * 2)
  for entry in entries {
    events.append(IvrsCoverageEvent(coordinate: entry.start, order: entry.order, starting: true))
    events.append(IvrsCoverageEvent(coordinate: entry.end, order: entry.order, starting: false))
  }
  events.sort {
    if $0.coordinate != $1.coordinate { return $0.coordinate < $1.coordinate }
    if $0.order != $1.order { return $0.order < $1.order }
    return !$0.starting && $1.starting
  }

  var rows: [IvrsCoverageRow] = []
  var insertions = IvrsOrderHeap()
  var removals = IvrsOrderHeap()
  var activeCount = 0

  func liveMinimum() -> UInt32? {
    while let inserted = insertions.minimum, let removed = removals.minimum, inserted == removed {
      insertions.popMinimum()
      removals.popMinimum()
    }
    return insertions.minimum
  }

  var entriesByOrder: [UInt32: IvrsCoverageEntry] = [:]
  for entry in entries { entriesByOrder[entry.order] = entry }

  func coverage(active: Int, minimumOrder: UInt32?) -> IvrsCoverage {
    if active == 0 { return firstAllOrder == nil ? .uncovered : .identity }
    guard active == 1, let order = minimumOrder else { return .malformed }
    if let firstAllOrder, firstAllOrder < order { return .malformed }
    guard let entry = entriesByOrder[order] else { return .malformed }
    return entry.alias.map(IvrsCoverage.constant) ?? .identity
  }

  func emit(_ start: UInt32, _ end: UInt32, _ value: IvrsCoverage) {
    guard start < end else { return }
    if var last = rows.last, last.coverage == value, last.end == start {
      last.end = end
      rows[rows.count - 1] = last
    } else {
      rows.append(IvrsCoverageRow(start: start, end: end, coverage: value))
    }
  }

  func apply(_ event: IvrsCoverageEvent) {
    if event.starting {
      insertions.push(event.order)
      activeCount += 1
    } else {
      removals.push(event.order)
      activeCount -= 1
    }
  }

  var eventIndex = 0
  while eventIndex < events.count, events[eventIndex].coordinate == 0 {
    apply(events[eventIndex])
    eventIndex += 1
  }
  var position: UInt32 = 0
  while position < 65_536 {
    let next = eventIndex < events.count ? events[eventIndex].coordinate : 65_536
    if next > position {
      emit(position, next, coverage(active: activeCount, minimumOrder: liveMinimum()))
      position = next
    }
    while eventIndex < events.count, events[eventIndex].coordinate == position {
      apply(events[eventIndex])
      eventIndex += 1
    }
  }
  return rows
}

private func lookupIvrsCoverage(_ rows: [IvrsCoverageRow], requester: UInt16) -> IvrsCoverage {
  let input = UInt32(requester)
  var low = 0
  var high = rows.count
  while low < high {
    let middle = (low + high) / 2
    let row = rows[middle]
    if input < row.start {
      high = middle
    } else if input >= row.end {
      low = middle + 1
    } else {
      return row.coverage
    }
  }
  return .uncovered
}

/// The validated, indexed DMA coverage of one complete immutable ACPI IVRS.
/// A structurally invalid table is representable evidence whose every
/// translation is `malformed`; a valid table keeps uncovered, explicitly
/// non-endpoint and ambiguous requester coverage distinct.
public struct FirmwareIvrsSet: Equatable, Sendable {
  /// Every accepted IVHD block in table order. Register-window reservation
  /// and unit programming remain trusted-platform integration work.
  public let units: [FirmwareIvrsUnit]
  /// False when the table failed structural validation anywhere. No row of
  /// it is then trustworthy, however plausible it looked.
  public let valid: Bool

  private let blocks: [IvrsParsedBlock]
  private let segments: [IvrsSegmentEvidence]

  private init(
    units: [FirmwareIvrsUnit], valid: Bool, blocks: [IvrsParsedBlock],
    segments: [IvrsSegmentEvidence]
  ) {
    self.units = units
    self.valid = valid
    self.blocks = blocks
    self.segments = segments
  }

  private func segmentEvidence(for segment: UInt16) -> IvrsSegmentEvidence? {
    var low = 0
    var high = segments.count
    while low < high {
      let middle = (low + high) / 2
      let evidence = segments[middle]
      if segment < evidence.segment {
        high = middle
      } else if segment > evidence.segment {
        low = middle + 1
      } else {
        return evidence
      }
    }
    return nil
  }

  /// The coverage of one segment-local requester. Lookup is binary over the
  /// segment list and then over each covering block's normalized rows. If
  /// several IVHD descriptions cover one requester they must agree exactly
  /// on unit, ATS shape and device-table index, exactly as the per-requester
  /// reader requires; disagreement is ambiguity of that requester, not of
  /// unrelated requesters.
  public func translation(segment: UInt16, requester: UInt16) -> FirmwareIvrsTranslation {
    guard valid else { return .malformed }
    if let evidence = segmentEvidence(for: segment) {
      if sortedContains(evidence.excludedRequesters, requester) { return .untranslated }
      if sortedContains(evidence.malformedRequesters, requester) { return .malformed }
    }

    var low = 0
    var high = blocks.count
    while low < high {
      let middle = (low + high) / 2
      if blocks[middle].segment < segment {
        low = middle + 1
      } else {
        high = middle
      }
    }
    let first = low

    struct Match: Equatable {
      var unit: UInt64
      var base: UInt64
      var ats: Bool
      var requester: UInt16
    }
    var match: Match?
    var index = first
    while index < blocks.count, blocks[index].segment == segment {
      let block = blocks[index]
      let coverage = lookupIvrsCoverage(block.rows, requester: requester)
      switch coverage {
      case .uncovered:
        break
      case .malformed:
        return .malformed
      case .identity, .constant:
        let deviceIndex: UInt16
        if case .constant(let alias) = coverage {
          deviceIndex = alias
        } else {
          deviceIndex = requester
        }
        let candidate = Match(
          unit: block.unit, base: block.base, ats: block.ats, requester: deviceIndex)
        if let existing = match {
          guard existing == candidate else { return .malformed }
        } else {
          match = candidate
        }
      }
      index += 1
    }
    guard let match else { return .untranslated }
    return .translated(unit: match.unit, requester: match.requester)
  }

  /// Parse and validate the complete table once. The parse does not consult
  /// the platform reservation callback of the per-requester reader: whether
  /// the register window is reserved is machine integration evidence, while
  /// this value is firmware translation evidence.
  public init<S: ByteSource>(table: S) {
    func invalid() -> FirmwareIvrsSet {
      FirmwareIvrsSet(units: [], valid: false, blocks: [], segments: [])
    }
    let length = table.byteCount()
    guard length >= 48, length <= 1 << 20 else { self = invalid(); return }
    func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
      return value
    }
    guard le(0, 4) == 0x5352_5649, le(4, 4) == length else {
      self = invalid(); return
    }
    var checksum: UInt8 = 0
    for i in 0..<length { checksum &+= table.byteAt(i) }
    guard checksum == 0 else { self = invalid(); return }

    var pending: [IvrsPendingBlock] = []
    var at: UInt64 = 48
    var structurallyValid = true
    while at < length, structurallyValid {
      guard length - at >= 4 else { structurallyValid = false; break }
      let type = table.byteAt(at)
      let size = le(at + 2, 2)
      guard size >= 4, size <= length - at else { structurallyValid = false; break }
      let end = at + size
      switch type {
      case 0x10, 0x11, 0x40:
        let header: UInt64 = type == 0x10 ? 24 : 40
        guard size >= header else { structurallyValid = false; break }
        let base = le(at + 8, 8)
        guard base != 0, base & 0x3fff == 0, base >> 52 == 0 else {
          structurallyValid = false
          break
        }
        let segment = UInt16(le(at + 16, 2))
        var entries: [IvrsCoverageEntry] = []
        var firstAllOrder: UInt32?
        var malformedRequesters: [UInt16] = []
        var excludedRequesters: [UInt16] = []
        var openRange: (first: UInt16, alias: UInt16?)?
        var entryOrder: UInt32 = 0
        var entry = at + header
        while entry < end, structurallyValid {
          let kind = table.byteAt(entry)
          let order = entryOrder
          entryOrder &+= 1
          let width: UInt64
          if kind < 0x40 {
            width = 4
          } else if kind < 0x80 {
            width = 8
          } else if kind == 0xf0 {
            guard end - entry >= 22 else {
              structurallyValid = false
              break
            }
            width = 22 + UInt64(table.byteAt(entry + 21))
          } else {
            structurallyValid = false
            break
          }
          guard end - entry >= width else {
            structurallyValid = false
            break
          }
          let id = UInt16(le(entry + 1, 2))
          let setting = table.byteAt(entry + 3)
          switch kind {
          case 0:
            break
          case 1:
            guard setting == 0 else {
              structurallyValid = false
              break
            }
            if firstAllOrder == nil { firstAllOrder = order }
          case 2, 0x42, 0x46:
            if setting != 0 {
              malformedRequesters.append(id)
            } else {
              entries.append(
                IvrsCoverageEntry(
                  start: UInt32(id), end: UInt32(id) + 1, order: order,
                  alias: kind == 0x42 ? UInt16(le(entry + 5, 2)) : nil))
            }
          case 3, 0x43, 0x47:
            guard openRange == nil, setting == 0 else {
              structurallyValid = false
              break
            }
            openRange = (id, kind == 0x43 ? UInt16(le(entry + 5, 2)) : nil)
          case 4:
            guard let open = openRange, id >= open.first else {
              structurallyValid = false
              break
            }
            entries.append(
              IvrsCoverageEntry(
                start: UInt32(open.first), end: UInt32(id) + 1, order: order,
                alias: open.alias))
            openRange = nil
          case 0x48:
            // The device-table index of an interrupt controller or timer is
            // explicit non-endpoint use. Settings on such entries belong to
            // interrupt-remapping policy and do not make endpoint coverage unsafe.
            excludedRequesters.append(UInt16(le(entry + 5, 2)))
          case 0xf0:
            // ACPI-namespace device entries are not PCI endpoint coverage.
            break
          default:
            structurallyValid = false
          }
          entry += width
        }
        guard structurallyValid, openRange == nil, entry == end else {
          structurallyValid = false
          break
        }
        pending.append(
          IvrsPendingBlock(
            offset: at, segment: segment, base: base, ats: table.byteAt(at + 1) & (1 << 4) != 0,
            type: type, entries: entries, firstAllOrder: firstAllOrder,
            malformedRequesters: malformedRequesters,
            excludedRequesters: excludedRequesters))
      // Unity-mapped ranges claim memory the kernel has not granted.
      case 0x20, 0x21, 0x22:
        structurallyValid = false
      default:
        structurallyValid = false
      }
      at = end
    }
    guard structurallyValid, at == length else { self = invalid(); return }

    var canonical: [IvrsUnitKey: UInt64] = [:]
    var blocks: [IvrsParsedBlock] = []
    var units: [FirmwareIvrsUnit] = []
    var evidenceBySegment: [UInt16: IvrsSegmentEvidence] = [:]
    for block in pending {
      let key = IvrsUnitKey(segment: block.segment, base: block.base)
      let unit = canonical[key] ?? block.offset
      canonical[key] = unit
      blocks.append(
        IvrsParsedBlock(
          offset: block.offset, unit: unit, segment: block.segment, base: block.base,
          ats: block.ats, type: block.type,
          rows: normalizeIvrsCoverage(entries: block.entries, firstAllOrder: block.firstAllOrder)))
      units.append(
        FirmwareIvrsUnit(
          unit: unit, offset: block.offset, segment: block.segment,
          registers: DeviceRange(base: block.base, length: 0x4000), ats: block.ats,
          type: block.type))
      var evidence = evidenceBySegment[block.segment] ?? IvrsSegmentEvidence(
        segment: block.segment, excludedRequesters: [], malformedRequesters: [])
      evidence.excludedRequesters.append(contentsOf: block.excludedRequesters)
      evidence.malformedRequesters.append(contentsOf: block.malformedRequesters)
      evidenceBySegment[block.segment] = evidence
    }
    blocks.sort {
      $0.segment != $1.segment ? $0.segment < $1.segment : $0.offset < $1.offset
    }
    let segmentEvidence = evidenceBySegment.values.map { value -> IvrsSegmentEvidence in
      var copy = value
      copy.excludedRequesters.sort()
      copy.malformedRequesters.sort()
      return copy
    }.sorted { $0.segment < $1.segment }
    self = FirmwareIvrsSet(
      units: units, valid: true, blocks: blocks, segments: segmentEvidence)
  }
}
