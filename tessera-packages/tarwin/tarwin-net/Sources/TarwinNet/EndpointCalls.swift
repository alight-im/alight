import TarwinABI
import TarwinObject
import TarwinSyscall

/// Composition context for the synchronous endpoint call surface
/// (WORKER.md step 7). The kernel supplies handle-table access, caller
/// entitlements, user-memory copies, object minting and the serialized
/// worker. Everything here runs inside the network task's serialization —
/// the worker never locks.
public protocol EndpointCallContext: AnyObject {
  /// Hold the caller's handle read epoch and pin within it.
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult
  /// The caller's effective entitlement bits (TarwinEntitlement.effective).
  func callerEntitlements() -> UInt64
  /// Copy bytes in from user memory; nil on fault. Implementations must
  /// use the platform's fault-recoverable unprivileged copy (§10.3).
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]?
  /// Copy bytes out to user memory; false on fault.
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool
  /// The generation's worker. Calls arrive serialized with the task loop.
  var worker: NetWorker { get }
  /// Mint a fresh endpoint object and install a handle for the caller.
  /// Returns the object koid and the installed handle name, nil when the
  /// object allocator or the caller's handle table is full (QuotaExceeded
  /// either way — §15.3 lists no other failure).
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)?
  /// Retire a pinned object after use.
  func retire(_ object: UnsafePointer<ObjectHeader>)
  /// Post an asynchronous completion to the caller's port. The port handle
  /// is re-resolved by the kernel side; the provider passes exactly the
  /// words the caller supplied. `error` is the subsystem-6 status, zero on
  /// success.
  func postCompletion(port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64)
}

/// Decode helper: NetAddress (§15.2, 32 bytes) copied in from user memory.
/// Returns (family, port, addressBytes) or nil when malformed: IPv4 in the
/// first 4 bytes, IPv6 across 16; the scope flag is caller business.
func decodeNetAddress(_ bytes: [UInt8]) -> (family: UInt32, port: UInt16, address: [UInt8])? {
  guard bytes.count >= 32 else { return nil }
  let family = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
    | UInt32(bytes[3]) << 24
  let port = UInt16(bytes[4]) | UInt16(bytes[5]) << 8
  switch family {
  case 0: return (family, port, Array(bytes[8..<12]))
  case 1: return (family, port, Array(bytes[8..<24]))
  default: return nil
  }
}

/// Synchronous endpoint calls: create/bind/listen/setOption/getOption.
/// Register argument layouts follow the established per-call convention
/// (EndpointShutdown's doc-comment pattern):
///   create:    family, protocol, options — result value0 = handle name
///   bind:      endpoint, address pointer
///   listen:    endpoint, backlog
///   setOption: endpoint, option, value address, value length
///   getOption: endpoint, option, value address, value length
/// Subsystem 6 in error status, matching the other endpoint providers.
public struct EndpointSyncCalls<C: EndpointCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.endpointCreate: return 3
    case TarwinCall.endpointBind, TarwinCall.endpointListen: return 2
    case TarwinCall.endpointSetOption, TarwinCall.endpointGetOption: return 4
    case TarwinCall.endpointConnect: return 4
    case TarwinCall.endpointAccept: return 4
    default: return nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  /// Pin the endpoint object of words[0] with the needed rights, run the
  /// body against its koid, drop the pin.
  private mutating func withEndpoint(
    _ name: UInt64, need: UInt64,
    _ body: (UInt64) -> CallResult
  ) -> CallResult {
    switch context.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.endpoint, need: need) }) {
    case .invalidHandle: return endpointCallError(2)
    case .wrongType: return endpointCallError(3)
    case .accessDenied: return endpointCallError(4)
    case .found(let grant):
      let result = body(grant.header.pointee.koid)
      grant.drop { context.retire($0) }
      return result
    }
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let n = argumentCount(for: number), words.count == Int(n) else { return endpointCallError(1) }
    switch number {
    case TarwinCall.endpointCreate: return create(words)
    case TarwinCall.endpointBind: return bind(words)
    case TarwinCall.endpointListen: return listen(words)
    case TarwinCall.endpointSetOption: return setOption(words)
    case TarwinCall.endpointGetOption: return getOption(words)
    case TarwinCall.endpointConnect: return connect(words)
    case TarwinCall.endpointAccept: return accept(words)
    default: return endpointCallError(10)
    }
  }

  /// Endpoint.create(family, protocol, options). §15.1: any of the three
  /// network entitlements permits creation — the kind of USE is gated
  /// later at bind/listen/connect. No entitlement → NotEntitled.
  private mutating func create(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let family = words[0], proto = words[1], options = words[2]
    guard family <= 1, proto <= 3, options & ~3 == 0 else { return endpointCallError(1) }
    let entitlements = context.callerEntitlements()
    let anyNetwork = entitlements & (NetWorker.networkClient | NetWorker.networkServer | (1 << 3))
    guard anyNetwork != 0 else { return endpointCallError(4) }
    guard let minted = context.mintEndpoint(rights: 15) else { return endpointCallError(28) }
    guard context.worker.createEndpoint(koid: minted.koid) else { return endpointCallError(28) }
    return CallResult(first: minted.handle)
  }

  /// Endpoint.bind(endpoint, address*). Synchronous per §15.3.
  private mutating func bind(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let raw = context.copyIn(address: words[1], bytes: 32),
      let address = decodeNetAddress(raw)
    else { return endpointCallError(1) }
    let ctx = context
    let worker = ctx.worker, entitlements = ctx.callerEntitlements()
    return withEndpoint(words[0], need: 8) { koid in
      switch worker.bindEndpoint(
        koid, local: address.address, port: address.port, entitlements: entitlements)
      {
      case .none: return CallResult()
      case .denied: return endpointCallError(4)
      case .wrongState: return endpointCallError(23)
      case .invalidTuple: return endpointCallError(1)
      case .unknownEndpoint, .tableFull: return endpointCallError(2)
      }
    }
  }

  /// Endpoint.listen(endpoint, backlog).
  private mutating func listen(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let backlog = words[1]
    guard backlog > 0, backlog <= 1024 else { return endpointCallError(1) }
    let ctx = context
    let worker = ctx.worker, entitlements = ctx.callerEntitlements()
    return withEndpoint(words[0], need: 8) { koid in
      // listen requires a prior bind in this composition: the tuple is
      // whatever bind fixed.
      guard let tuple = worker.boundTuple(of: koid) else {
        return endpointCallError(23)
      }
      switch worker.listenEndpoint(
        koid, local: tuple.local, port: tuple.port, backlog: Int(backlog),
        receiveBytes: 65536, entitlements: entitlements)
      {
      case .none: return CallResult()
      case .denied: return endpointCallError(4)
      case .wrongState: return endpointCallError(23)
      case .invalidTuple: return endpointCallError(1)
      case .unknownEndpoint, .tableFull: return endpointCallError(2)
      }
    }
  }

  /// Endpoint.connect(endpoint, address*, port, key) — asynchronous per
  /// §15.3: initiation is synchronous validation, completion posts when
  /// the handshake resolves. The operation polls the stream state in the
  /// worker's pass; success carries no bytes, failure carries the error.
  /// Register layout: endpoint, address pointer, port handle, key.
  private mutating func connect(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let raw = context.copyIn(address: words[1], bytes: 32),
      let address = decodeNetAddress(raw)
    else { return endpointCallError(1) }
    let ctx = context
    let worker = ctx.worker, entitlements = ctx.callerEntitlements()
    let port = words[2], key = words[3]
    return withEndpoint(words[0], need: 8) { koid in
      // local port: ephemeral selection is composition policy — the worker
      // picks deterministically from the koid for now; a real ephemeral
      // allocator is the network service's business.
      let localPort = UInt16(0xc000 + (koid % 0x3fff))
      let result = worker.connectEndpoint(
        koid, remote: address.address, remotePort: address.port, localPort: localPort,
        initialSequence: UInt32(truncatingIfNeeded: koid &* 2_654_435_761),
        receiveBytes: 65536, retries: 5, entitlements: entitlements, at: 0)
      switch result {
      case .failure(let error):
        switch error {
        case .denied: return endpointCallError(4)
        case .wrongState: return endpointCallError(23)
        case .invalidTuple: return endpointCallError(1)
        case .unknownEndpoint: return endpointCallError(2)
        case .tableFull: return endpointCallError(28)
        }
      case .success(let connection):
        // asynchronous completion: poll handshake state per pass until
        // established (success) or closed/reset/timedOut (failure).
        worker.submit(NetWorker.Operation(poll: { _ in
          guard let state = worker.pump.state(of: connection) else {
            ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0)
            return true
          }
          switch state {
          case .established:
            ctx.postCompletion(port: port, key: key, error: 0, result0: 0, result1: 0)
            return true
          case .closed, .reset, .timedOut:
            ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0)
            return true
          default:
            return false
          }
        }))
        return CallResult()
      }
    }
  }

  /// Endpoint.accept(endpoint, peer*, port, key) — asynchronous per §15.3:
  /// completion carries the new endpoint's handle in result0 and fills
  /// out_peer before posting. The worker mints the child object at match
  /// time — only the worker knows when promotion happens (WORKER.md §2.2).
  /// Register layout: endpoint, peer out-pointer, port handle, key.
  private mutating func accept(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let ctx = context
    let worker = ctx.worker
    let peerOut = words[1], port = words[2], key = words[3]
    return withEndpoint(words[0], need: 8) { koid in
      guard case .listener(let pumpListener)? = worker.binding(of: koid) else {
        return endpointCallError(23)
      }
      worker.submit(NetWorker.Operation(poll: { _ in
        guard let connection = worker.takePromotion(forListener: pumpListener) else {
          return false
        }
        // child object carries the stream binding; rights mirror the
        // listener's stream needs (read+write+manage).
        guard let minted = ctx.mintEndpoint(rights: 15) else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(28, 6), result0: 0, result1: 0)
          return true
        }
        guard worker.createEndpoint(koid: minted.koid) else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(28, 6), result0: 0, result1: 0)
          return true
        }
        worker.rebindStream(minted.koid, connection: connection)
        // out_peer: the promoted connection's remote tuple, §15.2 layout.
        if let path = worker.pump.withConnectionAccess(connection, { $0.path }) {
          var peer = [UInt8](repeating: 0, count: 32)
          peer[0] = UInt8(path.remote.count == 4 ? 0 : 1)
          peer[4] = UInt8(path.remotePort & 0xff)
          peer[5] = UInt8(path.remotePort >> 8)
          for (i, b) in path.remote.enumerated() { peer[8 + i] = b }
          _ = ctx.copyOut(address: peerOut, bytes: peer)
        }
        ctx.postCompletion(port: port, key: key, error: 0, result0: minted.handle, result1: 0)
        return true
      }))
      return CallResult()
    }
  }

  /// Endpoint.setOption(endpoint, option, value*, length). Values are u32
  /// per §15.3 unless the option is an address or string; the composed
  /// subset (NoDelay/KeepAlive family/TcpUserTimeout) is u32-shaped.
  private mutating func setOption(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let raw = context.copyIn(address: words[2], bytes: Int(words[3])) else {
      return endpointCallError(1)
    }
    guard let parsed = decodeOptionValue(UInt32(words[1]), raw) else { return endpointCallError(10) }
    let ctx = context
    let worker = ctx.worker
    return withEndpoint(words[0], need: 8) { koid in
      switch worker.setEndpointOption(koid, parsed) {
      case .none: return CallResult()
      case .denied: return endpointCallError(4)
      case .wrongState: return endpointCallError(23)
      case .invalidTuple: return endpointCallError(1)
      case .unknownEndpoint, .tableFull: return endpointCallError(2)
      }
    }
  }

  /// Endpoint.getOption — result value0 is the byte count written.
  private mutating func getOption(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let ctx = context
    let worker = ctx.worker
    return withEndpoint(words[0], need: 4) { koid in
      guard let key = optionKey(UInt32(words[1])),
        let current = worker.endpointOption(koid, matching: key),
        let encoded = encodeOptionValue(current)
      else { return endpointCallError(10) }
      guard words[3] >= UInt64(encoded.count),
        ctx.copyOut(address: words[2], bytes: encoded)
      else { return endpointCallError(1) }
      return CallResult(first: UInt64(encoded.count))
    }
  }
}

/// §15.2 option number → worker key, for the composed subset.
func optionKey(_ number: UInt32) -> String? {
  switch number {
  case 0: return "NoDelay"
  case 1, 2, 3, 4: return "KeepAlive"
  case 16: return "TcpUserTimeout"
  default: return nil
  }
}

/// Decode a u32-shaped option value. KeepAlive (1) is the boolean enable;
/// its parameters arrive through the numbered knobs 2/3/4 — the composed
/// worker surface takes them jointly, so setOption of the parameters alone
/// is a partial application the worker stores pending the enable. For the
/// u32 subset: NoDelay 0/1, KeepAlive enable 0/1, TcpUserTimeout in
/// milliseconds per socket convention.
func decodeOptionValue(_ number: UInt32, _ bytes: [UInt8]) -> NetWorker.EndpointOption? {
  guard bytes.count >= 4 else { return nil }
  let value = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
    | UInt32(bytes[3]) << 24
  switch number {
  case 0: return .noDelay(value != 0)
  case 1: return .keepAlive(idle: 60_000_000_000, interval: 10_000_000_000, count: value != 0 ? 3 : 0)
  case 16: return .userTimeout(UInt64(value) * 1_000_000)  // milliseconds → nanoseconds
  default: return nil
  }
}

/// Encode the live value u32-shaped, inverse of decode.
func encodeOptionValue(_ option: NetWorker.EndpointOption) -> [UInt8]? {
  let value: UInt32
  switch option {
  case .noDelay(let on): value = on ? 1 : 0
  case .keepAlive(_, _, let count): value = count > 0 ? 1 : 0
  case .userTimeout(let nanos): value = UInt32(nanos / 1_000_000)
  }
  return [
    UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
    UInt8((value >> 24) & 0xff),
  ]
}

/// Subsystem-6 error status shared by the endpoint providers.
func endpointCallError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 6))
}
