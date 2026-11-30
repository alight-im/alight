import XCTest

@testable import TarwinNet

/// Packetdrill script model for the TCP conformance harness. This is the
/// packet/syscall notation, not a new wire format: timestamps and directions
/// come from Google's packetdrill language. The initial parser covers the
/// deterministic core used by the local conformance corpus; unsupported
/// syntax is rejected rather than interpreted loosely.
enum DrillAction {
  case packet(DrillPacket)
  case syscall(String)
}

struct DrillPacket {
  enum Direction { case inbound, outbound }
  let direction: Direction
  let flags: UInt8
  let sequence: UInt32
  let end: UInt32
  let payloadLength: Int
  let ack: UInt32?
  let window: UInt16?
}

struct DrillEvent {
  let time: Double
  let action: DrillAction
}

struct DrillScript {
  let events: [DrillEvent]
}

enum DrillParse {
  private static func flags(_ text: String) -> UInt8? {
    var out: UInt8 = 0
    for c in text {
      switch c {
      case "F": out |= 1
      case "S": out |= 2
      case "R": out |= 4
      case "P": out |= 8
      case ".": out |= 16
      case "-": break
      default: return nil
      }
    }
    return out
  }

  private static func sequence(_ text: String) -> (start: UInt32, end: UInt32, length: Int)? {
    guard let colon = text.firstIndex(of: ":"), let open = text.firstIndex(of: "("),
      let close = text.firstIndex(of: ")"), colon < open, open < close,
      let start = UInt32(text[..<colon]), let end = UInt32(text[text.index(after: colon)..<open]),
      let length = Int(text[text.index(after: open)..<close])
    else { return nil }
    return (start, end, length)
  }

  private static func time(_ text: String, previous: Double) -> Double? {
    if text == "*" { return previous }
    if text.hasPrefix("+"), let value = Double(text.dropFirst()) { return previous + value }
    return Double(text)
  }

  static func script(_ text: String) -> DrillScript? {
    var events: [DrillEvent] = []
    var now: Double = 0
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      var line = String(rawLine).trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("#") { continue }
      if let comment = line.range(of: " #") { line = String(line[..<comment.lowerBound]) }
      let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
      guard parts.count >= 2, let eventTime = time(parts[0], previous: now) else { return nil }
      now = eventTime
      let actionText = parts.dropFirst().joined(separator: " ")
      if actionText.hasPrefix("<") || actionText.hasPrefix(">") {
        guard parts.count >= 4 else { return nil }
        let direction: DrillPacket.Direction = parts[1] == "<" ? .inbound : .outbound
        guard let flags = flags(parts[2]), let seq = sequence(parts[3]) else { return nil }
        var ack: UInt32?, window: UInt16?
        var i = 4
        while i + 1 < parts.count {
          if parts[i] == "ack", let value = UInt32(parts[i + 1]) {
            ack = value
          } else if parts[i] == "win", let value = UInt16(parts[i + 1]) {
            window = value
          } else {
            return nil
          }
          i += 2
        }
        if i != parts.count { return nil }
        events.append(DrillEvent(time: eventTime, action: .packet(DrillPacket(
          direction: direction, flags: flags, sequence: seq.start, end: seq.end,
          payloadLength: seq.length, ack: ack, window: window))))
      } else {
        let known = [
          "socket(", "connect(", "write(", "read(", "close(", "bind(", "listen(",
          "accept(",
        ]
        guard known.contains(where: { actionText.hasPrefix($0) }) else { return nil }
        events.append(DrillEvent(time: eventTime, action: .syscall(actionText)))
      }
    }
    return events.isEmpty ? nil : DrillScript(events: events)
  }
}

/// Deterministic active-open packetdrill core over TcpConnection. Abstract
/// peer sequence zero maps to the fixture's peer ISS 70; abstract local zero
/// maps to ISS 1000. Every outbound packet is matched in emission order —
/// silent extra or missing packets are conformance failures, not noise.
final class DrillHarness {
  private var connection: TcpConnection?
  private var listener: TcpListener?
  private var emitted: [TcpSegment] = []
  private var outboundIndex = 0
  private let localBase: UInt32 = 1000
  private let peerBase: UInt32 = 70
  private(set) var failure: String?

  private func emit(_ bytes: [UInt8]) -> Bool {
    guard let segment = tcpSegment(bytes) else {
      failure = failure ?? "implementation emitted an undecodable TCP packet"
      return false
    }
    emitted.append(segment)
    return true
  }

  private func emitFrame(_ path: TcpPath, _ bytes: [UInt8]) -> Bool {
    emit(bytes)
  }

  private func integerArgument(_ text: String, ordinal: Int) -> Int? {
    let pieces = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard pieces.count > ordinal else { return nil }
    return Int(pieces[ordinal].prefix(while: { $0.isNumber }))
  }

  private func expectedResult(_ text: String) -> Int? {
    guard let equals = text.lastIndex(of: "=") else { return nil }
    return Int(text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces).prefix(while: {
      $0.isNumber
    }))
  }

  private func syscall(_ text: String, at now: UInt64) {
    if text.hasPrefix("listen(") {
      listener = TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096, control: .cubic)
      if listener == nil { failure = failure ?? "listen fixture was rejected" }
      return
    }
    if text.hasPrefix("connect(") {
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
        remotePort: 80, mtu: 1500)!
      connection = TcpConnection(
        path: path, initialSequence: localBase, receiveBytes: 4096, retries: 3, control: .cubic)
      guard connection?.connect(at: now, emit: emit) == true else {
        failure = failure ?? "connect did not emit"
        return
      }
      return
    }
    if text.hasPrefix("write("), let length = integerArgument(text, ordinal: 2) {
      let accepted = connection?.write(
        [UInt8](repeating: 0, count: length)[...], at: now, emit: emit) ?? 0
      let expected = expectedResult(text) ?? length
      if accepted != expected { failure = failure ?? "write accepted \(accepted), expected \(expected)" }
      return
    }
    if text.hasPrefix("close(") {
      guard connection?.finish(at: now, emit: emit) != nil else {
        failure = failure ?? "close before connect"
        return
      }
      return
    }
    if text.hasPrefix("read("), let length = integerArgument(text, ordinal: 2) {
      var copied = 0
      _ = connection?.read(upTo: length) { slice in
        copied += slice.count
        return true
      }
      let expected = expectedResult(text) ?? length
      if copied != expected { failure = failure ?? "read returned \(copied), expected \(expected)" }
      return
    }
    // socket/bind/listen/accept and option setup are endpoint-shape events;
    // the connection-level core treats them as ordering markers.
  }

  private func input(_ packet: DrillPacket, at now: UInt64) {
    let ack = packet.ack.map { localBase + $0 } ?? 0
    let bytes = wire(
      peerBase + packet.sequence, [UInt8](repeating: 0, count: packet.payloadLength),
      flags: packet.flags, ack: ack, window: packet.window ?? 4096)
    guard let segment = tcpSegment(bytes) else {
      failure = failure ?? "harness generated an invalid inbound packet"
      return
    }
    if connection != nil {
      _ = connection?.input(segment, at: now) { _ in true }
      _ = connection?.pump(at: now, emit: emit)
      return
    }
    guard listener != nil else {
      failure = failure ?? "passive input before listen"
      return
    }
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
      remotePort: 80, mtu: 1500)!
    let result = listener!.input(
      segment, path: path, interface: 1, epoch: 1, at: now, permit: { _ in true },
      initial: { (self.localBase, nil) }, canPromote: { true }, emit: emitFrame)
    switch result {
    case .established(var established):
      _ = established.pump(at: now, emit: emit)
      connection = consume established
    case .ignored:
      break
    case .pending:
      break
    case .full:
      break
    }
  }

  private func expect(_ packet: DrillPacket, at now: UInt64) {
    if connection == nil, listener == nil {
      failure = failure ?? "outbound expectation before connect or listen"
      return
    }
    if connection != nil {
      _ = connection?.pump(at: now, emit: emit)
    } else {
      listener?.pump(at: now, emit: emitFrame)
    }
    guard outboundIndex < emitted.count else {
      failure = failure ?? "missing outbound packet at expectation \(outboundIndex)"
      return
    }
    let actual = emitted[outboundIndex]
    outboundIndex += 1
    guard actual.flags == packet.flags else {
      failure = failure ?? "outbound flags \(actual.flags), expected \(packet.flags)"
      return
    }
    guard actual.sequence &- localBase == packet.sequence else {
      failure = failure ?? "outbound seq \(actual.sequence &- localBase), expected \(packet.sequence)"
      return
    }
    guard actual.payload.count == packet.payloadLength else {
      failure = failure ?? "outbound payload \(actual.payload.count), expected \(packet.payloadLength)"
      return
    }
    if let ack = packet.ack, actual.ack &- peerBase != ack {
      failure = failure ?? "outbound ack \(actual.ack &- peerBase), expected \(ack)"
      return
    }
    if let window = packet.window, actual.window != window {
      failure = failure ?? "outbound window \(actual.window), expected \(window)"
    }
  }

  func run(_ script: DrillScript) -> String? {
    for event in script.events {
      let now = UInt64(event.time * 1_000_000_000)
      switch event.action {
      case .syscall(let text): syscall(text, at: now)
      case .packet(let packet):
        packet.direction == .inbound ? input(packet, at: now) : expect(packet, at: now)
      }
      if failure != nil { return failure }
    }
    if outboundIndex != emitted.count {
      return "implementation emitted \(emitted.count - outboundIndex) unexpected packets"
    }
    return failure
  }
}

final class PacketdrillTests: XCTestCase {
  func testPacketdrillCoreActiveOpenDataAndClose() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill core script did not parse")
    }
    let failure = DrillHarness().run(script)
    XCTAssertNil(failure)
  }

  func testPacketdrillCorePassiveOpenAcceptAndWrite() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 bind(3, 16) = 0
      +0.001 listen(3, 4) = 0
      +0.001 < S 0:0(0) win 60000
      +0.001 > S. 0:0(0) ack 1 win 4096
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 accept(3, 16) = 4
      +0.001 write(4, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill passive-open script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreOutOfOrderAckAndClose() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      +0.001 < . 5:8(3) ack 101 win 60000
      +0.001 > . 101:101(0) ack 1
      +0.001 < . 1:5(4) ack 101 win 60000
      +0.001 > . 101:101(0) ack 8
      +0.001 close(3) = 0
      +0.001 > F. 101:101(0) ack 8
      +0.001 < . 8:8(0) ack 102 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill out-of-order script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreDropsEstablishedSegmentWithoutAckFlag() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < - 1:1001(1000) win 60000
      +0.001 read(3, x, 1) = 0
      +0.001 < . 1:1001(1000) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1001
      +0.001 read(3, x, 1000) = 1000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill no-ACK validation script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreFastRetransmitAfterThreeDuplicateAcks() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 536) = 536
      +0.001 > P. 1:537(536) ack 1
      +0.001 write(3, x, 536) = 536
      +0.001 > P. 537:1073(536) ack 1
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 > P. 1:537(536) ack 1
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill fast-retransmit script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreRetransmissionAfterAckLoss() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +1.0 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill retransmission script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillParserRejectsMalformedSequence() {
    XCTAssertNil(DrillParse.script("+0 > S no-sequence win 4096"))
  }
}
