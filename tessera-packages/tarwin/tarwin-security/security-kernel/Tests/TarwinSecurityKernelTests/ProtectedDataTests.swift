import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// Sections 25.2 and 25.2.1 over any architecture's protected pages:
/// code-signing state, entitlement records and the rights of resources
/// change only through the gated writer of the CPU that stores.
final class KernelProtectedDataTests: XCTestCase {
  private func name(
    _ data: KernelProtectedData<ModelPort>, _ n: UInt64
  ) throws -> CodeSigningReference {
    guard
      case .named(let image) = data.nameImage(
        source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26)
    else { throw XCTSkip("image \(n) was not named") }
    return image
  }

  func testAnImageExecutesOnlyBetweenMarkingAndUnload() throws {
    let fixture = try XCTUnwrap(Fixture())
    let (port, data) = (fixture.port, fixture.data)
    try port.run(cpu: 0) {
      guard
        case .named(let image) = data.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      XCTAssertEqual(data.markExecutable(image), .written)
      XCTAssertTrue(data.permitsExecution(image, identity: identity(1)))
      XCTAssertFalse(data.permitsExecution(image, identity: identity(2)))
      XCTAssertEqual(data.liveImageCount, 1)

      XCTAssertEqual(data.invalidate(image), .written)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      // An invalid image never becomes executable again.
      XCTAssertNotEqual(data.markExecutable(image), .written)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))

      XCTAssertEqual(data.unload(image), .written)
      XCTAssertNil(data.record(of: image))
      XCTAssertEqual(data.liveImageCount, 0)
      // The slot's next image is another instance: the old reference names
      // nothing.
      let next = try name(data, 1)
      XCTAssertEqual(data.markExecutable(next), .written)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      XCTAssertTrue(data.permitsExecution(next, identity: identity(1)))
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
    XCTAssertEqual(port.refusedStores, 0)
  }

  func testAFullTableRefusesAndFreesOnUnload() throws {
    let fixture = try XCTUnwrap(Fixture(images: 3))
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      let images = try (1...3).map { try name(data, UInt64($0)) }
      XCTAssertEqual(Set(images.map(\.slot)).count, 3)
      guard
        case .full = data.nameImage(
          source: .verifiedImage, identity: identity(9), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("a full table named an image") }
      XCTAssertEqual(data.unload(images[1]), .written)
      let again = try name(data, 9)
      XCTAssertEqual(again.slot, images[1].slot)
      XCTAssertNotEqual(again.generation, images[1].generation)
    }
  }

  func testEntitlementsOnlyNarrow() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    fixture.port.run(cpu: 0) {
      let hypervisor = KernelEntitlement.hypervisor
      let signed = KernelEntitlements(mask: ~0)
      guard
        case .installed(let slot) = data.installEntitlements(
          owner: 77, signed: signed, jobCeiling: ~0)
      else { return XCTFail("not installed") }
      XCTAssertTrue(data.granted(hypervisor, slot: slot, owner: 77))
      // Another process asking through the same slot is granted nothing.
      XCTAssertFalse(data.granted(hypervisor, slot: slot, owner: 78))
      XCTAssertEqual(data.entitlements(slot: slot, owner: 78).mask, 0)

      XCTAssertEqual(data.narrowEntitlements(slot: slot, owner: 77, jobCeiling: 0), .written)
      XCTAssertFalse(data.granted(hypervisor, slot: slot, owner: 77))
      // Raising the ceiling again gives nothing back.
      _ = data.narrowEntitlements(slot: slot, owner: 77, jobCeiling: ~0)
      XCTAssertFalse(data.granted(hypervisor, slot: slot, owner: 77))

      XCTAssertEqual(data.removeEntitlements(slot: slot, owner: 77), .written)
      XCTAssertEqual(data.liveProcessCount, 0)
      XCTAssertEqual(data.entitlements(slot: slot, owner: 77).mask, 0)
    }
  }

  func testNoResourceIsMadeAfterTheDirectoryIsSealed() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    fixture.port.run(cpu: 0) {
      XCTAssertEqual(data.createResourceDetailed(kind: 2, object: 50, rights: 0x3), .created)
      XCTAssertEqual(data.resourceObject(kind: 2), 50)
      XCTAssertEqual(data.resourceObject(kind: 1), 0)
      XCTAssertEqual(data.createResourceDetailed(kind: 2, object: 51, rights: 0x1), .duplicate)
      XCTAssertEqual(data.createResourceDetailed(kind: 1, object: 50, rights: 0x1), .duplicate)
      XCTAssertEqual(data.createResourceDetailed(kind: 9, object: 51, rights: 0x1), .invalidInput)
      XCTAssertTrue(data.resourcePermits(kind: 2, object: 50, handleRights: 0x3, required: 0x1))
      XCTAssertFalse(data.resourcePermits(kind: 1, object: 50, handleRights: 0x3, required: 0x1))
      XCTAssertEqual(data.sealResources(), .written)
      XCTAssertTrue(data.resourcesSealed)
      XCTAssertEqual(data.createResourceDetailed(kind: 3, object: 51, rights: 0x1), .sealed)
      XCTAssertNotEqual(data.createResource(kind: 3, object: 51, rights: 0x1), .written)
      XCTAssertEqual(data.resourceObject(kind: 3), 0)
      XCTAssertEqual(data.resourceRights(kind: 3, object: 51), 0)
      XCTAssertEqual(data.narrowResource(kind: 2, object: 50, to: 0x1), .written)
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 50, handleRights: 0x3, required: 0x1))
      XCTAssertEqual(data.destroyResource(kind: 2, object: 50), .written)
      XCTAssertEqual(data.resourceRights(kind: 2, object: 50), 0)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// Boot resource admission records the train's fixed resources and seals
  /// the directory in one store decision; later creation is boot-policy
  /// refusal rather than a raced write.
  func testBootResourcesAdmitExactlyAndSeal() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      let bootResources = [
        ProtectedBootResource(kind: 1, object: 40, rights: 0x0f),
        ProtectedBootResource(kind: 2, object: 50, rights: 0x03),
      ]
      bootResources.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .admitted(count: 2))
      }
      XCTAssertTrue(data.resourcesSealed)
      XCTAssertEqual(data.resourceObject(kind: 1), 40)
      XCTAssertEqual(data.resourceObject(kind: 2), 50)
      XCTAssertTrue(data.resourcePermits(kind: 1, object: 40, handleRights: 0x0f, required: 0x01))
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 50, handleRights: 0x0f, required: 0x01))
      XCTAssertEqual(data.createResourceDetailed(kind: 3, object: 60, rights: 1), .sealed)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// A store attempted while boot admission holds the protected-data lock is
  /// refused rather than interleaving another create before the seal.
  func testNoStoreInterleavesBootResourceAdmission() throws {
    let fixture = try XCTUnwrap(Fixture())
    let (port, data) = (fixture.port, fixture.data)
    try port.run(cpu: 0) {
      var nested: GatedWriteOutcome?
      port.whileAliasOpens = {
        port.whileAliasOpens = nil
        nested = data.createResource(kind: 3, object: 60, rights: 1)
      }
      let bootResources = [ProtectedBootResource(kind: 1, object: 40, rights: 1)]
      bootResources.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .admitted(count: 1))
      }
      XCTAssertEqual(nested, .busy)
      XCTAssertEqual(data.resourceObject(kind: 3), 0)
      XCTAssertTrue(data.resourcesSealed)
    }
  }

  /// Malformed or self-contradictory boot input is proved as input before
  /// the first create, so it neither records a resource nor seals the page.
  func testBootResourceInputFailuresWriteNothing() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    fixture.port.run(cpu: 0) {
      let zeroObject = [
        ProtectedBootResource(kind: 1, object: 40, rights: 1),
        ProtectedBootResource(kind: 2, object: 0, rights: 1),
      ]
      zeroObject.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .invalidInput(index: 1))
      }

      let duplicateKind = [
        ProtectedBootResource(kind: 1, object: 40, rights: 1),
        ProtectedBootResource(kind: 1, object: 41, rights: 1),
      ]
      duplicateKind.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .duplicateInput(index: 1))
      }

      let duplicateObject = [
        ProtectedBootResource(kind: 1, object: 40, rights: 1),
        ProtectedBootResource(kind: 2, object: 40, rights: 1),
      ]
      duplicateObject.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .duplicateInput(index: 1))
      }

      let tooWide = [ProtectedBootResource(kind: 1, object: 40, rights: 0x100)]
      tooWide.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .invalidInput(index: 0))
      }

      let tooMany = [ProtectedBootResource](
        repeating: ProtectedBootResource(kind: 0, object: 40, rights: 1), count: 5)
      tooMany.withUnsafeBufferPointer { input in
        XCTAssertEqual(data.admitBootResources(input), .tooManyResources)
      }

      XCTAssertFalse(data.resourcesSealed)
      XCTAssertEqual(data.resourceObject(kind: 1), 0)
      XCTAssertEqual(data.resourceObject(kind: 2), 0)
    }
  }

  /// Boot-resource input overlapping the protected run is a write-nothing
  /// refusal: the creation loop rereads input after writes have begun, so
  /// overlapping bytes could be overwritten between validation and copy.
  func testBootResourceInputOverlappingTheProtectedRunIsRefused() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      let protectedRun = try XCTUnwrap(fixture.port.protectedRunBytes)
      let input = UnsafeBufferPointer<ProtectedBootResource>(
        start: protectedRun.baseAddress!.assumingMemoryBound(to: ProtectedBootResource.self),
        count: 2)
      XCTAssertEqual(data.admitBootResources(input), .inputOverlapsProtectedRun)
      XCTAssertFalse(data.resourcesSealed)
      XCTAssertEqual(data.resourceObject(kind: 1), 0)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// Boot-resource input overlapping protected-data control memory is also
  /// a write-nothing refusal: taking the store lock would overwrite the
  /// input before validation.
  func testBootResourceInputOverlappingControlMemoryIsRefused() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    try fixture.port.run(cpu: 0) {
      let input = UnsafeBufferPointer<ProtectedBootResource>(
        start: fixture.inputOverlappingControlMemory.baseAddress!
          .assumingMemoryBound(to: ProtectedBootResource.self),
        count: 1)
      XCTAssertEqual(data.admitBootResources(input), .inputOverlapsControlMemory)
      XCTAssertFalse(data.resourcesSealed)
      XCTAssertEqual(data.resourceObject(kind: 1), 0)
      XCTAssertFalse(fixture.port.interruptsMasked)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  /// A thread that runs on no CPU has no alias: it reads, and stores
  /// nothing.
  func testAThreadOnNoCPUStoresNothing() throws {
    let fixture = try XCTUnwrap(Fixture())
    let data = fixture.data
    let image = try fixture.port.run(cpu: 0) { () -> CodeSigningReference in
      let image = try name(data, 5)
      XCTAssertEqual(data.markExecutable(image), .written)
      return image
    }
    XCTAssertEqual(data.invalidate(image), .aliasOpenFailed)
    XCTAssertEqual(data.unload(image), .aliasOpenFailed)
    XCTAssertEqual(
      data.nameImage(
        source: .verifiedImage, identity: identity(6), canonicalByteCount: 0x4000, train: 26),
      .refused(.aliasOpenFailed))
    XCTAssertEqual(
      data.installEntitlements(owner: 1, signed: KernelEntitlements(mask: 1), jobCeiling: ~0),
      .refused(.aliasOpenFailed))
    XCTAssertEqual(
      data.createResourceDetailed(kind: 1, object: 9, rights: 1),
      .storeFailed(.aliasOpenFailed))
    XCTAssertEqual(data.resourceObject(kind: 1), 0)
    XCTAssertEqual(data.liveImageCount, 1)
    XCTAssertTrue(data.permitsExecution(image, identity: identity(5)))
  }

  /// A store begun on a CPU that is inside a store (here from the port's
  /// alias hook, as an exception taken during the write would) is refused
  /// rather than waiting for the lock its own CPU holds.
  func testAStoreInsideAStoreOnTheSameCPUIsRefused() throws {
    let fixture = try XCTUnwrap(Fixture())
    let (port, data) = (fixture.port, fixture.data)
    try port.run(cpu: 0) {
      let image = try name(data, 1)
      let other = try name(data, 2)
      var inner: [GatedWriteOutcome] = []
      var innerCount: Int?? = nil
      port.whileAliasOpens = {
        port.whileAliasOpens = nil
        inner.append(data.markExecutable(other))
        innerCount = data.liveImageCount
      }
      XCTAssertEqual(data.markExecutable(image), .written)
      XCTAssertEqual(inner, [.busy])
      XCTAssertEqual(innerCount, .some(nil))
      XCTAssertTrue(data.permitsExecution(image, identity: identity(1)))
      XCTAssertFalse(data.permitsExecution(other, identity: identity(2)))
      XCTAssertFalse(port.interruptsMasked)
      // The gate is usable afterwards.
      XCTAssertEqual(data.markExecutable(other), .written)
    }
  }

  /// An alias that cannot be closed leaves its CPU masked and ends every
  /// store on every CPU (section 25.2.1: nothing runs beside an open
  /// alias).
  func testAnAliasLeftOpenEndsAllStores() throws {
    let fixture = try XCTUnwrap(Fixture(cpus: 2))
    let (port, data) = (fixture.port, fixture.data)
    let image = try port.run(cpu: 0) { try name(data, 1) }
    port.run(cpu: 1) {
      port.closeFails = true
      XCTAssertEqual(data.markExecutable(image), .aliasCloseFailed)
      XCTAssertTrue(port.interruptsMasked)
      XCTAssertTrue(data.aliasLeftOpen)
      XCTAssertEqual(data.invalidate(image), .aliasCloseFailed)
    }
    port.closeFails = false
    port.run(cpu: 0) {
      XCTAssertEqual(data.unload(image), .aliasCloseFailed)
      XCTAssertEqual(
        data.nameImage(
          source: .verifiedImage, identity: identity(2), canonicalByteCount: 0x4000, train: 26),
        .refused(.aliasCloseFailed))
      XCTAssertEqual(data.createResource(kind: 1, object: 9, rights: 1), .aliasCloseFailed)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertNotNil(data.record(of: image))
    }
  }

  func testTheRunMustHoldTheTables() throws {
    let layout = try XCTUnwrap(
      ProtectedDataLayout(imageCapacity: 100, processCapacity: 300, pageWordCount: 512))
    // Tables start on page boundaries and do not overlap.
    XCTAssertEqual(layout.entitlementFirstWord % 512, 0)
    XCTAssertEqual(layout.resourceFirstWord % 512, 0)
    XCTAssertGreaterThanOrEqual(layout.entitlementFirstWord, 100 * CodeSigningRecord.wordCount)
    XCTAssertGreaterThanOrEqual(
      layout.resourceFirstWord - layout.entitlementFirstWord, 300 * EntitlementRecord.wordCount)
    XCTAssertNil(ProtectedDataLayout(imageCapacity: 0, processCapacity: 1, pageWordCount: 512))
    XCTAssertNil(ProtectedDataLayout(imageCapacity: 1, processCapacity: 1, pageWordCount: 7))

    // A run one page short is refused.
    let port = ModelPort(cpuCount: 1, pageCount: layout.wordCount / 512 - 1)
    let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
    let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 100)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 300)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: 1)
    defer {
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
    }
    XCTAssertNil(
      KernelProtectedData(
        port: port, resources: resourceLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers))
  }

  /// State, free-chain backing and writer objects are independent security
  /// evidence. Aliasing them is refused before initialization writes anything.
  func testOverlappingControlStorageRefusesBeforeWriting() throws {
    let layout = try XCTUnwrap(
      ProtectedDataLayout(imageCapacity: 4, processCapacity: 4, pageWordCount: 512))
    let port = ModelPort(cpuCount: 1, pageCount: layout.wordCount / 512)
    let byteCount = max(4096, MemoryLayout<ProtectedDataState>.stride)
    let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
    for index in overlapping.indices { overlapping[index] = 0 }
    let before = Array(UnsafeRawBufferPointer(overlapping))
    defer { overlapping.deallocate() }

    let state = overlapping.baseAddress!.assumingMemoryBound(to: ProtectedDataState.self)
    let imageLinks = UnsafeMutableBufferPointer<UInt32>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: UInt32.self), count: 5)
    let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 5)
    let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: 1)
    defer {
      processLinks.deallocate()
      writers.deallocate()
    }

    XCTAssertNil(
      KernelProtectedData(
        port: port, resources: resourceLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers))
    XCTAssertEqual(Array(UnsafeRawBufferPointer(overlapping)), before)
  }

  /// Several CPUs load and unload images and start and end processes at
  /// once: no slot ever names two things, and nothing is lost.
  func testStoresFromSeveralCPUsAreOrdered() throws {
    let cpus = 4
    let rounds = 2_000
    let fixture = try XCTUnwrap(Fixture(cpus: cpus, images: cpus, processes: cpus))
    let (port, data) = (fixture.port, fixture.data)
    let failures = Failures()
    let group = DispatchGroup()
    for cpu in 0..<cpus {
      let thread = Thread {
        port.run(cpu: cpu) {
          for round in 0..<rounds {
            let n = UInt64(cpu * rounds + round + 1)
            guard
              case .named(let image) = data.nameImage(
                source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000,
                train: 26),
              data.markExecutable(image) == .written,
              data.permitsExecution(image, identity: identity(n)),
              case .installed(let slot) = data.installEntitlements(
                owner: n, signed: KernelEntitlements(mask: n | 1), jobCeiling: ~0),
              data.entitlements(slot: slot, owner: n).mask == n | 1,
              data.removeEntitlements(slot: slot, owner: n) == .written,
              data.unload(image) == .written
            else {
              failures.add("cpu \(cpu) round \(round)")
              return
            }
          }
        }
        group.leave()
      }
      group.enter()
      thread.start()
    }
    group.wait()
    XCTAssertEqual(failures.all, [])
    port.run(cpu: 0) {
      XCTAssertEqual(data.liveImageCount, 0)
      XCTAssertEqual(data.liveProcessCount, 0)
    }
    XCTAssertEqual(port.refusedStores, 0)
  }
}

final class Failures: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String] = []
  func add(_ value: String) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }
  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}
