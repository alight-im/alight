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
    XCTAssertNotNil(message.sequenceNumber)
  }

  func testSendRejectsPayloadMachCannotRepresent() throws {
    let receive = try HostPort.receive()
    let send = try receive.makeSend()
    let bytes: [UInt8] = [1, 2, 3]
    XCTAssertThrowsError(try bytes.withUnsafeBytes {
      try HostMachTransport.sendSimple(payload: $0, id: 9, to: send)
    })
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
}
#endif
