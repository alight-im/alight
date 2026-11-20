@testable import TarwinLoader
import XCTest

// Scale benchmarks for loader page-in verification (Tarwin.md sections 7.2
// and 25.3): verifying one executable page against the signed build
// identifier must cost that page's own proof, never a rescan of the image,
// so per-page cost stays flat as images grow. Digest construction is one
// linear pass. Bounds are measured as the best of several repetitions and
// set orders of magnitude above indexed cost yet far below any scan.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class LoaderScaleBenchmarkTests: XCTestCase {
  // A signed aarch64 fixture whose single executable PT_LOAD spans
  // `codeBytes` of file content, notes placed after the rounded segment.
  private func fixture(codeBytes: Int) throws -> [UInt8] {
    let page = 0x4000
    let codeEnd = page + codeBytes
    let notesAt = (codeEnd + page - 1) / page * page
    var file = [UInt8](repeating: 0, count: notesAt + page)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.aarch64), 18, 2)
    put(1, 20, 4)
    put(0x4000, 24, 8)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(2, 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
      _ address: UInt64, _ bytes: UInt64)
    {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(bytes, at + 32, 8)
      put(bytes, at + 40, 8)
      put(type == 1 ? 0x4000 : 1, at + 48, 8)
    }
    program(0, 1, 5, 0x4000, 0x4000, UInt64(codeBytes))
    var notePosition = notesAt
    func note(_ type: UInt64, _ desc: [UInt8], _ patch: ((Int) -> Void)? = nil) {
      let at = notePosition
      put(8, at, 4)
      put(UInt64(desc.count), at + 4, 4)
      put(type, at + 8, 4)
      file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
      file[at + 20..<at + 20 + desc.count] = desc[...]
      patch?(at + 20)
      notePosition += 20 + ((desc.count + 3) & ~3)
    }
    var buildIDAt = 0
    note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
    let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
    var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
    signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
    for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
    signature[8..<8 + chain.count] = chain[...]
    note(2, signature)
    note(3, Array("[]".utf8))
    note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
    note(5, [0])
    note(7, [0, 0])
    let noteBytes = notePosition - notesAt
    program(1, 4, 4, UInt64(notesAt), 0, UInt64(noteBytes))
    for i in 0..<codeBytes { file[0x4000 + i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let root = try file.withUnsafeBytes { bytes in
      let image = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
      var stack = [BlakeCv](repeating: zero, count: 54)
      return try stack.withUnsafeMutableBufferPointer {
        try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
      }
    }
    let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    for word in 0..<8 {
      for byte in 0..<4 {
        file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
      }
    }
    return file
  }

  private struct Prepared {
    let file: [UInt8]
    let segment: NativeExecutableSegment
    let nodes: [BlakeCv]
  }

  private func prepare(_ file: [UInt8]) throws -> Prepared {
    try file.withUnsafeBytes { fileBytes in
      let image = try XCTUnwrap(inspectELF(
        fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
      let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
      var nodes = [BlakeCv](repeating: zero,
        count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
      let index = try nodes.withUnsafeMutableBufferPointer {
        try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
      }
      let segment = try XCTUnwrap(NativeExecutableSegment(
        file: fileBytes, image: image, programHeader: 64, index: index))
      return Prepared(file: file, segment: segment, nodes: nodes)
    }
  }

  // Verify every executable page of the prepared image once, returning the
  // number of pages verified.
  private func verifyAllPages(_ prepared: Prepared) throws -> Int {
    let segment = prepared.segment
    let pageSize = Int(segment.pageSize)
    let pages = (Int(segment.fileBytes) + pageSize - 1) / pageSize
    var verified = 0
    try prepared.file.withUnsafeBytes { fileBytes in
      try prepared.nodes.withUnsafeBufferPointer { nodeBytes in
        for page in 0..<pages {
          let rva = segment.rva + UInt64(page * pageSize)
          guard let offset = segment.fileOffset(pageRVA: rva) else {
            XCTFail("no file offset for page \(page)")
            return
          }
          var witnessBytes = [UInt8](repeating: 0, count: 16384)
          guard let witnessCount = witnessBytes.withUnsafeMutableBytes({ output in
            segment.witnesses(pageRVA: rva, nodes: nodeBytes, into: output)
          }) else {
            XCTFail("no witnesses for page \(page)")
            return
          }
          var frame = [UInt8](repeating: 0, count: pageSize)
          let available = min(pageSize, fileBytes.count - Int(offset))
          for i in 0..<available { frame[i] = fileBytes[Int(offset) + i] }
          let ok: Bool = frame.withUnsafeMutableBufferPointer { mutableFrame in
            witnessBytes.withUnsafeBufferPointer { allWitnesses in
              segment.prepare(
                pageRVA: rva, frame: mutableFrame,
                witnesses: UnsafeBufferPointer(start: allWitnesses.baseAddress, count: witnessCount))
            }
          }
          XCTAssertTrue(ok, "page \(page) of \(pages)")
          verified += 1
        }
      }
    }
    return verified
  }

  func testPageInVerificationCostIsFlatInImageSize() throws {
    // One small (single-page code) and one large (8 MiB of code) signed
    // image. Verifying every page of the large image end-to-end must stay
    // within a bound incompatible with any per-page rescan of the file:
    // a rescanning verifier would re-hash 8 MiB per page — gigabytes in
    // total — while proof verification hashes each page once.
    let small = try prepare(try fixture(codeBytes: 0x100))
    let large = try prepare(try fixture(codeBytes: 8 * 1024 * 1024))

    let smallPages = try verifyAllPages(small)
    XCTAssertEqual(smallPages, 1)

    let largeBest = bestOf(2) {
      do {
        _ = try verifyAllPages(large)
      } catch {
        XCTFail("large-image verification failed: \(error)")
      }
    }
    // 512 sixteen-KiB pages, each hashed once with a shallow proof: even in
    // an unoptimized shared-machine test run this is a small fraction of a
    // second. Ten seconds is the gate; a rescanning implementation is hours.
    XCTAssertLessThan(largeBest, 10_000_000_000, "512-page verify of an 8 MiB image")
  }

  func testDependencyPlanningIsLinearAtLargeGraphScale() {
    // A chain at 100,000 authenticated images exercises one edge per node.
    // The planner indexes canonical adjacency once and emits every node once;
    // scanning all edges for every node would be billions of comparisons.
    let count = 100_000
    let nodes = [LoaderDependencyNode](
      repeating: LoaderDependencyNode(alreadyLoaded: false), count: count)
    var edges: [LoaderDependencyEdge] = []
    edges.reserveCapacity(count - 1)
    for index in 0..<(count - 1) {
      edges.append(LoaderDependencyEdge(
        dependent: UInt32(index), dependency: UInt32(index + 1)))
    }
    var order = [LoaderImageLoadStep](
      repeating: LoaderImageLoadStep(image: 0, reuseExisting: false), count: count)
    var indegree = [UInt32](repeating: 0, count: count)
    var queue = [UInt32](repeating: 0, count: count)
    var starts = [UInt32](repeating: 0, count: count + 1)

    func run() -> LoaderDependencyPlanResult {
      nodes.withUnsafeBufferPointer { nodeBytes in
        edges.withUnsafeBufferPointer { edgeBytes in
          order.withUnsafeMutableBufferPointer { orderBytes in
            indegree.withUnsafeMutableBufferPointer { indegreeBytes in
              queue.withUnsafeMutableBufferPointer { queueBytes in
                starts.withUnsafeMutableBufferPointer { startBytes in
                  planEagerImageLoadOrder(
                    nodes: nodeBytes, edges: edgeBytes, order: orderBytes,
                    indegree: indegreeBytes, queue: queueBytes, edgeStarts: startBytes)
                }
              }
            }
          }
        }
      }
    }

    XCTAssertEqual(run(), .planned)
    XCTAssertEqual(order.first?.image, UInt32(count - 1))
    XCTAssertEqual(order.last?.image, 0)
    let best = bestOf(3) {
      XCTAssertEqual(run(), .planned)
    }
    XCTAssertLessThan(best, 1_000_000_000, "dependency plan at 100k images")
  }

  func testDigestConstructionIsOneLinearPass() throws {
    // nativeSigningID over the whole large fixture is a single linear pass:
    // its cost must stay within a small factor of the bytes hashed even in
    // a debug test build. 16 MiB in ten seconds is the gate; any quadratic
    // or multi-pass-rescanning implementation misses it by orders of
    // magnitude.
    let file = try fixture(codeBytes: 8 * 1024 * 1024)
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let best = file.withUnsafeBytes { bytes in
      bestOf(2) {
        do {
          let image = try XCTUnwrap(inspectELF(
            bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
            finalized: false, requiresEntry: true))
          var stack = [BlakeCv](repeating: zero, count: 54)
          _ = try stack.withUnsafeMutableBufferPointer {
            try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
          }
        } catch {
          XCTFail("digest failed: \(error)")
        }
      }
    }
    XCTAssertLessThan(best, 10_000_000_000, "16 MiB signing digest")
  }
}
