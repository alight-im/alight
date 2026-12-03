import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import Testing

// Section 31 row "Channels and IPC" against the kernel's own channel: the
// pair, its two queues, the handle table and the write, read and peek
// handlers are the kernel's (`TarwinIPCChannels`, `TarwinChannelCalls`),
// reached through the entry dispatcher. The test supplies what the memory
// manager supplies: the process's memory, which is the test's own.

/// One process holding both ends of one kernel channel.
final class ChannelKernel: ChannelNamespace {
  static let messages = 4
  let koids = KoidSource()
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2 * messages)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 << 16, alignment: 4096)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 2 * messages * 64)
  var pair: ChannelPair
  var table: HandleTable
  /// Names the kernel took out of the table.
  var removed: [UInt64] = []

  init() {
    for index in 0..<3 {
      (heads + index).initialize(
        to: ObjectHeader(
          source: koids, ownerJob: 1, kind: index == 2 ? TarwinKind.port : TarwinKind.channel,
          maximumRights: 15)!)
    }
    lengths.initialize(repeating: ChannelSize())
    table = HandleTable(storage: cells, salt: 9)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      let first = index * Self.messages
      return ChannelQueue(
        lengths: .init(rebasing: lengths[first..<first + Self.messages]),
        bytes: .init(rebasing: payload[(index << 16)..<((index + 1) << 16)]),
        grants: .init(start: grants.baseAddress! + first * 64, count: Self.messages * 64))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    heads.deinitialize(count: 3)
    heads.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
  }

  /// A handle to end A (0), end B (1) or the port (2).
  func handle(_ object: Int, _ rights: Rights) -> Handle {
    guard case .installed(let name) = table.install(.init(heads + object), rights: rights.rawValue)
    else {
      Issue.record("the handle table is full")
      return .invalid
    }
    return Handle(raw: name)
  }

  /// Which object `handle` names in the kernel's table, and with what rights.
  func resolve(_ handle: Handle) -> (object: Int, rights: Rights)? {
    guard case .found(let grant) = table.reader.pinWithinEpoch(handle.raw, kind: 0, need: 0)
    else { return nil }
    let header = grant.header
    let rights = grant.rights
    grant.drop { _ in }
    for index in 0..<3 where header == UnsafePointer(heads + index) {
      return (index, Rights(rawValue: rights))
    }
    return nil
  }

  func closePeer(_ end: ChannelEnd) { pair.close(end, retire: { _ in }, notify: { _ in }) }

  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    body(&pair, &table) { _ in }
  }

  func tessera(isa: CallISA) -> LibTessera<ChannelGate> {
    LibTessera(gate: ChannelGate(kernel: self, isa: isa))
  }

  static let userRange: Range<UInt64> = 4096..<(1 << 47)

  /// The process's memory is the test's own: an address is a host address.
  struct Memory: ChannelUserInput, ChannelUserOutput {
    var userRange: Range<UInt64> { ChannelKernel.userRange }

    func withCaptured(
      names: Range<UInt64>, bytes: Range<UInt64>?,
      _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
    ) -> CallResult? {
      // Kernel copies: the sender's buffers are never aliased.
      var handles = [UInt64](repeating: 0, count: names.count / 8)
      if !names.isEmpty {
        let from = UnsafePointer<UInt64>(bitPattern: UInt(names.lowerBound))!
        for index in handles.indices { handles[index] = from[index] }
      }
      return handles.withUnsafeBufferPointer { handles in
        guard let bytes else { return body(handles, nil) }
        let data = [UInt8](
          UnsafeRawBufferPointer(
            start: UnsafeRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count))
        return data.withUnsafeBytes { body(handles, $0) }
      }
    }

    func withWritable(
      bytes: Range<UInt64>, names: Range<UInt64>,
      _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
    ) -> CallResult? {
      body(
        UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count),
        UnsafeMutableBufferPointer(
          start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(names.lowerBound)),
          count: names.count / 8))
    }
  }

  struct Lifecycle: HandleRetirement {
    let kernel: ChannelKernel
    func retire(_ header: UnsafePointer<ObjectHeader>) {}
    func invalidate(_ name: UInt64) { kernel.removed.append(name) }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  }
}

/// The trap: the entry dispatcher in front of the kernel's channel handlers.
struct ChannelGate: NativeGate {
  let kernel: ChannelKernel
  let isa: CallISA

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var provider = CallProviderRouter(
      first: ChannelReceiveCalls(space: kernel, memory: ChannelKernel.Memory()),
      second: ChannelWriteCalls(
        space: kernel, memory: ChannelKernel.Memory(),
        lifecycle: ChannelKernel.Lifecycle(kernel: kernel),
        transfers: ChannelWriteNoPageTransfers()))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: ChannelKernel.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }

private func failure<T>(
  _ body: () throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) -> TesseraError? {
  do {
    _ = try body()
  } catch let error as TesseraError {
    return error
  } catch {
    Issue.record("not a Tessera error: \(error)", sourceLocation: sourceLocation)
  }
  return nil
}

@Test func aWireMessageCrossesTheKernelChannelWithItsHandle() throws {
  for isa in everyISA {
    let kernel = ChannelKernel()
    var tessera = kernel.tessera(isa: isa)
    let sender = kernel.handle(0, [.read, .write])
    let receiver = kernel.handle(1, [.read, .write])
    let gift = kernel.handle(2, [.transfer, .read])

    var storage = [UInt8](repeating: 0xEE, count: 96)
    var moved = [Handle](repeating: .invalid, count: 2)
    let header = MessageHeader(transactionId: 77, ordinal: 0x1234_5678_9ABC, version: 3)
    let length = try storage.withUnsafeMutableBytes { raw in
      try moved.withUnsafeMutableBufferPointer { handles in
        var encoder = MessageEncoder(bytes: raw, handles: handles, header: header)
        encoder.put(UInt32(7))
        encoder.put(handle: gift)
        encoder.put(UInt64(0xFEED_F00D))
        let length = try encoder.finish()
        #expect(encoder.handleCount == 1)
        return length
      }
    }

    // Nothing queued yet.
    #expect(failure { try tessera.channelPeek(receiver) }?.code == .shouldWait)
    try storage.withUnsafeBytes { raw in
      try moved.withUnsafeBufferPointer { handles in
        try tessera.channelWrite(
          sender, bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]),
          handles: UnsafeBufferPointer(rebasing: handles[..<1]))
      }
    }
    // The handle was moved out of the sender's table.
    #expect(kernel.removed == [gift.raw])
    #expect(kernel.resolve(gift) == nil)

    let size = try tessera.channelPeek(receiver)
    #expect(size.bytes == length && size.handles == 1)

    var incoming = [UInt8](repeating: 0, count: 128)
    var arrived = [Handle](repeating: .invalid, count: 4)
    // Too small for the bytes: the message stays, and the error says how
    // many bytes it needs.
    let short = incoming.withUnsafeMutableBytes { raw in
      arrived.withUnsafeMutableBufferPointer { handles in
        failure {
          try tessera.channelRead(
            receiver, bytes: UnsafeMutableRawBufferPointer(rebasing: raw[..<8]), handles: handles)
        }
      }
    }
    #expect(short?.code == .bufferTooSmall && short?.detail == UInt64(length))
    // Too small for the handles: likewise nothing is dequeued or installed.
    let noRoom = incoming.withUnsafeMutableBytes { raw in
      failure { try tessera.channelRead(receiver, bytes: raw) }
    }
    #expect(noRoom?.code == .bufferTooSmall)
    #expect(try tessera.channelPeek(receiver) == size)

    let got = try incoming.withUnsafeMutableBytes { raw in
      try arrived.withUnsafeMutableBufferPointer { handles in
        try tessera.channelRead(receiver, bytes: raw, handles: handles)
      }
    }
    #expect(got.bytes == length && got.handles == 1)
    try incoming.withUnsafeBytes { raw in
      try arrived.withUnsafeBufferPointer { handles in
        var decoder = try MessageDecoder(
          bytes: UnsafeRawBufferPointer(rebasing: raw[..<got.bytes]),
          handles: UnsafeBufferPointer(rebasing: handles[..<got.handles]))
        #expect(decoder.header == header)
        #expect(try decoder.get(UInt32.self) == 7)
        #expect(try decoder.get(UInt32.self) == 0)
        #expect(try decoder.get(UInt64.self) == 0xFEED_F00D)
        #expect(decoder.remaining == 0)
      }
    }
    // The receiver holds the same object with the rights that were sent.
    let received = kernel.resolve(arrived[0])
    #expect(received?.object == 2 && received?.rights == [.transfer, .read])

    #expect(failure { try tessera.channelPeek(receiver) }?.code == .shouldWait)
  }
}

@Test func theKernelChannelKeepsOrderAndPushesBack() throws {
  for isa in everyISA {
    let kernel = ChannelKernel()
    var tessera = kernel.tessera(isa: isa)
    let sender = kernel.handle(0, .write)
    let receiver = kernel.handle(1, .read)

    // Fill the queue; the next write is refused, not dropped or blocked.
    var sent = 0
    while true {
      var word = UInt64(sent)
      let error = withUnsafeBytes(of: &word) { raw in
        failure { try tessera.channelWrite(sender, bytes: raw) }
      }
      if let error {
        #expect(error.code == .shouldWait)
        break
      }
      sent += 1
      guard sent < 100_000 else {
        Issue.record("the channel never pushed back")
        break
      }
    }
    #expect(sent > 1)
    // First in, first out; each read frees room for one more write.
    for expected in 0..<sent {
      var word: UInt64 = .max
      let got = try withUnsafeMutableBytes(of: &word) { try tessera.channelRead(receiver, bytes: $0) }
      #expect(got.bytes == 8 && got.handles == 0 && word == UInt64(expected))
    }
    var word: UInt64 = 5
    try withUnsafeBytes(of: &word) { try tessera.channelWrite(sender, bytes: $0) }
    #expect(try tessera.channelPeek(receiver).bytes == 8)
  }
}

@Test func theKernelHoldsChannelCallsToTheHandlesRights() throws {
  for isa in everyISA {
    let kernel = ChannelKernel()
    var tessera = kernel.tessera(isa: isa)
    let writeOnly = kernel.handle(0, .write)
    let readOnly = kernel.handle(1, .read)
    let port = kernel.handle(2, [.read, .write, .transfer])
    var word: UInt64 = 1

    #expect(
      withUnsafeBytes(of: &word) { raw in failure { try tessera.channelWrite(readOnly, bytes: raw) } }?
        .code == .accessDenied)
    #expect(
      withUnsafeMutableBytes(of: &word) { raw in
        failure { try tessera.channelRead(writeOnly, bytes: raw) }
      }?.code == .accessDenied)
    #expect(failure { try tessera.channelPeek(writeOnly) }?.code == .accessDenied)
    #expect(failure { try tessera.channelPeek(port) }?.code == .wrongType)
    #expect(failure { try tessera.channelPeek(Handle(raw: 0x7777_0001)) }?.code == .invalidHandle)

    // A handle without Transfer cannot ride a message, and stays the sender's.
    let pinned = kernel.handle(2, .read)
    let stuck = withUnsafeBytes(of: &word) { raw in
      [pinned].withUnsafeBufferPointer { handles in
        failure { try tessera.channelWrite(writeOnly, bytes: raw, handles: handles) }
      }
    }
    #expect(stuck?.code == .accessDenied)
    #expect(kernel.resolve(pinned)?.object == 2)
    #expect(failure { try tessera.channelPeek(readOnly) }?.code == .shouldWait)
  }
}

@Test func aClosedPeerIsReportedAfterQueuedMessagesAreRead() throws {
  for isa in everyISA {
    let kernel = ChannelKernel()
    var tessera = kernel.tessera(isa: isa)
    let sender = kernel.handle(0, .write)
    let receiver = kernel.handle(1, [.read, .write])
    var word: UInt64 = 0xC0FFEE
    try withUnsafeBytes(of: &word) { try tessera.channelWrite(sender, bytes: $0) }
    kernel.closePeer(.a)

    // What was sent before the close is still delivered.
    var got: UInt64 = 0
    #expect(try withUnsafeMutableBytes(of: &got) { try tessera.channelRead(receiver, bytes: $0) }.bytes == 8)
    #expect(got == 0xC0FFEE)
    #expect(failure { try tessera.channelPeek(receiver) }?.code == .peerClosed)
    #expect(
      withUnsafeMutableBytes(of: &got) { raw in
        failure { try tessera.channelRead(receiver, bytes: raw) }
      }?.code == .peerClosed)
    #expect(
      withUnsafeBytes(of: &word) { raw in failure { try tessera.channelWrite(receiver, bytes: raw) } }?
        .code == .peerClosed)
    // A write that fails past the handle checks has closed what it carried.
    let lost = kernel.handle(2, [.transfer, .read])
    let late = withUnsafeBytes(of: &word) { raw in
      [lost].withUnsafeBufferPointer { handles in
        failure { try tessera.channelWrite(receiver, bytes: raw, handles: handles) }
      }
    }
    #expect(late?.code == .peerClosed)
    #expect(kernel.resolve(lost) == nil)
  }
}

// LibTessera's startup decoding against the message the kernel builds for
// a new process (`StartupIdentity.encode`), delivered on the bootstrap end.
@Test func theKernelsStartupMessageIsReadFromTheBootstrapChannel() throws {
  for isa in everyISA {
    let kernel = ChannelKernel()
    var tessera = kernel.tessera(isa: isa)
    let bootstrap = kernel.handle(1, .read)
    let identity = StartupIdentity(flags: 1, app: 0xA11C_E000, process: 42, job: 7)!
    let tags = [StartupTag.job.rawValue, StartupTag.system.rawValue]
    // The launcher's staged handles, in the order of the tags.
    let staged = [kernel.handle(2, [.transfer, .read]), kernel.handle(0, [.transfer, .write])]
    var built = [UInt8](repeating: 0, count: 256)
    let size = try #require(
      built.withUnsafeMutableBytes { raw in
        tags.withUnsafeBufferPointer { identity.encode(tags: $0, into: raw) }
      })
    let status = built.withUnsafeBytes { raw in
      staged.map(\.raw).withUnsafeBufferPointer { names in
        kernel.pair.send(
          from: .a, UnsafeRawBufferPointer(rebasing: raw[..<size]), names: names,
          table: &kernel.table, invalidate: { _ in }, retire: { _ in }, notify: { _ in })
      }
    }
    #expect(status == .ok)

    let size0 = try tessera.channelPeek(bootstrap)
    var bytes = [UInt8](repeating: 0, count: size0.bytes)
    var handles = [Handle](repeating: .invalid, count: size0.handles)
    try bytes.withUnsafeMutableBytes { raw in
      try handles.withUnsafeMutableBufferPointer { handles in
        let got = try tessera.channelRead(bootstrap, bytes: raw, handles: handles)
        #expect(got.bytes == size && got.handles == 2)
        let startup = try StartupMessage(
          bytes: UnsafeRawBufferPointer(raw), handles: UnsafeBufferPointer(handles))
        #expect(startup.flags == .isMainProcess)
        #expect(startup.appId == 0xA11C_E000 && startup.processId == 42 && startup.jobId == 7)
        #expect(startup.entryCount == 2)
        let job = try #require(startup.handle(.job))
        let system = try #require(startup.handle(.system))
        #expect(kernel.resolve(job)?.object == 2)
        #expect(kernel.resolve(system)?.object == 0)
        #expect(kernel.resolve(system)?.rights == [.transfer, .write])
        #expect(startup.handle(.stdOut) == nil)
      }
    }
  }
}
