import TarwinDevice
import KCore

// Device-tree wired-interrupt decoding for Tarwin.md section 19.1. The
// inventory supplies immutable interrupt cells; this file resolves the
// inherited/controller phandle structure and decodes the standard controller
// bindings Tarwin natively supports. An unsupported binding is never guessed:
// its controller owner must supply a binding-specific decoder before a grant.

/// Wired interrupts carried by one device are a bounded kernel resource
/// inventory. The bound is deliberately independent of the MSI-X table bound:
/// firmware platforms describe small numbers of wired lines, and rejecting an
/// unbounded list prevents a malformed tree from sizing kernel memory.
public let maximumFirmwareInterruptsPerDevice = 64

public enum FirmwareInterruptControllerBinding: Equatable, Sendable {
  case armGicV2
  case armGicV3
  case riscvPlic
  case riscvPlicWithTrigger
  case riscvAplic
  /// A valid controller whose specifier format is binding-specific. It is not
  /// malformed firmware, but this generic enumerator must not invent a meaning.
  case bindingSpecific
}

/// One interrupt-controller node that can be the target of `interrupts` or
/// `interrupts-extended`. The controller phandle is firmware identity within
/// this immutable boot tree, never interrupt authority.
public struct FirmwareInterruptControllerDescription: Equatable, Sendable {
  public let phandle: UInt32
  public let node: UInt64
  public let cells: UInt32
  public let binding: FirmwareInterruptControllerBinding
  /// Binding-specific implemented-source capacity. APLIC requires it from
  /// `riscv,num-sources` and PLIC from `riscv,ndev`; other bindings may leave
  /// it nil.
  public let sourceLimit: UInt32?

  public init?(
    phandle: UInt32, node: UInt64, cells: UInt32,
    binding: FirmwareInterruptControllerBinding, sourceLimit: UInt32? = nil
  ) {
    guard phandle != 0, phandle != .max, (1...8).contains(cells) else { return nil }
    switch binding {
    case .armGicV2:
      guard cells == 3 else { return nil }
    case .armGicV3:
      guard cells == 3 || cells == 4 else { return nil }
    case .riscvPlic:
      guard cells == 1, let sourceLimit, (1...1024).contains(sourceLimit) else { return nil }
    case .riscvPlicWithTrigger:
      // NCEPLIC100/T-HEAD variants add the trigger cell because their
      // edge/level flow is not interchangeable.
      guard cells == 2, let sourceLimit, (1...1024).contains(sourceLimit) else { return nil }
    case .riscvAplic:
      guard cells == 2, let sourceLimit, (1...1023).contains(sourceLimit) else { return nil }
    case .bindingSpecific:
      break
    }
    self.phandle = phandle
    self.node = node
    self.cells = cells
    self.binding = binding
    self.sourceLimit = sourceLimit
  }
}

/// An indexed controller inventory built once during firmware enumeration.
/// Every device decode then resolves its controller phandle by indexed lookup;
/// enumerating a system full of devices never becomes a controller-by-device
/// quadratic scan.
public struct FirmwareInterruptControllerSet: Equatable, Sendable {
  /// Sorted by phandle. Lookup is a binary search, so even adversarially
  /// chosen dense phandle values cannot turn enumeration into hash-collision
  /// work; 4,096 controllers cost at most twelve comparisons.
  public let descriptions: [FirmwareInterruptControllerDescription]

  public init?(_ descriptions: [FirmwareInterruptControllerDescription]) {
    guard descriptions.count <= 4096 else { return nil }
    let sorted = descriptions.sorted { $0.phandle < $1.phandle }
    if sorted.count > 1 {
      for index in 1..<sorted.count where sorted[index - 1].phandle == sorted[index].phandle {
        return nil
      }
    }
    self.descriptions = sorted
  }

  public var count: Int { descriptions.count }

  public func controller(for phandle: UInt32) -> FirmwareInterruptControllerDescription? {
    var low = 0
    var high = descriptions.count
    while low < high {
      let middle = (low + high) / 2
      let candidate = descriptions[middle].phandle
      if candidate == phandle { return descriptions[middle] }
      if candidate < phandle { low = middle + 1 } else { high = middle }
    }
    return nil
  }
}

public enum FirmwareGicInterruptClass: Equatable, Sendable {
  case spi
  case ppi
  case extendedSpi
  case extendedPpi
}

public enum FirmwareInterruptTrigger: Equatable, Sendable {
  case lowToHighEdge
  case highToLowEdge
  case activeHighLevel
  case activeLowLevel
}

/// A decoded ARM GIC wired interrupt. `number` is the type-relative number in
/// the device tree; `intid` is the architectural interrupt identifier. GICv2
/// PPI `cpuMask` preserves bits[15:8] of the flags cell; nil means the field
/// is not present for this interrupt class/version. GICv3 nonzero
/// `affinityPhandle` is topology evidence for the interrupt owner, not a CPU
/// assignment this generic decoder interprets.
public struct FirmwareGicInterrupt: Equatable, Sendable {
  public let interruptClass: FirmwareGicInterruptClass
  public let number: UInt32
  public let intid: UInt32
  public let trigger: FirmwareInterruptTrigger
  public let cpuMask: UInt8?
  public let affinityPhandle: UInt32?

  public init(
    interruptClass: FirmwareGicInterruptClass, number: UInt32, intid: UInt32,
    trigger: FirmwareInterruptTrigger, cpuMask: UInt8? = nil,
    affinityPhandle: UInt32? = nil
  ) {
    self.interruptClass = interruptClass
    self.number = number
    self.intid = intid
    self.trigger = trigger
    self.cpuMask = cpuMask
    self.affinityPhandle = affinityPhandle
  }
}

public enum FirmwareDecodedInterrupt: Equatable, Sendable {
  case armGic(FirmwareGicInterrupt)
  case riscvPlic(source: UInt32)
  /// A two-cell NCEPLIC100/T-HEAD PLIC source with explicit trigger evidence.
  case riscvPlicWithTrigger(source: UInt32, trigger: FirmwareInterruptTrigger)
  /// A RISC-V AIA APLIC wired source and its trigger/sense evidence.
  case riscvAplic(source: UInt32, trigger: FirmwareInterruptTrigger)
}

public enum FirmwareInterruptDecode: Equatable, Sendable {
  /// The device has neither interrupt form. This is valid for polled devices.
  case none
  case decoded([FirmwareDecodedInterrupt])
  /// malformed firmware shape: unknown parent, wrong size, reserved values
  /// or an impossible specifier.
  case malformed
  /// The referenced controller is valid but uses a binding this generic
  /// decoder does not know. The controller-specific owner must decode it.
  case unsupportedBinding(controller: UInt32)
}

func validSpanFdt<S: ByteSource>(_ source: S, _ span: FdtBytes) -> Bool {
  let count = source.byteCount()
  return span.at <= count && span.length <= count - span.at
}

private func word32<S: ByteSource>(_ source: S, at: UInt64) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<UInt64(4) {
    value = (value << 8) | UInt32(source.byteAt(at + index))
  }
  return value
}

private func sameBytes<S: ByteSource>(
  _ source: S, _ span: FdtBytes, start: UInt64, end: UInt64, _ text: StaticString
) -> Bool {
  guard end - start == text.utf8CodeUnitCount else { return false }
  for index in 0..<text.utf8CodeUnitCount {
    if source.byteAt(span.at + start + UInt64(index)) != text.utf8Start[index] { return false }
  }
  return true
}

private func compatibleContains<S: ByteSource>(
  _ source: S, _ span: FdtBytes, _ text: StaticString
) -> Bool {
  guard validSpanFdt(source, span) else { return false }
  var start: UInt64 = 0
  while start < span.length {
    var end = start
    while end < span.length && source.byteAt(span.at + end) != 0 { end += 1 }
    if sameBytes(source, span, start: start, end: end, text) { return true }
    start = end + 1
  }
  return false
}

/// Extract decodable controller descriptions from the platform inventory.
/// Controllers without a phandle cannot be referenced and are simply not
/// descriptions; DT compilers emit phandles only for nodes that need them.
/// Recognized architecture-standard bindings are exact compatible-string
/// matches, never prefix matches. A node advertising conflicting controller
/// families rejects the extraction rather than choosing one arbitrarily.
public func firmwareInterruptControllers<S: ByteSource>(
  _ source: S, _ nodes: [FirmwarePlatformNode]
) -> FirmwareInterruptControllerSet? {
  var result: [FirmwareInterruptControllerDescription] = []
  for node in nodes where node.interruptController {
    guard let phandle = node.phandle else { continue }
    guard let cells = node.interruptCells else { return nil }

    let v2Names: [StaticString] = [
      "arm,arm11mp-gic", "arm,cortex-a15-gic", "arm,cortex-a7-gic",
      "arm,cortex-a5-gic", "arm,cortex-a9-gic", "arm,eb11mp-gic",
      "arm,gic-400", "arm,pl390", "arm,tc11mp-gic", "qcom,msm-8660-qgic",
      "qcom,msm-qgic2", "arm,arm1176jzf-devchip-gic", "brcm,brahma-b15-gic",
      "nvidia,tegra210-agic", "nvidia,tegra186-agic", "nvidia,tegra194-agic",
      "nvidia,tegra234-agic", "nvidia,tegra264-agic",
    ]
    var v2 = false
    for name in v2Names where compatibleContains(source, node.compatible, name) { v2 = true }
    let v3 = compatibleContains(source, node.compatible, "arm,gic-v3")
      || compatibleContains(source, node.compatible, "qcom,msm8996-gic-v3")
    let plicOneCell = compatibleContains(source, node.compatible, "riscv,plic0")
      || compatibleContains(source, node.compatible, "riscv,plic1")
      || compatibleContains(source, node.compatible, "sifive,plic-1.0.0")
    let plicTwoCell = compatibleContains(source, node.compatible, "thead,c900-plic")
      || compatibleContains(source, node.compatible, "andestech,nceplic100")
    let plic = plicOneCell || plicTwoCell
    guard !(plicOneCell && plicTwoCell) else { return nil }
    let aplic = compatibleContains(source, node.compatible, "riscv,aplic")

    var matches = 0
    if v2 { matches += 1 }
    if v3 { matches += 1 }
    if plic { matches += 1 }
    if aplic { matches += 1 }
    guard matches <= 1 else { return nil }
    let binding: FirmwareInterruptControllerBinding =
      if v2 { .armGicV2 } else if v3 { .armGicV3 } else if plicOneCell { .riscvPlic } else if plicTwoCell {
        .riscvPlicWithTrigger
      } else if aplic {
        .riscvAplic
      } else {
        .bindingSpecific
      }
    // APLIC's implemented source count is mandatory binding evidence. A
    // controller without it cannot reject a source its hardware does not
    // implement, so extraction fails rather than widening the aperture.
    if aplic, node.riscvNumSources == nil { return nil }
    if plic, node.riscvNdev == nil { return nil }
    let sourceLimit = aplic ? node.riscvNumSources : plic ? node.riscvNdev : nil
    guard let description = FirmwareInterruptControllerDescription(
      phandle: phandle, node: node.node, cells: cells, binding: binding,
      sourceLimit: sourceLimit)
    else { return nil }
    result.append(description)
  }
  return FirmwareInterruptControllerSet(result)
}

func decodeTrigger(_ bits: UInt32) -> FirmwareInterruptTrigger? {
  switch bits {
  case 1: return .lowToHighEdge
  case 2: return .highToLowEdge
  case 4: return .activeHighLevel
  case 8: return .activeLowLevel
  default: return nil
  }
}

func decodeGicV2(_ words: [UInt32]) -> FirmwareDecodedInterrupt? {
  guard words.count == 3 else { return nil }
  let type = words[0], number = words[1], flags = words[2]
  // Low bits 3...0 are the trigger. Bits 15...8 are the optional PPI CPU
  // mask. Every other bit is reserved in the ARM GIC binding.
  guard flags & ~UInt32(0xff0f) == 0, let trigger = decodeTrigger(flags & 0xf)
  else { return nil }
  let cpuMask = UInt8((flags >> 8) & 0xff)
  switch type {
  case 0:
    guard number <= 987, cpuMask == 0 else { return nil }
    // High-to-low and active-low forms are invalid for SPIs in the binding.
    guard trigger == .lowToHighEdge || trigger == .activeHighLevel else { return nil }
    return .armGic(
      FirmwareGicInterrupt(
        interruptClass: .spi, number: number, intid: number + 32, trigger: trigger))
  case 1:
    guard number <= 15 else { return nil }
    return .armGic(
      FirmwareGicInterrupt(
        interruptClass: .ppi, number: number, intid: number + 16, trigger: trigger,
        cpuMask: cpuMask))
  default:
    return nil
  }
}

func decodeGicV3(_ words: [UInt32]) -> FirmwareDecodedInterrupt? {
  guard words.count == 3 || words.count == 4 else { return nil }
  let type = words[0], number = words[1], flags = words[2]
  // The GICv3 DT binding defines only edge-triggered (1) and level-triggered
  // (4) in bits 3...0. All other bits are reserved.
  guard flags & ~UInt32(0xf) == 0, flags == 1 || flags == 4 else { return nil }
  let trigger: FirmwareInterruptTrigger = flags == 1 ? .lowToHighEdge : .activeHighLevel
  let affinity = words.count == 4 ? words[3] : 0
  if affinity != 0 {
    guard affinity != .max else { return nil }
    // A PPI partition applies only to PPI-class interrupts. Extended PPIs are
    // PPI-class; SPIs and extended SPIs are not partitionable.
    guard type == 1 || type == 3 else { return nil }
  }
  let interruptClass: FirmwareGicInterruptClass
  let intid: UInt32
  switch type {
  case 0:
    guard number <= 987 else { return nil }
    interruptClass = .spi
    intid = number + 32
  case 1:
    guard number <= 15 else { return nil }
    interruptClass = .ppi
    intid = number + 16
  case 2:
    guard number <= 1023 else { return nil }
    interruptClass = .extendedSpi
    intid = number + 4096
  case 3:
    guard number <= 63 else { return nil }
    interruptClass = .extendedPpi
    intid = number + 1056
  default:
    return nil
  }
  return .armGic(
    FirmwareGicInterrupt(
      interruptClass: interruptClass, number: number, intid: intid, trigger: trigger,
      affinityPhandle: affinity == 0 ? nil : affinity))
}

func decodePlic(_ words: [UInt32], sourceLimit: UInt32?) -> FirmwareDecodedInterrupt? {
  // `riscv,ndev` is an inclusive maximum: source zero is reserved, while
  // sources one through ndev are valid external interrupt identifiers.
  guard let sourceLimit, let source = words.first, (1...sourceLimit).contains(source)
  else { return nil }
  if words.count == 1 { return .riscvPlic(source: source) }
  guard words.count == 2, words[1] & ~UInt32(0xf) == 0,
    let trigger = decodeTrigger(words[1])
  else { return nil }
  return .riscvPlicWithTrigger(source: source, trigger: trigger)
}

func decodeAplic(
  _ words: [UInt32], sourceLimit: UInt32?
) -> FirmwareDecodedInterrupt? {
  guard words.count == 2, let sourceLimit else { return nil }
  let source = words[0], flags = words[1]
  // APLIC uses the standard two-cell form `<source flags>`. Only the four
  // architectural sense encodings occupy bits 3...0; every other flag bit is
  // reserved and must not be dropped by a mask.
  guard (1...sourceLimit).contains(source), flags & ~UInt32(0xf) == 0,
    let trigger = decodeTrigger(flags)
  else { return nil }
  return .riscvAplic(source: source, trigger: trigger)
}

private struct InterruptEvidence {
  let parent: FirmwareInterruptParentReference
  let words: [UInt32]
}

/// Decode one inventory node's wired interrupts. Plain `interrupts` use the
/// interrupt parent selected by the device-tree rules; `interrupts-extended`
/// carries each parent phandle explicitly. When both forms are present, the
/// extended form takes precedence exactly as the device-tree interrupt
/// binding specifies and the compatibility plain form is not authority for
/// this decode. With an interrupt-map set, specifiers first translate through
/// every nexus row firmware supplies; an unmatched row produces no resource
/// for that specifier, while malformed evidence fails closed rather than
/// letting an untranslated child-domain specifier name a controller input.
public func decodeFirmwareInterrupts<S: ByteSource>(
  _ source: S, node: FirmwarePlatformNode,
  controllers: FirmwareInterruptControllerSet,
  interruptMaps: FirmwareInterruptMapSet? = nil
) -> FirmwareInterruptDecode {
  func specifierWidth(for parent: FirmwareInterruptParentReference) -> UInt32? {
    switch parent {
    case .phandle(let phandle):
      if let controller = controllers.controller(for: phandle) { return controller.cells }
      return interruptMaps?.interruptCells(forPhandle: phandle)
    case .node(let node):
      return interruptMaps?.interruptCells(forNode: node)
    }
  }

  var evidence: [InterruptEvidence] = []
  if let span = node.interruptsExtended {
    guard validSpanFdt(source, span) else { return .malformed }
    var offset: UInt64 = 0
    while offset < span.length {
      guard span.length - offset >= 4, evidence.count < maximumFirmwareInterruptsPerDevice
      else { return .malformed }
      let phandle = word32(source, at: span.at + offset)
      guard let width = specifierWidth(for: .phandle(phandle)) else { return .malformed }
      offset += 4
      let byteCount = UInt64(width) * 4
      guard span.length - offset >= byteCount else { return .malformed }
      var words: [UInt32] = []
      words.reserveCapacity(Int(width))
      for cell in 0..<UInt64(width) {
        words.append(word32(source, at: span.at + offset + cell * 4))
      }
      evidence.append(InterruptEvidence(parent: .phandle(phandle), words: words))
      offset += byteCount
    }
  } else if let span = node.interrupts {
    let parent: FirmwareInterruptParentReference?
    if let interruptMaps {
      parent = interruptMaps.interruptParentReference(for: node)
    } else {
      parent = node.interruptParent.map { .phandle($0) }
    }
    guard validSpanFdt(source, span), let interruptParent = parent,
      let width = specifierWidth(for: interruptParent)
    else { return .malformed }
    let stride = UInt64(width) * 4
    guard stride != 0, span.length % stride == 0 else { return .malformed }
    let count = span.length / stride
    guard count <= UInt64(maximumFirmwareInterruptsPerDevice) else { return .malformed }
    var offset: UInt64 = 0
    while offset < span.length {
      var words: [UInt32] = []
      words.reserveCapacity(Int(width))
      for cell in 0..<UInt64(width) {
        words.append(word32(source, at: span.at + offset + cell * 4))
      }
      evidence.append(InterruptEvidence(parent: interruptParent, words: words))
      offset += stride
    }
  } else {
    return .none
  }

  var decoded: [FirmwareDecodedInterrupt] = []
  decoded.reserveCapacity(evidence.count)
  for item in evidence {
    var parentPhandle: UInt32?
    if case .phandle(let phandle) = item.parent { parentPhandle = phandle }
    var words = item.words
    if let interruptMaps {
      switch interruptMaps.translate(node: node, parent: item.parent, specifier: item.words)
      {
      case .controller(let phandle, let specifier):
        parentPhandle = phandle
        words = specifier
      case .unrouted, .malformed:
        // PD-123 makes translation failure per-interrupt failure ownership:
        // a missing row, wrong shape or malformed cascade yields no resource
        // for that specifier, never authority for its untranslated number.
        continue
      }
    }
    guard let endPhandle = parentPhandle,
      let controller = controllers.controller(for: endPhandle),
      words.count == Int(controller.cells)
    else { return .malformed }
    let interrupt: FirmwareDecodedInterrupt?
    switch controller.binding {
    case .armGicV2:
      interrupt = decodeGicV2(words)
    case .armGicV3:
      interrupt = decodeGicV3(words)
    case .riscvPlic, .riscvPlicWithTrigger:
      interrupt = decodePlic(words, sourceLimit: controller.sourceLimit)
    case .riscvAplic:
      interrupt = decodeAplic(words, sourceLimit: controller.sourceLimit)
    case .bindingSpecific:
      return .unsupportedBinding(controller: controller.phandle)
    }
    guard let interrupt else { return .malformed }
    decoded.append(interrupt)
  }
  return .decoded(decoded)
}
