import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 15.

public enum AddressFamily: UInt32, Sendable { case ipv4, ipv6 }
public enum NetProtocol: UInt32, Sendable { case tcp, udp, raw, icmp }
public enum ShutdownHow: UInt32, Sendable { case read, write, both }

/// 32 bytes, stored exactly as on the wire so arrays and out-parameters
/// need no conversion: family u32, port u16, flags u16, 16 address bytes
/// (IPv4 in the first four), scope u32, 4 reserved.
public struct NetAddress: Sendable {
  public var head: UInt64
  public var bytes: (UInt64, UInt64)
  public var tail: UInt64
  public static let byteCount = 32
  public static let scopeValid: UInt16 = 1 << 0

  public init() {
    head = 0
    bytes = (0, 0)
    tail = 0
  }

  public init(ipv4 a: (UInt8, UInt8, UInt8, UInt8), port: UInt16) {
    self.init()
    family = .ipv4
    self.port = port
    withUnsafeMutableBytes(of: &bytes) {
      $0[0] = a.0
      $0[1] = a.1
      $0[2] = a.2
      $0[3] = a.3
    }
  }

  /// `scope` names the interface of a link-local address.
  public init(ipv6 address: UnsafeRawBufferPointer, port: UInt16, scope: UInt32? = nil) {
    precondition(address.count == 16)
    self.init()
    family = .ipv6
    self.port = port
    withUnsafeMutableBytes(of: &bytes) { $0.copyMemory(from: address) }
    if let scope {
      flags = Self.scopeValid
      tail = UInt64(scope).littleEndian
    }
  }

  public var family: AddressFamily? {
    get { AddressFamily(rawValue: UInt32(truncatingIfNeeded: UInt64(littleEndian: head))) }
    set {
      let raw = UInt64(littleEndian: head) & ~0xFFFF_FFFF | UInt64(newValue?.rawValue ?? 0)
      head = raw.littleEndian
    }
  }
  /// Host byte order.
  public var port: UInt16 {
    get { UInt16(truncatingIfNeeded: UInt64(littleEndian: head) >> 32) }
    set {
      let raw = UInt64(littleEndian: head) & ~(0xFFFF << 32) | UInt64(newValue) << 32
      head = raw.littleEndian
    }
  }
  public var flags: UInt16 {
    get { UInt16(truncatingIfNeeded: UInt64(littleEndian: head) >> 48) }
    set {
      let raw = UInt64(littleEndian: head) & ~(0xFFFF << 48) | UInt64(newValue) << 48
      head = raw.littleEndian
    }
  }
  public var scope: UInt32? {
    flags & Self.scopeValid != 0
      ? UInt32(truncatingIfNeeded: UInt64(littleEndian: tail)) : nil
  }
}

public struct EndpointOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Reuse a local address within the protocol rules the kernel applies.
  public static let reuseAddress = EndpointOptions(rawValue: 1 << 0)
  /// An IPv6 endpoint also accepts IPv4-mapped traffic where the kernel's
  /// network stack admits that form.
  public static let dualStack = EndpointOptions(rawValue: 1 << 1)
}

/// Every EndpointOptions bit defined for wire version 1.
@inline(__always) func validEndpointOptions(_ options: EndpointOptions) -> Bool {
  (options.rawValue
    & ~(EndpointOptions.reuseAddress.rawValue | EndpointOptions.dualStack.rawValue)) == 0
}

public struct SendFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let push = SendFlags(rawValue: 1 << 0)
  public static let more = SendFlags(rawValue: 1 << 1)
  /// On a datagram send, the first buffer of the message is a
  /// `TransmitTime` and is not sent: the packet leaves no earlier than that
  /// instant (Tarwin.md section 21.5; decision LT-024).
  public static let transmitTime = SendFlags(rawValue: 1 << 2)

  /// Whether every flag bit is defined for this wire version. The first two
  /// bits are LibTessera's portable contract; bit two is Tarwin's pacing
  /// extension (LT-024).
  @inline(__always) var hasOnlyWireFlags: Bool {
    (rawValue & ~(Self.push.rawValue | Self.more.rawValue | Self.transmitTime.rawValue)) == 0
  }

  /// Whether a message whose buffer list starts with `first` can be sent
  /// with these flags. A timed message is one packet, so it cannot be
  /// corked, and its first buffer is exactly a `TransmitTime`.
  @inline(__always)
  func admits(first: Buffer) -> Bool {
    guard contains(.transmitTime) else { return true }
    return !contains(.more) && first.length == UInt64(TransmitTime.byteCount)
      && first.address != 0
  }
}

/// The departure time of one datagram: eight bytes, little-endian
/// nanoseconds on the Monotonic clock. Zero, or an instant already past,
/// asks for nothing. The caller keeps the value in place until the send
/// completes and names it with `buffer(_:)` as the message's first buffer,
/// sending with `SendFlags.transmitTime`.
public struct TransmitTime: Sendable {
  private var wire: UInt64
  public static let byteCount = 8
  public init(monotonicNanoseconds: UInt64) { wire = monotonicNanoseconds.littleEndian }
  public var monotonicNanoseconds: UInt64 { UInt64(littleEndian: wire) }
  /// The buffer list entry that names a time held at `time`.
  public static func buffer(_ time: UnsafePointer<TransmitTime>) -> Buffer {
    Buffer(address: UInt64(UInt(bitPattern: time)), length: UInt64(byteCount))
  }
}

public struct ReceiveFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Inspect input without consuming it.
  public static let peek = ReceiveFlags(rawValue: 1 << 0)
  /// Wait for the full vector capacity on a stream, except that orderly
  /// end-of-input releases the short final read.
  public static let waitAll = ReceiveFlags(rawValue: 1 << 1)

  /// Whether every flag bit is defined for this wire version.
  @inline(__always) var hasOnlyWireFlags: Bool {
    rawValue & ~(Self.peek.rawValue | Self.waitAll.rawValue) == 0
  }
}

/// A socket-level option selector of LibTessera.md section 15.2. The raw
/// value is the wire selector; option values are u32 unless the option is a
/// multicast address-plus-interface record or the `bindToInterface` string.
public struct EndpointOption: RawRepresentable, Equatable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Disable TCP small-write coalescing.
  public static let noDelay = EndpointOption(rawValue: 0)
  /// Enable or disable TCP keep-alive probes.
  public static let keepAlive = EndpointOption(rawValue: 1)
  /// Idle time before TCP keep-alive probes begin.
  public static let keepAliveIdle = EndpointOption(rawValue: 2)
  /// Interval between TCP keep-alive probes.
  public static let keepAliveInterval = EndpointOption(rawValue: 3)
  /// Number of unanswered TCP keep-alive probes before failure.
  public static let keepAliveCount = EndpointOption(rawValue: 4)
  /// Receive buffer byte limit.
  public static let receiveBuffer = EndpointOption(rawValue: 5)
  /// Send buffer byte limit.
  public static let sendBuffer = EndpointOption(rawValue: 6)
  /// IPv4 time-to-live.
  public static let ttl = EndpointOption(rawValue: 7)
  /// IPv6 hop limit.
  public static let hopLimit = EndpointOption(rawValue: 8)
  /// Permit IPv4 broadcast sends.
  public static let broadcast = EndpointOption(rawValue: 9)
  /// Join a multicast group; the value is a NetAddress plus interface.
  public static let multicastJoin = EndpointOption(rawValue: 10)
  /// Leave a multicast group; the value is a NetAddress plus interface.
  public static let multicastLeave = EndpointOption(rawValue: 11)
  /// Multicast IPv4 time-to-live.
  public static let multicastTtl = EndpointOption(rawValue: 12)
  /// Loop multicast output back to local receivers.
  public static let multicastLoop = EndpointOption(rawValue: 13)
  /// Close linger policy.
  public static let linger = EndpointOption(rawValue: 14)
  /// Report receive timestamps.
  public static let receiveTimestamps = EndpointOption(rawValue: 15)
  /// TCP user timeout.
  public static let tcpUserTimeout = EndpointOption(rawValue: 16)
  /// IPv4 type-of-service byte.
  public static let typeOfService = EndpointOption(rawValue: 17)
  /// Bind the endpoint to an interface name.
  public static let bindToInterface = EndpointOption(rawValue: 18)
  /// Receive extended network errors.
  public static let receiveErrorQueue = EndpointOption(rawValue: 19)
  /// Enable TCP Fast Open behavior.
  public static let tcpFastOpen = EndpointOption(rawValue: 20)
  /// Restrict an IPv6 endpoint to IPv6 traffic.
  public static let ipV6Only = EndpointOption(rawValue: 21)
  /// The highest selector of wire version 1.
  public static let last: UInt32 = 21

  /// Whether the option joins or leaves a multicast group. Those values are
  /// a 32-byte NetAddress followed by one little-endian interface u32.
  @inline(__always) var isMulticastMembership: Bool {
    self == .multicastJoin || self == .multicastLeave
  }

  /// Whether the option's value is exactly one little-endian u32.
  @inline(__always) var hasU32Value: Bool {
    !isMulticastMembership && self != .bindToInterface
  }
}

public struct EndpointInfo: Sendable {
  public enum State: UInt32, Sendable {
    case unbound, bound, listening, connecting, connected, closed
  }
  public var family, `protocol`, state: UInt32
  public var local, peer: NetAddress
  public var bytesSent, bytesReceived: UInt64
  public static let byteCount = 96
  public static let topic = ObjectType.endpoint.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    family = Wire.u32(b, 0)
    `protocol` = Wire.u32(b, 4)
    state = Wire.u32(b, 8)
    local = b.loadUnaligned(fromByteOffset: 16, as: NetAddress.self)
    peer = b.loadUnaligned(fromByteOffset: 48, as: NetAddress.self)
    bytesSent = Wire.u64(b, 80)
    bytesReceived = Wire.u64(b, 88)
  }

  /// Strictly decode a complete version-1 object record. The endpoint's own
  /// enumerations are closed, its reserved word is zero, and each embedded
  /// address keeps only the defined scope flag and a zero reserved word.
  /// Zeroed addresses remain valid for states in which no address is bound.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard AddressFamily(rawValue: family) != nil,
      NetProtocol(rawValue: `protocol`) != nil,
      EndpointInfo.State(rawValue: state) != nil,
      Wire.u32(b, 12) == 0
    else { return nil }
    for addressOffset in [16, 48] {
      let flags = Wire.u16(b, addressOffset + 6)
      guard AddressFamily(rawValue: Wire.u32(b, addressOffset)) != nil,
        (flags & ~NetAddress.scopeValid) == 0,
        Wire.u32(b, addressOffset + 28) == 0
      else { return nil }
    }
  }
}

/// One message of `sendMany`/`receiveMany`, 56 bytes in wire layout. The
/// kernel writes `transferred` (and, on receive, `address`) per message.
public struct Datagram: Sendable {
  public var buffers: UInt64
  private var countAndFlags: UInt64
  public var address: NetAddress
  private var done: UInt64
  public static let byteCount = 56

  public init(buffers: UnsafeBufferPointer<Buffer>, flags: UInt32 = 0, address: NetAddress) {
    self.buffers = UInt64(UInt(bitPattern: buffers.baseAddress)).littleEndian
    countAndFlags = (UInt64(UInt32(buffers.count)) | UInt64(flags) << 32).littleEndian
    self.address = address
    done = 0
  }
  public var bufferCount: UInt32 {
    UInt32(truncatingIfNeeded: UInt64(littleEndian: countAndFlags))
  }
  public var flags: UInt32 { UInt32(truncatingIfNeeded: UInt64(littleEndian: countAndFlags) >> 32) }
  public var transferred: UInt64 { UInt64(littleEndian: done) }
  /// The first entry of the message's buffer list, nil when it has none.
  var firstBuffer: Buffer? {
    guard bufferCount > 0,
      let list = UnsafePointer<Buffer>(bitPattern: UInt(UInt64(littleEndian: buffers)))
    else { return nil }
    return list.pointee
  }
}

extension SendFlags {
  /// `admits(first:)` for every message of a batch. The flags of the call
  /// apply to each message, so each one starts with its own time. Without
  /// the flag no record is read.
  @inline(__always)
  func admits(each messages: UnsafeBufferPointer<Datagram>) -> Bool {
    guard contains(.transmitTime) else { return true }
    for message in messages {
      guard let first = message.firstBuffer, admits(first: first) else { return false }
    }
    return true
  }
}

extension LibTessera {
  /// The endpoint's fixed version-1 `Object.info` record, typed as
  /// `EndpointInfo`.
  public mutating func endpointInfo(_ endpoint: Handle) throws(TesseraError) -> EndpointInfo {
    try objectRecord(endpoint, topic: EndpointInfo.topic, byteCount: EndpointInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = EndpointInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// Creates an endpoint of `family` and `proto`. Entitlement admission,
  /// protocol support and object quota are the kernel's judgment; unknown
  /// option bits and dual-stack on IPv4 are impossible wire shapes and are
  /// refused before entry.
  public mutating func endpointCreate(
    family: AddressFamily, protocol proto: NetProtocol, options: EndpointOptions = EndpointOptions(rawValue: 0)
  ) throws(TesseraError) -> Handle {
    // Dual-stack is a property of IPv6 endpoints only. Unknown bits can
    // never describe version-1 behavior and are refused before entry.
    guard validEndpointOptions(options), !options.contains(.dualStack) || family == .ipv6 else {
      throw TesseraError(.invalidArgument)
    }
    return Handle(
      raw: try call(
        TarwinCall.endpointCreate, UInt64(family.rawValue), UInt64(proto.rawValue),
        UInt64(options.rawValue)
      ).first)
  }

  /// Binds `endpoint` to `local`. The 32-byte address is copied during this
  /// entry; the caller may reuse it as soon as the method returns.
  public mutating func endpointBind(_ endpoint: Handle, address local: NetAddress)
    throws(TesseraError)
  {
    var copy = local
    let result = withUnsafeBytes(of: &copy) { raw in
      gate.enter(
        number: TarwinCall.endpointBind,
        registers: CallRegisters(endpoint.raw, address(raw.baseAddress)))
    }
    _ = try checked(result)
  }

  /// Makes a bound stream endpoint a listener with at most `backlog`
  /// pending connections, subject to the kernel's exact policy.
  public mutating func endpointListen(_ endpoint: Handle, backlog: UInt32) throws(TesseraError) {
    _ = try call(TarwinCall.endpointListen, endpoint.raw, UInt64(backlog))
  }

  /// Completion kind `Net`: result0 is the accepted Endpoint; `peer`, when
  /// not nil, receives the remote address and must stay valid until then.
  public mutating func endpointAccept(
    _ endpoint: Handle, peer: UnsafeMutablePointer<NetAddress>?, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.endpointAccept, endpoint.raw, address(peer), port.raw, key)
  }

  /// The kernel copies `address` at entry.
  public mutating func endpointConnect(
    _ endpoint: Handle, address remote: NetAddress, port: Handle, key: UInt64
  ) throws(TesseraError) {
    var copy = remote
    let result = withUnsafeBytes(of: &copy) { raw in
      gate.enter(
        number: TarwinCall.endpointConnect,
        registers: CallRegisters(endpoint.raw, address(raw.baseAddress), port.raw, key))
    }
    _ = try checked(result)
  }

  /// result0 = bytes sent. Buffers must stay valid until the completion.
  public mutating func endpointSend(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>, flags: SendFlags = SendFlags(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, flags.hasOnlyWireFlags, flags.admits(first: buffers[0]) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.endpointSend, endpoint.raw, address(buffers.baseAddress), UInt64(buffers.count),
      UInt64(flags.rawValue), port.raw, key)
  }

  /// Receives into the caller-pinned buffer list and completes on `port` at
  /// `key`. result0 is the byte count; zero on a stream means orderly peer
  /// close. Unknown receive flags are refused before the kernel is entered.
  public mutating func endpointReceive(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>, flags: ReceiveFlags = ReceiveFlags(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.endpointReceive, endpoint.raw, address(buffers.baseAddress),
      UInt64(buffers.count), UInt64(flags.rawValue), port.raw, key)
  }

  /// Sends one datagram to `destination`, or the next stream output when
  /// the endpoint protocol admits destination-carrying sends. The address is
  /// copied during entry; buffers remain caller-owned until completion.
  public mutating func endpointSendTo(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>, address destination: NetAddress,
    flags: SendFlags = SendFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, flags.hasOnlyWireFlags, flags.admits(first: buffers[0]) else {
      throw TesseraError(.invalidArgument)
    }
    var copy = destination
    var failure: TesseraError?
    withUnsafeBytes(of: &copy) { raw in
      do throws(TesseraError) {
        _ = try callWide(
          TarwinCall.endpointSendTo, count: 7,
          (
            endpoint.raw, address(buffers.baseAddress), UInt64(buffers.count),
            address(raw.baseAddress), UInt64(flags.rawValue), port.raw, key, 0, 0, 0, 0, 0
          ))
      } catch { failure = error }
    }
    if let failure { throw failure }
  }

  /// Receives one datagram or stream chunk; `source` receives the sender's
  /// address at completion and must remain valid until then. Unknown receive
  /// flags are refused before entry.
  public mutating func endpointReceiveFrom(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    source: UnsafeMutablePointer<NetAddress>, flags: ReceiveFlags = ReceiveFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
    _ = try callWide(
      TarwinCall.endpointReceiveFrom, count: 7,
      (
        endpoint.raw, address(buffers.baseAddress), UInt64(buffers.count), address(source),
        UInt64(flags.rawValue), port.raw, key, 0, 0, 0, 0, 0
      ))
  }

  /// Sends a batch of datagrams in one entry; result0 is the number of
  /// messages completed. The call's flags apply to every message, so timed
  /// batch validation inspects every message's first buffer.
  public mutating func endpointSendMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>, flags: SendFlags = SendFlags(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !messages.isEmpty, flags.hasOnlyWireFlags, flags.admits(each: UnsafeBufferPointer(messages)) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.endpointSendMany, endpoint.raw, address(messages.baseAddress),
      UInt64(messages.count), UInt64(flags.rawValue), port.raw, key)
  }

  /// Receives a batch of datagrams in one entry; result0 is the number of
  /// messages completed. Each message record and every buffer it names stays
  /// valid and mutable until completion.
  public mutating func endpointReceiveMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>,
    flags: ReceiveFlags = ReceiveFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !messages.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.endpointReceiveMany, endpoint.raw, address(messages.baseAddress),
      UInt64(messages.count), UInt64(flags.rawValue), port.raw, key)
  }

  /// Shuts down the read side, write side, or both directions of an
  /// endpoint. Read shutdown is local end-of-stream for readiness purposes.
  public mutating func endpointShutdown(_ endpoint: Handle, how: ShutdownHow)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.endpointShutdown, endpoint.raw, UInt64(how.rawValue))
  }

  /// Sets an endpoint option. Every u32-valued selector has exactly four
  /// bytes; multicast membership has exactly NetAddress plus one interface
  /// u32; an interface name is wire-format UTF-8. Contents that depend on the
  /// machine — whether an address is multicast, whether the interface number
  /// or name exists and whether the endpoint's protocol admits the option —
  /// remain the kernel's judgment.
  public mutating func endpointSetOption(
    _ endpoint: Handle, option: EndpointOption, value: UnsafeRawBufferPointer
  ) throws(TesseraError) {
    guard option.rawValue <= EndpointOption.last else { throw TesseraError(.invalidArgument) }
    if option.hasU32Value {
      guard value.count == 4 else { throw TesseraError(.invalidArgument) }
    } else if option.isMulticastMembership {
      guard value.count == NetAddress.byteCount + 4 else { throw TesseraError(.invalidArgument) }
    } else {
      guard wireValidUTF8(value) else { throw TesseraError(.invalidArgument) }
    }
    _ = try call(
      TarwinCall.endpointSetOption, endpoint.raw, UInt64(option.rawValue),
      address(value.baseAddress), UInt64(value.count))
  }

  /// Reads an endpoint option into caller storage and returns the bytes
  /// written. A short buffer remains the kernel's `bufferTooSmall` result so
  /// the caller can learn the exact wire size.
  public mutating func endpointGetOption(
    _ endpoint: Handle, option: EndpointOption, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard option.rawValue <= EndpointOption.last else { throw TesseraError(.invalidArgument) }
    return Int(
      try call(
        TarwinCall.endpointGetOption, endpoint.raw, UInt64(option.rawValue),
        address(out.baseAddress), UInt64(out.count)
      ).first)
  }
}
