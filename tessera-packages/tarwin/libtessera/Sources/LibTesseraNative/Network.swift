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
  public static let reuseAddress = EndpointOptions(rawValue: 1 << 0)
  public static let dualStack = EndpointOptions(rawValue: 1 << 1)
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
  public static let peek = ReceiveFlags(rawValue: 1 << 0)
  public static let waitAll = ReceiveFlags(rawValue: 1 << 1)
}

/// Option selectors 0 (`NoDelay`) to 21 (`IpV6Only`); see LibTessera.md
/// section 15.4 for each value's type.
public struct EndpointOption: RawRepresentable, Equatable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let noDelay = EndpointOption(rawValue: 0)
  public static let ipV6Only = EndpointOption(rawValue: 21)
  public static let last: UInt32 = 21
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
      EndpointInfo(wire: $0)
    }
  }

  public mutating func endpointCreate(
    family: AddressFamily, protocol proto: NetProtocol, options: EndpointOptions = EndpointOptions(rawValue: 0)
  ) throws(TesseraError) -> Handle {
    // Dual-stack is a property of IPv6 endpoints only.
    guard !options.contains(.dualStack) || family == .ipv6 else {
      throw TesseraError(.invalidArgument)
    }
    return Handle(
      raw: try call(
        TarwinCall.endpointCreate, UInt64(family.rawValue), UInt64(proto.rawValue),
        UInt64(options.rawValue)
      ).first)
  }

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
    guard !buffers.isEmpty, flags.admits(first: buffers[0]) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.endpointSend, endpoint.raw, address(buffers.baseAddress), UInt64(buffers.count),
      UInt64(flags.rawValue), port.raw, key)
  }

  /// result0 = bytes received; 0 on a stream means the peer finished.
  public mutating func endpointReceive(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>, flags: ReceiveFlags = ReceiveFlags(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.endpointReceive, endpoint.raw, address(buffers.baseAddress),
      UInt64(buffers.count), UInt64(flags.rawValue), port.raw, key)
  }

  public mutating func endpointSendTo(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>, address destination: NetAddress,
    flags: SendFlags = SendFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, flags.admits(first: buffers[0]) else {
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

  /// `source` receives the sender's address at completion.
  public mutating func endpointReceiveFrom(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    source: UnsafeMutablePointer<NetAddress>, flags: ReceiveFlags = ReceiveFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try callWide(
      TarwinCall.endpointReceiveFrom, count: 7,
      (
        endpoint.raw, address(buffers.baseAddress), UInt64(buffers.count), address(source),
        UInt64(flags.rawValue), port.raw, key, 0, 0, 0, 0, 0
      ))
  }

  /// Sends a batch of datagrams in one entry; result0 = messages sent.
  public mutating func endpointSendMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>, flags: SendFlags = SendFlags(rawValue: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !messages.isEmpty, flags.admits(each: UnsafeBufferPointer(messages)) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.endpointSendMany, endpoint.raw, address(messages.baseAddress),
      UInt64(messages.count), UInt64(flags.rawValue), port.raw, key)
  }

  public mutating func endpointReceiveMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>,
    flags: ReceiveFlags = ReceiveFlags(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !messages.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.endpointReceiveMany, endpoint.raw, address(messages.baseAddress),
      UInt64(messages.count), UInt64(flags.rawValue), port.raw, key)
  }

  public mutating func endpointShutdown(_ endpoint: Handle, how: ShutdownHow)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.endpointShutdown, endpoint.raw, UInt64(how.rawValue))
  }

  public mutating func endpointSetOption(
    _ endpoint: Handle, option: EndpointOption, value: UnsafeRawBufferPointer
  ) throws(TesseraError) {
    guard option.rawValue <= EndpointOption.last else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.endpointSetOption, endpoint.raw, UInt64(option.rawValue),
      address(value.baseAddress), UInt64(value.count))
  }

  /// Returns the bytes written into `out`.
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
