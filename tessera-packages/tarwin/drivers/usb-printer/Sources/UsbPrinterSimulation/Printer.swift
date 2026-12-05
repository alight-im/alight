import TarwinDeviceKit
import UsbSimulation

/// A printer for tests that speaks IPP over USB: printer class interfaces
/// as the USB printer class 1.1 and the IPP over USB specification
/// describe them, written from those texts and sharing nothing with the
/// driver. It checks what the host does against the class rules and
/// records each breach in `protocolErrors`. What travels its channels is
/// the test's to say; the model carries bytes.
public final class SimulatedPrinter: SimulatedUsbDevice {
  public struct Options: Sendable {
    /// How many IPP over USB interfaces the printer has.
    public var channels = 2
    /// Whether each printer interface's first setting speaks the older
    /// bidirectional protocol, with IPP over USB as its second.
    public var legacySetting = false
    /// Whether a scanner's vendor interface comes first, as on
    /// multifunction devices; the printer interfaces follow it.
    public var scanner = false
    public var deviceID = "MFG:Tessera;MDL:Model One;CMD:PWGRaster,AppleRaster,URF;SN:TW0001;"
    /// Sends the device ID's length least significant byte first, as some
    /// printers do.
    public var lengthSwapped = false
    public var hasDeviceID = true
    public var hasPortStatus = true
    public var hasSoftReset = true
    /// Whether the configuration advertises remote wakeup.
    public var remoteWake = false
    public init() {}
  }

  public let options: Options
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// Channels whose buffer is full: they take nothing from the host.
  public var holdsOutput: Set<Int> = []
  /// The most bytes the printer hands over in one transfer.
  public var burstBytes = Int.max
  /// The port status byte: not in error and selected, unless a test says
  /// otherwise.
  public var portStatus: UInt8 = 0b0001_1000
  /// Bytes the host sent, by channel, in order.
  public private(set) var sent: [[UInt8]]
  /// How many transfers carried them.
  public private(set) var transfersTaken = 0
  /// Soft resets, by channel.
  public private(set) var softResets: [Int]
  public private(set) var deviceIDReads = 0

  private var incoming: [[UInt8]]
  private var incomingHead: [Int]
  private let first: Int

  public init(_ options: Options = Options()) {
    self.options = options
    first = options.scanner ? 1 : 0
    sent = .init(repeating: [], count: options.channels)
    softResets = .init(repeating: 0, count: options.channels)
    incoming = .init(repeating: [], count: options.channels)
    incomingHead = .init(repeating: 0, count: options.channels)
    var interfaces: [SimulatedInterface] = []
    if options.scanner {
      interfaces.append(
        SimulatedInterface(
          number: 0, alternate: 0, classCode: 0xff, subclass: 0xff, interfaceProtocol: 0xff,
          endpoints: [
            SimulatedEndpoint(address: 0x8f, attributes: 2, maxPacket: 512, interval: 0),
            SimulatedEndpoint(address: 0x0f, attributes: 2, maxPacket: 512, interval: 0),
          ], extra: []))
    }
    for channel in 0..<options.channels {
      let number = UInt8(first + channel)
      let pair = [
        SimulatedEndpoint(address: 0x81 + UInt8(channel), attributes: 2, maxPacket: 512, interval: 0),
        SimulatedEndpoint(address: 0x01 + UInt8(channel), attributes: 2, maxPacket: 512, interval: 0),
      ]
      if options.legacySetting {
        interfaces.append(
          SimulatedInterface(
            number: number, alternate: 0, classCode: 7, subclass: 1, interfaceProtocol: 2,
            endpoints: pair, extra: []))
      }
      interfaces.append(
        SimulatedInterface(
          number: number, alternate: options.legacySetting ? 1 : 0, classCode: 7, subclass: 1,
          interfaceProtocol: 4, endpoints: pair, extra: []))
    }
    super.init(speed: .high, configurations: [
      SimulatedConfiguration(
        attributes: options.remoteWake ? 0xa0 : 0x80, interfaces: interfaces)
    ])
  }

  /// The interface number of a channel.
  public func interface(of channel: Int) -> UInt8 { UInt8(first + channel) }
  private var ippSetting: UInt8 { options.legacySetting ? 1 : 0 }
  private func channel(interface: UInt16) -> Int? {
    let channel = Int(interface) - first
    return (0..<options.channels).contains(channel) ? channel : nil
  }
  private func active(_ channel: Int) -> Bool {
    configuration != 0 && (alternates[interface(of: channel)] ?? 0) == ippSetting
  }

  // MARK: What a test does to the printer

  /// The printer's server answers on a channel.
  public func respond(_ bytes: [UInt8], channel: Int = 0) { incoming[channel] += bytes }
  /// Bytes waiting for the host to take.
  public func bytesWaiting(channel: Int = 0) -> Int {
    incoming[channel].count - incomingHead[channel]
  }

  // MARK: The device

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21 else { return nil }
    let input = setup.requestType & 0x80 != 0
    switch setup.request {
    case 0 where input:
      // GET_DEVICE_ID: the interface in the index's high byte, the
      // setting in its low byte.
      guard options.hasDeviceID else { return .stall }
      guard channel(interface: setup.index >> 8) != nil else {
        noteProtocolError("a device ID asked of interface \(setup.index >> 8)")
        return .stall
      }
      guard setup.value == 0 else {
        noteProtocolError("a device ID asked of configuration index \(setup.value)")
        return .stall
      }
      guard setup.index & 0xff == 0 || (options.legacySetting && setup.index & 0xff == 1) else {
        noteProtocolError("a device ID asked of setting \(setup.index & 0xff)")
        return .stall
      }
      deviceIDReads += 1
      let text = Array(options.deviceID.utf8)
      let length = text.count + 2
      let prefix =
        options.lengthSwapped
        ? [UInt8(length & 0xff), UInt8(length >> 8)] : [UInt8(length >> 8), UInt8(length & 0xff)]
      return .data(prefix + text)
    case 1 where input:
      guard options.hasPortStatus else { return .stall }
      guard channel(interface: setup.index) != nil, setup.value == 0, setup.length == 1 else {
        noteProtocolError("a port status request the class does not define")
        return .stall
      }
      return .data([portStatus])
    case 2 where !input:
      guard options.hasSoftReset else { return .stall }
      guard let channel = channel(interface: setup.index), setup.value == 0, setup.length == 0
      else {
        noteProtocolError("a soft reset the class does not define")
        return .stall
      }
      // The buffers are flushed.
      softResets[channel] += 1
      incoming[channel] = []
      incomingHead[channel] = 0
      return .ack
    default:
      return nil
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    let channel = Int(endpoint) - 1
    guard (0..<options.channels).contains(channel) else { return .stall }
    guard active(channel) else {
      noteProtocolError("bytes sent before the IPP over USB setting was selected")
      return .stall
    }
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput.contains(channel) { return .nak }
    sent[channel] += data
    transfersTaken += 1
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    let channel = Int(endpoint) - 0x81
    guard (0..<options.channels).contains(channel) else { return endpoint == 0x8f ? .nak : .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    guard active(channel) else {
      noteProtocolError("bytes asked for before the IPP over USB setting was selected")
      return .stall
    }
    let waiting = bytesWaiting(channel: channel)
    guard waiting > 0 else { return .nak }
    let count = min(length, waiting, burstBytes)
    let head = incomingHead[channel]
    let bytes = Array(incoming[channel][head..<head + count])
    incomingHead[channel] += count
    if incomingHead[channel] == incoming[channel].count {
      incoming[channel].removeAll(keepingCapacity: true)
      incomingHead[channel] = 0
    }
    return .data(bytes)
  }
}
