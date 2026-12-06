import TarwinIPC
import TarwinObject

/// Copy-only compatibility caller for the original read/close entry points.
/// It never captures; encountering a copy-on-write message is a composition
/// invariant failure because that queue must be drained through its owner.
private struct NoChannelPageTransfers: ChannelPageTransfers {
  var pageSize: UInt64 { 0 }
  func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  func releaseCopyOnWrite(_ token: UInt64) {
    preconditionFailure("copy-on-write channel message without its transfer owner")
  }
}

/// The result of one channel transport operation, in the error vocabulary
/// the wire and the system calls share. `shouldWait` is the bounded-queue
/// backpressure answer of Tarwin §16.1: nothing was consumed and the caller
/// may wait for `WRITABLE`. `bufferTooSmall` carries the byte and handle
/// counts the message actually needs, so the caller can size its next read
/// without guessing.
public enum ChannelStatus: Equatable {
  case ok, shouldWait, peerClosed, outOfRange, invalidHandle, accessDenied, handleLimit
  /// The user payload range faulted while the memory manager captured it.
  case invalidArgument
  case bufferTooSmall(bytes: Int, handles: Int)
  /// The memory manager could not capture or read a copy-on-write payload.
  /// This is not a user wire error; composition maps it to its internal
  /// fault path after keeping the message and handle ownership exact.
  case transferFailed
}

/// The byte and handle dimensions of one queued channel message, as the
/// wire header states them and `peek` reports them to a reader sizing its
/// output buffers. Both counts are exact: a reader that offers less is
/// answered `bufferTooSmall` rather than a truncated message.
public struct ChannelSize: Equatable {
  public fileprivate(set) var bytes = 0
  public fileprivate(set) var handles = 0
  public init() {}
  init(bytes: Int, handles: Int) {
    self.bytes = bytes
    self.handles = handles
  }
}

/// One FIFO for each direction of a channel pair. Hold the pair lock and
/// the relevant process's table writer lock in kernel lock order. Buffers
/// passed to read/write must already be pinned and disjoint from the queue.
@safe
public struct ChannelQueue: ~Copyable {
  public static var defaultMessages: Int { 1024 }
  public static var maxMessages: Int { 65_536 }
  public static var maxBytes: Int { 4 * 1024 * 1024 }
  private let lengths: UnsafeMutableBufferPointer<ChannelSize>
  private let payload: UnsafeMutableRawBufferPointer
  private let grants: UnsafeMutableBufferPointer<ObjectGrant>
  private let transferSlots: UnsafeMutableBufferPointer<UInt64>?
  // The account charged for each queued message's copied bytes, or zero.
  private let owners: UnsafeMutableBufferPointer<UInt64>?
  private let accounts: ChannelBufferAccounts?
  /// The account of the process on whose behalf the queue is being written
  /// (Tarwin §14.5), or zero for the kernel. The owner sets it, under the
  /// pair's lock, before each use of the queue.
  public var writer: UInt64 = 0
  private var first = 0, readOffset = 0, storedBytes = 0
  /// Logical payload bytes queued in both copied and copy-on-write messages.
  /// This is the backpressure accounting required by LibTessera's channel
  /// byte quota; `storedBytes` is only the circular kernel-copy occupancy.
  public private(set) var count = 0, usedBytes = 0
  public private(set) var senderClosed = false, receiverClosed = false

  /// Lengths and bytes are initialized storage. Grant storage is uninitialized
  /// and holds exactly the slots for unread handles. Close the receiver before
  /// releasing any storage. Smaller channel quotas may be supplied by the job.
  ///
  /// With `owners` (one word for each message) and `accounts`, the bytes a
  /// message occupies in `bytes` are charged to its writer's account while
  /// the message is queued (Tarwin §13.13).
  public init?(
    lengths: UnsafeMutableBufferPointer<ChannelSize>,
    bytes: UnsafeMutableRawBufferPointer, grants: UnsafeMutableBufferPointer<ObjectGrant>,
    transfers: UnsafeMutableBufferPointer<UInt64>? = nil,
    owners: UnsafeMutableBufferPointer<UInt64>? = nil, accounts: ChannelBufferAccounts? = nil
  ) {
    guard (1...Self.maxMessages).contains(lengths.count), (1...Self.maxBytes).contains(bytes.count),
      grants.count == lengths.count * 64, unsafe lengths.baseAddress != nil, unsafe bytes.baseAddress != nil,
      unsafe grants.baseAddress != nil,
      unsafe transfers == nil
        || (transfers!.count == lengths.count && transfers!.baseAddress != nil),
      unsafe (owners == nil) == (accounts == nil),
      unsafe owners == nil || (owners!.count == lengths.count && owners!.baseAddress != nil)
    else { return nil }
    unsafe self.owners = unsafe owners
    self.accounts = accounts
    unsafe self.lengths = unsafe lengths
    unsafe self.payload = unsafe bytes
    unsafe self.grants = unsafe grants
    unsafe transferSlots = unsafe transfers
  }

  /// A ring position after one step. Both operands of every step are below
  /// the ring's size, so one conditional subtraction replaces the division a
  /// remainder would cost on each write and read.
  private func wrapped(_ position: Int, _ size: Int) -> Int {
    position >= size ? position - size : position
  }

  public var readable: Bool { count != 0 && !receiverClosed }
  public var writable: Bool {
    unsafe !senderClosed && !receiverClosed && count < lengths.count && usedBytes < payload.count
  }
  public var nextSize: ChannelSize? { unsafe readable ? lengths[first] : nil }

  /// Transport-only preflight for one write. Handle validation remains a
  /// separate exact-batch operation; this answers whether the bounded queue
  /// itself can accept the message without moving or consuming anything.
  func canWrite(byteCount: Int, handleCount: Int) -> Bool {
    guard handleCount <= 64, channelMessageFits(UInt64(byteCount), UInt64(handleCount)),
      !senderClosed, !receiverClosed, writable
    else { return false }
    return unsafe byteCount <= payload.count - usedBytes
  }

  /// Enqueue one copied message, moving its handles out of the sender's
  /// table with their rights. The batch is whole or nothing: every handle
  /// validates before any moves, a full queue answers `shouldWait` having
  /// consumed nothing, and a closed peer answers `peerClosed` the same way.
  /// `invalidate` and `retire` end the sender's names and object references
  /// in the composition's own locking discipline.
  public mutating func write(
    _ bytes: UnsafeRawBufferPointer, names: UnsafeBufferPointer<UInt64>,
    from table: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    unsafe write(bytes, names: names, from: &table, kernelAuthority: false,
      invalidate: invalidate, retire: retire)
  }

  /// Launcher-internal startup write. Kernel authority moves the already
  /// narrowed grants; the child's lack of Transfer must not make the
  /// Launcher's own installation fail.
  mutating func writeKernel(
    _ bytes: UnsafeRawBufferPointer, names: UnsafeBufferPointer<UInt64>,
    from table: inout HandleTable, invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    unsafe write(bytes, names: names, from: &table, kernelAuthority: true,
      invalidate: invalidate, retire: retire)
  }

  private mutating func write(
    _ bytes: UnsafeRawBufferPointer, names: UnsafeBufferPointer<UInt64>,
    from table: inout HandleTable, kernelAuthority: Bool,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    // The syscall boundary rejects an oversized handle list before copying it.
    guard names.count <= 64 else { return .outOfRange }
    let status: ChannelStatus
    if !channelMessageFits(UInt64(bytes.count), UInt64(names.count)) {
      status = .outOfRange
    } else if senderClosed || receiverClosed {
      status = .peerClosed
    } else if unsafe !writable || bytes.count > payload.count - usedBytes {
      status = .shouldWait
    } else {
      status = .ok
    }
    let slot = unsafe wrapped(first + count, lengths.count)
    var n = 0
    let result = unsafe kernelAuthority
      ? table.moveForKernel(names, invalidate: invalidate) { (g: consuming ObjectGrant) in
        if status == .ok {
          unsafe (grants.baseAddress! + slot * 64 + n).initialize(to: g)
          n += 1
        } else {
          unsafe g.drop(retire: retire)
        }
      }
      : unsafe table.moveForChannel(names, invalidate: invalidate) { (g: consuming ObjectGrant) in
        if status == .ok {
          unsafe (grants.baseAddress! + slot * 64 + n).initialize(to: g)
          n += 1
        } else {
          unsafe g.drop(retire: retire)
        }
      }
    switch result {
    case .accessDenied: return .accessDenied
    case .invalidHandle, .wrongType: return .invalidHandle
    case .allowed: break
    }
    guard status == .ok else { return status }
    if bytes.count != 0 {
      let at = unsafe wrapped(readOffset + storedBytes, payload.count)
      let leading = unsafe min(bytes.count, payload.count - at)
      unsafe (payload.baseAddress! + at).copyMemory(from: bytes.baseAddress!, byteCount: leading)
      if leading != bytes.count {
        unsafe payload.baseAddress!.copyMemory(
          from: bytes.baseAddress! + leading, byteCount: bytes.count - leading)
      }
    }
    unsafe lengths[slot].bytes = bytes.count
    unsafe lengths[slot].handles = n
    unsafe transferSlots?[slot] = 0
    if let owners = unsafe owners, let accounts {
      unsafe owners[slot] =
        writer != 0 && bytes.count != 0 && accounts.charge(writer, bytes.count) ? writer : 0
    }
    storedBytes += bytes.count
    usedBytes += bytes.count
    count += 1
    return .ok
  }

  /// Write one large page-aligned payload through the memory manager's
  /// copy-on-write snapshot boundary. The logical byte quota still applies,
  /// but no payload bytes enter the circular kernel-copy buffer. As with an
  /// ordinary write, transferable handles are consumed even when the write
  /// fails; AccessDenied or an invalid handle list is preflighted before any
  /// handle moves.
  public mutating func writeCopyOnWrite<Transfers: ChannelPageTransfers & ~Copyable>(
    address: UInt64, byteCount: Int, names: UnsafeBufferPointer<UInt64>,
    transfers: inout Transfers, from table: inout HandleTable,
    invalidate: (UInt64) -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ChannelStatus {
    guard names.count <= 64 else { return .outOfRange }
    var status: ChannelStatus
    if !channelCopyOnWriteEligible(
      address: address, byteCount: byteCount, pageSize: transfers.pageSize)
      || !channelMessageFits(UInt64(byteCount), UInt64(names.count))
    {
      status = .outOfRange
    } else if senderClosed || receiverClosed {
      status = .peerClosed
    } else if unsafe !writable || byteCount > payload.count - usedBytes {
      status = .shouldWait
    } else {
      status = .ok
    }
    if unsafe status == .ok && transferSlots == nil { status = .transferFailed }
    let slot = unsafe wrapped(first + count, lengths.count)
    var token: UInt64 = 0
    if status == .ok {
      switch transfers.captureCopyOnWrite(address: address, byteCount: byteCount) {
      case .captured(let captured) where captured != 0:
        token = captured
      case .captured:
        status = .transferFailed
      case .invalidUser:
        status = .invalidArgument
      case .internalFailure:
        status = .transferFailed
      }
    }
    var n = 0
    let result = unsafe table.moveForChannel(names, invalidate: invalidate) { (g: consuming ObjectGrant) in
      if status == .ok {
        unsafe (grants.baseAddress! + slot * 64 + n).initialize(to: g)
        n += 1
      } else {
        unsafe g.drop(retire: retire)
      }
    }
    var moveAllowed = false
    switch result {
    case .allowed: moveAllowed = true
    default: break
    }
    if token != 0, status != .ok || !moveAllowed {
      transfers.releaseCopyOnWrite(token)
      token = 0
    }
    switch result {
    case .accessDenied: return .accessDenied
    case .invalidHandle, .wrongType: return .invalidHandle
    case .allowed: break
    }
    guard status == .ok else { return status }
    unsafe lengths[slot].bytes = byteCount
    unsafe lengths[slot].handles = n
    unsafe transferSlots?[slot] = token
    // The pages of a transfer are the memory manager's, not buffer bytes.
    unsafe owners?[slot] = 0
    usedBytes += byteCount
    count += 1
    return .ok
  }

  /// Dequeue one message into the receiver's pinned buffers and handle
  /// table, the copy-only form for compositions without the page-transfer
  /// path. Output capacities too small for the head message answer
  /// `bufferTooSmall` with the exact dimensions needed and the message stays
  /// queued; a full receiver handle table answers `handleLimit` the same way.
  public mutating func read(
    into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, to table: inout HandleTable,
    size: inout ChannelSize
  ) -> ChannelStatus {
    var none = NoChannelPageTransfers()
    return unsafe read(into: bytes, names: names, to: &table, size: &size, transfers: &none)
  }

  /// Dequeue one message. A copy-on-write payload is read before its handles
  /// are installed so a snapshot failure cannot strand those handles in the
  /// receiver. Correct composition pins both output memory and the snapshot,
  /// making that failure an invariant violation rather than a user race.
  public mutating func read<Transfers: ChannelPageTransfers & ~Copyable>(
    into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, to table: inout HandleTable,
    size: inout ChannelSize, transfers: inout Transfers
  ) -> ChannelStatus {
    unsafe readIfValid(
      into: bytes, names: names, to: &table, size: &size, transfers: &transfers,
      validate: { _ in true }).0
  }

  /// Dequeue one message only when its copied bytes satisfy `validate`. The
  /// validator runs after the payload copy and before any handle is installed
  /// or the copy-on-write snapshot released. Rejection therefore leaves the
  /// message and every handle queued exactly as they were; the output buffer
  /// may contain bytes copied for inspection, but those bytes are unspecified
  /// scratch for a kernel caller rather than a consumed message.
  public mutating func readIfValid<Transfers: ChannelPageTransfers & ~Copyable>(
    into bytes: UnsafeMutableRawBufferPointer,
    names: UnsafeMutableBufferPointer<UInt64>, to table: inout HandleTable,
    size: inout ChannelSize, transfers: inout Transfers,
    validate: (UnsafeRawBufferPointer) -> Bool
  ) -> (ChannelStatus, Bool) {
    size = ChannelSize()
    guard let next = nextSize else {
      return (senderClosed || receiverClosed ? .peerClosed : .shouldWait, false)
    }
    guard next.bytes <= bytes.count, next.handles <= names.count else {
      return (.bufferTooSmall(bytes: next.bytes, handles: next.handles), false)
    }
    guard table.freeCount >= next.handles else { return (.handleLimit, false) }
    let token = unsafe transferSlots?[first] ?? 0
    if next.bytes != 0 {
      if token == 0 {
        let leading = unsafe min(next.bytes, payload.count - readOffset)
        unsafe bytes.baseAddress!.copyMemory(from: payload.baseAddress! + readOffset, byteCount: leading)
        if leading != next.bytes {
          unsafe (bytes.baseAddress! + leading).copyMemory(
            from: payload.baseAddress!, byteCount: next.bytes - leading)
        }
      } else if unsafe !transfers.readCopyOnWrite(token, byteCount: next.bytes, into: bytes) {
        return (.transferFailed, false)
      }
    }
    guard unsafe validate(UnsafeRawBufferPointer(start: bytes.baseAddress, count: next.bytes)) else {
      return (.ok, false)
    }
    for i in 0..<next.handles {
      let g = unsafe (grants.baseAddress! + first * 64 + i).move()
      switch table.installMoved(g) {
      case .installed(let name): unsafe names[i] = name
      case .limit: preconditionFailure("handle table lock or free count invariant violated")
      }
    }
    if token != 0 {
      transfers.releaseCopyOnWrite(token)
    }
    size = next
    pop()
    return (.ok, true)
  }

  /// Copy the leading bytes of the next message into `bytes` without
  /// consuming it or touching its handles: at most `bytes.count`, fewer when
  /// the message is shorter. Nil when nothing is readable or a copy-on-write
  /// snapshot could not be read. A reader that was refused for size or handle
  /// room uses this to learn whose message is at the head.
  public mutating func peekPrefix<Transfers: ChannelPageTransfers & ~Copyable>(
    into bytes: UnsafeMutableRawBufferPointer, transfers: inout Transfers
  ) -> Int? {
    guard let next = nextSize else { return nil }
    let wanted = min(next.bytes, bytes.count)
    guard wanted != 0 else { return 0 }
    let token = unsafe transferSlots?[first] ?? 0
    if token == 0 {
      let leading = unsafe min(wanted, payload.count - readOffset)
      unsafe bytes.baseAddress!.copyMemory(from: payload.baseAddress! + readOffset, byteCount: leading)
      if leading != wanted {
        unsafe (bytes.baseAddress! + leading).copyMemory(
          from: payload.baseAddress!, byteCount: wanted - leading)
      }
    } else if unsafe !transfers.readCopyOnWrite(
      token, byteCount: wanted,
      into: UnsafeMutableRawBufferPointer(start: bytes.baseAddress, count: wanted))
    {
      return nil
    }
    return wanted
  }

  /// Destroy the next message unread: its handles are retired and a
  /// copy-on-write capture is released, as closing the receiver does for
  /// every message. False when nothing is readable.
  public mutating func discardNext<Transfers: ChannelPageTransfers & ~Copyable>(
    transfers: inout Transfers, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard readable else { return false }
    if let token = unsafe transferSlots?[first], token != 0 {
      transfers.releaseCopyOnWrite(token)
    }
    for i in unsafe 0..<lengths[first].handles {
      unsafe (grants.baseAddress! + first * 64 + i).move().drop(retire: retire)
    }
    pop()
    return true
  }

  private mutating func pop() {
    let n = unsafe lengths[first].bytes
    usedBytes -= n
    if unsafe (transferSlots?[first] ?? 0) == 0 {
      if let owners = unsafe owners, let accounts, unsafe owners[first] != 0 { unsafe accounts.release(owners[first], n) }
      storedBytes -= n
      readOffset = unsafe wrapped(readOffset + n, payload.count)
    }
    first = unsafe wrapped(first + 1, lengths.count)
    count -= 1
  }

  // Reader can drain existing messages after observing peer closure.
  /// Shut the writing side. Messages already queued remain readable, which
  /// is what lets a reader drain what was sent before observing the peer's
  /// close; later writes answer `peerClosed`.
  public mutating func closeSender() { senderClosed = true }

  /// Shut the reading side of the copy-only form, destroying every unread
  /// message: each queued message's handles are closed exactly once through
  /// `retire`, and the charged bytes return to their writers' accounts.
  public mutating func closeReceiver(retire: (UnsafePointer<ObjectHeader>) -> Void) {
    var none = NoChannelPageTransfers()
    unsafe closeReceiver(transfers: &none, retire: retire)
  }

  /// Destroy every unread message. Copy-on-write captures are released with
  /// the same exactly-once ownership as a successful read.
  public mutating func closeReceiver<Transfers: ChannelPageTransfers & ~Copyable>(
    transfers: inout Transfers, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    receiverClosed = true
    while count != 0 {
      if let token = unsafe transferSlots?[first], token != 0 {
        transfers.releaseCopyOnWrite(token)
      }
      for i in unsafe 0..<lengths[first].handles {
        unsafe (grants.baseAddress! + first * 64 + i).move().drop(retire: retire)
      }
      pop()
    }
  }
}
