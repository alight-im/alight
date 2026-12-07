import Foundation
import TarwinABI
import TarwinMM
import TarwinSyscall
import XCTest

@testable import TarwinMemoryKernel

/// Kernel copies over logically tagged user memory (Tarwin section 13.11).
final class UserCopyTagTests: XCTestCase {
  private func tagged(_ address: UInt64, _ tag: UInt8) -> UInt64 {
    address | UInt64(tag & 15) << 56
  }

  /// The memory-object identity behind a user handle, for test arrangement
  /// only. Production callers never need it: validation is reached from the
  /// user mapping and follows the object through normal memory ownership.
  private func memoryObject(
    _ host: Host, _ client: inout Client, _ name: UInt64
  ) -> MemoryObjectHandle? {
    var object: MemoryObjectHandle? = nil
    _ = client.calls.withObject(named: name, need: 0) { header in
      object = host.memory.pointee.memory.object(forKoid: header.pointee.koid)
    }
    return object
  }

  private func mapOneObject(
    _ host: Host, _ client: inout Client, pages: UInt64 = 1
  ) -> (name: UInt64, object: MemoryObjectHandle, base: UInt64) {
    let made = client.create(pages: pages)
    XCTAssertEqual(made.status, 0)
    let base = Host.mappingBase
    XCTAssertEqual(client.map(made.first, pages: pages, at: base).status, 0)
    guard let object = memoryObject(host, &client, made.first) else {
      fatalError("a created memory object has no object identity")
    }
    let zero = [UInt8(0)]
    for page in 0..<Int(pages) {
      XCTAssertTrue(zero.withUnsafeBytes {
        host.memory.pointee.memory.writeObject(
          object, offset: page * Int(Host.pageSize), from: $0)
      })
    }
    return (made.first, object, base)
  }

  func testKernelCopiesValidateLogicalMemoryTagsBeforeMovingBytes() {
    let host = Host()
    var client = Client(host)
    let (name, object, base) = mapOneObject(host, &client)
    XCTAssertTrue(host.memory.pointee.memory.objects.setMemoryTag(
      object, page: 0, granule: 0, tag: 5))
    host.memoryTaggingActive = true

    let written: UInt64 = 0x7153_9c21_e84d_00a7
    host.words[0] = written
    XCTAssertEqual(
      client.memory.call(TarwinCall.memoryWrite, [name, 0, tagged(base, 5), 8]).status, 0)

    host.words[0] = 0
    XCTAssertEqual(
      client.memory.call(TarwinCall.memoryRead, [name, 0, tagged(base, 5), 8]).status, 0)
    XCTAssertEqual(host.words[0], written)

    // A mismatched source tag fails before the copy's first byte reaches the
    // object; a mismatched destination tag fails before user memory changes.
    let replacement: UInt64 = 0x1111_2222_3333_4444
    host.words[0] = replacement
    XCTAssertNotEqual(
      client.memory.call(TarwinCall.memoryWrite, [name, 0, tagged(base, 6), 8]).status, 0)
    host.words[0] = 0
    XCTAssertEqual(
      client.memory.call(TarwinCall.memoryRead, [name, 0, tagged(base, 5), 8]).status, 0)
    XCTAssertEqual(host.words[0], written)

    host.words[0] = 0
    XCTAssertNotEqual(
      client.memory.call(TarwinCall.memoryRead, [name, 0, tagged(base, 6), 8]).status, 0)
    XCTAssertEqual(host.words[0], 0)
  }

  func testTaggedCopyValidationEnforcesTheMappingsDirectionPermission() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1)
    XCTAssertEqual(made.status, 0)
    let base = Host.mappingBase
    guard let object = memoryObject(host, &client, made.first) else {
      fatalError("a created memory object has no object identity")
    }
    // Retagging is an operation on resident backing and follows write
    // sealing, so materialize and arrange the backing tag before the
    // arrangement makes the object's only mapping read-only.
    var zero = UInt8(0)
    XCTAssertTrue(withUnsafeBytes(of: &zero) {
      host.memory.pointee.memory.writeObject(object, offset: 0, from: $0)
    })
    XCTAssertTrue(host.memory.pointee.memory.objects.setMemoryTag(
      object, page: 0, granule: 0, tag: 3))
    XCTAssertEqual(
      client.map(made.first, pages: 1, protection: Client.read, at: base).status, 0)
    host.memoryTaggingActive = true

    host.words[0] = 0x1234_5678_9abc_def0
    XCTAssertEqual(
      client.memory.call(TarwinCall.memoryWrite, [made.first, 0, tagged(base, 3), 8]).status, 0)
    host.words[0] = 0
    XCTAssertNotEqual(
      client.memory.call(TarwinCall.memoryRead, [made.first, 0, tagged(base, 3), 8]).status, 0)
    XCTAssertEqual(host.words[0], 0)
  }

  func testTaggedKernelCopyScansEveryGranuleAcrossPages() {
    let host = Host(objects: 1, pages: 8, pagesPerObject: 4, userWords: 4096)
    var client = Client(host)
    let (name, object, base) = mapOneObject(host, &client, pages: 4)
    let granules = Int(Host.pageSize) / 16 * 4
    for granule in 0..<granules {
      XCTAssertTrue(host.memory.pointee.memory.objects.setMemoryTag(
        object, page: granule / (Int(Host.pageSize) / 16), granule: granule % (Int(Host.pageSize) / 16),
        tag: 7))
    }
    host.memoryTaggingActive = true

    let count = Int(Host.pageSize) * 4
    let words = count / 8
    for index in 0..<words { host.words[index] = UInt64(index & 0xff) << 32 | UInt64(index) }
    XCTAssertEqual(
      client.memory.call(
        TarwinCall.memoryWrite, [name, 0, tagged(base, 7), UInt64(count)]).status, 0)

    var output = [UInt8](repeating: 0, count: count)
    let readBack = output.withUnsafeMutableBytes {
      host.memory.pointee.memory.readObject(object, offset: 0, into: $0)
    }
    XCTAssertTrue(readBack)
    for index in stride(from: 0, to: words, by: 97) {
      let value = output.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self) }
      XCTAssertEqual(value, UInt64(index & 0xff) << 32 | UInt64(index))
    }

    // The final granule participates in validation too: after changing only
    // it, a copy aimed there moves no bytes.
    let lastPage = 3
    let lastGranule = Int(Host.pageSize) / 16 - 1
    XCTAssertTrue(host.memory.pointee.memory.objects.setMemoryTag(
      object, page: lastPage, granule: lastGranule, tag: 8))
    let offset = UInt64(lastPage) * Host.pageSize + UInt64(lastGranule * 16)
    var before = [UInt8](repeating: 0, count: 16)
    XCTAssertTrue(before.withUnsafeMutableBytes {
      host.memory.pointee.memory.readObject(object, offset: Int(offset), into: $0)
    })
    let source = UnsafeMutableRawPointer(host.words).advanced(by: Int(offset))
    source.storeBytes(of: UInt64(0xffff_eeee_dddd_cccc), as: UInt64.self)
    source.advanced(by: 8).storeBytes(of: UInt64(0x7777_6666_5555_4444), as: UInt64.self)
    XCTAssertNotEqual(
      client.memory.call(
        TarwinCall.memoryWrite, [name, offset, tagged(base + offset, 7), 16]).status, 0)
    var after = [UInt8](repeating: 0, count: 16)
    XCTAssertTrue(after.withUnsafeMutableBytes {
      host.memory.pointee.memory.readObject(object, offset: Int(offset), into: $0)
    })
    XCTAssertEqual(after, before)
  }

  /// Compress the one mapped page through the production reclaim edge. This
  /// arrangement deliberately uses reclamation rather than reaching into the
  /// compressed pool, so the test covers the state a real cold page is in.
  private func compressMappedPage(_ host: Host, _ client: Client, base: UInt64) -> Bool {
    for _ in 0..<8 where host.translation(client.process, base) != nil {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
          invalidateDevice: { device, pasid, base, size in
            host.machine().invalidateDeviceTranslations(
              device: device, pasid: pasid, base: base, size: size)
          }),
        step != .exhausted
      else { return false }
    }
    return host.translation(client.process, base) == nil
  }

  func testTaggedKernelCopyRestoresCompressedBackingBeforeValidation() {
    let host = Host(objects: 1, pages: 4, pagesPerObject: 1)
    var client = Client(host)
    let (name, object, base) = mapOneObject(host, &client)
    XCTAssertEqual(host.fault(client.process, base), .resume)
    XCTAssertTrue(host.memory.pointee.memory.objects.setMemoryTag(
      object, page: 0, granule: 0, tag: 9))
    XCTAssertTrue(compressMappedPage(host, client, base: base))
    host.memoryTaggingActive = true

    let written: UInt64 = 0x5aa5_c33c_9669_0ff0
    host.words[0] = written
    XCTAssertEqual(
      client.memory.call(TarwinCall.memoryWrite, [name, 0, tagged(base, 9), 8]).status, 0)

    var restored = [UInt8](repeating: 0, count: 8)
    XCTAssertTrue(restored.withUnsafeMutableBytes {
      host.memory.pointee.memory.readObject(object, offset: 0, into: $0)
    })
    let value = restored.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
    XCTAssertEqual(value, written)
    XCTAssertEqual(host.memory.pointee.memory.objects.memoryTag(object, page: 0, granule: 0), 9)

    // The composition's tagged-object edge uses the same backing ownership
    // for kernel clients that address object contents logically.
    var taggedOutput = [UInt8](repeating: 0, count: 8)
    XCTAssertTrue(taggedOutput.withUnsafeMutableBytes {
      host.memory.pointee.memory.readTaggedObject(object, offset: 0, tag: 9, into: $0)
    })
    XCTAssertEqual(taggedOutput.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }, written)
    taggedOutput[0] = 0
    XCTAssertFalse(taggedOutput.withUnsafeMutableBytes {
      host.memory.pointee.memory.readTaggedObject(object, offset: 0, tag: 8, into: $0)
    })
    XCTAssertEqual(taggedOutput[0], 0)
  }
}
