import Darwin
import Dispatch
import TarwinABI
import TarwinGateTransport
import TarwinHostedGate
import Testing

@Test func receivePhaseFailuresRetireThePortAndSendPhaseFailuresKeepIt() {
  #expect(GateReplyPort.replyOutstanding(after: .mach(MACH_RCV_TIMED_OUT)))
  #expect(GateReplyPort.replyOutstanding(after: .mach(MACH_RCV_INTERRUPTED)))
  #expect(GateReplyPort.replyOutstanding(after: .mach(MACH_RCV_PORT_DIED)))
  #expect(GateReplyPort.replyOutstanding(after: .invalidMessage))
  #expect(!GateReplyPort.replyOutstanding(after: .mach(MACH_SEND_TIMED_OUT)))
  #expect(!GateReplyPort.replyOutstanding(after: .mach(MACH_SEND_INVALID_DEST)))
  #expect(!GateReplyPort.replyOutstanding(after: .mach(MACH_SEND_INTERRUPTED)))
  #expect(!GateReplyPort.replyOutstanding(after: .spentReply))
}

@Test func lateAnswerNeverAnswersTheNextCall() throws {
  var gate: mach_port_t = 0
  try #require(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &gate) == KERN_SUCCESS)
  defer { _ = mach_port_mod_refs(mach_task_self_, gate, MACH_PORT_RIGHT_RECEIVE, -1) }
  try #require(mach_port_insert_right(
    mach_task_self_, gate, gate, UInt32(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS)
  defer { _ = mach_port_deallocate(mach_task_self_, gate) }
  let ports = try GatePortSet()
  try #require(ports.insert(gate) == KERN_SUCCESS)
  defer { _ = ports.remove(gate) }

  let server = DispatchSemaphore(value: 0)
  let releaseFirst = DispatchSemaphore(value: 0)
  DispatchQueue.global().async {
    defer { server.signal() }
    guard case .success(let first) = ports.receive(timeout: 3_000) else {
      Issue.record("server never received the first request")
      return
    }
    // The first answer is held back past the client's timeout and sent into
    // what must by then be a retired port.
    #expect(releaseFirst.wait(timeout: .now() + .seconds(3)) == .success)
    _ = first.reply.send(GateReply(result: CallResult(first: 1)))
    guard case .success(let second) = ports.receive(timeout: 3_000) else {
      Issue.record("server never received the second request")
      return
    }
    _ = second.reply.send(GateReply(result: CallResult(first: 2)))
  }

  let owner = try GateReplyPort()
  let first = GateRequest(threadID: 1, number: 7, arguments: CallRegisters())
  switch owner.call(first, on: gate, timeout: 100) {
  case .failure(.mach(MACH_RCV_TIMED_OUT)): break
  case let other:
    releaseFirst.signal()
    Issue.record("the first call ended as \(other), not a receive timeout")
    return
  }
  // The timed-out call is still owed its answer, so the port it would arrive
  // on is retired; the owner allocates lazily rather than inside the failure.
  #expect(owner.port == 0)
  releaseFirst.signal()

  let second = GateRequest(threadID: 1, number: 7, arguments: CallRegisters())
  let reply = owner.call(second, on: gate, timeout: 3_000)
  #expect(try reply.get().result.first == 2)
  #expect(owner.port != 0)
  #expect(server.wait(timeout: .now() + .seconds(3)) == .success)
}

@Test func failedSendKeepsThePort() throws {
  // A dead gate refuses the request in its send phase; no answer is owed and
  // the thread's port survives to serve the next call without an allocation.
  var dead: mach_port_t = 0
  try #require(mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &dead) == KERN_SUCCESS)
  try #require(mach_port_insert_right(
    mach_task_self_, dead, dead, UInt32(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS)
  _ = mach_port_mod_refs(mach_task_self_, dead, MACH_PORT_RIGHT_RECEIVE, -1)
  defer { _ = mach_port_deallocate(mach_task_self_, dead) }

  let owner = try GateReplyPort()
  let portBefore = owner.port
  let request = GateRequest(threadID: 1, number: 7, arguments: CallRegisters())
  if case .success = owner.call(request, on: dead, timeout: 100) {
    Issue.record("a call to a dead gate succeeded")
  }
  #expect(owner.port == portBefore)
}
