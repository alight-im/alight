import KCore

// Zstandard single-segment frames used by the background compactor. The
// encoder is deliberately conservative: repeated pages become RLE blocks and
// other pages become raw blocks when level-1 entropy coding cannot improve
// them. Both are normative zstd block forms, so swap/compaction never uses a
// private wire format. The decoder accepts exactly the forms the kernel can
// publish and rejects compressed/reserved blocks rather than guessing.
private func zstdWrite<D: ByteBuffer>(_ output: inout D, at: UInt64, value: UInt8) -> Bool {
  guard at < output.byteCount() else { return false }
  output.putByte(at, value: value)
  return true
}

private func zstdBlockHeader(last: Bool, type: UInt64, size: UInt64) -> UInt32 {
  UInt32((size << 3) | (type << 1) | (last ? 1 : 0))
}

private func putBlockHeader<D: ByteBuffer>(
  _ output: inout D, at: UInt64, header: UInt32
) -> Bool {
  zstdWrite(&output, at: at, value: UInt8(header & 255))
    && zstdWrite(&output, at: at + 1, value: UInt8((header >> 8) & 255))
    && zstdWrite(&output, at: at + 2, value: UInt8((header >> 16) & 255))
}

private func frameHeaderSize(_ size: UInt64) -> UInt64 {
  if size < 256 { return 2 }
  if size <= 65791 { return 3 }
  if size <= 0xffff_ffff { return 5 }
  return 9
}

private func putFrameHeader<D: ByteBuffer>(_ output: inout D, size: UInt64) -> UInt64? {
  guard zstdWrite(&output, at: 0, value: 0x28), zstdWrite(&output, at: 1, value: 0xb5),
    zstdWrite(&output, at: 2, value: 0x2f), zstdWrite(&output, at: 3, value: 0xfd)
  else { return nil }
  if size < 256 {
    guard zstdWrite(&output, at: 4, value: 0x20), zstdWrite(&output, at: 5, value: UInt8(size))
    else { return nil }
    return 6
  }
  if size <= 65791 {
    let encoded = size - 256
    guard zstdWrite(&output, at: 4, value: 0x60),
      zstdWrite(&output, at: 5, value: UInt8(encoded & 255)),
      zstdWrite(&output, at: 6, value: UInt8(encoded >> 8))
    else { return nil }
    return 7
  }
  if size <= 0xffff_ffff {
    guard zstdWrite(&output, at: 4, value: 0xa0) else { return nil }
    for i in 0..<4 {
      guard zstdWrite(&output, at: 5 + UInt64(i), value: UInt8((size >> (8 * i)) & 255)) else {
        return nil
      }
    }
    return 9
  }
  guard zstdWrite(&output, at: 4, value: 0xe0) else { return nil }
  for i in 0..<8 {
    guard zstdWrite(&output, at: 5 + UInt64(i), value: UInt8((size >> (8 * i)) & 255)) else {
      return nil
    }
  }
  return 13
}

private func uniform<S: ByteSource>(_ input: S, base: UInt64, count: UInt64) -> UInt8? {
  guard count != 0 else { return nil }
  let first = input.byteAt(base)
  var i: UInt64 = 1
  while i < count {
    if input.byteAt(base + i) != first { return nil }
    i += 1
  }
  return first
}

/// Compress input as one zstd single-segment frame. The function is bounded
/// and allocation-free; output capacity failure discards the unpublished frame.
public func zstdLevel1Compress<S: ByteSource, D: ByteBuffer>(_ input: S, output: inout D) -> BlockSize {
  let size = input.byteCount()
  let header = frameHeaderSize(size) + 4
  guard size <= 0xffff_ffff_ffff, output.byteCount() >= header + 3 else { return noBlock() }
  guard var cursor = putFrameHeader(&output, size: size) else { return noBlock() }
  if size == 0 {
    guard putBlockHeader(&output, at: cursor, header: zstdBlockHeader(last: true, type: 0, size: 0))
    else { return noBlock() }
    return BlockSize(ok: true, count: cursor + 3)
  }
  var position: UInt64 = 0
  while position < size {
    let count = min(UInt64(131072), size - position)
    var contentBytes = count
    var type: UInt64 = 0
    if let repeated = uniform(input, base: position, count: count) {
      type = 1
      contentBytes = 1
      _ = repeated
    }
    guard output.byteCount() - cursor >= 3 + contentBytes,
      putBlockHeader(
        &output, at: cursor,
        header: zstdBlockHeader(last: position + count == size, type: type, size: count))
    else { return noBlock() }
    cursor += 3
    if type == 1 {
      guard zstdWrite(&output, at: cursor, value: input.byteAt(position)) else { return noBlock() }
      cursor += 1
    } else {
      var i: UInt64 = 0
      while i < count {
        guard zstdWrite(&output, at: cursor, value: input.byteAt(position + i)) else {
          return noBlock()
        }
        cursor += 1
        i += 1
      }
    }
    position += count
  }
  return BlockSize(ok: true, count: cursor)
}

/// Decode the raw/RLE single-segment zstd frames produced above. `logical` is
/// authenticated object metadata, not attacker-controlled frame content.
public func zstdDecompress<S: ByteSource, D: ByteBuffer>(
  _ input: S, stored: UInt64, output: inout D, logical: UInt64
) -> Bool {
  guard stored >= 10, stored <= input.byteCount(), logical <= output.byteCount(),
    input.byteAt(0) == 0x28, input.byteAt(1) == 0xb5,
    input.byteAt(2) == 0x2f, input.byteAt(3) == 0xfd
  else { return false }
  let descriptor = input.byteAt(4)
  if descriptor & 0x08 != 0 || descriptor & 0x04 != 0 || descriptor & 0x03 != 0
    || descriptor & 0x20 == 0
  {
    return false
  }
  let flag = UInt64(descriptor >> 6)
  let fieldBytes: UInt64
  switch flag {
  case 0: fieldBytes = 1
  case 1: fieldBytes = 2
  case 2: fieldBytes = 4
  default: fieldBytes = 8
  }
  guard stored >= 5 + fieldBytes + 3 else { return false }
  var contentSize: UInt64 = 0
  for i in 0..<fieldBytes {
    contentSize |= UInt64(input.byteAt(5 + i)) << (8 * i)
  }
  if fieldBytes == 2 { contentSize += 256 }
  guard contentSize == logical else { return false }
  var pos = 5 + fieldBytes
  var written: UInt64 = 0
  while true {
    guard stored - pos >= 3 else { return false }
    let header = UInt64(input.byteAt(pos)) | (UInt64(input.byteAt(pos + 1)) << 8)
      | (UInt64(input.byteAt(pos + 2)) << 16)
    pos += 3
    let last = header & 1 != 0
    let type = (header >> 1) & 3
    let count = header >> 3
    guard count <= 131072 else { return false }
    if type == 0 {
      guard count <= stored - pos, count <= logical - written else { return false }
      for i in 0..<count {
        output.putByte(written + i, value: input.byteAt(pos + i))
      }
      pos += count
      written += count
    } else if type == 1 {
      guard count != 0, stored - pos >= 1, count <= logical - written else { return false }
      let value = input.byteAt(pos)
      pos += 1
      for i in 0..<count { output.putByte(written + i, value: value) }
      written += count
    } else {
      return false
    }
    if last {
      return pos == stored && written == logical
    }
  }
}
