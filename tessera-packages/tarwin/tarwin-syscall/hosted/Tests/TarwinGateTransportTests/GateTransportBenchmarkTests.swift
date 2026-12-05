import Darwin
import TarwinABI
import TarwinGateTransport
import TarwinHostedGate
import Testing

private func benchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func makeBenchmarkReceivePort() throws -> mach_port_t {
  var port: mach_port_t = 0
  let result = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port)
  try #require(result == KERN_SUCCESS)
  return port
}

private func dropBenchmarkPort(_ port: mach_port_t) {
  _ = mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
}

/// The split gate exchange must stay direct however many unrelated endpoints
/// share the receiving port set: encoding, validation and reply ownership are
/// fixed-size operations over the one message and never scans of the set.
@Test func splitPhaseRoundTripCostDoesNotGrowWithPortSetPopulation() throws {
  func measure(_ population: Int) throws -> Double {
    let gate = try makeBenchmarkReceivePort()
    defer { dropBenchmarkPort(gate) }
    try #require(mach_port_insert_right(
      mach_task_self_, gate, gate, UInt32(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS)
    defer { _ = mach_port_deallocate(mach_task_self_, gate) }
    let ports = try GatePortSet()
    try #require(ports.insert(gate) == KERN_SUCCESS)
    var members: [mach_port_t] = []
    defer {
      for member in members {
        _ = ports.remove(member)
        dropBenchmarkPort(member)
      }
      _ = ports.remove(gate)
    }
    if population > 1 {
      for _ in 1..<population {
        let member = try makeBenchmarkReceivePort()
        try #require(ports.insert(member) == KERN_SUCCESS)
        members.append(member)
      }
    }
    let replyPort = try makeBenchmarkReceivePort()
    defer { dropBenchmarkPort(replyPort) }

    let batches = 7
    let rounds = 200
    var best = UInt64.max
    for _ in 0..<batches {
      let start = benchmarkNanoseconds()
      for round in 0..<rounds {
        let word = UInt64(round &+ 1)
        let request = GateRequest(
          threadID: word, number: 7, arguments: CallRegisters(word))
        try GateClient.send(request, on: gate, replyPort: replyPort, timeout: 1_000).get()
        let received = try ports.receive(timeout: 1_000).get()
        guard received.request.threadID == word else {
          Issue.record("split-phase transport changed the request")
          return .infinity
        }
        try received.reply.send(GateReply(result: CallResult(first: word))).get()
        let reply = try GateClient.receive(on: replyPort, timeout: 1_000).get()
        guard reply.result.first == word else {
          Issue.record("split-phase transport changed the reply")
          return .infinity
        }
      }
      best = min(best, benchmarkNanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  _ = try measure(16)
  let small = try measure(16)
  let large = try measure(256)
  print("split gate round trip: \(small) ns with 16 ports, \(large) ns with 256")
  #expect(large < small * 4)
}
