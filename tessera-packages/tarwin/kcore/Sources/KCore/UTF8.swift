/// Validate UTF-8 without Unicode or runtime allocation. Used for kernel
/// diagnostic names and other bounded metadata crossing a trust boundary.
// Invariant: `index < bytes.count` is the loop condition, and `index + length
// <= bytes.count` is checked before the continuation bytes at `index + 1 ..<
// index + length` are read.
@_semantics("tarwin.context.any")
public func validUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
  var index = 0
  while index < bytes.count {
    let first = unsafe bytes[index]
    if first < 0x80 {
      index += 1
      continue
    }
    let length: Int
    let minimum: UInt32
    var scalar: UInt32
    if first & 0xe0 == 0xc0 {
      length = 2
      minimum = 0x80
      scalar = UInt32(first & 0x1f)
    } else if first & 0xf0 == 0xe0 {
      length = 3
      minimum = 0x800
      scalar = UInt32(first & 0x0f)
    } else if first & 0xf8 == 0xf0 {
      length = 4
      minimum = 0x1_0000
      scalar = UInt32(first & 0x07)
    } else {
      return false
    }
    guard index + length <= bytes.count else { return false }
    for continuation in 1..<length {
      let byte = unsafe bytes[index + continuation]
      guard byte & 0xc0 == 0x80 else { return false }
      scalar = scalar << 6 | UInt32(byte & 0x3f)
    }
    guard scalar >= minimum, scalar <= 0x10ffff, !(scalar >= 0xd800 && scalar <= 0xdfff) else {
      return false
    }
    index += length
  }
  return true
}
