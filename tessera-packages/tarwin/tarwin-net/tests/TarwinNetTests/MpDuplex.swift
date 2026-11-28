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
}
