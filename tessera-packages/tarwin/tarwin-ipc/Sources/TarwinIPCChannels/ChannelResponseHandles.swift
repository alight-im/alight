import TarwinObject

/// Validate one kernel-copied handle list without moving anything. This is
/// the same validity contract as the preflight half of HandleTable.moveForChannel:
/// every name is live, unique and carries Transfer. A transport write that
/// fails here was never accepted, so it cannot consume a matching call.
public func validateChannelHandleNames(
  _ names: UnsafeBufferPointer<UInt64>, table: borrowing HandleTable
) -> HandleCheck {
  guard names.count <= 64 else { return .invalidHandle }
  for i in names.indices {
    for j in 0..<i where unsafe names[i] == names[j] { return .invalidHandle }
    switch unsafe table.reader.pinWithinEpoch(names[i], kind: 0, need: TarwinRights.transfer) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .invalidHandle
    case .accessDenied: return .accessDenied
    case .found(let grant): unsafe grant.drop { _ in }
    }
  }
  return .allowed
}

/// The outcome of moving the handle array of one service response.
/// `installed` and `discarded` carry how many handles were consumed, so the
/// caller can complete the exact byte and handle counts the response
/// completion reports; the refusal cases mirror the transport's validation
/// and leave ownership where the failure semantics put it.
public enum ChannelResponseHandleMove: Equatable {
  case installed(Int)
  case discarded(Int)
  case invalidHandle
  case accessDenied
}


/// Consume a response handle list when no handle may be installed. The
/// receiver table is irrelevant here, so unlike moveChannelResponseHandles
/// this helper can be used when only the replying process's table is held.
public func dropChannelResponseHandles(
  names: UnsafeBufferPointer<UInt64>, sender: inout HandleTable,
  invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void
) -> ChannelResponseHandleMove {
  guard names.count <= 64 else { return .invalidHandle }
  var index = 0
  switch unsafe sender.moveForChannel(
    names, invalidate: invalidate,
    take: { (grant: consuming ObjectGrant) in
      unsafe grant.drop(retire: retire)
      index += 1
    })
  {
  case .allowed: return .discarded(index)
  case .invalidHandle, .wrongType: return .invalidHandle
  case .accessDenied: return .accessDenied
  }
}

/// Move the handle array of a matched service response directly from the
/// replying process to the original caller. `output` is already a pinned,
/// nonfaulting kernel alias for the caller's response handle array.
///
/// Transport handle consumption deliberately follows Channel.write: after
/// the whole list validates, handles leave the sender even when the response
/// cannot install them (too-small caller output, full destination table, or
/// a well-formed service error reply, for which completion errors add no
/// result objects). Undeliverable grants are dropped exactly once rather
/// than remaining with the server or entering the FIFO channel queue.
public func moveChannelResponseHandles(
  names: UnsafeBufferPointer<UInt64>,
  install: Bool,
  sender: inout HandleTable,
  receiver: inout HandleTable,
  output: UnsafeMutableBufferPointer<UInt64>,
  invalidate: (UInt64) -> Void,
  retire: (UnsafePointer<ObjectHeader>) -> Void
) -> ChannelResponseHandleMove {
  guard names.count <= 64 else { return .invalidHandle }
  let deliver = install && output.count >= names.count && receiver.freeCount >= names.count
  var index = 0
  switch unsafe sender.moveForChannel(
    names, invalidate: invalidate,
    take: { (grant: consuming ObjectGrant) in
      if deliver {
        guard case .installed(let name) = receiver.installMoved(grant) else {
          preconditionFailure("receiver table changed under writer lock")
        }
        unsafe output[index] = name
      } else {
        unsafe grant.drop(retire: retire)
      }
      index += 1
    })
  {
  case .allowed:
    return deliver ? .installed(index) : .discarded(index)
  case .invalidHandle, .wrongType: return .invalidHandle
  case .accessDenied: return .accessDenied
  }
}
