import LibTesseraTarwin
import Synchronization
import TarwinABI

// Tarwin.md section 27: a probe is a signed module attached to a kernel
// hook. Attaching needs the `Probe` resource, which the trace service and
// the network service hold, so `Probe.attach` is train-private (EX-003).
// What a probe reports reaches its service through rings in memory the two
// share; reading one enters the kernel never (LT-035). A map is a Memory
// object the service creates and passes to the attach (LT-042).

/// The hook families of section 27.3.
public enum ProbeHook: UInt64, Sendable {
  case tracepoint = 1
  case functionEntry = 2
  case functionExit = 3
  case scheduler = 4
  case systemCallEntry = 5
  case systemCallExit = 6
  case block = 7
  case file = 8
  case packetFilter = 9
  case endpointFilter = 10
  case securityAudit = 11
}

public enum ProbeLimits {
  /// The most maps one probe declares.
  public static let maps = 64
  /// Bytes of the detached device signature that follows a probe image: an
  /// Ed25519 signature, then an ML-DSA-65 signature.
  public static let signatureBytes = 64 + 3309
}

/// Where the Memory object behind a ring map holds its parts. The kernel
/// builds the ring over the object when the probe attaches and sets both
/// counts to zero; the service maps the same object to read it.
public enum ProbeRingLayout {
  /// The count of records written, which the kernel publishes.
  public static let writtenOffset = 0
  /// The count of records read, which the reader publishes. It has a cache
  /// line of its own.
  public static let readOffset = 64
  /// The first record slot.
  public static let slotsOffset = 128

  /// Bytes the Memory object of a ring of `capacity` records of
  /// `recordBytes` each must hold; nil for a ring the kernel does not make.
  public static func memoryBytes(capacity: UInt64, recordBytes: Int) -> Int? {
    guard capacity >= 64, capacity <= 65_536, capacity & (capacity - 1) == 0,
      recordBytes > 0, recordBytes <= 256
    else { return nil }
    return slotsOffset + Int(capacity) * recordBytes
  }
}

extension LibTessera {
  /// Attaches a signed probe to the hook point `point` of family `hook`.
  /// `probe` is the `Probe` resource, held with `Inspect`. `image` is the
  /// probe image immediately followed by its detached device signature
  /// (`ProbeLimits.signatureBytes`); the kernel copies it once and checks
  /// the signature over its copy. `maps` are Memory objects, held with
  /// `Read` and `Write`, one for each map the probe's manifest declares and
  /// in that order; each holds at least the bytes its map needs (for a
  /// ring, `ProbeRingLayout.memoryBytes`) and stays pinned while the probe
  /// is attached.
  ///
  /// `InvalidArgument` when the hook point does not exist or is of another
  /// family, or the image is not a probe of this kernel and train for this
  /// point with exactly these maps. `AccessDenied` when `probe` is not the
  /// `Probe` resource or the device key did not sign the image.
  /// `AlreadyExists` while the point has a probe, attached or still
  /// draining. `Busy` when another attach is checking a signature; ask
  /// again. `TooManyHandles` when no probe object or handle is free or the
  /// image is larger than the kernel keeps.
  ///
  /// The probe stays attached until the last handle to the returned object
  /// is closed.
  public mutating func probeAttach(
    probe: Handle, image: UnsafeRawBufferPointer, hook: ProbeHook, point: UInt64,
    maps: UnsafeBufferPointer<Handle>
  ) throws(TesseraError) -> Handle {
    // An image is never empty, so a buffer no longer than a signature
    // holds none.
    guard image.count > ProbeLimits.signatureBytes, point != 0, maps.count <= ProbeLimits.maps
    else { throw TesseraError(.invalidArgument) }
    // A map named twice can never match a manifest, whose maps are distinct
    // objects.
    for index in maps.indices {
      guard maps[index].isValid else { throw TesseraError(.invalidHandle) }
      for earlier in 0..<index where maps[earlier].raw == maps[index].raw {
        throw TesseraError(.invalidArgument)
      }
    }
    return Handle(
      raw: try callWide(
        TarwinCall.probeAttach, count: 7,
        (
          probe.raw, hook.rawValue, point, address(image.baseAddress), UInt64(image.count),
          address(maps.baseAddress), UInt64(maps.count), 0, 0, 0, 0, 0
        )
      ).first)
  }
}

/// The reading end of a probe's ring map. The kernel writes fixed-size
/// records and publishes the count written; the reader copies a record out
/// and then releases its slot by publishing the count read. One reader per
/// ring: keep it in the thread that reads.
public struct ProbeRingReader: ~Copyable {
  /// Records the ring holds: a power of two from 64 to 65,536.
  public let capacity: UInt64
  /// Bytes of each record, at most 256.
  public let recordBytes: Int
  private let slots: UnsafeRawBufferPointer
  private let head: UnsafePointer<Atomic<UInt64>>
  private let tail: UnsafeMutablePointer<Atomic<UInt64>>
  /// Records taken so far.
  public private(set) var consumed: UInt64
  /// False once the kernel's count stopped making sense. Nothing is read
  /// from such a ring again.
  public private(set) var isValid = true

  public enum Step: Equatable, Sendable {
    /// Nothing unread.
    case empty
    /// One record was copied out.
    case record
    /// The shared counts contradict each other and the ring is abandoned,
    /// or the buffer given is smaller than a record.
    case invalid
  }

  /// `slots` is the ring's storage, mapped for reading; `head` the count
  /// the kernel publishes and `tail` the count this reader releases.
  public init?(
    capacity: UInt64, recordBytes: Int, slots: UnsafeRawBufferPointer,
    head: UnsafePointer<Atomic<UInt64>>, tail: UnsafeMutablePointer<Atomic<UInt64>>
  ) {
    guard capacity >= 64, capacity <= 65_536, capacity & (capacity - 1) == 0,
      recordBytes > 0, recordBytes <= 256, slots.baseAddress != nil,
      slots.count == Int(capacity) * recordBytes
    else { return nil }
    self.capacity = capacity
    self.recordBytes = recordBytes
    self.slots = slots
    self.head = head
    self.tail = tail
    consumed = tail.pointee.load(ordering: .relaxed)
  }

  /// The reading end of the ring in `memory`, the mapping of the Memory
  /// object that was passed to `probeAttach` for a ring map of `capacity`
  /// records of `recordBytes` each, mapped readable and writable. Nil when
  /// the mapping is misaligned or shorter than that ring.
  public init?(memory: UnsafeMutableRawBufferPointer, capacity: UInt64, recordBytes: Int) {
    guard let base = memory.baseAddress,
      UInt(bitPattern: base) % UInt(MemoryLayout<Atomic<UInt64>>.alignment) == 0,
      let bytes = ProbeRingLayout.memoryBytes(capacity: capacity, recordBytes: recordBytes),
      memory.count >= bytes
    else { return nil }
    self.init(
      capacity: capacity, recordBytes: recordBytes,
      slots: UnsafeRawBufferPointer(
        start: base + ProbeRingLayout.slotsOffset, count: bytes - ProbeRingLayout.slotsOffset),
      head: UnsafePointer(
        (base + ProbeRingLayout.writtenOffset).assumingMemoryBound(to: Atomic<UInt64>.self)),
      tail: (base + ProbeRingLayout.readOffset).assumingMemoryBound(to: Atomic<UInt64>.self))
  }

  /// Records written and not yet taken; zero for an abandoned ring.
  public var unread: UInt64 {
    let written = head.pointee.load(ordering: .acquiring)
    return isValid && written >= consumed && written - consumed <= capacity
      ? written - consumed : 0
  }

  /// Copies the oldest unread record into `out`, which holds at least
  /// `recordBytes`, and releases its slot to the kernel.
  public mutating func next(into out: UnsafeMutableRawBufferPointer) -> Step {
    guard isValid, out.count >= recordBytes else { return .invalid }
    let written = head.pointee.load(ordering: .acquiring)
    guard written >= consumed, written - consumed <= capacity else {
      isValid = false
      return .invalid
    }
    if written == consumed { return .empty }
    let start = Int(consumed & (capacity - 1)) * recordBytes
    out.baseAddress!.copyMemory(from: slots.baseAddress! + start, byteCount: recordBytes)
    consumed += 1
    tail.pointee.store(consumed, ordering: .releasing)
    return .record
  }
}
