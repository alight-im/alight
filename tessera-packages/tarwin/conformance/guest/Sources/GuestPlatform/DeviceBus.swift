// What the Devices cases need to know about the machine before the kernel's
// device package takes over: where the PCI host bridge's configuration space
// and memory window are, and where the I/O translation unit's registers are.
// On the device-tree machines this is read from the tree the firmware handed
// over, the way the kernel's own enumeration reads it; nothing here is a
// fixed address of one QEMU version.

import _Volatile

public func guestRegisterRead8(_ address: UInt64) -> UInt8 { mmioRead8(UInt(address)) }
public func guestRegisterRead32(_ address: UInt64) -> UInt32 { mmioRead32(UInt(address)) }
public func guestRegisterRead64(_ address: UInt64) -> UInt64 {
  VolatileMappedRegister<UInt64>(unsafeBitPattern: UInt(address)).load()
}
public func guestRegisterWrite8(_ address: UInt64, _ value: UInt8) {
  mmioWrite8(UInt(address), value)
}
public func guestRegisterWrite16(_ address: UInt64, _ value: UInt16) {
  mmioWrite16(UInt(address), value)
}
public func guestRegisterWrite32(_ address: UInt64, _ value: UInt32) {
  mmioWrite32(UInt(address), value)
}
public func guestRegisterWrite64(_ address: UInt64, _ value: UInt64) {
  VolatileMappedRegister<UInt64>(unsafeBitPattern: UInt(address)).store(value)
}

/// The PCI host bridge and translation unit of the machine the guest runs on.
public struct GuestDeviceMachine {
  /// Configuration space of bus `firstBus`, function 0, register 0.
  public let configuration: UInt64
  public let firstBus: UInt32
  public let lastBus: UInt32
  /// The bridge's 32-bit non-prefetchable memory window (CPU address equals
  /// bus address on these machines; a bridge that translates is refused).
  public let windowBase: UInt64
  public let windowLength: UInt64
  /// Registers of the translation unit in front of the bridge, and the
  /// stream a requester identifier maps to: `stream = requester - requesterBase + streamBase`
  /// for `requesterCount` identifiers.
  public let translationUnit: UInt64
  public let translationUnitLength: UInt64
  public let requesterBase: UInt32
  public let streamBase: UInt32
  public let requesterCount: UInt32
}

#if !arch(x86_64)
  private func cell(_ address: UInt) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 as Range<UInt> { value = value << 8 | UInt32(mmioRead8(address &+ index)) }
    return value
  }

  private struct TreeProperty {
    let value: UInt
    let length: UInt
    func cells() -> UInt { length / 4 }
    func at(_ index: UInt) -> UInt32 { cell(value &+ index &* 4) }
    func pair(_ index: UInt) -> UInt64 { UInt64(at(index)) << 32 | UInt64(at(index &+ 1)) }
  }

  private struct Tree {
    let structure: UInt, strings: UInt, end: UInt

    init?(_ tree: UInt) {
      guard tree != 0, cell(tree) == 0xd00d_feed else { return nil }
      structure = tree &+ UInt(cell(tree &+ 8))
      strings = tree &+ UInt(cell(tree &+ 12))
      end = structure &+ UInt(cell(tree &+ 36))
    }

    private func named(_ label: UInt, _ name: StaticString) -> Bool {
      var index = 0
      while index <= name.utf8CodeUnitCount {
        let expected = index < name.utf8CodeUnitCount ? name.utf8Start[index] : 0
        if mmioRead8(label &+ UInt(index)) != expected { return false }
        index &+= 1
      }
      return true
    }

    /// Whether a `compatible` string list holds exactly `name`.
    private func lists(_ property: TreeProperty, _ name: StaticString) -> Bool {
      var start: UInt = 0
      while start < property.length {
        var length: UInt = 0
        while start &+ length < property.length, mmioRead8(property.value &+ start &+ length) != 0 {
          length &+= 1
        }
        if Int(length) == name.utf8CodeUnitCount {
          var same = true
          var index = 0
          while same, index < name.utf8CodeUnitCount {
            if mmioRead8(property.value &+ start &+ UInt(index)) != name.utf8Start[index] {
              same = false
            }
            index &+= 1
          }
          if same { return true }
        }
        start &+= length &+ 1
      }
      return false
    }

    /// Calls `visit` with each node's own properties: the cursor of the
    /// node's first token after its name. Stops when `visit` returns true.
    private func eachNode(_ visit: (UInt) -> Bool) -> UInt? {
      var cursor = structure
      while cursor < end {
        let token = cell(cursor)
        cursor &+= 4
        switch token {
        case 1:
          while mmioRead8(cursor) != 0 { cursor &+= 1 }
          cursor = (cursor &+ 4) & ~3
          if visit(cursor) { return cursor }
        case 2, 4: continue
        case 3:
          let length = UInt(cell(cursor))
          cursor = (cursor &+ 8 &+ length &+ 3) & ~3
        default: return nil
        }
      }
      return nil
    }

    /// A property of the node whose properties start at `node`; properties
    /// precede child nodes in a flattened tree.
    func property(_ node: UInt, _ name: StaticString) -> TreeProperty? {
      var cursor = node
      while cursor < end {
        let token = cell(cursor)
        cursor &+= 4
        if token == 4 { continue }
        guard token == 3 else { return nil }
        let length = UInt(cell(cursor))
        let label = strings &+ UInt(cell(cursor &+ 4))
        let value = cursor &+ 8
        cursor = (value &+ length &+ 3) & ~3
        if named(label, name) { return TreeProperty(value: value, length: length) }
      }
      return nil
    }

    func node(compatible name: StaticString) -> UInt? {
      eachNode { node in
        guard let property = property(node, "compatible") else { return false }
        return lists(property, name)
      }
    }

    func node(handle: UInt32) -> UInt? {
      eachNode { node in
        guard let property = property(node, "phandle"), property.length == 4 else { return false }
        return property.at(0) == handle
      }
    }
  }

  /// The generic ECAM host bridge of the device tree and the translation
  /// unit its `iommu-map` names. Nil when the machine has no such bridge, no
  /// translation unit in front of it, or a layout this reader does not
  /// decode (anything but two address and two size cells at the root).
  public func guestDeviceMachine(unit compatible: StaticString) -> GuestDeviceMachine? {
    guard let tree = Tree(guestDeviceTree),
      let bridge = tree.node(compatible: "pci-host-ecam-generic"),
      let registers = tree.property(bridge, "reg"), registers.length == 16,
      let ranges = tree.property(bridge, "ranges"), ranges.length % 28 == 0,
      let map = tree.property(bridge, "iommu-map"), map.length == 16,
      let unit = tree.node(handle: map.at(1)),
      let unitCompatible = tree.property(unit, "compatible"), unitCompatible.length != 0,
      tree.node(compatible: compatible) == unit,
      let unitRegisters = tree.property(unit, "reg"), unitRegisters.length == 16
    else { return nil }
    var firstBus: UInt32 = 0
    var lastBus: UInt32 = 255
    if let buses = tree.property(bridge, "bus-range"), buses.length == 8 {
      firstBus = buses.at(0)
      lastBus = buses.at(1)
    }
    var windowBase: UInt64 = 0
    var windowLength: UInt64 = 0
    var index: UInt = 0
    while index < ranges.cells() {
      // (flags, bus address high, low), CPU address, size. 0x0200_0000 is a
      // 32-bit non-prefetchable memory space.
      if ranges.at(index) == 0x0200_0000 {
        let bus = ranges.pair(index &+ 1)
        let processor = ranges.pair(index &+ 3)
        guard bus == processor else { return nil }
        windowBase = processor
        windowLength = ranges.pair(index &+ 5)
      }
      index &+= 7
    }
    guard windowLength != 0, firstBus <= lastBus, lastBus <= 255 else { return nil }
    return GuestDeviceMachine(
      configuration: registers.pair(0), firstBus: firstBus, lastBus: lastBus,
      windowBase: windowBase, windowLength: windowLength,
      translationUnit: unitRegisters.pair(0), translationUnitLength: unitRegisters.pair(2),
      requesterBase: map.at(0), streamBase: map.at(2), requesterCount: map.at(3))
  }

  /// The generic ECAM host bridge of the device tree, whatever stands in
  /// front of it: where its configuration space is and the 32-bit memory
  /// window device registers are placed in. Nil when the machine has no such
  /// bridge or the window translates.
  func guestTreePciHost() -> (configuration: UInt64, firstBus: UInt32, base: UInt64, length: UInt64)? {
    guard let tree = Tree(guestDeviceTree),
      let bridge = tree.node(compatible: "pci-host-ecam-generic"),
      let registers = tree.property(bridge, "reg"), registers.length == 16,
      let ranges = tree.property(bridge, "ranges"), ranges.length % 28 == 0
    else { return nil }
    var firstBus: UInt32 = 0
    if let buses = tree.property(bridge, "bus-range"), buses.length == 8 { firstBus = buses.at(0) }
    var index: UInt = 0
    while index < ranges.cells() {
      if ranges.at(index) == 0x0200_0000 {
        let bus = ranges.pair(index &+ 1)
        guard bus == ranges.pair(index &+ 3), ranges.pair(index &+ 5) != 0 else { return nil }
        return (registers.pair(0), firstBus, bus, ranges.pair(index &+ 5))
      }
      index &+= 7
    }
    return nil
  }

  /// The same bridge's I/O port window: where the processor reaches port
  /// `bus` and how many ports follow. Nil when the bridge has none.
  func guestTreePciPorts() -> (processor: UInt64, bus: UInt64, length: UInt64)? {
    guard let tree = Tree(guestDeviceTree),
      let bridge = tree.node(compatible: "pci-host-ecam-generic"),
      let ranges = tree.property(bridge, "ranges"), ranges.length % 28 == 0
    else { return nil }
    var index: UInt = 0
    while index < ranges.cells() {
      if ranges.at(index) == 0x0100_0000 {
        guard ranges.pair(index &+ 5) != 0 else { return nil }
        return (ranges.pair(index &+ 3), ranges.pair(index &+ 1), ranges.pair(index &+ 5))
      }
      index &+= 7
    }
    return nil
  }

  /// One wired interrupt line of the machine's interrupt controller, as the
  /// host bridge's `interrupt-map` routes a device's interrupt pin.
  public struct GuestDeviceLine {
    /// The controller's identifier for the line.
    public let interrupt: UInt32
    fileprivate let distributor: UInt
  }

  private func cells(_ tree: Tree, _ node: UInt, _ name: StaticString) -> UInt? {
    guard let property = tree.property(node, name), property.length == 4 else { return nil }
    return UInt(property.at(0))
  }

  /// Where the bridge's `interrupt-map` sends interrupt pin `pin` (1 is
  /// INTA) of device `device` on the bridge's first bus. Nil when the map
  /// has no entry for it, or names anything but a level-sensitive shared
  /// peripheral interrupt of a GICv3.
  public func guestDeviceLine(device: UInt32, pin: UInt32) -> GuestDeviceLine? {
    guard pin >= 1, pin <= 4, device < 32, let tree = Tree(guestDeviceTree),
      let bridge = tree.node(compatible: "pci-host-ecam-generic"),
      let map = tree.property(bridge, "interrupt-map"),
      let mask = tree.property(bridge, "interrupt-map-mask"), mask.length == 16
    else { return nil }
    let address = device << 11 & mask.at(0)
    let wanted = pin & mask.at(3)
    var index: UInt = 0
    while index &+ 5 <= map.cells() {
      guard let parent = tree.node(handle: map.at(index &+ 4)),
        let parentInterruptCells = cells(tree, parent, "#interrupt-cells")
      else { return nil }
      // A controller without `#address-cells` has no unit address.
      let parentAddressCells = cells(tree, parent, "#address-cells") ?? 0
      let specifier = index &+ 5 &+ parentAddressCells
      guard specifier &+ parentInterruptCells <= map.cells() else { return nil }
      if map.at(index) == address, map.at(index &+ 3) == wanted {
        guard parentInterruptCells == 3, tree.node(compatible: "arm,gic-v3") == parent,
          let registers = tree.property(parent, "reg"), registers.length >= 16,
          map.at(specifier) == 0, map.at(specifier &+ 1) < 988,
          map.at(specifier &+ 2) & 0xf == 4
        else { return nil }
        return GuestDeviceLine(
          interrupt: 32 &+ map.at(specifier &+ 1), distributor: UInt(registers.pair(0)))
      }
      index = specifier &+ parentInterruptCells
    }
    return nil
  }
#endif

#if arch(arm64)
  @_silgen_name("guest_interrupt_take") private func interruptTake() -> UInt64
  @_silgen_name("guest_interrupt_end") private func interruptEnd(_ interrupt: UInt64)
  @_silgen_name("guest_processor_affinity") private func processorAffinity() -> UInt64

  extension GuestDeviceLine {
    private var word: UInt { UInt(interrupt / 32) &* 4 }
    private var bit: UInt32 { 1 << (interrupt % 32) }

    /// Leaves the line disabled, in group 1, level-sensitive and routed to
    /// the calling processor. The controller's distributor and this
    /// processor's interface must be on (`guestLowPowerPrepare`).
    public func prepare() {
      disable()
      mmioWrite32(distributor &+ 0x80 &+ word, mmioRead32(distributor &+ 0x80 &+ word) | bit)
      mmioWrite8(distributor &+ 0x400 &+ UInt(interrupt), 0x80)
      let configuration = distributor &+ 0xc00 &+ UInt(interrupt / 16) &* 4
      mmioWrite32(configuration, mmioRead32(configuration) & ~(2 << (interrupt % 16 &* 2)))
      let affinity = processorAffinity() & 0xff_00ff_ffff
      mmioWrite32(distributor &+ 0x6000 &+ UInt(interrupt) &* 8, UInt32(truncatingIfNeeded: affinity))
      mmioWrite32(
        distributor &+ 0x6004 &+ UInt(interrupt) &* 8, UInt32(truncatingIfNeeded: affinity >> 32))
    }
    public func enable() { mmioWrite32(distributor &+ 0x100 &+ word, bit) }
    public func disable() { mmioWrite32(distributor &+ 0x180 &+ word, bit) }
    public var enabled: Bool { mmioRead32(distributor &+ 0x100 &+ word) & bit != 0 }
  }

  /// Acknowledges the highest-priority pending interrupt at this processor's
  /// interface. Nil when nothing is pending. What is returned is active
  /// until `guestDeviceInterruptEnd`.
  public func guestDeviceInterruptTake() -> UInt32? {
    let taken = interruptTake() & 0xff_ffff
    return taken < 1020 ? UInt32(taken) : nil
  }

  public func guestDeviceInterruptEnd(_ interrupt: UInt32) { interruptEnd(UInt64(interrupt)) }
#endif
