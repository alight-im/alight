// A flattened device tree written from a description of its nodes, so a
// test can give the driver's reader a tree as firmware would.

public struct SimulatedTreeNode: Sendable {
  public var name: String
  public var properties: [(name: String, value: [UInt8])]
  public var children: [SimulatedTreeNode]

  public init(
    _ name: String, _ properties: [(name: String, value: [UInt8])] = [],
    _ children: [SimulatedTreeNode] = []
  ) {
    self.name = name
    self.properties = properties
    self.children = children
  }

  public static func cells(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xff), UInt8($0 >> 8 & 0xff), UInt8($0 & 0xff)] }
  }
  public static func strings(_ values: [String]) -> [UInt8] {
    values.flatMap { Array($0.utf8) + [0] }
  }

  /// The tree with this node as its root, flattened (version 17).
  public func flattened() -> [UInt8] {
    var structure: [UInt8] = []
    var strings: [UInt8] = []
    var offsets: [String: UInt32] = [:]
    func pad() { while structure.count % 4 != 0 { structure.append(0) } }
    func emit(_ node: SimulatedTreeNode, root: Bool) {
      structure += Self.cells([1])
      structure += root ? [0] : Array(node.name.utf8) + [0]
      pad()
      for property in node.properties {
        let offset: UInt32
        if let known = offsets[property.name] {
          offset = known
        } else {
          offset = UInt32(strings.count)
          offsets[property.name] = offset
          strings += Array(property.name.utf8) + [0]
        }
        structure += Self.cells([3, UInt32(property.value.count), offset])
        structure += property.value
        pad()
      }
      for child in node.children { emit(child, root: false) }
      structure += Self.cells([2])
    }
    emit(self, root: true)
    structure += Self.cells([9])
    let header = 40
    let reservations = 16
    let structOffset = header + reservations
    let stringOffset = structOffset + structure.count
    let total = stringOffset + strings.count
    var out = Self.cells([
      0xd00d_feed, UInt32(total), UInt32(structOffset), UInt32(stringOffset), UInt32(header), 17,
      16, 0, UInt32(strings.count), UInt32(structure.count),
    ])
    out += [UInt8](repeating: 0, count: reservations)
    out += structure
    out += strings
    return out
  }
}
