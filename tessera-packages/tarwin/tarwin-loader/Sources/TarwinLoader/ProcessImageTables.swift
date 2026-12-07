// The images registered with one process (Tarwin.md section 7.2 step 4:
// "Registers the image's trap-site table and unwind tables with the process,
// so traps and faults are reported per TVISA.md section 17.10"). A binding
// installer returns an `ImageLoadRegistration` for an image it bound; this
// is where the process keeps it, at the image's final addresses, and what
// the trap path asks:
//
//   - `trapCode(at:)`: the code the trap-site table gives the trap
//     instruction at a program counter, which is the runtime code of the
//     exception message (section 11.4 rule 2);
//   - `unwindTables(containing:)`: the unwind index, frame and LSDA
//     sections of the image a program counter lies in, for the report and
//     for the process's unwinder;
//   - `systemCallRange`: the one interval of the process in which a
//     system-call instruction is legal (section 10.1).
//
// The records are kept sorted by address in storage the kernel pins for the
// process, so each question is a binary search over the process's images
// and, for a trap, another over the image's table: neither grows with the
// images of other processes or with the traps taken. Registration moves the
// records above the new one, at most the process's image count, once per
// load. The table has no lock of its own: registration, withdrawal and the
// questions run under the process's exclusion for its images.
//
// A record borrows the image's signed bytes (the trap-site table is read in
// place). The kernel keeps them pinned while an instance is held (the
// hold of `ImageInstanceCache`), and withdraws the record before it gives
// the hold back.

/// A section of a registered image at its final address.
public struct ProcessImageSection: Equatable, Sendable {
  public let address: UInt64
  public let bytes: UInt64

  public init(address: UInt64, bytes: UInt64) {
    self.address = address
    self.bytes = bytes
  }
}

/// The unwind tables of the image a program counter lies in.
public struct ProcessImageUnwind: Equatable, Sendable {
  /// The image's reservation in the process.
  public let image: Range<UInt64>
  /// `.eh_frame_hdr` and `.eh_frame`, a pair.
  public let index: ProcessImageSection?
  public let frame: ProcessImageSection?
  /// `.tirlsda`, when the image has one.
  public let lsda: ProcessImageSection?
}

/// One registered image. Storage for `ProcessImageTables` is a buffer of
/// these; the table alone reads and writes them.
public struct ProcessImageRecord {
  var range: Range<UInt64> = 0..<0
  var trap: ImageTrapCursor? = nil
  var index: ProcessImageSection? = nil
  var frame: ProcessImageSection? = nil
  var lsda: ProcessImageSection? = nil
  var gpuEntryCount: UInt32 = 0
  var serial: UInt64 = 0

  public init() {}
}

/// Names one registration, for its withdrawal.
public struct ProcessImageHandle: Equatable, Sendable {
  /// The image's base address in the process.
  public let base: UInt64
  let serial: UInt64
}

public enum ProcessImageRegister: Equatable {
  case registered(ProcessImageHandle)
  /// Every record holds an image.
  case full
  /// The reservation is empty or shares an address with a registered image.
  case overlaps
  /// A table of the registration does not lie inside the reservation.
  case outsideImage
  /// The registration carries a system-call interval and the process has
  /// one already, or the interval is not inside the image.
  case systemCallRange
  /// The registration's retained signed bytes overlap the table's mutable
  /// registration records, so they cannot remain immutable evidence.
  case imageMemoryOverlaps
}

public struct ProcessImageTables: ~Copyable {
  private let records: UnsafeMutableBufferPointer<ProcessImageRecord>
  /// Images registered: `records[0..<count]`, ascending by address.
  public private(set) var count = 0
  /// How many images the pinned registration storage can hold. Batch
  /// publication uses it to refuse insufficient capacity before mutation.
  public var capacity: Int { records.count }
  private var serials: UInt64 = 0
  private var systemCalls: Range<UInt64>? = nil
  private var systemCallSerial: UInt64 = 0

  /// The table over storage the caller pins for the process's lifetime and
  /// gives to nothing else; its size bounds the process's images.
  public init(records: UnsafeMutableBufferPointer<ProcessImageRecord>) {
    self.records = records
  }

  /// The one interval in which the process may execute a system-call
  /// instruction: LibTessera's executable segment once it is registered.
  public var systemCallRange: Range<UInt64>? { systemCalls }

  /// Index of the first record whose reservation ends above `address`.
  private func firstEnding(above address: UInt64) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = low + (high - low) / 2
      if records[mid].range.upperBound <= address { low = mid + 1 } else { high = mid }
    }
    return low
  }

  private func record(containing address: UInt64) -> Int? {
    let at = firstEnding(above: address)
    guard at < count, records[at].range.lowerBound <= address else { return nil }
    return at
  }

  private static func place(
    _ section: ImageSectionExtent?, in range: Range<UInt64>
  ) -> (ProcessImageSection?, Bool) {
    guard let section else { return (nil, true) }
    let bytes = UInt64(section.fileRange.count)
    let span = range.upperBound - range.lowerBound
    guard section.imageAddress <= span, bytes <= span - section.imageAddress
    else { return (nil, false) }
    return (ProcessImageSection(address: range.lowerBound + section.imageAddress, bytes: bytes), true)
  }

  /// Register what the installer returned for the image bound at
  /// `placement`. The registration retains signed bytes for later trap
  /// lookup, so its backing must be outside this table's mutable records.
  /// Anything but `.registered` changes nothing.
  public mutating func register(
    _ registration: ImageLoadRegistration, placement: ImagePlacementReservation
  ) -> ProcessImageRegister {
    let range = placement.range
    guard !range.isEmpty else { return .overlaps }
    let at = firstEnding(above: range.lowerBound)
    if at < count, records[at].range.lowerBound < range.upperBound { return .overlaps }
    guard count < records.count else { return .full }
    guard registration.exceptionTables.trap?.memoryDisjoint(from: pinnedBufferExtent(records))
      ?? true
    else { return .imageMemoryOverlaps }

    let tables = registration.exceptionTables
    let (index, indexFits) = Self.place(tables.unwindIndex, in: range)
    let (frame, frameFits) = Self.place(tables.unwindFrame, in: range)
    let (lsda, lsdaFits) = Self.place(tables.lsda, in: range)
    guard indexFits, frameFits, lsdaFits else { return .outsideImage }
    if let calls = registration.systemCallRange {
      guard systemCalls == nil, !calls.isEmpty, calls.lowerBound >= range.lowerBound,
        calls.upperBound <= range.upperBound
      else { return .systemCallRange }
    }

    var move = count
    while move > at {
      records[move] = records[move - 1]
      move -= 1
    }
    serials += 1
    var record = ProcessImageRecord()
    record.range = range
    record.trap = tables.trap
    record.index = index
    record.frame = frame
    record.lsda = lsda
    record.gpuEntryCount = registration.gpuEntryCount
    record.serial = serials
    records[at] = record
    count += 1
    if let calls = registration.systemCallRange {
      systemCalls = calls
      systemCallSerial = serials
    }
    return .registered(ProcessImageHandle(base: range.lowerBound, serial: serials))
  }

  /// Withdraw a registration, before the image is unmapped. False, and
  /// nothing changes, when `handle` names no current registration.
  public mutating func withdraw(_ handle: ProcessImageHandle) -> Bool {
    guard let at = record(containing: handle.base),
      records[at].range.lowerBound == handle.base, records[at].serial == handle.serial
    else { return false }
    var move = at
    while move + 1 < count {
      records[move] = records[move + 1]
      move += 1
    }
    count -= 1
    records[count] = ProcessImageRecord()
    if systemCalls != nil, systemCallSerial == handle.serial { systemCalls = nil }
    return true
  }

  /// The trap-site code of the trap instruction at `pc`: nil when `pc` is
  /// in no registered image or its image's table lists no site there, in
  /// which case the fault is not a TIR trap.
  public func trapCode(at pc: UInt64) -> UInt16? {
    guard let at = record(containing: pc), let trap = records[at].trap else { return nil }
    let offset = pc - records[at].range.lowerBound
    guard offset <= UInt64(UInt32.max) else { return nil }
    return trap.code(at: UInt32(offset))
  }

  /// The unwind tables of the image `pc` lies in, or nil when it lies in
  /// no registered image.
  public func unwindTables(containing pc: UInt64) -> ProcessImageUnwind? {
    guard let at = record(containing: pc) else { return nil }
    let record = records[at]
    return ProcessImageUnwind(
      image: record.range, index: record.index, frame: record.frame, lsda: record.lsda)
  }

  /// The `.tirgpu` entry count of the image registered under `handle`.
  public func gpuEntryCount(_ handle: ProcessImageHandle) -> UInt32? {
    guard let at = record(containing: handle.base), records[at].serial == handle.serial
    else { return nil }
    return records[at].gpuEntryCount
  }
}
