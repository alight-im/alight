import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinLoader

private enum CatalogFixtureError: Error { case storageRefused }

/// A catalog over heap storage with the names and files it was given kept
/// pinned, and one built image to settle admissions with.
private final class CatalogFixture {
  let records: UnsafeMutableBufferPointer<ImageCatalogRecord>
  let buckets: UnsafeMutableBufferPointer<Int32>
  let file: UnsafeMutableRawBufferPointer
  let nodes: UnsafeMutableBufferPointer<BlakeCv>
  var names: [UnsafeMutableRawBufferPointer] = []
  let image: InspectedImage
  let code: NativeExecutableSegment

  init(capacity: Int, buckets bucketCount: Int, target: [UInt8] = [0]) throws {
    records = .allocate(capacity: capacity)
    records.initialize(repeating: ImageCatalogRecord())
    buckets = .allocate(capacity: bucketCount)
    buckets.initialize(repeating: 0)
    let bytes = try NativeExecutableSegmentTests.signedFixture(target: target)
    file = .allocate(byteCount: bytes.count, alignment: 16)
    file.copyBytes(from: bytes)
    let inspected = try XCTUnwrap(
      inspectELF(
        UnsafeRawBufferPointer(file), target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
    image = inspected
    let need = try XCTUnwrap(
      imageCatalogRequirement(inspected, file: UnsafeRawBufferPointer(file), framework: false))
    nodes = .allocate(capacity: need.pageNodes)
    nodes.initialize(repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
    code = try XCTUnwrap(
      buildCatalogImage(
        inspected, file: UnsafeRawBufferPointer(file), machine: ElfMachine.aarch64,
        storage: ImageCatalogStorage(pageNodes: nodes, exports: nil), token: 1)
    ).code
  }

  deinit {
    records.deallocate()
    buckets.deallocate()
    file.deallocate()
    nodes.deallocate()
    for name in names { name.deallocate() }
  }

  func catalog() throws -> ImageCatalog {
    guard let catalog = ImageCatalog(records: records, buckets: buckets) else {
      throw CatalogFixtureError.storageRefused
    }
    return catalog
  }

  func name(_ text: String) -> UnsafeRawBufferPointer {
    let bytes = Array(text.utf8)
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
    pinned.copyBytes(from: bytes)
    names.append(pinned)
    return UnsafeRawBufferPointer(pinned)
  }

  func built(_ token: UInt64) -> ImageCatalogBuilt {
    ImageCatalogBuilt(code: code, exports: nil, token: token)
  }

  func admitted(_ token: UInt64, entitlements: UInt64 = 0) -> ImageCatalogVerdict {
    .admitted(image, KernelEntitlements(mask: entitlements), built(token))
  }
}

private func open(_ catalog: inout ImageCatalog, _ text: String) -> ImageCatalogOpen {
  Array(text.utf8).withUnsafeBytes { catalog.open(module: $0) }
}

private func remove(_ catalog: inout ImageCatalog, _ text: String) -> ImageCatalogRemove {
  Array(text.utf8).withUnsafeBytes { catalog.remove(name: $0) }
}

final class ImageCatalogTests: XCTestCase {
  func testOverlappingCatalogStorageIsRefusedBeforeItsFirstWrite() {
    let bytes = max(MemoryLayout<ImageCatalogRecord>.stride, MemoryLayout<Int32>.stride)
    let shared = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    shared.initializeMemory(as: UInt8.self, repeating: 0xaa, count: bytes)
    defer { shared.deallocate() }
    let records = UnsafeMutableBufferPointer<ImageCatalogRecord>(
      start: shared.assumingMemoryBound(to: ImageCatalogRecord.self), count: 1)
    let buckets = UnsafeMutableBufferPointer<Int32>(
      start: shared.assumingMemoryBound(to: Int32.self), count: 1)

    if let invalid = ImageCatalog(records: records, buckets: buckets) {
      XCTFail("overlapping catalog storage made a catalog")
      _ = invalid.count
    }
    XCTAssertEqual(shared.load(as: UInt8.self), 0xaa)
  }

  func testInstalledBytesOverlappingCatalogStorageAreInvalidBeforeAnyWrite() throws {
    let fixture = try CatalogFixture(capacity: 1, buckets: 1)
    var catalog = try fixture.catalog()
    let validName = fixture.name("Kit")
    let validFile = UnsafeRawBufferPointer(fixture.file)
    let overlappingName = UnsafeRawBufferPointer(start: fixture.records.baseAddress, count: 8)
    let overlappingFile = UnsafeRawBufferPointer(start: fixture.buckets.baseAddress, count: 4)
    let beforeName = (0..<overlappingName.count).map { overlappingName[$0] }
    let beforeFile = (0..<overlappingFile.count).map { overlappingFile[$0] }

    XCTAssertEqual(catalog.insert(name: overlappingName, file: validFile), .invalid)
    XCTAssertEqual(catalog.insert(name: validName, file: overlappingFile), .invalid)
    XCTAssertEqual(catalog.count, 0)
    XCTAssertTrue(catalog.validate())
    XCTAssertEqual((0..<overlappingName.count).map { overlappingName[$0] }, beforeName)
    XCTAssertEqual((0..<overlappingFile.count).map { overlappingFile[$0] }, beforeFile)
  }

  func testAnImageIsJudgedOnceAndEveryLaterLoadSharesTheAnswer() throws {
    let fixture = try CatalogFixture(capacity: 4, buckets: 4)
    var catalog = try fixture.catalog()
    let file = UnsafeRawBufferPointer(fixture.file)
    XCTAssertEqual(catalog.insert(name: fixture.name("Kit"), file: file), .inserted(0))
    XCTAssertEqual(catalog.insert(name: fixture.name("Kit"), file: file), .duplicate)

    guard case .absent = open(&catalog, "Other") else { return XCTFail("found a stranger") }
    guard case .judge(let first, let work) = open(&catalog, "Kit") else {
      return XCTFail("the first load must judge")
    }
    XCTAssertEqual(work.file.baseAddress, file.baseAddress)
    XCTAssertNil(work.built)
    // A second process meanwhile neither judges nor gets an unjudged image.
    guard case .judging = open(&catalog, "Kit") else { return XCTFail("judged twice") }
    guard case .ready(let settled, let image) = catalog.settle(first, fixture.admitted(7, entitlements: 5))
    else { return XCTFail("admission was not kept") }
    XCTAssertEqual(image.built.token, 7)
    XCTAssertEqual(image.entitlements.mask, 5)

    guard case .ready(let second, let again) = open(&catalog, "Kit") else {
      return XCTFail("a judged image must be shared")
    }
    XCTAssertEqual(again.built.token, 7)
    XCTAssertEqual(again.entitlements.mask, 5)
    XCTAssertEqual(again.file.baseAddress, file.baseAddress)
    guard case .closed = catalog.close(settled) else { return XCTFail() }
    XCTAssertEqual(catalog.idleCount, 0, "still open in another process")
    guard case .closed = catalog.close(second) else { return XCTFail() }
    guard case .invalid = catalog.close(second) else { return XCTFail("closed twice") }
    XCTAssertEqual(catalog.idleCount, 1)
    XCTAssertTrue(catalog.validate())
  }

  func testARefusalIsKeptUntilWhatItWasJudgedAgainstChanges() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 2)
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Bad"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Bad") else { return XCTFail() }
    guard case .refused(.signatureInvalid, discard: nil) = catalog.settle(hold, .refused(.signatureInvalid))
    else { return XCTFail() }
    guard case .invalid = catalog.settle(hold, fixture.admitted(1)) else {
      return XCTFail("a settled hold settled again")
    }
    guard case .refused(.signatureInvalid) = open(&catalog, "Bad") else {
      return XCTFail("a refused image was judged again in the same epoch")
    }
    catalog.advanceEpoch()
    guard case .judge(let retry, _) = open(&catalog, "Bad") else {
      return XCTFail("a new revocation list must be applied")
    }
    guard case .ready = catalog.settle(retry, fixture.admitted(3)) else { return XCTFail() }
    XCTAssertTrue(catalog.validate())
  }

  func testAJudgementOvertakenByANewEpochIsNotTheNewEpochsAnswer() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 2)
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Kit"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Kit") else { return XCTFail() }
    // The revocation list changes while the image is being judged against
    // the old one.
    catalog.advanceEpoch()
    guard case .ready(let stale, _) = catalog.settle(hold, fixture.admitted(1)) else {
      return XCTFail()
    }
    guard case .judge(let again, _) = open(&catalog, "Kit") else {
      return XCTFail("an answer made under the old list stood for the new one")
    }
    guard case .refused(.signatureInvalid, discard: nil) = catalog.settle(again, .refused(.signatureInvalid))
    else { return XCTFail() }
    guard case .refused(.signatureInvalid) = open(&catalog, "Kit") else { return XCTFail() }
    _ = catalog.close(stale)
    XCTAssertTrue(catalog.validate())
  }

  func testRevocationStopsNewLoadsAndFreesTheImageWhenItsLastProcessLeaves() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 2)
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Kit"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Kit"),
      case .ready(let running, _) = catalog.settle(hold, fixture.admitted(9))
    else { return XCTFail() }

    catalog.advanceEpoch()
    guard case .judge(let rejudge, let work) = open(&catalog, "Kit") else {
      return XCTFail("the image must be judged against the new list")
    }
    XCTAssertEqual(work.built?.token, 9, "what running processes use is offered for reuse")
    guard case .refused(.signatureInvalid, discard: nil) = catalog.settle(rejudge, .refused(.signatureInvalid))
    else { return XCTFail("the running process still uses what was built") }
    guard case .refused(.signatureInvalid) = open(&catalog, "Kit") else { return XCTFail() }
    guard case .discard(let freed) = catalog.close(running) else {
      return XCTFail("the last process left a revoked image built")
    }
    XCTAssertEqual(freed.token, 9)
    XCTAssertEqual(catalog.idleCount, 0)
    XCTAssertTrue(catalog.validate())
  }

  func testReadmissionInANewEpochKeepsWhatWasBuilt() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 2)
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Kit"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Kit"),
      case .ready(let first, _) = catalog.settle(hold, fixture.admitted(4))
    else { return XCTFail() }
    _ = catalog.close(first)
    catalog.advanceEpoch()
    guard case .judge(let rejudge, let work) = open(&catalog, "Kit"), let kept = work.built else {
      return XCTFail("an idle image of an earlier epoch is judged again with its built state")
    }
    XCTAssertEqual(catalog.idleCount, 0)
    guard case .ready(let second, let image) = catalog.settle(
      rejudge, .admitted(fixture.image, KernelEntitlements(mask: 0), kept))
    else { return XCTFail() }
    XCTAssertEqual(image.built.token, 4)
    _ = catalog.close(second)
    XCTAssertEqual(catalog.idleCount, 1)
    XCTAssertTrue(catalog.validate())
  }

  func testAnAbandonedJudgementRecordsNothingAndTheNextLoadJudges() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 2)
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Kit"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Kit") else { return XCTFail() }
    guard case .closed = catalog.abandon(hold) else { return XCTFail("nothing was built yet") }
    // The hold is spent, and nothing is held against the image.
    guard case .invalid = catalog.abandon(hold) else { return XCTFail("abandoned twice") }
    guard case .invalid = catalog.close(hold) else { return XCTFail("closed after abandoning") }
    guard case .judge(let again, let work) = open(&catalog, "Kit") else {
      return XCTFail("the next load must judge")
    }
    XCTAssertNil(work.built)
    guard case .ready(let ready, _) = catalog.settle(again, fixture.admitted(4)) else {
      return XCTFail()
    }
    // A settled image is not abandoned: its hold stays an open of it.
    guard case .invalid = catalog.abandon(ready) else { return XCTFail("abandoned an answer") }

    // A judgement abandoned in a later epoch leaves what the processes
    // still running the image share, for the load after it.
    catalog.advanceEpoch()
    guard case .judge(let rejudge, let kept) = open(&catalog, "Kit"), kept.built?.token == 4 else {
      return XCTFail("an image of an earlier epoch is judged again with its built state")
    }
    guard case .closed = catalog.abandon(rejudge) else { return XCTFail("still open elsewhere") }
    guard case .judge(let third, let last) = open(&catalog, "Kit") else { return XCTFail() }
    XCTAssertEqual(last.built?.token, 4)
    guard case .ready(let final, _) = catalog.settle(third, fixture.admitted(4)) else {
      return XCTFail()
    }
    _ = catalog.close(final)
    _ = catalog.close(ready)
    XCTAssertEqual(catalog.idleCount, 1)
    XCTAssertTrue(catalog.validate())
  }

  func testReclaimTakesTheLongestUnusedImageAndNeverAnOpenOne() throws {
    let fixture = try CatalogFixture(capacity: 4, buckets: 2)
    var catalog = try fixture.catalog()
    var holds: [ImageCatalogHold] = []
    for (at, name) in ["A", "B", "C"].enumerated() {
      _ = catalog.insert(name: fixture.name(name), file: UnsafeRawBufferPointer(fixture.file))
      guard case .judge(let hold, _) = open(&catalog, name),
        case .ready(let ready, _) = catalog.settle(hold, fixture.admitted(UInt64(at + 1)))
      else { return XCTFail() }
      holds.append(ready)
    }
    XCTAssertNil(catalog.reclaim(), "every image is open")
    _ = catalog.close(holds[1])
    _ = catalog.close(holds[0])
    XCTAssertEqual(catalog.reclaim()?.token, 2)
    XCTAssertEqual(catalog.reclaim()?.token, 1)
    XCTAssertNil(catalog.reclaim())
    guard case .judge = open(&catalog, "B") else {
      return XCTFail("a reclaimed image is judged again")
    }
    XCTAssertTrue(catalog.validate())
  }

  func testRemovalFreesTheNameAtOnceAndTheImageWithItsLastClose() throws {
    let fixture = try CatalogFixture(capacity: 2, buckets: 1)
    var catalog = try fixture.catalog()
    let file = UnsafeRawBufferPointer(fixture.file)
    _ = catalog.insert(name: fixture.name("Kit"), file: file)
    _ = catalog.insert(name: fixture.name("Idle"), file: file)
    XCTAssertEqual(catalog.insert(name: fixture.name("More"), file: file), .full)
    guard case .judge(let hold, _) = open(&catalog, "Kit"),
      case .ready(let running, _) = catalog.settle(hold, fixture.admitted(1)),
      case .judge(let other, _) = open(&catalog, "Idle"),
      case .ready(let idle, _) = catalog.settle(other, fixture.admitted(2))
    else { return XCTFail() }
    _ = catalog.close(idle)

    guard case .removed(discard: let freed) = remove(&catalog, "Idle") else { return XCTFail() }
    XCTAssertEqual(freed?.token, 2)
    guard case .invalid = catalog.close(idle) else { return XCTFail("a stale hold was honoured") }
    guard case .withdrawn = remove(&catalog, "Kit") else { return XCTFail() }
    guard case .absent = remove(&catalog, "Kit") else { return XCTFail() }
    guard case .absent = open(&catalog, "Kit") else { return XCTFail("a removed image loaded") }
    XCTAssertEqual(catalog.count, 0)
    // The name is free for the train's replacement while the old image runs.
    XCTAssertEqual(catalog.insert(name: fixture.name("Kit"), file: file), .inserted(1))
    XCTAssertEqual(catalog.insert(name: fixture.name("Next"), file: file), .full)
    guard case .discard(let last) = catalog.close(running) else { return XCTFail() }
    XCTAssertEqual(last.token, 1)
    XCTAssertEqual(catalog.insert(name: fixture.name("Next"), file: file), .inserted(0))
    XCTAssertTrue(catalog.validate())
  }

  func testTheProcessScaleIsJudgedPerProcessOnTheSharedImage() throws {
    // An image compiled for a fixed vector scale is shared by the processes
    // of that scale and refused, with its entitlements unspent, to others.
    let features =
      "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
      .split(separator: " ").map(String.init)
    let fixture = try CatalogFixture(
      capacity: 1, buckets: 1, target: targetNote("aarch64.base", features.sorted(), 1))
    var catalog = try fixture.catalog()
    _ = catalog.insert(name: fixture.name("Kit"), file: UnsafeRawBufferPointer(fixture.file))
    guard case .judge(let hold, _) = open(&catalog, "Kit"),
      case .ready(_, let image) = catalog.settle(hold, fixture.admitted(1, entitlements: 3))
    else { return XCTFail() }
    guard case .admitted(_, let grants) = image.admission(
      machine: ElfMachine.aarch64, processVScale: 1)
    else { return XCTFail("refused to a process of the image's scale") }
    XCTAssertEqual(grants.mask, 3)
    for scale: UInt8? in [nil, 2] {
      guard case .refused(.incompatibleProcessVScale) = image.admission(
        machine: ElfMachine.aarch64, processVScale: scale)
      else { return XCTFail("admitted at scale \(String(describing: scale))") }
    }
  }

  func testBuildingRefusesStorageSmallerThanTheRequirement() throws {
    let fixture = try CatalogFixture(capacity: 1, buckets: 1)
    let file = UnsafeRawBufferPointer(fixture.file)
    let need = try XCTUnwrap(imageCatalogRequirement(fixture.image, file: file, framework: false))
    let short = UnsafeMutableBufferPointer(rebasing: fixture.nodes[..<(need.pageNodes - 1)])
    XCTAssertNil(
      buildCatalogImage(
        fixture.image, file: file, machine: ElfMachine.aarch64,
        storage: ImageCatalogStorage(pageNodes: short, exports: nil), token: 1))
    // Built for another machine's page size, the code would be unmappable.
    XCTAssertNil(
      buildCatalogImage(
        fixture.image, file: file, machine: ElfMachine.x64,
        storage: ImageCatalogStorage(pageNodes: fixture.nodes, exports: nil), token: 1))
  }

  func testOpeningCostsTheSameAmongAMillionFrameworks() throws {
    // Section 7.2: a load of a cached image is a lookup. With a million
    // frameworks installed and open, an open and a close are measured
    // against the same pair in a catalog of a thousand.
    func cost(_ frameworks: Int) throws -> Double {
      let fixture = try CatalogFixture(capacity: frameworks, buckets: 1 << 20)
      var catalog = try fixture.catalog()
      let file = UnsafeRawBufferPointer(fixture.file)
      let names = UnsafeMutableRawBufferPointer.allocate(byteCount: frameworks * 8, alignment: 8)
      defer { names.deallocate() }
      for at in 0..<frameworks {
        names.storeBytes(of: UInt64(at) &* 0x9e37_79b9_7f4a_7c15, toByteOffset: at * 8, as: UInt64.self)
        let name = UnsafeRawBufferPointer(rebasing: names[at * 8..<at * 8 + 8])
        guard case .inserted = catalog.insert(name: name, file: file),
          case .judge(let hold, _) = catalog.open(module: name),
          case .ready(let ready, _) = catalog.settle(hold, fixture.admitted(UInt64(at + 1)))
        else { throw CatalogFixtureError.storageRefused }
        _ = catalog.close(ready)
      }
      let rounds = 200_000
      var best = UInt64.max
      for _ in 0..<3 {
        var state: UInt64 = 0x1234_5678
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds {
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          let at = Int(state >> 33) % frameworks
          let name = UnsafeRawBufferPointer(rebasing: names[at * 8..<at * 8 + 8])
          guard case .ready(let hold, _) = catalog.open(module: name) else {
            XCTFail("lost a framework")
            return 0
          }
          _ = catalog.close(hold)
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertEqual(catalog.count, frameworks)
      XCTAssertEqual(catalog.idleCount, frameworks)
      return Double(best) / Double(rounds)
    }
    let small = try cost(1_000)
    let large = try cost(1_000_000)
    print("ImageCatalog open+close: \(small) ns among 1e3, \(large) ns among 1e6")
    // Cache misses make the large table slower per probe, never a thousand
    // times: a scan of the names would be.
    XCTAssertLessThan(large, max(small, 20) * 60, "an open must not grow with the catalog")
  }
}
