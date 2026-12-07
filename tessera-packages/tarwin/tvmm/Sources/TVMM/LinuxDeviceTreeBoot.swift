// Shared device-tree mutation used by Linux direct-boot composers. Linux's
// `/chosen` contract is architecture-independent even though kernel placement
// is not: exactly one chosen node carries the command line and, when an
// initial ramdisk exists, its inclusive-address pair as fixed-width cells.

enum TvmmLinuxDeviceTreeBoot {
  static func alignUp(_ value: UInt64, alignment: UInt64) -> UInt64? {
    guard alignment != 0, value <= UInt64.max - (alignment - 1) else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  static func alignDown(_ value: UInt64, alignment: UInt64) -> UInt64 {
    value & ~(alignment - 1)
  }

  static func fdtU64(_ value: UInt64) -> [UInt8] {
    fdtCells([UInt32(truncatingIfNeeded: value >> 32), UInt32(truncatingIfNeeded: value)])
  }

  /// Install Linux's `/chosen` boot contract in `root`. Existing unrelated
  /// chosen properties and children survive; bootargs and initrd address
  /// cells are replaced rather than duplicated. Nil means the input tree has
  /// more than one chosen node or cannot be serialized, because silently
  /// picking one would make the boot contract ambiguous.
  static func tree(
    root: FdtNode, commandLine: [UInt8], initrdStart: UInt64, initrdEnd: UInt64,
    hasInitrd: Bool
  ) -> [UInt8]? {
    let replaced: Set<String> = [
      "bootargs", "linux,initrd-start", "linux,initrd-end",
    ]
    var chosenProperties: [FdtProperty] = []
    var children: [FdtNode] = []
    var chosenIndex: Int?
    for child in root.children {
      guard child.name == "chosen" else {
        children.append(child)
        continue
      }
      guard chosenIndex == nil else { return nil }
      chosenIndex = children.count
      chosenProperties = child.properties.filter { !replaced.contains($0.name) }
      children.append(child)
    }
    if chosenIndex == nil {
      chosenIndex = children.count
      children.append(FdtNode(name: "chosen"))
    }
    guard let index = chosenIndex else { return nil }

    var bootLine = commandLine
    bootLine.append(0)
    var properties = chosenProperties
    properties.append(FdtProperty(name: "bootargs", value: bootLine))
    if hasInitrd {
      properties.append(FdtProperty(name: "linux,initrd-start", value: fdtU64(initrdStart)))
      properties.append(FdtProperty(name: "linux,initrd-end", value: fdtU64(initrdEnd)))
    }
    let chosen = FdtNode(
      name: "chosen", properties: properties, children: children[index].children)
    children[index] = chosen
    return flattenedDeviceTree(
      root: FdtNode(name: root.name, properties: root.properties, children: children),
      memoryReservations: [], bootCpu: 0)
  }
}
