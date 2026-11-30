import TarwinLoader
import TarwinW0Verify
import XCTest

/// Exercise every RX page of the actual authenticated kernel, not a second
/// ELF-shaped fixture. A changed cache or frame must not pass on page-in.
func checkExecutablePages(_ kernel: W0Kernel, machine: UInt16) throws {
  let k = kernel.bytes
  let size = imagePage(machine)
  let empty = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
  let count = try XCTUnwrap(NativePageIndex.capacity(fileBytes: k.count))
  var nodes = Array(repeating: empty, count: count)
  func build(_ buffer: UnsafeMutableBufferPointer<BlakeCv>) -> NativePageIndex? {
    NativePageIndex(file: k, image: kernel.image, storage: buffer)
  }
  let originalFile = Array(k)
  let rawBase = try XCTUnwrap(k.baseAddress)
  let alignment = MemoryLayout<BlakeCv>.alignment
  let displacement = Int((UInt(alignment) - UInt(bitPattern: rawBase) % UInt(alignment)) % UInt(alignment))
  let storageBytes = count * MemoryLayout<BlakeCv>.stride
  guard displacement <= k.count, storageBytes <= k.count - displacement else {
    XCTFail("fixture cannot hold the aliased cache")
    return
  }
  let alias = UnsafeMutableRawPointer(mutating: rawBase).advanced(by: displacement)
    .assumingMemoryBound(to: BlakeCv.self)
  XCTAssertNil(build(UnsafeMutableBufferPointer(start: alias, count: count)))
  XCTAssertEqual(Array(k), originalFile)
  let index = try nodes.withUnsafeMutableBufferPointer { b in
    XCTAssertNil(build(UnsafeMutableBufferPointer(rebasing: b.dropLast())))
    return try XCTUnwrap(build(b))
  }
  var output = [UInt8](repeating: 0, count: 16 * 54 * 32)
  func emit(_ offset: UInt64, _ length: Int) -> Int? {
    nodes.withUnsafeBufferPointer { n in
      output.withUnsafeMutableBytes {
        index.witnesses(
          offset: offset, pageSize: size, nodes: n,
          into: UnsafeMutableRawBufferPointer(rebasing: $0.prefix(length)))
      }
    }
  }
  let capacity = output.count
  XCTAssertNil(emit(1, capacity))
  XCTAssertNil(emit(UInt64.max - size + 1, capacity))
  XCTAssertNil(emit(UInt64(k.count) / size * size, capacity))
  var pages = 0
  for at in stride(
    from: kernel.image.programHeaders.lowerBound, to: kernel.image.programHeaders.upperBound, by: 56
  ) {
    func u32(_ p: Int) -> UInt32 {
      UInt32(littleEndian: k.loadUnaligned(fromByteOffset: at + p, as: UInt32.self))
    }
    func u64(_ p: Int) -> UInt64 {
      UInt64(littleEndian: k.loadUnaligned(fromByteOffset: at + p, as: UInt64.self))
    }
    let descriptor = NativeExecutableSegment(
      file: k, image: kernel.image, programHeader: at, index: index)
    guard u32(0) == 1, u32(4) == 5 else {
      XCTAssertNil(descriptor)
      continue
    }
    let rx = try XCTUnwrap(descriptor)
    let wrappingFile = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: k.count)
    XCTAssertNil(NativeExecutableSegment(
      file: wrappingFile, image: kernel.image, programHeader: at, index: index))
    XCTAssertNil(rx.fileOffset(pageRVA: rx.rva + 1))
    XCTAssertNil(rx.fileOffset(pageRVA: rx.rva + ((rx.fileBytes + size - 1) / size * size)))
    let start = u64(8)
    let end = start + u64(32)
    for offset in stride(from: start, to: end, by: Int(size)) {
      pages += 1
      let used = try XCTUnwrap(emit(offset, capacity))
      XCTAssertGreaterThan(used, 0)
      output = Array(repeating: 0xa5, count: capacity)
      XCTAssertNil(emit(offset, used - 1))
      XCTAssertTrue(output.allSatisfy { $0 == 0xa5 })
      XCTAssertEqual(emit(offset, used), used)
      if pages == 1 {
        let before = nodes.withUnsafeBufferPointer { Array(UnsafeRawBufferPointer($0)) }
        let aliasResult = nodes.withUnsafeMutableBufferPointer { storage in
          index.witnesses(
            offset: offset, pageSize: size, nodes: UnsafeBufferPointer(storage),
            into: UnsafeMutableRawBufferPointer(storage))
        }
        XCTAssertNil(aliasResult)
        XCTAssertEqual(nodes.withUnsafeBufferPointer { Array(UnsafeRawBufferPointer($0)) }, before)
      }
      var unaligned = [UInt8](repeating: 0, count: used + 4)
      var scratchOffset = 0
      let unalignedUsed = nodes.withUnsafeBufferPointer { n in
        unaligned.withUnsafeMutableBytes { buffer in
          guard let base = buffer.baseAddress else { return nil as Int? }
          scratchOffset = Int((4 - UInt(bitPattern: base) % 4) % 4) + 1
          return index.witnesses(
            offset: offset, pageSize: size, nodes: n,
            into: .init(rebasing: buffer[scratchOffset..<(scratchOffset + used)]))
        }
      }
      XCTAssertEqual(unalignedUsed, used)
      XCTAssertEqual(
        Array(unaligned[scratchOffset..<(scratchOffset + used)]), Array(output.prefix(used)))
      var frame = Array(k[Int(offset)..<Int(offset + size)])
      if pages == 1 {
        let badFrame = UnsafeMutableBufferPointer(
          start: UnsafeMutablePointer<UInt8>(bitPattern: UInt.max - 3), count: Int(size))
        let badWitness = UnsafeBufferPointer(
          start: UnsafePointer<UInt8>(bitPattern: UInt.max - 3), count: 32)
        frame.withUnsafeBufferPointer {
          XCTAssertFalse(verifyFilePage($0, badWitness, index.canonicalSize, offset, size, index.root))
        }
        output.withUnsafeBufferPointer {
          let witnesses = UnsafeBufferPointer(rebasing: $0.prefix(used))
          XCTAssertFalse(verifyFilePage(
            UnsafeBufferPointer(badFrame), witnesses, index.canonicalSize, offset, size, index.root))
          XCTAssertFalse(rx.prepare(pageRVA: rx.rva, frame: badFrame, witnesses: witnesses))
        }
      }
      func verify() -> Bool {
        frame.withUnsafeBufferPointer { f in
          output.withUnsafeBufferPointer {
            verifyFilePage(
              f, UnsafeBufferPointer(rebasing: $0.prefix(used)), index.canonicalSize, offset, size,
              index.root)
          }
        }
      }
      XCTAssertTrue(verify())
      let fault = rx.rva + (offset - start)
      XCTAssertEqual(rx.fileOffset(pageRVA: fault), offset)
      func prepare(_ buffer: inout [UInt8], _ address: UInt64) -> Bool {
        buffer.withUnsafeMutableBufferPointer { target in
          output.withUnsafeBufferPointer {
            rx.prepare(
              pageRVA: address, frame: target,
              witnesses: UnsafeBufferPointer(rebasing: $0.prefix(used)))
          }
        }
      }
      var prepared = frame
      XCTAssertTrue(prepare(&prepared, fault))
      let valid = Int(min(size, end - offset))
      XCTAssertEqual(prepared.prefix(valid), frame.prefix(valid))
      XCTAssertTrue(prepared.dropFirst(valid).allSatisfy { $0 == 0 })
      XCTAssertFalse(prepare(&prepared, 0))
      if valid < frame.count {
        var altered = frame
        altered[valid] ^= 1
        XCTAssertFalse(prepare(&altered, fault))
      }
      if offset > start {
        XCTAssertFalse(prepare(&frame, fault - size))
      }
      frame[0] ^= 1
      XCTAssertFalse(verify())
      frame[0] ^= 1
      output[used - 1] ^= 1
      XCTAssertFalse(verify())
      // First sibling for the first leaf on this aligned page.
      let j = Int(offset / 1024) ^ 1
      let original = nodes[j]
      nodes[j] = empty
      XCTAssertEqual(emit(offset, capacity), used)
      XCTAssertFalse(verify())
      nodes[j] = original
    }
  }
  XCTAssertGreaterThan(pages, 0)
}
