import TarwinDevice
import KCore
import TarwinBoot

/// Offsets in the same immutable boot-validated FDT, not MMIO or DMA addresses.
public struct FdtBytes: Equatable, Sendable {
  public let at: UInt64, length: UInt64
  public init(at: UInt64, length: UInt64) {
    self.at = at
    self.length = length
  }
}

/// Firmware-described power resources whose phandle-and-cells encoding is
/// binding-specific. The platform-service owner decodes these immutable bytes;
/// the device inventory never follows an untrusted phandle into another node.
public struct FirmwarePowerResources: Equatable {
  public let powerDomains: FdtBytes?
  public let clocks: FdtBytes?
  public let resets: FdtBytes?
  public let interconnects: FdtBytes?
  public let wakeupSource: Bool

  public init(
    powerDomains: FdtBytes? = nil, clocks: FdtBytes? = nil, resets: FdtBytes? = nil,
    interconnects: FdtBytes? = nil, wakeupSource: Bool = false
  ) {
    self.powerDomains = powerDomains
    self.clocks = clocks
    self.resets = resets
    self.interconnects = interconnects
    self.wakeupSource = wakeupSource
  }
}

/// One enabled device-tree node with a compatible string list. `node` and
/// `parent` are offsets in this boot's immutable FDT: they are kernel-local
/// inventory identities, never stable cross-boot device IDs. `registers` are
/// translated to root physical space. Raw interrupt, power and IOMMU cells
/// remain binding-specific evidence for the interrupt-controller, platform
/// service and IOMMU owners that resolve them.
public struct FirmwarePlatformNode: Equatable {
  public let node: UInt64, parent: UInt64
  public let name: FdtBytes
  /// Canonical device-tree path evidence (`/`, then `/`-joined node names)
  /// used as the hardware bus-path input to stable identity derivation. It is
  /// bounded at 512 bytes and unambiguous because node names containing the
  /// path separator reject the inventory.
  public let path: [UInt8]
  public let compatible: FdtBytes
  public let registers: [DeviceRange]
  /// Raw binding-specific interrupt cells: the interrupt-controller driver
  /// decodes these before any vector is granted. `interruptParent` is the
  /// effective inherited parent phandle of DTSpec's interrupt-parent rule,
  /// not merely a property physically present on this node.
  public let interruptParent: UInt32?
  public let interrupts: FdtBytes?
  public let interruptsExtended: FdtBytes?
  /// The unit-address cells of this node in its device-tree parent's child
  /// address domain, taken from the first `reg` entry. Interrupt-map lookup
  /// keys use this untranslated bus-local evidence, never the translated
  /// physical register aperture. Empty when the node carries no unit address.
  public let interruptUnitAddress: [UInt32]
  /// Raw interrupt-map evidence of an interrupt nexus node (`interrupt-map`
  /// and `interrupt-map-mask`). The trusted interrupt owner resolves these
  /// before any specifier is decoded; they are firmware evidence, never grants.
  public let interruptMap: FdtBytes?
  public let interruptMapMask: FdtBytes?
  public let power: FirmwarePowerResources
  /// Raw IOMMU specifiers on this node, and the bus mapping fields when this
  /// node itself is the bus. Group formation is deliberately not done here:
  /// only the trusted IOMMU owner may resolve aliases and isolation groups.
  public let iommus: FdtBytes?
  public let iommuMap: FdtBytes?
  public let iommuMapMask: UInt32?
  /// `true` for `dma-coherent`, `false` for `dma-noncoherent`, nil when the
  /// tree does not say. The DMA owner still applies the platform's default.
  public let dmaCoherent: Bool?
  public let isSimpleBus: Bool
  public let isVirtioMmio: Bool
  /// Interrupt-controller metadata. `phandle` is the firmware-assigned node
  /// identifier (`phandle` or the matching deprecated `linux,phandle`) used
  /// by interrupt references; `interruptCells` is the controller's specifier
  /// width. They are evidence for the trusted interrupt owner, never grants.
  public let phandle: UInt32?
  public let interruptController: Bool
  public let interruptCells: UInt32?
  /// An IOMMU node's specifier width (`#iommu-cells`). Present only where the
  /// node carries the property: it marks the node as translation evidence for
  /// the IOMMU owner, never as DMA authority.
  public let iommuCells: UInt32?
  /// PCI host-bridge enumeration evidence. `addressCells` and `sizeCells` are
  /// the node's own child-address widths, `parentAddressCells` the width of
  /// the address space its `ranges` rows translate into, `busRanges` those raw
  /// rows, `pciBusRange` the raw two-cell `bus-range` property, `pciDomain`
  /// the `linux,pci-domain` segment number and `isPciBus` whether
  /// `device_type` is exactly `pci`. They remain firmware evidence; the PCI
  /// owner validates their shapes before any configuration walk uses them.
  public let addressCells: UInt32
  public let sizeCells: UInt32
  public let parentAddressCells: UInt32
  public let busRanges: FdtBytes?
  public let pciBusRange: FdtBytes?
  public let pciDomain: UInt32?
  public let isPciBus: Bool
  /// The APLIC domain's exact implemented source count when firmware carries
  /// `riscv,num-sources`. This is controller-capacity evidence, not a grant.
  public let riscvNumSources: UInt32?
  /// A legacy PLIC's external interrupt count (`riscv,ndev`); valid source
  /// identifiers are one through this inclusive value.
  public let riscvNdev: UInt32?
  /// A processor (`device_type = "cpu"`). The kernel owns processors; the
  /// node is inventory evidence and never a device a slot is made for.
  public let isProcessor: Bool

  public init(
    node: UInt64, parent: UInt64, name: FdtBytes, path: [UInt8], compatible: FdtBytes,
    registers: [DeviceRange], interruptParent: UInt32?, interrupts: FdtBytes?,
    interruptsExtended: FdtBytes?, power: FirmwarePowerResources, iommus: FdtBytes?,
    iommuMap: FdtBytes?, iommuMapMask: UInt32?, dmaCoherent: Bool?, isSimpleBus: Bool,
    isVirtioMmio: Bool, phandle: UInt32? = nil, interruptController: Bool = false,
    interruptCells: UInt32? = nil, riscvNumSources: UInt32? = nil, riscvNdev: UInt32? = nil,
    isProcessor: Bool = false, interruptMap: FdtBytes? = nil, interruptMapMask: FdtBytes? = nil,
    interruptUnitAddress: [UInt32] = [], iommuCells: UInt32? = nil,
    addressCells: UInt32 = 2, sizeCells: UInt32 = 1, parentAddressCells: UInt32 = 2,
    busRanges: FdtBytes? = nil, pciBusRange: FdtBytes? = nil, pciDomain: UInt32? = nil,
    isPciBus: Bool = false
  ) {
    self.node = node
    self.parent = parent
    self.name = name
    self.path = path
    self.compatible = compatible
    self.registers = registers
    self.interruptParent = interruptParent
    self.interrupts = interrupts
    self.interruptsExtended = interruptsExtended
    self.interruptMap = interruptMap
    self.interruptMapMask = interruptMapMask
    self.interruptUnitAddress = interruptUnitAddress
    self.power = power
    self.iommus = iommus
    self.iommuMap = iommuMap
    self.iommuMapMask = iommuMapMask
    self.dmaCoherent = dmaCoherent
    self.isSimpleBus = isSimpleBus
    self.isVirtioMmio = isVirtioMmio
    self.phandle = phandle
    self.interruptController = interruptController
    self.interruptCells = interruptCells
    self.iommuCells = iommuCells
    self.riscvNumSources = riscvNumSources
    self.riscvNdev = riscvNdev
    self.isProcessor = isProcessor
    self.addressCells = addressCells
    self.sizeCells = sizeCells
    self.parentAddressCells = parentAddressCells
    self.busRanges = busRanges
    self.pciBusRange = pciBusRange
    self.pciDomain = pciDomain
    self.isPciBus = isPciBus
  }
}

public struct FirmwareMmio: Equatable {
  public let node: UInt64, parent: UInt64
  /// The same canonical device-tree path carried by the platform inventory;
  /// virtio-mmio slot construction uses it as stable-identity bus evidence.
  public let path: [UInt8]
  public let registers: DeviceRange
  /// Raw binding-specific interrupt cells: the interrupt-controller driver
  /// resolves the phandle and decodes these before any vector is granted.
  public let interruptParent: UInt32?, interrupts: FdtBytes?, interruptsExtended: FdtBytes?
}

private struct Frame {
  let node: UInt64
  let name: FdtBytes
  var enabled: Bool, interruptParent: UInt32?
  var addressCells: UInt64, sizeCells: UInt64
  var hasAddressCells = false
  var compatible: FdtBytes?
  var ranges: FdtBytes?, reg: FdtBytes?, interrupts: FdtBytes?, extended: FdtBytes?
  var powerDomains: FdtBytes?, clocks: FdtBytes?, resets: FdtBytes?, interconnects: FdtBytes?
  var iommus: FdtBytes?, iommuMap: FdtBytes?
  var iommuMapMask: UInt32?
  var wakeupSource = false
  var dmaCoherent: Bool?
  var phandle: UInt32?
  var linuxPhandle: UInt32?
  var interruptController = false
  var interruptCells: UInt32?
  var riscvNumSources: UInt32?
  var riscvNdev: UInt32?
  var interruptMap: FdtBytes?, interruptMapMask: FdtBytes?
  var iommuCells: UInt32?
  var busRange: FdtBytes?
  var pciDomain: UInt32?
  var seen: UInt64 = 0, simple = false, virtio = false, processor = false, pciBus = false

  init(node: UInt64, name: FdtBytes, enabled: Bool, interruptParent: UInt32?, addressCells: UInt64, sizeCells: UInt64) {
    self.node = node
    self.name = name
    self.enabled = enabled
    self.interruptParent = interruptParent
    self.addressCells = addressCells
    self.sizeCells = sizeCells
  }

  mutating func take(_ bit: UInt64) -> Bool {
    guard seen & bit == 0 else { return false }
    seen |= bit
    return true
  }
}

private func same<S: ByteSource>(_ s: S, _ p: UInt64, _ n: UInt64, _ text: StaticString) -> Bool {
  guard n == text.utf8CodeUnitCount else { return false }
  for i in 0..<text.utf8CodeUnitCount where s.byteAt(p + UInt64(i)) != text.utf8Start[i] {
    return false
  }
  return true
}

private func number<S: ByteSource>(_ s: S, _ p: UInt64, _ n: UInt64) -> UInt64 {
  var v: UInt64 = 0
  for i in 0..<n { v = v << 8 | UInt64(s.byteAt(p + i)) }
  return v
}

/// Canonical byte encoding of the node's device-tree path. The root is `/`;
/// every non-root component is preceded by `/`. Names are raw DTSpec bytes:
/// no UTF-8 normalization, escaping or case folding is applied, because any
/// transformation could make two distinct firmware positions collide. A name
/// containing NUL or `/` cannot be represented unambiguously and rejects the
/// inventory. The 512-byte bound is the stable-identity bus-path bound.
private func canonicalNodePath<S: ByteSource>(_ s: S, _ stack: [Frame]) -> [UInt8]? {
  if stack.count == 1 { return [UInt8(ascii: "/")] }
  var path: [UInt8] = []
  for frame in stack.dropFirst() {
    guard frame.name.length > 0 else { return nil }
    path.append(UInt8(ascii: "/"))
    for index in 0..<frame.name.length {
      let byte = s.byteAt(frame.name.at + index)
      guard byte != 0, byte != UInt8(ascii: "/") else { return nil }
      path.append(byte)
      guard path.count <= 512 else { return nil }
    }
  }
  return path
}

private func validStringList<S: ByteSource>(_ s: S, _ p: UInt64, _ n: UInt64) -> Bool {
  guard n > 0, s.byteAt(p + n - 1) == 0 else { return false }
  var start: UInt64 = 0
  while start < n {
    var i = start
    while i < n && s.byteAt(p + i) != 0 { i += 1 }
    guard i > start, i < n else { return false }
    start = i + 1
  }
  return start == n
}

private func referenceCells(_ item: FdtItem) -> FdtBytes? {
  guard item.valueLength > 0, item.valueLength % 4 == 0 else { return nil }
  return FdtBytes(at: item.valueAt, length: item.valueLength)
}

private func property<S: ByteSource>(_ s: S, _ item: FdtItem, _ f: inout Frame) -> Bool {
  let p = item.valueAt
  let n = item.valueLength
  let bytes = FdtBytes(at: p, length: n)
  func isName(_ name: StaticString) -> Bool { same(s, item.nameAt, item.nameLength, name) }
  if isName("status") {
    guard f.take(1 << 0), n > 1, s.byteAt(p + n - 1) == 0 else { return false }
    f.enabled = f.enabled && (same(s, p, n - 1, "okay") || same(s, p, n - 1, "ok"))
  } else if isName("compatible") {
    guard f.take(1 << 1), validStringList(s, p, n) else { return false }
    f.compatible = bytes
    var start: UInt64 = 0
    while start < n {
      var i = start
      while i < n && s.byteAt(p + i) != 0 { i += 1 }
      f.virtio = f.virtio || same(s, p + start, i - start, "virtio,mmio")
      f.simple = f.simple || same(s, p + start, i - start, "simple-bus")
      start = i + 1
    }
  } else if isName("#address-cells") {
    guard f.take(1 << 2), n == 4 else { return false }
    f.addressCells = number(s, p, 4)
    f.hasAddressCells = true
  } else if isName("#size-cells") {
    guard f.take(1 << 3), n == 4 else { return false }
    f.sizeCells = number(s, p, 4)
  } else if isName("reg") {
    guard f.take(1 << 4) else { return false }
    f.reg = bytes
  } else if isName("ranges") {
    guard f.take(1 << 5) else { return false }
    f.ranges = bytes
  } else if isName("interrupt-parent") {
    guard f.take(1 << 6), n == 4 else { return false }
    let ph = UInt32(number(s, p, 4))
    guard ph != 0 && ph != .max else { return false }
    f.interruptParent = ph
  } else if isName("interrupts") {
    guard f.take(1 << 7), n > 0, n % 4 == 0 else { return false }
    f.interrupts = bytes
  } else if isName("interrupts-extended") {
    guard f.take(1 << 8), n > 0, n % 4 == 0 else { return false }
    f.extended = bytes
  } else if isName("power-domains") {
    guard f.take(1 << 9), let cells = referenceCells(item) else { return false }
    f.powerDomains = cells
  } else if isName("clocks") {
    guard f.take(1 << 10), let cells = referenceCells(item) else { return false }
    f.clocks = cells
  } else if isName("resets") {
    guard f.take(1 << 11), let cells = referenceCells(item) else { return false }
    f.resets = cells
  } else if isName("interconnects") {
    guard f.take(1 << 12), let cells = referenceCells(item) else { return false }
    f.interconnects = cells
  } else if isName("iommus") {
    guard f.take(1 << 13), let cells = referenceCells(item) else { return false }
    f.iommus = cells
  } else if isName("iommu-map") {
    guard f.take(1 << 14), let cells = referenceCells(item) else { return false }
    f.iommuMap = cells
  } else if isName("iommu-map-mask") {
    guard f.take(1 << 15), n == 4 else { return false }
    f.iommuMapMask = UInt32(number(s, p, 4))
  } else if isName("wakeup-source") {
    guard f.take(1 << 16), n == 0 || n == 4 else { return false }
    f.wakeupSource = true
  } else if isName("dma-coherent") {
    guard f.take(1 << 17), n == 0, f.dmaCoherent == nil else { return false }
    f.dmaCoherent = true
  } else if isName("dma-noncoherent") {
    guard f.take(1 << 18), n == 0, f.dmaCoherent == nil else { return false }
    f.dmaCoherent = false
  } else if isName("phandle") {
    guard f.take(1 << 19), n == 4 else { return false }
    let ph = UInt32(number(s, p, 4))
    guard ph != 0, ph != .max else { return false }
    f.phandle = ph
  } else if isName("linux,phandle") {
    guard f.take(1 << 20), n == 4 else { return false }
    let ph = UInt32(number(s, p, 4))
    guard ph != 0, ph != .max else { return false }
    f.linuxPhandle = ph
  } else if isName("interrupt-controller") {
    guard f.take(1 << 21), n == 0 else { return false }
    f.interruptController = true
  } else if isName("#interrupt-cells") {
    guard f.take(1 << 22), n == 4 else { return false }
    let cells = UInt32(number(s, p, 4))
    // Interrupt specifiers are bounded kernel evidence. Every mainstream
    // controller binding used by the supported architectures is within this
    // width; wider binding-specific data is not silently truncated.
    guard (1...8).contains(cells) else { return false }
    f.interruptCells = cells
  } else if isName("riscv,num-sources") {
    guard f.take(1 << 23), n == 4 else { return false }
    let sources = UInt32(number(s, p, 4))
    // The AIA APLIC architecture and DT binding both end source numbers at
    // 1023; source zero is never a wired interrupt.
    guard (1...1023).contains(sources) else { return false }
    f.riscvNumSources = sources
  } else if isName("riscv,ndev") {
    guard f.take(1 << 24), n == 4 else { return false }
    let sources = UInt32(number(s, p, 4))
    // PLIC bindings count external device interrupts, with source zero
    // reserved. The concrete implementations Tarwin recognizes cap that
    // count at 1,024, making 1...1024 the inclusive identifier space.
    guard (1...1024).contains(sources) else { return false }
    f.riscvNdev = sources
  } else if isName("device_type") {
    guard f.take(1 << 25), n > 0, s.byteAt(p + n - 1) == 0 else { return false }
    f.processor = same(s, p, n - 1, "cpu")
    f.pciBus = same(s, p, n - 1, "pci")
  } else if isName("bus-range") {
    guard f.take(1 << 29), n == 8 else { return false }
    f.busRange = bytes
  } else if isName("linux,pci-domain") {
    guard f.take(1 << 30), n == 4 else { return false }
    let domain = number(s, p, 4)
    guard domain <= UInt64(UInt16.max) else { return false }
    f.pciDomain = UInt32(domain)
  } else if isName("interrupt-map") {
    // Whole entries only; an empty map routes nothing. Per-entry shape is
    // validated by the interrupt owner because each parent specifier's width
    // depends on the referenced nexus or controller.
    guard f.take(1 << 26), n % 4 == 0 else { return false }
    f.interruptMap = bytes
  } else if isName("interrupt-map-mask") {
    guard f.take(1 << 27), n > 0, n % 4 == 0 else { return false }
    f.interruptMapMask = bytes
  } else if isName("#iommu-cells") {
    guard f.take(1 << 28), n == 4 else { return false }
    let cells = UInt32(number(s, p, 4))
    // IOMMU specifiers are bounded kernel evidence. The ARM SMMU bindings use
    // one cell (the stream identifier) and the widest scalar-and-flags forms
    // remain inside this width; wider binding-specific data is not silently
    // truncated.
    guard (1...4).contains(cells) else { return false }
    f.iommuCells = cells
  }
  return true
}

private func fits(_ r: DeviceRange, cells: UInt64) -> Bool {
  if cells == 2 { return r.valid() }
  return cells == 1 && DeviceRange(base: 0, length: 1 << 32).contains(r)
}

private func translated(
  _ current: DeviceRange, from: DeviceRange, toBase: UInt64, parentCells: UInt64
) -> DeviceRange? {
  guard from.contains(current) else { return nil }
  let (base, overflow) = toBase.addingReportingOverflow(current.base - from.base)
  guard !overflow else { return nil }
  let result = DeviceRange(base: base, length: current.length)
  guard fits(result, cells: parentCells) else { return nil }
  return result
}

/// Whether the addresses of `stack`'s last node are memory addresses: its
/// parent encodes an address and a size in one or two cells each, and every
/// bus between that parent and the root maps its children into its own
/// parent's address space with a `ranges` property, in cells of the same
/// widths. Where that fails the node's `reg` is an address local to its bus
/// (a processor number under `/cpus`, a chip address on I2C or SPI, a PCI
/// function under a host bridge, a child of a bus without `ranges`), which
/// names no register aperture. DTSpec section 2.3.8: a bus without `ranges`
/// has no mapping between its children's addresses and its parent's.
private func memoryMapped(_ stack: [Frame]) -> Bool {
  let leaf = stack.count - 1
  guard leaf > 0 else { return false }
  guard (1...2).contains(stack[leaf - 1].addressCells), (1...2).contains(stack[leaf - 1].sizeCells)
  else { return false }
  var bus = leaf - 1
  while bus > 0 {
    guard stack[bus].ranges != nil, (1...2).contains(stack[bus].addressCells),
      (1...2).contains(stack[bus].sizeCells), (1...2).contains(stack[bus - 1].addressCells)
    else { return false }
    bus -= 1
  }
  return true
}

/// Translate one already decoded range from a memory-mapped leaf's parent
/// address space to root physical space. An explicitly empty ranges property
/// is the device-tree identity mapping. A register range no entry of a
/// non-empty `ranges` covers, or one that several claim, rejects the snapshot.
private func physicalOne<S: ByteSource>(
  _ s: S, _ stack: [Frame], initial: DeviceRange
) -> DeviceRange? {
  var current = initial
  var bus = stack.count - 2
  while bus > 0 {
    let frame = stack[bus]
    let child = frame.addressCells
    let parent = stack[bus - 1].addressCells
    let size = frame.sizeCells
    guard let ranges = frame.ranges else { return nil }
    if ranges.length != 0 {
      let stride = 4 * (child + parent + size)
      guard ranges.length % stride == 0, ranges.length / stride <= 256 else { return nil }
      var selected: DeviceRange?
      var offset: UInt64 = 0
      while offset < ranges.length {
        let p = ranges.at + offset
        let length = number(s, p + 4 * (child + parent), 4 * size)
        let from = DeviceRange(base: number(s, p, 4 * child), length: length)
        let toBase = number(s, p + 4 * child, 4 * parent)
        guard fits(from, cells: child), length != 0,
          fits(DeviceRange(base: toBase, length: length), cells: parent)
        else { return nil }
        if from.overlaps(current) {
          guard selected == nil, let mapped = translated(current, from: from, toBase: toBase, parentCells: parent)
          else { return nil }
          selected = mapped
        }
        offset += stride
      }
      guard let translatedRange = selected else { return nil }
      current = translatedRange
    }
    guard fits(current, cells: parent) else { return nil }
    bus -= 1
  }
  return current
}

/// Decode and translate every entry of a node's reg property. A node without
/// reg has no MMIO resources, and neither has one whose addresses are local
/// to its bus (`memoryMapped`): its `reg` only has to be whole entries of
/// its parent's cells. An empty reg is likewise no resource.
private func physicalEntries<S: ByteSource>(_ s: S, _ stack: [Frame]) -> [DeviceRange]? {
  let leaf = stack.count - 1
  guard leaf > 0, let reg = stack[leaf].reg else { return [] }
  let bus = leaf - 1
  let a = stack[bus].addressCells
  let z = stack[bus].sizeCells
  guard a <= 4, z <= 4 else { return nil }
  let stride = 4 * (a + z)
  guard memoryMapped(stack) else {
    guard stride == 0 || reg.length % stride == 0 else { return nil }
    return []
  }
  guard reg.length % stride == 0, reg.length / stride <= 64 else { return nil }
  var result: [DeviceRange] = []
  var offset: UInt64 = 0
  while offset < reg.length {
    let p = reg.at + offset
    let initial = DeviceRange(
      base: number(s, p, 4 * a), length: number(s, p + 4 * a, 4 * z))
    guard fits(initial, cells: a), let mapped = physicalOne(s, stack, initial: initial)
    else { return nil }
    result.append(mapped)
    offset += stride
  }
  return result
}

private struct InventoryEntry {
  let node: FirmwarePlatformNode
  let depth: Int
}

/// Interrupt-tree metadata for every node, including bus and nexus nodes
/// which are not platform devices because they carry no compatible list.
struct FirmwareInterruptTreeNode: Equatable, Sendable {
  let node: UInt64
  let parent: UInt64?
  let phandle: UInt32?
  let addressCells: UInt64
  let hasAddressCells: Bool
  let interruptCells: UInt32?
  let explicitInterruptParent: UInt32?
  let interruptController: Bool
  let interruptMap: FdtBytes?
  let interruptMapMask: FdtBytes?
  /// IOMMU translation evidence of the same node: its specifier width when
  /// it is a translation unit, the direct specifiers it consumes, and the
  /// scalar bus map it translates child requester identifiers through.
  let iommuCells: UInt32?
  let iommus: FdtBytes?
  let iommuMap: FdtBytes?
  let iommuMapMask: UInt32?
}

private struct InventoryResult {
  let entries: [InventoryEntry]
  let interruptNodes: [FirmwareInterruptTreeNode]
}

/// The first register entry's address cells in the immediate parent bus's
/// child address domain. These are the child unit-address half of an
/// interrupt-map lookup key; translation into root physical space is a
/// separate MMIO concern and deliberately is not applied here.
private func interruptUnitAddress<S: ByteSource>(_ s: S, _ stack: [Frame]) -> [UInt32]? {
  let leaf = stack.count - 1
  guard leaf > 0, let reg = stack[leaf].reg else { return [] }
  let width = stack[leaf - 1].addressCells
  guard width <= 4, reg.length >= 4 * width else { return nil }
  var cells: [UInt32] = []
  cells.reserveCapacity(Int(width))
  for cell in 0..<width {
    cells.append(UInt32(number(s, reg.at + 4 * cell, 4)))
  }
  return cells
}

/// Parse the complete immutable device-tree inventory in one pass. Enabled
/// nodes with a compatible list are returned parent-before-child. Every
/// recognized property that the inventory consumes is validated wherever it
/// appears; malformed or contradictory firmware rejects the whole snapshot,
/// never merely the one node a consumer happened to inspect.
private func inventory<S: ByteSource>(_ s: S) -> InventoryResult? {
  guard s.byteCount() <= 16 * 1024 * 1024 else { return nil }
  var cursor = openTree(s)
  guard !cursor.failed else { return nil }
  var stack: [Frame] = []
  var entries: [InventoryEntry] = []
  var interruptNodes: [FirmwareInterruptTreeNode] = []
  var canonicalPaths: Set<[UInt8]> = []
  var phandles: [UInt32] = []
  var nodeCount = 0
  while !cursor.ended {
    let item = nextItem(s, c: &cursor)
    if cursor.failed { return nil }
    switch item.token {
    case 1:
      nodeCount += 1
      guard stack.count < 64, nodeCount <= 4096 else { return nil }
      let parent = stack.last
      stack.append(
        Frame(
          node: item.nameAt, name: FdtBytes(at: item.nameAt, length: item.nameLength),
          // Only this node's explicit interrupt-parent override is stored in
          // the frame; inheritance is resolved when the node closes and all
          // ancestors are still on the stack.
          enabled: parent?.enabled ?? true, interruptParent: nil,
          // DTSpec v0.4: address/size cells are explicitly per node and are
          // not inherited; a missing property defaults to 2 address cells and
          // 1 size cell at that node.
          addressCells: 2, sizeCells: 1))
    case 2:
      guard let frame = stack.last, let path = canonicalNodePath(s, stack),
        canonicalPaths.insert(path).inserted
      else { return nil }
      // A node may carry either spelling of its phandle, but never two
      // different identities. Phandles are global within one immutable tree:
      // aliasing two nodes would make interrupt and IOMMU references ambiguous.
      if frame.phandle != nil, frame.linuxPhandle != nil,
        frame.phandle != frame.linuxPhandle
      { return nil }
      let phandle = frame.phandle ?? frame.linuxPhandle
      if let phandle { phandles.append(phandle) }
      // An interrupt controller without its specifier width cannot decode
      // any client. The inverse is not required: interrupt nexus nodes (for
      // example PCIe interrupt-map nodes) also carry #interrupt-cells without
      // being controllers themselves, so the width remains inventory evidence.
      guard !frame.interruptController || frame.interruptCells != nil else { return nil }
      interruptNodes.append(
        FirmwareInterruptTreeNode(
          node: frame.node, parent: stack.count > 1 ? stack[stack.count - 2].node : nil,
          phandle: phandle, addressCells: frame.addressCells,
          hasAddressCells: frame.hasAddressCells, interruptCells: frame.interruptCells,
          explicitInterruptParent: frame.interruptParent,
          interruptController: frame.interruptController, interruptMap: frame.interruptMap,
          interruptMapMask: frame.interruptMapMask, iommuCells: frame.iommuCells,
          iommus: frame.iommus, iommuMap: frame.iommuMap,
          iommuMapMask: frame.iommuMapMask))
      // DTSpec's interrupt-parent property is inherited down the device tree
      // until a nearer node overrides it. Walk outward from this node so an
      // explicit leaf property wins over a bus or root default.
      var effectiveInterruptParent: UInt32?
      for ancestor in stack.reversed() {
        if let phandle = ancestor.interruptParent {
          effectiveInterruptParent = phandle
          break
        }
      }
      if stack.count > 1, frame.enabled, let compatible = frame.compatible {
        guard let registers = physicalEntries(s, stack),
          let unitAddress = interruptUnitAddress(s, stack)
        else { return nil }
        entries.append(
          InventoryEntry(
            node: FirmwarePlatformNode(
              node: frame.node, parent: stack[stack.count - 2].node, name: frame.name,
              path: path, compatible: compatible, registers: registers,
              interruptParent: effectiveInterruptParent, interrupts: frame.interrupts,
              interruptsExtended: frame.extended,
              power: FirmwarePowerResources(
                powerDomains: frame.powerDomains, clocks: frame.clocks, resets: frame.resets,
                interconnects: frame.interconnects, wakeupSource: frame.wakeupSource),
              iommus: frame.iommus, iommuMap: frame.iommuMap,
              iommuMapMask: frame.iommuMapMask, dmaCoherent: frame.dmaCoherent,
              isSimpleBus: frame.simple, isVirtioMmio: frame.virtio,
              phandle: phandle, interruptController: frame.interruptController,
              interruptCells: frame.interruptCells, riscvNumSources: frame.riscvNumSources,
              riscvNdev: frame.riscvNdev, isProcessor: frame.processor,
              interruptMap: frame.interruptMap, interruptMapMask: frame.interruptMapMask,
              interruptUnitAddress: unitAddress, iommuCells: frame.iommuCells,
              addressCells: UInt32(frame.addressCells), sizeCells: UInt32(frame.sizeCells),
              parentAddressCells: UInt32(stack[stack.count - 2].addressCells),
              busRanges: frame.ranges, pciBusRange: frame.busRange,
              pciDomain: frame.pciDomain, isPciBus: frame.pciBus),
            depth: stack.count - 1))
      } else if frame.enabled, frame.reg != nil {
        // Even an enabled node which is not emitted must have well-formed
        // translations when it carries reg. Disabled nodes are inert inventory
        // and their unavailable resources are not validated as device grants.
        guard physicalEntries(s, stack) != nil else { return nil }
      }
      stack.removeLast()
    case 3:
      guard !stack.isEmpty, property(s, item, &stack[stack.count - 1]) else { return nil }
    default: break
    }
  }
  phandles.sort()
  if phandles.count > 1 {
    for index in 1..<phandles.count where phandles[index - 1] == phandles[index] {
      return nil
    }
  }
  // Translated MMIO apertures are exclusive inventory resources. Sorting the
  // fixed entries keeps overlap detection O(n log n) rather than quadratic in
  // the size of the firmware inventory.
  var apertures: [(range: DeviceRange, node: UInt64)] = []
  for entry in entries {
    for range in entry.node.registers { apertures.append((range, entry.node.node)) }
  }
  apertures.sort {
    if $0.range.base != $1.range.base { return $0.range.base < $1.range.base }
    if $0.range.length != $1.range.length { return $0.range.length < $1.range.length }
    return $0.node < $1.node
  }
  if apertures.count > 1 {
    for i in 1..<apertures.count where apertures[i - 1].range.overlaps(apertures[i].range) {
      return nil
    }
  }
  entries.sort {
    if $0.depth != $1.depth { return $0.depth < $1.depth }
    return $0.node.node < $1.node.node
  }
  return InventoryResult(entries: entries, interruptNodes: interruptNodes)
}

/// Interrupt-tree topology gathered by the same inventory pass. This remains
/// module-internal evidence: platform callers receive device nodes, while the
/// interrupt owner needs the otherwise deviceless nexus nodes between them.
func firmwareInterruptTreeNodes<S: ByteSource>(_ s: S) -> [FirmwareInterruptTreeNode]? {
  inventory(s)?.interruptNodes
}

/// The platform-device inventory of Tarwin.md section 19.1 for device-tree
/// systems. This is firmware enumeration evidence, not slot authority: the
/// interrupt controller, IOMMU and power-platform owners resolve the raw
/// binding-specific cells before any DeviceSlot is created.
public func firmwarePlatformNodes<S: ByteSource>(_ s: S) -> [FirmwarePlatformNode]? {
  inventory(s)?.entries.map(\.node)
}

/// A transactional registry snapshot for the virtio,mmio binding under
/// root or simple-bus nodes. No MMIO probe is performed while parsing.
/// An absent ranges property is never treated as an identity translation: a
/// virtio node below a bus without one has no register range and rejects the
/// snapshot.
public func firmwareVirtioMmio<S: ByteSource>(_ s: S) -> [FirmwareMmio]? {
  guard let nodes = inventory(s)?.entries else { return nil }
  var devices: [FirmwareMmio] = []
  for entry in nodes where entry.node.isVirtioMmio {
    guard devices.count < 1024, entry.node.registers.count == 1 else { return nil }
    let r = entry.node.registers[0]
    guard r.base % 4 == 0, r.length >= 0x100 else { return nil }
    devices.append(
      FirmwareMmio(
        node: entry.node.node, parent: entry.node.parent, path: entry.node.path, registers: r,
        interruptParent: entry.node.interruptParent, interrupts: entry.node.interrupts,
        interruptsExtended: entry.node.interruptsExtended))
  }
  return devices
}
