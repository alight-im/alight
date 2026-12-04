import KCore
import TarwinBoot

// The framebuffer description of the boot information block (Tarwin.md
// section 6.6, Appendix A.1 offset 56; decision BO-082): a linear aperture of
// 32-bit pixels firmware or the boot chain left configured, for the early
// console of a debug image and the boot splash. A base of zero means none.
// The stride counts pixels; the format is 0 when a pixel's low byte is red
// and 1 when it is blue, the byte above is green in both, and the top byte
// is not shown.

/// The block's pixel format for 32-bit pixels whose channels are the given
/// bit masks of a little-endian word, or nil when the masks are not one of
/// the two layouts the block can state.
public func linearPixelFormat(red: UInt32, green: UInt32, blue: UInt32) -> UInt32? {
  guard green == 0xff00 else { return nil }
  if red == 0xff, blue == 0xff_0000 { return 0 }
  if red == 0xff_0000, blue == 0xff { return 1 }
  return nil
}

/// The block's pixel format for a mode of the UEFI graphics output protocol:
/// its two linear formats as they are numbered, and a bit-mask format whose
/// masks are one of those two layouts. A mode without a linear aperture
/// (`PixelBltOnly`) or with other masks has none.
public func graphicsOutputPixelFormat(
  _ format: UInt32, red: UInt32, green: UInt32, blue: UInt32
) -> UInt32? {
  switch format {
  case 0, 1: return format
  case 2: return linearPixelFormat(red: red, green: green, blue: blue)
  default: return nil
  }
}

/// A framebuffer a SoC boot chain left configured.
public struct SoCFramebuffer {
  public let base: UInt64
  public let mode: DisplayMode
  /// The aperture as the chain declared it; at least `mode.byteCount` bytes.
  public let aperture: SoCMemorySpan
}

/// Find the framebuffer a device tree declares: the first node, in tree
/// order, that is a child of the root or of `/chosen`, has
/// `simple-framebuffer` in its `compatible` list, is not disabled, and
/// describes an aperture the block can state. Nil when there is none or the
/// tree is damaged.
///
/// A usable node has `reg` (the first entry is the aperture, in the address
/// and size cells of its parent, one or two each; a parent other than the
/// root must map its children one to one with an empty `ranges`), `width`
/// and `height` in pixels, `stride` in bytes (a whole number of 32-bit
/// pixels, at least the width) and `format`, one of `a8r8g8b8`, `x8r8g8b8`
/// (blue in the low byte) and `a8b8g8r8`, `x8b8g8r8` (red in the low byte).
/// The aperture must be 4-byte aligned, not at address zero, and hold
/// `stride * height` bytes.
public func socFramebuffer<S: ByteSource>(_ tree: S) -> SoCFramebuffer? {
  var cursor = openTree(tree)
  // Cells of the root and of /chosen (DTSpec defaults: 2 and 1).
  var rootAddress: UInt64 = 2, rootSize: UInt64 = 1
  var chosenAddress: UInt64 = 2, chosenSize: UInt64 = 1
  var inChosen = false, chosenMapsOneToOne = false
  // Depth of the node being considered, or 0.
  var candidate: UInt64 = 0
  var matches = false, enabled = true
  var regAt: UInt64 = 0, regLength: UInt64 = 0, hasReg = false
  var width: UInt64?, height: UInt64?, stride: UInt64?
  var format: UInt32?
  var addressCells: UInt64 = 0, sizeCells: UInt64 = 0, translated = false
  var found: SoCFramebuffer?
  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return nil }
    if item.token == 1 {
      if cursor.depth == 2 {
        inChosen = treeName(tree, at: item.nameAt, length: item.nameLength, "chosen")
        chosenAddress = 2
        chosenSize = 1
        chosenMapsOneToOne = false
      }
      if cursor.depth == 2 || (cursor.depth == 3 && inChosen) {
        candidate = cursor.depth
        matches = false
        enabled = true
        hasReg = false
        width = nil
        height = nil
        stride = nil
        format = nil
        addressCells = cursor.depth == 2 ? rootAddress : chosenAddress
        sizeCells = cursor.depth == 2 ? rootSize : chosenSize
        translated = cursor.depth == 2 || chosenMapsOneToOne
      }
    }
    if item.token == 2 {
      // The node that ended was one deeper than the cursor now is.
      if candidate == cursor.depth + 1 {
        candidate = 0
        if found == nil, matches, enabled, translated, hasReg,
          let width, let height, let stride, let format,
          (1...2).contains(addressCells), (1...2).contains(sizeCells),
          regLength >= (addressCells + sizeCells) * 4, stride & 3 == 0
        {
          let base = treeBig(tree, at: regAt, bytes: addressCells * 4)
          let length = treeBig(tree, at: regAt + addressCells * 4, bytes: sizeCells * 4)
          if base != 0, base & 3 == 0, validExtent(base, length: length),
            let mode = DisplayMode(
              width: UInt32(width), height: UInt32(height), stride: UInt32(stride / 4),
              format: format, capacity: length)
          {
            found = SoCFramebuffer(
              base: base, mode: mode, aperture: SoCMemorySpan(base: base, length: length))
          }
        }
      }
      if cursor.depth == 1 { inChosen = false }
    }
    guard item.token == 3 else { continue }
    func name(_ key: StaticString) -> Bool {
      treeName(tree, at: item.nameAt, length: item.nameLength, key)
    }
    func cell() -> UInt64? {
      item.valueLength == 4 ? treeBig(tree, at: item.valueAt, bytes: 4) : nil
    }
    func text(_ key: StaticString) -> Bool {
      item.valueLength == UInt64(key.utf8CodeUnitCount) + 1
        && treeName(tree, at: item.valueAt, length: item.valueLength - 1, key)
        && tree.byteAt(item.valueAt + item.valueLength - 1) == 0
    }
    if cursor.depth == 1 {
      if name("#address-cells"), let value = cell() { rootAddress = value }
      if name("#size-cells"), let value = cell() { rootSize = value }
      continue
    }
    if cursor.depth == 2, inChosen {
      if name("#address-cells"), let value = cell() { chosenAddress = value }
      if name("#size-cells"), let value = cell() { chosenSize = value }
      if name("ranges") { chosenMapsOneToOne = item.valueLength == 0 }
    }
    guard candidate != 0, cursor.depth == candidate else { continue }
    if name("compatible") {
      let limit = item.valueAt + item.valueLength
      var position = item.valueAt
      while position < limit {
        var end = position
        while end < limit, tree.byteAt(end) != 0 { end += 1 }
        guard end < limit else { return nil }
        if treeName(tree, at: position, length: end - position, "simple-framebuffer") {
          matches = true
        }
        position = end + 1
      }
    } else if name("status") {
      enabled = text("okay") || text("ok")
    } else if name("reg") {
      hasReg = true
      regAt = item.valueAt
      regLength = item.valueLength
    } else if name("width") {
      width = cell()
    } else if name("height") {
      height = cell()
    } else if name("stride") {
      stride = cell()
    } else if name("format") {
      if text("a8r8g8b8") || text("x8r8g8b8") {
        format = 1
      } else if text("a8b8g8r8") || text("x8b8g8r8") {
        format = 0
      } else {
        format = nil
      }
    }
  }
  return found
}

/// Whether the kernel's memory map keeps `aperture` out of usable memory:
/// every byte of it that lies in a memory bank lies in a reservation.
/// `banks` and `reservations` are the normalized inventory of
/// `discoverSoCMemoryInventory` (sorted, merged, reservations in whole
/// pages), so a covered stretch is covered by one reservation.
public func socFramebufferIsKeptFromMemory(
  _ aperture: SoCMemorySpan,
  banks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>
) -> Bool {
  guard aperture.length > 0, validExtent(aperture.base, length: aperture.length) else {
    return false
  }
  let end = aperture.base + aperture.length
  for bank in banks {
    let low = max(aperture.base, bank.base)
    let high = min(end, bank.base + bank.length)
    guard low < high else { continue }
    var covered = false
    for reservation in reservations
    where reservation.base <= low && high - reservation.base <= reservation.length {
      covered = true
    }
    if !covered { return false }
  }
  return true
}
