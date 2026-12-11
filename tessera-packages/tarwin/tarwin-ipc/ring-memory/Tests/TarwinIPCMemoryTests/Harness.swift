import Foundation
import Synchronization
import TarwinIPCKernel
import TarwinIPCMemory
import TarwinMM
import XCTest

let pageBytes = Int(getpagesize())

/// What the mapping callbacks did, in order.
enum MappingEvent: Equatable {
  case map(page: Int, frame: Int)
  case unmap(page: Int, count: Int)
  case settle
}

/// A memory composition over `frames` frames, a kernel window of
/// `windowPages` pages and a pin table of `pins` slots.
///
/// The frame memory is a file mapped shared, and the window a reserved range
/// of the test's address space: mapping a window page maps the frame's part
/// of the file there, so the window's bytes are the frames' bytes as they are
/// in a kernel, wherever the frames lie.
final class Harness {
  static let frameBase: UInt64 = 0x8000_0000
  let objectPages: Int
  let frames: Int
  let windowPages: Int
  let bytes: UnsafeMutableRawBufferPointer
  let window: UnsafeMutableRawBufferPointer
  let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  private(set) var pins: PortRingPins! = nil
  private let file: Int32
  private var nextKoid: UInt64 = 0x1000
  /// The frame mapped at each window page now.
  var mapped: [Int: Int] = [:]
  var events: [MappingEvent] = []
  var recordsEvents = true
  /// The map calls that still succeed; nil for all.
  var mapsLeft: Int? = nil
  /// Run inside each settle.
  var onSettle: (() -> Void)? = nil
  /// False for measurements: the callbacks answer and change nothing, so the
  /// table's own cost is what is timed and the window must not be touched.
  var aliasesWindow = true

  init(objects: Int, frames: Int, pins: Int, windowPages: Int, objectPages: Int = 8) {
    self.objectPages = objectPages
    self.frames = frames
    self.windowPages = windowPages
    var template = Array("/tmp/tarwin-ring-frames-XXXXXX".utf8CString)
    file = mkstemp(&template)
    precondition(file >= 0)
    unlink(template)
    precondition(ftruncate(file, off_t(frames * pageBytes)) == 0)
    let frameMemory = mmap(nil, frames * pageBytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)!
    precondition(frameMemory != MAP_FAILED)
    bytes = UnsafeMutableRawBufferPointer(start: frameMemory, count: frames * pageBytes)
    let reserved = mmap(
      nil, windowPages * pageBytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0)!
    precondition(reserved != MAP_FAILED)
    window = UnsafeMutableRawBufferPointer(start: reserved, count: windowPages * pageBytes)

    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objects)
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
      capacity: objects * objectPages)
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frames)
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
    let mapping = PortRingMapping(
      context: UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()),
      map: { context, address, physical in
        Unmanaged<Harness>.fromOpaque(context!).takeUnretainedValue().map(address, physical)
      },
      unmap: { context, address, length in
        Unmanaged<Harness>.fromOpaque(context!).takeUnretainedValue().unmap(address, length)
      },
      settle: { context in
        let host = Unmanaged<Harness>.fromOpaque(context!).takeUnretainedValue()
        if host.recordsEvents { host.events.append(.settle) }
        host.onSettle?()
      })
    self.pins = PortRingPins(
      slots: .allocate(capacity: pins), index: .allocate(capacity: 1), window: window,
      windowPages: .allocate(capacity: windowPages), buckets: .allocate(capacity: windowPages),
      pageSize: pageBytes, frameBase: Self.frameBase, mapping: mapping)!
  }

  deinit {
    munmap(window.baseAddress, window.count)
    munmap(bytes.baseAddress, bytes.count)
    close(file)
  }

  private func map(_ address: UInt, _ physical: UInt64) -> Bool {
    if let left = mapsLeft {
      guard left > 0 else { return false }
      mapsLeft = left - 1
    }
    guard aliasesWindow else { return true }
    let page = Int(address - UInt(bitPattern: window.baseAddress!)) / pageBytes
    let frame = Int(physical - Self.frameBase) / pageBytes
    precondition(page < windowPages && frame < frames && mapped[page] == nil)
    let at = mmap(
      UnsafeMutableRawPointer(bitPattern: address), pageBytes, PROT_READ | PROT_WRITE,
      MAP_SHARED | MAP_FIXED, file, off_t(frame * pageBytes))
    precondition(at == UnsafeMutableRawPointer(bitPattern: address))
    mapped[page] = frame
    if recordsEvents { events.append(.map(page: page, frame: frame)) }
    return true
  }

  private func unmap(_ address: UInt, _ length: UInt) {
    guard aliasesWindow else { return }
    let page = Int(address - UInt(bitPattern: window.baseAddress!)) / pageBytes
    let count = Int(length) / pageBytes
    precondition(page + count <= windowPages)
    let at = mmap(
      UnsafeMutableRawPointer(bitPattern: address), Int(length), PROT_NONE,
      MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0)
    precondition(at == UnsafeMutableRawPointer(bitPattern: address))
    for gone in page..<page + count { mapped[gone] = nil }
    if recordsEvents { events.append(.unmap(page: page, count: count)) }
  }

  var memory: MemoryComposition {
    _read { yield composition.pointee }
    _modify { yield &composition.pointee }
  }

  /// A Memory object of the composition, bound to a koid as a call makes it.
  func object(koid: UInt64? = nil) -> (koid: UInt64, handle: MemoryObjectHandle) {
    let handle = memory.objects.create(kind: .anonymous, pages: objectPages)!
    nextKoid += 1
    let koid = koid ?? nextKoid
    XCTAssertTrue(memory.bind(koid: koid, object: handle, options: 0))
    return (koid, handle)
  }

  func pin(_ koid: UInt64, page: Int, pages: Int) -> (
    bytes: UnsafeMutableRawBufferPointer, pin: UInt64
  )? {
    pin(koid, offset: UInt64(page * pageBytes), length: UInt64(pages * pageBytes))
  }

  func pin(_ koid: UInt64, offset: UInt64, length: UInt64) -> (
    bytes: UnsafeMutableRawBufferPointer, pin: UInt64
  )? {
    switch pins.pin(koid: koid, offset: offset, length: length, memory: memory) {
    case .pinned(let bytes, let pin): return (bytes, pin)
    case .refused: return nil
    }
  }

  func refusal(_ koid: UInt64, offset: UInt64, length: UInt64) -> UInt32? {
    switch pins.pin(koid: koid, offset: offset, length: length, memory: memory) {
    case .pinned: return nil
    case .refused(let code): return code
    }
  }

  @discardableResult
  func drain() -> Int { pins.drain(memory: memory) }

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

/// A kernel's memory serialization, as one thread.
final class Gate: PortRingMemoryGate {
  let host: Harness
  let entered = Atomic<Int>(0)
  let woken = Atomic<Int>(0)
  init(host: Harness) { self.host = host }
  func withMemory(_ body: (borrowing MemoryComposition) -> PortRingPin) -> PortRingPin {
    entered.wrappingAdd(1, ordering: .relaxed)
    return body(host.memory)
  }
  func withMemoryDrain(
    _ body: (borrowing MemoryComposition) -> PortRingDrainBatch
  ) -> PortRingDrainBatch {
    entered.wrappingAdd(1, ordering: .relaxed)
    return body(host.memory)
  }
  func memoryNeedsDrain() { woken.wrappingAdd(1, ordering: .relaxed) }
}
