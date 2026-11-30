// The `Camera` family's frame buffer (DeviceKit.md section 12.5): a few
// frame slots the driver fills in turn and the camera service reads, and a
// header of 32-bit words that says what is in each. Only the driver
// writes; the service may map both read-only. A service that falls behind
// loses the oldest frames, never holds the camera up.
//
// Header words:
//   0     magic            1  version
//   2     slots                          (at configure)
//   3     bytes a slot holds             (at configure)
//   4     state (`CameraStreamState`)
//   6-7   frames delivered since start
//   8...  eight words for each slot:
//     0   sequence: odd while the driver writes the slot
//     1   bytes in the frame
//     2-3 the frame's number, from one; zero for an empty slot
//     4-5 the monotonic time the frame was captured, in nanoseconds, for
//         a camera that stamps its payloads; the time the frame's first
//         bytes arrived for one that does not
//
// Frame `n` is in slot `(n - 1) % slots` until frame `n + slots` begins.

import Synchronization

public enum CameraBufferLayout {
  public static let fixedWords = 8
  public static let slotWords = 8
  public static let maximumSlots = 64
  public static let magic: UInt32 = 0x4442_4d43  // "CMBD"
  public static let version: UInt32 = 1
  public static func headerWords(slots: Int) -> Int { fixedWords + slotWords * slots }
}

/// One frame as the client took it out of the buffer.
public struct CameraFrame: Equatable, Sendable {
  public var number: UInt64
  /// Monotonic nanoseconds at which the frame's first bytes arrived.
  public var timestamp: UInt64
  public var bytes: [UInt8]
  public init(number: UInt64, timestamp: UInt64, bytes: [UInt8]) {
    self.number = number
    self.timestamp = timestamp
    self.bytes = bytes
  }
}

private func load64(_ header: UnsafeBufferPointer<Atomic<UInt32>>, _ index: Int) -> UInt64 {
  UInt64(header[index].load(ordering: .relaxed))
    | UInt64(header[index + 1].load(ordering: .relaxed)) << 32
}
private func store64(_ header: UnsafeBufferPointer<Atomic<UInt32>>, _ index: Int, _ value: UInt64) {
  header[index].store(UInt32(truncatingIfNeeded: value), ordering: .relaxed)
  header[index + 1].store(UInt32(truncatingIfNeeded: value >> 32), ordering: .relaxed)
}

/// The driver's side of the buffer.
public struct CameraBufferDriver: @unchecked Sendable {
  private let header: UnsafeBufferPointer<Atomic<UInt32>>
  private let frames: UnsafeMutableRawBufferPointer
  public private(set) var slots = 0
  public private(set) var slotBytes = 0
  /// Frames delivered since the last configure.
  public private(set) var delivered: UInt64 = 0
  /// Bytes of the frame being written.
  public private(set) var filled = 0
  private var writing = false

  /// The caller keeps both mappings alive. The header is initialized:
  /// closed, no geometry.
  public init?(header: UnsafeBufferPointer<Atomic<UInt32>>, frames: UnsafeMutableRawBufferPointer) {
    guard header.count >= CameraBufferLayout.headerWords(slots: 2), frames.count > 0 else {
      return nil
    }
    self.header = header
    self.frames = frames
    for index in header.indices { header[index].store(0, ordering: .relaxed) }
    header[1].store(CameraBufferLayout.version, ordering: .relaxed)
    header[0].store(CameraBufferLayout.magic, ordering: .sequentiallyConsistent)
  }

  /// How many frames of at most `frameBytes` the buffer would hold.
  public func slots(of frameBytes: Int) -> Int {
    guard frameBytes > 0 else { return 0 }
    return min(
      frames.count / frameBytes,
      (header.count - CameraBufferLayout.fixedWords) / CameraBufferLayout.slotWords,
      CameraBufferLayout.maximumSlots)
  }

  private func slot(_ index: Int) -> Int {
    CameraBufferLayout.fixedWords + CameraBufferLayout.slotWords * index
  }

  /// Gives the buffer its geometry and empties it.
  public mutating func configure(frameBytes: Int) {
    slotBytes = frameBytes
    slots = slots(of: frameBytes)
    delivered = 0
    filled = 0
    writing = false
    for index in 0..<slots {
      let at = slot(index)
      let sequence = header[at].load(ordering: .relaxed) | 1
      header[at].store(sequence, ordering: .sequentiallyConsistent)
      header[at + 1].store(0, ordering: .relaxed)
      store64(header, at + 2, 0)
      store64(header, at + 4, 0)
      header[at].store(sequence &+ 1, ordering: .sequentiallyConsistent)
    }
    header[2].store(UInt32(truncatingIfNeeded: slots), ordering: .relaxed)
    header[3].store(UInt32(truncatingIfNeeded: slotBytes), ordering: .relaxed)
    store64(header, 6, 0)
  }

  public func setState(_ state: CameraStreamState) {
    header[4].store(state.rawValue, ordering: .sequentiallyConsistent)
  }

  /// Begins the next frame: its slot is the driver's until `finish` or `drop`.
  public mutating func begin() {
    guard slots > 0 else { return }
    let at = slot(Int(delivered % UInt64(slots)))
    if !writing {
      header[at].store(header[at].load(ordering: .relaxed) | 1, ordering: .sequentiallyConsistent)
      writing = true
    }
    filled = 0
  }

  /// Adds bytes to the frame begun. False when they do not fit; the frame
  /// is then as it was.
  public mutating func append(_ bytes: ArraySlice<UInt8>) -> Bool {
    guard writing, bytes.count <= slotBytes - filled else { return false }
    guard !bytes.isEmpty else { return true }
    let start = Int(delivered % UInt64(slots)) * slotBytes + filled
    bytes.withUnsafeBytes { source in
      UnsafeMutableRawBufferPointer(rebasing: frames[start..<start + source.count]).copyMemory(
        from: source)
    }
    filled += bytes.count
    return true
  }

  /// The first `count` bytes of the frame being written.
  public func prefix(_ count: Int) -> [UInt8] {
    guard writing, count <= filled else { return [] }
    let start = Int(delivered % UInt64(slots)) * slotBytes
    return [UInt8](UnsafeRawBufferPointer(rebasing: frames[start..<start + count]))
  }

  /// The frame begun is whole: the client may read it.
  public mutating func finish(timestamp: UInt64) {
    guard writing else { return }
    let at = slot(Int(delivered % UInt64(slots)))
    delivered += 1
    header[at + 1].store(UInt32(truncatingIfNeeded: filled), ordering: .relaxed)
    store64(header, at + 2, delivered)
    store64(header, at + 4, timestamp)
    header[at].store(header[at].load(ordering: .relaxed) &+ 1, ordering: .sequentiallyConsistent)
    store64(header, 6, delivered)
    writing = false
    filled = 0
  }

  /// The frame begun is not delivered; its slot is empty.
  public mutating func drop() {
    guard writing else { return }
    let at = slot(Int(delivered % UInt64(slots)))
    header[at + 1].store(0, ordering: .relaxed)
    store64(header, at + 2, 0)
    header[at].store(header[at].load(ordering: .relaxed) &+ 1, ordering: .sequentiallyConsistent)
    writing = false
    filled = 0
  }
}

/// The camera service's side of the buffer. It writes nothing.
public struct CameraBufferClient: @unchecked Sendable {
  private let header: UnsafeBufferPointer<Atomic<UInt32>>
  private let frames: UnsafeRawBufferPointer

  public init?(header: UnsafeBufferPointer<Atomic<UInt32>>, frames: UnsafeRawBufferPointer) {
    guard header.count >= CameraBufferLayout.headerWords(slots: 2),
      header[0].load(ordering: .sequentiallyConsistent) == CameraBufferLayout.magic,
      header[1].load(ordering: .relaxed) == CameraBufferLayout.version
    else { return nil }
    self.header = header
    self.frames = frames
  }

  public var state: CameraStreamState? {
    CameraStreamState(rawValue: header[4].load(ordering: .sequentiallyConsistent))
  }

  /// The buffer's geometry; nil when what the header says does not fit
  /// the mappings.
  public var geometry: (slots: Int, slotBytes: Int)? {
    let slots = Int(header[2].load(ordering: .relaxed))
    let slotBytes = Int(header[3].load(ordering: .relaxed))
    guard slots > 0, slots <= CameraBufferLayout.maximumSlots, slotBytes > 0,
      slotBytes <= frames.count, slots <= frames.count / slotBytes,
      header.count >= CameraBufferLayout.headerWords(slots: slots)
    else { return nil }
    return (slots, slotBytes)
  }

  /// How many frames the driver has delivered since the stream was configured.
  public var delivered: UInt64 { load64(header, 6) }

  /// Frame `number`, copied out; nil when it is not there yet, has been
  /// overwritten, or was being overwritten while it was read.
  public func frame(_ number: UInt64) -> CameraFrame? {
    guard number > 0, let (slots, slotBytes) = geometry else { return nil }
    let index = Int((number - 1) % UInt64(slots))
    let at = CameraBufferLayout.fixedWords + CameraBufferLayout.slotWords * index
    let before = header[at].load(ordering: .sequentiallyConsistent)
    guard before & 1 == 0, load64(header, at + 2) == number else { return nil }
    let count = Int(header[at + 1].load(ordering: .relaxed))
    guard count <= slotBytes else { return nil }
    let timestamp = load64(header, at + 4)
    let start = index * slotBytes
    let bytes = [UInt8](UnsafeRawBufferPointer(rebasing: frames[start..<start + count]))
    guard header[at].load(ordering: .sequentiallyConsistent) == before else { return nil }
    return CameraFrame(number: number, timestamp: timestamp, bytes: bytes)
  }
}
