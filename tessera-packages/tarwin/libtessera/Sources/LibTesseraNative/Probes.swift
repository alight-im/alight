import LibTesseraTarwin
import Synchronization
import TarwinABI

// Tarwin.md section 27: a probe is a signed module attached to a kernel
// hook. Attaching needs the `Probe` resource, which the trace service and
// the network service hold, so `Probe.attach` is train-private (EX-003).
// What a probe reports reaches its service through rings in memory the two
// share; reading one enters the kernel never (LT-035).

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
}

extension LibTessera {
  /// Attaches the signed probe `image` to the hook point `point` of family
  /// `hook`. `probe` is the `Probe` resource. `maps` are the map objects the
  /// probe runs against, in the order its manifest declares them; the
  /// kernel refuses an attachment whose hook or maps differ from what the
  /// signed image declares. The probe stays attached until the last handle
  /// to the returned object is closed.
  public mutating func probeAttach(
    probe: Handle, image: UnsafeRawBufferPointer, hook: ProbeHook, point: UInt64,
    maps: UnsafeBufferPointer<Handle>
  ) throws(TesseraError) -> Handle {
    guard !image.isEmpty, point != 0, maps.count <= ProbeLimits.maps else {
      throw TesseraError(.invalidArgument)
    }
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
