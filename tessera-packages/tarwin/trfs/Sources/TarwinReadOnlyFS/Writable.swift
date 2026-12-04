import TarwinFsWire

/// Why a request of a writable volume ends; the status is what the server
/// answers.
public struct FsFailure: Error, Equatable {
  private let raw: UInt16
  public var status: FsStatus { FsStatus(rawValue: raw) ?? .io }
  public init(_ status: FsStatus) { raw = status.rawValue }
}

/// A mounted volume a server may change. Every operation throws an
/// `FsFailure` with the status to answer.
public protocol WritableVolume: AnyObject {
  /// A write to the medium failed part-way through a change; every later
  /// request is refused.
  var broken: Bool { get }
  /// The current request has written to the medium.
  var wrote: Bool { get set }
  /// Stops serving: the medium holds part of a change.
  func fail()
  /// Brings the volume's caches back under their budgets; called between
  /// requests.
  func trim()

  func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64
  func attributes(_ id: UInt64) throws -> FsEntry
  func entry(parent: UInt64, index: UInt64) throws -> FsEntry?
  func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8]
  /// `offset` `UInt64.max` appends; answers the bytes written.
  func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int
  func resize(_ id: UInt64, to size: UInt64) throws
  func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64
  func remove(parent: UInt64, name: [UInt8]) throws
  /// `mode` is the A.5 rename mode the request carries. Because one server
  /// answers one request at a time and owns its medium exclusively, a mode
  /// enforced inside the request is atomic for the volume.
  func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws
  func sync() throws
  func statistics() throws -> FsVolumeStatistics
}

/// Answers the A.5 requests of one mounted writable volume. Request shapes
/// are those of every writable server: `create` takes the name as input and
/// the kind in `offset` (1 file, 2 directory) and returns the new node;
/// `remove` takes the name; `rename` takes `old 0x00 new` from directory
/// `node` to directory `other`; `setAttributes` sets the file size to
/// `offset`; `write` at offset `UInt64.max` appends; `flush` and `sync`
/// make everything written so far durable. Operations the volume's format
/// has nothing for (links, extended attributes) are unsupported.
public struct WritableRequestHandler<V: WritableVolume>: FsRequestHandler {
  public let volume: V
  public init(_ volume: V) { self.volume = volume }

  public mutating func handle<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  ) {
    guard !volume.broken else { return (.io, 0) }
    volume.trim()
    volume.wrote = false
    do {
      return (.ok, try serve(r, shares: &shares))
    } catch let failure as FsFailure {
      // A change that stopped after its first write is half applied; a
      // reply the kernel's share refused is not such a stop.
      if volume.wrote && failure.status != .denied { volume.fail() }
      return (failure.status, 0)
    } catch {
      return (.io, 0)
    }
  }

  private func input<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, _ shares: inout S) throws
    -> [UInt8]
  {
    guard r.inputBytes > 0, r.inputBytes <= 1 << 20 else { throw FsFailure(.invalid) }
    guard let bytes = shares.load(request: r.id, share: r.input, length: r.inputBytes) else {
      throw FsFailure(.denied)
    }
    return bytes
  }
  private func output<S: ReadOnlyShares & ~Copyable>(
    _ r: FsRecord, _ shares: inout S, _ bytes: [UInt8]
  ) throws -> UInt32 {
    guard bytes.count <= Int(r.outputBytes) else { throw FsFailure(.noSpace) }
    guard shares.store(request: r.id, share: r.output, capacity: r.outputBytes, bytes: bytes)
    else { throw FsFailure(.denied) }
    return UInt32(bytes.count)
  }
  private func word(_ id: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: id >> ($0 * 8)) }
  }

  private func serve<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) throws
    -> UInt32
  {
    func require(_ condition: Bool) throws {
      if !condition { throw FsFailure(.invalid) }
    }
    switch r.op {
    case .lookup:
      try require(r.offset == 0 && r.outputBytes >= 8)
      return try output(r, &shares, word(try volume.lookup(parent: r.node, name: input(r, &shares))))
    case .getAttributes:
      try require(r.input == 0 && r.offset == 0 && r.outputBytes > 0)
      return try output(r, &shares, try volume.attributes(r.node).bytes())
    case .readDirectory:
      try require(r.input == 0 && r.outputBytes > 0)
      guard let entry = try volume.entry(parent: r.node, index: r.offset) else { return 0 }
      return try output(r, &shares, entry.bytes())
    case .read:
      try require(r.input == 0 && r.outputBytes <= 1 << 20)
      return try output(
        r, &shares, try volume.read(r.node, offset: r.offset, count: Int(r.outputBytes)))
    case .write:
      try require(r.output == 0 && r.inputBytes <= 1 << 20)
      let bytes = r.inputBytes == 0 ? [] : try input(r, &shares)
      return UInt32(try volume.write(r.node, offset: r.offset, bytes: bytes))
    case .setAttributes:
      try require(r.input == 0 && r.output == 0)
      try volume.resize(r.node, to: r.offset)
      return 0
    case .create:
      try require((r.offset == 1 || r.offset == 2) && r.outputBytes >= 8)
      let name = try input(r, &shares)
      // The reply has to fit before the entry exists.
      let id = try volume.create(parent: r.node, name: name, directory: r.offset == 2)
      return try output(r, &shares, word(id))
    case .remove:
      try require(r.output == 0 && r.offset == 0)
      try volume.remove(parent: r.node, name: input(r, &shares))
      return 0
    case .rename:
      // The offset is the A.5 mode. Neither writable format of this
      // handler can exchange two names without a partial-change window on
      // a power cut, so exchange is unsupported here rather than emulated.
      try require(r.output == 0 && r.other != 0)
      guard let mode = FsRenameMode(rawValue: r.offset) else { throw FsFailure(.invalid) }
      if mode == .exchange { throw FsFailure(.unsupported) }
      let names = try input(r, &shares)
      guard let cut = names.firstIndex(of: 0) else { throw FsFailure(.invalid) }
      try volume.rename(
        parent: r.node, name: Array(names[..<cut]), to: r.other,
        newName: Array(names[(cut + 1)...]), mode: mode)
      return 0
    case .flush, .sync:
      try require(r.input == 0 && r.output == 0 && r.offset == 0)
      try volume.sync()
      return 0
    case .statFileSystem:
      try require(r.input == 0 && r.offset == 0 && r.outputBytes >= 64)
      return try output(r, &shares, try volume.statistics().bytes())
    default:
      throw FsFailure(.unsupported)
    }
  }
}
