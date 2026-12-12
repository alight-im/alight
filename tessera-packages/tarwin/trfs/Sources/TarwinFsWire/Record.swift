import TarwinIPC

// A.5 request records use volume-local numbers, never process handles or
// addresses. One locked channel belongs to one server instance and volume.
public enum FsOp: UInt16, Equatable {
  case lookup = 1
  case getAttributes = 2
  case setAttributes = 3
  case read = 4
  case write = 5
  case create = 6
  case remove = 7
  case rename = 8
  case readDirectory = 9
  case link = 10
  case symbolicLink = 11
  case readLink = 12
  case flush = 13
  case sync = 14
  case statFileSystem = 15
  case watch = 16
  case getXattr = 17
  case setXattr = 18
  case listXattr = 19
  case removeXattr = 20
  case allocate = 21
  case clone = 22
}

public enum FsShareRequirement: UInt8, Equatable {
  case forbidden, optional, required
}

/// Direction of the request-exclusive Memory shares an operation may use.
/// This is a capability-minimization boundary, not a server convenience:
/// even a well-behaved server never receives a writable output share for an
/// operation that cannot produce output, nor an input share it cannot consume.
public struct FsOperationShape: Equatable {
  public let input: FsShareRequirement
  public let output: FsShareRequirement
  public let producesOutput: Bool

  public init(
    input: FsShareRequirement, output: FsShareRequirement, producesOutput: Bool
  ) {
    self.input = input
    self.output = output
    self.producesOutput = producesOutput
  }
}

public func fsOperationShape(_ op: FsOp) -> FsOperationShape {
  switch op {
  case .lookup:
    return .init(input: .required, output: .required, producesOutput: true)
  case .getAttributes:
    return .init(input: .forbidden, output: .required, producesOutput: true)
  case .setAttributes:
    // The defined operation is resize: the new size is already the offset.
    // No input bytes have a meaning to carry beside it.
    return .init(input: .forbidden, output: .forbidden, producesOutput: false)
  case .read:
    return .init(input: .forbidden, output: .optional, producesOutput: true)
  case .write:
    return .init(input: .optional, output: .forbidden, producesOutput: false)
  case .create:
    return .init(input: .required, output: .required, producesOutput: true)
  case .remove:
    return .init(input: .required, output: .forbidden, producesOutput: false)
  case .rename:
    return .init(input: .required, output: .forbidden, producesOutput: false)
  case .readDirectory:
    return .init(input: .forbidden, output: .required, producesOutput: true)
  case .link:
    return .init(input: .required, output: .forbidden, producesOutput: false)
  case .symbolicLink:
    return .init(input: .required, output: .required, producesOutput: true)
  case .readLink:
    return .init(input: .forbidden, output: .required, producesOutput: true)
  case .flush, .sync:
    return .init(input: .forbidden, output: .forbidden, producesOutput: false)
  case .statFileSystem:
    return .init(input: .forbidden, output: .required, producesOutput: true)
  case .watch:
    // A watch subscription is a long poll whose only defined completion is
    // the packed event stream in its output share. Without that share the
    // request cannot report anything and is malformed, not a no-op.
    return .init(input: .forbidden, output: .required, producesOutput: true)
  case .getXattr:
    return .init(input: .required, output: .required, producesOutput: true)
  case .setXattr, .removeXattr, .allocate:
    return .init(input: .required, output: .forbidden, producesOutput: false)
  case .clone:
    return .init(input: .forbidden, output: .forbidden, producesOutput: false)
  case .listXattr:
    return .init(input: .forbidden, output: .required, producesOutput: true)
  }
}

private func shareAllowed(
  _ requirement: FsShareRequirement, _ id: UInt64, _ bytes: UInt32
) -> Bool {
  switch requirement {
  case .forbidden: return id == 0 && bytes == 0
  case .optional: return (id == 0) == (bytes == 0)
  case .required: return id != 0 && bytes != 0
  }
}

public func fsRequestShapeValid(_ record: FsRecord) -> Bool {
  let shape = fsOperationShape(record.op)
  return shareAllowed(shape.input, record.input, record.inputBytes)
    && shareAllowed(shape.output, record.output, record.outputBytes)
}

/// True when the fields of one operation use their Appendix A.5 meanings.
/// The record is the only authority a server has for these fields: an
/// operation-specific value left nonzero by accident is never harmless
/// padding, because a server cannot distinguish it from a request for a
/// different operation. Shape checks that depend on the bytes inside a
/// share remain the serving volume's responsibility; this is the exact
/// fixed-record half of the contract.
private func fsOperationFieldsValid(_ record: FsRecord) -> Bool {
  switch record.op {
  case .lookup, .getAttributes, .remove, .link, .symbolicLink, .readLink,
    .flush, .sync, .statFileSystem, .watch, .getXattr, .setXattr, .listXattr,
    .removeXattr, .clone:
    return record.offset == 0
  case .create:
    return record.offset == 1 || record.offset == 2
  case .setAttributes, .read, .write, .rename, .readDirectory, .allocate:
    // Size, byte position, append sentinel, rename mode, directory cursor
    // and allocation position are the operation's payload in `offset`.
    return true
  }
}

/// True when one already-decoded request is a valid A.5 operation shape.
/// In addition to share direction and range checks, operation-specific wire
/// facts are part of validity: a rename carries a defined mode in `offset`,
/// `allocate` carries exactly its twelve-byte length/options input, the
/// operations whose offset has no meaning carry zero there, and `create`
/// carries only its file/directory kind. Read positions are byte positions:
/// reading beyond end-of-file is an ordinary short answer, so their check is
/// the representability of the last requested position. A positional write is
/// stricter because file length is a u64: it may end exactly at `UInt64.max`
/// but may never cross it. Output-share capacity is not collapsed into these
/// facts: too little room is an operation answer (invalid, unsupported or
/// no-space as the operation defines), not a different wire operation.
public func fsRequestValid(_ record: FsRecord) -> Bool {
  guard record.id != 0, record.node != 0,
    (record.other != 0) == (record.op == .rename || record.op == .link || record.op == .clone),
    (record.input == 0) == (record.inputBytes == 0),
    (record.output == 0) == (record.outputBytes == 0),
    record.input == 0 || record.input != record.output,
    record.op != .read || record.outputBytes == 0
      || UInt64(record.outputBytes - 1) <= .max - record.offset,
    record.op != .write || record.inputBytes == 0 || record.offset == .max
      || UInt64(record.inputBytes) <= .max - record.offset,
    fsOperationFieldsValid(record),
    record.op != .rename || FsRenameMode(rawValue: record.offset) != nil,
    record.op != .allocate || record.inputBytes == 12
  else { return false }
  return fsRequestShapeValid(record)
}

/// The mode of a `rename` request, carried in its offset (Appendix A.5):
/// no-replace fails when the destination exists, replace displaces an
/// existing destination file or symbolic link atomically, and exchange
/// swaps the inode identities of two existing file or symbolic-link names
/// atomically. Replace and exchange never displace a directory, a directory
/// moves only to an absent destination, and mode 0 is invalid. A server
/// whose backing file system cannot perform a mode answers unsupported
/// rather than emulating it non-atomically.
public enum FsRenameMode: UInt64, Equatable {
  case noReplace = 1
  case replace = 2
  case exchange = 3
}

/// A write offset of UInt64.max is the protocol's atomic append position.
public struct FsRecord: Equatable {
  public let op: FsOp
  public let id: UInt64
  public let node: UInt64
  public let other: UInt64
  public let offset: UInt64
  public let input: UInt64
  public let output: UInt64
  public let inputBytes: UInt32
  public let outputBytes: UInt32

  public init(
    op: FsOp, id: UInt64, node: UInt64, other: UInt64, offset: UInt64, input: UInt64,
    output: UInt64, inputBytes: UInt32, outputBytes: UInt32
  ) {
    self.op = op
    self.id = id
    self.node = node
    self.other = other
    self.offset = offset
    self.input = input
    self.output = output
    self.inputBytes = inputBytes
    self.outputBytes = outputBytes
  }
}

private func get(_ r: borrowing RingRecord, _ i: Int) -> UInt64 {
  UInt64(r.words[i]) | UInt64(r.words[i + 1]) << 32
}
private func put(_ r: inout RingRecord, _ i: Int, _ v: UInt64) {
  r.words[i] = UInt32(truncatingIfNeeded: v)
  r.words[i + 1] = UInt32(v >> 32)
}
extension FsRecord {
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(op.rawValue) << 16
    put(&r, 2, id)
    put(&r, 4, node)
    put(&r, 6, other)
    put(&r, 8, offset)
    put(&r, 10, input)
    put(&r, 12, output)
    r.words[14] = inputBytes
    r.words[15] = outputBytes
    return r
  }
  /// Decode one canonical request record. In addition to share direction and
  /// range checks, operation-specific wire facts are part of the record's
  /// validity: a rename carries a defined mode in `offset`, and `allocate`
  /// carries exactly its twelve-byte length/options input.
  public init?(record r: borrowing RingRecord) {
    guard r.words[0] & 0xffff == 1, r.words[1] == 0,
      let op = FsOp(rawValue: UInt16(r.words[0] >> 16))
    else { return nil }
    for i in 16..<32 where r.words[i] != 0 { return nil }
    let id = get(r, 2)
    let node = get(r, 4)
    let other = get(r, 6)
    let off = get(r, 8)
    let input = get(r, 10)
    let out = get(r, 12)
    let n = r.words[14]
    let m = r.words[15]
    self.init(
      op: op, id: id, node: node, other: other, offset: off, input: input, output: out,
      inputBytes: n, outputBytes: m)
    guard fsRequestValid(self) else { return nil }
  }
}

/// Private volume protocol statuses. The kernel maps them to its own errors;
/// a server does not choose a subsystem, an object handle or a memory address.
public enum FsStatus: UInt16, Sendable {
  case ok = 0
  case notFound, denied, invalid, io, noSpace, unsupported, busy, exists, notDirectory, notEmpty,
    readOnly
}
/// `produced` is output bytes for output-producing operations and consumed
/// input bytes for `write`; it is zero for every other successful operation.
public struct FsReply: Equatable {
  public let epoch: UInt64, id: UInt64, status: FsStatus, produced: UInt32
  public init?(epoch: UInt64, id: UInt64, status: FsStatus, produced: UInt32) {
    guard epoch != 0, id != 0, status == .ok || produced == 0 else { return nil }
    self.epoch = epoch
    self.id = id
    self.status = status
    self.produced = produced
  }
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(status.rawValue) << 16
    put(&r, 2, id)
    put(&r, 4, epoch)
    r.words[6] = produced
    return r
  }
  public init?(record r: borrowing RingRecord) {
    guard r.words[0] & 0xffff == 1, r.words[1] == 0,
      let status = FsStatus(rawValue: UInt16(r.words[0] >> 16))
    else { return nil }
    for i in 7..<32 where r.words[i] != 0 { return nil }
    self.init(epoch: get(r, 4), id: get(r, 2), status: status, produced: r.words[6])
  }
}
