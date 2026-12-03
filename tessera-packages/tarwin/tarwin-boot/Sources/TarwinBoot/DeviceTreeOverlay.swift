import KCore

// Device-tree overlays (Tarwin.md section 6.3: "the device-tree overlays for
// the platform, if any"; decision BO-070). An overlay is a flattened tree
// whose fragments name a node of the platform's tree and carry what to merge
// into it, in the format `dtc -@` writes: `__fixups__`, `__local_fixups__`
// and `__symbols__` describe its references.
//
// The platform's tree is copied into loader memory with room to grow
// (`openDeviceTree`) and each overlay is merged into that copy
// (`applyDeviceTreeOverlay`). Every structure is validated before it is
// walked, so a walk never leaves its blob.

private let beginNode = 1
private let endNode = 2
private let property = 3
private let nop = 4
private let end = 9
private let treeMagic = 0xd00d_feed
private let noPhandle = 0xffff_ffff
/// Deepest node nesting accepted; the walks keep one offset per level.
private let depthLimit = 64

private func align4(_ value: Int) -> Int { (value + 3) & ~3 }

/// A byte string inside some blob.
private struct Name {
  let start: UnsafeRawPointer
  let count: Int
  func equals(_ other: Name) -> Bool {
    guard count == other.count else { return false }
    for index in 0..<count
    where start.load(fromByteOffset: index, as: UInt8.self)
      != other.start.load(fromByteOffset: index, as: UInt8.self)
    { return false }
    return true
  }
  func equals(_ text: StaticString) -> Bool {
    equals(Name(start: UnsafeRawPointer(text.utf8Start), count: text.utf8CodeUnitCount))
  }
  /// Position of the first `byte`, if any.
  func firstIndex(of byte: UInt8) -> Int? {
    for index in 0..<count where start.load(fromByteOffset: index, as: UInt8.self) == byte {
      return index
    }
    return nil
  }
  func dropping(_ prefix: Int) -> Name { Name(start: start + prefix, count: count - prefix) }
  func prefix(_ length: Int) -> Name { Name(start: start, count: length) }
}

/// One flattened tree in memory. `capacity` bounds what may be written.
private struct Tree {
  let base: UnsafeMutableRawPointer
  let capacity: Int

  func word(_ offset: Int) -> Int {
    Int(UInt32(bigEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
  }
  func setWord(_ offset: Int, _ value: Int) {
    var big = UInt32(truncatingIfNeeded: value).bigEndian
    withUnsafeBytes(of: &big) { (base + offset).copyMemory(from: $0.baseAddress!, byteCount: 4) }
  }
  var total: Int { word(4) }
  var structure: Int { word(8) }
  var strings: Int { word(12) }
  var reservations: Int { word(16) }
  var stringsSize: Int { word(32) }
  var structureSize: Int { word(36) }
  var root: Int { structure }

  /// Length of the NUL-terminated string at `offset`, looking no further
  /// than `limit`; nil when it does not end there.
  func stringLength(_ offset: Int, limit: Int) -> Int? {
    var index = offset
    while index < limit {
      if base.load(fromByteOffset: index, as: UInt8.self) == 0 { return index - offset }
      index += 1
    }
    return nil
  }

  /// Whether the blob of at most `limit` bytes is a well-formed version 17
  /// tree: header, reservation block, every token of the structure block,
  /// every name. Properties come before child nodes, as the format asks.
  func valid(limit: Int) -> Bool {
    guard limit >= 40, limit <= capacity, word(0) == treeMagic else { return false }
    let total = self.total
    guard total >= 40, total <= limit, word(20) >= 17, word(24) <= 17 else { return false }
    let structure = self.structure
    let size = structureSize
    let strings = self.strings
    let stringsSize = self.stringsSize
    let reservations = self.reservations
    guard structure >= 40, structure & 3 == 0, size & 3 == 0, size >= 16,
      structure <= total, size <= total - structure,
      strings >= 40, strings <= total, stringsSize <= total - strings,
      reservations >= 40, reservations & 7 == 0
    else { return false }
    var entry = reservations
    while true {
      guard entry <= total - 16 else { return false }
      if word(entry) == 0, word(entry + 4) == 0, word(entry + 8) == 0, word(entry + 12) == 0 {
        break
      }
      entry += 16
    }

    let limit = structure + size
    var offset = structure
    var depth = 0
    var sawChild: UInt64 = 0
    var closed = false
    while true {
      guard offset <= limit - 4 else { return false }
      let token = word(offset)
      switch token {
      case beginNode:
        guard !closed, depth < depthLimit,
          let length = stringLength(offset + 4, limit: limit),
          depth > 0 || length == 0
        else { return false }
        if depth > 0 {
          guard length > 0 else { return false }
          sawChild |= 1 << UInt64(depth - 1)
        }
        sawChild &= ~(1 << UInt64(depth))
        depth += 1
        offset = align4(offset + 4 + length + 1)
      case endNode:
        guard depth > 0 else { return false }
        depth -= 1
        if depth == 0 { closed = true }
        offset += 4
      case property:
        guard depth > 0, sawChild & (1 << UInt64(depth - 1)) == 0, offset <= limit - 12
        else { return false }
        let length = word(offset + 4)
        let name = word(offset + 8)
        guard length <= limit - offset - 12, name < stringsSize,
          let nameLength = stringLength(strings + name, limit: strings + stringsSize),
          nameLength > 0
        else { return false }
        offset = align4(offset + 12 + length)
      case nop:
        offset += 4
      case end:
        return closed && offset + 4 == limit
      default:
        return false
      }
    }
  }

  // Walks. The tree is valid, so every token and name is in bounds.

  func nodeName(_ node: Int) -> Name {
    Name(
      start: UnsafeRawPointer(base + node + 4),
      count: stringLength(node + 4, limit: structure + structureSize) ?? 0)
  }
  /// The offset just past the node's name: its first property or child.
  func body(_ node: Int) -> Int { align4(node + 4 + nodeName(node).count + 1) }
  func propertyName(_ at: Int) -> Name {
    let offset = strings + word(at + 8)
    return Name(
      start: UnsafeRawPointer(base + offset),
      count: stringLength(offset, limit: strings + stringsSize) ?? 0)
  }
  func propertyValue(_ at: Int) -> Name {
    Name(start: UnsafeRawPointer(base + at + 12), count: word(at + 4))
  }
  func afterProperty(_ at: Int) -> Int { align4(at + 12 + word(at + 4)) }

  /// The offset just past the node that begins at `node`.
  func afterNode(_ node: Int) -> Int {
    var offset = body(node)
    var depth = 1
    while true {
      switch word(offset) {
      case beginNode:
        depth += 1
        offset = body(offset)
      case endNode:
        depth -= 1
        offset += 4
        if depth == 0 { return offset }
      case property: offset = afterProperty(offset)
      default: offset += 4
      }
    }
  }

  /// The node's property called `name`.
  func findProperty(_ node: Int, _ name: Name) -> Int? {
    var offset = body(node)
    while true {
      switch word(offset) {
      case property:
        if propertyName(offset).equals(name) { return offset }
        offset = afterProperty(offset)
      case nop: offset += 4
      default: return nil
      }
    }
  }
  func findProperty(_ node: Int, _ name: StaticString) -> Int? {
    findProperty(
      node, Name(start: UnsafeRawPointer(name.utf8Start), count: name.utf8CodeUnitCount))
  }

  /// Where the node's children start: past its properties.
  func firstChild(_ node: Int) -> Int {
    var offset = body(node)
    while true {
      switch word(offset) {
      case property: offset = afterProperty(offset)
      case nop: offset += 4
      default: return offset
      }
    }
  }

  /// The node's child called `name`. A name without a unit address also
  /// finds the first child that has one, as device-tree paths allow.
  func findChild(_ node: Int, _ name: Name) -> Int? {
    var offset = firstChild(node)
    let unitless = name.firstIndex(of: 0x40) == nil
    while true {
      switch word(offset) {
      case beginNode:
        let candidate = nodeName(offset)
        if candidate.equals(name) { return offset }
        if unitless, candidate.count > name.count,
          candidate.start.load(fromByteOffset: name.count, as: UInt8.self) == 0x40,
          candidate.prefix(name.count).equals(name)
        {
          return offset
        }
        offset = afterNode(offset)
      case nop: offset += 4
      default: return nil
      }
    }
  }
  func findChild(_ node: Int, _ name: StaticString) -> Int? {
    findChild(node, Name(start: UnsafeRawPointer(name.utf8Start), count: name.utf8CodeUnitCount))
  }

  /// The node an absolute path names. Aliases are not paths.
  func node(atPath path: Name) -> Int? {
    guard path.count > 0, path.start.load(as: UInt8.self) == 0x2f else { return nil }
    var rest = path.dropping(1)
    var node = root
    while rest.count > 0 {
      let length = rest.firstIndex(of: 0x2f) ?? rest.count
      if length > 0 {
        guard let child = findChild(node, rest.prefix(length)) else { return nil }
        node = child
      }
      rest = rest.dropping(min(length + 1, rest.count))
    }
    return node
  }

  private func isPhandle(_ at: Int) -> Bool {
    guard word(at + 4) == 4 else { return false }
    let name = propertyName(at)
    return name.equals("phandle") || name.equals("linux,phandle")
  }

  /// The node's phandle; nil when it has none.
  func phandle(of node: Int) -> Int? {
    var offset = body(node)
    while true {
      switch word(offset) {
      case property:
        if isPhandle(offset) {
          let value = word(offset + 12)
          return value == 0 || value == noPhandle ? nil : value
        }
        offset = afterProperty(offset)
      case nop: offset += 4
      default: return nil
      }
    }
  }

  /// One pass over every node. `phandle` set: the node carrying it.
  /// Otherwise: the largest phandle in the tree (zero when there is none).
  private func scanPhandles(find wanted: Int?) -> Int? {
    var offset = root
    var depth = 0
    var largest = 0
    var nodes = InlineArray<65, Int>(repeating: 0)
    while true {
      switch word(offset) {
      case beginNode:
        depth += 1
        nodes[depth] = offset
        offset = body(offset)
      case endNode:
        depth -= 1
        offset += 4
      case property:
        if isPhandle(offset) {
          let value = word(offset + 12)
          if let wanted, value == wanted { return nodes[depth] }
          if value != noPhandle, value > largest { largest = value }
        }
        offset = afterProperty(offset)
      case nop: offset += 4
      default: return wanted == nil ? largest : nil
      }
    }
  }
  func node(withPhandle phandle: Int) -> Int? {
    phandle == 0 || phandle == noPhandle ? nil : scanPhandles(find: phandle)
  }
  var largestPhandle: Int { scanPhandles(find: nil) ?? 0 }

  /// Write the absolute path of `node` (no terminator) into `buffer` and
  /// return its length; nil when it does not fit. The root is the empty
  /// path, so a child's path is this path, "/", and its name.
  func path(of node: Int, into buffer: UnsafeMutableRawBufferPointer) -> Int? {
    var offset = root
    var depth = 0
    var nodes = InlineArray<65, Int>(repeating: 0)
    while true {
      switch word(offset) {
      case beginNode:
        depth += 1
        nodes[depth] = offset
        if offset == node {
          var length = 0
          if depth >= 2 {
            for level in 2...depth {
              let name = nodeName(nodes[level])
              guard length + 1 + name.count <= buffer.count else { return nil }
              buffer[length] = 0x2f
              (buffer.baseAddress! + length + 1).copyMemory(from: name.start, byteCount: name.count)
              length += 1 + name.count
            }
          }
          return length
        }
        offset = body(offset)
      case endNode:
        depth -= 1
        offset += 4
      case property: offset = afterProperty(offset)
      case nop: offset += 4
      default: return nil
      }
    }
  }

  /// The child of the root that `node` is or lies under; nil for the root
  /// itself.
  func topLevelAncestor(of node: Int) -> Int? {
    var child = firstChild(root)
    while true {
      switch word(child) {
      case beginNode:
        let next = afterNode(child)
        if node >= child, node < next { return child }
        child = next
      case nop: child += 4
      default: return nil
      }
    }
  }

  // Edits. They need the layout `openDeviceTree` leaves: structure block,
  // then strings block, then nothing.

  /// Replace `old` bytes at `at` in the structure block by `new` bytes of
  /// room, moving everything behind.
  func resize(at: Int, old: Int, new: Int) -> Bool {
    let total = self.total
    guard new <= old || new - old <= capacity - total else { return false }
    (base + at + new).copyMemory(from: base + at + old, byteCount: total - at - old)
    setWord(36, structureSize + new - old)
    setWord(12, strings + new - old)
    setWord(4, total + new - old)
    return true
  }

  /// The offset of `name` in the strings block, adding it when new.
  func stringOffset(_ name: Name) -> Int? {
    let strings = self.strings
    let size = stringsSize
    var offset = 0
    while offset < size {
      let length = stringLength(strings + offset, limit: strings + size) ?? (size - offset)
      if Name(start: UnsafeRawPointer(base + strings + offset), count: length).equals(name) {
        return offset
      }
      offset += length + 1
    }
    let total = self.total
    guard name.count + 1 <= capacity - total, strings + size == total else { return nil }
    (base + total).copyMemory(from: name.start, byteCount: name.count)
    base.storeBytes(of: 0, toByteOffset: total + name.count, as: UInt8.self)
    setWord(32, size + name.count + 1)
    setWord(4, total + name.count + 1)
    return size
  }

  private func fill(_ at: Int, _ value: Name) {
    (base + at).copyMemory(from: value.start, byteCount: value.count)
    for index in value.count..<align4(value.count) {
      base.storeBytes(of: 0, toByteOffset: at + index, as: UInt8.self)
    }
  }

  /// Give the node the property `name` with `value`, replacing one it has.
  func setProperty(_ node: Int, _ name: Name, _ value: Name) -> Bool {
    if let at = findProperty(node, name) {
      guard resize(at: at + 12, old: align4(word(at + 4)), new: align4(value.count)) else {
        return false
      }
      setWord(at + 4, value.count)
      fill(at + 12, value)
      return true
    }
    guard name.count > 0, let string = stringOffset(name) else { return false }
    let at = body(node)
    guard resize(at: at, old: 0, new: 12 + align4(value.count)) else { return false }
    setWord(at, property)
    setWord(at + 4, value.count)
    setWord(at + 8, string)
    fill(at + 12, value)
    return true
  }

  /// Add an empty child called `name` and return it.
  func addChild(_ node: Int, _ name: Name) -> Int? {
    guard name.count > 0 else { return nil }
    let at = firstChild(node)
    let size = 4 + align4(name.count + 1) + 4
    guard resize(at: at, old: 0, new: size) else { return nil }
    setWord(at, beginNode)
    for index in name.count..<(size - 8) {
      base.storeBytes(of: 0, toByteOffset: at + 4 + index, as: UInt8.self)
    }
    (base + at + 4).copyMemory(from: name.start, byteCount: name.count)
    setWord(at + size - 4, endNode)
    return at
  }
}

/// The exact byte count of the flattened tree at the start of `blob`, when
/// `blob` holds a well-formed one.
@unsafe public func deviceTreeByteCount(_ blob: UnsafeRawBufferPointer) -> Int? {
  guard let base = blob.baseAddress else { return nil }
  let tree = Tree(base: UnsafeMutableRawPointer(mutating: base), capacity: blob.count)
  return tree.valid(limit: blob.count) ? tree.total : nil
}

/// The value of property `name` of the node at the absolute `path` in the
/// flattened tree at the start of `blob`; nil when the tree is malformed or
/// has no such node or property.
@unsafe public func deviceTreeProperty(
  _ blob: UnsafeRawBufferPointer, path: StaticString, name: StaticString
) -> UnsafeRawBufferPointer? {
  guard let base = blob.baseAddress else { return nil }
  let tree = Tree(base: UnsafeMutableRawPointer(mutating: base), capacity: blob.count)
  guard tree.valid(limit: blob.count),
    let node = tree.node(
      atPath: Name(start: UnsafeRawPointer(path.utf8Start), count: path.utf8CodeUnitCount)),
    let at = tree.findProperty(node, name)
  else { return nil }
  let value = tree.propertyValue(at)
  return UnsafeRawBufferPointer(start: value.start, count: value.count)
}

/// Copy the flattened tree `source` into `storage` in the layout overlays
/// are merged into (header, reservations, structure, strings) and return
/// its byte count. The rest of `storage` is the room it can grow into. Nil
/// when `source` is not a well-formed tree or does not fit.
@unsafe public func openDeviceTree(
  _ source: UnsafeRawBufferPointer, into storage: UnsafeMutableRawBufferPointer
) -> Int? {
  guard let from = source.baseAddress, let to = storage.baseAddress else { return nil }
  let old = Tree(base: UnsafeMutableRawPointer(mutating: from), capacity: source.count)
  guard old.valid(limit: source.count) else { return nil }
  var reservationBytes = 16
  while old.word(old.reservations + reservationBytes - 16) != 0
    || old.word(old.reservations + reservationBytes - 12) != 0
    || old.word(old.reservations + reservationBytes - 8) != 0
    || old.word(old.reservations + reservationBytes - 4) != 0
  { reservationBytes += 16 }
  let structure = 40 + reservationBytes
  let strings = structure + old.structureSize
  let total = strings + old.stringsSize
  guard total <= storage.count,
    from + source.count <= UnsafeRawPointer(to) || UnsafeRawPointer(to) + storage.count <= from
  else { return nil }
  let new = Tree(base: to, capacity: storage.count)
  to.copyMemory(from: from, byteCount: 40)
  (to + 40).copyMemory(from: from + old.reservations, byteCount: reservationBytes)
  (to + structure).copyMemory(from: from + old.structure, byteCount: old.structureSize)
  (to + strings).copyMemory(from: from + old.strings, byteCount: old.stringsSize)
  new.setWord(4, total)
  new.setWord(8, structure)
  new.setWord(12, strings)
  new.setWord(16, 40)
  new.setWord(20, 17)
  new.setWord(24, 16)
  return total
}

/// Why an overlay was not merged.
public enum DeviceTreeOverlayRefusal: Equatable, Sendable {
  /// The tree is not one `openDeviceTree` wrote, or the overlay is not a
  /// well-formed flattened tree.
  case malformed
  /// The scratch memory cannot hold the overlay and a path.
  case scratchTooSmall
  /// A phandle would leave the 32-bit range.
  case phandleRange
  /// A fixup names a property, node or location the overlay does not have.
  case fixupInvalid
  /// The overlay refers to a label the tree does not define, or to a node
  /// of the tree without a phandle.
  case symbolUnknown
  /// A fragment names no node of the tree.
  case targetMissing
  /// A fragment would change a node tarboot has already acted on.
  case targetProtected
  /// The merged tree does not fit its storage.
  case noRoom
}

/// The nodes under the root an overlay may not touch: tarboot has admitted
/// the processors and built the kernel's memory map from them, and `/chosen`
/// carries what the boot chain handed over.
private func protected(_ name: Name) -> Bool {
  let bare = name.prefix(name.firstIndex(of: 0x40) ?? name.count)
  return bare.equals("cpus") || bare.equals("memory") || bare.equals("reserved-memory")
    || bare.equals("chosen")
}

private func adjustLocalPhandles(_ overlay: Tree, by delta: Int) -> DeviceTreeOverlayRefusal? {
  var offset = overlay.root
  while true {
    switch overlay.word(offset) {
    case beginNode: offset = overlay.body(offset)
    case property:
      if overlay.word(offset + 4) == 4 {
        let name = overlay.propertyName(offset)
        if name.equals("phandle") || name.equals("linux,phandle") {
          let value = overlay.word(offset + 12)
          guard value != 0, value != noPhandle, value < noPhandle - delta else {
            return .phandleRange
          }
          overlay.setWord(offset + 12, value + delta)
        }
      }
      offset = overlay.afterProperty(offset)
    case end: return nil
    default: offset += 4
    }
  }
}

/// `__local_fixups__` mirrors the overlay: each of its properties lists the
/// offsets, in the property of the same name of the mirrored node, of a
/// reference to a phandle of the overlay itself.
private func adjustLocalReferences(_ overlay: Tree, by delta: Int) -> DeviceTreeOverlayRefusal? {
  guard let fixups = overlay.findChild(overlay.root, "__local_fixups__") else { return nil }
  var mirrored = InlineArray<65, Int>(repeating: 0)
  mirrored[0] = overlay.root
  var depth = 0
  var offset = overlay.body(fixups)
  while true {
    switch overlay.word(offset) {
    case property:
      let list = overlay.propertyValue(offset)
      guard list.count & 3 == 0,
        let target = overlay.findProperty(mirrored[depth], overlay.propertyName(offset))
      else { return .fixupInvalid }
      let length = overlay.word(target + 4)
      for index in 0..<(list.count / 4) {
        let position = overlay.word(offset + 12 + index * 4)
        guard length >= 4, position <= length - 4 else { return .fixupInvalid }
        let value = overlay.word(target + 12 + position)
        guard value < noPhandle - delta else { return .phandleRange }
        overlay.setWord(target + 12 + position, value + delta)
      }
      offset = overlay.afterProperty(offset)
    case beginNode:
      guard let child = exactChild(overlay, mirrored[depth], overlay.nodeName(offset))
      else { return .fixupInvalid }
      depth += 1
      mirrored[depth] = child
      offset = overlay.body(offset)
    case endNode:
      if depth == 0 { return nil }
      depth -= 1
      offset += 4
    default: offset += 4
    }
  }
}

private func exactChild(_ tree: Tree, _ node: Int, _ name: Name) -> Int? {
  guard let child = tree.findChild(node, name), tree.nodeName(child).equals(name) else {
    return nil
  }
  return child
}

/// A property value that is one NUL-terminated string, without the NUL.
private func string(_ value: Name) -> Name? {
  guard value.count >= 2, value.firstIndex(of: 0) == value.count - 1 else { return nil }
  return value.prefix(value.count - 1)
}

private func decimal(_ text: Name) -> Int? {
  guard text.count > 0, text.count <= 9 else { return nil }
  var value = 0
  for index in 0..<text.count {
    let digit = text.start.load(fromByteOffset: index, as: UInt8.self)
    guard digit >= 0x30, digit <= 0x39 else { return nil }
    value = value * 10 + Int(digit - 0x30)
  }
  return value
}

/// `__fixups__`: each property is a label of the tree, and its value lists,
/// as "path:property:offset" strings, where the overlay refers to it.
private func resolveSymbols(_ overlay: Tree, in tree: Tree) -> DeviceTreeOverlayRefusal? {
  guard let fixups = overlay.findChild(overlay.root, "__fixups__") else { return nil }
  var offset = overlay.body(fixups)
  while true {
    switch overlay.word(offset) {
    case property:
      guard let symbols = tree.findChild(tree.root, "__symbols__"),
        let symbol = tree.findProperty(symbols, overlay.propertyName(offset)),
        let path = string(tree.propertyValue(symbol)),
        let labelled = tree.node(atPath: path),
        let phandle = tree.phandle(of: labelled)
      else { return .symbolUnknown }
      var rest = overlay.propertyValue(offset)
      guard rest.count > 0 else { return .fixupInvalid }
      while rest.count > 0 {
        guard let length = rest.firstIndex(of: 0) else { return .fixupInvalid }
        let entry = rest.prefix(length)
        rest = rest.dropping(length + 1)
        guard let first = entry.firstIndex(of: 0x3a) else { return .fixupInvalid }
        let tail = entry.dropping(first + 1)
        guard let second = tail.firstIndex(of: 0x3a),
          let position = decimal(tail.dropping(second + 1)),
          let node = overlay.node(atPath: entry.prefix(first)),
          let target = overlay.findProperty(node, tail.prefix(second)),
          overlay.word(target + 4) >= 4, position <= overlay.word(target + 4) - 4
        else { return .fixupInvalid }
        overlay.setWord(target + 12 + position, phandle)
      }
      offset = overlay.afterProperty(offset)
    case nop: offset += 4
    default: return nil
    }
  }
}

/// The node of `tree` a fragment of the overlay names.
private func target(of fragment: Int, _ overlay: Tree, in tree: Tree) -> Int? {
  if let byHandle = overlay.findProperty(fragment, "target") {
    guard overlay.word(byHandle + 4) == 4 else { return nil }
    return tree.node(withPhandle: overlay.word(byHandle + 12))
  }
  guard let byPath = overlay.findProperty(fragment, "target-path"),
    let path = string(overlay.propertyValue(byPath))
  else { return nil }
  return tree.node(atPath: path)
}

/// Merge the content of the overlay node `source` into the tree node
/// `destination`: its properties replace or join the node's, its children
/// merge into children of the same name or are added.
private func merge(_ overlay: Tree, _ source: Int, into tree: Tree, _ destination: Int)
  -> DeviceTreeOverlayRefusal?
{
  let atRoot = destination == tree.root
  if !atRoot {
    guard let ancestor = tree.topLevelAncestor(of: destination),
      !protected(tree.nodeName(ancestor))
    else { return .targetProtected }
  }
  var nodes = InlineArray<65, Int>(repeating: 0)
  nodes[0] = destination
  var depth = 0
  var offset = overlay.body(source)
  while true {
    switch overlay.word(offset) {
    case property:
      guard
        tree.setProperty(
          nodes[depth], overlay.propertyName(offset), overlay.propertyValue(offset))
      else { return .noRoom }
      offset = overlay.afterProperty(offset)
    case beginNode:
      let name = overlay.nodeName(offset)
      if atRoot, depth == 0, protected(name) { return .targetProtected }
      guard depth < depthLimit - 1 else { return .malformed }
      if let child = tree.findChild(nodes[depth], name) {
        if atRoot, depth == 0, protected(tree.nodeName(child)) { return .targetProtected }
        nodes[depth + 1] = child
      } else {
        guard let child = tree.addChild(nodes[depth], name) else { return .noRoom }
        nodes[depth + 1] = child
      }
      depth += 1
      offset = overlay.body(offset)
    case endNode:
      if depth == 0 { return nil }
      depth -= 1
      offset += 4
    default: offset += 4
    }
  }
}

private func mergeFragments(_ overlay: Tree, into tree: Tree) -> DeviceTreeOverlayRefusal? {
  var fragment = overlay.firstChild(overlay.root)
  while true {
    switch overlay.word(fragment) {
    case beginNode:
      if let content = exactChild(
        overlay, fragment,
        Name(start: UnsafeRawPointer(("__overlay__" as StaticString).utf8Start), count: 11))
      {
        guard let destination = target(of: fragment, overlay, in: tree) else {
          return .targetMissing
        }
        if let refusal = merge(overlay, content, into: tree, destination) { return refusal }
      }
      fragment = overlay.afterNode(fragment)
    case nop: fragment += 4
    default: return nil
    }
  }
}

/// The overlay's own labels join the tree's `__symbols__`, each with the
/// path its node has after the merge, so a later overlay can refer to them.
private func mergeSymbols(
  _ overlay: Tree, into tree: Tree, pathScratch: UnsafeMutableRawBufferPointer
) -> DeviceTreeOverlayRefusal? {
  guard let source = overlay.findChild(overlay.root, "__symbols__") else { return nil }
  var offset = overlay.body(source)
  let symbolsName: StaticString = "__symbols__"
  let nodeName = Name(start: UnsafeRawPointer(symbolsName.utf8Start), count: 11)
  while true {
    switch overlay.word(offset) {
    case property:
      // "/fragment/__overlay__/rest": the fragment's target, then the rest.
      guard let path = string(overlay.propertyValue(offset)), path.count > 1,
        path.start.load(as: UInt8.self) == 0x2f
      else { return .fixupInvalid }
      let afterSlash = path.dropping(1)
      guard let fragmentLength = afterSlash.firstIndex(of: 0x2f) else { return .fixupInvalid }
      let afterFragment = afterSlash.dropping(fragmentLength + 1)
      let contentLength = afterFragment.firstIndex(of: 0x2f) ?? afterFragment.count
      guard afterFragment.prefix(contentLength).equals("__overlay__"),
        let fragment = exactChild(overlay, overlay.root, afterSlash.prefix(fragmentLength))
      else { return .fixupInvalid }
      let rest = afterFragment.dropping(contentLength)
      guard let destination = target(of: fragment, overlay, in: tree) else {
        return .targetMissing
      }
      guard var length = tree.path(of: destination, into: pathScratch),
        rest.count + 2 <= pathScratch.count - length
      else { return .noRoom }
      (pathScratch.baseAddress! + length).copyMemory(from: rest.start, byteCount: rest.count)
      length += rest.count
      if length == 0 {
        pathScratch[0] = 0x2f
        length = 1
      }
      pathScratch[length] = 0
      let symbols: Int
      if let existing = exactChild(tree, tree.root, nodeName) {
        symbols = existing
      } else {
        guard let added = tree.addChild(tree.root, nodeName) else { return .noRoom }
        symbols = added
      }
      guard
        tree.setProperty(
          symbols, overlay.propertyName(offset),
          Name(start: UnsafeRawPointer(pathScratch.baseAddress!), count: length + 1))
      else { return .noRoom }
      offset = overlay.afterProperty(offset)
    case nop: offset += 4
    default: return nil
    }
  }
}

/// Bytes of path scratch `applyDeviceTreeOverlay` needs beyond the overlay.
public let deviceTreeOverlayPathBytes = 4096

/// Merge `overlay` into the tree in `storage`, which `openDeviceTree` wrote
/// (possibly with earlier overlays merged). Returns nil when it is merged;
/// the tree's new byte count is `deviceTreeByteCount`. On a refusal the tree
/// may be partly changed and must not be used.
///
/// `overlay` is not written: it is copied into `scratch`, which holds at
/// least its bytes and `deviceTreeOverlayPathBytes` more, and the copy has
/// its references resolved. Fragments apply in the order they appear. A
/// fragment that changes `/cpus`, `/memory`, `/reserved-memory` or `/chosen`
/// is refused.
@unsafe public func applyDeviceTreeOverlay(
  _ overlay: UnsafeRawBufferPointer, to storage: UnsafeMutableRawBufferPointer,
  scratch: UnsafeMutableRawBufferPointer
) -> DeviceTreeOverlayRefusal? {
  guard let storageBase = storage.baseAddress, let source = overlay.baseAddress,
    let scratchBase = scratch.baseAddress
  else { return .malformed }
  let tree = Tree(base: storageBase, capacity: storage.count)
  guard tree.valid(limit: storage.count), tree.reservations == 40,
    tree.strings == tree.structure + tree.structureSize,
    tree.total == tree.strings + tree.stringsSize
  else { return .malformed }
  guard overlay.count <= scratch.count, scratch.count - overlay.count >= deviceTreeOverlayPathBytes
  else { return .scratchTooSmall }
  scratchBase.copyMemory(from: source, byteCount: overlay.count)
  let copy = Tree(base: scratchBase, capacity: overlay.count)
  guard copy.valid(limit: overlay.count) else { return .malformed }
  let pathScratch = UnsafeMutableRawBufferPointer(
    start: scratchBase + overlay.count, count: deviceTreeOverlayPathBytes)

  let delta = tree.largestPhandle
  guard delta < noPhandle else { return .phandleRange }
  if let refusal = adjustLocalPhandles(copy, by: delta) { return refusal }
  if let refusal = adjustLocalReferences(copy, by: delta) { return refusal }
  if let refusal = resolveSymbols(copy, in: tree) { return refusal }
  if let refusal = mergeFragments(copy, into: tree) { return refusal }
  return mergeSymbols(copy, into: tree, pathScratch: pathScratch)
}
