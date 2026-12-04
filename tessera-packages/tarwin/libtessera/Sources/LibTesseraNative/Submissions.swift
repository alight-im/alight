import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC

// Tarwin.md section 10.5 rule 2: LibTessera writes operations (I/O, timers,
// waits, channel operations) to the submission ring of a ring-backed port.
// Nothing here enters the kernel: an operation is a 64-byte record in memory
// shared with it, consumed when a thread next enters the port (`portEnter`,
// or `portWait` on an empty completion ring). Every operation completes on
// the ring's own port with the key it was submitted with, exactly as the
// system call of the same name does.

/// The 64-byte parameter block of a ring `Channel.call`: the request and
/// response buffers and handle lists. It is read when the kernel consumes
/// the operation, so it and everything it names must stay valid until the
/// completion is dequeued.
public struct ChannelCallBlock: Sendable {
  public var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  public static let byteCount = 64

  public init(
    request: UnsafeMutableRawBufferPointer,
    requestHandles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0),
    response: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(
      start: nil, count: 0)
  ) {
    words = (
      address(request.baseAddress).littleEndian, UInt64(request.count).littleEndian,
      address(requestHandles.baseAddress).littleEndian,
      UInt64(requestHandles.count).littleEndian,
      address(response.baseAddress).littleEndian, UInt64(response.count).littleEndian,
      address(responseHandles.baseAddress).littleEndian,
      UInt64(responseHandles.count).littleEndian
    )
  }
  var requestAddress: UInt64 { UInt64(littleEndian: words.0) }
  var requestBytes: UInt64 { UInt64(littleEndian: words.1) }
  var requestHandleCount: UInt64 { UInt64(littleEndian: words.3) }
}

/// The process's end of a port's submission ring. Attach once to a new
/// mapping; one writer owns the cursor, so callers on several threads
/// serialize around it.
public struct SubmissionRing: ~Copyable {
  private var writer: RingEndpoint

  /// `words` is the ring region of the port's Memory object as mapped by
  /// the process (`PortRingDescriptor`), before anything was written to it.
  public init?(fresh words: UnsafeBufferPointer<Atomic<UInt32>>) {
    guard let writer = RingEndpoint(fresh: words, completion: false, producer: true) else {
      return nil
    }
    self.writer = writer
  }

  /// Queues one record. Every submission returns true when the kernel's
  /// reader has declared itself idle (Appendix A.4): nothing takes the record
  /// until a thread enters the port (`portFlush`, or a wait on it). False
  /// means the reader is polling or is in a turn that will reach the record.
  /// `shouldWait` means the ring is full: enter the port and submit again.
  private mutating func push(_ frame: PortSubmissionFrame) throws(TesseraError) -> Bool {
    switch writer.push(frame.record()) {
    case .transferred(let notify): return notify
    case .wait: throw TesseraError(.shouldWait)
    case .exhausted: throw TesseraError(.tooManyHandles)
    case .invalidPeer, .wrongSide: throw TesseraError(.badState)
    }
  }

  // MARK: Waits and timers

  /// `Object.waitAsync` through the ring; completion kind `Signal`.
  @discardableResult
  public mutating func objectWaitAsync(
    _ handle: Handle, signals: Signals, options: WaitOptions, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !signals.isEmpty, handle.raw != 0 else { throw TesseraError(.invalidArgument) }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.signalWait.rawValue, object: handle.raw,
        deadline: 0, argument0: UInt64(signals.rawValue), argument1: UInt64(options.rawValue)))
  }

  /// `Timer.set` through the ring; completion kind `Timer`.
  @discardableResult
  public mutating func timerSet(
    _ timer: Handle, deadline: UInt64, slack: UInt64 = 0,
    options: TimerOptions = TimerOptions(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard timer.raw != 0 else { throw TesseraError(.invalidArgument) }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.timerSet.rawValue, object: timer.raw, deadline: 0,
        argument0: deadline, argument1: slack, argument3: UInt64(options.rawValue)))
  }

  /// `Timer.setPeriodic` through the ring.
  @discardableResult
  public mutating func timerSetPeriodic(
    _ timer: Handle, first: UInt64, period: UInt64, slack: UInt64 = 0,
    options: TimerOptions = TimerOptions(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard timer.raw != 0, period != 0 else { throw TesseraError(.invalidArgument) }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.timerSetPeriodic.rawValue, object: timer.raw,
        deadline: 0, argument0: first, argument1: slack, argument2: period,
        argument3: UInt64(options.rawValue)))
  }

  // MARK: Channel operations

  /// Sends one message; completes with kind `Io`, result0 = bytes and
  /// result1 = handles. The buffers stay valid until the completion.
  @discardableResult
  public mutating func channelWrite(
    _ channel: Handle, bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard channel.raw != 0 else { throw TesseraError(.invalidArgument) }
    guard bytes.count <= MessageEncoder.maximumBytes, handles.count <= MessageEncoder.maximumHandles
    else { throw TesseraError(.outOfRange) }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.channelWrite.rawValue, object: channel.raw,
        deadline: 0, argument0: address(bytes.baseAddress), argument1: UInt64(bytes.count),
        argument2: address(handles.baseAddress), argument3: UInt64(handles.count)))
  }

  /// Receives one message; completes with kind `Io`, result0 = bytes and
  /// result1 = handles, or `bufferTooSmall` with what the message needs.
  @discardableResult
  public mutating func channelRead(
    _ channel: Handle, bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(start: nil, count: 0),
    key: UInt64
  ) throws(TesseraError) -> Bool {
    guard channel.raw != 0, UInt64(bytes.count) <= UInt64(UInt32.max),
      UInt64(handles.count) <= UInt64(UInt32.max)
    else {
      throw TesseraError(.invalidArgument)
    }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.channelRead.rawValue, object: channel.raw,
        deadline: 0, argument0: address(bytes.baseAddress), argument1: UInt64(bytes.count),
        argument2: address(handles.baseAddress), argument3: UInt64(handles.count)))
  }

  /// `Channel.call` through the ring; completion kind `Service`. A fresh
  /// transaction identifier is written into the request and returned.
  public mutating func channelCall(
    _ channel: Handle, block: UnsafePointer<ChannelCallBlock>, deadline: UInt64, key: UInt64,
    transactions: borrowing TransactionIds
  ) throws(TesseraError) -> (transaction: UInt64, notify: Bool) {
    let parameters = block.pointee
    guard channel.raw != 0, parameters.requestBytes >= UInt64(MessageHeader.byteCount),
      let request = UnsafeMutableRawPointer(bitPattern: UInt(parameters.requestAddress))
    else { throw TesseraError(.invalidArgument) }
    guard parameters.requestBytes <= UInt64(MessageEncoder.maximumBytes),
      parameters.requestHandleCount <= UInt64(MessageEncoder.maximumHandles)
    else { throw TesseraError(.outOfRange) }
    let id = transactions.take()
    request.storeBytes(of: id.littleEndian, as: UInt64.self)
    let notify = try push(
      PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.channelCall.rawValue, object: channel.raw,
        deadline: deadline, argument0: address(block),
        argument1: UInt64(ChannelCallBlock.byteCount)))
    return (id, notify)
  }

  // MARK: Every other asynchronous call

  /// An asynchronous system call by its number, with its operands in order
  /// and without the trailing port and key, which the ring and `key` are.
  /// Up to five operands. `deadline` is the call's timeout where it has
  /// one. Memory an operand names stays valid until the completion.
  @discardableResult
  public mutating func submit(
    call number: UInt64, key: UInt64, deadline: UInt64 = 0, _ a: UInt64 = 0, _ b: UInt64 = 0,
    _ c: UInt64 = 0, _ d: UInt64 = 0, _ e: UInt64 = 0
  ) throws(TesseraError) -> Bool {
    guard let opcode = PortCallSubmission.opcode(call: number) else {
      throw TesseraError(.invalidArgument)
    }
    return try push(
      PortSubmissionFrame(
        key: key, opcode: opcode, object: a, deadline: deadline, argument0: b, argument1: c,
        argument2: d, argument3: e))
  }

  /// A call with more than five operands: the first four, and the rest as
  /// 8-byte slots in `tail` (Appendix A.3), which stays valid until the
  /// completion.
  @discardableResult
  public mutating func submit(
    call number: UInt64, key: UInt64, deadline: UInt64 = 0, _ a: UInt64, _ b: UInt64,
    _ c: UInt64, _ d: UInt64, tail: UnsafePointer<UInt64>
  ) throws(TesseraError) -> Bool {
    guard UInt(bitPattern: tail) & 7 == 0 else { throw TesseraError(.invalidArgument) }
    return try submit(call: number, key: key, deadline: deadline, a, b, c, d, address(tail))
  }

  /// `fileReadAt` through the ring; result0 = bytes read.
  @discardableResult
  public mutating func fileReadAt(
    _ file: Handle, offset: UInt64, buffers: UnsafeBufferPointer<Buffer>, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty, buffers.count <= Int(UInt32.max) else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.fileRead, key: key, file.raw, offset, address(buffers.baseAddress),
      UInt64(buffers.count))
  }

  /// `fileWriteAt` through the ring; result0 = bytes written.
  @discardableResult
  public mutating func fileWriteAt(
    _ file: Handle, offset: UInt64, buffers: UnsafeBufferPointer<Buffer>, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty, buffers.count <= Int(UInt32.max) else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.fileWrite, key: key, file.raw, offset, address(buffers.baseAddress),
      UInt64(buffers.count))
  }

  /// `File.sync` through the ring.
  @discardableResult
  public mutating func fileSync(_ file: Handle, options: SyncOptions, key: UInt64)
    throws(TesseraError) -> Bool
  {
    try submit(call: TarwinCall.fileSync, key: key, file.raw, UInt64(options.rawValue))
  }

  /// `Endpoint.send` through the ring; result0 = bytes sent.
  @discardableResult
  public mutating func endpointSend(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    flags: SendFlags = SendFlags(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty, flags.admits(first: buffers[0]) else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.endpointSend, key: key, endpoint.raw, address(buffers.baseAddress),
      UInt64(buffers.count), UInt64(flags.rawValue))
  }

  /// `Endpoint.receive` through the ring; result0 = bytes received.
  @discardableResult
  public mutating func endpointReceive(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    flags: ReceiveFlags = ReceiveFlags(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty else { throw TesseraError(.invalidArgument) }
    return try submit(
      call: TarwinCall.endpointReceive, key: key, endpoint.raw, address(buffers.baseAddress),
      UInt64(buffers.count), UInt64(flags.rawValue))
  }

  /// `Endpoint.accept` through the ring; result0 = the accepted endpoint.
  @discardableResult
  public mutating func endpointAccept(
    _ endpoint: Handle, peer: UnsafeMutablePointer<NetAddress>?, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.endpointAccept, key: key, endpoint.raw, address(peer))
  }

  /// `Endpoint.connect` through the ring. The kernel reads `remote` when it
  /// carries the operation out, not when the record is written, so it stays
  /// valid and unchanged until the completion.
  @discardableResult
  public mutating func endpointConnect(
    _ endpoint: Handle, address remote: UnsafePointer<NetAddress>, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.endpointConnect, key: key, endpoint.raw, address(remote))
  }

  /// `Endpoint.sendTo` through the ring; result0 = bytes sent. `destination`
  /// stays valid and unchanged until the completion, like the buffers.
  @discardableResult
  public mutating func endpointSendTo(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    address destination: UnsafePointer<NetAddress>, flags: SendFlags = SendFlags(rawValue: 0),
    key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty, flags.admits(first: buffers[0]) else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.endpointSendTo, key: key, endpoint.raw, address(buffers.baseAddress),
      UInt64(buffers.count), address(destination), UInt64(flags.rawValue))
  }

  /// `Endpoint.receiveFrom` through the ring; result0 = bytes received, and
  /// `source` holds the sender's address at the completion.
  @discardableResult
  public mutating func endpointReceiveFrom(
    _ endpoint: Handle, buffers: UnsafeBufferPointer<Buffer>,
    source: UnsafeMutablePointer<NetAddress>, flags: ReceiveFlags = ReceiveFlags(rawValue: 0),
    key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !buffers.isEmpty else { throw TesseraError(.invalidArgument) }
    return try submit(
      call: TarwinCall.endpointReceiveFrom, key: key, endpoint.raw,
      address(buffers.baseAddress), UInt64(buffers.count), address(source),
      UInt64(flags.rawValue))
  }

  /// `Endpoint.sendMany` through the ring; result0 = messages sent.
  @discardableResult
  public mutating func endpointSendMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>,
    flags: SendFlags = SendFlags(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !messages.isEmpty, flags.admits(each: UnsafeBufferPointer(messages)) else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.endpointSendMany, key: key, endpoint.raw, address(messages.baseAddress),
      UInt64(messages.count), UInt64(flags.rawValue))
  }

  /// `Endpoint.receiveMany` through the ring; result0 = messages received.
  @discardableResult
  public mutating func endpointReceiveMany(
    _ endpoint: Handle, messages: UnsafeMutableBufferPointer<Datagram>,
    flags: ReceiveFlags = ReceiveFlags(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !messages.isEmpty else { throw TesseraError(.invalidArgument) }
    return try submit(
      call: TarwinCall.endpointReceiveMany, key: key, endpoint.raw,
      address(messages.baseAddress), UInt64(messages.count), UInt64(flags.rawValue))
  }
}

extension LibTessera {
  /// Has the kernel consume the port's submission ring now, without
  /// sleeping. Use it after a submission asked for a notification, or to
  /// make room in a full ring.
  public mutating func portFlush(_ port: Handle) throws(TesseraError) {
    do throws(TesseraError) {
      try portEnter(port, deadline: Deadline.poll)
    } catch {
      // No completion was ready: the submissions were taken all the same.
      guard error.code == .timeout else { throw error }
    }
  }
}
