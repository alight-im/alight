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

// Scale the shared exception fixture without changing its ELF profile. The
// generated image has 64 CIEs followed by `fdeCount` fixed-size FDEs and a
// binary `.eh_frame_hdr` table referencing every FDE. Frame contents live far
// above the original small fixture so the enlarged index cannot overlap them.
private func scaledExceptionFixture(fdeCount: Int) -> [UInt8] {
  let indexFile = 0x10000
  let indexImage = 0xf000
  let frameFile = 0x30000
  let frameImage = 0x2f000
  let fileEnd = 0x62000
  let cieCount = 64
  var file = loaderExceptionFixture()
  file.append(contentsOf: [UInt8](repeating: 0, count: fileEnd - file.count))
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  // The read-only program header spans the enlarged metadata file. Its
  // executable program header is unchanged; table locations are monotonically
  // increasing small code offsets inside that range.
  let readOnlyBytes = UInt64(fileEnd - 0x2000)
  put(readOnlyBytes, 152, 8)
  put(readOnlyBytes, 160, 8)

  func unsignedLEB128(_ value: Int) -> [UInt8] {
    var remaining = value
    var encoded: [UInt8] = []
    repeat {
      var byte = UInt8(remaining & 0x7f)
      remaining >>= 7
      if remaining != 0 { byte |= 0x80 }
      encoded.append(byte)
    } while remaining != 0
    return encoded
  }

  let countBytes = unsignedLEB128(fdeCount)
  let indexBytes = 4 + 4 + countBytes.count + fdeCount * 8
  file[indexFile..<indexFile + 4] = [1, 3, 1, 3]
  put(UInt64(frameImage), indexFile + 4, 4)
  var at = indexFile + 8
  for byte in countBytes {
    file[at] = byte
    at += 1
  }
  let firstFDEFrameOffset = cieCount * 13
  for index in 0..<fdeCount {
    put(UInt64(index / 64), at, 4)
    put(UInt64(frameImage + firstFDEFrameOffset + index * 24), at + 4, 4)
    at += 8
  }
  put(UInt64(indexImage), 0x30d0, 8)
  put(UInt64(indexFile), 0x30d8, 8)
  put(UInt64(indexBytes), 0x30e0, 8)

  let cie = Array(file[0x2080..<0x208d])
  for index in 0..<cieCount {
    let target = frameFile + index * 13
    file[target..<target + 13] = cie[...]
  }
  let fdeBase = frameFile + firstFDEFrameOffset
  for index in 0..<fdeCount {
    let record = fdeBase + index * 24
    let cie = frameFile + (index % cieCount) * 13
    put(20, record, 4)
    put(UInt64(record + 4 - cie), record + 4, 4)
  }
  let frameBytes = firstFDEFrameOffset + fdeCount * 24
  put(UInt64(frameImage), 0x3110, 8)
  put(UInt64(frameFile), 0x3118, 8)
  put(UInt64(frameBytes), 0x3120, 8)
  return file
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
    prepared.file.withUnsafeBytes { fileBytes in
      prepared.nodes.withUnsafeBufferPointer { nodeBytes in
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

  func testExceptionValidationIsLinearAtLargeFrameScale() throws {
    // 8,192 FDEs distributed over 64 CIEs make table construction and
    // `.eh_frame_hdr` cross-validation visit hundreds of thousands of bytes.
    // Scratch indexes are built in one ordered pass and then probed in
    // logarithmic time. A validation strategy that scans all FDEs or CIEs for
    // every table entry performs tens of millions of comparisons here.
    let file = scaledExceptionFixture(fdeCount: 8_192)
    try file.withUnsafeBytes { bytes in
      let image = InspectedImage(
        entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      let scratchBytes = try XCTUnwrap(imageExceptionFrameScratchByteCount(image, file: bytes))
      var storage = [UInt8](repeating: 0, count: scratchBytes)
      func validate() -> Bool {
        storage.withUnsafeMutableBytes { scratch in
          inspectImageExceptionTables(
            image, file: bytes, machine: ElfMachine.x64, scratch: scratch) != nil
        }
      }
      XCTAssertTrue(validate())
      let best = bestOf(2) {
        XCTAssertTrue(validate())
      }
      XCTAssertLessThan(best, 1_000_000_000, "8k-FDE exception-table validation")
    }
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

  func testRelroValidationMergesOrderedHeadersInOnePass() throws {
    // 8,192 interleaved PT_LOAD/PT_GNU_RELRO pairs exercise the largest
    // realistic metadata fan-out while staying inside ELF's u16 header count.
    // The canonical image profile sorts RELRO ranges, so validation merges
    // once through both ordered streams. Restarting load validation for every
    // RELRO header is hundreds of millions of header visits here.
    let count = 8_192
    let page = 4_096
    let headerCount = count * 2
    let headerEnd = 64 + headerCount * 56
    var file = [UInt8](repeating: 0, count: (count + 1) * page)
    func put(_ value: UInt64, at: Int, bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), at: 18, bytes: 2)
    for index in 0..<count {
      let base = UInt64((index + 1) * page)
      let load = 64 + index * 2 * 56
      put(1, at: load, bytes: 4)
      put(6, at: load + 4, bytes: 4)
      put(base, at: load + 8, bytes: 8)
      put(base, at: load + 16, bytes: 8)
      put(8, at: load + 32, bytes: 8)
      put(8, at: load + 40, bytes: 8)
      put(UInt64(page), at: load + 48, bytes: 8)
      let relro = load + 56
      put(0x6474_e552, at: relro, bytes: 4)
      put(base, at: relro + 8, bytes: 8)
      put(base, at: relro + 16, bytes: 8)
      put(8, at: relro + 32, bytes: 8)
      put(8, at: relro + 40, bytes: 8)
    }
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<headerEnd, loaderRecords: nil)
    file.withUnsafeBytes { bytes in
      XCTAssertNotNil(ImageRelroCursor(image, file: bytes, addressLimit: UInt64(file.count)))
      let best = bestOf(3) {
        XCTAssertNotNil(ImageRelroCursor(image, file: bytes, addressLimit: UInt64(file.count)))
      }
      XCTAssertLessThan(best, 5_000_000_000, "8k ordered RELRO validation")
    }
  }

  func testSharingCacheOperationsAreLogarithmicAtLargeImageScale() {
    // Section 7.2 requires one per-train cache of verified ready images. Use
    // sequential digest words: this is the adversarial order that degenerates
    // an unbalanced search tree or makes sorted-array insertion quadratic.
    let count = 100_000
    let train = LoaderTrainVersion(year: 26, month: 11, week: 1)!
    func key(_ value: UInt32) -> ImageSharingKey {
      ImageSharingKey(
        buildID: BlakeCv(
          w0: value, w1: 0x9e37_79b9, w2: 0x85eb_ca6b, w3: 0xc2b2_ae35,
          w4: 0x27d4_eb2f, w5: 0x1656_67b1, w6: 0xd3a2_646d, w7: 0x94d0_49bb),
        runningTrain: train)
    }

    var nodes = [ImageSharingCacheNode](repeating: ImageSharingCacheNode(), count: count)
    nodes.withUnsafeMutableBufferPointer { storage in
      var cache = ImageSharingCache(nodes: storage)
      let insertStart = DispatchTime.now().uptimeNanoseconds
      for value in 0..<UInt32(count) {
        switch cache.acquireVerifiedReady(key(value), backingToken: { UInt64(value) + 1 }) {
        case .inserted:
          continue
        case .existing, .full, .invalid:
          XCTFail("insertion \(value) did not install exactly one entry")
          return
        }
      }
      let insertCost = DispatchTime.now().uptimeNanoseconds - insertStart
      XCTAssertEqual(cache.count, count)
      XCTAssertTrue(cache.validate())
      // 100k AVL insertions are millions of simple comparisons in a debug
      // test build; ten seconds is far above that, while sorted-array shifting
      // is billions of node moves and cannot meet it on this shared machine.
      XCTAssertLessThan(insertCost, 10_000_000_000, "sharing-cache insertion at 100k images")

      let probes: [UInt32] = (0..<20_000).map { UInt32(($0 &* 613) % count) }
      let lookupBest = bestOf(3) {
        var hits = 0
        for value in probes {
          if let index = cache.find(key(value)),
            cache.backingToken(at: index) == UInt64(value) + 1
          {
            hits += 1
          }
        }
        XCTAssertEqual(hits, probes.count)
      }
      XCTAssertLessThan(lookupBest, 1_000_000_000, "sharing-cache lookup at 100k images")

      let evictStart = DispatchTime.now().uptimeNanoseconds
      for value in 0..<UInt32(count) {
        guard let index = cache.find(key(value)), cache.release(at: index),
          cache.evictUnreferenced(at: index)
        else {
          XCTFail("eviction \(value) failed")
          return
        }
      }
      let evictCost = DispatchTime.now().uptimeNanoseconds - evictStart
      XCTAssertEqual(cache.count, 0)
      XCTAssertTrue(cache.validate())
      XCTAssertLessThan(evictCost, 10_000_000_000, "sharing-cache eviction at 100k images")
    }
  }

  func testSystemCallRangeRegistrationAtScale() {
    // System-call-range registration is fixed loader metadata work for one
    // already bounded program-header table: it must not allocate or rescan
    // image bytes proportional to the image's code or dependency history.
    var file = [UInt8](repeating: 0, count: 512)
    func put(_ value: UInt64, at: Int, bytes: Int) {
      for index in 0..<bytes { file[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
    }
    put(UInt64(ElfMachine.x64), at: 18, bytes: 2)
    put(1, at: 64, bytes: 4)
    put(5, at: 68, bytes: 4)
    put(0x100, at: 80, bytes: 8)
    put(0x40, at: 96, bytes: 8)
    put(0x40, at: 104, bytes: 8)
    put(4096, at: 112, bytes: 8)
    file[400] = 1
    file[401] = 1
    let image = InspectedImage(
      entry: 0,
      notes: ImageNotes(
        buildID: nil, signature: nil, buildIDRecord: nil, signatureRecord: nil,
        entitlements: nil, train: nil, target: nil, finalizer: nil, profile: 400..<402),
      programHeaders: 64..<120, loaderRecords: nil)
    let best = file.withUnsafeBytes { bytes in
      bestOf(3) {
        var registered = 0
        for index in 0..<100_000 {
          if libTesseraSystemCallRange(
            image, file: bytes, machine: UInt16(ElfMachine.x64),
            imageBase: 0x20_0000 + UInt64(index), reservationBytes: 4096) != nil
          {
            registered += 1
          }
        }
        XCTAssertEqual(registered, 100_000)
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "fixed-cost system-call range registration at 100k loads")
  }


  // Section 7.2 step 4 at fault time: finding a trap's code is a search of
  // the process's images, then of the image's table. Neither a process
  // with thousands of images nor a table of hundreds of thousands of sites
  // makes a lookup cost what a scan of either would.
  func testTrapSiteLookupIsLogarithmicInImagesAndSites() {
    func lookupCost(images: Int, sites: Int) -> UInt64 {
      let fixture = trapSiteFixture(sites: sites)
      let records = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: images)
      records.initialize(repeating: ProcessImageRecord())
      defer { records.deallocate() }
      let span = UInt64((fixture.file.count + 0xffff) & ~0xffff)
      return fixture.file.withUnsafeBytes { file in
        var tables = ProcessImageTables(records: records)
        guard let registration = trapSiteRegistration(file: file, table: fixture.table)
        else {
          XCTFail("no registration")
          return 0
        }
        // Descending addresses: every registration is the worst case of
        // the ordered insert.
        for image in (0..<images).reversed() {
          guard case .registered = tables.register(
            registration, placement: placed(0x1_0000_0000 + UInt64(image) * span, span: span))
          else {
            XCTFail("not registered")
            return 0
          }
        }
        let lookups = 20_000
        var found = 0
        let cost = bestOf(5) {
          found = 0
          var state: UInt64 = 0x9e37_79b9_7f4a_7c15
          for _ in 0..<lookups {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let image = (state >> 33) % UInt64(images)
            let site = (state >> 13) % UInt64(sites)
            let pc = 0x1_0000_0000 + image * span + 0x10 + site * 8
            if tables.trapCode(at: pc) == UInt16(truncatingIfNeeded: 0x100 + site) { found += 1 }
          }
        }
        XCTAssertEqual(found, lookups)
        return cost / UInt64(lookups)
      }
    }
    let small = lookupCost(images: 4, sites: 64)
    let manyImages = lookupCost(images: 4096, sites: 64)
    let manySites = lookupCost(images: 4, sites: 262_144)
    print("trap-site lookup: \(small) ns (4 images, 64 sites), \(manyImages) ns (4096 images), \(manySites) ns (262144 sites)")
    // A thousand times the images, four thousand times the sites: a scan
    // would cost three orders of magnitude more; a search costs a few
    // more steps and cache misses.
    XCTAssertLessThan(manyImages, max(small, 20) * 8)
    XCTAssertLessThan(manySites, max(small, 20) * 8)
  }

  // Late-loaded TLS has to copy every existing thread's block. The overlap
  // proof sorts those blocks in O(count log count) and must not fall back to
  // the quadratic pairwise scan; at these counts a pairwise proof would cost
  // tens of times more per block. Descriptors are deliberately in reverse
  // address order, a worst input shape for a naive ordered insert and one the
  // in-place heap sort handles without allocation.
  func testLateTLSInitializationValidationDoesNotBecomeQuadraticInThreads() throws {
    func costPerBlock(_ count: Int) throws -> UInt64 {
      var file = [UInt8](repeating: 0, count: 8192)
      func put(_ value: UInt64, at: Int, count width: Int) {
        for i in 0..<width { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
      }
      put(UInt64(ElfMachine.x64), at: 18, count: 2)
      put(1, at: 64, count: 4)
      put(6, at: 68, count: 4)
      put(4096, at: 72, count: 8)
      put(4096, at: 80, count: 8)
      put(4096, at: 96, count: 8)
      put(4096, at: 104, count: 8)
      put(4096, at: 112, count: 8)
      put(7, at: 120, count: 4)
      put(4104, at: 128, count: 8)
      put(4104, at: 136, count: 8)
      put(8, at: 152, count: 8)
      put(16, at: 160, count: 8)
      put(8, at: 168, count: 8)
      let image = InspectedImage(
        entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      var staged = [UInt8](repeating: 0, count: 8192)
      staged[4104..<4112] = [1, 2, 3, 4, 5, 6, 7, 8]
      var backing = [UInt8](repeating: 0xa5, count: count * 20)
      var order = [Int](repeating: 0, count: count)
      var measured: UInt64 = 0
      try file.withUnsafeBytes { fileBytes in
        guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: fileBytes))
        else { XCTFail("missing TLS template"); return }
        staged.withUnsafeBytes { loaded in
          backing.withUnsafeMutableBytes { memory in
            var reversed: [UnsafeMutableRawBufferPointer] = []
            reversed.reserveCapacity(count)
            for index in stride(from: count - 1, through: 0, by: -1) {
              reversed.append(
                UnsafeMutableRawBufferPointer(rebasing: memory[index * 20..<(index + 1) * 20]))
            }
            reversed.withUnsafeBufferPointer { blocks in
              order.withUnsafeMutableBufferPointer { scratch in
                guard initializeLateTLSBlocks(
                  template, image: image, file: fileBytes, relocatedImage: loaded,
                  destinations: blocks, orderScratch: scratch)
                else {
                  XCTFail("disjoint blocks refused")
                  measured = UInt64.max
                  return
                }
                measured = bestOf(5) {
                  _ = initializeLateTLSBlocks(
                    template, image: image, file: fileBytes, relocatedImage: loaded,
                    destinations: blocks, orderScratch: scratch)
                } / UInt64(count)
              }
            }
          }
        }
      }
      return measured
    }

    let small = try costPerBlock(16)
    let large = try costPerBlock(1024)
    print("late TLS initialization: \(small) ns per block at 16, \(large) ns at 1024")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
