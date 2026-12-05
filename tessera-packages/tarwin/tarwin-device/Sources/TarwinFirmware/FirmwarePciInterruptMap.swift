import TarwinDevice
import KCore

// Device-tree PCI interrupt-map translation (Tarwin.md section 19.1, the
// device-tree half of DV-076/DV-078). The PCI bus binding carries wired INTx
// routing as `interrupt-map`/`interrupt-map-mask` on interrupt nexus nodes:
// each entry is a child unit address (phys.hi/mid/lo), a child interrupt pin,
// an interrupt-parent phandle and a parent specifier in the parent's cells.
// This file parses that evidence fail-closed and resolves pins through
// DTSpec's generic nexus substitution rule: when the matched parent is itself
// an interrupt nexus, its specifier replaces the child pin and matching
// repeats one level up, the child unit address evidence preserved.

/// One parsed interrupt-map entry. `pin` is the raw child interrupt
/// specifier, one through four for the architected PCI INTx pins.
public struct FirmwarePciInterruptMapEntry: Equatable, Sendable {
  public let physHi: UInt32
  public let physMid: UInt32
  public let physLo: UInt32
  public let pin: UInt8
  public let parentPhandle: UInt32
  public let parentWords: [UInt32]

  public init(
    physHi: UInt32, physMid: UInt32, physLo: UInt32, pin: UInt8, parentPhandle: UInt32,
    parentWords: [UInt32]
  ) {
    self.physHi = physHi
    self.physMid = physMid
    self.physLo = physLo
    self.pin = pin
    self.parentPhandle = parentPhandle
    self.parentWords = parentWords
  }
}

/// The parsed interrupt-map of one nexus node. The mask is the four-cell
/// (three address, one pin) PCI form; a node without `interrupt-map-mask`
/// matches whole cells, exactly as the binding specifies.
public struct FirmwarePciInterruptNexus: Equatable, Sendable {
  /// Boot-local device-tree node identity carrying this map.
  public let node: UInt64
  public let maskHi: UInt32
  public let maskMid: UInt32
  public let maskLo: UInt32
  public let maskPin: UInt32
  public let entries: [FirmwarePciInterruptMapEntry]

  public func matches(
    physHi: UInt32, physMid: UInt32, physLo: UInt32, pin: UInt8
  ) -> [FirmwarePciInterruptMapEntry] {
    entries.filter {
      $0.physHi & maskHi == physHi & maskHi && $0.physMid & maskMid == physMid & maskMid
        && $0.physLo & maskLo == physLo & maskLo
        && UInt32($0.pin) & maskPin == UInt32(pin) & maskPin
    }
  }
}

/// The outcome of resolving one device/pin through a nexus chain.
public enum FirmwarePciPinResolution: Equatable, Sendable {
  /// No entry at any level matched: firmware wires no interrupt for this pin.
  case none
  /// The chain ended at an interrupt controller whose specifier decoded.
  case decoded(FirmwareDecodedInterrupt)
  /// Malformed firmware shape: a truncated or ambiguous map, an impossible
  /// pin, an unknown parent, a nexus cycle or an undecodable end specifier.
  case malformed
  /// The chain ended at a valid controller using a binding-specific
  /// specifier this generic resolver does not know.
  case unsupportedBinding(controller: UInt32)
}

private func pciMapWord<S: ByteSource>(_ source: S, at: UInt64) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<UInt64(4) {
    value = (value << 8) | UInt32(source.byteAt(at + index))
  }
  return value
}

/// The interrupt-map evidence of one immutable boot tree, parsed once during
/// firmware enumeration. Nexus substitution depth is bounded by the tree's
/// node count and re-entering a nexus already on the chain is malformed: a
/// cyclic interrupt-parent reference must never become unbounded work.
public struct FirmwarePciInterruptMapSet: Sendable {
  /// Parsed nexus nodes sorted by boot-local node identity.
  public let nexuses: [FirmwarePciInterruptNexus]
  /// Specifier width by phandle for every node the tree names a phandle for,
  /// whether interrupt controller or plain nexus.
  private let widths: [(phandle: UInt32, cells: UInt32, node: UInt64)]
  private let controllers: FirmwareInterruptControllerSet

  public init?<S: ByteSource>(
    _ source: S, nodes: [FirmwarePlatformNode], controllers: FirmwareInterruptControllerSet
  ) {
    var widths: [(phandle: UInt32, cells: UInt32, node: UInt64)] = []
    for node in nodes {
      guard let phandle = node.phandle, let cells = node.interruptCells else { continue }
      widths.append((phandle, cells, node.node))
    }
    widths.sort { $0.phandle < $1.phandle }
    self.widths = widths
    self.controllers = controllers

    func width(for phandle: UInt32) -> (cells: UInt32, node: UInt64)? {
      var low = 0
      var high = widths.count
      while low < high {
        let middle = (low + high) / 2
        if widths[middle].phandle == phandle {
          return (widths[middle].cells, widths[middle].node)
        }
        if widths[middle].phandle < phandle { low = middle + 1 } else { high = middle }
      }
      return nil
    }

    var nexuses: [FirmwarePciInterruptNexus] = []
    for node in nodes {
      guard let span = node.interruptMap else { continue }
      guard validSpanFdt(source, span) else { return nil }
      var maskHi = UInt32.max, maskMid = UInt32.max, maskLo = UInt32.max, maskPin = UInt32.max
      if let maskSpan = node.interruptMapMask {
        // The PCI interrupt-map mask covers exactly the child unit address
        // and child interrupt specifier: three address cells and one pin.
        guard validSpanFdt(source, maskSpan), maskSpan.length == 16 else { return nil }
        maskHi = pciMapWord(source, at: maskSpan.at)
        maskMid = pciMapWord(source, at: maskSpan.at + 4)
        maskLo = pciMapWord(source, at: maskSpan.at + 8)
        maskPin = pciMapWord(source, at: maskSpan.at + 12)
      }
      var entries: [FirmwarePciInterruptMapEntry] = []
      var offset: UInt64 = 0
      while offset < span.length {
        // phys.hi/mid/lo, pin and parent phandle are the fixed entry prefix.
        guard span.length - offset >= 20, entries.count < 2048 else { return nil }
        let base = span.at + offset
        let physHi = pciMapWord(source, at: base)
        let physMid = pciMapWord(source, at: base + 4)
        let physLo = pciMapWord(source, at: base + 8)
        let pin = pciMapWord(source, at: base + 12)
        let parent = pciMapWord(source, at: base + 16)
        guard (1...4).contains(pin), let parentWidth = width(for: parent) else { return nil }
        offset += 20
        let cellCount = UInt64(parentWidth.cells)
        guard span.length - offset >= 4 * cellCount else { return nil }
        var words: [UInt32] = []
        words.reserveCapacity(Int(cellCount))
        for cell in 0..<cellCount {
          words.append(pciMapWord(source, at: span.at + offset + 4 * cell))
        }
        offset += 4 * cellCount
        entries.append(
          FirmwarePciInterruptMapEntry(
            physHi: physHi, physMid: physMid, physLo: physLo, pin: UInt8(pin),
            parentPhandle: parent, parentWords: words))
      }
      nexuses.append(
        FirmwarePciInterruptNexus(
          node: node.node, maskHi: maskHi, maskMid: maskMid, maskLo: maskLo, maskPin: maskPin,
          entries: entries))
    }
    nexuses.sort { $0.node < $1.node }
    self.nexuses = nexuses
  }

  private func nexus(for node: UInt64) -> FirmwarePciInterruptNexus? {
    var low = 0
    var high = nexuses.count
    while low < high {
      let middle = (low + high) / 2
      if nexuses[middle].node == node { return nexuses[middle] }
      if nexuses[middle].node < node { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  private func nexusNode(forPhandle phandle: UInt32) -> UInt64? {
    var low = 0
    var high = widths.count
    while low < high {
      let middle = (low + high) / 2
      if widths[middle].phandle == phandle { return widths[middle].node }
      if widths[middle].phandle < phandle { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// Resolve the interrupt wired to one PCI function's INTx pin below the bus
  /// whose device-tree node is `bus`. `pin` is one-based: 1 is INTA through 4
  /// INTD. The child unit address is the function's configuration address in
  /// the PCI phys.hi form: device number in bits 15...11, function in bits
  /// 10...8, mid and lo zero. At most one entry may match per level; several
  /// matches are ambiguous firmware, never a choice.
  public func resolve(
    device: UInt8, function: UInt8, pin: UInt8, bus: UInt64
  ) -> FirmwarePciPinResolution {
    guard device < 32, function < 8, (1...4).contains(pin) else { return .malformed }
    guard let first = nexus(for: bus) else { return .none }
    var nexus = first
    let physHi = UInt32(device) << 11 | UInt32(function) << 8
    var pin = pin
    var chain: Set<UInt64> = []
    while chain.insert(nexus.node).inserted {
      let matched = nexus.matches(physHi: physHi, physMid: 0, physLo: 0, pin: pin)
      guard matched.count <= 1 else { return .malformed }
      guard let entry = matched.first else { return .none }
      if let controller = controllers.controller(for: entry.parentPhandle) {
        switch controller.binding {
        case .armGicV2:
          guard let decoded = decodeGicV2(entry.parentWords) else { return .malformed }
          return .decoded(decoded)
        case .armGicV3:
          guard let decoded = decodeGicV3(entry.parentWords) else { return .malformed }
          return .decoded(decoded)
        case .riscvPlic, .riscvPlicWithTrigger:
          guard let decoded = decodePlic(entry.parentWords, sourceLimit: controller.sourceLimit)
          else { return .malformed }
          return .decoded(decoded)
        case .riscvAplic:
          guard let decoded = decodeAplic(entry.parentWords, sourceLimit: controller.sourceLimit)
          else { return .malformed }
          return .decoded(decoded)
        case .bindingSpecific:
          return .unsupportedBinding(controller: controller.phandle)
        }
      }
      // DTSpec's generic nexus substitution: the parent specifier of the
      // matched entry replaces the child interrupt specifier and matching
      // repeats in the parent nexus. A PCI nexus specifier is the single
      // interrupt pin cell.
      guard entry.parentWords.count == 1, let parentNode = nexusNode(forPhandle: entry.parentPhandle),
        let parentNexus = self.nexus(for: parentNode),
        let nextPin = UInt8(exactly: entry.parentWords[0]), (1...4).contains(nextPin)
      else { return .malformed }
      pin = nextPin
      nexus = parentNexus
    }
    // Re-entering a nexus already on the chain is a firmware reference cycle.
    return .malformed
  }
}

extension MachinePciRouting {
  /// The wired INTx routing of one PCI bus whose device-tree node carries an
  /// interrupt nexus map. Every device/pin pair is resolved; a pin no entry
  /// covers is simply not wired. Any malformed evidence or binding-specific
  /// end controller rejects the whole table: partial interrupt authority
  /// would grant fewer lines than the devices below can raise. PCI INTx lines
  /// are architecturally level-triggered, active low and shared however they
  /// are routed; the decoded end specifier supplies the controller's number.
  public init?(
    deviceTree maps: FirmwarePciInterruptMapSet, bus: UInt64
  ) {
    self.init()
    for device: UInt8 in 0..<32 {
      for pin: UInt8 in 1...4 {
        switch maps.resolve(device: device, function: 0, pin: pin, bus: bus) {
        case .none:
          continue
        case .decoded(let interrupt):
          let number: UInt32
          switch interrupt {
          case .armGic(let gic): number = gic.intid
          case .riscvPlic(let source): number = source
          case .riscvPlicWithTrigger(let source, _): number = source
          case .riscvAplic(let source, _): number = source
          }
          set(
            device: device, pin: pin - 1,
            MachineWiredInterrupt(
              number: number, levelTriggered: true, activeLow: true, shared: true,
              wakeCapable: false))
        case .malformed, .unsupportedBinding:
          return nil
        }
      }
    }
  }
}
