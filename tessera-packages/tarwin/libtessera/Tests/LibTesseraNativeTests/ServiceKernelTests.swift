import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinObject
import TarwinSched
import TarwinSyscall
import Testing

// The synchronous calls of section 16.4 — the blocking `Channel.call`,
// `Service.receive`, `Service.reply` and its waiting form — from LibTessera's
// typed methods through the kernel's dispatcher into the kernel's providers
// over its own service context, between a client process and a server
// process whose threads the production scheduler state switches between.

private let serverSlot = 0
private let clientSlot = 1
/// The three instruction sets the entry dispatcher decodes for.
private func entryISA(_ index: Int) -> CallISA { [CallISA.aarch64, .x64, .rv64][index] }

/// A message of `count` bytes: a header and `fill` after it.
private func wire(
  _ transaction: UInt64 = 0, response: Bool = false, ordinal: UInt64 = 0xFEED, count: Int = 48,
  fill: UInt8 = 0
) -> [UInt8] {
  var bytes = [UInt8](repeating: fill, count: count)
  bytes.withUnsafeMutableBytes {
    MessageHeader(
      transactionId: transaction, ordinal: ordinal,
      flags: response ? .response : MessageFlags(rawValue: 0), version: 202_610
    ).encode(into: $0)
  }
  return bytes
}

/// What one of the calls left in the buffers it was given.
private struct Message: Equatable {
  var transaction: UInt64 = 0
  var bytes: [UInt8] = []
  var handles: [Handle] = []
}

/// One kernel thread's LibTessera and its message buffers.
private struct Caller: ~Copyable {
  var tessera: LibTessera<ServiceGate>
  let ids = TransactionIds()
  init(_ kernel: ServiceKernel, _ process: ServiceKernel.Process, slot: Int, isa: CallISA) {
    tessera = kernel.tessera(process, slot: slot, isa: isa)
  }

  /// A blocking call; the transaction is the identifier LibTessera stamped.
  mutating func call(
    _ channel: Handle, _ message: [UInt8], moving: [Handle] = [], room: Int = 512,
    handleRoom: Int = 4, deadline: UInt64 = Deadline.never
  ) throws -> Message {
    var request = message
    var moved = moving
    var response = [UInt8](repeating: 0, count: room)
    var names = [Handle](repeating: .invalid, count: handleRoom)
    return try request.withUnsafeMutableBytes { request in
      try moved.withUnsafeBufferPointer { moved in
        try response.withUnsafeMutableBytes { response in
          try names.withUnsafeMutableBufferPointer { names in
            let counts = try tessera.channelCall(
              channel, request: request, requestHandles: moved, response: response,
              responseHandles: names, deadline: deadline, transactions: ids)
            return Message(
              transaction: MessageHeader(wire: UnsafeRawBufferPointer(request))!.transactionId,
              bytes: Array(response[..<counts.bytes]), handles: Array(names[..<counts.handles]))
          }
        }
      }
    }
  }

  mutating func receive(
    _ channel: Handle, room: Int = 512, handleRoom: Int = 4, deadline: UInt64 = Deadline.never
  ) throws -> Message {
    var request = [UInt8](repeating: 0, count: room)
    var names = [Handle](repeating: .invalid, count: handleRoom)
    return try request.withUnsafeMutableBytes { request in
      try names.withUnsafeMutableBufferPointer { names in
        let got = try tessera.serviceReceive(
          channel, request: request, handles: names, deadline: deadline)
        return Message(
          transaction: got.transaction, bytes: Array(request[..<got.bytes]),
          handles: Array(names[..<got.handles]))
      }
    }
  }

  mutating func reply(
    _ channel: Handle, to transaction: UInt64, fill: UInt8 = 0, count: Int = 48,
    handles: [Handle] = [], ordinal: UInt64 = 0xFEED
  ) throws {
    let answer = wire(transaction, response: true, ordinal: ordinal, count: count, fill: fill)
    try answer.withUnsafeBytes { answer in
      try handles.withUnsafeBufferPointer {
        try tessera.serviceReply(channel, transaction: transaction, response: answer, handles: $0)
      }
    }
  }

  /// A generated client's request: the payload word of the checked reply.
  mutating func request(_ channel: Handle) throws -> UInt64 {
    var request = wire(count: 32, fill: 0)
    var response = [UInt8](repeating: 0, count: 128)
    return try request.withUnsafeMutableBytes { request in
      try response.withUnsafeMutableBytes { response in
        var reply = try tessera.channelRequest(
          channel, request: request, response: response, deadline: Deadline.never,
          transactions: ids)
        return try reply.get(UInt64.self)
      }
    }
  }

  /// The waiting reply: the next request, or why the wait ended.
  mutating func replyAndReceive(
    _ channel: Handle, to transaction: UInt64, fill: UInt8 = 0, count: Int = 48,
    handles: [Handle] = [], room: Int = 512, handleRoom: Int = 4
  ) throws -> (next: Message?, ended: TesseraError?) {
    var message = wire(transaction, response: true, count: count, fill: fill)
    message += [UInt8](repeating: 0, count: max(0, room - count))
    var names = handles + [Handle](repeating: .invalid, count: max(0, handleRoom - handles.count))
    return try message.withUnsafeMutableBytes { message in
      try names.withUnsafeMutableBufferPointer { names in
        let next = try tessera.serviceReplyAndReceive(
          channel, transaction: transaction, message: message, responseBytes: count,
          handles: names, responseHandles: handles.count)
        switch next {
        case .request(let got):
          return (
            Message(
              transaction: got.transaction, bytes: Array(message[..<got.bytes]),
              handles: Array(names[..<got.handles])), nil
          )
        case .ended(let error): return (nil, error)
        }
      }
    }
  }
}

private func failure<T>(_ body: () throws -> T) -> TesseraError? {
  do {
    _ = try body()
    return nil
  } catch { return error as? TesseraError }
}

@Suite struct ServiceKernelTests {
  @Test(arguments: 0..<3)
  func aCallRunsAParkedServerOnTheCallersContextAndItsReplySwitchesBack(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> (Message?, UInt64, UInt64, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      guard let got = try? server.receive(channel.b) else { return (nil, 0, 0, nil) }
      // The server runs, charged to the caller's scheduling context.
      let running = kernel.cpus[0].running
      let charged = kernel.cpus[0].charging
      return (
        got, running, charged, failure { try server.reply(channel.b, to: got.transaction, fill: 9) }
      )
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) {
      () -> (Message?, Int) in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      let reply = try? client.call(channel.a, wire(fill: 3))
      return (reply, client.tessera.gate.entries)
    }
    let served = try #require(serving.result())
    let called = try #require(calling.result())
    let reply = try #require(called.0)
    let request = try #require(served.0)
    // The request arrived as the caller built it, under the identifier
    // LibTessera stamped, and the reply answers that identifier.
    #expect(reply.transaction != 0 && request.transaction == reply.transaction)
    #expect(request.bytes == wire(reply.transaction, fill: 3) && request.handles.isEmpty)
    #expect(reply.bytes == wire(reply.transaction, response: true, fill: 9))
    #expect(reply.handles.isEmpty)
    #expect(served.1 == 1 && served.2 == 2 && served.3 == nil)
    // The whole call was one kernel entry.
    #expect(called.1 == 1)
    // Server parks, client calls, server serves, client resumes with the
    // reply, and the server runs on once the client is done: nothing else.
    #expect(kernel.ran(on: 0) == [1, 2, 1, 2, 1])
    #expect(kernel.services.pointee.queuedCount == 0)
  }

  @Test(arguments: 0..<3)
  func aCallWithNoServerWaitsAndItsServerInheritsTheCallersClass(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let calling = kernel.thread(clientSlot, qos: SchedClass.interactive) { () -> Message? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return try? client.call(channel.a, wire(count: 40, fill: 1))
    }
    eventually { kernel.isBlocked(clientSlot) }
    #expect(kernel.services.pointee.queuedCount == 1)
    let serving = kernel.thread(serverSlot, qos: SchedClass.background) {
      () -> (Message?, UInt8?, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      guard let got = try? server.receive(channel.b) else { return (nil, nil, nil) }
      let inherited = kernel.inheritedClass(of: serverSlot)
      return (
        got, inherited,
        failure { try server.reply(channel.b, to: got.transaction, fill: 2, count: 32) }
      )
    }
    let served = try #require(serving.result())
    let reply = try #require(calling.result().flatMap { $0 })
    #expect(served.0?.bytes == wire(reply.transaction, count: 40, fill: 1))
    #expect(served.1 == SchedClass.interactive && served.2 == nil)
    #expect(reply.bytes == wire(reply.transaction, response: true, count: 32, fill: 2))
    #expect(kernel.services.pointee.queuedCount == 0)
  }

  @Test(arguments: 0..<3)
  func handlesTravelWithTheRequestAndComeBackWithTheReply(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    // A second channel whose end B the client gives to the server, which
    // gives it back in its reply.
    let gift = kernel.channel(kernel.client, kernel.client)
    let giftKoid = try #require(kernel.koid(of: gift.b, in: kernel.client))
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> (Int, UInt64?, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      guard let got = try? server.receive(channel.b) else { return (0, nil, nil) }
      let koid = got.handles.first.flatMap { kernel.koid(of: $0, in: kernel.server) }
      return (
        got.handles.count, koid,
        failure { try server.reply(channel.b, to: got.transaction, handles: got.handles) }
      )
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) { () -> Message? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return try? client.call(channel.a, wire(fill: 5), moving: [gift.b])
    }
    let served = try #require(serving.result())
    let reply = try #require(calling.result().flatMap { $0 })
    #expect(served.0 == 1 && served.1 == giftKoid && served.2 == nil)
    #expect(reply.handles.count == 1)
    #expect(reply.handles.first.flatMap { kernel.koid(of: $0, in: kernel.client) } == giftKoid)
    // The name the client gave away no longer names the end; the server's
    // name for it went with the reply.
    #expect(kernel.koid(of: gift.b, in: kernel.client) == nil || reply.handles.first == gift.b)
  }

  @Test(arguments: 0..<3)
  func aMessageLargerThanADirectSwitchCarriesStillArrivesWhole(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> (Message?, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      guard let got = try? server.receive(channel.b) else { return (nil, nil) }
      return (
        got, failure { try server.reply(channel.b, to: got.transaction, fill: 8, count: 400) }
      )
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) { () -> Message? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return try? client.call(channel.a, wire(count: 300, fill: 7))
    }
    let served = try #require(serving.result())
    let reply = try #require(calling.result().flatMap { $0 })
    #expect(served.0?.bytes == wire(reply.transaction, count: 300, fill: 7) && served.1 == nil)
    #expect(reply.bytes == wire(reply.transaction, response: true, count: 400, fill: 8))
  }

  @Test(arguments: 0..<3)
  func closingTheServiceEndFailsAWaitingCallWithPeerClosed(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let calling = kernel.thread(clientSlot, qos: SchedClass.interactive) { () -> TesseraError? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return failure { try client.call(channel.a, wire()) }
    }
    eventually { kernel.isBlocked(clientSlot) }
    let closing = kernel.thread(serverSlot, qos: SchedClass.background) { () -> TesseraError? in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      return failure { try server.tessera.handleClose(channel.b) }
    }
    #expect(try #require(closing.result()) == nil)
    #expect(try #require(calling.result())?.code == .peerClosed)
    #expect(kernel.services.pointee.queuedCount == 0)
  }

  @Test(arguments: 0..<3)
  func closingTheCallersEndEndsAParkedServersWaitWithPeerClosed(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) { () -> TesseraError? in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      return failure { try server.receive(channel.b) }
    }
    eventually { kernel.parked(channel.endB, on: 0) == 1 }
    let closing = kernel.thread(clientSlot, qos: SchedClass.background) { () -> TesseraError? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return failure { try client.tessera.handleClose(channel.a) }
    }
    #expect(try #require(closing.result()) == nil)
    #expect(try #require(serving.result())?.code == .peerClosed)
  }

  @Test(arguments: 0..<3)
  func aDeadlineEndsAReceiveAndACallThatNothingAnswers(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let soon = { DispatchTime.now().uptimeNanoseconds + 20_000_000 }
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) { () -> TesseraError? in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      return failure { try server.receive(channel.b, deadline: soon()) }
    }
    #expect(try #require(serving.result())?.code == .timeout)
    #expect(kernel.parked(channel.endB, on: 0) == 0)
    // A call after it finds nobody to switch to and times out in turn.
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) { () -> TesseraError? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return failure { try client.call(channel.a, wire(), deadline: soon()) }
    }
    #expect(try #require(calling.result())?.code == .timeout)
    #expect(kernel.services.pointee.queuedCount == 0)
  }

  @Test(arguments: 0..<3)
  func aWaitingReplyAnswersOneCallAndReturnsTheNextInOneEntry(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let rounds = 6
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> ([Message], Int, Int, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      guard let first = try? server.receive(channel.b) else { return ([], 0, 0, nil) }
      var seen = [first]
      var donated = kernel.cpus[0].charging == 2 ? 1 : 0
      while seen.count < rounds, let last = seen.last {
        guard
          let next = try? server.replyAndReceive(
            channel.b, to: last.transaction, fill: UInt8(seen.count)), let request = next.next
        else { break }
        if kernel.cpus[0].charging == 2 { donated += 1 }
        seen.append(request)
      }
      let last = seen.last!
      let entries = server.tessera.gate.entries
      return (
        seen, donated, entries,
        failure { try server.reply(channel.b, to: last.transaction, fill: UInt8(seen.count)) }
      )
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) { () -> [Message] in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return (1...rounds).compactMap { try? client.call(channel.a, wire(fill: UInt8($0 + 40))) }
    }
    let served = try #require(serving.result())
    let called = try #require(calling.result())
    try #require(called.count == rounds && served.0.count == rounds)
    for round in 0..<rounds {
      let id = called[round].transaction
      #expect(served.0[round] == Message(transaction: id, bytes: wire(id, fill: UInt8(round + 41))))
      #expect(called[round].bytes == wire(id, response: true, fill: UInt8(round + 1)))
    }
    // Every request reached the server by a direct switch on the caller's
    // scheduling context, and the server entered the kernel once per call
    // served: one receive, then one waiting reply for each further call.
    #expect(served.1 == rounds && served.2 == rounds && served.3 == nil)
    #expect(kernel.services.pointee.queuedCount == 0)
  }

  @Test(arguments: 0..<3)
  func aWaitingReplyCarriesHandlesBothWays(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let gift = kernel.channel(kernel.client, kernel.client).b
    let koid = try #require(kernel.koid(of: gift, in: kernel.client))
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> (Int, Int, UInt64?, TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      // The first request's handle goes back with its reply, and the second
      // request brings it again, into the buffers the reply left from.
      guard let first = try? server.receive(channel.b),
        let second = try? server.replyAndReceive(
          channel.b, to: first.transaction, handles: first.handles).next
      else { return (0, 0, nil, nil) }
      let seen = second.handles.first.flatMap { kernel.koid(of: $0, in: kernel.server) }
      return (
        first.handles.count, second.handles.count, seen,
        failure { try server.reply(channel.b, to: second.transaction, handles: second.handles) }
      )
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) {
      () -> (Message, Message)? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      guard let first = try? client.call(channel.a, wire(), moving: [gift]),
        let second = try? client.call(channel.a, wire(), moving: first.handles)
      else { return nil }
      return (first, second)
    }
    let served = try #require(serving.result())
    let called = try #require(calling.result().flatMap { $0 })
    #expect(served.0 == 1 && served.1 == 1 && served.2 == koid && served.3 == nil)
    #expect(called.0.handles.count == 1 && called.1.handles.count == 1)
    #expect(called.1.handles.first.flatMap { kernel.koid(of: $0, in: kernel.client) } == koid)
  }

  @Test(arguments: 0..<3)
  func aWaitingReplyWhoseWaitEndsReportsItWithoutFailingTheReply(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) {
      () -> (thrown: TesseraError?, next: Message?, ended: TesseraError?) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      do {
        let got = try server.receive(channel.b)
        let after = try server.replyAndReceive(channel.b, to: got.transaction, fill: 4)
        return (nil, after.next, after.ended)
      } catch { return (error as? TesseraError, nil, nil) }
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) {
      () -> (Message?, TesseraError?) in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      let reply = try? client.call(channel.a, wire())
      return (reply, failure { try client.tessera.handleClose(channel.a) })
    }
    let served = try #require(serving.result())
    let called = try #require(calling.result())
    // The caller had its reply before its end closed; the server's call
    // did not throw, and says why no request followed.
    let reply = try #require(called.0)
    #expect(reply.bytes == wire(reply.transaction, response: true, fill: 4) && called.1 == nil)
    #expect(served.thrown == nil && served.next == nil)
    #expect(served.ended?.code == .peerClosed)
  }

  @Test(arguments: 0..<3)
  func aWaitingReplyThatIsRefusedWaitsForNothing(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let readOnly = kernel.channel(rights: TarwinRights.read | TarwinRights.wait)
    let running = kernel.thread(serverSlot, qos: SchedClass.normal) {
      () -> ([ErrorCode?], Int, Int) in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      // A name that is no channel, a channel the name may not write to, and
      // a reply to a call nobody made: each returns at once instead of
      // parking the thread.
      let refused = [
        failure { try server.replyAndReceive(Handle(raw: 0x7777), to: 1) }?.code,
        failure { try server.replyAndReceive(readOnly.b, to: 1) }?.code,
        failure { try server.replyAndReceive(channel.b, to: 99) }?.code,
      ]
      let entered = server.tessera.gate.entries
      // What can never be a reply never enters the kernel: no transaction,
      // a message that is not the response to it, counts beyond the buffers.
      var message = wire(5, response: false)
      let local = message.withUnsafeMutableBytes { message -> [ErrorCode?] in
        [
          failure {
            try server.tessera.serviceReplyAndReceive(
              channel.b, transaction: 5, message: message, responseBytes: message.count)
          }?.code,
          failure {
            try server.tessera.serviceReplyAndReceive(
              channel.b, transaction: 0, message: message, responseBytes: message.count)
          }?.code,
          failure {
            try server.tessera.serviceReplyAndReceive(
              channel.b, transaction: 5, message: message, responseBytes: message.count + 1)
          }?.code,
          failure {
            try server.tessera.serviceReplyAndReceive(
              channel.b, transaction: 5, message: message, responseBytes: message.count,
              responseHandles: 1)
          }?.code,
        ]
      }
      return (refused + local, entered, server.tessera.gate.entries)
    }
    let results = try #require(running.result())
    #expect(results.0[0] == .invalidHandle && results.0[1] == .accessDenied)
    #expect(results.0[2] != nil)
    #expect(results.0[3...].allSatisfy { $0 == .invalidArgument })
    #expect(results.1 == 3 && results.2 == 3)
    #expect(kernel.parked(channel.endB, on: 0) == 0)
  }

  @Test(arguments: 0..<3)
  func theCallsRefuseANameTheyMayNotUse(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let readOnly = kernel.channel(rights: TarwinRights.read | TarwinRights.wait)
    let writeOnly = kernel.channel(rights: TarwinRights.write)
    let running = kernel.thread(clientSlot, qos: SchedClass.normal) { () -> [ErrorCode?] in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      var short = [UInt8](repeating: 0, count: 8)
      var response = [UInt8](repeating: 0, count: 64)
      let entries = client.tessera.gate.entries
      let headerless = short.withUnsafeMutableBytes { request in
        response.withUnsafeMutableBytes { response in
          failure {
            try client.tessera.channelCall(
              readOnly.a, request: request, response: response, deadline: 0,
              transactions: client.ids)
          }?.code
        }
      }
      return [
        failure { try client.call(Handle(raw: 0x7777), wire()) }?.code,
        failure { try client.call(readOnly.a, wire()) }?.code,
        failure { try client.receive(writeOnly.a) }?.code,
        failure { try client.reply(readOnly.a, to: 1) }?.code,
        headerless, client.tessera.gate.entries == entries + 4 ? nil : .internal,
      ]
    }
    let results = try #require(running.result())
    #expect(results[0] == .invalidHandle)
    #expect(results[1] == .accessDenied && results[2] == .accessDenied)
    #expect(results[3] == .accessDenied)
    // A request with no header is refused before the kernel is entered.
    #expect(results[4] == .invalidArgument && results[5] == nil)
  }

  @Test(arguments: 0..<3)
  func aReplyThatDoesNotFitTheCallersBufferFailsTheCallWithoutAReply(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) { () -> TesseraError? in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      return failure {
        let got = try server.receive(channel.b)
        try server.reply(channel.b, to: got.transaction, count: 200)
      }
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) { () -> TesseraError? in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      return failure { try client.call(channel.a, wire(), room: 64) }
    }
    _ = try #require(serving.result())
    let refused = try #require(calling.result().flatMap { $0 })
    #expect(refused.code == .bufferTooSmall)
  }

  @Test(arguments: 0..<3)
  func aRequestReplyCallOpensTheServersReplyToItsOwnMethod(index: Int) throws {
    let isa = entryISA(index)
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    // The server answers the first call as the method called and the second
    // as another method; both replies hold the same payload word.
    let serving = kernel.thread(serverSlot, qos: SchedClass.interactive) { () -> TesseraError? in
      var server = Caller(kernel, kernel.server, slot: serverSlot, isa: isa)
      return failure {
        let first = try server.receive(channel.b)
        guard
          let second = try server.replyAndReceive(
            channel.b, to: first.transaction, fill: 0x11, count: 32
          ).next
        else { throw TesseraError(.badState) }
        try server.reply(channel.b, to: second.transaction, fill: 0x11, count: 32, ordinal: 0xBEEF)
      }
    }
    let calling = kernel.thread(clientSlot, qos: SchedClass.background) {
      () -> (UInt64?, TesseraError?) in
      var client = Caller(kernel, kernel.client, slot: clientSlot, isa: isa)
      let value = try? client.request(channel.a)
      return (value, failure { try client.request(channel.a) })
    }
    #expect(try #require(serving.result()) == nil)
    let called = try #require(calling.result())
    #expect(called.0 == 0x1111_1111_1111_1111)
    // A reply to another method is never handed to the decoder.
    #expect(called.1?.code == .invalidArgument)
  }
}
