import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Two-ended MPTCP session over a wire loopback: real client connection,
/// real listener-admitted server connection, pipes at both ends, bytes
/// crossing as encoded packets in both directions. TcpConnection is
/// noncopyable, so the whole duplex lives in one test body.
final class MpDuplexTests: XCTestCase {
  func testDuplexDataBothDirections() {
    let clientKey: UInt64 = 0x1111_2222_3333_4444
    let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
    let clientIp: [UInt8] = [192, 0, 2, 1]
    let serverIp: [UInt8] = [192, 0, 2, 2]
    final class Wire {
      var clientToServer: [[UInt8]] = []
      var serverToClient: [[UInt8]] = []
    }
    let wire = Wire()
    let clientPath = TcpPath(
      local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
    var client = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)!
    var listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 65536, multipathKeys: { serverKey })!
    XCTAssertTrue(client.connect(at: 0) { wire.clientToServer.append($0); return true })
    let syn = tcpSegment(wire.clientToServer.removeFirst())!
    let serverPath = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500)!
    let r1 = listener.input(
      syn, path: serverPath, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    guard case .pending = r1 else { return XCTFail("syn not pending") }
    let synAck = tcpSegment(wire.serverToClient.removeFirst())!
    XCTAssertTrue(client.input(synAck, at: 2) { _ in true })
    _ = client.pump(at: 3) { wire.clientToServer.append($0); return true }
    guard !wire.clientToServer.isEmpty else { return XCTFail("no third ack") }
    let ack = tcpSegment(wire.clientToServer.removeFirst())!
    let r2 = listener.input(
      ack, path: serverPath, interface: 7, epoch: 9, at: 4, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    guard case .established(var server) = r2 else { return XCTFail("not established") }
    XCTAssertEqual(client.multipathOutcome, .capable(checksum: false))
    XCTAssertEqual(server.multipathOutcome, .capable(checksum: false))
    XCTAssertTrue(client.installScheduler())
    XCTAssertTrue(server.installScheduler())
    var clientPipe = MpPipe(
      session: MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 1))
    var serverPipe = MpPipe(
      session: MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 2))
    clientPipe.addSubflow(1, mss: 1000)
    serverPipe.addSubflow(1, mss: 1000)

    func exchange(at now: UInt64) {
      while !wire.clientToServer.isEmpty || !wire.serverToClient.isEmpty {
        if !wire.clientToServer.isEmpty {
          let segment = tcpSegment(wire.clientToServer.removeFirst())!
          XCTAssertTrue(server.input(segment, at: now) { _ in true })
          serverPipe.input(subflow: 1, connection: &server)
        }
        if !wire.serverToClient.isEmpty {
          let segment = tcpSegment(wire.serverToClient.removeFirst())!
          XCTAssertTrue(client.input(segment, at: now) { _ in true })
          clientPipe.input(subflow: 1, connection: &client)
        }
      }
    }

    // client writes 300 bytes — crosses as real encoded packets
    let payload = (0..<300).map { UInt8($0 % 251) }
    XCTAssertTrue(clientPipe.write(payload[...]))
    var moved = 0
    while moved < 300 {
      let n = clientPipe.service(subflow: 1, connection: &client, at: 10, limit: 1000) {
        wire.clientToServer.append($0)
        return true
      }
      if n == 0 { break }
      moved += n
      _ = client.pump(at: 10) { wire.clientToServer.append($0); return true }
      exchange(at: 11)
    }
    XCTAssertEqual(moved, 300)
    exchange(at: 12)
    XCTAssertEqual(serverPipe.readableBytes, 300)
    XCTAssertEqual(serverPipe.read(upTo: 300), payload)

    // server answers 200 bytes the other way
    let answer = (0..<200).map { UInt8(255 - $0 % 256) }
    XCTAssertTrue(serverPipe.write(answer[...]))
    var back = 0
    while back < 200 {
      let n = serverPipe.service(subflow: 1, connection: &server, at: 13, limit: 1000) {
        wire.serverToClient.append($0)
        return true
      }
      if n == 0 { break }
      back += n
      _ = server.pump(at: 13) { wire.serverToClient.append($0); return true }
      exchange(at: 14)
    }
    XCTAssertEqual(back, 200)
    exchange(at: 15)
    XCTAssertEqual(clientPipe.readableBytes, 200)
    XCTAssertEqual(clientPipe.read(upTo: 200), answer)
  }

  /// The full MPTCP shape: first subflow capable, second joined through
  /// the listener with HMAC validation both ways, scheduler spreading
  /// connection data across both subflows on real wire packets.
  func testJoinedSecondSubflowCarriesData() {
    let clientKey: UInt64 = 0x1111_2222_3333_4444
    let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
    let clientIp: [UInt8] = [192, 0, 2, 1]
    let serverIp: [UInt8] = [192, 0, 2, 2]
    let serverToken = mptcpToken(serverKey, sha256: TarwinNet.sha256)
    final class Wire {
      var clientToServer: [[UInt8]] = []
      var serverToClient: [[UInt8]] = []
    }
    let wire = Wire()
    var listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9, backlog: 8,
      receiveBytes: 65536, multipathKeys: { serverKey },
      multipathJoin: (
        lookup: { token in
          token == serverToken ? (localKey: serverKey, peerKey: clientKey) : nil
        },
        nonce: { 0x1234_5678 },
        addressId: 1
      ))!
    let serverPath1 = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500)!

    // first subflow: capable handshake
    var client1 = TcpConnection(
      path: TcpPath(local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!,
      initialSequence: 1000, receiveBytes: 65536, retries: 3, multipathKey: clientKey)!
    XCTAssertTrue(client1.connect(at: 0) { wire.clientToServer.append($0); return true })
    let syn = tcpSegment(wire.clientToServer.removeFirst())!
    guard case .pending = listener.input(
      syn, path: serverPath1, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    else { return XCTFail() }
    XCTAssertTrue(client1.input(tcpSegment(wire.serverToClient.removeFirst())!, at: 2) { _ in true })
    _ = client1.pump(at: 3) { wire.clientToServer.append($0); return true }
    let r2 = listener.input(
      tcpSegment(wire.clientToServer.removeFirst())!, path: serverPath1, interface: 7, epoch: 9,
      at: 4, permit: { _ in true }, initial: { (7000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    guard case .established(var server1) = r2 else { return XCTFail("subflow 1 not established") }
    XCTAssertEqual(server1.multipathOutcome, .capable(checksum: false))

    // second subflow: MP_JOIN through the same listener
    var clientSession = MpSession(
      role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 99)
    XCTAssertTrue(clientSession.setInitialLocalAddress(clientIp))
    // the client marks this subflow backup: it asks the server to prefer
    // other subflows for server-to-client data (RFC 8684 §3.2).
    guard let (joinMachine, joinAddrId) = clientSession.joinInitiator(localAddress: clientIp, backup: true)
    else { return XCTFail("no join nonce") }
    var client2 = TcpConnection(
      path: TcpPath(local: clientIp, remote: serverIp, localPort: 5001, remotePort: 80, mtu: 1500)!,
      initialSequence: 5000, receiveBytes: 65536, retries: 3, multipathJoin: joinMachine)!
    let serverPath2 = TcpPath(
      local: serverIp, remote: clientIp, localPort: 80, remotePort: 5001, mtu: 1500)!
    XCTAssertTrue(client2.connect(at: 5) { wire.clientToServer.append($0); return true })
    // the SYN must carry MP_JOIN, not MP_CAPABLE
    let joinSyn = tcpSegment(wire.clientToServer.removeFirst())!
    XCTAssertTrue(joinSyn.options.multipath.contains { $0.subtype == 1 })
    XCTAssertFalse(joinSyn.options.multipath.contains { $0.subtype == 0 })
    guard case .pending = listener.input(
      joinSyn, path: serverPath2, interface: 7, epoch: 9, at: 6, permit: { _ in true },
      initial: { (9000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    else { return XCTFail("join syn not pending") }
    XCTAssertTrue(client2.input(tcpSegment(wire.serverToClient.removeFirst())!, at: 7) { _ in true })
    guard case .joined = client2.multipathJoinOutcome else {
      return XCTFail("initiator did not validate responder proof")
    }
    _ = client2.pump(at: 8) { wire.clientToServer.append($0); return true }
    let r3 = listener.input(
      tcpSegment(wire.clientToServer.removeFirst())!, path: serverPath2, interface: 7, epoch: 9,
      at: 9, permit: { _ in true }, initial: { (9000, nil) }, canPromote: { true },
      emit: { _, bytes in wire.serverToClient.append(bytes); return true })
    guard case .established(var server2) = r3 else { return XCTFail("subflow 2 not established") }
    XCTAssertTrue(server2.pump(at: 9) { wire.serverToClient.append($0); return true })
    XCTAssertTrue(client2.input(tcpSegment(wire.serverToClient.removeFirst())!, at: 9) { _ in true })
    // admission surface: the validated join carries the peer's backup
    // request through listener into the accepted connection
    XCTAssertEqual(server2.multipathJoinPeerBackup, true)

    // arm both ends of both subflows for session data
    let clientIdsn = mptcpIdsn(clientKey, sha256: TarwinNet.sha256)
    let serverIdsn = mptcpIdsn(serverKey, sha256: TarwinNet.sha256)
    XCTAssertTrue(client1.installScheduler())
    XCTAssertTrue(server1.installScheduler())
    XCTAssertTrue(client2.armJoinedSubflow(localIdsn: clientIdsn, peerIdsn: serverIdsn, checksum: false))
    XCTAssertTrue(server2.armJoinedPassive(localIdsn: serverIdsn, peerIdsn: clientIdsn, checksum: false))
    XCTAssertTrue(client2.installScheduler())
    XCTAssertTrue(server2.installScheduler())

    var clientPipe = MpPipe(session: clientSession)
    var serverPipe = MpPipe(
      session: MpSession(role: .responder, localKey: serverKey, peerKey: clientKey, entropy: 2))
    clientPipe.addSubflow(1, mss: 1000)
    clientPipe.addSubflow(2, mss: 1000)
    serverPipe.addSubflow(1, mss: 1000)
    serverPipe.addSubflow(2, mss: 1000)

    // client writes 2000 bytes: scheduler must spread across both subflows.
    // Sized to fit both initial congestion windows — congestion dynamics
    // are the control-law tests' business, not the multipath proof's.
    let payload = (0..<2000).map { UInt8($0 % 239) }
    XCTAssertTrue(clientPipe.write(payload[...]))
    var wireSubflow1 = 0, wireSubflow2 = 0
    var moved = 0
    var rounds = 0
    while moved < 2000, rounds < 200 {
      rounds += 1
      var progress = false
      for (id, isFirst) in [(UInt64(1), true), (UInt64(2), false)] {
        if isFirst {
          let n = clientPipe.service(subflow: id, connection: &client1, at: 10 + UInt64(rounds), limit: 1000) {
            wire.clientToServer.append($0)
            return true
          }
          if n > 0 { moved += n; wireSubflow1 += n; progress = true }
        } else {
          let n = clientPipe.service(subflow: id, connection: &client2, at: 10 + UInt64(rounds), limit: 1000) {
            wire.clientToServer.append($0)
            return true
          }
          if n > 0 { moved += n; wireSubflow2 += n; progress = true }
        }
      }
      _ = client1.pump(at: 10 + UInt64(rounds)) { wire.clientToServer.append($0); return true }
      _ = client2.pump(at: 10 + UInt64(rounds)) { wire.clientToServer.append($0); return true }
      _ = server1.pump(at: 10 + UInt64(rounds)) { wire.serverToClient.append($0); return true }
      _ = server2.pump(at: 10 + UInt64(rounds)) { wire.serverToClient.append($0); return true }
      // deliver client packets to the right server subflow: the client
      // port discriminates — 5000 is subflow 1, 5001 subflow 2
      while !wire.clientToServer.isEmpty {
        let segment = tcpSegment(wire.clientToServer.removeFirst())!
        if segment.sourcePort == 5001 {
          let ok = server2.input(segment, at: 11) { _ in true }
          if !ok { print("DBG server2 reject seq \(segment.sequence) ack \(segment.ack) flags \(segment.flags) payload \(segment.payload.count)") }
          serverPipe.input(subflow: 2, connection: &server2)
        } else {
          let ok = server1.input(segment, at: 11) { _ in true }
          if !ok { print("DBG server1 reject seq \(segment.sequence) ack \(segment.ack) flags \(segment.flags) payload \(segment.payload.count)") }
          serverPipe.input(subflow: 1, connection: &server1)
        }
      }
      while !wire.serverToClient.isEmpty {
        let segment = tcpSegment(wire.serverToClient.removeFirst())!
        if segment.destinationPort == 5000 {
          let ok = client1.input(segment, at: 11) { _ in true }
          if !ok { print("DBG client1 reject seq \(segment.sequence) ack \(segment.ack) flags \(segment.flags) payload \(segment.payload.count)") }
          clientPipe.input(subflow: 1, connection: &client1)
        } else if segment.destinationPort == 5001 {
          let ok = client2.input(segment, at: 11) { _ in true }
          if !ok { print("DBG client2 reject seq \(segment.sequence) ack \(segment.ack) flags \(segment.flags) payload \(segment.payload.count)") }
          clientPipe.input(subflow: 2, connection: &client2)
        }
      }
      if !progress, wire.clientToServer.isEmpty { break }
    }
    XCTAssertEqual(moved, 2000)
    // both subflows carried data — the multipath proof
    XCTAssertGreaterThan(wireSubflow1, 0)
    XCTAssertGreaterThan(wireSubflow2, 0)
    XCTAssertEqual(serverPipe.readableBytes, 2000)
    XCTAssertEqual(serverPipe.read(upTo: 2000), payload)

    // composition application: the peer asked backup, the server's pipe
    // honors it — server-to-client data must avoid subflow 2 entirely
    if server2.multipathJoinPeerBackup == true { serverPipe.setBackup(2, true) }
    XCTAssertTrue(serverPipe.write([UInt8](repeating: 5, count: 500)[...]))
    var sf1 = 0, sf2 = 0
    for round in 0..<20 {
      let n1 = serverPipe.service(subflow: 1, connection: &server1, at: 300 + UInt64(round), limit: 1000) {
        wire.serverToClient.append($0)
        return true
      }
      let n2 = serverPipe.service(subflow: 2, connection: &server2, at: 300 + UInt64(round), limit: 1000) {
        wire.serverToClient.append($0)
        return true
      }
      sf1 += n1
      sf2 += n2
      if sf1 >= 500 { break }
    }
    XCTAssertEqual(sf1, 500)
    XCTAssertEqual(sf2, 0)
    _ = joinAddrId
  }
}
