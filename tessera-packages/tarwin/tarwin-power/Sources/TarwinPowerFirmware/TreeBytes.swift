import KCore
import TarwinBoot

// Reading values of a flattened devicetree (DTSpec v0.4) that `openTree` has
// validated. Every location is an offset into the blob; `nextItem` has
// already bounded a property's value inside it.

/// A big-endian cell of a property value.
func treeCell<S: ByteSource>(_ tree: S, at offset: UInt64) -> UInt32 {
  var word: UInt32 = 0
  var index: UInt64 = 0
  while index < 4 {
    word = word << 8 | UInt32(tree.byteAt(offset + index))
    index += 1
  }
  return word
}

/// Whether `length` bytes at `offset` are exactly `text`, optionally followed
/// by the terminating NUL of a devicetree string.
func treeBytesEqual<S: ByteSource>(
  _ tree: S, at offset: UInt64, length: UInt64, _ text: StaticString, terminated: Bool = false
) -> Bool {
  let count = text.utf8CodeUnitCount
  guard length == UInt64(count + (terminated ? 1 : 0)) else { return false }
  for index in 0..<count where tree.byteAt(offset + UInt64(index)) != text.utf8Start[index] {
    return false
  }
  return !terminated || tree.byteAt(offset + UInt64(count)) == 0
}

/// Whether a string-list property holds `text` as one of its strings. Nil
/// when the value is not a list of NUL-terminated strings.
func treeStringList<S: ByteSource>(_ tree: S, _ item: FdtItem, holds text: StaticString) -> Bool? {
  guard item.valueLength != 0 else { return nil }
  let end = item.valueAt + item.valueLength
  guard tree.byteAt(end - 1) == 0 else { return nil }
  var at = item.valueAt
  var found = false
  while at < end {
    var stop = at
    while stop < end && tree.byteAt(stop) != 0 { stop += 1 }
    guard stop < end else { return nil }
    if treeBytesEqual(tree, at: at, length: stop - at, text) { found = true }
    at = stop + 1
  }
  return found
}

/// A `status` value: true for `okay` (and the older `ok`), false otherwise.
func treeStatusIsOkay<S: ByteSource>(_ tree: S, _ item: FdtItem) -> Bool {
  treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "okay", terminated: true)
    || treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "ok", terminated: true)
}

/// A property that is one cell.
func treeOneCell<S: ByteSource>(_ tree: S, _ item: FdtItem) -> UInt32? {
  item.valueLength == 4 ? treeCell(tree, at: item.valueAt) : nil
}
