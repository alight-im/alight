import TarwinDebugImage

// Host inspection of a committed kernel memory dump. This target is not part
// of the kernel writer: it may allocate, and its output is for the operator
// diagnosing a boot failure or a kernel defect. A dump image is evidence, so
// nothing is rendered unless the canonical writer-side readers prove the
// committed header, the sorted disjoint extent table and every payload byte
// whole; memory bytes are rendered exactly as hexadecimal rather than
// interpreted by a second, divergent decoder.

private let dumpInspectHexDigits: [Character] = [
  "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
]

private func dumpInspectHexString(_ count: Int, _ byte: (Int) -> UInt8) -> String {
  var output = String()
  output.reserveCapacity(count * 2)
  for index in 0..<count {
    let value = byte(index)
    output.append(dumpInspectHexDigits[Int(value >> 4)])
    output.append(dumpInspectHexDigits[Int(value & 15)])
  }
  return output
}

private func dumpInspectHex(_ value: UInt64) -> String {
  "0x" + String(value, radix: 16)
}

private func dumpInspectArchitecture(_ architecture: DumpArchitecture) -> String {
  switch architecture {
  case .aarch64: return "aarch64"
  case .x64: return "x64"
  case .rv64: return "rv64"
  }
}

/// One validated committed dump, open for structure rendering and memory
/// extraction. Opening validates the image whole; a host operator never sees
/// a partial diagnosis of bytes that are not evidence.
public struct KernelDumpInspection {
  public let header: KernelDumpHeader
  /// Every extent of the dump in the table's sorted, disjoint order.
  public let extents: [DumpExtent]
  /// Where one extent's bytes start within the payload, in the same order.
  public let payloadOffsets: [UInt64]
  let capacity: UInt64
  let blockBytes: UInt64
  let bytes: (UInt64, UnsafeMutableRawBufferPointer) -> Bool

  /// Open the dump image of `capacity` bytes, validated whole through
  /// `readKernelDumpHeader` and `verifyKernelDump`. `bytes` fills `into`
  /// with `into.count` bytes of the image starting at `offset`, answering
  /// false when the range is outside the image. Nil when the image is not a
  /// committed dump whose table and payload check whole. The image's block
  /// size is the one the committed header itself names, found among the
  /// layout's power-of-two block sizes.
  public init?(
    capacity: UInt64,
    bytes: @escaping (_ offset: UInt64, _ into: UnsafeMutableRawBufferPointer) -> Bool
  ) {
    guard capacity != 0 else { return nil }
    var shift: UInt64 = 9
    while shift <= 16 {
      let blockBytes = UInt64(1) << shift
      shift += 1
      guard capacity % blockBytes == 0 else { continue }
      let blockCount = capacity / blockBytes
      let bufferBlocks = max(UInt64(1), min((UInt64(1) << 20) / blockBytes, blockCount))
      var opened = false
      var openedHeader: KernelDumpHeader?
      var openedExtents: [DumpExtent] = []
      var openedOffsets: [UInt64] = []
      do {
        let storage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: Int(bufferBlocks * blockBytes), alignment: 8)
        defer { storage.deallocate() }
        let read: (UInt64, UInt64) -> Bool = { block, blocks in
          guard blocks <= bufferBlocks, block <= blockCount, blocks <= blockCount - block,
            let base = storage.baseAddress
          else { return false }
          return bytes(block * blockBytes, UnsafeMutableRawBufferPointer(
            start: base, count: Int(blocks * blockBytes)))
        }
        guard
          let header = readKernelDumpHeader(
            blockBytes: blockBytes, blockCount: blockCount, buffer: storage, read: read),
          verifyKernelDump(header, buffer: storage, read: read)
        else { continue }
        var extents: [DumpExtent] = []
        var offsets: [UInt64] = []
        var payload: UInt64 = 0
        var complete = true
        for index in 0..<header.extentCount {
          guard let extent = kernelDumpExtent(header, index: index, buffer: storage, read: read)
          else {
            complete = false
            break
          }
          extents.append(extent)
          offsets.append(payload)
          payload += extent.bytes
        }
        guard complete, payload == header.payloadBytes else { continue }
        opened = true
        openedHeader = header
        openedExtents = extents
        openedOffsets = offsets
      }
      if opened, let header = openedHeader {
        self.header = header
        self.extents = openedExtents
        self.payloadOffsets = openedOffsets
        self.capacity = capacity
        self.blockBytes = blockBytes
        self.bytes = bytes
        return
      }
    }
    return nil
  }

  /// Render the dump's structure in one canonical line-oriented report: the
  /// architecture, block size and payload size, the boot context a debugger
  /// needs beside the memory, and every extent as its exact physical range.
  public func renderStructure() -> String {
    let context = header.context
    var output =
      "kernel-dump architecture=\(dumpInspectArchitecture(context.architecture))"
      + " block-bytes=\(blockBytes) extents=\(header.extentCount)"
      + " payload-bytes=\(header.payloadBytes)\n"
    output +=
      "context image-base=\(dumpInspectHex(context.imageBase))"
      + " direct-map-base=\(dumpInspectHex(context.directMapBase))"
      + " translation-root=\(dumpInspectHex(context.translationRoot))"
      + " monotonic=\(context.monotonic)\n"
    for index in 0..<extents.count {
      output +=
        "extent \(index) base=\(dumpInspectHex(extents[index].base))"
        + " bytes=\(dumpInspectHex(extents[index].bytes))\n"
    }
    return output
  }

  /// Copy `count` bytes of the dumped memory starting at physical address
  /// `base` into `into`, which must hold exactly `count` bytes. The range is
  /// memory only when it lies whole inside one extent of the dump; anything
  /// else is false, because bytes the kernel did not store are not evidence.
  public func memory(into: UnsafeMutableRawBufferPointer, base: UInt64) -> Bool {
    let count = UInt64(into.count)
    guard count != 0, base <= UInt64.max - count, let storage = into.baseAddress
    else { return false }
    for index in 0..<extents.count {
      let extent = extents[index]
      guard base >= extent.base, extent.base <= UInt64.max - extent.bytes,
        base - extent.base <= extent.bytes, count <= extent.bytes - (base - extent.base)
      else { continue }
      let payloadByte = header.payloadBlock * blockBytes + payloadOffsets[index]
        + (base - extent.base)
      var filled: UInt64 = 0
      while filled < count {
        let step = min(count - filled, UInt64(1) << 20)
        guard bytes(payloadByte + filled, UnsafeMutableRawBufferPointer(
          start: storage + Int(filled), count: Int(step)))
        else { return false }
        filled += step
      }
      return true
    }
    return false
  }

  /// Render `count` bytes of dumped memory at physical address `base` as
  /// canonical hexadecimal lines of sixteen bytes, each addressed exactly.
  /// Nil when the range is not memory the dump holds.
  public func renderMemory(base: UInt64, count: UInt64) -> String? {
    guard count != 0, count <= UInt64(Int.max) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(count), alignment: 1)
    defer { storage.deallocate() }
    guard memory(into: storage, base: base), let start = storage.baseAddress else { return nil }
    var output = String()
    var offset: UInt64 = 0
    while offset < count {
      let line = min(count - offset, 16)
      output += dumpInspectHex(base + offset) + ": "
        + dumpInspectHexString(Int(line)) {
          start.load(fromByteOffset: Int(offset) + $0, as: UInt8.self)
        } + "\n"
      offset += line
    }
    return output
  }
}
