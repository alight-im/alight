import Synchronization
import TarwinGPUKernel
import TarwinGPUMemory
import TarwinMM
import XCTest

let pageBytes = 4096

/// A memory composition over `frames` frames and a pin table of `pins`
/// slots. Every object has `objectPages` pages.
final class Harness {
  let objectPages: Int
  let bytes: UnsafeMutableRawBufferPointer
  let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  let pins: FenceWordPins
  private var nextKoid: UInt64 = 0x1000

  init(
    objects: Int, frames: Int, pins: Int, objectPages: Int = 2,
    contiguousPages: Range<Int>? = nil, physicalPages: Range<Int>? = nil
  ) {
    self.objectPages = objectPages
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objects)
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objects * objectPages)
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
    bytes = .allocate(byteCount: frames * pageBytes, alignment: pageBytes)
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    func bitmap(for pages: Range<Int>?) -> UnsafeBufferPointer<UInt64>? {
      guard let pages else { return nil }
      let words = (frames + 63) / 64
      let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
      storage.initialize(repeating: 0)
      for page in pages { storage[page / 64] |= UInt64(1) << UInt64(page % 64) }
      return UnsafeBufferPointer(storage)
    }
    let space = MemoryObjectSpace(
      objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
      pageCapacity: objectPages, pageSize: pageBytes,
      contiguousReserve: bitmap(for: contiguousPages), physicalMemory: bitmap(for: physicalPages))!
    composition.initialize(
      to: MemoryComposition(
        objects: space,
        bindings: UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: objects),
        internalObjects: UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(
          capacity: 4)))
    self.pins = FenceWordPins(
      slots: .allocate(capacity: pins), index: .allocate(capacity: 1),
      frames: bytes.baseAddress!)!
  }

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  /// A Memory object of the composition, bound to `koid` as a call makes it.
  func object(
    koid: UInt64, kind: MemoryObjectKind = .anonymous, seal: Bool = false
  ) -> MemoryObjectHandle {
    let handle = memory.objects.create(kind: kind, pages: objectPages)!
    if seal {
      for page in 0..<objectPages {
        XCTAssertTrue(write(handle, page * pageBytes, 0), "sealable backing was not resident")
      }
      XCTAssertTrue(memory.objects.seal(handle))
    }
    XCTAssertTrue(memory.bind(koid: koid, object: handle, options: 0))
    return handle
  }

  /// A Memory object of the composition, bound to a fresh test koid.
  func object(
    kind: MemoryObjectKind = .anonymous, seal: Bool = false
  ) -> (koid: UInt64, handle: MemoryObjectHandle) {
    nextKoid += 1
    return (nextKoid, object(koid: nextKoid, kind: kind, seal: seal))
  }

  func pin(_ koid: UInt64, _ offset: UInt64) -> (word: UnsafeMutablePointer<Atomic<UInt64>>, pin: UInt64)? {
    switch pins.pin(koid: koid, offset: offset, memory: memory) {
    case .pinned(let word, let pin): return (word, pin)
    case .refused: return nil
    }
  }

  func refusal(_ koid: UInt64, _ offset: UInt64) -> UInt32? {
    switch pins.pin(koid: koid, offset: offset, memory: memory) {
    case .pinned: return nil
    case .refused(let code): return code
    }
  }

  /// The eight bytes of the object at `offset`, as its mappings read them.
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
}
