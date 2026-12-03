// The `Audio` family's sample buffer (DeviceKit.md section 13.1, item 2):
// one ring of frames the driver and the audio service both map, and a
// header of 32-bit words in which the driver reports where the hardware
// is, with the time on the monotonic clock at which it was there.
//
// Header words:
//   0     magic            1  version
//   2     frames the ring holds          (the driver's, at configure)
//   3     bytes in a frame               (the driver's, at configure)
//   4     state (`AudioStreamState`)     (the driver's)
//   5     sequence: odd while the driver writes words 6 to 12
//   6-7   position: frames the hardware has played or captured since start
//   8-9   the monotonic time of that position, in nanoseconds
//   10-11 taken: playback frames the driver has copied out of the ring;
//         capture frames it has copied in (the position)
//   12    playback frames of silence sent in place of frames not written
//   14-15 written: playback frames the client has put in the ring since
//         start                          (the client's)
//
// Frame `n` of the stream is at ring index `n % frames`. In playback the
// client may write frames `taken ..< taken + frames` and the driver reads
// `taken ..< written`. In capture the driver writes at the position and
// the newest `frames` frames are there to read. Each side treats what the
// other wrote as a number that may be anything.

import Synchronization

public enum AudioBufferLayout {
  public static let headerWords = 16
  public static let magic: UInt32 = 0x4442_5541  // "AUBD"
  public static let version: UInt32 = 1
}

/// Where the hardware is.
public struct AudioBufferPosition: Equatable, Sendable {
  public var frames: UInt64
  /// Monotonic nanoseconds at which the hardware was at `frames`.
  public var timestamp: UInt64
  public var taken: UInt64
  public var silentFrames: UInt32
  public init(frames: UInt64 = 0, timestamp: UInt64 = 0, taken: UInt64 = 0, silentFrames: UInt32 = 0) {
    self.frames = frames
    self.timestamp = timestamp
    self.taken = taken
    self.silentFrames = silentFrames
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

/// Copies `frames` frames starting at stream frame `first` between the
/// ring and `bytes`, wrapping at the ring's end.
private func copy(
  _ samples: UnsafeMutableRawBufferPointer, capacity: Int, frameBytes: Int, first: UInt64,
  frames: Int, _ body: (_ ring: UnsafeMutableRawBufferPointer, _ at: Int) -> Void
) {
  var index = Int(first % UInt64(capacity))
  var done = 0
  while done < frames {
    let run = min(frames - done, capacity - index)
    body(
      UnsafeMutableRawBufferPointer(
        rebasing: samples[index * frameBytes..<(index + run) * frameBytes]), done * frameBytes)
    done += run
    index = 0
  }
}

/// The driver's side of the buffer.
public struct AudioBufferDriver: @unchecked Sendable {
  private let header: UnsafeBufferPointer<Atomic<UInt32>>
  private let samples: UnsafeMutableRawBufferPointer
  public private(set) var capacity = 0
  public private(set) var frameBytes = 0

  /// The caller keeps both mappings alive. The header is initialized:
  /// closed, no geometry.
  public init?(header: UnsafeBufferPointer<Atomic<UInt32>>, samples: UnsafeMutableRawBufferPointer) {
    guard header.count >= AudioBufferLayout.headerWords, samples.count > 0 else { return nil }
    self.header = header
    self.samples = samples
    for index in 0..<AudioBufferLayout.headerWords { header[index].store(0, ordering: .relaxed) }
    header[1].store(AudioBufferLayout.version, ordering: .relaxed)
    header[0].store(AudioBufferLayout.magic, ordering: .sequentiallyConsistent)
  }

  /// How many frames of `frameBytes` the ring would hold.
  public func frames(of frameBytes: Int) -> Int { frameBytes > 0 ? samples.count / frameBytes : 0 }

  /// Gives the ring its geometry, silences it and puts the position at zero.
  public mutating func configure(frameBytes: Int) {
    self.frameBytes = frameBytes
    capacity = frames(of: frameBytes)
    samples.initializeMemory(as: UInt8.self, repeating: 0)
    header[2].store(UInt32(truncatingIfNeeded: capacity), ordering: .relaxed)
    header[3].store(UInt32(truncatingIfNeeded: frameBytes), ordering: .relaxed)
    publish(AudioBufferPosition())
  }

  public func setState(_ state: AudioStreamState) {
    header[4].store(state.rawValue, ordering: .sequentiallyConsistent)
  }

  public func publish(_ position: AudioBufferPosition) {
    let sequence = header[5].load(ordering: .relaxed)
    header[5].store(sequence &+ 1, ordering: .sequentiallyConsistent)
    store64(header, 6, position.frames)
    store64(header, 8, position.timestamp)
    store64(header, 10, position.taken)
    header[12].store(position.silentFrames, ordering: .relaxed)
    header[5].store(sequence &+ 2, ordering: .sequentiallyConsistent)
  }

  /// Playback: how many frames from `taken` on the client says it wrote,
  /// never more than the ring holds.
  public func available(after taken: UInt64) -> Int {
    let ahead = Int64(bitPattern: load64(header, 14) &- taken)
    return Int(max(0, min(ahead, Int64(capacity))))
  }

  /// Playback: frames `first ..< first + frames` of the ring, appended to `bytes`.
  public func read(first: UInt64, frames: Int, into bytes: inout [UInt8]) {
    guard capacity > 0, frames > 0, frames <= capacity else { return }
    let start = bytes.count
    bytes.append(contentsOf: repeatElement(0, count: frames * frameBytes))
    bytes.withUnsafeMutableBytes { out in
      copy(samples, capacity: capacity, frameBytes: frameBytes, first: first, frames: frames) {
        ring, at in
        UnsafeMutableRawBufferPointer(rebasing: out[(start + at)...]).copyMemory(
          from: UnsafeRawBufferPointer(ring))
      }
    }
  }

  /// Capture: whole frames of `bytes` into the ring from frame `first`.
  public func write(first: UInt64, _ bytes: ArraySlice<UInt8>) {
    guard capacity > 0 else { return }
    let frames = min(bytes.count / frameBytes, capacity)
    guard frames > 0 else { return }
    bytes.withUnsafeBytes { source in
      copy(samples, capacity: capacity, frameBytes: frameBytes, first: first, frames: frames) {
        ring, at in
        ring.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[at..<at + ring.count]))
      }
    }
  }
}

/// The audio service's side of the buffer.
public struct AudioBufferClient: @unchecked Sendable {
  private let header: UnsafeBufferPointer<Atomic<UInt32>>
  private let samples: UnsafeMutableRawBufferPointer

  public init?(header: UnsafeBufferPointer<Atomic<UInt32>>, samples: UnsafeMutableRawBufferPointer) {
    guard header.count >= AudioBufferLayout.headerWords,
      header[0].load(ordering: .sequentiallyConsistent) == AudioBufferLayout.magic,
      header[1].load(ordering: .relaxed) == AudioBufferLayout.version
    else { return nil }
    self.header = header
    self.samples = samples
  }

  public var state: AudioStreamState? {
    AudioStreamState(rawValue: header[4].load(ordering: .sequentiallyConsistent))
  }

  /// The ring's geometry; nil when what the header says does not fit the
  /// mapping.
  public var geometry: (capacity: Int, frameBytes: Int)? {
    let capacity = Int(header[2].load(ordering: .relaxed))
    let frameBytes = Int(header[3].load(ordering: .relaxed))
    guard capacity > 0, frameBytes > 0, frameBytes <= samples.count,
      capacity <= samples.count / frameBytes
    else { return nil }
    return (capacity, frameBytes)
  }

  /// The driver's last report; nil when none could be read whole.
  public func position() -> AudioBufferPosition? {
    for _ in 0..<64 {
      let before = header[5].load(ordering: .sequentiallyConsistent)
      guard before & 1 == 0 else { continue }
      let position = AudioBufferPosition(
        frames: load64(header, 6), timestamp: load64(header, 8), taken: load64(header, 10),
        silentFrames: header[12].load(ordering: .relaxed))
      if header[5].load(ordering: .sequentiallyConsistent) == before { return position }
    }
    return nil
  }

  /// Playback: puts whole frames of `bytes` in the ring from stream frame
  /// `first`. They are the driver's to send once `commit` says so.
  public func write(first: UInt64, _ bytes: [UInt8]) {
    guard let (capacity, frameBytes) = geometry else { return }
    let frames = min(bytes.count / frameBytes, capacity)
    guard frames > 0 else { return }
    bytes.withUnsafeBytes { source in
      copy(samples, capacity: capacity, frameBytes: frameBytes, first: first, frames: frames) {
        ring, at in
        ring.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[at..<at + ring.count]))
      }
    }
  }

  /// Playback: every frame before `written` is in the ring.
  public func commit(written: UInt64) {
    header[14].store(UInt32(truncatingIfNeeded: written), ordering: .relaxed)
    header[15].store(UInt32(truncatingIfNeeded: written >> 32), ordering: .sequentiallyConsistent)
  }

  /// Capture: frames `first ..< first + frames` of the ring.
  public func read(first: UInt64, frames: Int) -> [UInt8] {
    guard let (capacity, frameBytes) = geometry, frames > 0, frames <= capacity else { return [] }
    var bytes = [UInt8](repeating: 0, count: frames * frameBytes)
    bytes.withUnsafeMutableBytes { out in
      copy(samples, capacity: capacity, frameBytes: frameBytes, first: first, frames: frames) {
        ring, at in
        UnsafeMutableRawBufferPointer(rebasing: out[at...]).copyMemory(
          from: UnsafeRawBufferPointer(ring))
      }
    }
    return bytes
  }
}
