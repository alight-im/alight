import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.writeObject` is the composition's own population
/// path: the loader copying an image's segment bytes into the object it
/// just placed, with no Memory call of its own. These tests hold it to
/// `Memory.write`'s exact behavioral contract — validation before any
/// change, and every published translation of a copy-on-write frame
/// withdrawn before the separating write — because a composition that
/// wrote through the object space directly would let a cached translation
/// reach storage the object no longer owns.
final class DirectWriteTests: XCTestCase {
  private let base: UInt64 = 0x800_0080_0000

  /// Create a composition-owned anonymous object of `pages` pages, exactly
  /// as a kernel subsystem building an image does.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: pages) ?? nil
  }

  /// The composition path itself.
  private func write(
    _ host: Host, _ object: MemoryObjectHandle, offset: Int, bytes: [UInt8],
    cpu: Int = 0
  ) -> Bool? {
    bytes.withUnsafeBytes { input in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: object, offset: offset, from: input,
        machine: host.machine(cpu: cpu))
    }
  }

  /// Read the object's bytes back through the composition, as the write's
  /// own evidence.
  private func read(
    _ host: Host, _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> [UInt8]? {
    var output = [UInt8](repeating: 0, count: count)
    let read: Bool?? = output.withUnsafeMutableBytes { buffer in
      host.memory.pointee.serialized {
        host.composition.pointee.readObject(object, offset: offset, into: buffer)
      }
    }
    guard read ?? nil == true else { return nil }
    return output
  }

  /// Map the object into the client's space through the composition's own
  /// map path.
  private func map(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    pages: UInt64, at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    _ = host.memory.pointee.reserveRange(
      base: address, size: pages * Host.pageSize, in: map)
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: 0, size: pages * Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  /// Backing first materialized by a composition write is placed by the
  /// processor executing that write. The fixture's CPUs 0 through 3 are in
  /// node 0 and CPUs 4 through 7 in node 1; writing through CPU 7 must not
  /// fall back to the numerically first node while node 1 has free memory.
  func testWriteAllocatesInTheCurrentProcessorsMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }

    XCTAssertEqual(write(host, object, offset: 0, bytes: [0xA5], cpu: 7), true)

    guard case .frame(let frame)? = host.composition.pointee.objects.translationFrame(
      object, page: 0)?.location
    else {
      return XCTFail("the composition write did not materialize a frame")
    }
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  /// A write into an unmapped object populates exactly its bytes: the
  /// object the loader fills reads them back, and a fault of the mapping
  /// the loader placed publishes the same content.
  func testWritePopulatesTheObject() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let bytes = [UInt8](repeating: 0x5A, count: 256)
    XCTAssertEqual(write(host, object, offset: 0, bytes: bytes), true)
    XCTAssertEqual(read(host, object, offset: 0, count: 256), bytes)

    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("no published translation")
    }
    let frame = host.frameBytes.load(
      fromByteOffset: Int(leaf.physical - Host.frameBase), as: UInt8.self)
    XCTAssertEqual(frame, 0x5A)
  }

  /// The separating write's revocation proof: a copy-on-write snapshot
  /// shares the frame, the write into the original withdraws the published
  /// translation of that frame before copying, the snapshot keeps the old
  /// content and the original carries the new.
  func testWriteCopyOnWriteRevokesAndSeparates() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let original = [UInt8](repeating: 0x11, count: 128)
    XCTAssertEqual(write(host, object, offset: 0, bytes: original), true)
    let sliced: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.sliceObjectCopyOnWrite(object, offset: 0, count: 1)
    }
    guard let snapshot = sliced ?? nil else {
      return XCTFail("copy-on-write snapshot refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertNotNil(host.translation(client.process, base))

    let replacement = [UInt8](repeating: 0x22, count: 128)
    XCTAssertEqual(write(host, object, offset: 0, bytes: replacement), true)

    // The translation of the shared frame is gone: it named storage the
    // object no longer owns the moment the write separated it.
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(read(host, object, offset: 0, count: 128), replacement)
    XCTAssertEqual(read(host, snapshot, offset: 0, count: 128), original)
  }

  /// A device that refuses the invalidation a separation needs fails the
  /// write before any byte moves: content is unchanged and the frames are
  /// still shared, exactly the pre-pass ordering the composition path
  /// tightens over the chunked caller write.
  func testRefusedRevocationWritesNothing() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let original = [UInt8](repeating: 0x33, count: 128)
    XCTAssertEqual(write(host, object, offset: 0, bytes: original), true)
    let sliced: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.sliceObjectCopyOnWrite(object, offset: 0, count: 1)
    }
    guard sliced ?? nil != nil else {
      return XCTFail("copy-on-write snapshot refused")
    }
    XCTAssertEqual(map(host, &client, object, pages: 1, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let name = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertNotNil(host.memory.pointee.bindDeviceMemory(device: 5, pasid: 2, ofAddressSpace: name))
    host.deviceInvalidationFails = true

    let replacement = [UInt8](repeating: 0x44, count: 128)
    XCTAssertEqual(write(host, object, offset: 0, bytes: replacement), false)

    host.deviceInvalidationFails = false
    XCTAssertEqual(read(host, object, offset: 0, count: 128), original)
  }

  /// A range outside the object is refused before validation even reaches
  /// the backing, and nothing changes.
  func testOutOfRangeWriteIsRefused() {
    let host = Host()
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    let bytes = [UInt8](repeating: 0x77, count: 16)
    XCTAssertEqual(
      write(host, object, offset: Int(Host.pageSize), bytes: bytes), false)
    XCTAssertEqual(
      write(host, object, offset: Int(Host.pageSize) - 4, bytes: bytes), false)
    XCTAssertEqual(read(host, object, offset: 0, count: 16), [UInt8](repeating: 0, count: 16))
  }

  /// An empty write is the vacuous success the caller path answers: no
  /// validation of backing is needed because nothing moves.
  func testEmptyWriteSucceeds() {
    let host = Host()
    guard let object = createObject(host, pages: 1) else {
      return XCTFail("object creation refused")
    }
    XCTAssertEqual(write(host, object, offset: 0, bytes: []), true)
  }
}
