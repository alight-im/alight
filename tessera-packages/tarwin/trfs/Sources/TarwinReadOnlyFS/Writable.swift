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
  /// enforced inside the request is atomic for the volume. Renaming one
  /// exact link onto itself is a successful no-op for replace and exchange
  /// even when the backing cannot exchange distinct names; no-replace
  /// answers exists because that destination is occupied.
  func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws
  func sync() throws
  func statistics() throws -> FsVolumeStatistics

  /// Links the existing regular file `id` under `name` in directory
  /// `directory`. Linking a directory or symbolic link is invalid; a format
  /// without hard links is unsupported.
  func link(_ id: UInt64, into directory: UInt64, name: [UInt8]) throws
  /// Creates a symbolic link whose target is opaque bytes preserved for the
  /// kernel's confined resolver and answers the new node. The target is
  /// never resolved or opened by the volume itself.
  func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64
  /// Reads the opaque target bytes of the symbolic link `id`.
  func readLink(_ id: UInt64) throws -> [UInt8]
  /// Answers the exact value bytes of one extended attribute.
  func getXattr(_ id: UInt64, name: [UInt8]) throws -> [UInt8]
  /// Creates or replaces one extended attribute with exact value bytes.
  func setXattr(_ id: UInt64, name: [UInt8], value: [UInt8]) throws
  /// Answers every extended attribute name of the node.
  func listXattr(_ id: UInt64) throws -> [[UInt8]]
  /// Removes one extended attribute.
  func removeXattr(_ id: UInt64, name: [UInt8]) throws
  /// Preallocates, punches or zeroes nonzero `length` bytes at `offset`
  /// without changing the file's length. The options are LibTessera's
  /// allocate bits.
  func allocate(_ id: UInt64, at offset: UInt64, length: UInt64, options: UInt32) throws
  /// Makes the contents of regular file `destination` the contents of
  /// regular file `source`, sharing backing underneath the server where the
  /// backing filesystem can. A backing filesystem without that atomic
  /// operation answers unsupported and the caller copies.
  func clone(into destination: UInt64, from source: UInt64) throws
}

extension WritableVolume {
  /// Formats such as FAT and exFAT have no hard links, symbolic links or
  /// extended attributes: the truthful answer is unsupported, never an
  /// emulation with a copy window or a silently dropped attribute.
  public func link(_ id: UInt64, into directory: UInt64, name: [UInt8]) throws {
    throw FsFailure(.unsupported)
  }
  public func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64 {
    throw FsFailure(.unsupported)
  }
  public func readLink(_ id: UInt64) throws -> [UInt8] {
    throw FsFailure(.unsupported)
  }
  public func getXattr(_ id: UInt64, name: [UInt8]) throws -> [UInt8] {
    throw FsFailure(.unsupported)
  }
  public func setXattr(_ id: UInt64, name: [UInt8], value: [UInt8]) throws {
    throw FsFailure(.unsupported)
  }
  public func listXattr(_ id: UInt64) throws -> [[UInt8]] {
    throw FsFailure(.unsupported)
  }
  public func removeXattr(_ id: UInt64, name: [UInt8]) throws {
    throw FsFailure(.unsupported)
  }

  /// The writable formats without a backing allocation primitive still
  /// implement exact zero-range inside EOF as ordinary zero writes.
  /// Preallocation wholly inside EOF is already true of their contiguously
  /// allocated backing; backing beyond EOF, holes and partial zeroing are
  /// unsupported rather than emulated with different persistence semantics.
  public func allocate(_ id: UInt64, at offset: UInt64, length: UInt64, options: UInt32) throws {
    guard length != 0, length <= UInt64.max - offset,
      options & ~3 == 0, options & 3 != 3
    else { throw FsFailure(.invalid) }
    let entry = try attributes(id)
    guard entry.type == .file else { throw FsFailure(.invalid) }
    if options == 0 {
      guard offset < entry.size, length <= entry.size - offset else {
        throw FsFailure(.unsupported)
      }
      return
    }
    if offset >= entry.size { return }
    guard options == 2 else { throw FsFailure(.unsupported) }
    let inside = min(length, entry.size - offset)
    let zeros = [UInt8](repeating: 0, count: Int(min(UInt64(1 << 20), inside)))
    var at: UInt64 = 0
    while at < inside {
      let count = min(UInt64(zeros.count), inside - at)
      let piece = count == UInt64(zeros.count) ? zeros : Array(zeros[..<Int(count)])
      let written = try write(id, offset: offset + at, bytes: piece)
      // Positional writes may be composed: unlike append, repeating the next
      // exact position cannot interleave or duplicate bytes under the volume's
      // serialized mutation boundary. Only a zero answer is exhaustion.
      guard written != 0 else { throw FsFailure(.noSpace) }
      at += UInt64(written)
    }
  }

  public func clone(into destination: UInt64, from source: UInt64) throws {
    throw FsFailure(.unsupported)
  }
}

/// Answers the A.5 requests of one mounted writable volume. Request shapes
/// are those of every writable server: `create` takes the name as input and
/// the kind in `offset` (1 file, 2 directory) and returns the new node;
/// `remove` takes the name; `rename` takes `old 0x00 new` from directory
/// `node` to directory `other`; `setAttributes` sets the file size to
/// `offset`; `write` at offset `UInt64.max` appends; `flush` and `sync`
/// make everything written so far durable; `link` takes the new name as
/// input, links regular file `node` into directory `other` and has no
/// output; `symbolicLink` takes `name 0x00 target` with a nonempty
/// zero-free target no longer than the 4,096-byte readback contract and
/// returns the new node; `readLink` returns the target bytes;
/// extended-attribute requests
/// carry a nonempty zero-free attribute name as input (`setXattr` as
/// `name 0x00 value`); `listXattr` answers every name zero-terminated and
/// strictly ordered as exact bytes. A repeated backing name is backing
/// damage, not a second attribute. A volume whose format has nothing for an
/// operation answers unsupported.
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

  /// Whether input bytes can be one directory-entry name in the A.5 object
  /// model: the same closed shape `FsEntry` can ever carry back. Control
  /// bytes other than zero remain exact name bytes, as they are there.
  private func validName(_ name: [UInt8]) -> Bool {
    guard !name.isEmpty, name.count <= FsEntry.maximumNameBytes,
      !name.contains(0), !name.contains(47)
    else { return false }
    if name.count == 1 { return name[0] != 46 }
    if name.count == 2 { return name[0] != 46 || name[1] != 46 }
    return true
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
      let name = try input(r, &shares)
      try require(validName(name))
      return try output(r, &shares, word(try volume.lookup(parent: r.node, name: name)))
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
      try require(validName(name))
      // The reply has to fit before the entry exists.
      let id = try volume.create(parent: r.node, name: name, directory: r.offset == 2)
      return try output(r, &shares, word(id))
    case .remove:
      try require(r.output == 0 && r.offset == 0)
      let name = try input(r, &shares)
      try require(validName(name))
      try volume.remove(parent: r.node, name: name)
      return 0
    case .rename:
      // The offset is the A.5 mode. The volume is the only authority that
      // knows whether its backing filesystem has an atomic exchange; formats
      // without one answer unsupported there rather than this generic wire
      // boundary widening or narrowing the operation.
      try require(r.output == 0 && r.other != 0)
      guard let mode = FsRenameMode(rawValue: r.offset) else { throw FsFailure(.invalid) }
      let names = try input(r, &shares)
      guard let cut = names.firstIndex(of: 0) else { throw FsFailure(.invalid) }
      let oldName = Array(names[..<cut])
      let newName = Array(names[(cut + 1)...])
      try require(validName(oldName) && validName(newName))
      try volume.rename(
        parent: r.node, name: oldName, to: r.other, newName: newName, mode: mode)
      return 0
    case .allocate:
      // Input is exactly twelve bytes: length u64 at 0, options u32 at 8.
      // The volume owns whether its backing filesystem has a real allocation
      // primitive; the default keeps the established exact zero-write rule.
      try require(r.output == 0 && r.inputBytes == 12)
      let payload = try input(r, &shares)
      guard payload.count == 12 else { throw FsFailure(.denied) }
      var length: UInt64 = 0
      for index in 0..<8 { length |= UInt64(payload[index]) << (UInt64(index) * 8) }
      var options: UInt32 = 0
      for index in 0..<4 { options |= UInt32(payload[8 + index]) << (UInt32(index) * 8) }
      try volume.allocate(r.node, at: r.offset, length: length, options: options)
      return 0
    case .clone:
      // `node` is the destination and `other` the source. There are no
      // shares: sharing, or a truthful unsupported answer, is the point of
      // the operation rather than copying bytes through the kernel.
      try require(r.input == 0 && r.output == 0 && r.offset == 0)
      try volume.clone(into: r.node, from: r.other)
      return 0
    case .link:
      // Input is the exact new name; `node` is the existing regular file
      // and `other` its destination directory.
      try require(r.output == 0 && r.offset == 0)
      let name = try input(r, &shares)
      try require(validName(name))
      try volume.link(r.node, into: r.other, name: name)
      return 0
    case .symbolicLink:
      // Input is the exact byte shape `name 0x00 target`. The target is
      // opaque link contents preserved for the kernel's confined resolver;
      // this handler never resolves it.
      try require(r.offset == 0 && r.outputBytes >= 8)
      let linkInput = try input(r, &shares)
      guard let separator = linkInput.firstIndex(of: 0) else { throw FsFailure(.invalid) }
      let name = Array(linkInput[..<separator])
      let target = Array(linkInput[(separator + 1)...])
      try require(
        validName(name) && !target.isEmpty && target.count <= 4096 && !target.contains(0))
      let id = try volume.symbolicLink(parent: r.node, name: name, target: target)
      return try output(r, &shares, word(id))
    case .readLink:
      try require(r.input == 0 && r.offset == 0 && r.outputBytes > 0 && r.outputBytes <= 4096)
      return try output(r, &shares, try volume.readLink(r.node))
    case .getXattr:
      // Input is the exact attribute name; output is its exact value bytes.
      try require(r.offset == 0 && r.outputBytes > 0)
      let name = try input(r, &shares)
      try require(!name.isEmpty && !name.contains(0))
      return try output(r, &shares, try volume.getXattr(r.node, name: name))
    case .setXattr:
      // Input is `name 0x00 value`; the value is opaque and may itself
      // hold zero bytes. Offset zero is an unconditional create-or-replace.
      try require(r.output == 0 && r.offset == 0)
      let xattrInput = try input(r, &shares)
      guard let separator = xattrInput.firstIndex(of: 0), separator != xattrInput.startIndex
      else { throw FsFailure(.invalid) }
      try volume.setXattr(
        r.node, name: Array(xattrInput[..<separator]),
        value: Array(xattrInput[(separator + 1)...]))
      return 0
    case .listXattr:
      // Output is every attribute name, each terminated by zero, sorted for
      // a stable wire answer. An empty output is an empty list.
      try require(r.input == 0 && r.offset == 0 && r.outputBytes > 0)
      let names = try volume.listXattr(r.node)
      for name in names where name.isEmpty || name.contains(0) {
        throw FsFailure(.io)
      }
      let sorted = names.sorted { $0.lexicographicallyPrecedes($1) }
      if sorted.count > 1 {
        for index in 1..<sorted.count where sorted[index - 1] == sorted[index] {
          throw FsFailure(.io)
        }
      }
      return try output(r, &shares, sorted.flatMap { $0 + [0] })
    case .removeXattr:
      try require(r.output == 0 && r.offset == 0)
      let name = try input(r, &shares)
      try require(!name.isEmpty && !name.contains(0))
      try volume.removeXattr(r.node, name: name)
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
