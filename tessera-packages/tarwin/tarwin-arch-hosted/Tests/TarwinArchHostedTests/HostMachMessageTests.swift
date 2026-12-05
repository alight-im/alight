#if os(macOS)
import Darwin
import Dispatch
import TarwinArchHosted
import XCTest

final class HostMachMessageTests: XCTestCase {
  func testSimpleMessageAuditSurvivesFourBytePayloadAlignment() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let bytes: [UInt8] = [0, 1, 2, 3]
    try bytes.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 0x1122_3344, to: send)
    }

    let message = try HostMachTransport.receiveSimple(
      on: receive, maximumPayloadBytes: 64, timeoutMilliseconds: 1_000, auditSender: true)
    XCTAssertEqual(message.id, 0x1122_3344)
    XCTAssertEqual(message.payload, bytes)
    XCTAssertEqual(message.destination, receive.rawName)
    XCTAssertNil(message.reply)
    XCTAssertEqual(message.senderPID, getpid())
    let added = mach_port_mod_refs(mach_task_self_, mach_task_self_, MACH_PORT_RIGHT_SEND, 1)
    guard added == KERN_SUCCESS else { throw HostError("task send reference", code: added) }
    let task = HostPort(adopting: mach_task_self_, kind: .send)
    let expected = try HostAuditIdentity(task: task)
    XCTAssertEqual(expected.processID, getpid())
    XCTAssertEqual(expected.effectiveUserID, geteuid())
    XCTAssertEqual(expected.effectiveGroupID, getegid())
    XCTAssertEqual(expected.realUserID, getuid())
    XCTAssertEqual(expected.realGroupID, getgid())
    XCTAssertEqual(message.senderAuditIdentity, expected)
    XCTAssertEqual(message.senderPID, expected.processID)
    XCTAssertThrowsError(try HostAuditIdentity(task: receive))
    XCTAssertNotNil(message.sequenceNumber)
  }

  func testSimpleMessagesUseMachSizeGranularityExactly() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    for count in [1, 2, 3, 5] {
      let bytes = Array(repeating: UInt8(count), count: count)
      XCTAssertThrowsError(try bytes.withUnsafeBytes {
        try HostMachTransport.sendSimple(payload: $0, id: 59, to: send)
      })
    }
    for count in [0, 4, 8] {
      let bytes = (0..<count).map { UInt8($0 + 1) }
      try bytes.withUnsafeBytes {
        try HostMachTransport.sendSimple(payload: $0, id: Int32(60 + count), to: send)
      }
      let message = try HostMachTransport.receiveSimple(
        on: receive, maximumPayloadBytes: 8, timeoutMilliseconds: 1_000, auditSender: count == 4)
      XCTAssertEqual(message.id, Int32(60 + count))
      XCTAssertEqual(message.payload, bytes)
      XCTAssertEqual(message.senderPID, count == 4 ? getpid() : nil)
    }
  }

  func testSendOnceReplyIsOwnedExactlyOnce() throws {
    let server = try HostPort.receive()
    let serverSend = try server.makeSend()
    let clientReply = try HostPort.receive()
    let request: [UInt8] = [1, 2, 3, 4]
    try request.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 41, to: serverSend, replyOn: clientReply)
    }

    let incoming = try HostMachTransport.receiveSimple(
      on: server, maximumPayloadBytes: 32, timeoutMilliseconds: 1_000, auditSender: true)
    XCTAssertEqual(incoming.payload, request)
    XCTAssertEqual(incoming.senderPID, getpid())
    let reply = try XCTUnwrap(incoming.reply)
    let response: [UInt8] = [9, 8, 7, 6]
    try response.withUnsafeBytes {
      try reply.sendSimple(payload: $0, id: 42, timeoutMilliseconds: 1_000)
    }
    XCTAssertTrue(reply.isSpent)
    XCTAssertThrowsError(try response.withUnsafeBytes {
      try reply.sendSimple(payload: $0, id: 42, timeoutMilliseconds: 1_000)
    })
    reply.cancel()

    let answer = try HostMachTransport.receiveSimple(
      on: clientReply, maximumPayloadBytes: 32, timeoutMilliseconds: 1_000)
    XCTAssertEqual(answer.id, 42)
    XCTAssertEqual(answer.payload, response)
    XCTAssertNil(answer.reply)
  }

  func testSendOnceReplyCarriesComplexDescriptorsExactlyOnce() throws {
    let server = try HostPort.receive()
    let serverSend = try server.makeSend()
    let clientReply = try HostPort.receive()
    let capability = try HostPort.receive()
    let request: [UInt8] = [1, 2, 3, 4]
    try request.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 51, to: serverSend, replyOn: clientReply)
    }
    let incoming = try HostMachTransport.receiveSimple(
      on: server, maximumPayloadBytes: 8, timeoutMilliseconds: 1_000)
    let reply = try XCTUnwrap(incoming.reply)

    let response: [UInt8] = [4, 3, 2, 1]
    let outOfLineBytes: [UInt8] = [9, 7, 5, 3, 1, 2, 4, 8]
    let source = UnsafeMutableRawPointer.allocate(byteCount: outOfLineBytes.count, alignment: 1)
    defer { source.deallocate() }
    outOfLineBytes.withUnsafeBytes {
      source.copyMemory(from: $0.baseAddress!, byteCount: outOfLineBytes.count)
    }
    let memoryDescriptor = try HostMachOutOfLineDescriptor.copying(
      UnsafeRawBufferPointer(start: source, count: outOfLineBytes.count))
    let portDescriptor = try HostMachPortDescriptor.makingSend(capability)
    let descriptors: [HostMachDescriptor] = [.outOfLine(memoryDescriptor), .port(portDescriptor)]
    XCTAssertThrowsError(try [UInt8(1)].withUnsafeBytes {
      try reply.sendComplex(payload: $0, id: 52, descriptors: descriptors, timeoutMilliseconds: 1_000)
    })
    XCTAssertFalse(reply.isSpent)

    try response.withUnsafeBytes {
      try reply.sendComplex(payload: $0, id: 52, descriptors: descriptors, timeoutMilliseconds: 1_000)
    }
    XCTAssertTrue(reply.isSpent)
    XCTAssertThrowsError(try response.withUnsafeBytes {
      try reply.sendComplex(payload: $0, id: 52, descriptors: descriptors, timeoutMilliseconds: 1_000)
    })

    let answer = try HostMachTransport.receiveComplex(
      on: clientReply, maximumPayloadBytes: 4, maximumPortDescriptors: 1,
      maximumOutOfLineDescriptors: 1, timeoutMilliseconds: 1_000)
    XCTAssertEqual(answer.id, 52)
    XCTAssertEqual(answer.payload, response)
    XCTAssertEqual(answer.descriptors.count, 2)
    guard case .outOfLine(let receivedMemory) = answer.descriptors[0] else {
      XCTFail("first reply descriptor must be out-of-line memory")
      return
    }
    guard case .port(let receivedCapability) = answer.descriptors[1] else {
      XCTFail("second reply descriptor must be a port")
      return
    }
    XCTAssertEqual(try receivedMemory.copyBytes(), outOfLineBytes)
    let transferredSend = try receivedCapability.adoptPort()
    XCTAssertEqual(transferredSend.kind, .send)
    let loopbackBytes: [UInt8] = [8, 7, 6, 5]
    try loopbackBytes.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 53, to: transferredSend)
    }
    let loopback = try HostMachTransport.receiveSimple(
      on: capability, maximumPayloadBytes: 4, timeoutMilliseconds: 1_000)
    XCTAssertEqual(loopback.payload, loopbackBytes)
  }

  func testCallSimpleCombinesSendAndReceive() throws {
    let gate = try HostPort.receive()
    let gateSend = try gate.makeSend()
    let replyPort = try HostPort.receive()
    let response: [UInt8] = [4, 3, 2, 1]
    let finished = DispatchSemaphore(value: 0)
    let requests = try HostPortSet()
    try requests.insert(gate)
    let worker = try HostCPU().startWorker(name: "tarwin.mach-test") {
      defer { finished.signal() }
      guard let request = try? requests.receiveSimple(
        maximumPayloadBytes: 64, timeoutMilliseconds: 2_000),
        let reply = request.reply
      else { return }
      response.withUnsafeBytes {
        try? reply.sendSimple(payload: $0, id: request.id, timeoutMilliseconds: 2_000)
      }
    }
    let request: [UInt8] = [10, 11, 12, 13]
    let answer = try request.withUnsafeBytes {
      try HostMachTransport.callSimple(
        requestPayload: $0, id: 77, to: gateSend, replyOn: replyPort,
        maximumReplyPayloadBytes: 64, timeoutMilliseconds: 2_000)
    }
    XCTAssertEqual(answer.id, 77)
    XCTAssertEqual(answer.payload, response)
    XCTAssertNil(answer.reply)
    XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    worker.waitUntilFinished()
  }

  func testComplexMessageTransfersMemoryAndSendRightWithPayload() throws {
    let page = UInt64(sysconf(Int32(_SC_PAGESIZE)))
    let memory = try HostMemory.anonymous(bytes: page)
    let writable = try memory.map()
    writable.buffer[0] = 88
    let service = try HostPort.receive()
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let payload: [UInt8] = [1, 2, 3, 4]
    let descriptors = [
      HostMachPortDescriptor.copyingSend(memory: memory),
      try HostMachPortDescriptor.makingSend(service),
    ]
    try payload.withUnsafeBytes {
      try HostMachTransport.sendComplex(
        payload: $0, id: 91, to: send, portDescriptors: descriptors, timeoutMilliseconds: 1_000)
    }

    let message = try HostMachTransport.receiveComplex(
      on: receive, maximumPayloadBytes: 8, maximumPortDescriptors: 2,
      timeoutMilliseconds: 1_000, auditSender: true)
    XCTAssertEqual(message.payload, payload)
    XCTAssertEqual(message.senderPID, getpid())
    XCTAssertEqual(message.ports.count, 2)
    XCTAssertEqual(message.ports[0].kind, .send)
    XCTAssertEqual(message.ports[1].kind, .send)

    let transferredMemory = try message.ports[0].adoptMemoryEntry(
      bytes: page, maximumAccess: [.read, .write])
    XCTAssertTrue(message.ports[0].isSpent)
    do {
      _ = try message.ports[0].adoptMemoryEntry(bytes: page, maximumAccess: [.read, .write])
      XCTFail("adopting one received memory entry twice must fail")
    } catch {}
    let remote = try transferredMemory.map(access: [.read])
    XCTAssertEqual(remote.buffer[0], 88)

    let transferredSend = try message.ports[1].adoptPort()
    XCTAssertEqual(transferredSend.kind, .send)
    let answer: [UInt8] = [9, 8, 7, 6]
    try answer.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 92, to: transferredSend)
    }
    let loopback = try HostMachTransport.receiveSimple(
      on: service, maximumPayloadBytes: 8, timeoutMilliseconds: 1_000)
    XCTAssertEqual(loopback.payload, answer)
  }

  func testOutOfLineMemoryTransfersExactBytesInDescriptorOrder() throws {
    let service = try HostPort.receive()
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let payload: [UInt8] = [5, 6, 7, 8]
    let bytes: [UInt8] = [0, 9, 1, 8, 2, 7, 3, 6]
    let source = UnsafeMutableRawPointer.allocate(byteCount: bytes.count, alignment: 1)
    defer { source.deallocate() }
    bytes.withUnsafeBytes { source.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
    let memoryDescriptor = try HostMachOutOfLineDescriptor.copying(
      UnsafeRawBufferPointer(start: source, count: bytes.count))
    let portDescriptor = try HostMachPortDescriptor.makingSend(service)
    try payload.withUnsafeBytes {
      try HostMachTransport.sendComplex(
        payload: $0, id: 94, to: send,
        descriptors: [.outOfLine(memoryDescriptor), .port(portDescriptor)],
        timeoutMilliseconds: 1_000)
    }

    let message = try HostMachTransport.receiveComplex(
      on: receive, maximumPayloadBytes: 4, maximumPortDescriptors: 1,
      maximumOutOfLineDescriptors: 1, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.payload, payload)
    XCTAssertEqual(message.ports.count, 1)
    XCTAssertEqual(message.outOfLineMemory.count, 1)
    XCTAssertEqual(message.descriptors.count, 2)
    guard case .outOfLine(let memory) = message.descriptors[0] else {
      XCTFail("first descriptor must be out-of-line memory")
      return
    }
    guard case .port = message.descriptors[1] else {
      XCTFail("second descriptor must be a port")
      return
    }
    XCTAssertTrue(memory === message.outOfLineMemory[0])
    XCTAssertEqual(memory.bytes, bytes.count)
    XCTAssertEqual(memory.copy, .physical)
    XCTAssertEqual(try memory.copyBytes(), bytes)
    memory.close()
    memory.close()
    XCTAssertTrue(memory.isSpent)
    XCTAssertThrowsError(try memory.copyBytes())
  }

  func testUnadoptedReceivedPortClosesExactlyOnce() throws {
    let service = try HostPort.receive()
    let serviceSend = try service.makeSend()
    let destination = try HostPort.receive()
    let destinationSend = try destination.makeSend()
    var before: mach_port_urefs_t = 0
    XCTAssertEqual(mach_port_get_refs(
      mach_task_self_, serviceSend.rawName, MACH_PORT_RIGHT_SEND, &before), KERN_SUCCESS)
    let descriptor = try HostMachPortDescriptor.copyingSend(serviceSend)
    try [UInt8]([1, 2, 3, 4]).withUnsafeBytes {
      try HostMachTransport.sendComplex(
        payload: $0, id: 93, to: destinationSend, portDescriptors: [descriptor])
    }
    let message = try HostMachTransport.receiveComplex(
      on: destination, maximumPayloadBytes: 4, maximumPortDescriptors: 1,
      timeoutMilliseconds: 1_000)
    var during: mach_port_urefs_t = 0
    XCTAssertEqual(mach_port_get_refs(
      mach_task_self_, serviceSend.rawName, MACH_PORT_RIGHT_SEND, &during), KERN_SUCCESS)
    XCTAssertEqual(during, before + 1)
    message.ports[0].close()
    message.ports[0].close()
    var after: mach_port_urefs_t = 0
    XCTAssertEqual(mach_port_get_refs(
      mach_task_self_, serviceSend.rawName, MACH_PORT_RIGHT_SEND, &after), KERN_SUCCESS)
    XCTAssertEqual(after, before)
  }

  func testNoSendersNotificationArrivesWhenTheLastSendRightDies() throws {
    let service = try HostPort.receive()
    let notifications = try HostPort.receive()
    do {
      let send = try service.makeSend()
      try HostMachTransport.requestNotification(
        .noSenders(makeSendCount: 0), for: service, notifyOn: notifications)
      XCTAssertEqual(send.kind, .send)
    }

    let message = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    guard case .noSenders = message.notification else {
      XCTFail("expected a no-senders notification, got \(String(describing: message.notification))")
      return
    }
  }

  func testDeadNameNotificationArrivesWhenThePortDies() throws {
    var receiveName: mach_port_t = 0
    XCTAssertEqual(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &receiveName), KERN_SUCCESS)
    XCTAssertEqual(mach_port_insert_right(
      mach_task_self_, receiveName, receiveName, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)), KERN_SUCCESS)
    var receiveOwned = true
    defer {
      if receiveOwned {
        _ = mach_port_mod_refs(mach_task_self_, receiveName, MACH_PORT_RIGHT_RECEIVE, -1)
      }
    }

    let notifications = try HostPort.receive()
    let send = HostPort(adopting: receiveName, kind: .send)
    try HostMachTransport.requestNotification(.deadName, for: send, notifyOn: notifications)
    XCTAssertEqual(mach_port_mod_refs(
      mach_task_self_, receiveName, MACH_PORT_RIGHT_RECEIVE, -1), KERN_SUCCESS)
    receiveOwned = false

    let message = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.notification, .deadName(port: send.rawName))
  }

  func testSendPossibleNotificationCanFireImmediately() throws {
    let service = try HostPort.receive()
    let notifications = try HostPort.receive()
    let send = try service.makeSend()
    try HostMachTransport.requestNotification(
      .sendPossible(armWhenPossible: true), for: send, notifyOn: notifications)

    let message = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.notification, .sendPossible(port: send.rawName))
  }

  func testPortDestroyedNotificationReturnsItsReceiveRight() throws {
    let notifications = try HostPort.receive()
    var observedName: UInt32 = 0
    do {
      let observed = try HostPort.receive()
      observedName = observed.rawName
      XCTAssertEqual(mach_port_insert_right(
        mach_task_self_, observed.rawName, observed.rawName,
        mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)), KERN_SUCCESS)
      try HostMachTransport.requestNotification(.portDestroyed, for: observed, notifyOn: notifications)
    }
    defer {
      if observedName != 0 {
        _ = mach_port_mod_refs(mach_task_self_, observedName, MACH_PORT_RIGHT_SEND, -1)
      }
    }

    let message = try HostMachTransport.receiveComplex(
      on: notifications, maximumPayloadBytes: 0, maximumPortDescriptors: 1,
      timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.notification, .portDestroyed)
    XCTAssertEqual(message.ports.count, 1)
    XCTAssertEqual(message.ports[0].kind, .receive)
    let returned = try message.ports[0].adoptPort()
    XCTAssertEqual(returned.kind, .receive)
    XCTAssertEqual(returned.rawName, observedName)
  }

  func testCancelledSendRightNotificationDoesNotFire() throws {
    var receiveName: mach_port_t = 0
    XCTAssertEqual(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &receiveName), KERN_SUCCESS)
    XCTAssertEqual(mach_port_insert_right(
      mach_task_self_, receiveName, receiveName, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)), KERN_SUCCESS)
    var receiveOwned = true
    defer {
      if receiveOwned {
        _ = mach_port_mod_refs(mach_task_self_, receiveName, MACH_PORT_RIGHT_RECEIVE, -1)
      }
    }

    let notifications = try HostPort.receive()
    let send = HostPort(adopting: receiveName, kind: .send)
    try HostMachTransport.requestNotification(.deadName, for: send, notifyOn: notifications)
    try HostMachTransport.cancelSendRightNotification(for: send)
    XCTAssertEqual(mach_port_mod_refs(
      mach_task_self_, receiveName, MACH_PORT_RIGHT_RECEIVE, -1), KERN_SUCCESS)
    receiveOwned = false

    let cancellation = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(cancellation.notification, .sendOnce)
    XCTAssertThrowsError(try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 150))
  }

  func testCancelledNoSendersNotificationDoesNotFire() throws {
    let service = try HostPort.receive()
    let notifications = try HostPort.receive()
    do {
      let send = try service.makeSend()
      try HostMachTransport.requestNotification(
        .noSenders(makeSendCount: 0), for: service, notifyOn: notifications)
      try HostMachTransport.cancelNoSendersNotification(for: service)
      XCTAssertEqual(send.kind, .send)
    }

    let cancellation = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(cancellation.notification, .sendOnce)
    XCTAssertThrowsError(try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 150))
  }

  func testUnusedSendOnceReplyRaisesMachSendOnceNotification() throws {
    let server = try HostPort.receive()
    let serverSend = try server.makeSend()
    let clientReply = try HostPort.receive()
    let request: [UInt8] = [1, 2, 3, 4]
    try request.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 81, to: serverSend, replyOn: clientReply)
    }
    let incoming = try HostMachTransport.receiveSimple(
      on: server, maximumPayloadBytes: 8, timeoutMilliseconds: 1_000)
    let reply = try XCTUnwrap(incoming.reply)

    reply.cancel()

    let message = try HostMachTransport.receiveSimple(
      on: clientReply, maximumPayloadBytes: 8, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.notification, .sendOnce)
    XCTAssertTrue(message.payload.isEmpty)
  }

  func testNotificationRequestsValidateRightKinds() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    XCTAssertThrowsError(try HostMachTransport.requestNotification(
      .noSenders(makeSendCount: 0), for: send, notifyOn: receive))
    XCTAssertThrowsError(try HostMachTransport.requestNotification(
      .deadName, for: receive, notifyOn: receive))
    XCTAssertThrowsError(try HostMachTransport.requestNotification(
      .deadName, for: send, notifyOn: send))
  }

  func testGuardedMoveTransfersUnguardedReceiveRight() throws {
    let destination = try HostPort.receive()
    let destinationSend = try destination.makeSend()
    let transferred = try HostPort.receive()
    let payloadStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 1)
    defer { payloadStorage.deallocate() }
    for (index, byte) in [UInt8]([3, 1, 4, 1]).enumerated() { payloadStorage[index] = byte }
    try HostMachTransport.sendMovingReceive(
      payload: UnsafeRawBufferPointer(payloadStorage), id: 101, to: destinationSend,
      receive: transferred, timeoutMilliseconds: 1_000)

    let message = try HostMachTransport.receiveComplex(
      on: destination, maximumPayloadBytes: 4, maximumPortDescriptors: 1,
      timeoutMilliseconds: 1_000, acceptGuardedPortDescriptors: true)
    XCTAssertEqual(message.payload, [3, 1, 4, 1])
    XCTAssertEqual(message.descriptors.count, 1)
    guard case .guardedPort(let descriptor) = message.descriptors[0] else {
      XCTFail("expected a guarded port descriptor")
      return
    }
    XCTAssertEqual(descriptor.kind, .receive)
    XCTAssertEqual(descriptor.guardContext, 0)
    XCTAssertTrue(descriptor.guardFlags?.contains(.unguardedOnSend) == true)
    XCTAssertFalse(descriptor.guardFlags?.contains(.immovableReceive) == true)

    let received = try descriptor.adoptPort()
    let sendBack = try received.makeSend()
    let answer: [UInt8] = [2, 7, 1, 8]
    try answer.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 102, to: sendBack)
    }
    let loopback = try HostMachTransport.receiveSimple(
      on: received, maximumPayloadBytes: 4, timeoutMilliseconds: 1_000)
    XCTAssertEqual(loopback.payload, answer)
  }

  func testGuardedReceiveRejectsMovableMoveBeforeSending() throws {
    let destination = try HostPort.receive()
    let destinationSend = try destination.makeSend()
    let transferred = try HostPort.guardedReceive(context: 0x7461_7277_696e_0003)
    let payloadStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 1)
    defer { payloadStorage.deallocate() }
    for (index, byte) in [UInt8]([6, 0, 2, 5]).enumerated() { payloadStorage[index] = byte }
    do {
      try HostMachTransport.sendMovingReceive(
        payload: UnsafeRawBufferPointer(payloadStorage), id: 104, to: destinationSend,
        receive: transferred, timeoutMilliseconds: 1_000)
      XCTFail("a movable transfer of a guarded receive right must be rejected locally")
    } catch {
      XCTAssertEqual((error as? HostError)?.code, EINVAL)
    }
  }

  func testGuardedReceiveMovesIntoImmovableGuardedOwnership() throws {
    do {
      let strictReceive = try HostPort.guardedReceive(
        context: 0x7461_7277_696e_0001, strict: true, immovable: true)
      XCTAssertEqual(strictReceive.kind, .receive)
    }

    let destination = try HostPort.receive()
    let destinationSend = try destination.makeSend()
    let context: UInt64 = 0x7461_7277_696e_0002
    let transferred = try HostPort.guardedReceive(context: context)
    let payloadStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 1)
    defer { payloadStorage.deallocate() }
    for (index, byte) in [UInt8]([5, 8, 13, 21]).enumerated() { payloadStorage[index] = byte }
    try HostMachTransport.sendMovingReceive(
      payload: UnsafeRawBufferPointer(payloadStorage), id: 103, to: destinationSend,
      receive: transferred, immovableReceive: true, timeoutMilliseconds: 1_000)

    let message = try HostMachTransport.receiveComplex(
      on: destination, maximumPayloadBytes: 4, maximumPortDescriptors: 1,
      timeoutMilliseconds: 1_000, acceptGuardedPortDescriptors: true)
    guard case .guardedPort(let descriptor) = message.descriptors[0] else {
      XCTFail("expected a guarded port descriptor")
      return
    }
    XCTAssertTrue(descriptor.guardFlags?.contains(.immovableReceive) == true)
    XCTAssertFalse(descriptor.guardFlags?.contains(.unguardedOnSend) == true)
    let receivedContext = try XCTUnwrap(descriptor.guardContext)
    let received = try descriptor.adoptPort()
    XCTAssertEqual(received.guardContext, receivedContext)
  }

  func testPortSetReceivesThroughMember() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let set = try HostPortSet()
    try set.insert(receive)
    let bytes: [UInt8] = [8, 6, 4, 2]
    try bytes.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 55, to: send)
    }

    let message = try set.receiveSimple(maximumPayloadBytes: 32, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.id, 55)
    XCTAssertEqual(message.payload, bytes)
    XCTAssertEqual(message.destination, receive.rawName)
    try set.remove(receive)
  }

  func testNotificationIdentifierCollisionKeepsOrdinaryMessage() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let bytes: [UInt8] = [3, 1, 4, 1]
    try bytes.withUnsafeBytes {
      // 70 is the kernel's no-senders notification identifier. Mach does not
      // reserve it to kernel-originated messages.
      try HostMachTransport.sendSimple(payload: $0, id: 70, to: send)
    }

    let message = try HostMachTransport.receiveSimple(
      on: receive, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.id, 70)
    XCTAssertEqual(message.payload, bytes)
    XCTAssertNil(message.notification)
  }

  func testDeferredSendPossibleNotificationFollowsFailedSend() throws {
    let service = try HostPort.receive()
    let send = try service.makeSend()
    let notifications = try HostPort.receive()
    try HostMachTransport.requestNotification(
      .sendPossible(armWhenPossible: false), for: send, notifyOn: notifications)
    XCTAssertThrowsError(
      try HostMachTransport.receiveSimple(
        on: notifications, maximumPayloadBytes: 0, timeoutMilliseconds: 20))

    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    // Newly allocated Mach ports have the basic queue limit of five. Fill it
    // before arming so the result is independent of scheduler timing.
    for index in 0..<5 {
      try HostMachTransport.sendSimple(payload: empty, id: 900 + Int32(index), to: send)
    }
    XCTAssertThrowsError(
      try HostMachTransport.sendSimple(payload: empty, id: 905, to: send, timeoutMilliseconds: 0))
    XCTAssertThrowsError(
      try HostMachTransport.sendSimple(
        payload: empty, id: 906, to: send, timeoutMilliseconds: 0,
        armSendPossibleNotification: true))

    _ = try HostMachTransport.receiveSimple(
      on: service, maximumPayloadBytes: 0, timeoutMilliseconds: 1_000)
    let message = try HostMachTransport.receiveSimple(
      on: notifications, maximumPayloadBytes: 16, timeoutMilliseconds: 1_000)
    XCTAssertEqual(message.notification, .sendPossible(port: send.rawName))
  }

  func testConstructedQueueLimitBoundsBackpressure() throws {
    let service = try HostPort.receive(queueLimit: 1)
    let send = try service.makeSend()
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    try HostMachTransport.sendSimple(payload: empty, id: 940, to: send, timeoutMilliseconds: 1_000)
    XCTAssertThrowsError(
      try HostMachTransport.sendSimple(payload: empty, id: 941, to: send, timeoutMilliseconds: 0))
    _ = try HostMachTransport.receiveSimple(
      on: service, maximumPayloadBytes: 0, timeoutMilliseconds: 1_000)
    try HostMachTransport.sendSimple(payload: empty, id: 942, to: send, timeoutMilliseconds: 0)
    XCTAssertEqual(try service.queueLimit(), 1)
  }

  func testQueueLimitMutationAppliesToSubsequentSends() throws {
    let service = try HostPort.receive(queueLimit: 1)
    let send = try service.makeSend()
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    try HostMachTransport.sendSimple(payload: empty, id: 950, to: send, timeoutMilliseconds: 1_000)
    try service.setQueueLimit(2)
    try HostMachTransport.sendSimple(payload: empty, id: 951, to: send, timeoutMilliseconds: 0)
    XCTAssertThrowsError(
      try HostMachTransport.sendSimple(payload: empty, id: 952, to: send, timeoutMilliseconds: 0))
    XCTAssertEqual(try service.queueLimit(), 2)
  }

  func testQueueLimitOperationsRequireAReceiveRight() throws {
    let service = try HostPort.receive()
    let send = try service.makeSend()
    XCTAssertThrowsError(try send.queueLimit())
    XCTAssertThrowsError(try send.setQueueLimit(1))
  }
}
#endif
