/// A small flattened-device-tree builder shared by the processor-inventory
/// tests. It emits format version 17 exactly; malformed cases mutate selected
/// properties rather than relying on textual device-tree tooling.
struct BootInventoryTreeNode {
  var name: String
  var properties: [(String, [UInt8])] = []
  var children: [BootInventoryTreeNode] = []
}

func bootInventoryTreeWord(_ value: UInt32) -> [UInt8] {
  [UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
   UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

func bootInventoryTreeText(_ value: String) -> [UInt8] { Array(value.utf8) + [0] }

func bootInventoryTreeList(_ names: [String]) -> [UInt8] {
  names.flatMap(bootInventoryTreeText)
}

func bootInventoryFlatten(_ root: BootInventoryTreeNode) -> [UInt8] {
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]
  var body: [UInt8] = []
  func pad() { while body.count % 4 != 0 { body.append(0) } }
  func emit(_ node: BootInventoryTreeNode) {
    body += bootInventoryTreeWord(1) + bootInventoryTreeText(node.name)
    pad()
    for (name, value) in node.properties {
      if offsets[name] == nil {
        offsets[name] = UInt32(strings.count)
        strings += bootInventoryTreeText(name)
      }
      body += bootInventoryTreeWord(3) + bootInventoryTreeWord(UInt32(value.count))
        + bootInventoryTreeWord(offsets[name]!) + value
      pad()
    }
    for child in node.children { emit(child) }
    body += bootInventoryTreeWord(2)
  }
  emit(root)
  body += bootInventoryTreeWord(9)
  let reserve = 40, structure = reserve + 16, names = structure + body.count
  var blob = bootInventoryTreeWord(0xd00d_feed) + bootInventoryTreeWord(UInt32(names + strings.count))
    + bootInventoryTreeWord(UInt32(structure))
  blob += bootInventoryTreeWord(UInt32(names)) + bootInventoryTreeWord(UInt32(reserve))
    + bootInventoryTreeWord(17) + bootInventoryTreeWord(16) + bootInventoryTreeWord(0)
  blob += bootInventoryTreeWord(UInt32(strings.count)) + bootInventoryTreeWord(UInt32(body.count))
  blob += Array(repeating: 0, count: 16) + body + strings
  return blob
}

func bootInventoryCPU(
  _ id: UInt32, enableMethod: String? = nil, extensions: [String]? = nil,
  status: String? = nil, regBytes: [UInt8]? = nil
) -> BootInventoryTreeNode {
  var node = BootInventoryTreeNode(name: "cpu@\(id)")
  node.properties.append(("device_type", bootInventoryTreeText("cpu")))
  node.properties.append(("reg", regBytes ?? bootInventoryTreeWord(id)))
  if let enableMethod { node.properties.append(("enable-method", bootInventoryTreeText(enableMethod))) }
  if let extensions {
    node.properties.append(("riscv,isa-extensions", bootInventoryTreeList(extensions)))
  }
  if let status { node.properties.append(("status", bootInventoryTreeText(status))) }
  return node
}

func bootInventoryMachine(
  cpus: [BootInventoryTreeNode], timebaseFrequency: UInt32? = nil
) -> [UInt8] {
  var parent = BootInventoryTreeNode(name: "cpus")
  parent.properties = [
    ("#address-cells", bootInventoryTreeWord(1)),
    ("#size-cells", bootInventoryTreeWord(0)),
  ]
  if let timebaseFrequency {
    parent.properties.append(("timebase-frequency", bootInventoryTreeWord(timebaseFrequency)))
  }
  parent.children = cpus
  var root = BootInventoryTreeNode(name: "")
  root.children = [parent]
  return bootInventoryFlatten(root)
}
