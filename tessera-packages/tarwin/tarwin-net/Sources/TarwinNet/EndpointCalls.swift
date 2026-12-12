import TarwinNetIPv6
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
  /// The application the caller belongs to, as the network service names it
  /// in per-application policy (Tarwin §21.3 rule 2). Zero means the caller
  /// has no application identity; the service can still set policy for 0.
  func callerApplication() -> UInt64
  /// Whether the calling thread's QoS class is `Background` (Tarwin §12.1).
  /// An endpoint keeps the answer given when it is created: its traffic
  /// then yields to other traffic on a congested link (§21.5).
  func callerIsBackground() -> Bool
  /// Copy bytes in from user memory; nil on fault. Implementations must
  /// use the platform's fault-recoverable unprivileged copy (§10.3).
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]?
  /// Copy bytes from user memory directly into the unwritten end of a
  /// packet writer; false on fault or short copy. Compositions with a
  /// user-memory primitive keyed by contiguous memory override this without
  /// materializing a kernel array. The writer advances only after the whole
  /// span arrives, so a failing copy cannot commit a partial fragment.
  func copyInPacket(address: UInt64, bytes: Int, into writer: inout PacketWriter) -> Bool
  /// Copy bytes out to user memory; false on fault.
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool
  /// Copy bytes out directly from an existing wire slice; false on fault.
  /// Compositions with a user-memory primitive keyed by contiguous memory
  /// implement this without materializing a second kernel array.
  func copyOutSlice(address: UInt64, bytes: ArraySlice<UInt8>) -> Bool
  /// Copy bytes out directly from checked packet memory; false on fault.
  /// The view is synchronous input or fixed packet storage and never escapes
  /// the call. Compositions with a user-memory primitive keyed by contiguous
  /// memory implement this without materializing a second kernel array.
  func copyOutPacket(address: UInt64, bytes: PacketBytes) -> Bool
  /// Internet-checksum user memory in network byte order without
  /// materializing it as a packet copy. nil on fault.
  func checksumIn(address: UInt64, bytes: Int) -> UInt32?
  /// Internet-checksum concatenated user-memory spans in network byte order.
  /// Implementations with a direct user-memory primitive must preserve word
  /// alignment across odd-length vector boundaries; the default copy-based
  /// implementation is the correctness fallback.
  func checksumIn(spans: [(address: UInt64, length: Int)]) -> UInt32?
  /// Whether pinContiguousTransmit can group one contiguous user payload's
  /// pages for DMA. Kept as the narrow composition primitive; vectored sends
  /// use pinTransmit, whose default delegates here for one span.
  var canPinContiguousTransmit: Bool { get }
  /// Whether pinTransmit can group vectored user payload pages for DMA.
  var canPinTransmit: Bool { get }
  /// Pin one contiguous user payload range and the kernel-owned UDP header
  /// for zero-copy transmission. The returned vector list has the header as
  /// its first vector and the payload's grouped DMA vectors after it; the
  /// pin covers every referenced range until releaseTransmit.
  func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin?
  /// Pin every nonempty user payload span and the kernel-owned UDP header
  /// for zero-copy transmission. The returned vector list has the header as
  /// its first vector and the spans' grouped DMA vectors after it in input
  /// order; the pin covers every referenced range until releaseTransmit.
  func pinTransmit(
    header: [UInt8], spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin?
  /// Pin every nonempty user payload span and the kernel-owned UDP header,
  /// whose checked view is valid only for this call (decision NET-183). The
  /// implementation must copy the header into memory covered by the returned
  /// pin before returning. The network stack may overwrite the viewed scratch
  /// with the next packet it encodes. The vector and ownership contract is
  /// exactly `pinTransmit`'s.
  func pinTransmitPacket(
    header: PacketBytes, spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin?
  /// Release one grouped transmit pin exactly once.
  func releaseTransmit(pin: UInt64)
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
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  )
}

extension EndpointCallContext {
  /// A composition that does not attribute callers puts every endpoint
  /// under application 0, which policy addresses like any other.
  public func callerApplication() -> UInt64 { 0 }
  /// A composition that does not report the caller's class creates no
  /// `Background` endpoint.
  public func callerIsBackground() -> Bool { false }
  /// Correct copy-based fallback for compositions without a direct
  /// user-memory primitive. The array is local to this synchronous copy and
  /// never becomes operation state.
  public func copyInPacket(address: UInt64, bytes: Int, into writer: inout PacketWriter) -> Bool {
    guard bytes >= 0, let copied = copyIn(address: address, bytes: bytes), copied.count == bytes
    else { return false }
    return copied.withUnsafeBytes { writer.append(PacketBytes($0)) }
  }
  public func copyOutSlice(address: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
    copyOut(address: address, bytes: Array(bytes))
  }
  /// Hosted correctness fallback for the packet-memory copy primitive. A
  /// kernel composition overrides it with the same fault-recoverable user
  /// copy `copyOutSlice` represents, keyed directly by contiguous memory.
  public func copyOutPacket(address: UInt64, bytes: PacketBytes) -> Bool {
    var copy = [UInt8](repeating: 0, count: bytes.count)
    if bytes.count > 0, let source = bytes.base.baseAddress {
      copy.withUnsafeMutableBytes { destination in
        destination.baseAddress?.copyMemory(from: source, byteCount: bytes.count)
      }
    }
    return copyOutSlice(address: address, bytes: copy[...])
  }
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
    case TarwinCall.endpointSend, TarwinCall.endpointReceive: return 6
    case TarwinCall.endpointShutdown: return 2
    case TarwinCall.endpointSendTo, TarwinCall.endpointReceiveFrom: return 7
    case TarwinCall.endpointSendMany, TarwinCall.endpointReceiveMany: return 6
    default: return nil
    }
  }

  /// Tail-copy for calls whose arguments spill past the ISA's register
  /// capacity (sendTo/receiveFrom on x64: 7 words, 6 registers). Bytes
  /// come through the context's fault-recoverable copy like every other
  /// user-memory read — no direct pointer construction, §10.3 holds.
  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard let bytes = context.copyIn(address: address, bytes: words.count * 8) else {
      return false
    }
    for i in 0..<words.count {
      var value: UInt64 = 0
      for j in 0..<8 { value |= UInt64(bytes[i * 8 + j]) << UInt64(j * 8) }
      words[i] = value
    }
    return true
  }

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
    case TarwinCall.endpointSend: return send(words)
    case TarwinCall.endpointReceive: return receive(words)
    case TarwinCall.endpointShutdown: return shutdown(words)
    case TarwinCall.endpointSendTo: return sendTo(words)
    case TarwinCall.endpointReceiveFrom: return receiveFrom(words)
    case TarwinCall.endpointSendMany: return sendMany(words)
    case TarwinCall.endpointReceiveMany: return receiveMany(words)
    default: return endpointCallError(10)
    }
  }

  /// Endpoint.create(family, protocol, options). §15.1: any of the three
  /// network entitlements permits creation — the kind of USE is gated
  /// later at bind/listen/connect. No entitlement → NotEntitled.
  private mutating func create(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let family = words[0], proto = words[1], options = words[2]
    guard family <= 1, proto <= 3, options & ~3 == 0 else { return endpointCallError(1) }
    // DualStack is meaningful only on an IPv6 endpoint: it permits the
    // IPv4-mapped surface form while the transport itself remains IPv4.
    if options & 2 != 0, family != 1 { return endpointCallError(1) }
    let entitlements = context.callerEntitlements()
    if proto >= 2 {
      guard entitlements & NetWorker.networkRaw != 0 else { return endpointCallError(5) }
    } else {
      let anyNetwork = entitlements & (NetWorker.networkClient | NetWorker.networkServer | (1 << 3))
      guard anyNetwork != 0 else { return endpointCallError(5) }
    }
    guard let minted = context.mintEndpoint(rights: TarwinRights.defaultCreated) else { return endpointCallError(32) }
    guard context.worker.createEndpoint(
      koid: minted.koid, family: UInt32(family), proto: UInt32(proto),
      dualStack: options & 2 != 0, application: context.callerApplication(),
      background: context.callerIsBackground())
    else { return endpointCallError(32) }
    // §15.2 EndpointOptions: ReuseAddress bit0 permits port sharing when
    // both endpoints carry it.
    if options & 1 != 0 { context.worker.setReuseAddress(minted.koid, true) }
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
      let result: NetWorker.EndpointError?
      if worker.endpointProtocol(koid) == 1 {
        result = worker.bindDatagramEndpoint(
          koid, process: koid, local: address.address, port: address.port,
          packets: 64, bytes: 1 << 20, entitlements: entitlements)
      } else if worker.endpointProtocol(koid) ?? 0 >= 2 {
        result = worker.bindRawEndpoint(
          koid, process: koid, local: address.address, port: address.port,
          packets: 64, bytes: 1 << 20, entitlements: entitlements)
      } else {
        result = worker.bindEndpoint(
          koid, local: address.address, port: address.port, entitlements: entitlements)
      }
      switch result {
      case .none: return CallResult()
      case .denied: return endpointCallError(5)
      case .wrongState: return endpointCallError(23)
      case .invalidTuple: return endpointCallError(1)
      case .unknownEndpoint, .tableFull: return endpointCallError(2)
      case .addressInUse: return endpointCallError(63)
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
      case .denied: return endpointCallError(5)
      case .wrongState: return endpointCallError(23)
      case .invalidTuple: return endpointCallError(1)
      case .unknownEndpoint, .tableFull: return endpointCallError(2)
      case .addressInUse: return endpointCallError(63)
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
      // UDP connect: fixes the peer tuple, no handshake. Completion posts
      // on the first pass — asynchronous shape, immediate resolution.
      if case .datagram? = worker.binding(of: koid) {
        switch worker.connectDatagram(koid, peer: address.address, peerPort: address.port) {
        case .invalidTuple: return endpointCallError(1)
        case .wrongState: return endpointCallError(23)
        case .unknownEndpoint: return endpointCallError(2)
        case .denied: return endpointCallError(5)
        case .addressInUse: return endpointCallError(63)
        case .tableFull, .none: break
        }
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          ctx.postCompletion(port: port, key: key, error: 0, result0: 0, result1: 0, aux: 0)
          return true
        }))
        return CallResult()
      }
      // A nonzero bind fixes the local port. Port zero or no bind uses the
      // composition ephemeral scan upward from a koid-derived position —
      // composition policy here, mechanism (conflict detection) in the
      // worker. Exhaustion is theoretically possible, practically not.
      var result: Result<UInt64, NetWorker.EndpointError> = .failure(.tableFull)
      var attempted = false
      if let bound = worker.boundTuple(of: koid), bound.port != 0 {
        result = worker.connectEndpoint(
          koid, remote: address.address, remotePort: address.port, localPort: bound.port,
          receiveBytes: 65536, retries: 5, entitlements: entitlements, at: worker.clock)
        attempted = true
      } else {
        for offset: UInt64 in 0..<0x3fff {
          let localPort = UInt16(0xc000 + (koid &+ offset) % 0x3fff)
          result = worker.connectEndpoint(
            koid, remote: address.address, remotePort: address.port, localPort: localPort,
            receiveBytes: 65536, retries: 5, entitlements: entitlements, at: worker.clock)
          if case .failure(.addressInUse) = result { continue }
          attempted = true
          break
        }
      }
      guard attempted else { return endpointCallError(63) }
      switch result {
      case .failure(let error):
        switch error {
        case .denied: return endpointCallError(5)
        case .wrongState: return endpointCallError(23)
        case .invalidTuple: return endpointCallError(1)
        case .unknownEndpoint: return endpointCallError(2)
        case .tableFull: return endpointCallError(32)
        case .addressInUse: return endpointCallError(63)
        }
      case .success(let connection):
        // asynchronous completion: poll handshake state per pass until
        // established (success) or closed/reset/timedOut (failure).
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          guard let state = worker.pump.state(of: connection) else {
            ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0, aux: 0)
            return true
          }
          switch state {
          case .established:
            worker.harvestFastOpenCookie(connection, at: worker.clock)
            ctx.postCompletion(port: port, key: key, error: 0, result0: 0, result1: 0, aux: 0)
            return true
          case .reset:
            // refused by the peer's RST, or an ICMP hard error in
            // SYN-SENT — §15.3 splits the two (60 vs 62).
            let code: UInt32 = worker.pump.unreachableAborted(of: connection) ? 62 : 60
            ctx.postCompletion(port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
            return true
          case .timedOut:
            ctx.postCompletion(port: port, key: key, error: syscallStatus(25, 6), result0: 0, result1: 0, aux: 0)
            return true
          case .closed:
            ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0, aux: 0)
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
    return withEndpoint(words[0], need: 4) { koid in
      guard case .listener(let pumpListener)? = worker.binding(of: koid) else {
        return endpointCallError(23)
      }
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
        guard let connection = worker.takePromotion(forListener: pumpListener) else {
          return false
        }
        // §15.3: a pending connection that died between promotion and
        // accept completes the accept with ConnectionReset — no child
        // mints, the dead connection is consumed.
        if let state = worker.pump.state(of: connection),
          state == .reset || state == .timedOut || state == .closed
        {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        // child object carries the stream binding; rights mirror the
        // listener's stream needs (read+write+manage).
        guard let minted = ctx.mintEndpoint(rights: TarwinRights.defaultCreated) else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(32, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        guard worker.createEndpoint(
          koid: minted.koid, family: worker.endpointFamily(koid) ?? 0, proto: 0,
          dualStack: worker.endpointDualStack(koid))
        else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(32, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        worker.rebindStream(minted.koid, connection: connection, inheritingFrom: koid)
        // out_peer: the promoted connection's remote tuple, §15.2 layout.
        if let path = worker.pump.withConnectionAccess(connection, { $0.path }) {
          let surfaceRemote = worker.surfaceNetAddress(path.remote, for: minted.koid)
          var peer = [UInt8](repeating: 0, count: 32)
          peer[0] = UInt8(surfaceRemote.count == 4 ? 0 : 1)
          peer[4] = UInt8(path.remotePort & 0xff)
          peer[5] = UInt8(path.remotePort >> 8)
          for (i, b) in surfaceRemote.enumerated() { peer[8 + i] = b }
          _ = ctx.copyOut(address: peerOut, bytes: peer)
        }
        ctx.postCompletion(port: port, key: key, error: 0, result0: minted.handle, result1: 0, aux: 0)
        return true
      }))
      return CallResult()
    }
  }

  /// `SendFlags` bit 2 on a datagram send (decision NET-047): the first
  /// buffer of each message is not payload but the message's transmit time,
  /// eight bytes, little-endian, in nanoseconds of the monotonic clock. The
  /// packet leaves no earlier; zero or a time already past asks for nothing.
  static var transmitTimeFlag: UInt64 { 4 }

  /// A message's payload buffers and its transmit time. nil when the flag is
  /// set and the first buffer is not eight readable bytes, when the time
  /// lies beyond the horizon, or when the message is also corked (`More`):
  /// a fragment is not a packet.
  private static func takeTransmitTime(
    _ spans: [(address: UInt64, length: Int)], flags: UInt64, context: C
  ) -> (spans: [(address: UInt64, length: Int)], departure: UInt64)? {
    guard flags & transmitTimeFlag != 0 else { return (spans, 0) }
    guard flags & 2 == 0, let first = spans.first, first.length == 8,
      let raw = context.copyIn(address: first.address, bytes: 8), raw.count == 8
    else { return nil }
    var departure: UInt64 = 0
    for i in 0..<8 { departure |= UInt64(raw[i]) << UInt64(i * 8) }
    guard NetWorker.transmitTimeAllowed(departure, at: context.worker.clock) else { return nil }
    return (Array(spans.dropFirst()), departure)
  }

  /// Start a referenced UDP send for one or more nonempty payload spans.
  /// nil means the shape or composition cannot use zero-copy and the caller
  /// must use the ordinary copy path. Otherwise the worker already owns the
  /// publication decision; the returned operation only turns transmit-pin
  /// release into the endpoint completion. The kernel-owned header is encoded
  /// in the pump's fixed packet memory and pinned through the synchronous
  /// packet-view primitive (decision NET-183). UDP has no retransmission and no
  /// delivery acknowledgment, so every bridge disposition completes a
  /// non-cancelled send successfully — the completion denotes memory release,
  /// not wire delivery.
  private static func referencedDatagramOperation(
    context: C, koid: UInt64, destination: [UInt8], destinationPort: UInt16,
    spans: [(address: UInt64, length: Int)], departure: UInt64 = 0, port: UInt64, key: UInt64
  ) -> NetWorker.Operation? {
    let ctx = context
    let worker = ctx.worker
    // A gather-capable composition handles every nonempty span. The older
    // contiguous primitive remains sufficient for the common one-span case;
    // do not claim it can represent multi-span gathers.
    guard ctx.canPinTransmit || (spans.count == 1 && ctx.canPinContiguousTransmit)
    else { return nil }
    let payloadBytes = spans.reduce(0) { $0 + $1.length }
    let state = ReferencedDatagramSendState()
    let postCancelled = {
      guard !state.cancellationReported else { return }
      state.cancellationReported = true
      ctx.postCompletion(
        port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
    }
    let submission = worker.sendDatagramReferenced(
      koid, destination: destination, destinationPort: destinationPort,
      payloadBytes: payloadBytes, hops: worker.hopLimit(koid), at: worker.clock,
      departure: departure,
      checksum: { ctx.checksumIn(spans: spans) },
      pin: { header in
        ctx.pinTransmitPacket(header: header, spans: spans)
      },
      releasePin: { ctx.releaseTransmit(pin: $0) },
      completion: { disposition in
        state.disposition = disposition
        if state.cancelled { postCancelled() }
      })
    switch submission {
    case .unavailable:
      return nil
    case .dropped:
      state.immediateError = 0
      state.immediateBytes = UInt64(payloadBytes)
    case .failed(let failure):
      state.immediateError = failure == .denied ? 4 : 1
    case .inFlight:
      break
    }
    return NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
      state.cancelled = true
      if state.disposition != nil || state.immediateError != nil { postCancelled() }
    }, poll: { _ in
      if let error = state.immediateError {
        if state.cancelled { return true }
        ctx.postCompletion(
          port: port, key: key, error: error == 0 ? 0 : syscallStatus(error, 6),
          result0: state.immediateBytes, result1: 0, aux: 0)
        return true
      }
      guard state.disposition != nil else { return false }
      if !state.cancelled {
        ctx.postCompletion(
          port: port, key: key, error: 0, result0: UInt64(payloadBytes), result1: 0, aux: 0)
      }
      return true
    })
  }

  /// Endpoint.send(endpoint, buffers*, bufferCount, flags, port, key) —
  /// asynchronous. Copy-mode v1: the provider copies buffer contents at
  /// submission (§2.4 requires only that caller memory stay valid until
  /// completion — copying early is stricter, never observable). Completion
  /// carries result0 = bytes the stream owns; the stream owning a prefix
  /// is exactly the memory-independent completion §15.3 defines. Push/More
  /// map onto the connection's existing cork behaviour: small writes cork
  /// by default and NoDelay uncorks, so neither flag changes correctness.
  private mutating func send(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[3]
    guard count >= 1, count <= 64, flags & ~7 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / bufferEntryBytes),
      let vector = context.copyIn(address: words[1], bytes: Int(count) * bufferEntryBytes),
      let vectorStore = EndpointVectorTableStore(capacity: Int(count))
    else { return endpointCallError(1) }
    var decodedVector = false
    vector.withUnsafeBytes { encoded in
      decodedVector = vectorStore.table.decode(PacketBytes(encoded), count: Int(count))
    }
    guard decodedVector else { return endpointCallError(1) }
    let total = vectorStore.table.bytes
    let ctx = context
    let worker = ctx.worker
    let port = words[4], key = words[5]
    return withEndpoint(words[0], need: 8) { koid in
      // connected datagram endpoints send through the fixed peer — the
      // same buffer-vector contract, datagram delivery semantics.
      if case .datagram? = worker.binding(of: koid) {
        guard let peer = worker.datagramPeer(koid) else { return endpointCallError(23) }
        var allSpans: [(address: UInt64, length: Int)] = []
        var admittedEntries = vectorStore.table.cursor
        while let entry = admittedEntries.next() { allSpans.append(entry) }
        guard allSpans.count <= 64,
          let timed = Self.takeTransmitTime(allSpans, flags: flags, context: ctx)
        else { return endpointCallError(1) }
        let spans = timed.spans, departure = timed.departure
        if flags & 2 == 0, let payloadSpans = nonemptySpans(spans),
          let operation = Self.referencedDatagramOperation(
            context: ctx, koid: koid, destination: peer.peer, destinationPort: peer.port,
            spans: payloadSpans, departure: departure, port: port, key: key)
        {
          worker.submit(operation)
          return CallResult()
        }
        let payloadBytes = spans.reduce(0) { $0 + $1.length }
        // datagram send assembles in one pass; copy each span straight into
        // the fixed cork writer. The cork commits only after every span's
        // user copy succeeds, exactly matching the former materialize-first
        // fault behavior without a contiguous payload array.
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          let failure = worker.sendDatagramMore(
            koid, destination: peer.peer, destinationPort: peer.port,
            payloadBytes: payloadBytes, hops: worker.hopLimit(koid), more: flags & 2 != 0,
            at: worker.clock, departure: departure
          ) { writer in
            for span in spans where span.length > 0 {
              guard ctx.copyInPacket(address: span.address, bytes: span.length, into: &writer)
              else { return false }
            }
            return true
          }
          if let failure {
            let code: UInt32 = failure == .denied ? 4 : 1
            ctx.postCompletion(
              port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
          } else {
            ctx.postCompletion(
              port: port, key: key, error: 0, result0: UInt64(payloadBytes), result1: 0, aux: 0)
          }
          return true
        }))
        return CallResult()
      }
      guard case .stream? = worker.binding(of: koid) else { return endpointCallError(23) }
      // A stream's departure times are its congestion control's (§21.5).
      guard flags & Self.transmitTimeFlag == 0 else { return endpointCallError(10) }
      if total == 0 {
        // an all-empty vector owns zero bytes trivially.
        ctx.postCompletion(port: port, key: key, error: 0, result0: 0, result1: 0, aux: 0)
        return CallResult()
      }
      // pin-path shape: the operation retains span references, not bytes.
      // Memory copies just-in-time as the stream accepts it — the §2.4
      // contract (caller memory valid and unmodified until completion) is
      // exercised for real: a fault or tear mid-operation surfaces as an
      // error completion, exactly like a pin invalidation would.
      let box = SendSpanCursor(vectorStore)
      // Sends of large buffers transmit from the caller's pages (§21.2): a
      // span at or above the threshold is handed to the stream as a range,
      // and the operation completes once the peer acknowledged every byte,
      // because retransmission reads the same pages.
      let referenced = ReferencedStreamSends()
      let canReference = ctx.canPinTransmit || ctx.canPinContiguousTransmit
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          // The caller's memory is no longer promised. The stream copies the
          // bytes it already accepted and still needs.
          for token in referenced.outstanding { worker.withdrawStreamSource(token, endpoint: koid) }
          referenced.outstanding.removeAll()
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { now in
        while let span = box.first() {
          if canReference, span.length >= worker.streamReferenceThreshold {
            let base = span.address
            let slot = ReferencedStreamToken()
            let token = worker.sendStreamReferenced(
              koid, bytes: span.length, at: now,
              source: StreamSendSource(
                read: { ctx.copyIn(address: base + UInt64($0), bytes: $1) },
                checksum: { ctx.checksumIn(address: base + UInt64($0), bytes: $1) },
                pin: { header, offset, count in
                  ctx.pinTransmit(
                    header: header, spans: [(address: base + UInt64(offset), length: count)])
                },
                releasePin: { ctx.releaseTransmit(pin: $0) },
                released: { delivered in
                  if let token = slot.token { referenced.outstanding.remove(token) }
                  slot.finished = true
                  if !delivered { referenced.abandoned = true }
                }))
            if let token {
              slot.token = token
              if !slot.finished { referenced.outstanding.insert(token) }
              box.removeFirst()
              continue
            }
          }
          guard let bytes = ctx.copyIn(address: span.address, bytes: span.length) else {
            ctx.postCompletion(
              port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
            return true
          }
          let n = worker.writeStream(koid, bytes[...], at: now, drain: false)
          if n == 0 { break }
          if n == span.length {
            box.removeFirst()
          } else {
            box.consume(n)
            break
          }
        }
        _ = worker.serviceStream(koid, at: now)
        if box.finished(), referenced.outstanding.isEmpty, !referenced.abandoned {
          ctx.postCompletion(port: port, key: key, error: 0, result0: total, result1: 0, aux: 0)
          return true
        }
        if referenced.abandoned {
          // The connection gave referenced bytes up before the peer
          // acknowledged them: it was reset, timed out or torn down.
          for token in referenced.outstanding { worker.withdrawStreamSource(token, endpoint: koid) }
          referenced.outstanding.removeAll()
          let code: UInt32
          switch worker.streamState(koid) {
          case .reset, .timedOut: code = 61
          default: code = 27
          }
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        if box.finished() { return false }
        switch worker.streamState(koid) {
        case .reset, .timedOut:
          ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0, aux: 0)
          return true
        case .finWait1, .finWait2, .closing, .lastAck, .timeWait, .closed, .none:
          // write side gone — our own FIN (write shutdown) or full close.
          // Bytes still unwritten can never be written: TCP forbids data
          // after FIN. PeerClosed is the spec's fit for a gone endpoint
          // end. closeWait is deliberately absent: the PEER half-closing
          // leaves our write side open.
          ctx.postCompletion(port: port, key: key, error: syscallStatus(27, 6), result0: 0, result1: 0, aux: 0)
          return true
        default:
          return false
        }
      }))
      return CallResult()
    }
  }

  /// Endpoint.receive(endpoint, buffers*, bufferCount, flags, port, key).
  /// Copy-mode v1: bytes land in caller memory at completion. Peek copies
  /// the ordered prefix without consuming it; WaitAll holds the operation
  /// until the full vector capacity is readable unless end-of-input arrives
  /// first. Without WaitAll any readable byte completes. A completing read
  /// of zero bytes on a stream is orderly close (§15.3).
  private mutating func receive(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[3]
    guard count >= 1, count <= 64, flags & ~3 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / bufferEntryBytes),
      let vector = context.copyIn(address: words[1], bytes: Int(count) * bufferEntryBytes),
      let vectorStore = EndpointVectorTableStore(capacity: Int(count))
    else { return endpointCallError(1) }
    var decodedVector = false
    vector.withUnsafeBytes { encoded in
      decodedVector = vectorStore.table.decode(PacketBytes(encoded), count: Int(count))
    }
    guard decodedVector else { return endpointCallError(1) }
    let peek = flags & 1 != 0, waitAll = flags & 2 != 0
    let capacity = Int(vectorStore.table.bytes)
    let ctx = context
    let worker = ctx.worker
    let port = words[4], key = words[5]
    return withEndpoint(words[0], need: 4) { koid in
      if case .datagram? = worker.binding(of: koid) {
        Self.submitDatagramReceive(
          context: ctx, worker: worker, koid: koid, vectorStore: vectorStore, sourceOut: nil,
          port: port, key: key, peek: peek)
        return CallResult()
      }
      if case .raw? = worker.binding(of: koid) {
        Self.submitRawReceive(
          context: ctx, worker: worker, koid: koid, vectorStore: vectorStore, sourceOut: nil,
          port: port, key: key, peek: peek)
        return CallResult()
      }
      guard case .stream? = worker.binding(of: koid) else { return endpointCallError(23) }
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { now in
        let readable = worker.streamReadable(koid)
        let state = worker.streamState(koid)
        let readShut = worker.endpointReadShut(koid)
        let closedQuietly: Bool
        switch state {
        case .reset, .timedOut:
          ctx.postCompletion(port: port, key: key, error: syscallStatus(61, 6), result0: 0, result1: 0, aux: 0)
          return true
        case .closeWait, .lastAck, .closed, .timeWait:
          // End-of-input releases even a short WaitAll receive: no later
          // pass can supply the missing bytes, so waiting would be a hang.
          closedQuietly = true
        default:
          closedQuietly = false
        }
        let enough = waitAll ? readable >= capacity : readable > 0
        guard enough || closedQuietly || readShut else { return false }
        if readShut, !enough {
          // local read shutdown: end-of-stream regardless of wire state.
          ctx.postCompletion(port: port, key: key, error: 0, result0: 0, result1: 0, aux: 0)
          return true
        }
        let bytes =
          peek
          ? worker.peekStream(koid, upTo: capacity)
          : worker.readStream(koid, upTo: capacity, at: now)
        // scatter into the vector in order, skipping zero-length spans.
        var offset = 0
        var copied = true
        var entries = vectorStore.table.cursor
        while offset < bytes.count, let span = entries.next() {
          guard span.length > 0 else { continue }
          let n = min(span.length, bytes.count - offset)
          if !ctx.copyOut(address: span.address, bytes: Array(bytes[offset..<offset + n])) {
            copied = false
            break
          }
          offset += n
        }
        if !copied {
          ctx.postCompletion(port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
        } else {
          ctx.postCompletion(
            port: port, key: key, error: 0, result0: UInt64(bytes.count), result1: 0, aux: 0)
        }
        return true
      }))
      return CallResult()
    }
  }

  /// Endpoint.shutdown(endpoint, how) — synchronous per §15.3. Write
  /// shutdown emits the stream's FIN through the worker; read shutdown is
  /// purely local state (TCP has no wire signal for it) tracked so pending
  /// and future receives complete zero. Rights follow the EndpointShutdown
  /// precedent: read shutdown needs read (4), write needs write (8).
  private mutating func shutdown(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let how = words[1]
    guard how <= 2 else { return endpointCallError(1) }
    let need: UInt64 = how == 0 ? 4 : how == 1 ? 8 : 12
    let ctx = context
    let worker = ctx.worker
    return withEndpoint(words[0], need: need) { koid in
      guard case .stream? = worker.binding(of: koid) else { return endpointCallError(23) }
      if how != 0 { worker.finishStream(koid, at: worker.clock) }
      if how != 1 { worker.shutRead(koid) }
      return CallResult()
    }
  }

  /// Endpoint.sendTo(endpoint, buffers*, count, address*, flags, port, key).
  /// Copy-mode: payload copies at submission. UDP hand-off is nonblocking,
  /// so the operation completes on its first poll with result0 = bytes the
  /// egress owns. TRUNCATED never applies to sends.
  private mutating func sendTo(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[4]
    guard count >= 1, count <= 64, flags & ~7 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / bufferEntryBytes),
      let vector = context.copyIn(address: words[1], bytes: Int(count) * bufferEntryBytes),
      let allSpans = decodeBufferVector(vector, count: Int(count)),
      let rawAddress = context.copyIn(address: words[3], bytes: 32),
      let address = decodeNetAddress(rawAddress)
    else { return endpointCallError(1) }
    let ctx = context
    let worker = ctx.worker
    let port = words[5], key = words[6]
    return withEndpoint(words[0], need: 8) { koid in
      if case .raw? = worker.binding(of: koid) {
        // Raw units are atomic network datagrams. There is no corked raw
        // backend, so More is an honest Unsupported rather than a silent no-op.
        // Nor does a raw unit take a transmit time (NET-047).
        if flags & (2 | Self.transmitTimeFlag) != 0 { return endpointCallError(10) }
        let spans = allSpans
        var payload: [UInt8] = []
        for span in spans where span.length > 0 {
          guard let bytes = ctx.copyIn(address: span.address, bytes: span.length) else {
            return endpointCallError(1)
          }
          payload.append(contentsOf: bytes)
        }
        guard payload.count <= 65515 else { return endpointCallError(1) }
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          let failure = worker.sendRawTo(
            koid, destination: address.address, destinationPort: address.port,
            payload: payload, hops: worker.hopLimit(koid), at: worker.clock)
          if let failure {
            let code: UInt32 = failure == .denied ? 4 : 1
            ctx.postCompletion(
              port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
          } else {
            ctx.postCompletion(
              port: port, key: key, error: 0, result0: UInt64(payload.count), result1: 0, aux: 0)
          }
          return true
        }))
        return CallResult()
      }
      guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
      guard let timed = Self.takeTransmitTime(allSpans, flags: flags, context: ctx) else {
        return endpointCallError(1)
      }
      let spans = timed.spans, departure = timed.departure
      if flags & 2 == 0, let payloadSpans = nonemptySpans(spans),
        let operation = Self.referencedDatagramOperation(
          context: ctx, koid: koid, destination: address.address, destinationPort: address.port,
          spans: payloadSpans, departure: departure, port: port, key: key)
      {
        worker.submit(operation)
        return CallResult()
      }
      var payload: [UInt8] = []
      for span in spans where span.length > 0 {
        guard let bytes = ctx.copyIn(address: span.address, bytes: span.length) else {
          return endpointCallError(1)
        }
        payload.append(contentsOf: bytes)
      }
      guard payload.count <= 65527 else { return endpointCallError(1) }
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
        if worker.takeDatagramError(koid) != nil {
          // an ICMP hard error from earlier traffic surfaces at the next
          // operation, consumed once — the send itself does not happen.
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(62, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        let failure = worker.sendDatagramMore(
          koid, destination: address.address, destinationPort: address.port,
          payload: payload, hops: worker.hopLimit(koid), more: flags & 2 != 0, at: worker.clock,
          departure: departure)
        if let failure {
          let code: UInt32 = failure == .denied ? 4 : 1
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
        } else {
          ctx.postCompletion(
            port: port, key: key, error: 0, result0: UInt64(payload.count), result1: 0, aux: 0)
        }
        return true
      }))
      return CallResult()
    }
  }

  /// Submit one raw/ICMP receive operation. Raw units are transport
  /// payloads and ICMP units are checksumless ICMP messages; completion
  /// copies the oldest queued unit and reports truncation like a datagram.
  private static func submitRawReceive(
    context ctx: C, worker: NetWorker, koid: UInt64,
    vectorStore: EndpointVectorTableStore, sourceOut: UInt64?, port: UInt64, key: UInt64,
    peek: Bool
  ) {
    let capacity = Int(vectorStore.table.bytes)
    worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
        ctx.postCompletion(
          port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
      }, poll: { _ in
      guard let mailbox = worker.rawMailbox(koid), mailbox.count > 0 else { return false }
      guard
        let message =
          peek
          ? worker.peekRawMessage(koid)
          : worker.readRawMessage(koid)
      else { return false }
      let transferred = min(capacity, message.bytes.count)
      var offset = 0
      var entries = vectorStore.table.cursor
      while offset < transferred, let span = entries.next() {
        guard span.length > 0 else { continue }
        let n = min(span.length, transferred - offset)
        guard ctx.copyOutSlice(
          address: span.address, bytes: message.bytes[offset..<offset + n])
        else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        offset += n
      }
      if let sourceOut {
        var source = [UInt8](repeating: 0, count: 32)
        source[0] = message.source.count == 4 ? 0 : 1
        source[4] = UInt8(message.sourcePort & 0xff)
        source[5] = UInt8(message.sourcePort >> 8)
        for (i, b) in message.source.enumerated() { source[8 + i] = b }
        _ = ctx.copyOut(address: sourceOut, bytes: source)
      }
      let timestamp: UInt64 = worker.receiveTimestamps(koid) ? message.receivedAt : 0
      if !peek { worker.noteRawReceived(koid, bytes: transferred) }
      ctx.postCompletion(
        port: port, key: key, error: 0, result0: UInt64(transferred), result1: timestamp,
        aux: transferred < message.bytes.count ? 1 : 0)
      return true
    }))
  }

  /// Submit one datagram receive operation. With no datagram already queued,
  /// the destination vector registers into the endpoint's bounded direct
  /// ring: validated input writes payload bytes straight into that pinned
  /// memory and the serialized operation pass posts only metadata. Already
  /// queued datagrams keep the copy path so old input is never bypassed.
  private static func submitDatagramReceive(
    context ctx: C, worker: NetWorker, koid: UInt64,
    vectorStore: EndpointVectorTableStore, sourceOut: UInt64?, port: UInt64, key: UInt64,
    peek: Bool
  ) {
    let capacity = Int(vectorStore.table.bytes)
    func writeSource(_ bytes: [UInt8], port sourcePort: UInt16) {
      guard let sourceOut else { return }
      let surfaceBytes = worker.surfaceNetAddress(bytes, for: koid)
      var source = [UInt8](repeating: 0, count: 32)
      source[0] = surfaceBytes.count == 4 ? 0 : 1
      source[4] = UInt8(sourcePort & 0xff)
      source[5] = UInt8(sourcePort >> 8)
      for (i, b) in surfaceBytes.enumerated() { source[8 + i] = b }
      _ = ctx.copyOut(address: sourceOut, bytes: source)
    }
    let writePayload: (PacketBytes) -> Bool = { payload in
      var offset = 0
      var entries = vectorStore.table.cursor
      while offset < payload.count, let span = entries.next() {
        guard span.length > 0 else { continue }
        let n = min(span.length, payload.count - offset)
        guard let part = payload.slice(offset, n),
          ctx.copyOutPacket(address: span.address, bytes: part)
        else { return false }
        offset += n
      }
      return offset == payload.count
    }
    // A peek cannot use the direct ring: input written straight into user
    // memory has already been consumed from the mailbox, while Peek owes
    // the same datagram to the next receive. It therefore uses the queued
    // copy path even when no datagram is waiting yet.
    let directToken =
      peek
      ? nil
      : worker.registerDatagramReceive(koid, capacity: capacity, write: writePayload)
    worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
        if let directToken, !worker.withdrawDatagramReceive(koid, token: directToken) {
          // Input may already have committed the one-shot fill before the
          // cancellation was serialized. The cancelled operation cannot
          // report that outcome, but it still must consume the completion
          // entry; otherwise fixed direct-ring metadata leaks behind a
          // caller cancellation. Taking it also preserves the delivery
          // counter: the fill already put those payload bytes in memory,
          // even though the operation completion is Cancelled.
          _ = worker.takeDatagramDirectCompletion(koid, token: directToken)
        }
        ctx.postCompletion(
          port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
      }, poll: { _ in
      if let directToken {
        if let completion = worker.takeDatagramDirectCompletion(koid, token: directToken) {
          guard !completion.fault else {
            ctx.postCompletion(
              port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
            return true
          }
          writeSource(completion.source, port: completion.sourcePort)
          let timestamp: UInt64 = worker.receiveTimestamps(koid) ? completion.receivedAt : 0
          ctx.postCompletion(
            port: port, key: key, error: 0, result0: UInt64(completion.bytes),
            result1: timestamp, aux: completion.truncated ? 1 : 0)
          return true
        }
        if worker.takeDatagramError(koid) != nil {
          _ = worker.withdrawDatagramReceive(koid, token: directToken)
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(62, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        return false
      }
      if worker.takeDatagramError(koid) != nil {
        ctx.postCompletion(
          port: port, key: key, error: syscallStatus(62, 6), result0: 0, result1: 0, aux: 0)
        return true
      }
      guard let mailbox = worker.pumpMailbox(koid), mailbox.count > 0 else { return false }
      let message =
        peek
        ? worker.peekMailboxMessage(koid)
        : worker.readMailboxMessage(koid)
      guard let message else { return false }
      let transferred = min(capacity, message.bytes.count)
      var offset = 0
      var entries = vectorStore.table.cursor
      while offset < transferred, let span = entries.next() {
        guard span.length > 0 else { continue }
        let n = min(span.length, transferred - offset)
        guard ctx.copyOut(
          address: span.address, bytes: Array(message.bytes[offset..<offset + n]))
        else {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
          return true
        }
        offset += n
      }
      writeSource(message.source, port: message.sourcePort)
      let truncated: UInt64 = transferred < message.bytes.count ? 1 : 0
      let timestamp: UInt64 = worker.receiveTimestamps(koid) ? message.receivedAt : 0
      if !peek { worker.noteDatagramReceived(koid, bytes: transferred) }
      ctx.postCompletion(
        port: port, key: key, error: 0, result0: UInt64(transferred), result1: timestamp,
        aux: truncated)
      return true
    }))
  }

  /// Endpoint.receiveFrom(endpoint, buffers*, count, source*, flags, port,
  /// key). Completion writes the source NetAddress out-pointer, result0 =
  /// bytes transferred, aux bit0 truncation per §15.3.
  private mutating func receiveFrom(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[4]
    guard count >= 1, count <= 64, flags & ~3 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / bufferEntryBytes),
      let vector = context.copyIn(address: words[1], bytes: Int(count) * bufferEntryBytes),
      let vectorStore = EndpointVectorTableStore(capacity: Int(count))
    else { return endpointCallError(1) }
    var decodedVector = false
    vector.withUnsafeBytes { encoded in
      decodedVector = vectorStore.table.decode(PacketBytes(encoded), count: Int(count))
    }
    guard decodedVector else { return endpointCallError(1) }
    let peek = flags & 1 != 0
    let ctx = context
    let worker = ctx.worker
    let sourceOut = words[3], port = words[5], key = words[6]
    return withEndpoint(words[0], need: 4) { koid in
      if case .raw? = worker.binding(of: koid) {
        Self.submitRawReceive(
          context: ctx, worker: worker, koid: koid, vectorStore: vectorStore,
          sourceOut: sourceOut, port: port, key: key, peek: peek)
        return CallResult()
      }
      guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
      Self.submitDatagramReceive(
        context: ctx, worker: worker, koid: koid, vectorStore: vectorStore,
        sourceOut: sourceOut, port: port, key: key, peek: peek)
      return CallResult()
    }
  }

  /// Endpoint.sendMany(endpoint, messages*, count, flags, port, key).
  /// §15.3 batched datagram send. Each record is the 56-byte Datagram:
  /// buffers pointer @0, bufferCount u32 @8, flags u32 @12, NetAddress
  /// destination @16, transferred u64 @48 written back at completion.
  /// Copy-mode: every payload copies at submission. UDP hand-off cannot
  /// partially block, so the first poll sends all records and completes
  /// with result0 = messages the egress owns.
  private mutating func sendMany(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[3]
    guard count >= 1, count <= 256, flags & ~7 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / 56),
      let records = context.copyIn(address: words[1], bytes: Int(count) * 56)
    else { return endpointCallError(1) }
    var messages: [ManyOutgoing] = []
    for i in 0..<Int(count) {
      let base = i * 56
      var buffersPtr: UInt64 = 0
      for j in 0..<8 { buffersPtr |= UInt64(records[base + j]) << UInt64(j * 8) }
      let vectorCount = UInt64(records[base + 8]) | UInt64(records[base + 9]) << 8
        | UInt64(records[base + 10]) << 16 | UInt64(records[base + 11]) << 24
      guard vectorCount >= 1, vectorCount <= 64,
        let vector = context.copyIn(address: buffersPtr, bytes: Int(vectorCount) * bufferEntryBytes),
        let allSpans = decodeBufferVector(vector, count: Int(vectorCount)),
        let timed = Self.takeTransmitTime(allSpans, flags: flags, context: context)
      else { return endpointCallError(1) }
      var payload: [UInt8] = []
      for span in timed.spans where span.length > 0 {
        guard let bytes = context.copyIn(address: span.address, bytes: span.length) else {
          return endpointCallError(1)
        }
        payload.append(contentsOf: bytes)
      }
      guard payload.count <= 65527 else { return endpointCallError(1) }
      guard let address = decodeNetAddress(Array(records[base + 16..<base + 48])) else {
        return endpointCallError(1)
      }
      messages.append(
        ManyOutgoing(
          destination: address.address, port: address.port, payload: payload, recordOffset: base,
          departure: timed.departure))
    }
    let ctx = context
    let worker = ctx.worker
    let recordsAddress = words[1], port = words[4], key = words[5]
    return withEndpoint(words[0], need: 8) { koid in
      if case .raw? = worker.binding(of: koid) {
        if flags & (2 | Self.transmitTimeFlag) != 0 { return endpointCallError(10) }
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          var completed: UInt64 = 0
          var firstFailure: NetWorker.EndpointError?
          for message in messages {
            let failure = worker.sendRawTo(
              koid, destination: message.destination, destinationPort: message.port,
              payload: message.payload, hops: worker.hopLimit(koid), at: worker.clock)
            if let failure {
              if completed == 0 { firstFailure = failure }
              break
            }
            completed += 1
            var transferred = [UInt8](repeating: 0, count: 8)
            for j in 0..<8 {
              transferred[j] = UInt8((UInt64(message.payload.count) >> UInt64(j * 8)) & 0xff)
            }
            _ = ctx.copyOut(
              address: recordsAddress + UInt64(message.recordOffset) + 48, bytes: transferred)
          }
          if completed == 0, let failure = firstFailure {
            let code: UInt32 = failure == .denied ? 4 : 1
            ctx.postCompletion(
              port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
          } else {
            ctx.postCompletion(
              port: port, key: key, error: 0, result0: completed, result1: 0, aux: 0)
          }
          return true
        }))
        return CallResult()
      }
      guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
        var completed: UInt64 = 0
        var firstFailure: NetWorker.EndpointError?
        for message in messages {
          let failure = worker.sendDatagramMore(
            koid, destination: message.destination, destinationPort: message.port,
            payload: message.payload, hops: worker.hopLimit(koid), more: flags & 2 != 0,
            at: worker.clock, departure: message.departure)
          if let failure {
            if completed == 0 { firstFailure = failure }
            break
          }
          completed += 1
          var transferred = [UInt8](repeating: 0, count: 8)
          for j in 0..<8 {
            transferred[j] = UInt8((UInt64(message.payload.count) >> UInt64(j * 8)) & 0xff)
          }
          _ = ctx.copyOut(
            address: recordsAddress + UInt64(message.recordOffset) + 48, bytes: transferred)
        }
        if completed == 0, let failure = firstFailure {
          let code: UInt32 = failure == .denied ? 4 : 1
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(code, 6), result0: 0, result1: 0, aux: 0)
        } else {
          ctx.postCompletion(
            port: port, key: key, error: 0, result0: completed, result1: 0, aux: 0)
        }
        return true
      }))
      return CallResult()
    }
  }

  /// Endpoint.receiveMany(endpoint, messages*, count, flags, port, key).
  /// Completion drains up to `count` queued datagrams: each record gets
  /// bytes scattered into its vector (truncated at capacity, flags bit0
  /// set in the record per §15.3), source NetAddress @16, transferred @48.
  /// result0 = messages filled. Empty queue holds the operation.
  private mutating func receiveMany(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let count = words[2], flags = words[3]
    guard count >= 1, count <= 256, flags & ~3 == 0 else { return endpointCallError(1) }
    guard count <= UInt64(Int.max / 56),
      let records = context.copyIn(address: words[1], bytes: Int(count) * 56)
    else { return endpointCallError(1) }
    // First size one fixed table for every message vector, then admit each
    // vector into its own contiguous entry range. Validation is per message
    // exactly as the singular receive path: the table is a container, not
    // an artificial concatenation subject to one datagram's byte limit.
    var totalVectorEntries = 0
    for i in 0..<Int(count) {
      let base = i * 56
      let vectorCount = UInt64(records[base + 8]) | UInt64(records[base + 9]) << 8
        | UInt64(records[base + 10]) << 16 | UInt64(records[base + 11]) << 24
      guard vectorCount >= 1, vectorCount <= 64,
        vectorCount <= UInt64(EndpointVectorTable.capacityLimit - totalVectorEntries)
      else { return endpointCallError(1) }
      totalVectorEntries += Int(vectorCount)
    }
    guard let vectorStore = EndpointVectorTableStore(capacity: totalVectorEntries)
    else { return endpointCallError(1) }
    var slots: [ManyInbox] = []
    for i in 0..<Int(count) {
      let base = i * 56
      var buffersPtr: UInt64 = 0
      for j in 0..<8 { buffersPtr |= UInt64(records[base + j]) << UInt64(j * 8) }
      let vectorCount = UInt64(records[base + 8]) | UInt64(records[base + 9]) << 8
        | UInt64(records[base + 10]) << 16 | UInt64(records[base + 11]) << 24
      guard vectorCount >= 1, vectorCount <= 64,
        let vector = context.copyIn(address: buffersPtr, bytes: Int(vectorCount) * bufferEntryBytes)
      else { return endpointCallError(1) }
      let vectorStart = vectorStore.table.count
      var appendedVector = false
      vector.withUnsafeBytes { encoded in
        appendedVector = vectorStore.table.appendEncoded(
          PacketBytes(encoded), count: Int(vectorCount))
      }
      guard appendedVector else { return endpointCallError(1) }
      var capacity = 0
      var entryIndex = vectorStart
      while entryIndex < vectorStore.table.count {
        guard let entry = vectorStore.table.entry(at: entryIndex) else {
          return endpointCallError(1)
        }
        capacity += entry.length
        entryIndex += 1
      }
      slots.append(
        ManyInbox(
          vectorStart: vectorStart, vectorCount: Int(vectorCount), capacity: capacity,
          recordOffset: base))
    }
    let peek = flags & 1 != 0
    let ctx = context
    let worker = ctx.worker
    let recordsAddress = words[1], port = words[4], key = words[5]
    return withEndpoint(words[0], need: 4) { koid in
      if case .raw? = worker.binding(of: koid) {
        worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
          guard let mailbox = worker.rawMailbox(koid), mailbox.count > 0 else { return false }
          var filled: UInt64 = 0
          for slot in slots {
            guard
              let message =
                peek
                ? worker.peekRawMessage(koid, at: Int(filled))
                : worker.readRawMessage(koid)
            else { break }
            let transferred = min(slot.capacity, message.bytes.count)
            var offset = 0
            var entryIndex = slot.vectorStart
            let entryEnd = slot.vectorStart + slot.vectorCount
            while offset < transferred, entryIndex < entryEnd,
              let span = vectorStore.table.entry(at: entryIndex)
            {
              entryIndex += 1
              guard span.length > 0 else { continue }
              let n = min(span.length, transferred - offset)
              guard ctx.copyOutSlice(
                address: span.address, bytes: message.bytes[offset..<offset + n])
              else {
                ctx.postCompletion(
                  port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
                return true
              }
              offset += n
            }
            if !peek { worker.noteRawReceived(koid, bytes: transferred) }
            var source = [UInt8](repeating: 0, count: 32)
            source[0] = message.source.count == 4 ? 0 : 1
            source[4] = UInt8(message.sourcePort & 0xff)
            source[5] = UInt8(message.sourcePort >> 8)
            for (i, b) in message.source.enumerated() { source[8 + i] = b }
            _ = ctx.copyOut(
              address: recordsAddress + UInt64(slot.recordOffset) + 16, bytes: source)
            var truncated = [UInt8](repeating: 0, count: 4)
            if transferred < message.bytes.count { truncated[0] = 1 }
            _ = ctx.copyOut(
              address: recordsAddress + UInt64(slot.recordOffset) + 12, bytes: truncated)
            var countBytes = [UInt8](repeating: 0, count: 8)
            for j in 0..<8 {
              countBytes[j] = UInt8((UInt64(transferred) >> UInt64(j * 8)) & 0xff)
            }
            _ = ctx.copyOut(
              address: recordsAddress + UInt64(slot.recordOffset) + 48, bytes: countBytes)
            filled += 1
          }
          ctx.postCompletion(port: port, key: key, error: 0, result0: filled, result1: 0, aux: 0)
          return true
        }))
        return CallResult()
      }
      guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
      worker.submit(NetWorker.Operation(endpoint: koid, port: port, key: key, cancel: {
          ctx.postCompletion(
            port: port, key: key, error: syscallStatus(26, 6), result0: 0, result1: 0, aux: 0)
        }, poll: { _ in
        guard let mailbox = worker.pumpMailbox(koid), mailbox.count > 0 else { return false }
        var filled: UInt64 = 0
        for slot in slots {
          guard
            let message =
              peek
              ? worker.peekMailboxMessage(koid, at: Int(filled))
              : worker.readMailboxMessage(koid)
          else { break }
          let transferred = min(slot.capacity, message.bytes.count)
          var offset = 0
          var entryIndex = slot.vectorStart
          let entryEnd = slot.vectorStart + slot.vectorCount
          while offset < transferred, entryIndex < entryEnd,
            let span = vectorStore.table.entry(at: entryIndex)
          {
            entryIndex += 1
            guard span.length > 0 else { continue }
            let n = min(span.length, transferred - offset)
            guard ctx.copyOut(
              address: span.address, bytes: Array(message.bytes[offset..<offset + n]))
            else {
              ctx.postCompletion(
                port: port, key: key, error: syscallStatus(1, 6), result0: 0, result1: 0, aux: 0)
              return true
            }
            offset += n
          }
          if !peek { worker.noteDatagramReceived(koid, bytes: transferred) }
          // record writeback: flags bit0 TRUNCATED @12, source @16, transferred @48.
          var source = [UInt8](repeating: 0, count: 32)
          source[0] = message.source.count == 4 ? 0 : 1
          source[4] = UInt8(message.sourcePort & 0xff)
          source[5] = UInt8(message.sourcePort >> 8)
          for (i, b) in message.source.enumerated() { source[8 + i] = b }
          _ = ctx.copyOut(
            address: recordsAddress + UInt64(slot.recordOffset) + 16, bytes: source)
          var truncated = [UInt8](repeating: 0, count: 4)
          if transferred < message.bytes.count { truncated[0] = 1 }
          _ = ctx.copyOut(
            address: recordsAddress + UInt64(slot.recordOffset) + 12, bytes: truncated)
          var countBytes = [UInt8](repeating: 0, count: 8)
          for j in 0..<8 {
            countBytes[j] = UInt8((UInt64(transferred) >> UInt64(j * 8)) & 0xff)
          }
          _ = ctx.copyOut(
            address: recordsAddress + UInt64(slot.recordOffset) + 48, bytes: countBytes)
          filled += 1
        }
        ctx.postCompletion(port: port, key: key, error: 0, result0: filled, result1: 0, aux: 0)
        return true
      }))
      return CallResult()
    }
  }

  /// Copy one fixed-width u32 option. §15.3 types these values as u32,
  /// so the length is exact: reading beyond the caller's declared buffer
  /// would cross the wire contract, and copying a caller-sized buffer is an
  /// amplification channel.
  private func copyOptionU32(_ words: UnsafeBufferPointer<UInt64>) -> UInt32? {
    guard words[3] == 4, let raw = context.copyIn(address: words[2], bytes: 4), raw.count == 4
    else { return nil }
    return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16
      | UInt32(raw[3]) << 24
  }

  /// Endpoint.setOption(endpoint, option, value*, length). Values are u32
  /// per §15.3 unless the option is an address or string.
  private mutating func setOption(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    // MulticastJoin(10)/MulticastLeave(11): address-shaped, NetAddress +
    // interface u32 per §15.3. Datagram endpoints only. The interface word
    // selects this worker's interface exactly; ignoring it would join the
    /// wrong generation in a multi-interface composition.
    if words[1] == 10 || words[1] == 11 {
      guard words[3] == 36, let raw = context.copyIn(address: words[2], bytes: 36),
        raw.count == 36, let address = decodeNetAddress(Array(raw.prefix(32)))
      else { return endpointCallError(1) }
      let interface = UInt32(raw[32]) | UInt32(raw[33]) << 8 | UInt32(raw[34]) << 16
        | UInt32(raw[35]) << 24
      let ctx = context
      let worker = ctx.worker
      guard interface == worker.interface else { return endpointCallError(1) }
      return withEndpoint(words[0], need: 512) { koid in
        if case .raw? = worker.binding(of: koid) { return endpointCallError(10) }
        guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
        let joined =
          words[1] == 10
          ? worker.joinGroup(koid, address.address) : worker.leaveGroup(koid, address.address)
        return joined ? CallResult() : endpointCallError(1)
      }
    }
    if words[1] == 7 || words[1] == 8 {
      // Ttl/HopLimit: u32 hop count 1...255.
      guard let value = copyOptionU32(words), value >= 1, value <= 255
      else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        worker.setHopLimit(koid, UInt8(value))
        return CallResult()
      }
    }
    if words[1] == 12 || words[1] == 13 {
      // MulticastTtl(12): u32 hop count 0...255. MulticastLoop(13): u32
      // boolean. Both datagram-only, both live on the mailbox binding.
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      if words[1] == 12, value > 255 { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        if case .raw? = worker.binding(of: koid) { return endpointCallError(10) }
        guard case .datagram? = worker.binding(of: koid) else { return endpointCallError(23) }
        let applied =
          words[1] == 12
          ? worker.setMulticastTtl(koid, UInt8(value)) : worker.setMulticastLoop(koid, value != 0)
        return applied ? CallResult() : endpointCallError(2)
      }
    }
    if words[1] == 9 {
      // Broadcast: u32 boolean gate on limited-broadcast egress.
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        switch worker.binding(of: koid) {
        case .datagram?, .raw?:
          break
        default:
          return endpointCallError(23)
        }
        worker.setBroadcastAllowed(koid, value != 0)
        return CallResult()
      }
    }
    if words[1] == 17 {
      // TypeOfService: u32 DSCP 0...63 — the two ECN bits are the
      // congestion machinery's business, not a socket option's.
      guard let value = copyOptionU32(words), value <= 63 else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        worker.setDscp(koid, UInt8(value))
        return CallResult()
      }
    }
    if words[1] == 15 {
      // ReceiveTimestamps: u32 boolean, both endpoint kinds.
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        worker.setReceiveTimestamps(koid, value != 0)
        return CallResult()
      }
    }
    if words[1] == 14 {
      // Linger: u32 stream close deadline in seconds (EX-039).
      guard let seconds = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        guard worker.endpointProtocol(koid) == 0 else { return endpointCallError(23) }
        return worker.setLinger(koid, seconds: seconds) ? CallResult() : endpointCallError(2)
      }
    }
    if words[1] == 5 || words[1] == 6 {
      // ReceiveBuffer is a byte budget on datagram and raw/ICMP endpoints.
      // SendBuffer remains datagram-only: raw output has no endpoint-owned
      // egress accumulation, so accepting the option would be a silent no-op.
      guard let value = copyOptionU32(words), value <= 16 * 1024 * 1024
      else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        if worker.endpointProtocol(koid) == 1 {
          return worker.setDatagramBuffer(koid, receive: words[1] == 5, bytes: value)
            ? CallResult() : endpointCallError(2)
        }
        if worker.endpointProtocol(koid) == 0 {
          if words[1] == 5 {
            // TCP receive capacity chooses the window scale at connect or
            // listen; zero cannot express a usable initial window and values
            // above the mechanism's bounded receive ring are invalid here.
            guard value > 0, value <= 1_048_576 else { return endpointCallError(1) }
            guard case .unbound? = worker.binding(of: koid) else { return endpointCallError(23) }
          }
          return worker.setStreamBuffer(koid, receive: words[1] == 5, bytes: value)
            ? CallResult() : endpointCallError(2)
        }
        if words[1] == 5,
          let proto = worker.endpointProtocol(koid), proto == 2 || proto == 3
        {
          return worker.setRawReceiveBuffer(koid, bytes: value)
            ? CallResult() : endpointCallError(2)
        }
        // Raw SendBuffer has no exact endpoint-owned egress mechanism.
        return endpointCallError(10)
      }
    }
    if words[1] == 19 {
      // ReceiveErrorQueue: u32 boolean on datagram endpoints.
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        if let proto = worker.endpointProtocol(koid), proto == 2 || proto == 3 {
          return endpointCallError(10)
        }
        guard worker.endpointProtocol(koid) == 1 else { return endpointCallError(23) }
        return worker.setReceiveErrorQueue(koid, value != 0) ? CallResult() : endpointCallError(2)
      }
    }
    if words[1] == 18 {
      // BindToInterface: the sole string-valued endpoint option. §2.1
      // strings are UTF-8 bytes without a NUL terminator; empty clears.
      // Because the identity is exact, a nonempty length that differs from
      // this generation's name is invalid without copying attacker-chosen
      // megabytes first.
      let length = words[3]
      let worker = context.worker
      let fixedName: InterfaceName
      if length == 0 {
        fixedName = InterfaceName()
      } else {
        guard length <= UInt64(Int.max), let interfaceName = worker.interfaceName,
          UInt64(interfaceName.count) == length,
          let copied = context.copyIn(address: words[2], bytes: Int(length)), copied.count == Int(length),
          let parsed = InterfaceName(copied)
        else { return endpointCallError(1) }
        fixedName = parsed
      }
      return withEndpoint(words[0], need: 512) { koid in
        endpointOptionResult(worker.setBindToInterface(koid, name: fixedName))
      }
    }
    if words[1] == 21 {
      // IpV6Only: u32 boolean, meaningful only before binding/listening.
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        endpointOptionResult(worker.setIpV6Only(koid, value != 0))
      }
    }
    // KeepAlive knobs: 1 enables with the accumulated parameters, 2/3/4
    // set idle/interval/count in seconds and count. §15.3 values are u32.
    if (1...4).contains(words[1]) {
      guard let value = copyOptionU32(words) else { return endpointCallError(1) }
      let worker = context.worker
      return withEndpoint(words[0], need: 512) { koid in
        endpointOptionResult(worker.setKeepAliveKnob(koid, knob: UInt32(words[1]), value: value))
      }
    }
    guard optionKey(UInt32(words[1])) != nil else { return endpointCallError(10) }
    guard let value = copyOptionU32(words),
      let parsed = decodeOptionValue(UInt32(words[1]), value)
    else { return endpointCallError(1) }
    let worker = context.worker
    return withEndpoint(words[0], need: 512) { koid in
      endpointOptionResult(worker.setEndpointOption(koid, parsed))
    }
  }

  /// Endpoint.getOption — result value0 is the byte count written.
  /// u32-shaped options encode little-endian; the composed set covers
  /// everything setOption accepts — a settable-but-ungettable option is a
  /// spec inconsistency.
  private mutating func getOption(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let ctx = context
    let worker = ctx.worker
    func u32le(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ]
    }
    return withEndpoint(words[0], need: 256) { koid in
      let encoded: [UInt8]?
      switch words[1] {
      case 7, 8:
        encoded = u32le(UInt32(worker.hopLimit(koid)))
      case 12:
        if case .raw? = worker.binding(of: koid) { return endpointCallError(10) }
        guard let mailbox = worker.pumpMailbox(koid) else { return endpointCallError(23) }
        encoded = u32le(UInt32(mailbox.binding.multicastTtl))
      case 13:
        if case .raw? = worker.binding(of: koid) { return endpointCallError(10) }
        guard let mailbox = worker.pumpMailbox(koid) else { return endpointCallError(23) }
        encoded = u32le(mailbox.binding.multicastLoop ? 1 : 0)
      case 15:
        encoded = u32le(worker.receiveTimestamps(koid) ? 1 : 0)
      case 21:
        guard let only = worker.ipV6Only(koid) else { return endpointCallError(10) }
        encoded = u32le(only ? 1 : 0)
      case 14:
        guard let seconds = worker.linger(koid) else { return endpointCallError(23) }
        encoded = u32le(seconds)
      case 5, 6:
        if worker.endpointProtocol(koid) == 1 {
          guard let bytes = worker.datagramBuffer(koid, receive: words[1] == 5)
          else { return endpointCallError(2) }
          encoded = u32le(bytes)
        } else if worker.endpointProtocol(koid) == 0,
          let bytes = worker.streamBuffer(koid, receive: words[1] == 5)
        {
          encoded = u32le(bytes)
        } else if words[1] == 5, let bytes = worker.rawReceiveBuffer(koid) {
          encoded = u32le(bytes)
        } else {
          return endpointCallError(10)
        }
      case 19:
        if let proto = worker.endpointProtocol(koid), proto == 2 || proto == 3 {
          return endpointCallError(10)
        }
        guard worker.endpointProtocol(koid) == 1 else { return endpointCallError(23) }
        encoded = u32le(worker.receiveErrorQueue(koid) ? 1 : 0)
      case 18:
        guard let name = worker.bindToInterface(koid) else { return endpointCallError(2) }
        encoded = name
      case 1, 2, 3, 4:
        guard let value = worker.keepAliveKnob(koid, knob: UInt32(words[1]))
        else { return endpointCallError(10) }
        encoded = u32le(value)
      case 9:
        encoded = u32le(worker.broadcastAllowed(koid) ? 1 : 0)
      case 17:
        encoded = u32le(UInt32(worker.dscp(koid)))
      default:
        guard let key = optionKey(UInt32(words[1])),
          let current = worker.endpointOption(koid, matching: key)
        else { return endpointCallError(10) }
        encoded = encodeOptionValue(current)
      }
      guard let encoded else { return endpointCallError(10) }
      guard words[3] >= UInt64(encoded.count),
        ctx.copyOut(address: words[2], bytes: encoded)
      else { return endpointCallError(1) }
      return CallResult(first: UInt64(encoded.count))
    }
  }
}

/// Shared state for one referenced datagram send. The worker, bridge release
/// callback, cancellation hook and operation poll all run in the network
/// task's serialization; the class box exists because the closures are escaping.
final class ReferencedDatagramSendState {
  var disposition: TxDisposition?
  var immediateError: UInt32?
  var immediateBytes: UInt64 = 0
  var cancelled = false
  var cancellationReported = false
}

/// Nonempty payload spans in wire order. An all-empty vector stays on the
/// copy path because it has no pages worth pinning; one or more nonempty
/// spans can use grouped zero-copy when the composition pins vectors.
func nonemptySpans(_ spans: [(address: UInt64, length: Int)]) -> [(address: UInt64, length: Int)]? {
  let nonempty = spans.filter { $0.length > 0 }
  return nonempty.isEmpty ? nil : nonempty
}

private struct ManyOutgoing {
  let destination: [UInt8], port: UInt16, payload: [UInt8], recordOffset: Int
  let departure: UInt64
}
private struct ManyInbox {
  let vectorStart: Int, vectorCount: Int, capacity: Int, recordOffset: Int
}

/// Referenced ranges of one stream send that the stream still holds.
final class ReferencedStreamSends {
  var outstanding: Set<UInt64> = []
  /// The connection released a range without delivering it.
  var abandoned = false
}
/// The token of one referenced range. Release can run inside the call that
/// hands the range over, before the token is known.
final class ReferencedStreamToken {
  var token: UInt64?
  var finished = false
}

/// Hosted backing storage for one fixed endpoint vector table. Operation
/// closures retain this object so the unowned table words remain valid for
/// exactly as long as the operation can poll or cancel.
private final class EndpointVectorTableStore {
  let words: UnsafeMutableBufferPointer<UInt64>
  let table: EndpointVectorTable

  init?(capacity: Int) {
    guard let needed = EndpointVectorTable.storageWords(capacity: capacity) else { return nil }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    guard let table = EndpointVectorTable(formatting: words, capacity: capacity) else {
      words.deallocate()
      return nil
    }
    self.words = words
    self.table = table
  }

  deinit { words.deallocate() }
}

/// In-flight position in one fixed stream-send vector. The escaping poll
/// closure mutates this box across passes while the table itself remains
/// immutable; empty spans collapse exactly as the former filtered array did,
/// and partial writes advance a byte offset inside the first nonempty span.
/// Retaining the store is part of the memory contract: the table words are
/// unowned storage, not an owner.
private final class SendSpanCursor {
  private let vectorStore: EndpointVectorTableStore
  private var index = 0
  private var consumed = 0

  init(_ vectorStore: EndpointVectorTableStore) { self.vectorStore = vectorStore }

  /// Skip empty spans and positions made empty by a completed partial
  /// write. `consumed` can equal the current span length only transiently
  /// inside `consume`; every public inquiry normalizes that position first.
  private func normalize() {
    while let span = vectorStore.table.entry(at: index), consumed == span.length {
      index += 1
      consumed = 0
    }
  }

  /// The first unwritten span with `consumed` already applied, or nil when
  /// the operation owns no more bytes.
  func first() -> (address: UInt64, length: Int)? {
    normalize()
    guard let span = vectorStore.table.entry(at: index) else { return nil }
    return (span.address + UInt64(consumed), span.length - consumed)
  }

  /// Drop the first span after it was accepted completely.
  func removeFirst() {
    normalize()
    guard vectorStore.table.entry(at: index) != nil else { return }
    index += 1
    consumed = 0
    normalize()
  }

  /// Consume `bytes` of the first span after a partial stream write.
  func consume(_ bytes: Int) {
    normalize()
    guard let span = vectorStore.table.entry(at: index),
      bytes >= 0, bytes < span.length - consumed
    else { preconditionFailure() }
    consumed += bytes
    normalize()
  }

  /// True when every nonempty vector byte has been consumed.
  func finished() -> Bool {
    normalize()
    return vectorStore.table.entry(at: index) == nil
  }
}

/// The bytes of one entry of a buffer list in caller memory (decision
/// LT-023): the address in the first eight, the length in the next eight,
/// both little-endian. It is the layout LibTessera encodes and the one the
/// entry check of these calls (`TarwinKernelCalls.EndpointIoCalls`) admits.
let bufferEntryBytes = 16

/// Decode a buffer list (`[Buffer]`, and the list a `Datagram` points at).
/// Rejects wild lengths rather than truncating silently: the copy that
/// follows must cover exact spans.
func decodeBufferVector(_ bytes: [UInt8], count: Int) -> [(address: UInt64, length: Int)]? {
  guard count >= 0, count <= bytes.count / bufferEntryBytes else { return nil }
  var spans: [(address: UInt64, length: Int)] = []
  spans.reserveCapacity(count)
  var total: UInt64 = 0
  for i in 0..<count {
    let base = i * bufferEntryBytes
    var address: UInt64 = 0
    for j in 0..<8 { address |= UInt64(bytes[base + j]) << UInt64(j * 8) }
    var length: UInt64 = 0
    for j in 0..<8 { length |= UInt64(bytes[base + 8 + j]) << UInt64(j * 8) }
    guard length <= 1 << 30 else { return nil }
    total &+= length
    guard total <= 1 << 31 else { return nil }
    if length > 0, address == 0 { return nil }
    spans.append((address: address, length: Int(length)))
  }
  return spans
}

/// §15.2 option number → worker key, for the composed subset.
func optionKey(_ number: UInt32) -> String? {
  switch number {
  case 0: return "NoDelay"
  case 1, 2, 3, 4: return "KeepAlive"
  case 16: return "TcpUserTimeout"
  case 20: return "TcpFastOpen"
  default: return nil
  }
}

/// Decode a u32-shaped option value. KeepAlive (1) is the boolean enable;
/// its parameters arrive through the numbered knobs 2/3/4 — the composed
/// worker surface takes them jointly, so setOption of the parameters alone
/// is a partial application the worker stores pending the enable. For the
/// u32 subset: NoDelay 0/1, KeepAlive enable 0/1, TcpUserTimeout in
/// milliseconds per socket convention, TcpFastOpen enable 0/1.
func decodeOptionValue(_ number: UInt32, _ value: UInt32) -> NetWorker.EndpointOption? {
  switch number {
  case 0: return .noDelay(value != 0)
  case 1: return .keepAlive(idle: 60_000_000_000, interval: 10_000_000_000, count: value != 0 ? 3 : 0)
  case 16: return .userTimeout(UInt64(value) * 1_000_000)  // milliseconds → nanoseconds
  case 20: return .tcpFastOpen(value != 0)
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
  case .tcpFastOpen(let on): value = on ? 1 : 0
  }
  return [
    UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
    UInt8((value >> 24) & 0xff),
  ]
}

/// Map the worker's endpoint error onto the subsystem-6 syscall status.
func endpointOptionResult(_ error: NetWorker.EndpointError?) -> CallResult {
  switch error {
  case .none: return CallResult()
  case .denied: return endpointCallError(5)
  case .wrongState: return endpointCallError(23)
  case .invalidTuple: return endpointCallError(1)
  case .unknownEndpoint, .tableFull: return endpointCallError(2)
  case .addressInUse: return endpointCallError(63)
  }
}

/// Subsystem-6 error status shared by the endpoint providers.
func endpointCallError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 6))
}
