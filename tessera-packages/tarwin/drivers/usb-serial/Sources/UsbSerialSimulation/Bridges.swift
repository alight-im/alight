import TarwinDeviceKit
import UsbSimulation

// USB to serial bridge chips for tests: the Silicon Labs CP210x (AN571),
// FTDI's FT232R, FT232H and HP generation (AN232B-04, AN232B-05) and WCH's
// CH340, each written from its maker's description of the requests and
// sharing nothing with the driver. A chip works out for itself what line
// the host's requests gave it, and records what the host did that the chip does not
// allow in `protocolErrors`.

/// What is common to the simulated chips: one UART and what a test does
/// to its far end.
open class SimulatedSerialBridge: SimulatedUsbDevice {
  /// The line as the chip's registers have it.
  public struct Line: Equatable, Sendable {
    /// The rate the chip's clock and divisor really give.
    public var bitsPerSecond: UInt32 = 0
    public var dataBits: UInt8 = 0
    /// 0 none, 1 odd, 2 even, 3 mark, 4 space.
    public var parity: UInt8 = 0
    /// In halves of a bit: 2, 3 or 4.
    public var stopHalves: UInt8 = 0
    public var dataTerminalReady = false
    public var requestToSend = false
    /// The line is held in the break state: the chips hold a break until
    /// told to end it, so this stands from the on request to the off.
    public var breaking = false
    public init() {}
  }

  /// The far end's lines into the chip.
  public struct Inputs: Equatable, Sendable {
    public var dataSetReady = false
    public var ring = false
    public var carrier = false
    public init(dataSetReady: Bool = false, ring: Bool = false, carrier: Bool = false) {
      self.dataSetReady = dataSetReady
      self.ring = ring
      self.carrier = carrier
    }
  }

  public internal(set) var line = Line()
  /// The chip was told to work as a UART.
  public internal(set) var enabled = false
  /// Bytes the host sent, in order, and how many the host had sent when
  /// each change of the line arrived.
  public internal(set) var sent: [UInt8] = []
  public internal(set) var lineChangedAfter: [Int] = []
  public internal(set) var inputs = Inputs()
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// Stall this many of the next class or vendor requests, however the
  /// chip would have answered them: a request the chip declines though
  /// it has it, as a chip in a bad state or one whose firmware does not
  /// take the request on this port would.
  public var stallControlNext = 0
  /// The chip's buffer is full: it takes nothing from the host.
  public var holdsOutput = false

  var incoming: [UInt8] = []
  var incomingHead = 0

  /// Bytes arrive on the line.
  public func receive(_ bytes: [UInt8]) { incoming += bytes }
  public var bytesWaiting: Int { incoming.count - incomingHead }

  /// The far end moves its lines.
  public func setInputs(_ inputs: Inputs) {
    guard inputs != self.inputs else { return }
    self.inputs = inputs
    inputsChanged()
  }
  func inputsChanged() {}

  func lineChanged() { lineChangedAfter.append(sent.count) }

  func take(_ count: Int) -> [UInt8] {
    let count = min(count, bytesWaiting)
    let bytes = Array(incoming[incomingHead..<incomingHead + count])
    incomingHead += count
    if incomingHead == incoming.count {
      incoming.removeAll(keepingCapacity: true)
      incomingHead = 0
    }
    return bytes
  }

  open override func reset() {
    super.reset()
    line = Line()
    enabled = false
  }
}

/// A CP2102 (one port) or CP2105 (two): every port is an interface, and
/// requests name it in the index.
public final class SimulatedCP210x: SimulatedSerialBridge {
  /// The second port of a CP2105, when there is one.
  public private(set) var second: (line: Line, enabled: Bool, sent: [UInt8])?
  private var secondIncoming: [UInt8] = []
  private var secondInputs = Inputs()
  /// Whether the chip has `GET_MDMSTS`; some adapters and clones decline
  /// it while their serial line still works.
  public var supportsModemStatus = true

  public init(ports: Int = 1) {
    var interfaces: [SimulatedInterface] = []
    for port in 0..<UInt8(max(1, min(ports, 2))) {
      interfaces.append(
        SimulatedInterface(
          number: port, classCode: 0xff,
          endpoints: [
            SimulatedEndpoint(address: 0x81 + port, attributes: 2, maxPacket: 64, interval: 0),
            SimulatedEndpoint(address: 0x01 + port, attributes: 2, maxPacket: 64, interval: 0),
          ]))
    }
    super.init(speed: .full, configurations: [SimulatedConfiguration(interfaces: interfaces)])
    vendor = 0x10c4
    product = ports > 1 ? 0xea70 : 0xea60
    if ports > 1 { second = (Line(), false, []) }
  }

  /// Bytes arrive on the second port's line.
  public func receiveOnSecond(_ bytes: [UInt8]) { secondIncoming += bytes }

  /// The far end moves the second port's lines. A CP210x does not report
  /// the move itself; the next `GET_MDMSTS` answer carries it.
  public func setInputsOnSecond(_ inputs: Inputs) { secondInputs = inputs }

  public override func reset() {
    super.reset()
    if second != nil { second = (Line(), false, []) }
    secondInputs = Inputs()
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    // Vendor requests to an interface (AN571, section 5).
    guard setup.requestType & 0x7f == 0x41 else {
      noteProtocolError("a request that is not a vendor request to an interface")
      return .stall
    }
    guard setup.index == 0 || (setup.index == 1 && second != nil) else {
      noteProtocolError("a request to an interface the chip does not have")
      return .stall
    }
    let input = setup.requestType & 0x80 != 0
    var port = setup.index == 0 ? line : second!.line
    var on = setup.index == 0 ? enabled : second!.enabled
    defer {
      if setup.index == 0 {
        if port != line {
          line = port
          lineChanged()
        }
        enabled = on
      } else {
        second!.line = port
        second!.enabled = on
      }
    }
    switch setup.request {
    case 0x00 where !input:  // IFC_ENABLE
      guard setup.value <= 1 else {
        noteProtocolError("IFC_ENABLE with a value it does not have")
        return .stall
      }
      on = setup.value == 1
      return .ack
    case 0x1e where !input:  // SET_BAUDRATE
      guard data.count == 4 else {
        noteProtocolError("a baud rate of \(data.count) bytes")
        return .stall
      }
      let rate = UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 | UInt32(data[3]) << 24
      // The chip's range; a rate outside it is refused, which is no fault
      // of the host's.
      guard (300...3_000_000).contains(rate) else { return .stall }
      port.bitsPerSecond = rate
      return .ack
    case 0x03 where !input:  // SET_LINE_CTL
      let stop = setup.value & 0xf
      let parity = setup.value >> 4 & 0xf
      let word = setup.value >> 8
      guard stop <= 2, parity <= 4, (5...8).contains(word) else {
        noteProtocolError("a line control the chip does not define")
        return .stall
      }
      port.stopHalves = UInt8(stop) + 2
      port.parity = UInt8(parity)
      port.dataBits = UInt8(word)
      return .ack
    case 0x07 where !input:  // SET_MHS
      guard setup.value & ~0x0303 == 0 else {
        noteProtocolError("a modem handshake with reserved bits")
        return .stall
      }
      if setup.value & 0x0100 != 0 { port.dataTerminalReady = setup.value & 1 != 0 }
      if setup.value & 0x0200 != 0 { port.requestToSend = setup.value & 2 != 0 }
      return .ack
    case 0x05 where !input:  // SET_BREAK
      guard setup.value <= 1 else {
        noteProtocolError("a break control that is not 0 or 1")
        return .stall
      }
      // A CP2105's second port has no break control (AN571).
      guard setup.index == 0 || second == nil else { return .stall }
      port.breaking = setup.value == 1
      return .ack
    case 0x08 where input:  // GET_MDMSTS
      guard supportsModemStatus else { return .stall }
      var status: UInt8 = (port.dataTerminalReady ? 1 : 0) | (port.requestToSend ? 2 : 0)
      let inputs = setup.index == 0 ? self.inputs : secondInputs
      status |= (inputs.dataSetReady ? 0x20 : 0) | (inputs.ring ? 0x40 : 0)
        | (inputs.carrier ? 0x80 : 0)
      return .data([status])
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput { return .nak }
    switch endpoint {
    case 0x01:
      guard enabled else {
        noteProtocolError("bytes sent to a port that was not enabled")
        return .stall
      }
      sent += data
    case 0x02 where second != nil:
      guard second!.enabled else {
        noteProtocolError("bytes sent to a port that was not enabled")
        return .stall
      }
      second!.sent += data
    default: return .stall
    }
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    switch endpoint {
    case 0x81:
      guard enabled, bytesWaiting > 0 else { return .nak }
      return .data(take(length))
    case 0x82 where second != nil:
      guard second!.enabled, !secondIncoming.isEmpty else { return .nak }
      let count = min(length, secondIncoming.count)
      defer { secondIncoming.removeFirst(count) }
      return .data(Array(secondIncoming[..<count]))
    default: return .stall
    }
  }
}

/// An FT232R (full speed), or an FT232H or HP-generation single-port chip
/// (high speed). The HP chips' power-delivery function is outside the UART
/// this model answers.
public final class SimulatedFTDI: SimulatedSerialBridge {
  public let highSpeed: Bool
  /// Whether the chip is the original FT8U232AM: no latency-timer read,
  /// and the legacy quarter/half-step baud-rate divisor encoding.
  public let legacyDivisors: Bool
  /// bcdDevice, by which hosts tell the chips apart.
  public var release: UInt16
  /// Errors the UART saw since it last told: bit 1 overrun, 2 parity,
  /// 3 framing, 4 break.
  public var lineErrors: UInt8 = 0 { didSet { if lineErrors != 0 { statusOwed = true } } }
  public private(set) var flowControl: UInt16 = 0
  /// Every baud-rate request as it arrived, so tests can compare the
  /// divisor encodings rather than only the rates they approximately make.
  public private(set) var baudRequests: [(value: UInt16, index: UInt16)] = []
  public private(set) var resets232 = 0
  private var statusOwed = false
  private let packet: Int

  public init(
    highSpeed: Bool = false, product requestedProduct: UInt16? = nil,
    release requestedRelease: UInt16? = nil, legacyDivisors: Bool = false
  ) {
    self.highSpeed = highSpeed
    self.legacyDivisors = legacyDivisors
    release = requestedRelease ?? (highSpeed ? 0x0900 : 0x0600)
    packet = highSpeed ? 512 : 64
    super.init(
      speed: highSpeed ? .high : .full,
      configurations: [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 0xff, subclass: 0xff, interfaceProtocol: 0xff,
            endpoints: [
              SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: UInt16(packet), interval: 0),
              SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: UInt16(packet), interval: 0),
            ])
        ])
      ])
    vendor = 0x0403
    product = requestedProduct ?? (highSpeed ? 0x6014 : 0x6001)
    // The UART runs from power-on.
    enabled = true
  }

  public override func deviceDescriptor() -> [UInt8] {
    var bytes = super.deviceDescriptor()
    bytes[12] = UInt8(release & 0xff)
    bytes[13] = UInt8(release >> 8)
    return bytes
  }

  public override func reset() {
    super.reset()
    enabled = true
  }

  override func inputsChanged() { statusOwed = true }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    // Vendor requests to the device. The FT232H is of the channelled
    // generation: its one channel, 1, is the low byte of every request's
    // index. The chips before channels are asked at index 0, except the
    // baud rate request whose index is the divisor's high bits.
    guard setup.requestType == 0x40 || setup.requestType == 0xc0 else {
      noteProtocolError("a request that is not a vendor request to the device")
      return .stall
    }
    let input = setup.requestType == 0xc0
    guard !input || setup.request == 0x0a else {
      noteProtocolError("a vendor request in the wrong direction")
      return .stall
    }
    if setup.request != 3, setup.index & 0xff != (highSpeed ? 1 : 0) {
      noteProtocolError("a request to a channel the chip does not have")
      return .stall
    }
    if setup.request == 3, highSpeed, setup.index & 0xff != 1 {
      noteProtocolError("a baud rate for a channel the chip does not have")
      return .stall
    }
    let before = line
    defer { if line != before { lineChanged() } }
    switch setup.request {
    case 0:  // Reset
      guard setup.value <= 2 else {
        noteProtocolError("a reset of something the chip does not have")
        return .stall
      }
      resets232 += 1
      return .ack
    case 1:  // Modem control: levels below, which to change above
      guard setup.value & ~0x0303 == 0 else {
        noteProtocolError("a modem control with reserved bits")
        return .stall
      }
      if setup.value & 0x0100 != 0 { line.dataTerminalReady = setup.value & 1 != 0 }
      if setup.value & 0x0200 != 0 { line.requestToSend = setup.value & 2 != 0 }
      return .ack
    case 2:  // Flow control
      flowControl = setup.index & 0xff00
      return .ack
    case 3:  // Baud rate (AN232B-05)
      baudRequests.append((setup.value, setup.index))
      if legacyDivisors {
        // The original chip's divisor is the whole request value; its
        // index carries nothing. Its fraction bits are not the later
        // eighths encoding: both set is +1/8, bit 15 alone +1/4 and bit
        // 14 +1/2; zero is the divisor-one special case.
        guard setup.index == 0 else {
          noteProtocolError("a legacy divisor with index bits the chip does not have")
          return .stall
        }
        let divisor = UInt32(setup.value)
        let whole = divisor & 0x3fff
        let fraction: UInt32 = divisor & 0xc000 == 0xc000 ? 1 : divisor & 0x4000 != 0 ? 4
          : divisor & 0x8000 != 0 ? 2 : 0
        let scaled = divisor == 0 ? 8 : whole * 8 + fraction
        guard scaled >= 8 else {
          noteProtocolError("a divisor faster than the chip's clock")
          return .stall
        }
        line.bitsPerSecond = 24_000_000 / scaled
        return .ack
      }
      let high = highSpeed ? UInt32(setup.index >> 8) : UInt32(setup.index)
      guard high & ~(highSpeed ? 0b11 : 0b1) == 0 else {
        noteProtocolError("a divisor with bits the chip does not have")
        return .stall
      }
      let divisor = UInt32(setup.value) | (high & 1) << 16
      let whole = divisor & 0x3fff
      // The code of the fraction, in eighths.
      let eighths: [UInt32] = [0, 4, 2, 1, 3, 5, 6, 7]
      var scaled = whole * 8 + eighths[Int(divisor >> 14 & 7)]
      if divisor == 0 { scaled = 8 } else if divisor == 1 { scaled = 12 }
      guard scaled >= 8, scaled < 16 ? scaled == 8 || scaled == 12 : true else {
        noteProtocolError("a divisor between one and two that is not one and a half")
        return .stall
      }
      // 3 MHz, or with bit 17 the high speed chip's 12 MHz.
      let clock: UInt32 = high & 2 != 0 ? 12_000_000 : 3_000_000
      line.bitsPerSecond = clock * 8 / scaled
      return .ack
    case 4:  // Data characteristics
      let bits = setup.value & 0xff
      let parity = setup.value >> 8 & 7
      let stop = setup.value >> 11 & 3
      guard bits == 7 || bits == 8, parity <= 4, stop <= 2, setup.value >> 15 == 0 else {
        noteProtocolError("data characteristics the chip does not have")
        return .stall
      }
      line.dataBits = UInt8(bits)
      line.parity = UInt8(parity)
      line.stopHalves = UInt8(stop) + 2
      // Bit 14 is TX ON: the line is held in the break state while it
      // stands, until a data-characteristics request without it.
      line.breaking = setup.value & 0x4000 != 0
      return .ack
    case 9 where !input:  // Set latency timer
      return .ack
    case 0x0a where input:  // Get latency timer: after the original chip.
      guard !legacyDivisors else { return .stall }
      return .data([16])
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput { return .nak }
    sent += data
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    guard bytesWaiting > 0 || statusOwed, length >= 2 else { return .nak }
    // Every packet starts with the modem status and the line status
    // (AN232B-04); the errors are told once.
    var bytes: [UInt8] = []
    repeat {
      let modem: UInt8 =
        0x01 | (inputs.dataSetReady ? 0x20 : 0) | (inputs.ring ? 0x40 : 0)
        | (inputs.carrier ? 0x80 : 0)
      bytes += [modem, 0x60 | lineErrors]
      lineErrors = 0
      bytes += take(min(packet - 2, length - bytes.count))
    } while bytesWaiting > 0 && length - bytes.count > 2 && bytes.count % packet == 0
    statusOwed = false
    return .data(bytes)
  }
}

/// A CH340: registers written by vendor requests to the device, and the
/// input lines on an interrupt endpoint. The limited variant shares the
/// same identity: it stalls a read of the break register it does not
/// have, and its prescaler has the undivided clock only at its fastest
/// setting.
public final class SimulatedCH340: SimulatedSerialBridge {
  private var statusOwed = false
  /// The variant with no break register and the limited prescaler.
  public let limitedPrescaler: Bool
  /// The divisor-register words the host wrote, oldest first: evidence
  /// of which prescaler and base clock a rate was encoded with.
  public private(set) var rateRegisterWrites: [UInt16] = []
  /// Vendor request numbers the host made, oldest first.
  public private(set) var vendorRequests: [UInt8] = []

  public init(limitedPrescaler: Bool = false) {
    self.limitedPrescaler = limitedPrescaler
    super.init(
      speed: .full,
      configurations: [
        SimulatedConfiguration(interfaces: [
          SimulatedInterface(
            number: 0, classCode: 0xff, subclass: 1, interfaceProtocol: 2,
            endpoints: [
              SimulatedEndpoint(address: 0x82, attributes: 2, maxPacket: 32, interval: 0),
              SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: 32, interval: 0),
              SimulatedEndpoint(address: 0x81, attributes: 3, maxPacket: 8, interval: 1),
            ])
        ])
      ])
    vendor = 0x1a86
    product = 0x7523
    deviceClass = 0xff
  }

  override func inputsChanged() { statusOwed = true }

  /// The input lines as the chip's status register has them: a line that
  /// is up reads as zero.
  private var status: UInt8 {
    ~((inputs.dataSetReady ? 0x02 : 0) | (inputs.ring ? 0x04 : 0) | (inputs.carrier ? 0x08 : 0))
      & 0x0f
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x40 else {
      noteProtocolError("a request that is not a vendor request to the device")
      return .stall
    }
    vendorRequests.append(setup.request)
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    let input = setup.requestType & 0x80 != 0
    let before = line
    defer { if line != before { lineChanged() } }
    switch setup.request {
    case 0x5f where input:  // The chip's version
      return .data([0x31, 0x00])
    case 0xa1 where !input:  // Serial mode
      enabled = true
      return .ack
    case 0x95 where input:  // Read registers
      switch setup.value {
      case 0x0706:
        return .data([status, 0])
      case 0x0005:
        // A chip without the break register stalls the read plainly;
        // that is how the host tells the variant before bring-up.
        guard !limitedPrescaler else { return .stall }
        return .data([line.breaking ? 0 : 1, 0])
      default:
        noteProtocolError("a read of registers this model of the chip does not have")
        return .stall
      }
    case 0x9a where !input:  // Write two registers: the value names them
      guard enabled else {
        noteProtocolError("a register written before serial mode")
        return .stall
      }
      switch setup.value {
      case 0x1312:
        // Prescaler register: bits 0 and 1 the prescaler, bit 2 the
        // undivided clock. Divisor register: 256 less the divisor.
        let prescaler = Int(setup.index & 3)
        let undivided = Int(setup.index >> 2 & 1)
        let divisor = 256 - UInt32(setup.index >> 8)
        guard divisor >= 2, undivided == 0 || divisor >= 9 else {
          noteProtocolError("a divisor the chip cannot count")
          return .stall
        }
        guard !limitedPrescaler || prescaler == 3 || undivided == 0 else {
          noteProtocolError("the undivided clock below the fastest prescaler")
          return .stall
        }
        rateRegisterWrites.append(setup.index)
        line.bitsPerSecond = 48_000_000 / ((1 << UInt32(12 - 3 * prescaler - undivided)) * divisor)
      case 0x2518:
        let control = setup.index
        guard control & 0xc0 == 0xc0 else {
          noteProtocolError("the receiver or the transmitter left off")
          return .stall
        }
        line.dataBits = 5 + UInt8(control & 3)
        line.stopHalves = control & 0x04 != 0 ? 4 : 2
        line.parity = control & 0x08 == 0 ? 0 : [1, 2, 3, 4][Int(control >> 4 & 3)]
      case 0x1805:
        guard !limitedPrescaler else { return .stall }
        // The break register below the line control register. Bit 0 of
        // the break register is NBREAK: low, the line is held in the
        // break state until the bit is put back. The transmitter's bit
        // of the line control register may be clear only while the hold
        // stands, which is how the host keeps a byte it is still sending
        // from ending the hold early; the receiver is never off.
        let breakRegister = setup.index & 0xff
        let control = setup.index >> 8
        guard breakRegister & ~1 == 0, control & 0x80 != 0 else {
          noteProtocolError("a break or line control the chip does not have")
          return .stall
        }
        let holding = breakRegister & 1 == 0
        guard holding || control & 0x40 != 0 else {
          noteProtocolError("the transmitter left off outside a break")
          return .stall
        }
        line.dataBits = 5 + UInt8(control & 3)
        line.stopHalves = control & 0x04 != 0 ? 4 : 2
        line.parity = control & 0x08 == 0 ? 0 : [1, 2, 3, 4][Int(control >> 4 & 3)]
        line.breaking = holding
      default:
        noteProtocolError("registers this model of the chip does not have")
        return .stall
      }
      return .ack
    case 0xa4 where !input:  // Modem control, inverted
      line.dataTerminalReady = setup.value & 0x20 == 0
      line.requestToSend = setup.value & 0x40 == 0
      return .ack
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    guard enabled, line.bitsPerSecond != 0 else {
      noteProtocolError("bytes sent before the chip was set up")
      return .stall
    }
    if holdsOutput { return .nak }
    sent += data
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    switch endpoint {
    case 0x81:
      guard statusOwed else { return .nak }
      statusOwed = false
      return .data([0x08, 0, status, 0, 0, 0, 0, 0])
    case 0x82:
      guard enabled, bytesWaiting > 0 else { return .nak }
      return .data(take(length))
    default: return .stall
    }
  }
}

/// A release of Prolific's PL2303 family as its descriptor announces it.
public enum SimulatedPL2303Release: Equatable, Sendable {
  case h, hx, hxd, ta, tb, gt, hxn
}

/// A single-port PL2303-family bridge. The line coding is the class-shaped
/// seven-byte request the chips share; the first four bytes are either the
/// rate itself or a divisor encoding with bit 31 set. The interrupt status
/// packet carries the modem lines and UART errors in its ninth byte.
public final class SimulatedPL2303: SimulatedSerialBridge {
  public let releaseKind: SimulatedPL2303Release
  public private(set) var release: UInt16
  /// Errors the UART has to tell in its next status packet: bit 2 break,
  /// 4 framing, 5 parity and 6 overrun of the status byte.
  public var lineErrors: UInt8 = 0 { didSet { if lineErrors != 0 { statusOwed = true } } }
  private var statusOwed = false
  private var registers: [UInt16: UInt8] = [:]

  private let interfaceNumber: UInt8

  public init(release: SimulatedPL2303Release = .hxn, splitStatusEndpoint: Bool = false) {
    releaseKind = release
    self.release = 0x0400
    interfaceNumber = splitStatusEndpoint ? 1 : 0
    let highSpeed: Bool
    switch release {
    case .h, .hx, .hxd: highSpeed = false
    case .ta, .tb, .gt, .hxn: highSpeed = true
    }
    let packet = UInt16(highSpeed ? 512 : 64)
    let interrupt = SimulatedEndpoint(address: 0x81, attributes: 3, maxPacket: 10, interval: 1)
    let bulkIn = SimulatedEndpoint(address: 0x82, attributes: 2, maxPacket: packet, interval: 0)
    let bulkOut = SimulatedEndpoint(address: 0x02, attributes: 2, maxPacket: packet, interval: 0)
    var interfaces = [
      SimulatedInterface(
        number: 0, classCode: 0xff,
        endpoints: splitStatusEndpoint ? [interrupt] : [interrupt, bulkIn, bulkOut])
    ]
    if splitStatusEndpoint {
      interfaces.append(
        SimulatedInterface(number: 1, classCode: 0xff, endpoints: [bulkIn, bulkOut]))
    }
    super.init(
      speed: highSpeed ? .high : .full,
      configurations: [SimulatedConfiguration(attributes: 0xa0, interfaces: interfaces)],
      usbVersion: highSpeed ? 0x0200 : 0x0110)
    vendor = 0x067b
    switch release {
    case .h:
      product = 0x2303
      self.release = 0x0100
    case .hx:
      product = 0x2303
      self.release = 0x0300
    case .hxd:
      product = 0x2303
      self.release = 0x0400
    case .ta:
      product = 0x2303
      self.release = 0x0300
    case .tb:
      product = 0x2304
      self.release = 0x0500
    case .gt:
      product = 0x2303
      self.release = 0x0300
    case .hxn:
      product = 0x23d3
      self.release = 0x0400
    }
  }

  public override var controlPacketBytes: UInt8 {
    releaseKind == .h ? 8 : 64
  }

  public override func deviceDescriptor() -> [UInt8] {
    var bytes = super.deviceDescriptor()
    bytes[12] = UInt8(release & 0xff)
    bytes[13] = UInt8(release >> 8)
    return bytes
  }

  override func inputsChanged() { statusOwed = true }

  private var maximumRate: UInt32 {
    switch releaseKind {
    case .h: return 1_228_800
    case .hx: return 6_000_000
    case .ta: return 6_000_000
    case .hxd, .tb, .gt, .hxn: return 12_000_000
    }
  }

  /// The rate the first four bytes of a line coding give the chip, or nil
  /// for an encoding it does not have.
  private func rate(_ bytes: [UInt8]) -> UInt32? {
    let raw = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
    if raw & 0x8000_0000 == 0 {
      if releaseKind == .gt || releaseKind == .hxn { return raw <= maximumRate ? raw : nil }
      let direct: [UInt32] = [
        75, 150, 300, 600, 1200, 1800, 2400, 3600, 4800, 7200, 9600, 14_400, 19_200,
        28_800, 38_400, 57_600, 115_200, 230_400, 460_800, 614_400, 921_600, 1_228_800,
        2_457_600, 3_000_000, 6_000_000,
      ]
      return direct.contains(raw) && raw <= maximumRate ? raw : nil
    }
    if releaseKind == .gt || releaseKind == .hxn { return nil }
    let baseline: UInt64 = 384_000_000
    let mantissa: UInt64
    let shift: UInt64
    if releaseKind == .ta || releaseKind == .tb {
      mantissa = UInt64(bytes[0]) | UInt64(bytes[1] & 0x07) << 8
      let exponent = UInt64(bytes[2] & 1) | UInt64(bytes[1] >> 4)
      shift = exponent
    } else {
      mantissa = UInt64(bytes[0]) | UInt64(bytes[1] & 1) << 8
      let exponent = UInt64(bytes[1] >> 1 & 0x07)
      shift = exponent * 2
    }
    guard mantissa != 0, shift < 63 else { return nil }
    let rate = (baseline / mantissa) >> shift
    guard rate <= maximumRate, rate <= UInt32.max else { return nil }
    return UInt32(rate)
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    let before = line
    defer { if line != before { lineChanged() } }
    switch (setup.requestType, setup.request) {
    case (0x21, 0x20):  // SET_LINE_CODING shaped request
      guard setup.index == interfaceNumber, data.count == 7 else {
        noteProtocolError("a line coding for another interface or of another length")
        return .stall
      }
      guard let rate = rate(Array(data[..<4])), rate > 0 else {
        noteProtocolError("a rate encoding the chip does not have")
        return .stall
      }
      guard data[4] <= 2, data[5] <= 4, (5...8).contains(data[6]) else {
        noteProtocolError("framing the chip does not have")
        return .stall
      }
      line.bitsPerSecond = rate
      line.stopHalves = data[4] + 2
      line.parity = data[5]
      line.dataBits = data[6]
      enabled = true
      return .ack
    case (0x21, 0x22):  // DTR and RTS
      guard setup.index == interfaceNumber, setup.value & ~3 == 0 else {
        noteProtocolError("control lines for another interface or with reserved bits")
        return .stall
      }
      line.dataTerminalReady = setup.value & 1 != 0
      line.requestToSend = setup.value & 2 != 0
      return .ack
    case (0x21, 0x23):  // BREAK: 0xffff holds the line, zero ends it
      guard setup.index == interfaceNumber, setup.value == 0xffff || setup.value == 0 else {
        noteProtocolError("a break control the chip does not have")
        return .stall
      }
      line.breaking = setup.value == 0xffff
      return .ack
    case (0x40, 1), (0x40, 0x80):  // Vendor write
      guard (releaseKind != .hxn && releaseKind != .gt) || setup.request == 0x80 else {
        noteProtocolError("the old vendor write request on a new release")
        return .stall
      }
      registers[setup.value] = UInt8(truncatingIfNeeded: setup.index)
      return .ack
    case (0xc0, 1), (0xc0, 0x81):  // Vendor read
      if (releaseKind == .hxn || releaseKind == .gt) && setup.request == 1 && setup.value == 0x8080 {
        // The HX-status probe is how a driver asks whether the chip is a
        // TA; declining it is the answer, not a protocol violation.
        return .stall
      }
      guard (releaseKind != .hxn && releaseKind != .gt) || setup.request == 0x81 else {
        noteProtocolError("the old vendor read request on a new release")
        return .stall
      }
      return .data([registers[setup.value] ?? 0])
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x02 else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    guard enabled, line.bitsPerSecond != 0 else {
      noteProtocolError("bytes sent before the chip was set up")
      return .stall
    }
    if holdsOutput { return .nak }
    sent += data
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    switch endpoint {
    case 0x81:
      guard statusOwed else { return .nak }
      statusOwed = false
      var status: UInt8 = lineErrors
      if inputs.carrier { status |= 0x01 }
      if inputs.dataSetReady { status |= 0x02 }
      if inputs.ring { status |= 0x08 }
      lineErrors = 0
      return .data([0, 0, 0, 0, 0, 0, 0, 0, status, 0])
    case 0x82:
      guard enabled, bytesWaiting > 0 else { return .nak }
      return .data(take(length))
    default: return .stall
    }
  }
}

/// A Prolific PL256x multi-port bridge: the PL2533, PL2543 or PL2565 in
/// its two- or four-port form. Every port is a vendor interface with an
/// interrupt and a bulk pair; the line coding and control-line requests
/// keep the PL2303's class-shaped form and name their interface, while
/// opening a port resets it through the multi-port vendor request. Rates
/// are written directly, without the older divisor encodings.
public final class SimulatedPL256X: SimulatedSerialBridge {
  /// One UART of the chip and what the host did to it.
  public final class Port {
    public internal(set) var line = Line()
    public internal(set) var enabled = false
    public internal(set) var sent: [UInt8] = []
    public internal(set) var lineChangedAfter: [Int] = []
    public internal(set) var inputs = Inputs()
    /// Errors the UART has to tell in its next status packet: bit 2 break,
    /// 4 framing, 5 parity and 6 overrun of the status byte.
    public var lineErrors: UInt8 = 0 { didSet { if lineErrors != 0 { statusOwed = true } } }
    public internal(set) var resets = 0
    var statusOwed = false
    var incoming: [UInt8] = []
    var incomingHead = 0

    var bytesWaiting: Int { incoming.count - incomingHead }

    func take(_ count: Int) -> [UInt8] {
      let count = min(count, bytesWaiting)
      let bytes = Array(incoming[incomingHead..<incomingHead + count])
      incomingHead += count
      if incomingHead == incoming.count {
        incoming.removeAll(keepingCapacity: true)
        incomingHead = 0
      }
      return bytes
    }
  }

  /// bcdDevice, by which hosts tell the family member and port count apart.
  public let release: UInt16
  public private(set) var ports: [Port]

  /// A chip of `count` ports. The release is the member's descriptor
  /// release: 0x3302/0x3304 PL2533, 0x4302/0x4304 PL2543, and
  /// 0x6502/0x6504/0x6506 PL2565.
  public init(ports count: Int = 4, release requestedRelease: UInt16? = nil) {
    precondition(count == 2 || count == 4, "the family has chips of two and of four ports")
    release = requestedRelease ?? (count == 2 ? 0x6502 : 0x6504)
    ports = (0..<count).map { _ in Port() }
    var interfaces: [SimulatedInterface] = []
    for port in 0..<UInt8(count) {
      interfaces.append(
        SimulatedInterface(
          number: port, classCode: 0xff,
          endpoints: [
            SimulatedEndpoint(address: 0x81 + 3 * port, attributes: 3, maxPacket: 10, interval: 1),
            SimulatedEndpoint(address: 0x82 + 3 * port, attributes: 2, maxPacket: 512, interval: 0),
            SimulatedEndpoint(address: 0x03 + 3 * port, attributes: 2, maxPacket: 512, interval: 0),
          ]))
    }
    super.init(
      speed: .high,
      configurations: [SimulatedConfiguration(attributes: 0xa0, interfaces: interfaces)],
      usbVersion: 0x0200)
    vendor = 0x067b
    product = 0x2533
  }

  public override func deviceDescriptor() -> [UInt8] {
    var bytes = super.deviceDescriptor()
    bytes[12] = UInt8(release & 0xff)
    bytes[13] = UInt8(release >> 8)
    return bytes
  }

  public override func reset() {
    super.reset()
    for port in ports {
      port.line = Line()
      port.enabled = false
      port.sent = []
      port.lineChangedAfter = []
    }
  }

  /// Bytes arrive on one port's line.
  public func receive(_ bytes: [UInt8], port: Int) {
    ports[port].incoming += bytes
  }

  /// The far end moves one port's lines.
  public func setInputs(_ inputs: Inputs, port: Int) {
    let port = ports[port]
    guard inputs != port.inputs else { return }
    port.inputs = inputs
    port.statusOwed = true
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    guard setup.index < UInt16(ports.count) else {
      noteProtocolError("a request to a port the chip does not have")
      return .stall
    }
    let port = ports[Int(setup.index)]
    let before = port.line
    defer {
      if port.line != before { port.lineChangedAfter.append(port.sent.count) }
    }
    switch (setup.requestType, setup.request) {
    case (0x21, 0x20):  // SET_LINE_CODING shaped request
      guard data.count == 7 else {
        noteProtocolError("a line coding of \(data.count) bytes")
        return .stall
      }
      let rate = UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16
        | UInt32(data[3]) << 24
      guard rate & 0x8000_0000 == 0, rate > 0, rate <= 24_000_000 else {
        noteProtocolError("a rate encoding the multi-port chip does not have")
        return .stall
      }
      guard data[4] <= 2, data[5] <= 4, (5...8).contains(data[6]) else {
        noteProtocolError("framing the chip does not have")
        return .stall
      }
      port.line.bitsPerSecond = rate
      port.line.stopHalves = data[4] + 2
      port.line.parity = data[5]
      port.line.dataBits = data[6]
      port.enabled = true
      return .ack
    case (0x21, 0x22):  // DTR and RTS
      guard setup.value & ~3 == 0 else {
        noteProtocolError("control lines with reserved bits")
        return .stall
      }
      port.line.dataTerminalReady = setup.value & 1 != 0
      port.line.requestToSend = setup.value & 2 != 0
      return .ack
    case (0x21, 0x23):  // BREAK: 0xffff holds the line, zero ends it
      guard setup.value == 0xffff || setup.value == 0 else {
        noteProtocolError("a break control the chip does not have")
        return .stall
      }
      port.line.breaking = setup.value == 0xffff
      return .ack
    case (0x40, 0x96):  // UART reset of this interface
      guard setup.value == 0 else {
        noteProtocolError("a UART reset with reserved value bits")
        return .stall
      }
      port.resets += 1
      return .ack
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  /// The port whose bulk OUT endpoint `endpoint` is.
  private func outputPort(_ endpoint: UInt8) -> Int? {
    guard endpoint >= 0x03, (endpoint - 0x03) % 3 == 0 else { return nil }
    let port = Int((endpoint - 0x03) / 3)
    return port < ports.count ? port : nil
  }

  /// The port whose bulk or interrupt IN endpoint `endpoint` is.
  private func inputPort(_ endpoint: UInt8) -> (port: Int, interrupt: Bool)? {
    guard endpoint >= 0x81 else { return nil }
    let offset = endpoint - 0x81
    guard offset % 3 <= 1 else { return nil }
    let port = Int(offset / 3)
    guard port < ports.count else { return nil }
    return (port, offset % 3 == 0)
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard let index = outputPort(endpoint) else { return .stall }
    let port = ports[index]
    if stallNext.remove(endpoint) != nil { return .stall }
    guard port.enabled, port.line.bitsPerSecond != 0 else {
      noteProtocolError("bytes sent before the port was set up")
      return .stall
    }
    if holdsOutput { return .nak }
    port.sent += data
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    guard let (index, interrupt) = inputPort(endpoint) else { return .stall }
    let port = ports[index]
    if interrupt {
      guard port.statusOwed else { return .nak }
      port.statusOwed = false
      var status: UInt8 = port.lineErrors
      if port.inputs.carrier { status |= 0x01 }
      if port.inputs.dataSetReady { status |= 0x02 }
      if port.inputs.ring { status |= 0x08 }
      port.lineErrors = 0
      return .data([0, 0, 0, 0, 0, 0, 0, 0, status, 0])
    }
    guard port.enabled, port.bytesWaiting > 0 else { return .nak }
    return .data(port.take(length))
  }
}

/// An FTDI multi-port chip: the FT2232C (full speed, two ports), the
/// FT2232H (high speed, two) or the FT4232H (high speed, four). Every port
/// is one vendor interface with a bulk pair of its own, and every request
/// names its port in the index's low byte: the channel, one more than the
/// interface number. The divisor's bits 16 and up, which the chips before
/// channels put in the index's low bits, move to its high byte.
public final class SimulatedFTDIMulti: SimulatedSerialBridge {
  /// One port of the chip: a UART and what the host did to it.
  public final class Port {
    /// The line as the port's registers have it.
    public internal(set) var line = Line()
    /// Bytes the host sent on this port, in order, and how many it had
    /// sent when each change of the line arrived.
    public internal(set) var sent: [UInt8] = []
    public internal(set) var lineChangedAfter: [Int] = []
    /// The far end's lines into the port.
    public internal(set) var inputs = Inputs()
    /// Errors the UART saw since it last told: bit 1 overrun, 2 parity,
    /// 3 framing, 4 break.
    public var lineErrors: UInt8 = 0 { didSet { if lineErrors != 0 { statusOwed = true } } }
    public internal(set) var flowControl: UInt16 = 0
    public internal(set) var resets = 0
    var statusOwed = false
    var incoming: [UInt8] = []
    var incomingHead = 0

    var bytesWaiting: Int { incoming.count - incomingHead }

    func take(_ count: Int) -> [UInt8] {
      let count = min(count, bytesWaiting)
      let bytes = Array(incoming[incomingHead..<incomingHead + count])
      incomingHead += count
      if incomingHead == incoming.count {
        incoming.removeAll(keepingCapacity: true)
        incomingHead = 0
      }
      return bytes
    }
  }

  public let highSpeed: Bool
  /// bcdDevice, by which hosts tell the chips apart.
  public let release: UInt16
  public private(set) var ports: [Port]
  private let packet: Int

  /// A chip of `count` ports: two or four, the only counts the family
  /// sells. The full-speed two-port chip is the FT2232C; the high-speed
  /// ones the FT2232H, FT4232H, FT2232HP/FT2233HP, FT4232HP/FT4233HP and
  /// FT4232HA. The HP chips' power-delivery function is outside the UARTs
  /// this model answers.
  public init(
    ports count: Int, highSpeed: Bool, product requestedProduct: UInt16? = nil,
    release requestedRelease: UInt16? = nil
  ) {
    precondition(count == 2 || count == 4, "the family has chips of two and of four ports")
    self.highSpeed = highSpeed
    release = requestedRelease ?? (highSpeed ? (count == 2 ? 0x0700 : 0x0800) : 0x0500)
    packet = highSpeed ? 512 : 64
    ports = (0..<count).map { _ in Port() }
    var interfaces: [SimulatedInterface] = []
    for port in 0..<UInt8(count) {
      interfaces.append(
        SimulatedInterface(
          number: port, classCode: 0xff, subclass: 0xff, interfaceProtocol: 0xff,
          endpoints: [
            SimulatedEndpoint(
              address: 0x81 + 2 * port, attributes: 2, maxPacket: UInt16(highSpeed ? 512 : 64),
              interval: 0),
            SimulatedEndpoint(
              address: 0x02 + 2 * port, attributes: 2, maxPacket: UInt16(highSpeed ? 512 : 64),
              interval: 0),
          ]))
    }
    super.init(
      speed: highSpeed ? .high : .full,
      configurations: [SimulatedConfiguration(interfaces: interfaces)],
      usbVersion: highSpeed ? 0x0200 : 0x0110)
    vendor = 0x0403
    product = requestedProduct ?? (count == 4 ? 0x6011 : 0x6010)
    // The UARTs run from power-on.
    enabled = true
  }

  public override func deviceDescriptor() -> [UInt8] {
    var bytes = super.deviceDescriptor()
    bytes[12] = UInt8(release & 0xff)
    bytes[13] = UInt8(release >> 8)
    return bytes
  }

  public override func reset() {
    super.reset()
    enabled = true
    for port in ports {
      port.line = Line()
      port.sent = []
      port.lineChangedAfter = []
    }
  }

  /// Bytes arrive on one port's line.
  public func receive(_ bytes: [UInt8], port: Int) {
    ports[port].incoming += bytes
  }

  /// The far end moves one port's lines.
  public func setInputs(_ inputs: Inputs, port: Int) {
    let port = ports[port]
    guard inputs != port.inputs else { return }
    port.inputs = inputs
    port.statusOwed = true
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    if stallControlNext > 0 { stallControlNext -= 1; return .stall }
    // Vendor requests to the device, every one naming its port in the
    // index's low byte.
    guard setup.requestType == 0x40 else {
      noteProtocolError("a request that is not a vendor request to the device")
      return .stall
    }
    let channel = setup.index & 0xff
    guard channel >= 1, Int(channel) <= ports.count else {
      noteProtocolError("a request to a channel the chip does not have")
      return .stall
    }
    let port = ports[Int(channel) - 1]
    let before = port.line
    defer {
      if port.line != before { port.lineChangedAfter.append(port.sent.count) }
    }
    switch setup.request {
    case 0:  // Reset
      guard setup.value <= 2 else {
        noteProtocolError("a reset of something the chip does not have")
        return .stall
      }
      port.resets += 1
      return .ack
    case 1:  // Modem control: levels below, which to change above
      guard setup.value & ~0x0303 == 0 else {
        noteProtocolError("a modem control with reserved bits")
        return .stall
      }
      if setup.value & 0x0100 != 0 { port.line.dataTerminalReady = setup.value & 1 != 0 }
      if setup.value & 0x0200 != 0 { port.line.requestToSend = setup.value & 2 != 0 }
      return .ack
    case 2:  // Flow control
      port.flowControl = setup.index & 0xff00
      return .ack
    case 3:  // Baud rate, the divisor's bits 16 and up in the high byte
      let high = UInt32(setup.index >> 8)
      guard high & ~(highSpeed ? 0b11 : 0b1) == 0 else {
        noteProtocolError("a divisor with bits the chip does not have")
        return .stall
      }
      let divisor = UInt32(setup.value) | (high & 1) << 16
      let whole = divisor & 0x3fff
      // The code of the fraction, in eighths.
      let eighths: [UInt32] = [0, 4, 2, 1, 3, 5, 6, 7]
      var scaled = whole * 8 + eighths[Int(divisor >> 14 & 7)]
      if divisor == 0 { scaled = 8 } else if divisor == 1 { scaled = 12 }
      guard scaled >= 8, scaled < 16 ? scaled == 8 || scaled == 12 : true else {
        noteProtocolError("a divisor between one and two that is not one and a half")
        return .stall
      }
      // 3 MHz, or with bit 17 the high speed chip's 12 MHz.
      let clock: UInt32 = highSpeed && high & 2 != 0 ? 12_000_000 : 3_000_000
      port.line.bitsPerSecond = clock * 8 / scaled
      return .ack
    case 4:  // Data characteristics
      let bits = setup.value & 0xff
      let parity = setup.value >> 8 & 7
      let stop = setup.value >> 11 & 3
      guard bits == 7 || bits == 8, parity <= 4, stop <= 2, setup.value >> 15 == 0 else {
        noteProtocolError("data characteristics the chip does not have")
        return .stall
      }
      port.line.dataBits = UInt8(bits)
      port.line.parity = UInt8(parity)
      port.line.stopHalves = UInt8(stop) + 2
      // Bit 14 is TX ON: the line is held in the break state while it
      // stands, until a data-characteristics request without it.
      port.line.breaking = setup.value & 0x4000 != 0
      return .ack
    case 9:  // Latency timer
      return .ack
    default:
      noteProtocolError("request \(setup.request), which this model of the chip does not have")
      return .stall
    }
  }

  /// The port whose bulk OUT endpoint `endpoint` is.
  private func outputPort(_ endpoint: UInt8) -> Int? {
    guard endpoint >= 0x02, endpoint < 0x02 + 2 * ports.count, endpoint & 1 == 0 else { return nil }
    return Int(endpoint - 0x02) / 2
  }

  /// The port whose bulk IN endpoint `endpoint` is.
  private func inputPort(_ endpoint: UInt8) -> Int? {
    guard endpoint >= 0x81, endpoint < 0x81 + 2 * ports.count, endpoint & 1 == 1 else { return nil }
    return Int(endpoint - 0x81) / 2
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard let port = outputPort(endpoint).map({ ports[$0] }) else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    if holdsOutput { return .nak }
    port.sent += data
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard let port = inputPort(endpoint).map({ ports[$0] }) else { return .stall }
    if stallNext.remove(endpoint) != nil { return .stall }
    guard port.bytesWaiting > 0 || port.statusOwed, length >= 2 else { return .nak }
    // Every packet starts with the modem status and the line status
    // (AN232B-04); the errors are told once.
    var bytes: [UInt8] = []
    repeat {
      let modem: UInt8 =
        0x01 | (port.inputs.dataSetReady ? 0x20 : 0) | (port.inputs.ring ? 0x40 : 0)
        | (port.inputs.carrier ? 0x80 : 0)
      bytes += [modem, 0x60 | port.lineErrors]
      port.lineErrors = 0
      bytes += port.take(min(packet - 2, length - bytes.count))
    } while port.bytesWaiting > 0 && length - bytes.count > 2 && bytes.count % packet == 0
    port.statusOwed = false
    return .data(bytes)
  }
}
