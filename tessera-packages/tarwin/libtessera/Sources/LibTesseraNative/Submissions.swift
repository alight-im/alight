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
    guard !buffers.isEmpty, flags.hasOnlyWireFlags, flags.admits(first: buffers[0]) else {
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
    guard !buffers.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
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
    guard !buffers.isEmpty, flags.hasOnlyWireFlags, flags.admits(first: buffers[0]) else {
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
    guard !buffers.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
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
    guard !messages.isEmpty, flags.hasOnlyWireFlags,
      flags.admits(each: UnsafeBufferPointer(messages))
    else { throw TesseraError(.invalidArgument) }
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
    guard !messages.isEmpty, flags.hasOnlyWireFlags else { throw TesseraError(.invalidArgument) }
    return try submit(
      call: TarwinCall.endpointReceiveMany, key: key, endpoint.raw,
      address(messages.baseAddress), UInt64(messages.count), UInt64(flags.rawValue))
  }

  // MARK: Namespace operations

  /// `Node.lookup` through the ring; the completion's result0 is the Node
  /// handle. `path` remains valid until that completion.
  @discardableResult
  public mutating func nodeLookup(
    base: Handle, path: UnsafeRawBufferPointer, rights: Rights, key: UInt64
  ) throws(TesseraError) -> Bool {
    try Path.validate(path)
    return try submit(
      call: TarwinCall.nodeLookup, key: key, base.raw, address(path.baseAddress),
      UInt64(path.count), rights.rawValue)
  }

  /// `Node.list` through the ring. `out` remains valid until the completion,
  /// whose result0 is bytes written and result1 the next cursor.
  @discardableResult
  public mutating func nodeList(
    directory: Handle, cursor: UInt64, out: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(
      call: TarwinCall.nodeList, key: key, directory.raw, cursor, address(out.baseAddress),
      UInt64(out.count))
  }

  /// `Node.create` through the ring. `name` and `tail` remain valid until
  /// the completion; the first two tail words carry the create options and
  /// requested rights, the operands that do not fit the record.
  @discardableResult
  public mutating func nodeCreate(
    directory: Handle, name: UnsafeRawBufferPointer, kind: CreateKind,
    options: CreateOptions = CreateOptions(rawValue: 0), rights: Rights,
    tail: UnsafeMutableBufferPointer<UInt64>, key: UInt64
  ) throws(TesseraError) -> Bool {
    try Path.validate(name, singleComponent: true)
    guard tail.count >= 2, let base = tail.baseAddress, UInt(bitPattern: base) & 7 == 0 else {
      throw TesseraError(.invalidArgument)
    }
    base[0] = UInt64(options.rawValue).littleEndian
    base[1] = rights.rawValue.littleEndian
    return try submit(
      call: TarwinCall.nodeCreate, key: key, directory.raw, address(name.baseAddress),
      UInt64(name.count), UInt64(kind.rawValue), tail: UnsafePointer(base))
  }

  /// `Node.delete` through the ring. `name` remains valid until the
  /// completion.
  @discardableResult
  public mutating func nodeDelete(
    directory: Handle, name: UnsafeRawBufferPointer,
    options: DeleteOptions = DeleteOptions(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    try Path.validate(name, singleComponent: true)
    return try submit(
      call: TarwinCall.nodeDelete, key: key, directory.raw, address(name.baseAddress),
      UInt64(name.count), UInt64(options.rawValue))
  }

  /// `Node.rename` through the ring. Both names and `tail` remain valid
  /// until the completion; the tail carries destination-name address,
  /// destination-name length and options in that order.
  @discardableResult
  public mutating func nodeRename(
    fromDirectory: Handle, fromName: UnsafeRawBufferPointer, toDirectory: Handle,
    toName: UnsafeRawBufferPointer, options: RenameOptions = RenameOptions(rawValue: 0),
    tail: UnsafeMutableBufferPointer<UInt64>, key: UInt64
  ) throws(TesseraError) -> Bool {
    try Path.validate(fromName, singleComponent: true)
    try Path.validate(toName, singleComponent: true)
    guard options != RenameOptions.replace.union(.exchange) else {
      throw TesseraError(.invalidArgument)
    }
    guard tail.count >= 3, let base = tail.baseAddress, UInt(bitPattern: base) & 7 == 0 else {
      throw TesseraError(.invalidArgument)
    }
    base[0] = address(toName.baseAddress).littleEndian
    base[1] = UInt64(toName.count).littleEndian
    base[2] = UInt64(options.rawValue).littleEndian
    return try submit(
      call: TarwinCall.nodeRename, key: key, fromDirectory.raw, address(fromName.baseAddress),
      UInt64(fromName.count), toDirectory.raw, tail: UnsafePointer(base))
  }

  /// `Node.info` through the ring. `out` must be large enough before the
  /// record is written and remains valid until the completion.
  @discardableResult
  public mutating func nodeInfo(
    _ node: Handle, out: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard out.count >= NodeInfo.byteCount else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(NodeInfo.byteCount))
    }
    return try submit(
      call: TarwinCall.nodeInfo, key: key, node.raw, address(out.baseAddress), UInt64(out.count))
  }

  /// `Node.setAttributes` through the ring. The canonical attribute record
  /// is encoded into `storage` immediately before publication; that storage
  /// remains valid and unchanged until the completion.
  @discardableResult
  public mutating func nodeSetAttributes(
    _ node: Handle, attributes: NodeAttributes, storage: UnsafeMutableRawBufferPointer,
    key: UInt64
  ) throws(TesseraError) -> Bool {
    guard storage.count >= NodeAttributes.byteCount, let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { throw TesseraError(.invalidArgument) }
    Wire.put(attributes.mask, storage, 0)
    Wire.put(attributes.attributes, storage, 4)
    Wire.put(attributes.modified, storage, 8)
    Wire.put(attributes.accessed, storage, 16)
    return try submit(call: TarwinCall.nodeSetAttributes, key: key, node.raw, address(base))
  }

  /// `Node.displayPath` through the ring. `out` remains valid until the
  /// completion; the answer is display text, never input to `nodeLookup`.
  @discardableResult
  public mutating func nodeDisplayPath(
    _ node: Handle, out: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(
      call: TarwinCall.nodeDisplayPath, key: key, node.raw, address(out.baseAddress),
      UInt64(out.count))
  }

  /// `sharedContainerOpen` through the ring. `id` remains valid until the
  /// completion, whose result0 is the container root Node.
  @discardableResult
  public mutating func sharedContainerOpen(
    id: UnsafeRawBufferPointer, rights: Rights, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard !id.isEmpty else { throw TesseraError(.invalidArgument) }
    guard id.count <= Path.maximumBytes else { throw TesseraError(.nameTooLong) }
    return try submit(
      call: TarwinCall.sharedContainerOpen, key: key, address(id.baseAddress), UInt64(id.count),
      rights.rawValue)
  }

  // MARK: File operations

  /// `File.open` through the ring; the completion carries the new File
  /// handle in result0. As with the system call, access is the namespace
  /// server's and kernel's judgment rather than a local lookup.
  @discardableResult
  public mutating func fileOpen(_ node: Handle, mode: OpenMode, key: UInt64)
    throws(TesseraError) -> Bool
  {
    guard !mode.intersection(OpenMode.read.union(.write).union(.append)).isEmpty else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(call: TarwinCall.fileOpen, key: key, node.raw, UInt64(mode.rawValue))
  }

  /// `fileReadMemory` through the ring; result0 = bytes read. The memory
  /// object is the destination directly: no scatter list or caller-buffer
  /// copy is involved.
  @discardableResult
  public mutating func fileReadMemory(
    _ file: Handle, offset: UInt64, memory: Handle, memoryOffset: UInt64, length: UInt64,
    key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.fileReadMemory, key: key, file.raw, offset, memory.raw, memoryOffset, length)
  }

  /// `fileWriteMemory` through the ring; result0 = bytes written.
  @discardableResult
  public mutating func fileWriteMemory(
    _ file: Handle, offset: UInt64, memory: Handle, memoryOffset: UInt64, length: UInt64,
    key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.fileWriteMemory, key: key, file.raw, offset, memory.raw, memoryOffset, length)
  }

  /// `File.resize` through the ring.
  @discardableResult
  public mutating func fileResize(_ file: Handle, size: UInt64, key: UInt64)
    throws(TesseraError) -> Bool
  {
    try submit(call: TarwinCall.fileResize, key: key, file.raw, size)
  }

  /// `File.allocate` through the ring. Punching and zeroing one range are
  /// mutually exclusive operations, so that spelling never reaches the ring.
  @discardableResult
  public mutating func fileAllocate(
    _ file: Handle, offset: UInt64, length: UInt64,
    options: AllocateOptions = AllocateOptions(rawValue: 0), key: UInt64
  ) throws(TesseraError) -> Bool {
    guard options != AllocateOptions.punchHole.union(.zeroRange), length != 0 else {
      throw TesseraError(.invalidArgument)
    }
    return try submit(
      call: TarwinCall.fileAllocate, key: key, file.raw, offset, length,
      UInt64(options.rawValue))
  }

  /// `File.clone` through the ring. The destination and source handles are
  /// distinct by the call's contract; equality is refused before a record is
  /// written.
  @discardableResult
  public mutating func fileClone(_ file: Handle, source: Handle, key: UInt64)
    throws(TesseraError) -> Bool
  {
    guard file != source else { throw TesseraError(.invalidArgument) }
    return try submit(call: TarwinCall.fileClone, key: key, file.raw, source.raw)
  }

  /// `File.lock` through the ring. The operation completes when the lock is
  /// granted, exactly as the system call's completion does.
  @discardableResult
  public mutating func fileLock(
    _ file: Handle, offset: UInt64, length: UInt64, mode: LockMode, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(
      call: TarwinCall.fileLock, key: key, file.raw, offset, length, UInt64(mode.rawValue))
  }

  // MARK: Device and stream operations

  /// `Device.list` through the ring; result0 is the byte count written to
  /// `out`. `out` stays valid until the completion and is decoded with
  /// `DeviceInfoList` only after that completion.
  @discardableResult
  public mutating func deviceList(
    _ deviceClass: DeviceClass, out: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    try submit(
      call: TarwinCall.deviceList, key: key, UInt64(deviceClass.rawValue),
      address(out.baseAddress), UInt64(out.count))
  }

  /// `Stream.open` through the ring; result0 is the stream handle. The
  /// canonical descriptor is encoded into `storage` immediately before
  /// publication; that storage remains valid and unchanged until completion.
  /// The geometry rules are exactly those of the system-call form: two to
  /// 32 slots, no unknown flags, and zero size means computed from format.
  @discardableResult
  public mutating func streamOpen(
    _ descriptor: StreamDescriptor, storage: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    try descriptor.validateRequestShape()
    guard storage.count >= StreamDescriptor.byteCount, let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { throw TesseraError(.invalidArgument) }
    descriptor.encode(into: storage)
    return try submit(call: TarwinCall.streamOpen, key: key, address(base))
  }

  /// `Stream.enqueue` through the ring. The canonical packet is encoded
  /// into `storage` immediately before publication; that storage remains
  /// valid and unchanged until the completion.
  @discardableResult
  public mutating func streamEnqueue(
    _ stream: Handle, index: UInt32, packet: StreamPacket,
    storage: UnsafeMutableRawBufferPointer, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard storage.count >= StreamPacket.byteCount, let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0, packet.hasValidFlags
    else { throw TesseraError(.invalidArgument) }
    Wire.put(packet.timestamp, storage, 0)
    Wire.put(packet.length, storage, 8)
    Wire.put(packet.flags.rawValue, storage, 12)
    Wire.put(packet.sequence, storage, 16)
    return try submit(
      call: TarwinCall.streamEnqueue, key: key, stream.raw, UInt64(index), address(base))
  }

  /// `Stream.start` through the ring.
  @discardableResult
  public mutating func streamStart(_ stream: Handle, key: UInt64) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.streamStart, key: key, stream.raw)
  }

  /// `Stream.stop` through the ring.
  @discardableResult
  public mutating func streamStop(_ stream: Handle, key: UInt64) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.streamStop, key: key, stream.raw)
  }

  /// `Stream.flush` through the ring. Pending enqueues complete `Cancelled`
  /// in their original submission order.
  @discardableResult
  public mutating func streamFlush(_ stream: Handle, key: UInt64) throws(TesseraError) -> Bool {
    try submit(call: TarwinCall.streamFlush, key: key, stream.raw)
  }

  /// `Stream.reconfigure` through the ring. `storage` follows the same
  /// caller-owned lifetime rule as in `streamOpen`; the kernel decides
  /// whether the requested shape may replace the live one.
  @discardableResult
  public mutating func streamReconfigure(
    _ stream: Handle, descriptor: StreamDescriptor, storage: UnsafeMutableRawBufferPointer,
    key: UInt64
  ) throws(TesseraError) -> Bool {
    try descriptor.validateRequestShape()
    guard storage.count >= StreamDescriptor.byteCount, let base = storage.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { throw TesseraError(.invalidArgument) }
    descriptor.encode(into: storage)
    return try submit(
      call: TarwinCall.streamReconfigure, key: key, stream.raw, address(base))
  }

  /// `Stream.control` through the ring. `input` and `out` stay valid until
  /// the completion. Because the operation has six operands after the port
  /// and key are removed, `tail` receives the output address and byte count
  /// in its first two words; those words must remain valid and unchanged
  /// until the completion, as Appendix A.3 requires of an argument tail.
  @discardableResult
  public mutating func streamControl(
    _ stream: Handle, request: UInt32, in input: UnsafeRawBufferPointer,
    out: UnsafeMutableRawBufferPointer, tail: UnsafeMutableBufferPointer<UInt64>, key: UInt64
  ) throws(TesseraError) -> Bool {
    guard tail.count >= 2, let base = tail.baseAddress, UInt(bitPattern: base) & 7 == 0 else {
      throw TesseraError(.invalidArgument)
    }
    base[0] = address(out.baseAddress).littleEndian
    base[1] = UInt64(out.count).littleEndian
    return try submit(
      call: TarwinCall.streamControl, key: key, stream.raw, UInt64(request),
      address(input.baseAddress), UInt64(input.count), tail: UnsafePointer(base))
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
