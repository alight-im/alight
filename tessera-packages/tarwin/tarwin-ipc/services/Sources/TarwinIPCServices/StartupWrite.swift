import TarwinABI

/// The outcome of the privileged startup write. The batch is whole or
/// nothing: `invalidShape` and `untransferable` leave no handle moved, no
/// byte written and nothing visible in either table, with `untransferable`
/// naming the index of the handle preflight refused. `written` carries the
/// exact byte count of the one message the bootstrap channel ever carries.
public enum StartupWriteOutcome: Equatable {
  /// The one message the bootstrap channel ever carries was published,
  /// with exactly this many bytes and all of its handles moved.
  case written(Int)
  /// The entry list or the identity is not a startup message: too many
  /// entries, an invalid or duplicate tag, a zero handle, or flags and
  /// identifiers the wire contract refuses. Nothing was reserved or moved.
  case invalidShape
  /// The transport could not reserve the write. Nothing was moved.
  case noSpace
  /// Preflight found a handle the source may not pass. The reservation was
  /// withdrawn; nothing was moved and nothing is visible anywhere.
  case untransferable(Int)
}

/// What a kernel composes over the channel machinery it already has to
/// perform the privileged write of a Startup message: the one write into a
/// child's bootstrap channel (LibTessera section 11.4, Tarwin section 11.2
/// step 1). The transport owns the channel end and the object references;
/// this file owns only the ordering, which is the bootstrap port's whole
/// semantics:
///
/// 1. The message is shaped and encoded before anything is reserved.
/// 2. The transport reserves space for exactly the bytes and the exact
///    handle list. Kernel-object transports also use that list to prestage
///    every capability the publication will move.
/// 3. Every handle is preflighted against the authority — the Launcher's
/// startup preloads need Transfer on every source handle (decision IP-004);
///    the kernel's own boot write mints the handles itself, so its authority
///    answers true — after reserving and before anything moves.
/// 4. Publish moves the handles out of the source and writes the bytes as
///    one message, atomically from any observer's point of view. A publish
///    after a successful preflight cannot fail, which is a contract of the
///    transport, not something this file re-checks.
///
/// A failure at any earlier step withdraws the reservation and leaves no
/// handle moved, no byte written and nothing visible in either table —
/// the batch is whole or nothing.
public protocol StartupWriteTransport {
  /// The reservation token; opaque to the plan, small, copyable.
  associatedtype Reservation
  /// Reserve room for one message of `byteCount` bytes and exactly
  /// `handles` on the write side of the channel, or answer nil when the
  /// channel cannot take it or the transport cannot prepare every capability.
  /// Reserving moves nothing out of its source, but a transport may mint the
  /// kernel-private staging capabilities its publication will consume; those
  /// are withdrawn exactly if the batch is not published.
  mutating func reserve(byteCount: Int, handles: UnsafeBufferPointer<UInt64>) -> Reservation?
  /// Drop a reservation nothing was published through. The channel and
  /// every handle are exactly as before `reserve`.
  mutating func withdraw(_ reservation: Reservation)
  /// Move the handles out of the source and publish the bytes as the one
  /// message the channel carries. `handles[i]` pairs with `tags[i]` in the
  /// order the entries were encoded. Only ever called after every handle
  /// passed preflight while this reservation was held.
  mutating func publish(
    _ reservation: Reservation,
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  )
}

/// The ordering of the privileged startup write, composed over the
/// channel machinery the kernel already has: shape and encode before
/// reserving, reserve the exact bytes and handle list, preflight every
/// handle against the authority, then publish atomically. A publish after
/// a successful preflight cannot fail, which is a contract of the
/// transport; a failure at any earlier step withdraws the reservation.
public enum StartupWritePlan {

  /// The most entries one startup message may carry: the channel's handle
  /// bound of section 16.1 and the wire contract's agree at 64.
  public static var maximumEntries: Int {
    @_semantics("tarwin.context.any") get { 64 }
  }

  /// Whether one proposed entry list is a startup message's shape: at most
  /// 64 entries, every tag valid (the well-known range 1...16 or the user
  /// range from 4096), no tag twice, no zero handle. The byte size of the
  /// wire message follows from the count alone; validating it here keeps
  /// the kernel from ever reserving the wrong shape.
  @_semantics("tarwin.context.any")
  public static func validShape(
    tags: UnsafeBufferPointer<UInt32>, handles: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    guard tags.count == handles.count, tags.count <= maximumEntries else { return false }
    for index in tags.indices {
      let tag = unsafe tags[index]
      guard (1...16).contains(tag) || tag >= 4096 else { return false }
      guard unsafe handles[index] != 0 else { return false }
      for earlier in 0..<index where unsafe tags[earlier] == tag { return false }
    }
    return true
  }

  /// Perform the whole privileged write. `identity` is the startup block's
  /// fixed part; `tags` and `handles` are its entries in handle-array
  /// order; `scratch` is caller-owned encode space of at least
  /// `48 + 8 * tags.count` bytes, clobbered only when the shape is valid;
  /// `authority` answers whether one handle may leave its source table;
  /// `transport` is the channel machinery above. The outcome says exactly
  /// how far the batch got; only `.written` moved anything.
  // Invariant: `handles` is read only before `publish`, which is the move
  // itself; `scratch` is written only between the shape proof and the
  // publish of the same run, so the bytes the transport publishes are the
  // bytes this call encoded.
  @_semantics("tarwin.context.any")
  public static func write<Transport: StartupWriteTransport>(
    identity: StartupIdentity,
    tags: UnsafeBufferPointer<UInt32>,
    handles: UnsafeBufferPointer<UInt64>,
    scratch: UnsafeMutableRawBufferPointer,
    authority: (UInt64) -> Bool,
    transport: inout Transport
  ) -> StartupWriteOutcome {
    guard unsafe validShape(tags: tags, handles: handles) else { return .invalidShape }
    guard let byteCount = unsafe identity.encode(tags: tags, into: scratch) else {
      return .invalidShape
    }
    guard let reservation = unsafe transport.reserve(byteCount: byteCount, handles: handles)
    else { return .noSpace }
    for index in handles.indices {
      if unsafe !authority(handles[index]) {
        transport.withdraw(reservation)
        return .untransferable(index)
      }
    }
    unsafe transport.publish(
      reservation,
      bytes: UnsafeRawBufferPointer(start: scratch.baseAddress, count: byteCount),
      handles: handles)
    return .written(byteCount)
  }
}
