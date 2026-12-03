import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinSyscall
import Testing

// Section 16.4: the blocking `Channel.call`. The entry dispatcher and the
// kernel's provider for the call (`BlockingChannelCalls`) decode the words;
// the test stands where the channel and the scheduler stand: it takes the
// request the provider validated, parks the caller and hands back a reply.

final class BlockingKernel {
  var held: [UInt64: UInt32] = [:]
  var started: [(channel: UInt64, request: [UInt8], handles: [UInt64], deadline: UInt64)] = []
  var parks: [Bool] = []
  var ended = 0
  /// How the channel takes a request, and what the caller finds each time it looks.
  var start: (UInt64) -> BlockingCallStart = { .switched(transaction: $0) }
  var wakes: [BlockingCallWake] = [.resumed]
  var reply: [UInt8]? = nil
  var replyHandles: [UInt64] = []
}

struct BlockingCaller: BlockingChannelCallCaller {
  let kernel: BlockingKernel
  var userRange: Range<UInt64> { 4096..<(1 << 47) }

  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { kernel.held[name] ?? 2 }

  mutating func startCall(channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64)
    -> BlockingCallStart
  {
    let request = [UInt8](
      UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(parameters.requestAddress)),
        count: Int(parameters.requestByteCount)))
    let handles = [UInt64](
      UnsafeBufferPointer(
        start: UnsafePointer<UInt64>(bitPattern: UInt(parameters.requestHandlesAddress)),
        count: Int(parameters.requestHandleCount)))
    kernel.started.append((channel, request, handles, deadline))
    let transaction = request.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
    return kernel.start(UInt64(littleEndian: transaction))
  }

  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    kernel.parks.append(wait.donated)
    return kernel.wakes.isEmpty ? .resumed : kernel.wakes.removeFirst()
  }

  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    // The reply is there once every scripted wake but the last was used.
    guard kernel.wakes.isEmpty, let reply = kernel.reply else { return .pending }
    let p = wait.parameters
    guard UInt64(reply.count) <= p.responseByteCapacity else {
      return .failed(code: ErrorCode.bufferTooSmall.rawValue, detail: UInt64(reply.count))
    }
    guard UInt64(kernel.replyHandles.count) <= p.responseHandleCapacity else {
      return .failed(code: ErrorCode.tooManyHandles.rawValue, detail: 0)
    }
    UnsafeMutableRawPointer(bitPattern: UInt(p.responseAddress))?.copyMemory(
      from: reply, byteCount: reply.count)
    if let names = UnsafeMutablePointer<UInt64>(bitPattern: UInt(p.responseHandlesAddress)) {
      for (i, name) in kernel.replyHandles.enumerated() { names[i] = name }
    }
    return .reply(bytes: reply.count, handles: kernel.replyHandles.count)
  }

  mutating func endCall(_ wait: BlockingCallWait) { kernel.ended += 1 }
}

/// The kernel's provider behind the composition's copy of the argument
/// block; the process's memory is the test's own.
struct BlockingProvider: CallProvider {
  var calls: BlockingChannelCalls<BlockingCaller>
  func argumentCount(for number: UInt64) -> UInt32? { calls.argumentCount(for: number) }
  func copyUserWords(from address: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard let from = UnsafePointer<UInt64>(bitPattern: UInt(address)) else { return false }
    for i in into.indices { into[i] = from[i] }
    return true
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    calls.invoke(number: number, words: words)
  }
}

struct BlockingGate: NativeGate {
  let kernel: BlockingKernel
  let isa: CallISA

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var provider = BlockingProvider(
      calls: BlockingChannelCalls(context: BlockingCaller(kernel: kernel)))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: 4096..<(1 << 47),
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

/// One blocking call of a 40-byte request; the response buffers are the caller's.
private func call(
  _ tessera: inout LibTessera<BlockingGate>, _ ids: borrowing TransactionIds,
  channel: UInt64 = 0x55, moved: [Handle] = [], responseBytes: Int = 128,
  responseHandles: Int = 4, deadline: UInt64 = 9_000
) throws -> (bytes: [UInt8], handles: [Handle], sent: UInt64) {
  var request = [UInt8](repeating: 0, count: 64)
  var response = [UInt8](repeating: 0, count: responseBytes)
  var names = [Handle](repeating: .invalid, count: responseHandles)
  var sent: UInt64 = 0
  let counts = try request.withUnsafeMutableBytes { request in
    try response.withUnsafeMutableBytes { response in
      try names.withUnsafeMutableBufferPointer { names in
        try moved.withUnsafeBufferPointer { moved in
          var encoder = MessageEncoder(
            bytes: request, header: MessageHeader(ordinal: 0xFEED, version: 202_610))
          encoder.put(UInt64(42))
          let length = try encoder.finish()
          let result = try tessera.channelCall(
            Handle(raw: channel),
            request: UnsafeMutableRawBufferPointer(rebasing: request[..<length]),
            requestHandles: moved, response: response, responseHandles: names,
            deadline: deadline, transactions: ids)
          sent = try MessageDecoder(bytes: UnsafeRawBufferPointer(request)).header.transactionId
          return result
        }
      }
    }
  }
  return (Array(response[..<counts.bytes]), Array(names[..<counts.handles]), sent)
}

private func failure(_ body: () throws -> Void) -> TesseraError? {
  do {
    try body()
    return nil
  } catch { return error as? TesseraError }
}

@Test func aBlockingCallReturnsTheReplyInTheCallersBuffers() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = BlockingKernel()
    kernel.held[0x55] = 0
    kernel.reply = bytes("the reply")
    kernel.replyHandles = [0x71, 0x72]
    var tessera = LibTessera(gate: BlockingGate(kernel: kernel, isa: isa))
    let ids = TransactionIds()

    let first = try call(&tessera, ids, moved: [Handle(raw: 0x91), Handle(raw: 0x92)])
    #expect(first.bytes == bytes("the reply"))
    #expect(first.handles.map(\.raw) == [0x71, 0x72])
    // The kernel took the request the caller built, with the identifier
    // the caller stamped, and suspended it inside the donation once.
    let started = try #require(kernel.started.last)
    #expect(started.channel == 0x55 && started.deadline == 9_000)
    #expect(started.handles == [0x91, 0x92])
    let header = try started.request.withUnsafeBytes { try MessageDecoder(bytes: $0).header }
    #expect(header.transactionId == first.sent && header.ordinal == 0xFEED)
    #expect(kernel.parks == [true] && kernel.ended == 1)

    // A second call is a different transaction.
    kernel.wakes = [.resumed]
    let second = try call(&tessera, ids)
    #expect(second.sent != first.sent && second.sent != 0)
    #expect(kernel.started.count == 2)
  }
}

@Test func aBlockingCallWaitsAsABlockedThreadWhenNoServerIsParked() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = BlockingKernel()
    kernel.held[0x55] = 0
    kernel.start = { .blocked(transaction: $0, wake: .none) }
    // The caller's end changes twice before the reply is there.
    kernel.wakes = [.resumed, .resumed, .resumed]
    kernel.reply = bytes("late")
    var tessera = LibTessera(gate: BlockingGate(kernel: kernel, isa: isa))
    let result = try call(&tessera, TransactionIds())
    #expect(result.bytes == bytes("late") && result.handles.isEmpty)
    #expect(kernel.parks == [false, false, false] && kernel.ended == 1)
  }
}

@Test func aBlockingCallReportsWhyItEndedWithoutAReply() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = BlockingKernel()
    kernel.held[0x55] = 0
    kernel.held[0x56] = ErrorCode.accessDenied.rawValue
    var tessera = LibTessera(gate: BlockingGate(kernel: kernel, isa: isa))
    let ids = TransactionIds()

    // The deadline passes with no reply.
    kernel.wakes = [.timeout]
    #expect(failure { _ = try call(&tessera, ids) }?.code == .timeout)
    #expect(kernel.ended == 1)

    // The reply does not fit: its size comes back and nothing is lost.
    kernel.wakes = [.resumed]
    kernel.reply = [UInt8](repeating: 7, count: 200)
    let small = failure { _ = try call(&tessera, ids, responseBytes: 64) }
    #expect(small?.code == .bufferTooSmall && small?.detail == 200)
    kernel.wakes = [.resumed]
    #expect(try call(&tessera, ids, responseBytes: 256).bytes.count == 200)

    // The channel refuses the request: nothing waits.
    let parks = kernel.parks.count
    kernel.start = { _ in .failed(code: ErrorCode.peerClosed.rawValue) }
    #expect(failure { _ = try call(&tessera, ids) }?.code == .peerClosed)
    #expect(kernel.parks.count == parks)

    // A handle without the rights, and one that names nothing, are refused
    // before the request is looked at.
    let started = kernel.started.count
    #expect(failure { _ = try call(&tessera, ids, channel: 0x56) }?.code == .accessDenied)
    #expect(failure { _ = try call(&tessera, ids, channel: 0x57) }?.code == .invalidHandle)
    #expect(kernel.started.count == started)
  }
}

@Test func aBlockingCallRefusesARequestWithNoHeaderBeforeEntering() throws {
  let kernel = BlockingKernel()
  kernel.held[0x55] = 0
  var tessera = LibTessera(gate: BlockingGate(kernel: kernel, isa: .aarch64))
  let ids = TransactionIds()
  var short = [UInt8](repeating: 0, count: 8)
  var response = [UInt8](repeating: 0, count: 64)
  let error = failure {
    try short.withUnsafeMutableBytes { request in
      try response.withUnsafeMutableBytes { response in
        _ = try tessera.channelCall(
          Handle(raw: 0x55), request: request, response: response, deadline: 0,
          transactions: ids)
      }
    }
  }
  #expect(error?.code == .invalidArgument)
  #expect(kernel.started.isEmpty)
}

@Test func aRequestReplyCallOpensOnlyTheReplyToItsOwnRequest() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let kernel = BlockingKernel()
    kernel.held[0x55] = 0
    var tessera = LibTessera(gate: BlockingGate(kernel: kernel, isa: isa))
    let ids = TransactionIds()
    /// The server's answer to whatever request arrives next.
    func answer(ordinal: UInt64 = 0xFEED, flags: MessageFlags = .response, skew: UInt64 = 0) {
      kernel.wakes = [.resumed]
      kernel.start = { id in
        var reply = [UInt8](repeating: 0, count: 64)
        let length = reply.withUnsafeMutableBytes { raw in
          var encoder = MessageEncoder(
            bytes: raw,
            header: MessageHeader(
              transactionId: id &+ skew, ordinal: ordinal, flags: flags, version: 202_610))
          encoder.put(UInt64(1234))
          return (try? encoder.finish()) ?? 0
        }
        kernel.reply = Array(reply[..<length])
        return .switched(transaction: id)
      }
    }
    func request() throws -> UInt64 {
      var request = [UInt8](repeating: 0, count: 64)
      var response = [UInt8](repeating: 0, count: 128)
      return try request.withUnsafeMutableBytes { request in
        try response.withUnsafeMutableBytes { response in
          var encoder = MessageEncoder(
            bytes: request, header: MessageHeader(ordinal: 0xFEED, version: 202_610))
          encoder.put(UInt64(42))
          let length = try encoder.finish()
          var reply = try tessera.channelRequest(
            Handle(raw: 0x55),
            request: UnsafeMutableRawBufferPointer(rebasing: request[..<length]),
            response: response, deadline: 9_000, transactions: ids)
          return try reply.get(UInt64.self)
        }
      }
    }
    answer()
    #expect(try request() == 1234)
    // A message that is not the response to this method and transaction is
    // never handed to the decoder.
    answer(ordinal: 0xBEEF)
    #expect(failure { _ = try request() }?.code == .invalidArgument)
    answer(flags: .event)
    #expect(failure { _ = try request() }?.code == .invalidArgument)
    answer(skew: 1)
    #expect(failure { _ = try request() }?.code == .invalidArgument)
  }
}
