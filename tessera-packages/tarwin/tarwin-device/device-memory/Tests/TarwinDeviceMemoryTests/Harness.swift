import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceMemory
import TarwinMM
import XCTest

let pageBytes = 4096

/// A memory composition over `frames` frames, whose frame zero the machine
/// has at `frameBase`, and a pin table over it.
final class Harness {
  static let frameBase: UInt64 = 0x40_0000_0000
  let objectPages: Int
  let bytes: UnsafeMutableRawBufferPointer
  let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  let pins: DmaPagePins
  private var nextKoid: UInt64 = 0x1000

  init(objects: Int, frames: Int, pins: Int, objectPages: Int = 4, chunkWords: Int = 4, chunks: Int = 8)
  {
    self.objectPages = objectPages
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objects)
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objects * objectPages)
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    bytes = .allocate(byteCount: frames * pageBytes, alignment: pageBytes)
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    let space = MemoryObjectSpace(
      objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
      pageCapacity: objectPages, pageSize: pageBytes)!
    composition.initialize(
      to: MemoryComposition(
        objects: space,
        bindings: UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: objects),
        internalObjects: UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(
          capacity: 4)))
    self.pins = DmaPagePins(
      slots: .allocate(capacity: pins), index: .allocate(capacity: 1),
      frameWords: .allocate(capacity: chunkWords * chunks), chunkWords: chunkWords,
      frameBase: Self.frameBase)!
  }

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  /// A Memory object of the composition, bound to a koid as a call makes it.
  func object() -> (koid: UInt64, handle: MemoryObjectHandle) {
    let handle = memory.objects.create(kind: .anonymous, pages: objectPages)!
    nextKoid += 1
    XCTAssertTrue(memory.bind(koid: nextKoid, object: handle, options: 0))
    return (nextKoid, handle)
  }

  func prepare(_ koid: UInt64, page: Int = 0, pages: Int, access: DmaAccess = .both) -> DmaPrepared {
    prepare(koid, offset: UInt64(page * pageBytes), bytes: UInt64(pages * pageBytes), access: access)
  }

  func prepare(_ koid: UInt64, offset: UInt64, bytes: UInt64, access: DmaAccess = .both)
    -> DmaPrepared
  {
    pins.prepare(
      koid: koid, span: DmaSpan(offset: offset, bytes: bytes, access: access), memory: memory)
  }

  /// The word a device reaches at `offset` of a physical page address.
  func deviceWord(_ physical: UInt64, _ offset: Int = 0) -> UnsafeMutablePointer<UInt64>? {
    guard physical >= Self.frameBase, physical % UInt64(pageBytes) == 0,
      physical - Self.frameBase < UInt64(bytes.count)
    else { return nil }
    return (bytes.baseAddress! + Int(physical - Self.frameBase) + offset).assumingMemoryBound(
      to: UInt64.self)
  }

  func read(_ handle: MemoryObjectHandle, _ offset: Int) -> UInt64? {
    var value: UInt64 = 0
    let read = withUnsafeMutableBytes(of: &value) {
      memory.readObject(handle, offset: offset, into: $0)
    }
    return read ? value : nil
  }

  func write(_ handle: MemoryObjectHandle, _ offset: Int, _ value: UInt64) -> Bool {
    withUnsafeBytes(of: value) { memory.writeObject(handle, offset: offset, from: $0) }
  }

  func reclaim() -> Int {
    var destroyed = 0
    memory.reclaimRetiredBindings {
      let done = memory.destroyObject($0)
      if done { destroyed += 1 }
      return done
    }
    return destroyed
  }
}
