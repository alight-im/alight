import TarwinDevice
import KCore

// Device-tree IOMMU stream-identifier resolution (Tarwin.md section 19.1).
// The inventory supplies immutable `iommus`, `iommu-map` and `iommu-map-mask`
// cells plus every node's `#iommu-cells` width; this file resolves the
// phandle structure and scalar requester translation before any stream
// identifier is granted to an IOMMU backend. It is deliberately a scalar
// subset: the iommu-map binding translates one 32-bit requester identifier
// into one 32-bit stream identifier, and a translation chain which names
// anything but a translation unit is refused rather than guessed.

/// The per-nexus row capacity of iommu-map evidence. Device trees are already
/// bounded to 4,096 nodes; this separate bound keeps one malformed property
/// from sizing kernel memory beyond a dense machine's plausible table.
public let maximumFirmwareIommuMapRows = 2048

/// The per-device capacity of direct `iommus` specifiers. A device naming
/// more translation units than this is not a machine this kernel enumerates.
public let maximumFirmwareIommuSpecifiersPerDevice = 64

/// One translation unit node: a device-tree node carrying `#iommu-cells` and
/// a phandle other nodes can reference. The specifier's meaning is the unit
/// owner's binding-specific evidence; this resolver never interprets it.
public struct FirmwareIommuController: Equatable, Sendable {
  public let phandle: UInt32
  public let node: UInt64
  public let cells: UInt32

  public init?(phandle: UInt32, node: UInt64, cells: UInt32) {
    guard phandle != 0, phandle != .max, (1...4).contains(cells) else { return nil }
    self.phandle = phandle
    self.node = node
    self.cells = cells
  }
}

/// One decoded direct `iommus` record: the unit the record references and
/// exactly the width of cells that unit's `#iommu-cells` declares.
public struct FirmwareIommuSpecifier: Equatable, Sendable {
  public let phandle: UInt32
  public let controllerNode: UInt64
  public let cells: [UInt32]

  public init(phandle: UInt32, controllerNode: UInt64, cells: [UInt32]) {
    self.phandle = phandle
    self.controllerNode = controllerNode
    self.cells = cells
  }
}

/// The direct translation evidence of one device node.
public enum FirmwareIommuNodeSpecifiers: Equatable, Sendable {
  /// The node carries no `iommus` property: firmware does not translate its
  /// transactions through any unit named on the node itself.
  case absent
  /// Truncated, oversized, zero-width or unresolvable records. The device's
  /// translation constraints cannot be known, so it must not receive a slot.
  case malformed
  /// Every record resolved against the unit inventory.
  case decoded([FirmwareIommuSpecifier])
}

/// One scalar iommu-map row: requester identifiers in the input range arrive
/// at the named unit as stream identifiers offset by the same displacement.
public struct FirmwareIommuMapRow: Equatable, Sendable {
  public let inputBase: UInt32
  public let phandle: UInt32
  public let controllerNode: UInt64
  public let outputBase: UInt32
  public let length: UInt32

  public init(
    inputBase: UInt32, phandle: UInt32, controllerNode: UInt64,
    outputBase: UInt32, length: UInt32
  ) {
    self.inputBase = inputBase
    self.phandle = phandle
    self.controllerNode = controllerNode
    self.outputBase = outputBase
    self.length = length
  }
}

/// The result of translating one bus-local requester identifier through one
/// nexus node's iommu-map.
public enum FirmwareIommuTranslation: Equatable, Sendable {
  /// Exactly one row covers the masked input. The stream identifier is the
  /// row's output base plus the input's displacement inside the row.
  case stream(phandle: UInt32, controllerNode: UInt64, streamId: UInt32)
  /// No row covers the masked input: firmware routes this requester nowhere,
  /// so it has no translated stream and must not be isolated by guessing.
  case untranslated
  /// The nexus rows are malformed, so no input is translatable through them.
  case malformed
}

/// One bus nexus node's parsed iommu-map. Rows are sorted by input base for
/// indexed lookup; overlapping coverage rejects the whole nexus because the
/// translation of a doubly claimed requester would be ambiguous firmware.
public struct FirmwareIommuNexus: Equatable, Sendable {
  /// Boot-local flattened-tree identity of the nexus node.
  public let node: UInt64
  /// Input-base-sorted rows. Disjointness is a parse-time invariant.
  public let rows: [FirmwareIommuMapRow]
  /// Truncated rows, excess capacity, range overflow, overlapping coverage or
  /// a target which is not a translation unit make the whole nexus malformed.
  public let malformed: Bool
  /// The mask applied to a requester identifier before lookup. All ones when
  /// the nexus carries no `iommu-map-mask`, so every input bit is compared.
  public let mask: UInt32

  fileprivate init(node: UInt64, rows: [FirmwareIommuMapRow], malformed: Bool, mask: UInt32) {
    self.node = node
    self.rows = rows
    self.malformed = malformed
    self.mask = mask
  }

  /// Translate one requester identifier in this nexus's child domain. The
  /// mask applies to the input before comparison; the output displacement is
  /// taken from the masked input, exactly the iommu-map binding's rule.
  public func translation(for input: UInt32) -> FirmwareIommuTranslation {
    guard !malformed else { return .malformed }
    let masked = input & mask
    var low = 0
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      let row = rows[middle]
      if masked < row.inputBase {
        high = middle
      } else if masked >= row.inputBase &+ row.length {
        low = middle + 1
      } else {
        return .stream(
          phandle: row.phandle, controllerNode: row.controllerNode,
          streamId: row.outputBase &+ (masked &- row.inputBase))
      }
    }
    return .untranslated
  }
}

private func iommuMapWord<S: ByteSource>(_ source: S, at: UInt64) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<UInt64(4) {
    value = (value << 8) | UInt32(source.byteAt(at + index))
  }
  return value
}

/// The translation-unit inventory, parsed nexus maps and decoded direct
/// specifiers of one immutable flattened device tree. Everything is resolved
/// once against the same validating inventory parse the interrupt and MMIO
/// evidence already use, so enumeration never becomes per-device reparsing.
public struct FirmwareIommuSet: Sendable {
  /// Translation units sorted by phandle; lookup is a binary search.
  public let controllers: [FirmwareIommuController]
  /// Parsed nexus nodes sorted by boot-local node identity.
  public let nexuses: [FirmwareIommuNexus]

  private let specifierResults: [(node: UInt64, result: FirmwareIommuNodeSpecifiers)]

  /// Empty inventory used only when a caller hands machine inventory a node
  /// whose source cannot be reparsed. Every reference is then unknown, so
  /// resolution yields no translation rather than untranslated DMA authority.
  init() {
    controllers = []
    nexuses = []
    specifierResults = []
  }

  public init?<S: ByteSource>(_ source: S) {
    guard let unordered = firmwareInterruptTreeNodes(source) else { return nil }
    let nodes = unordered.sorted { $0.node < $1.node }
    var indexed: [(phandle: UInt32, node: UInt64, cells: UInt32)] = []
    for node in nodes {
      guard let cells = node.iommuCells, let phandle = node.phandle else { continue }
      indexed.append((phandle: phandle, node: node.node, cells: cells))
    }
    indexed.sort { $0.phandle < $1.phandle }
    var units: [FirmwareIommuController] = []
    for entry in indexed {
      guard let unit = FirmwareIommuController(
        phandle: entry.phandle, node: entry.node, cells: entry.cells)
      else { return nil }
      units.append(unit)
    }
    self.controllers = units

    func controller(forPhandle phandle: UInt32) -> FirmwareIommuController? {
      var low = 0
      var high = units.count
      while low < high {
        let middle = (low + high) / 2
        let candidate = units[middle].phandle
        if candidate == phandle { return units[middle] }
        if candidate < phandle { low = middle + 1 } else { high = middle }
      }
      return nil
    }

    // Every nexus: fixed four-cell rows, validated whole before any lookup.
    var parsedNexuses: [FirmwareIommuNexus] = []
    for node in nodes where node.iommuMap != nil {
      guard let span = node.iommuMap, validSpanFdt(source, span) else {
        parsedNexuses.append(FirmwareIommuNexus(node: node.node, rows: [], malformed: true, mask: 0))
        continue
      }
      let mask = node.iommuMapMask ?? UInt32.max
      var rows: [FirmwareIommuMapRow] = []
      var malformed = span.length == 0 || span.length % 16 != 0
      if !malformed {
        let count = span.length / 16
        if count > UInt64(maximumFirmwareIommuMapRows) {
          malformed = true
        } else {
          for index in 0..<count {
            let at = span.at + index * 16
            let inputBase = iommuMapWord(source, at: at)
            let phandle = iommuMapWord(source, at: at + 4)
            let outputBase = iommuMapWord(source, at: at + 8)
            let length = iommuMapWord(source, at: at + 12)
            // A zero-length row covers nothing; a range whose input or
            // output arithmetic overflows its 32-bit space cannot be matched
            // exactly. A row naming anything but a translation unit — an
            // absent node, an ordinary device or another nexus — chains
            // translation in ways this scalar subset refuses rather than
            // guesses, exactly as the table readers refuse chained units.
            guard length != 0,
              UInt64(inputBase) + UInt64(length) <= UInt64(1) << 32,
              UInt64(outputBase) + UInt64(length) <= UInt64(1) << 32,
              let target = controller(forPhandle: phandle)
            else {
              malformed = true
              break
            }
            rows.append(
              FirmwareIommuMapRow(
                inputBase: inputBase, phandle: phandle, controllerNode: target.node,
                outputBase: outputBase, length: length))
          }
        }
      }
      if malformed {
        rows = []
      } else {
        rows.sort {
          if $0.inputBase != $1.inputBase { return $0.inputBase < $1.inputBase }
          return $0.length < $1.length
        }
        // Disjointness in the comparison space: two rows claiming one input
        // is ambiguous firmware, never first-match routing.
        if rows.count > 1 {
          for index in 1..<rows.count {
            let previous = rows[index - 1]
            if rows[index].inputBase < previous.inputBase &+ previous.length {
              malformed = true
              break
            }
          }
        }
        if malformed { rows = [] }
      }
      parsedNexuses.append(
        FirmwareIommuNexus(node: node.node, rows: rows, malformed: malformed, mask: mask))
    }
    parsedNexuses.sort { $0.node < $1.node }
    self.nexuses = parsedNexuses

    // Every direct `iommus` property: variable-width records keyed by the
    // width of the unit each phandle names, decoded eagerly so a consumer
    // never reparses immutable bytes and a malformed device is exact.
    var results: [(node: UInt64, result: FirmwareIommuNodeSpecifiers)] = []
    for node in nodes {
      guard let span = node.iommus else { continue }
      var decoded: [FirmwareIommuSpecifier] = []
      var malformed = !validSpanFdt(source, span) || span.length == 0 || span.length % 4 != 0
      var offset: UInt64 = 0
      while !malformed && offset < span.length {
        guard decoded.count < maximumFirmwareIommuSpecifiersPerDevice else {
          malformed = true
          break
        }
        let phandle = iommuMapWord(source, at: span.at + offset)
        offset += 4
        guard let unit = controller(forPhandle: phandle) else {
          malformed = true
          break
        }
        let width = UInt64(unit.cells)
        guard span.length - offset >= 4 * width else {
          malformed = true
          break
        }
        var cells: [UInt32] = []
        cells.reserveCapacity(Int(width))
        for cell in 0..<width {
          cells.append(iommuMapWord(source, at: span.at + offset + 4 * cell))
        }
        offset += 4 * width
        decoded.append(
          FirmwareIommuSpecifier(phandle: phandle, controllerNode: unit.node, cells: cells))
      }
      if !malformed, offset != span.length { malformed = true }
      results.append((
        node: node.node,
        result: malformed ? .malformed : .decoded(decoded)))
    }
    results.sort { $0.node < $1.node }
    self.specifierResults = results
  }

  /// The translation unit a phandle names, if it is one.
  public func controller(forPhandle phandle: UInt32) -> FirmwareIommuController? {
    var low = 0
    var high = controllers.count
    while low < high {
      let middle = (low + high) / 2
      let candidate = controllers[middle].phandle
      if candidate == phandle { return controllers[middle] }
      if candidate < phandle { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// The parsed nexus of one bus node, when firmware gives it an iommu-map.
  public func nexus(forNode node: UInt64) -> FirmwareIommuNexus? {
    var low = 0
    var high = nexuses.count
    while low < high {
      let middle = (low + high) / 2
      let candidate = nexuses[middle].node
      if candidate == node { return nexuses[middle] }
      if candidate < node { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// The decoded direct translation evidence of one device node.
  public func specifiers(forNode node: UInt64) -> FirmwareIommuNodeSpecifiers {
    var low = 0
    var high = specifierResults.count
    while low < high {
      let middle = (low + high) / 2
      let candidate = specifierResults[middle].node
      if candidate == node { return specifierResults[middle].result }
      if candidate < node { low = middle + 1 } else { high = middle }
    }
    return .absent
  }
}
