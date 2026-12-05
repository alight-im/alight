import TarwinDeviceKit
import UsbSimulation

/// A Bluetooth controller on USB for tests, as the transport's
/// specification (Bluetooth Core 5.4, Vol 4, Part B) describes one, with
/// the few commands of the host controller interface (Vol 4, Part E) a test
/// needs. It is written from those texts and shares nothing with the
/// driver. It checks what the host does against the transport's rules and
/// records each breach in `protocolErrors`.
public final class SimulatedBluetoothController: SimulatedUsbDevice {
  public struct Options: Sendable {
    /// The controller is one function of a composite device, behind
    /// another interface; commands are then addressed to its interface.
    public var composite = false
    /// Whether the voice interface follows, with its isochronous settings.
    public var voice = true
    /// Whether the configuration advertises remote wakeup.
    public var remoteWake = false
    public var eventPacket: UInt16 = 16
    public var dataPacket: UInt16 = 64
    /// The largest data payload the controller takes (Read Buffer Size).
    public var dataBytes: UInt16 = 1021
    public var address: [UInt8] = [0x56, 0x34, 0x12, 0xef, 0xcd, 0xab]
    public init() {}
  }

  public let options: Options
  /// The controller's first interface.
  public let interface: UInt8
  /// Commands the host sent, whole, in order.
  public private(set) var commands: [[UInt8]] = []
  /// Data packets the host sent, whole, in order.
  public private(set) var dataTaken: [[UInt8]] = []
  /// How many transfers carried them.
  public private(set) var transfersTaken = 0
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// Refuse the next command.
  public var refusesCommand = false
  /// The controller's buffers are full: it takes no data from the host.
  public var holdsOutput = false
  /// The most bytes the controller hands over in one transfer.
  public var burstBytes = Int.max
  /// Whether data from the host comes back (Write Loopback Mode, local).
  public private(set) var loopback = false

  private struct Pipe {
    var bytes: [UInt8] = []
    var head = 0
    /// Offsets in `bytes` where the controller ends a transfer: the end of
    /// each thing it had to send.
    var ends: [Int] = []
    var waiting: Int { bytes.count - head }
    mutating func add(_ more: [UInt8]) {
      bytes += more
      ends.append(bytes.count)
    }
    mutating func take(_ length: Int, packet: Int, burst: Int) -> [UInt8]? {
      guard let end = ends.first else { return nil }
      if end == head {
        // What was sent ended on a full packet: a zero-length one ends it.
        ends.removeFirst()
        compact()
        return []
      }
      let count = min(length, end - head, burst)
      let taken = Array(bytes[head..<head + count])
      head += count
      // A short packet, or the end of what the host asked for, ends the
      // transfer along with what was being sent.
      if head == end, count % packet != 0 || count == length { ends.removeFirst() }
      compact()
      return taken
    }
    mutating func compact() {
      guard head == bytes.count else { return }
      bytes.removeAll(keepingCapacity: true)
      for index in ends.indices { ends[index] -= head }
      head = 0
    }
    mutating func clear() { self = Pipe() }
  }
  private var events = Pipe()
  private var data = Pipe()
  private var partial: [UInt8] = []

  public init(_ options: Options = Options()) {
    self.options = options
    var interfaces: [SimulatedInterface] = []
    var number: UInt8 = 0
    if options.composite {
      interfaces.append(
        SimulatedInterface(
          number: 0, alternate: 0, classCode: 0xff, subclass: 0, interfaceProtocol: 0,
          endpoints: [SimulatedEndpoint(address: 0x84, attributes: 3, maxPacket: 8, interval: 10)],
          extra: []))
      number = 1
    }
    interface = number
    interfaces.append(
      SimulatedInterface(
        number: number, alternate: 0, classCode: 0xe0, subclass: 1, interfaceProtocol: 1,
        endpoints: [
          SimulatedEndpoint(address: 0x81, attributes: 3, maxPacket: options.eventPacket, interval: 1),
          SimulatedEndpoint(address: 0x82, attributes: 2, maxPacket: options.dataPacket, interval: 0),
          SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: options.dataPacket, interval: 0),
        ], extra: []))
    if options.voice {
      // The second interface, without bandwidth in its default setting.
      interfaces.append(
        SimulatedInterface(
          number: number + 1, alternate: 0, classCode: 0xe0, subclass: 1, interfaceProtocol: 1,
          endpoints: [], extra: []))
      interfaces.append(
        SimulatedInterface(
          number: number + 1, alternate: 1, classCode: 0xe0, subclass: 1, interfaceProtocol: 1,
          endpoints: [
            SimulatedEndpoint(address: 0x83, attributes: 1, maxPacket: 9, interval: 1),
            SimulatedEndpoint(address: 0x03, attributes: 1, maxPacket: 9, interval: 1),
          ], extra: []))
    }
    super.init(speed: .full, configurations: [
      SimulatedConfiguration(
        attributes: options.remoteWake ? 0xa0 : 0x80, interfaces: interfaces)
    ])
    deviceClass = options.composite ? 0xef : 0xe0
  }

  public override func deviceDescriptor() -> [UInt8] {
    var descriptor = super.deviceDescriptor()
    // Subclass and protocol: a controller, or a device of several
    // functions described by interface associations.
    descriptor[5] = options.composite ? 2 : 1
    descriptor[6] = 1
    return descriptor
  }

  // MARK: What a test does to the controller

  /// The controller has an event for the host, header included.
  public func deliver(event: [UInt8]) { events.add(event) }
  /// The controller has a data packet for the host, header included.
  public func deliver(data packet: [UInt8]) { data.add(packet) }
  /// Bytes of the data pipe exactly as given, ended as one transfer: for
  /// several packets in one transfer, or one packet in several.
  public func deliver(dataBytes bytes: [UInt8]) { data.add(bytes) }
  public var eventBytesWaiting: Int { events.waiting }
  public var dataBytesWaiting: Int { data.waiting }

  /// Command Complete (Part E, 7.7.14) for `opcode`.
  public static func commandComplete(_ opcode: UInt16, _ parameters: [UInt8]) -> [UInt8] {
    [0x0e, UInt8(3 + parameters.count), 1, UInt8(opcode & 0xff), UInt8(opcode >> 8)] + parameters
  }

  // MARK: The device

  public override func reset() {
    super.reset()
    events.clear()
    data.clear()
    partial = []
    loopback = false
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x60 == 0x20 else { return nil }
    let recipient = setup.requestType & 0x1f
    if options.composite {
      guard recipient == 1, setup.index == UInt16(interface) else {
        noteProtocolError("a command not addressed to the controller's interface")
        return .stall
      }
    } else {
      guard recipient == 0, setup.index == 0 else {
        noteProtocolError("a command not addressed to the device")
        return .stall
      }
    }
    guard setup.requestType & 0x80 == 0, setup.request == 0, setup.value == 0 else {
      noteProtocolError("a class request the transport does not define")
      return .stall
    }
    guard data.count >= 3, data.count == 3 + Int(data[2]) else {
      noteProtocolError("a command of \(data.count) bytes whose header disagrees")
      return .stall
    }
    if refusesCommand {
      refusesCommand = false
      return .stall
    }
    commands.append(data)
    execute(data)
    return .ack
  }

  private func execute(_ command: [UInt8]) {
    let opcode = UInt16(command[0]) | UInt16(command[1]) << 8
    let parameters = Array(command[3...])
    switch opcode {
    case 0x0c03 where parameters.isEmpty:  // Reset
      loopback = false
      partial = []
      data.clear()
      deliver(event: Self.commandComplete(opcode, [0]))
    case 0x1005 where parameters.isEmpty:  // Read Buffer Size
      deliver(
        event: Self.commandComplete(
          opcode,
          [0, UInt8(options.dataBytes & 0xff), UInt8(options.dataBytes >> 8), 64, 8, 0, 8, 0]))
    case 0x1009 where parameters.isEmpty:  // Read BD_ADDR
      deliver(event: Self.commandComplete(opcode, [0] + options.address))
    case 0x1802 where parameters.count == 1 && parameters[0] <= 1:  // Write Loopback Mode
      loopback = parameters[0] == 1
      deliver(event: Self.commandComplete(opcode, [0]))
    case 0x0c03, 0x1005, 0x1009, 0x1802:
      deliver(event: Self.commandComplete(opcode, [0x12]))  // Invalid HCI Command Parameters
    default:
      deliver(event: Self.commandComplete(opcode, [0x01]))  // Unknown HCI Command
    }
  }

  public override func output(endpoint: UInt8, data bytes: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    guard configuration != 0 else {
      noteProtocolError("data sent to an unconfigured controller")
      return .stall
    }
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput { return .nak }
    transfersTaken += 1
    partial += bytes
    // The pipe is a stream: packets end where their headers say.
    while partial.count >= 4 {
      let length = 4 + Int(partial[2]) + Int(partial[3]) << 8
      if length - 4 > Int(options.dataBytes) {
        noteProtocolError("a data packet longer than the controller's buffer")
        partial = []
        return .stall
      }
      guard partial.count >= length else { break }
      let packet = Array(partial[..<length])
      partial.removeFirst(length)
      dataTaken.append(packet)
      if loopback {
        deliver(data: packet)
        // Number Of Completed Packets (Part E, 7.7.19): one, on its handle.
        deliver(event: [0x13, 5, 1, packet[0], packet[1] & 0x0f, 1, 0])
      }
    }
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    switch endpoint {
    case 0x81:
      guard let bytes = events.take(length, packet: Int(options.eventPacket), burst: burstBytes)
      else { return .nak }
      return .data(bytes)
    case 0x82:
      guard let bytes = data.take(length, packet: Int(options.dataPacket), burst: burstBytes)
      else { return .nak }
      return .data(bytes)
    default:
      return .stall
    }
  }
}
