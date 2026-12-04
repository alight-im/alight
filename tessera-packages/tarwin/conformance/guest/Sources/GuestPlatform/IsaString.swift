// What the firmware's device tree says about the instruction set, for a case
// that runs a kernel routine built on an optional extension. Only rv64 has
// to ask firmware: aarch64 and x64 answer such questions from the processor.

private func treeWord(_ address: UInt) -> UInt32 {
  UInt32(mmioRead8(address)) << 24 | UInt32(mmioRead8(address &+ 1)) << 16
    | UInt32(mmioRead8(address &+ 2)) << 8 | UInt32(mmioRead8(address &+ 3))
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

/// Whether `text`, as one whole underscore-separated extension name, occurs
/// in the `count` bytes at `value`.
private func lists(_ value: UInt, _ count: UInt, _ text: StaticString) -> Bool {
  let length = UInt(text.utf8CodeUnitCount)
  guard length != 0, count >= length else { return false }
  var start: UInt = 0
  while start &+ length <= count {
    var same = start == 0 || mmioRead8(value &+ start &- 1) == 0x5f
    var index: UInt = 0
    while same, index < length {
      if mmioRead8(value &+ start &+ index) != text.utf8Start[Int(index)] { same = false }
      index &+= 1
    }
    if same {
      let after = start &+ length
      if after == count { return true }
      let next = mmioRead8(value &+ after)
      if next == 0 || next == 0x5f { return true }
    }
    start &+= 1
  }
  return false
}

/// True when every processor node's `riscv,isa` string lists the
/// multi-letter extension `name` (lower case, as the binding writes it).
/// False on a machine whose firmware handed over no device tree.
public func guestIsaStringLists(_ name: StaticString) -> Bool {
  let tree = guestDeviceTree
  guard tree != 0, treeWord(tree) == 0xd00d_feed else { return false }
  let structure = tree &+ UInt(treeWord(tree &+ 8))
  let strings = tree &+ UInt(treeWord(tree &+ 12))
  let structureSize = UInt(treeWord(tree &+ 36))
  var cursor = structure
  var found = 0
  while cursor < structure &+ structureSize {
    let token = treeWord(cursor)
    cursor &+= 4
    switch token {
    case 1:
      while mmioRead8(cursor) != 0 { cursor &+= 1 }
      cursor = (cursor &+ 4) & ~3
    case 2, 4: continue
    case 3:
      let length = UInt(treeWord(cursor))
      let label = strings &+ UInt(treeWord(cursor &+ 4))
      let value = cursor &+ 8
      cursor = (value &+ length &+ 3) & ~3
      if named(label, "riscv,isa") {
        guard lists(value, length, name) else { return false }
        found &+= 1
      }
    default: return found != 0
    }
  }
  return found != 0
}
