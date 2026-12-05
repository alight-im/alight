import TarwinDeviceKit
import UsbSimulation

/// A USB serial adapter for tests: a CDC ACM function as the class
/// specification (PSTN 1.2) describes one, written from that text and
/// sharing nothing with the driver. It checks what the host does against
/// the class rules and records each breach in `protocolErrors`.
public final class SimulatedSerialAdapter: SimulatedUsbDevice {
  public struct Options: Sendable {
    /// The ACM descriptor's `bmCapabilities`: line coding and break.
    public var capabilities: UInt8 = 0b0110
    /// Whether the communication interface has a notification endpoint,
    /// and its packet size.
    public var notifies = true
    public var notificationPacket: UInt16 = 16
    /// Whether a Union descriptor names the data interface; without one
    /// only the Call Management descriptor does.
    public var union = true
    /// Whether the data interface has a first setting without endpoints.
    public var idleSetting = false
    /// Whether the configuration advertises remote wakeup: a suspended
    /// adapter whose line speaks or whose modem lines change wakes the bus.
    public var remoteWake = false
    /// The line coding the adapter powers up with.
    public var lineCoding: [UInt8] = [0x80, 0x25, 0, 0, 0, 0, 8]  // 9600 8N1
    public init() {}
  }

  /// What the host did to the line, with how many bytes it had sent before.
  public enum Action: Equatable, Sendable {
    case lineCoding([UInt8], sentBefore: Int)
    case controlLines(UInt16, sentBefore: Int)
    case sendBreak(UInt16, sentBefore: Int)
  }

  public let options: Options
  /// Bytes the host sent, in order.
  public private(set) var sent: [UInt8] = []
  /// How many transfers carried them.
  public private(set) var transfersTaken = 0
  public private(set) var journal: [Action] = []
  public private(set) var lineCoding: [UInt8]
  public private(set) var controlLines: UInt16 = 0
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// The adapter's buffer is full: it takes nothing from the host.
  public var holdsOutput = false
  /// The most bytes the adapter hands over in one transfer.
  public var burstBytes = Int.max

  private var incoming: [UInt8] = []
  private var incomingHead = 0
  private var notifications: [[UInt8]] = []

  public init(_ options: Options = Options()) {
    self.options = options
    lineCoding = options.lineCoding
    var extra: [UInt8] = [5, 0x24, 0x00, 0x20, 0x01]  // Header, CDC 1.20
    extra += [5, 0x24, 0x01, 0x00, 1]  // Call Management: data interface 1
    extra += [4, 0x24, 0x02, options.capabilities]  // Abstract Control Management
    if options.union { extra += [5, 0x24, 0x06, 0, 1] }  // Union: 0 controls 1
    let control = SimulatedInterface(
      number: 0, alternate: 0, classCode: 2, subclass: 2, interfaceProtocol: 1,
      endpoints: options.notifies
        ? [
          SimulatedEndpoint(
            address: 0x81, attributes: 3, maxPacket: options.notificationPacket, interval: 8)
        ] : [],
      extra: extra)
    let pair = [
      SimulatedEndpoint(address: 0x82, attributes: 2, maxPacket: 512, interval: 0),
      SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: 512, interval: 0),
    ]
    var interfaces = [control]
    if options.idleSetting {
      interfaces.append(
        SimulatedInterface(
          number: 1, alternate: 0, classCode: 0x0a, subclass: 0, interfaceProtocol: 0,
          endpoints: [], extra: []))
    }
    interfaces.append(
      SimulatedInterface(
        number: 1, alternate: options.idleSetting ? 1 : 0, classCode: 0x0a, subclass: 0,
        interfaceProtocol: 0, endpoints: pair, extra: []))
    super.init(
      speed: .high,
      configurations: [
        SimulatedConfiguration(
          attributes: options.remoteWake ? 0xa0 : 0x80, interfaces: interfaces)
      ])
    deviceClass = 2
  }

  private var dataSetting: UInt8 { options.idleSetting ? 1 : 0 }
  private var dataActive: Bool { configuration != 0 && (alternates[1] ?? 0) == dataSetting }

  // MARK: What a test does to the adapter

  /// Bytes arrive on the line; a suspended adapter armed for it wakes
  /// the bus.
  public func receive(_ bytes: [UInt8]) {
    incoming += bytes
    if !bytes.isEmpty { signalWake() }
  }
  /// Bytes waiting for the host to take.
  public var bytesWaiting: Int { incoming.count - incomingHead }

  /// The line's state changed: a SERIAL_STATE notification (PSTN 1.2, 6.5.4).
  public func serialState(_ bits: UInt16) {
    let whole: [UInt8] = [0xa1, 0x20, 0, 0, 0, 0, 2, 0, UInt8(bits & 0xff), UInt8(bits >> 8)]
    // As packets of the notification endpoint.
    let packet = max(1, Int(options.notificationPacket))
    var at = 0
    while at < whole.count {
      let end = min(whole.count, at + packet)
      notifications.append(Array(whole[at..<end]))
      at = end
    }
    if whole.count % packet == 0 { notifications.append([]) }
    // A ring indicator or a carrier coming up on a suspended line is a
    // wakeup, as a modem's is.
    signalWake()
  }

  /// Any notification, as the adapter would send it in one packet.
  public func notify(_ bytes: [UInt8]) { notifications.append(bytes) }

  // MARK: The device

  public override func reset() {
    super.reset()
    lineCoding = options.lineCoding
    controlLines = 0
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21, setup.index == 0 else { return nil }
    let input = setup.requestType & 0x80 != 0
    let lineRequests = options.capabilities & 0b0010 != 0
    switch setup.request {
    case 0x20 where !input:
      guard lineRequests else { return .stall }
      guard data.count == 7 else {
        noteProtocolError("a line coding of \(data.count) bytes")
        return .stall
      }
      guard data[4] <= 2, data[5] <= 4, [5, 6, 7, 8, 16].contains(data[6]) else {
        noteProtocolError("a line coding the class does not define")
        return .stall
      }
      journal.append(.lineCoding(data, sentBefore: sent.count))
      lineCoding = data
      return .ack
    case 0x21 where input:
      guard lineRequests else { return .stall }
      guard setup.length >= 7 else {
        noteProtocolError("the line coding asked for in \(setup.length) bytes")
        return .stall
      }
      return .data(lineCoding)
    case 0x22 where !input:
      guard lineRequests else { return .stall }
      guard setup.value & ~0b11 == 0, setup.length == 0 else {
        noteProtocolError("a control line state with reserved bits")
        return .stall
      }
      journal.append(.controlLines(setup.value, sentBefore: sent.count))
      controlLines = setup.value
      return .ack
    case 0x23 where !input:
      guard options.capabilities & 0b0100 != 0 else {
        noteProtocolError("a break asked of a function without one")
        return .stall
      }
      journal.append(.sendBreak(setup.value, sentBefore: sent.count))
      return .ack
    default:
      return nil
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    guard dataActive else {
      noteProtocolError("bytes sent before the data setting was selected")
      return .stall
    }
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput { return .nak }
    sent += data
    transfersTaken += 1
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    if endpoint == 0x81 {
      guard !notifications.isEmpty else { return .nak }
      return .data(notifications.removeFirst())
    }
    guard endpoint == 0x82 else { return .stall }
    guard dataActive else {
      noteProtocolError("bytes asked for before the data setting was selected")
      return .stall
    }
    guard bytesWaiting > 0 else { return .nak }
    let count = min(length, bytesWaiting, burstBytes)
    let bytes = Array(incoming[incomingHead..<incomingHead + count])
    incomingHead += count
    if incomingHead == incoming.count {
      incoming.removeAll(keepingCapacity: true)
      incomingHead = 0
    }
    return .data(bytes)
  }
}
