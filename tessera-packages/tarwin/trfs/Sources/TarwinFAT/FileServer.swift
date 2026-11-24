import TarwinFsWire
import TarwinReadOnlyFS

/// Answers the A.5 requests of one mounted FAT volume. Request shapes are
/// those of every writable server: `create` takes the name as input and
/// the kind in `offset` (1 file, 2 directory) and returns the new node;
/// `remove` takes the name; `rename` takes `old 0x00 new` from directory
/// `node` to directory `other`; `setAttributes` sets the file size to
/// `offset`; `write` at offset `UInt64.max` appends; `flush` and `sync`
/// make everything written so far durable. The format has no links and no
/// extended attributes, so those operations are unsupported.
public struct FatRequestHandler<M: MutableVolumeMedia>: FsRequestHandler {
  public let volume: FatFileSystem<M>
  public init(_ volume: FatFileSystem<M>) { self.volume = volume }

  public mutating func handle<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  ) {
    guard !volume.broken else { return (.io, 0) }
    volume.trim()
    volume.wrote = false
    do {
      return (.ok, try serve(r, shares: &shares))
    } catch let failure as FatFailure {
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
    guard r.inputBytes > 0, r.inputBytes <= 1 << 20 else { throw FatFailure(.invalid) }
    guard let bytes = shares.load(request: r.id, share: r.input, length: r.inputBytes) else {
      throw FatFailure(.denied)
    }
    return bytes
  }
  private func output<S: ReadOnlyShares & ~Copyable>(
    _ r: FsRecord, _ shares: inout S, _ bytes: [UInt8]
  ) throws -> UInt32 {
    guard bytes.count <= Int(r.outputBytes) else { throw FatFailure(.noSpace) }
    guard shares.store(request: r.id, share: r.output, capacity: r.outputBytes, bytes: bytes)
    else { throw FatFailure(.denied) }
    return UInt32(bytes.count)
  }
  private func word(_ id: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: id >> ($0 * 8)) } }

  private func serve<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) throws
    -> UInt32
  {
    func require(_ condition: Bool) throws {
      if !condition { throw FatFailure(.invalid) }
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
      try require(r.output == 0 && r.offset == 0 && r.other != 0)
      let names = try input(r, &shares)
      guard let cut = names.firstIndex(of: 0) else { throw FatFailure(.invalid) }
      try volume.rename(
        parent: r.node, name: Array(names[..<cut]), to: r.other,
        newName: Array(names[(cut + 1)...]))
      return 0
    case .flush, .sync:
      try require(r.input == 0 && r.output == 0 && r.offset == 0)
      try volume.sync()
      return 0
    case .statFileSystem:
      try require(r.input == 0 && r.offset == 0 && r.outputBytes >= 64)
      return try output(r, &shares, try volume.statistics().bytes())
    default:
      throw FatFailure(.unsupported)
    }
  }
}

/// The user-space server of one writable FAT volume.
public typealias FatFileServer<M: MutableVolumeMedia> = FsRequestServer<FatRequestHandler<M>>
