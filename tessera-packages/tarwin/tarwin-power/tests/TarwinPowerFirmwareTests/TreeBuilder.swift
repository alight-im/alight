import KCore

/// A flattened devicetree (DTSpec v0.4, version 17) written from a node
/// description, for tests: the encoder the decoders are checked against.
struct TreeNode {
  enum Value {
    case empty
    case cells([UInt32])
    case text(String)
    case texts([String])
    case bytes([UInt8])
  }

  var name: String
  var properties: [(String, Value)] = []
  var children: [TreeNode] = []

  init(_ name: String, _ properties: [(String, Value)] = [], _ children: [TreeNode] = []) {
    self.name = name
    self.properties = properties
    self.children = children
  }
}

struct TreeBlob: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func word(_ value: UInt32) -> [UInt8] {
  [UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
}

func flatten(_ root: TreeNode) -> TreeBlob {
  var structure: [UInt8] = []
  var names: [UInt8] = []
  var nameOffsets: [String: UInt32] = [:]
  func pad() { while structure.count % 4 != 0 { structure.append(0) } }
  func emit(_ node: TreeNode, root: Bool) {
    structure += word(1)
    structure += Array((root ? "" : node.name).utf8) + [0]
    pad()
    for (name, value) in node.properties {
      let payload: [UInt8]
      switch value {
      case .empty: payload = []
      case .cells(let cells): payload = cells.flatMap(word)
      case .text(let text): payload = Array(text.utf8) + [0]
      case .texts(let texts): payload = texts.flatMap { Array($0.utf8) + [0] }
      case .bytes(let bytes): payload = bytes
      }
      let offset: UInt32
      if let known = nameOffsets[name] {
        offset = known
      } else {
        offset = UInt32(names.count)
        nameOffsets[name] = offset
        names += Array(name.utf8) + [0]
      }
      structure += word(3) + word(UInt32(payload.count)) + word(offset) + payload
      pad()
    }
    for child in node.children { emit(child, root: false) }
    structure += word(2)
  }
  emit(root, root: true)
  structure += word(9)

  let reserve = 40
  let structureAt = reserve + 16
  let namesAt = structureAt + structure.count
  let total = namesAt + names.count
  var blob: [UInt8] = []
  blob += word(0xd00d_feed) + word(UInt32(total)) + word(UInt32(structureAt))
  blob += word(UInt32(namesAt)) + word(UInt32(reserve)) + word(17) + word(16) + word(0)
  blob += word(UInt32(names.count)) + word(UInt32(structure.count))
  blob += [UInt8](repeating: 0, count: 16)
  blob += structure + names
  return TreeBlob(bytes: blob)
}
