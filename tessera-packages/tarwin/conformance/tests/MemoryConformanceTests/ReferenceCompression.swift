#if os(Linux)

import TarwinMM
import KCore
import Testing
import Glibc

// Reference-implementation parity for §13.6's wire codecs. Tarwin's kernel
// compressor must publish standard LZ4 blocks and zstd frames, not a private
// format that happens to round-trip through its own decoder. These tests load
// the host's system compression libraries dynamically; the kernel package
// itself has no host-library dependency.

private struct ReferenceBytes: ByteBuffer {
  var data: [UInt8]
  init(_ count: Int) { data = [UInt8](repeating: 0, count: count) }
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

private typealias ZSTDDecompressEntry = @convention(c) (
  UnsafeMutableRawPointer?, Int, UnsafeRawPointer?, Int
) -> Int
private typealias ZSTDIsErrorEntry = @convention(c) (Int) -> UInt32
private typealias LZ4DecompressEntry = @convention(c) (
  UnsafeRawPointer?, UnsafeMutableRawPointer?, Int32, Int32
) -> Int32

private func openReferenceLibrary(_ names: [String]) -> UnsafeMutableRawPointer? {
  for name in names {
    if let handle = dlopen(name, RTLD_LAZY) { return handle }
  }
  return nil
}

private func referenceSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
  guard let symbol = dlsym(handle, name) else { return nil }
  return unsafeBitCast(symbol, to: type)
}

private func withZstdReference<T>(_ body: (ZSTDDecompressEntry, ZSTDIsErrorEntry) -> T) -> T? {
  let names = ["libzstd.so.1", "libzstd.so"]
  guard let handle = openReferenceLibrary(names) else { return nil }
  defer { dlclose(handle) }
  guard let decompress: ZSTDDecompressEntry = referenceSymbol(handle, "ZSTD_decompress", as: ZSTDDecompressEntry.self),
    let isError: ZSTDIsErrorEntry = referenceSymbol(handle, "ZSTD_isError", as: ZSTDIsErrorEntry.self)
  else { return nil }
  return body(decompress, isError)
}

private func withLZ4Reference<T>(_ body: (LZ4DecompressEntry) -> T) -> T? {
  let names = ["liblz4.so.1", "liblz4.so"]
  guard let handle = openReferenceLibrary(names) else { return nil }
  defer { dlclose(handle) }
  guard let decompress: LZ4DecompressEntry = referenceSymbol(handle, "LZ4_decompress_safe", as: LZ4DecompressEntry.self)
  else { return nil }
  return body(decompress)
}

private func referenceZstdDecompress(_ compressed: [UInt8], logical: Int) -> [UInt8]?? {
  withZstdReference { decompress, isError in
    var output = [UInt8](repeating: 0, count: max(1, logical))
    let produced = compressed.withUnsafeBytes { source in
      output.withUnsafeMutableBytes { destination in
        decompress(destination.baseAddress, logical, source.baseAddress, compressed.count)
      }
    }
    guard isError(produced) == 0, produced == logical else { return nil }
    return Array(output.prefix(logical))
  }
}

private func referenceLZ4Decompress(_ compressed: [UInt8], logical: Int) -> [UInt8]?? {
  withLZ4Reference { decompress in
    var output = [UInt8](repeating: 0, count: max(1, logical))
    let produced = compressed.withUnsafeBytes { source in
      output.withUnsafeMutableBytes { destination in
        decompress(
          source.baseAddress, destination.baseAddress,
          Int32(compressed.count), Int32(logical))
      }
    }
    guard produced == logical else { return nil }
    return Array(output.prefix(logical))
  }
}

private func referenceLibrariesPresent() -> Bool {
  withZstdReference { _, _ in true } != nil && withLZ4Reference { _ in true } != nil
}

private func compressibilityFixture(_ logical: Int) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: logical)
  // Independent repeated runs exercise compressed zstd sequence blocks and
  // LZ4 back references rather than only raw or RLE blocks.
  for i in 0..<min(64, logical) { bytes[i] = UInt8(i & 255) }
  if logical >= 1_280 {
    for i in 0..<512 { bytes[128 + i] = UInt8((i % 16) + 1) }
    for i in 0..<512 { bytes[768 + i] = UInt8((i % 16) + 1) }
  }
  if logical >= 2_712 {
    for i in 0..<512 { bytes[1_400 + i] = UInt8((i * 7) & 255) }
    for i in 0..<512 { bytes[2_200 + i] = UInt8((i * 7) & 255) }
  }
  return bytes
}

@Test func memorySuiteLz4OutputIsReferenceDecodable() {
  guard referenceLibrariesPresent() else {
    Issue.record("reference compression libraries unavailable")
    return
  }

  let scratchMemory = UnsafeMutablePointer<UInt16>.allocate(capacity: 4_096)
  defer { scratchMemory.deallocate() }
  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4_096)
  guard var table = PageMatchTable(scratch) else {
    Issue.record("match table")
    return
  }
  // 4 KiB is the x64/rv64 base page; 16,896 bytes is the aarch64 16 KiB page
  // plus its packed MTE granule tags. The small case exercises the same block
  // format below page scale.
  for logical in [64, 4_096, 16_896] {
    let plaintext = compressibilityFixture(logical)
    var input = ReferenceBytes(logical)
    for (index, byte) in plaintext.enumerated() { input.putByte(UInt64(index), value: byte) }
    var packed = ReferenceBytes(logical + 256)
    let result = compressPage(input, output: &packed, table: &table)
    #expect(result.ok)
    let compressed = Array((0..<Int(result.count)).map { packed.byteAt(UInt64($0)) })
    guard let referenceResult = referenceLZ4Decompress(compressed, logical: logical),
      let decoded = referenceResult
    else {
      Issue.record("reference LZ4 decoder rejected Tarwin compressed-memory block")
      return
    }
    #expect(decoded == plaintext)
  }
}

@Test func memorySuiteZstdOutputIsReferenceDecodable() {
  var workspace = ZstdWorkspace()
  guard referenceLibrariesPresent() else {
    Issue.record("reference compression libraries unavailable")
    return
  }

  let scratchMemory = UnsafeMutablePointer<UInt16>.allocate(capacity: 4_096)
  defer { scratchMemory.deallocate() }
  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4_096)
  guard var table = PageMatchTable(scratch) else {
    Issue.record("match table")
    return
  }
  // Empty, small and both base-page-plus-tag shapes are all single-segment
  // frames. They cover the one-byte and multi-byte frame-content-size forms
  // as well as compressed sequence blocks.
  for logical in [0, 64, 4_096, 16_896] {
    let plaintext = compressibilityFixture(logical)
    var input = ReferenceBytes(logical)
    for (index, byte) in plaintext.enumerated() { input.putByte(UInt64(index), value: byte) }
    var packed = ReferenceBytes(logical + 512)
    let result = zstdLevel1Compress(input, output: &packed, table: &table, workspace: &workspace)
    #expect(result.ok)
    let compressed = Array((0..<Int(result.count)).map { packed.byteAt(UInt64($0)) })
    guard let referenceResult = referenceZstdDecompress(compressed, logical: logical),
      let decoded = referenceResult
    else {
      Issue.record("reference zstd decoder rejected Tarwin background-compactor frame")
      return
    }
    #expect(decoded == plaintext)
  }
}
#endif
