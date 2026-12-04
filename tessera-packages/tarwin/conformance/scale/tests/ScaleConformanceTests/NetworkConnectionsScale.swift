import TarwinTCP
import Testing

// Tarwin §34 massive-scale conformance over a transport connection
// population: thousands of TCP connections established at once, every one
// carrying verified traffic while the whole population remains open. Host
// component evidence; the on-target acceptance keys still require execution
// on Tarwin.

private struct CapturedTcpTransmit {
  var transmit: TcpTransmit
  var payload: [UInt8]
}

/// Fixed-storage connection harness. The storage sizes are deliberately
/// small: scale comes from the number of independent connection cores live
/// at once, not from one connection's buffering.
private final class TcpScaleConnection {
  let sendPointer: UnsafeMutableRawPointer
  let receivePointer: UnsafeMutableRawPointer
  let bitsPointer: UnsafeMutablePointer<UInt64>
  let recordsPointer: UnsafeMutablePointer<TcpFlightRecord>
  var core: TcpConnectionCore

  init(initialSequence: UInt32) {
    sendPointer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
    receivePointer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
    bitsPointer = UnsafeMutablePointer<UInt64>.allocate(capacity: 4)
    bitsPointer.initialize(repeating: 0, count: 4)
    recordsPointer = UnsafeMutablePointer<TcpFlightRecord>.allocate(capacity: 8)
    let emptyRecord = TcpFlightRecord(
      sequence: TcpSequenceNumber(0), payloadBytes: 1, firstSent: 0, lastSent: 0)
    recordsPointer.initialize(repeating: emptyRecord, count: 8)
    var configuration = TcpConnectionConfiguration()
    configuration.timestamps = false
    configuration.selectiveAcknowledgments = true
    configuration.accurateEcn = false
    configuration.noDelay = true
    guard
      let core = TcpConnectionCore(
        sendBytes: UnsafeMutableRawBufferPointer(start: sendPointer, count: 256),
        receiveBytes: UnsafeMutableRawBufferPointer(start: receivePointer, count: 256),
        receiveBits: UnsafeMutableBufferPointer(start: bitsPointer, count: 4),
        flightRecords: UnsafeMutableBufferPointer(start: recordsPointer, count: 8),
        initialSendSequence: TcpSequenceNumber(initialSequence),
        maximumSegmentSize: 64,
        configuration: configuration)
    else {
      fatalError("fixed-scale TCP connection storage was refused")
    }
    self.core = core
  }

  deinit {
    sendPointer.deallocate()
    receivePointer.deallocate()
    bitsPointer.deinitialize(count: 4)
    bitsPointer.deallocate()
    recordsPointer.deinitialize(count: 8)
    recordsPointer.deallocate()
  }

  private func capture(_ operation: (TcpEmitHandler) -> Void) -> [CapturedTcpTransmit] {
    var emitted: [CapturedTcpTransmit] = []
    operation { transmit, first, second in
      emitted.append(CapturedTcpTransmit(
        transmit: transmit, payload: Array(first) + Array(second)))
    }
    return emitted
  }

  func openActive(now: UInt64) -> [CapturedTcpTransmit] {
    capture { emit in
      _ = core.openActive(now: now, emit: emit)
    }
  }

  func openPassive(_ bytes: [UInt8], now: UInt64) -> (opened: Bool, emitted: [CapturedTcpTransmit]) {
    bytes.withUnsafeBufferPointer { raw in
      guard let view = TcpSegmentView(bytes: raw) else {
        fatalError("scale test constructed a malformed TCP SYN")
      }
      var opened = false
      let emitted = capture { emit in
        opened = core.openPassive(syn: view, ipMark: nil, now: now, emit: emit)
      }
      return (opened, emitted)
    }
  }

  func inputObserved(_ bytes: [UInt8], now: UInt64) -> (events: TcpConnectionEvents, emitted: [CapturedTcpTransmit]) {
    bytes.withUnsafeBufferPointer { raw in
      guard let view = TcpSegmentView(bytes: raw) else {
        fatalError("scale test constructed a malformed TCP segment")
      }
      var events = TcpConnectionEvents()
      let emitted = capture { emit in
        events = core.input(view, ipMark: nil, now: now, emit: emit)
      }
      return (events, emitted)
    }
  }

  func send(_ payload: [UInt8], now: UInt64) -> (accepted: Int, emitted: [CapturedTcpTransmit]) {
    payload.withUnsafeBufferPointer { bytes in
      var accepted = 0
      let emitted = capture { emit in
        accepted = core.send(bytes, now: now, emit: emit)
      }
      return (accepted, emitted)
    }
  }

  func receiveAvailable() -> [UInt8] {
    var output = [UInt8](repeating: 0, count: 256)
    let count = output.withUnsafeMutableBufferPointer { core.receive(into: $0) }
    output.removeSubrange(count..<output.count)
    return output
  }

  func close(now: UInt64) -> (closed: Bool, emitted: [CapturedTcpTransmit]) {
    var closed = false
    let emitted = capture { emit in
      closed = core.close(now: now, emit: emit)
    }
    return (closed, emitted)
  }
}

private func scaleTcpSegment(
  sequence: UInt32, acknowledgment: UInt32, flags: TcpFlags,
  payload: [UInt8] = [], options: TcpHeaderOptions = TcpHeaderOptions()
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 160)
  return payload.withUnsafeBufferPointer { payloadBytes in
    bytes.withUnsafeMutableBufferPointer { output in
      guard
        let length = tcpWriteSegment(
          into: output, sourcePort: 20_000, destinationPort: 10_000,
          sequence: TcpSequenceNumber(sequence), acknowledgment: TcpSequenceNumber(acknowledgment),
          flags: flags, window: 256, options: options, payload: payloadBytes)
      else { fatalError("scale test segment does not fit") }
      return Array(output[..<length])
    }
  }
}

private func wireFromTransmit(_ captured: CapturedTcpTransmit) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 256)
  return captured.payload.withUnsafeBufferPointer { payload in
    bytes.withUnsafeMutableBufferPointer { output in
      let transmit = captured.transmit
      guard
        let length = tcpWriteSegment(
          into: output, sourcePort: 20_000, destinationPort: 10_000,
          sequence: transmit.sequence, acknowledgment: transmit.acknowledgment,
          flags: transmit.flags, window: transmit.window,
          urgentPointer: transmit.urgentPointer, options: transmit.options,
          payload: payload)
      else { fatalError("captured scale transmit does not fit on the wire") }
      return Array(output[..<length])
    }
  }
}

private func scaleSynAck(localInitial: UInt32, peerInitial: UInt32) -> [UInt8] {
  var options = TcpHeaderOptions()
  options.maximumSegmentSize = 64
  options.sackPermitted = true
  return scaleTcpSegment(
    sequence: peerInitial, acknowledgment: localInitial &+ 1,
    flags: [.syn, .ack], options: options)
}

@Test func thousandsOfTcpConnectionsCarryTrafficWhileAllRemainOpen() {
  let count = 2_048
  var connections: [TcpScaleConnection] = []
  connections.reserveCapacity(count)

  // Open the whole population before the first handshake answer. Every SYN
  // uses its own sequence number, and every connection must stay independent
  // while thousands of others are in SYN-SENT beside it.
  var openFailures = 0
  for index in 0..<count {
    let localInitial = UInt32(10_000 + index * 1_024)
    let connection = TcpScaleConnection(initialSequence: localInitial)
    let syn = connection.openActive(now: 1_000)
    if connection.core.state != .synSent || syn.count != 1
      || !syn[0].transmit.flags.contains(.syn)
      || syn[0].transmit.sequence != TcpSequenceNumber(localInitial)
    {
      openFailures += 1
    }
    connections.append(connection)
  }
  #expect(openFailures == 0)
  #expect(connections.count == count)

  // Establish every connection. The population remains simultaneously open:
  // no connection is closed to make room for the next one.
  var establishFailures = 0
  for (index, connection) in connections.enumerated() {
    let localInitial = UInt32(10_000 + index * 1_024)
    let peerInitial = UInt32(5_000_000 + index * 1_024)
    let result = connection.inputObserved(
      scaleSynAck(localInitial: localInitial, peerInitial: peerInitial), now: 2_000)
    if !result.events.becameEstablished || connection.core.state != .established {
      establishFailures += 1
    }
    if result.emitted.last?.transmit.acknowledgment != TcpSequenceNumber(peerInitial + 1) {
      establishFailures += 1
    }
  }
  #expect(establishFailures == 0)

  // Send distinct bytes on every connection before any acknowledgement is
  // input: all 2,048 connections carry in-flight traffic at once. A
  // cross-connection sequence or buffer leak shows up either as wrong emitted
  // payload bytes or as a wrong in-flight count after the exact ACKs.
  var trafficFailures = 0
  for (index, connection) in connections.enumerated() {
    let localInitial = UInt32(10_000 + index * 1_024)
    let payload = (0..<8).map { UInt8((index + $0 * 31) & 0xff) }
    let sent = connection.send(payload, now: UInt64(3_000 + index))
    if sent.accepted != payload.count || sent.emitted.isEmpty {
      trafficFailures += 1
    } else {
      if sent.emitted[0].payload != payload { trafficFailures += 1 }
      if sent.emitted[0].transmit.sequence != TcpSequenceNumber(localInitial + 1) {
        trafficFailures += 1
      }
    }
    if connection.core.bytesInFlight != payload.count { trafficFailures += 1 }
  }
  // While the second loop begins, every connection in the population still
  // has its payload unacknowledged. This is the simultaneous-traffic point of
  // the case, not a sequence of one-at-a-time ping-pongs.
  #expect(connections.allSatisfy { $0.core.bytesInFlight == 8 })
  for (index, connection) in connections.enumerated() {
    let localInitial = UInt32(10_000 + index * 1_024)
    let peerInitial = UInt32(5_000_000 + index * 1_024)
    let acknowledgment = localInitial &+ 1 &+ 8
    let ack = scaleTcpSegment(
      sequence: peerInitial &+ 1, acknowledgment: acknowledgment, flags: [.ack])
    let ackResult = connection.inputObserved(ack, now: UInt64(4_000 + index))
    if ackResult.events.malformed || connection.core.bytesInFlight != 0
      || connection.core.bufferedSendBytes != 0
    {
      trafficFailures += 1
    }
  }
  #expect(trafficFailures == 0)
  #expect(connections.allSatisfy { $0.core.state == .established })

  // Close half the population. Closing thousands of connections must neither
  // dispatch FIN state into their neighbors nor make the survivors unusable.
  var closeFailures = 0
  for (index, connection) in connections.enumerated() where index % 2 == 0 {
    let close = connection.close(now: UInt64(5_000 + index))
    if !close.closed || !close.emitted.contains(where: { $0.transmit.flags.contains(.fin) }) {
      closeFailures += 1
    }
    if connection.core.state != .finWait1 && connection.core.state != .closing {
      closeFailures += 1
    }
  }
  #expect(closeFailures == 0)
  for (index, connection) in connections.enumerated() where index % 2 == 1 {
    if connection.core.state != .established { closeFailures += 1 }
    let survivorPayload: [UInt8] = [UInt8(index & 0xff), 0xa5, 0x5a, 0xff]
    let sent = connection.send(survivorPayload, now: UInt64(6_000 + index))
    if sent.accepted != survivorPayload.count || sent.emitted.isEmpty { closeFailures += 1 }
  }
  #expect(closeFailures == 0)
}

@Test func thousandsOfTcpConnectionPairsExchangeTrafficInBothDirectionsAtOnce() {
  // Full two-endpoint connections: 1,024 client/server pairs, 2,048
  // transport cores live at once. Every handshake completes before traffic,
  // then both directions of every connection carry independent in-flight
  // payload before either direction is delivered.
  let pairCount = 1_024
  var clients: [TcpScaleConnection] = []
  var servers: [TcpScaleConnection] = []
  clients.reserveCapacity(pairCount)
  servers.reserveCapacity(pairCount)

  var handshakeFailures = 0
  for index in 0..<pairCount {
    let clientInitial = UInt32(100_000 + index * 4_096)
    let serverInitial = UInt32(10_000_000 + index * 4_096)
    let client = TcpScaleConnection(initialSequence: clientInitial)
    let server = TcpScaleConnection(initialSequence: serverInitial)

    let syn = client.openActive(now: 10_000)
    if syn.count != 1 || client.core.state != .synSent { handshakeFailures += 1 }
    let passive = server.openPassive(wireFromTransmit(syn[0]), now: 10_100)
    if !passive.opened || server.core.state != .synReceived || passive.emitted.count != 1 {
      handshakeFailures += 1
    }

    let clientAnswer = client.inputObserved(
      wireFromTransmit(passive.emitted[0]), now: 10_200)
    if !clientAnswer.events.becameEstablished || client.core.state != .established
      || clientAnswer.emitted.isEmpty
    {
      handshakeFailures += 1
    }
    let serverAnswer = server.inputObserved(
      wireFromTransmit(clientAnswer.emitted[clientAnswer.emitted.count - 1]), now: 10_300)
    if server.core.state != .established || serverAnswer.events.malformed {
      handshakeFailures += 1
    }

    // Each endpoint's sequence state is its own: neither initial sequence nor
    // acknowledgment edge may be borrowed from the other member of the pair.
    if client.core.initialSendSequence != TcpSequenceNumber(clientInitial)
      || server.core.initialSendSequence != TcpSequenceNumber(serverInitial)
    {
      handshakeFailures += 1
    }
    clients.append(client)
    servers.append(server)
  }
  #expect(handshakeFailures == 0)
  #expect(clients.allSatisfy { $0.core.state == .established })
  #expect(servers.allSatisfy { $0.core.state == .established })

  var clientWires: [[UInt8]] = []
  var serverWires: [[UInt8]] = []
  var clientPayloads: [[UInt8]] = []
  var serverPayloads: [[UInt8]] = []
  clientWires.reserveCapacity(pairCount)
  serverWires.reserveCapacity(pairCount)
  clientPayloads.reserveCapacity(pairCount)
  serverPayloads.reserveCapacity(pairCount)

  var sendFailures = 0
  for index in 0..<pairCount {
    let clientPayload = (0..<12).map { UInt8((index + $0 * 17) & 0xff) }
    let serverPayload = (0..<12).map { UInt8((255 &- index &- $0 * 13) & 0xff) }
    let clientSent = clients[index].send(clientPayload, now: UInt64(20_000 + index))
    let serverSent = servers[index].send(serverPayload, now: UInt64(20_000 + index))
    if clientSent.accepted != clientPayload.count || clientSent.emitted.count != 1
      || serverSent.accepted != serverPayload.count || serverSent.emitted.count != 1
    {
      sendFailures += 1
    } else {
      if clientSent.emitted[0].payload != clientPayload
        || serverSent.emitted[0].payload != serverPayload
      {
        sendFailures += 1
      }
      clientWires.append(wireFromTransmit(clientSent.emitted[0]))
      serverWires.append(wireFromTransmit(serverSent.emitted[0]))
      clientPayloads.append(clientPayload)
      serverPayloads.append(serverPayload)
    }
  }
  #expect(sendFailures == 0)
  #expect(clients.allSatisfy { $0.core.bytesInFlight == 12 })
  #expect(servers.allSatisfy { $0.core.bytesInFlight == 12 })

  // Deliver both directions after the whole population has gone in flight.
  // Receive order and byte identity must remain pair-local across all 2,048
  // endpoints.
  var deliveryFailures = 0
  for index in 0..<pairCount {
    let serverInput = servers[index].inputObserved(clientWires[index], now: UInt64(30_000 + index))
    let clientInput = clients[index].inputObserved(serverWires[index], now: UInt64(30_000 + index))
    if !serverInput.events.dataAvailable || !clientInput.events.dataAvailable {
      deliveryFailures += 1
    }
    if servers[index].receiveAvailable() != clientPayloads[index] { deliveryFailures += 1 }
    if clients[index].receiveAvailable() != serverPayloads[index] { deliveryFailures += 1 }
  }
  #expect(deliveryFailures == 0)
}

@Test func tcpConnectionPopulationRetransmitsIndependentlyAtScale() {
  let count = 1_024
  var connections: [TcpScaleConnection] = []
  connections.reserveCapacity(count)
  for index in 0..<count {
    connections.append(TcpScaleConnection(initialSequence: UInt32(100_000 + index * 256)))
  }

  // Every connection retransmits its own unacknowledged SYN at its own due
  // time. No shared timer cursor may drop or duplicate one member of the
  // population.
  var retransmissionFailures = 0
  for (index, connection) in connections.enumerated() {
    _ = connection.openActive(now: UInt64(index))
    guard case let .retransmissionTimeout(deadline) = connection.core.lossTimer(now: UInt64(index))
    else {
      retransmissionFailures += 1
      continue
    }
    let emitted = connection.captureForTimerTest(deadline: deadline)
    let initial = TcpSequenceNumber(UInt32(100_000 + index * 256))
    if !emitted.contains(where: {
      $0.transmit.flags.contains(.syn) && $0.transmit.sequence == initial
    }) {
      retransmissionFailures += 1
    }
    if connection.core.state != .synSent { retransmissionFailures += 1 }
  }
  #expect(retransmissionFailures == 0)
}

private extension TcpScaleConnection {
  func captureForTimerTest(deadline: UInt64) -> [CapturedTcpTransmit] {
    var emitted: [CapturedTcpTransmit] = []
    _ = core.timer(.retransmissionTimeout(deadline: deadline), now: deadline) {
      transmit, first, second in
      emitted.append(CapturedTcpTransmit(
        transmit: transmit, payload: Array(first) + Array(second)))
    }
    return emitted
  }
}
