import TarwinMM
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

/// Fixed production backing-provider storage for restoration tests. The swap
/// image is test backing store bytes; compression, authentication, ledger
/// generations and object restoration are the production components.
private final class RestoreBackingProviderHarness {
  let poolBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  let compressedSlots = UnsafeMutableBufferPointer<CompressedSlot>.allocate(capacity: 4)
  let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 4)
  let swapImage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
  let frameScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096 + 512)
  let compressedScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
  let nonceScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
  let tableEntries = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4096)
  let poolPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
  let keyPointer = UnsafeMutablePointer<BootSwapKey>.allocate(capacity: 1)
  let tablePointer = UnsafeMutablePointer<PageMatchTable>.allocate(capacity: 1)
  let workspacePointer = UnsafeMutablePointer<ZstdWorkspace>.allocate(capacity: 1)
  let providers: MemoryBackingProviders

  init?() {
    poolBytes.initializeMemory(as: UInt8.self, repeating: 0)
    compressedSlots.initialize(repeating: CompressedSlot())
    swapSlots.initialize(repeating: SwapSlot())
    swapImage.initializeMemory(as: UInt8.self, repeating: 0)
    keyBytes.initialize(repeating: 0x53)
    frameScratch.initialize(repeating: 0)
    compressedScratch.initialize(repeating: 0)
    nonceScratch.initialize(repeating: 0)
    tableEntries.initialize(repeating: 0)
    let poolStorage = UnsafeMutableBufferPointer(
      start: poolBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: poolBytes.count)
    guard let pool = CompressedSegment(
      identity: 41, storage: poolStorage, slots: compressedSlots),
      let key = BootSwapKey(key: keyBytes),
      let table = PageMatchTable(tableEntries)
    else { return nil }
    poolPointer.initialize(to: consume pool)
    ledgerPointer.initialize(to: SwapLedger(slots: swapSlots))
    keyPointer.initialize(to: consume key)
    tablePointer.initialize(to: table)
    workspacePointer.initialize(to: ZstdWorkspace())
    let ledger = ledgerPointer
    let image = swapImage
    let stride = 4096
    providers = MemoryBackingProviders(
      compressedPool: poolPointer, swapLedger: ledgerPointer,
      swapKey: UnsafePointer(keyPointer),
      frameScratch: frameScratch, compressedScratch: compressedScratch,
      nonceScratch: nonceScratch,
      swapInput: { slot in
        guard slot >= 0, slot < 4, let metadata = ledger.pointee.metadata(slot),
          let base = image.baseAddress
        else { return nil }
        return UnsafeRawBufferPointer(
          start: base + slot * stride, count: metadata.compressedBytes)
      },
      swapOutput: { slot in
        guard slot >= 0, slot < 4, let base = image.baseAddress else { return nil }
        return UnsafeMutableBufferPointer(
          start: (base + slot * stride).assumingMemoryBound(to: UInt8.self), count: stride)
      },
      matchTable: tablePointer, zstdWorkspace: workspacePointer)
  }

  deinit {
    workspacePointer.deinitialize(count: 1)
    workspacePointer.deallocate()
    tablePointer.deinitialize(count: 1)
    tablePointer.deallocate()
    keyPointer.deinitialize(count: 1)
    keyPointer.deallocate()
    ledgerPointer.deinitialize(count: 1)
    ledgerPointer.deallocate()
    poolPointer.deinitialize(count: 1)
    poolPointer.deallocate()
    tableEntries.deinitialize()
    tableEntries.deallocate()
    nonceScratch.deinitialize()
    nonceScratch.deallocate()
    compressedScratch.deinitialize()
    compressedScratch.deallocate()
    frameScratch.deinitialize()
    frameScratch.deallocate()
    keyBytes.deinitialize()
    keyBytes.deallocate()
    swapImage.deallocate()
    swapSlots.deinitialize()
    swapSlots.deallocate()
    compressedSlots.deinitialize()
    compressedSlots.deallocate()
    poolBytes.deallocate()
  }
}

final class VirtRestoreHandoffTests: XCTestCase {
  private func withRestoreFixture(
    swapped: Bool,
    _ body: (borrowing MemoryComposition, MemoryObjectHandle, VirtBackingIdentity) -> Void
  ) {
    guard let backing = RestoreBackingProviderHarness() else {
      XCTFail("backing harness")
      return
    }
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
    var memoryIndex = MemoryObjectSpaceIndex()
    var bindings: [MemoryComposition.Binding] = []
    var internalObjects: [MemoryComposition.InternalObject] = []
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
    defer { memory.deallocate() }

    objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: memory, count: 4 * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
            let object = space.create(kind: .anonymous, pages: 1)
          else {
            XCTFail("memory object space setup")
            return
          }
          var first: UInt8 = 0x33
          XCTAssertTrue(withUnsafeBytes(of: &first) {
            space.write(object, offset: 0, from: $0)
          })
          XCTAssertTrue(space.compressPage(
            object, page: 0, tagged: false, scratch: backing.compressedScratch,
            pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee))
          XCTAssertEqual(space.faultBacking(object, page: 0), .compressed)
          if swapped {
            XCTAssertTrue(space.swapOutCompressedPage(
              object, page: 0, ledger: &backing.ledgerPointer.pointee,
              key: backing.keyPointer.pointee, pool: &backing.poolPointer.pointee,
              compressedScratch: backing.compressedScratch,
              swapOutput: backing.providers.swapOutput,
              nonceScratch: backing.nonceScratch))
            XCTAssertEqual(space.faultBacking(object, page: 0), .swapped)
          }
          guard let before = space.backingIdentity(of: object, page: 0) else {
            XCTFail("serialized backing identity")
            return
          }
          let expected = virtBackingIdentity(of: before, object: object, page: 0)
          bindings.withUnsafeMutableBufferPointer { bindingBuffer in
            internalObjects.withUnsafeMutableBufferPointer { internalBuffer in
              let composition = MemoryComposition(
                objects: space, bindings: bindingBuffer,
                internalObjects: internalBuffer,
                backingProviders: backing.providers)
              body(composition, object, expected)
            }
          }
        }
      }
    }
  }

  private func assertRestoredByte(_ composition: borrowing MemoryComposition, object: MemoryObjectHandle) {
    XCTAssertEqual(composition.objects.faultBacking(object, page: 0), .resident)
    var output: UInt8 = 0
    let read = withUnsafeMutableBytes(of: &output) {
      composition.objects.read(object, offset: 0, into: $0)
    }
    XCTAssertTrue(read)
    XCTAssertEqual(output, 0x33)
  }

  func testCompressedRestorationConsumesExactBackingAndReturnsResidentReplacement() {
    withRestoreFixture(swapped: false) { composition, object, expected in
      guard expected.backing.kind == .compressedBlock else {
        return XCTFail("fixture must begin compressed")
      }
      let completion = executeVirtRestoreCompletion(
        composition: composition, object: object, page: 0,
        expectedIdentity: expected, operation: .decompress)
      guard case .resolvedWithoutLease(let replacement, false) = completion else {
        return XCTFail("compressed restoration must resolve without a pager lease")
      }
      guard replacement.backing.kind == .residentFrame else {
        return XCTFail("replacement backing must be resident")
      }
      XCTAssertEqual(replacement.object, expected.object)
      XCTAssertEqual(replacement.page, expected.page)
      assertRestoredByte(composition, object: object)
    }
  }

  func testSwapRestorationConsumesExactGenerationAndReturnsResidentReplacement() {
    withRestoreFixture(swapped: true) { composition, object, expected in
      guard expected.backing.kind == .swapSlot else {
        return XCTFail("fixture must begin swapped")
      }
      let completion = executeVirtRestoreCompletion(
        composition: composition, object: object, page: 0,
        expectedIdentity: expected, operation: .swapIn)
      guard case .resolvedWithoutLease(let replacement, false) = completion else {
        return XCTFail("swap restoration must resolve without a pager lease")
      }
      guard replacement.backing.kind == .residentFrame else {
        return XCTFail("replacement backing must be resident")
      }
      assertRestoredByte(composition, object: object)
    }
  }

  func testStaleBackingIdentityFailsWithoutConsumingStorage() {
    withRestoreFixture(swapped: false) { composition, object, expected in
      let stale = VirtBackingIdentity(
        object: expected.object + 1, page: expected.page, backing: expected.backing)
      XCTAssertEqual(
        executeVirtRestoreCompletion(
          composition: composition, object: object, page: 0,
          expectedIdentity: stale, operation: .decompress),
        .failed)
      XCTAssertEqual(composition.objects.faultBacking(object, page: 0), .compressed)
    }
  }
}
