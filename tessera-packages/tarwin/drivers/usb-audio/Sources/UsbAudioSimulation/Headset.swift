import TarwinDeviceKit
import UsbSimulation

/// A USB headset for tests: an audio function as the class specifications
/// (USB Audio 1.0 at full speed, 2.0 at high speed) describe one, written
/// from those texts and sharing nothing with the driver. Stereo playback
/// to headphones and mono capture from a microphone, each behind a feature
/// unit. It checks what the host does against the class rules and records
/// each breach in `protocolErrors`.
///
/// Entities: 1 USB input terminal, 2 feature unit, 3 headphones; 4
/// microphone, 5 feature unit, 6 USB output terminal; 9 the clock
/// (revision 2). Interfaces: 0 control, 1 playback, 2 capture.
public final class SimulatedHeadset: SimulatedUsbDevice {
  public struct Options: Sendable {
    /// Audio 2.0 at high speed; otherwise Audio 1.0 at full speed.
    public var revisionTwo = false
    /// Playback runs on the device's own clock, which it reports on a
    /// feedback endpoint; otherwise the device adapts to the host.
    public var asynchronous = false
    /// Playback runs on the device's own clock and is paced by an input
    /// data endpoint of its own setting (implicit feedback), not by a
    /// feedback endpoint. This implies `asynchronous`.
    public var implicitFeedback = false
    /// How far the device's clock is from the nominal rate, in parts per
    /// million.
    public var clockOffset = 0
    public var rates: [UInt32] = [44100, 48000]
    /// The volume and mute controls are per channel, not on the master.
    public var perChannelControls = false
    /// Whether the feature units have volume and mute at all.
    public var controls = true
    /// Whether the control interface has a status endpoint.
    public var status = true
    /// Revision 2: whether the headphone terminal reports its jack.
    public var connector = true
    /// Revision 2: whether the clock's frequency can be set.
    public var clockSettable = true
    /// Revision 2: bInterval of the data endpoints (4 is a millisecond).
    public var interval: UInt8 = 4
    /// A second playback setting of 24-bit samples.
    public var wideSetting = true
    /// A playback setting of 8-bit samples; unsigned PCM8 unless
    /// `signedEightBit` is set, when it is signed one-byte PCM.
    public var eightBitSetting = false
    public var signedEightBit = false
    /// Keep every byte played, not only their count.
    public var keepsSamples = true
    /// Volume range in 1/256 dB.
    public var volumeMinimum: Int16 = -0x4000
    public var volumeMaximum: Int16 = 0
    public var volumeStep: UInt16 = 0x0100
    /// Revision 1: the feature units stall a request for the greatest volume.
    public var hidesVolumeMaximum = false
    /// The playback path runs through a selector unit (7) whose other
    /// input is an analog line terminal (8); the USB terminal is its
    /// second pin, and the device powers up on the first, so the host
    /// that does not select is not heard.
    public var selector = false
    /// Revision 2: the clock reaches the terminals through a clock
    /// selector (10) of one input, which the host has to take.
    public var clockSelector = false
    /// The selectors stall a host that switches their input, as a device
    /// whose selection cannot be set does.
    public var refusesSelection = false
    /// The playback path runs through a mixer unit (11) after its feature
    /// unit: the feature carries mute, and the mixer's matrix carries the
    /// stereo volume. Revision 1's matrix rows are its two input channels;
    /// revision 2's row is the input pin, with one matrix control for each
    /// output channel.
    public var mixer = false
    public init() {}
  }

  public let options: Options
  /// Bytes the host played, in order, when `keepsSamples`.
  public private(set) var played: [UInt8] = []
  public private(set) var playedFrames = 0
  /// Frames in each playback packet taken, when `keepsSamples`.
  public private(set) var packetFrames: [Int] = []
  public private(set) var capturedFrames = 0
  /// The rate in effect: the clock's, or the last one an endpoint was told.
  public private(set) var rate: UInt32
  /// Volume and mute by feature unit and channel.
  public private(set) var volumes: [UInt16: Int16] = [:]
  public private(set) var mutes: [UInt16: Bool] = [:]
  public private(set) var plugged = true
  /// The pin each selector unit and clock selector is switched to,
  /// counting from one; zero is power-up, nothing selected.
  public private(set) var selections: [UInt8: UInt8] = [:]
  /// The microphone stops sending.
  public var captureSilent = false

  private var notifications: [[UInt8]] = []
  private var playbackBalance = 0  // 16.16 frames ahead of the device's clock
  private var captureCarry: UInt64 = 0
  private var implicitCarry: UInt64 = 0
  private var captureSample: UInt16 = 0
  private var driftReported = false

  private var two: Bool { options.revisionTwo }
  /// Bytes in one stereo frame of the playback alternate in effect.
  private var playbackFrameBytes: Int {
    switch alternates[1] ?? 0 {
    case 2: return 6
    case 3: return 2
    default: return 4
    }
  }
  /// Microseconds between service intervals of the data endpoints.
  public var servicePeriod: Int { two ? 125 << Int(options.interval - 1) : 1000 }
  /// The rate the device's own clock gives, in frames a second, 16.16.
  private var deviceRate: UInt64 {
    let nominal = UInt64(rate) << 16
    guard options.asynchronous || options.implicitFeedback else { return nominal }
    return UInt64(Int64(nominal) + Int64(nominal) * Int64(options.clockOffset) / 1_000_000)
  }

  public init(_ options: Options = Options()) {
    self.options = options
    rate = options.rates[0]
    let two = options.revisionTwo
    let most = Int(options.rates.max()!)
    let period = two ? 125 << Int(options.interval - 1) : 1000
    func packet(_ frameBytes: Int) -> UInt16 {
      UInt16(((most * period + 999_999) / 1_000_000 + 1) * frameBytes)
    }
    let interval: UInt8 = two ? options.interval : 1

    // The control interface's entities.
    func feature(_ id: UInt8, source: UInt8, channels: Int) -> [UInt8] {
      let has: UInt8 = options.controls ? 1 : 0
      let master = options.perChannelControls ? 0 : has
      let each = options.perChannelControls ? has : 0
      if two {
        var d: [UInt8] = [UInt8(6 + 4 * (channels + 1)), 0x24, 6, id, source]
        d += [master * 0x0f, 0, 0, 0]
        for _ in 0..<channels { d += [each * 0x0f, 0, 0, 0] }
        return d + [0]
      }
      var d: [UInt8] = [UInt8(7 + channels + 1), 0x24, 6, id, source, 1, master * 3]
      for _ in 0..<channels { d.append(each * 3) }
      return d + [0]
    }
    // The clock entity the terminals name: the source itself, or the
    // clock selector it stands behind.
    let clock: UInt8 = options.clockSelector ? 10 : 9
    // What feeds the playback feature unit: the USB terminal, or the
    // selector the USB terminal is one input of. The headphones are fed
    // by that unit directly, or by the mixer behind it.
    let playbackSource: UInt8 = options.selector ? 7 : 1
    let playbackOutputSource: UInt8 = options.mixer ? 11 : 2
    var entities: [UInt8] = []
    if two {
      entities += [8, 0x24, 0x0a, 9, 3, options.clockSettable ? 0x07 : 0x05, 0, 0]
      if options.clockSelector {
        entities += [8, 0x24, 0x0b, 10, 1, 9, 3, 0]
      }
      entities += [17, 0x24, 2, 1, 0x01, 0x01, 0, clock, 2, 3, 0, 0, 0, 0, 0, 0, 0]
      if options.selector {
        entities += [17, 0x24, 2, 8, 0x01, 0x06, 0, clock, 2, 3, 0, 0, 0, 0, 0, 0, 0]
        entities += [9, 0x24, 5, 7, 2, 8, 1, 3, 0]
      }
      entities += feature(2, source: playbackSource, channels: 2)
      if options.mixer {
        // One stereo input pin, two output channels; both cells of the
        // pin's row programmable, then the unit's bmControls and iMixer.
        entities += [15, 0x24, 4, 11, 1, 2, 2, 3, 0, 0, 0, 0, 0xc0, 0, 0]
      }
      entities += [12, 0x24, 3, 3, 0x02, 0x03, 0, playbackOutputSource, clock, options.connector ? 0x04 : 0, 0, 0]
      entities += [17, 0x24, 2, 4, 0x01, 0x02, 0, clock, 1, 0, 0, 0, 0, 0, 0, 0, 0]
      entities += feature(5, source: 4, channels: 1)
      entities += [12, 0x24, 3, 6, 0x01, 0x01, 0, 5, clock, 0, 0, 0]
      let total = 9 + entities.count
      entities = [9, 0x24, 1, 0x00, 0x02, 4, UInt8(total & 0xff), UInt8(total >> 8), 0] + entities
    } else {
      entities += [12, 0x24, 2, 1, 0x01, 0x01, 0, 2, 3, 0, 0, 0]
      if options.selector {
        entities += [12, 0x24, 2, 8, 0x01, 0x06, 0, 2, 3, 0, 0, 0]
        entities += [8, 0x24, 5, 7, 2, 8, 1, 0]
      }
      entities += feature(2, source: playbackSource, channels: 2)
      if options.mixer {
        // Two input channels and two output channels; input 1 reaches
        // output 1 and input 2 output 2 (bits 0 and 3, most significant
        // first), then iMixer.
        entities += [12, 0x24, 4, 11, 1, 2, 2, 3, 0, 0, 0x88, 0]
      }
      entities += [9, 0x24, 3, 3, 0x02, 0x03, 0, playbackOutputSource, 0]
      entities += [12, 0x24, 2, 4, 0x01, 0x02, 0, 1, 0, 0, 0, 0]
      entities += feature(5, source: 4, channels: 1)
      entities += [9, 0x24, 3, 6, 0x01, 0x01, 0, 5, 0]
      let total = 10 + entities.count
      entities = [10, 0x24, 1, 0x00, 0x01, UInt8(total & 0xff), UInt8(total >> 8), 2, 1, 2] + entities
    }
    let version: UInt8 = two ? 0x20 : 0
    var interfaces = [
      SimulatedInterface(
        number: 0, alternate: 0, classCode: 1, subclass: 1, interfaceProtocol: version,
        endpoints: options.status
          ? [SimulatedEndpoint(address: 0x83, attributes: 3, maxPacket: 16, interval: two ? 7 : 8)]
          : [], extra: entities)
    ]

    // A streaming setting's class descriptors.
    func format(link: UInt8, channels: UInt8, bytes: UInt8, pcm8: Bool = false) -> [UInt8] {
      if two {
        // bmFormats: bit 0 signed PCM, bit 1 PCM8, bit 2 IEEE float.
        let format: UInt8 = pcm8 ? (options.signedEightBit ? 1 : 2) : 1
        return [
          16, 0x24, 1, link, 0, 1, format, 0, 0, 0, channels, channels == 2 ? 3 : 0, 0, 0, 0, 0,
          6, 0x24, 2, 1, bytes, bytes * 8,
        ]
      }
      let tag: UInt8 = pcm8 ? (options.signedEightBit ? 1 : 2) : 1
      var d: [UInt8] = [7, 0x24, 1, link, 1, tag, 0x00]
      d += [UInt8(8 + 3 * options.rates.count), 0x24, 2, 1, channels, bytes, bytes * 8, UInt8(options.rates.count)]
      for rate in options.rates { d += [UInt8(rate & 0xff), UInt8(rate >> 8 & 0xff), UInt8(rate >> 16)] }
      return d
    }
    func data(_ address: UInt8, _ attributes: UInt8, _ frameBytes: Int, synch: UInt8 = 0)
      -> SimulatedEndpoint
    {
      var endpoint = SimulatedEndpoint(
        address: address, attributes: attributes, maxPacket: packet(frameBytes), interval: interval)
      if two {
        endpoint.extra = [8, 0x25, 1, 0, 0, 0, 0, 0]
      } else {
        endpoint.audio = (0, synch)
        // The endpoint has a sampling frequency control.
        endpoint.extra = [7, 0x25, 1, 0x01, 0, 0, 0]
      }
      return endpoint
    }
    func playback(_ alternate: UInt8, bytes: UInt8, pcm8: Bool = false) -> SimulatedInterface {
      let asynchronous = options.asynchronous || options.implicitFeedback
      var endpoints = [
        data(
          0x01, asynchronous ? 0x05 : 0x09, 2 * Int(bytes),
          synch: options.implicitFeedback ? 0x84 : asynchronous ? 0x81 : 0)
      ]
      if options.asynchronous && !options.implicitFeedback {
        var feedback = SimulatedEndpoint(
          address: 0x81, attributes: 0x11, maxPacket: two ? 4 : 3, interval: interval)
        if !two { feedback.audio = (2, 0) }
        endpoints.append(feedback)
      }
      if options.implicitFeedback {
        // Usage 2: this input carries the data the output is timed by.
        var feedback = SimulatedEndpoint(
          address: 0x84, attributes: 0x25, maxPacket: packet(2 * Int(bytes)), interval: interval)
        if !two { feedback.audio = (0, 0) }
        endpoints.append(feedback)
      }
      return SimulatedInterface(
        number: 1, alternate: alternate, classCode: 1, subclass: 2, interfaceProtocol: version,
        endpoints: endpoints, extra: format(link: 1, channels: 2, bytes: bytes, pcm8: pcm8))
    }
    func idle(_ number: UInt8) -> SimulatedInterface {
      SimulatedInterface(
        number: number, alternate: 0, classCode: 1, subclass: 2, interfaceProtocol: version,
        endpoints: [], extra: [])
    }
    interfaces += [idle(1), playback(1, bytes: 2)]
    if options.wideSetting { interfaces.append(playback(2, bytes: 3)) }
    if options.eightBitSetting { interfaces.append(playback(3, bytes: 1, pcm8: true)) }
    interfaces += [
      idle(2),
      SimulatedInterface(
        number: 2, alternate: 1, classCode: 1, subclass: 2, interfaceProtocol: version,
        endpoints: [data(0x82, 0x05, 2)], extra: format(link: 6, channels: 1, bytes: 2)),
    ]
    super.init(
      speed: two ? .high : .full, configurations: [SimulatedConfiguration(interfaces: interfaces)])
    resetControls()
  }

  private func resetControls() {
    volumes = [:]
    mutes = [:]
    // Power-up: every selector stands on its first input.
    selections = [:]
    if options.selector { selections[7] = 1 }
    if two, options.clockSelector { selections[10] = 1 }
    guard options.controls else { return }
    let channels: [UInt8: [UInt8]] =
      options.perChannelControls ? [2: [1, 2], 5: [1]] : [2: [0], 5: [0]]
    for (unit, list) in channels {
      for channel in list {
        volumes[UInt16(unit) << 8 | UInt16(channel)] = options.volumeMaximum
        mutes[UInt16(unit) << 8 | UInt16(channel)] = false
      }
    }
    if options.mixer {
      // Revision 1's low byte is the output channel (1 and 2); revision
      // 2's is the matrix-control number (0 and 1).
      for channel in two ? [UInt8(0), 1] : [UInt8(1), 2] {
        volumes[UInt16(11) << 8 | UInt16(channel)] = options.volumeMaximum
      }
    }
  }

  public override func reset() {
    super.reset()
    rate = options.rates[0]
    notifications = []
    resetControls()
    restart()
  }

  private func restart() {
    playbackBalance = 0
    captureCarry = 0
    implicitCarry = 0
  }

  /// The person turns the headphones' volume wheel.
  public func turnVolume(to volume: Int16) {
    for key in volumes.keys where key >> 8 == 2 { volumes[key] = volume }
    notify(entity: 2, selector: 2)
  }

  /// The person plugs the headphones in, or pulls them out.
  public func plug(_ plugged: Bool) {
    self.plugged = plugged
    if two, options.connector { notify(entity: 3, selector: 2) }
  }

  private func notify(entity: UInt8, selector: UInt8) {
    guard options.status else { return }
    notifications.append(two ? [0, 1, 0, selector, 0, entity] : [0x80, entity])
  }

  // MARK: Requests

  private func volumeRequest(_ setup: SimulatedSetup, _ data: [UInt8], key: UInt16)
    -> SimulatedResponse
  {
    let reads = setup.requestType & 0x80 != 0
    func bytes(_ value: Int16) -> [UInt8] {
      [UInt8(UInt16(bitPattern: value) & 0xff), UInt8(UInt16(bitPattern: value) >> 8)]
    }
    guard let volume = volumes[key] else { return .stall }
    if reads {
      if two {
        switch setup.request {
        case 0x01: return .data(bytes(volume))
        case 0x02:
          return .data(
            [1, 0] + bytes(options.volumeMinimum) + bytes(options.volumeMaximum)
              + bytes(Int16(bitPattern: options.volumeStep)))
        default: return .stall
        }
      }
      switch setup.request {
      case 0x81: return .data(bytes(volume))
      case 0x82: return .data(bytes(options.volumeMinimum))
      case 0x83:
        return options.hidesVolumeMaximum ? .stall : .data(bytes(options.volumeMaximum))
      case 0x84: return .data(bytes(Int16(bitPattern: options.volumeStep)))
      default: return .stall
      }
    }
    guard setup.request == 0x01, data.count == 2 else {
      noteProtocolError("a volume that is not two bytes")
      return .stall
    }
    let asked = Int16(bitPattern: UInt16(data[0]) | UInt16(data[1]) << 8)
    guard asked >= options.volumeMinimum, asked <= options.volumeMaximum else {
      noteProtocolError("a volume outside the control's range")
      return .stall
    }
    volumes[key] = asked
    return .ack
  }

  private func feature(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse {
    let key = UInt16(setup.index >> 8) << 8 | setup.value & 0xff
    let selector = setup.value >> 8
    let reads = setup.requestType & 0x80 != 0
    switch selector {
    case 1:
      guard let muted = mutes[key] else { return .stall }
      if reads {
        guard setup.request == (two ? 0x01 : 0x81) else { return .stall }
        return .data([muted ? 1 : 0])
      }
      guard setup.request == 0x01, data.count == 1, data[0] <= 1 else {
        noteProtocolError("a mute that is not one byte of zero or one")
        return .stall
      }
      mutes[key] = data[0] == 1
      return .ack
    case 2:
      return volumeRequest(setup, data, key: key)
    default: return .stall
    }
  }

  /// The mixer matrix cells the fixture makes programmable. Revision 1
  /// addresses input channel 1/output 1 and input channel 2/output 2;
  /// revision 2 addresses matrix controls 0 and 1 under selector 1.
  private func mixerRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse {
    let selector = UInt8(setup.value >> 8)
    let channel = UInt8(setup.value & 0xff)
    let valid =
      two
      ? selector == 1 && (channel == 0 || channel == 1)
      : (selector == 1 && channel == 1) || (selector == 2 && channel == 2)
    guard valid else { return .stall }
    let key = UInt16(setup.index >> 8) << 8 | setup.value & 0xff
    return volumeRequest(setup, data, key: key)
  }

  /// A selector unit or clock selector's input control: one byte, the
  /// pin counting from one. Revision 1's selector units carry no control
  /// selector byte; revision 2's controls are the first.
  private func select(_ setup: SimulatedSetup, _ data: [UInt8], entity: UInt8, pins: UInt8)
    -> SimulatedResponse
  {
    let reads = setup.requestType & 0x80 != 0
    let control: UInt8 = entity == 7 && !two ? 0 : 1
    guard setup.value == UInt16(control) << 8 else { return .stall }
    if reads {
      guard setup.request == 0x01 else { return .stall }
      return .data([selections[entity] ?? 1])
    }
    guard !options.refusesSelection else { return .stall }
    guard setup.request == 0x01, data.count == 1 else {
      noteProtocolError("an input selection that is not one byte")
      return .stall
    }
    guard data[0] >= 1, data[0] <= pins else {
      noteProtocolError("an input pin the selector does not have: \(data[0])")
      return .stall
    }
    selections[entity] = data[0]
    return .ack
  }

  private func setRate(_ asked: UInt32) -> SimulatedResponse {
    guard options.rates.contains(asked) else {
      noteProtocolError("a sampling frequency the device does not have: \(asked)")
      return .stall
    }
    rate = asked
    restart()
    return .ack
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    let reads = setup.requestType & 0x80 != 0
    switch setup.requestType & 0x7f {
    case 0x21:
      guard setup.index & 0xff == 0 else { return .stall }
      let entity = UInt8(setup.index >> 8)
      switch entity {
      case 2, 5: return feature(setup, data)
      case 11 where options.mixer: return mixerRequest(setup, data)
      case 7 where options.selector, 10 where two && options.clockSelector:
        return select(setup, data, entity: entity, pins: entity == 7 ? 2 : 1)
      case 9 where two && setup.value == 0x0100:
        if reads {
          switch setup.request {
          case 0x01:
            return .data((0..<4).map { UInt8(truncatingIfNeeded: rate >> (8 * $0)) })
          case 0x02:
            var d: [UInt8] = [UInt8(options.rates.count), 0]
            for rate in options.rates {
              let bytes = (0..<4).map { UInt8(truncatingIfNeeded: rate >> (8 * $0)) }
              d += bytes + bytes + [0, 0, 0, 0]
            }
            return .data(d)
          default: return .stall
          }
        }
        guard options.clockSettable else { return .stall }
        guard setup.request == 0x01, data.count == 4 else {
          noteProtocolError("a clock frequency that is not four bytes")
          return .stall
        }
        if alternates[1] ?? 0 != 0 || alternates[2] ?? 0 != 0 {
          noteProtocolError("the clock was set while a stream ran on it")
        }
        return setRate(UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 | UInt32(data[3]) << 24)
      case 3 where two && options.connector && setup.value == 0x0200 && reads && setup.request == 0x01:
        return .data([plugged ? 2 : 0, plugged ? 3 : 0, 0, 0, 0, 0])
      default: return .stall
      }
    case 0x22 where !two:
      guard setup.value == 0x0100, setup.index == 0x01 || setup.index == 0x82 else { return .stall }
      if reads {
        guard setup.request == 0x81 else { return .stall }
        return .data((0..<3).map { UInt8(truncatingIfNeeded: rate >> (8 * $0)) })
      }
      guard setup.request == 0x01, data.count == 3 else {
        noteProtocolError("a sampling frequency that is not three bytes")
        return .stall
      }
      guard alternates[UInt8(setup.index == 0x01 ? 1 : 2)] ?? 0 != 0 else {
        noteProtocolError("a sampling frequency for an endpoint of a setting not selected")
        return .stall
      }
      return setRate(UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16)
    default: return nil
    }
  }

  public override func interfaceChanged(_ interface: UInt8, alternate: UInt8) { restart() }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x83, !notifications.isEmpty else { return .nak }
    return .data(notifications.removeFirst())
  }

  // MARK: Samples

  public override func isochronousOutput(endpoint: UInt8, data: [UInt8]) {
    guard endpoint == 0x01 else { return }
    let frameBytes = playbackFrameBytes
    guard data.count % frameBytes == 0 else {
      return noteProtocolError("a playback packet that is not whole frames: \(data.count) bytes")
    }
    let frames = data.count / frameBytes
    playedFrames += frames
    // What enters the headphones is the input the selector stands on:
    // the USB terminal's samples only when it is the one selected.
    let audible = !options.selector || selections[7] == 2
    if options.keepsSamples {
      played += audible ? data : [UInt8](repeating: 0, count: data.count)
      packetFrames.append(frames)
    }
    // The device plays at its clock's rate; the host has to keep to it,
    // never more than a frame from it in a packet, nor drifting from it.
    let due = Int(deviceRate * UInt64(servicePeriod) / 1_000_000)
    if abs((frames << 16) - due) >= 2 << 16 {
      noteProtocolError("a playback packet of \(frames) frames at \(rate) Hz")
    }
    playbackBalance += (frames << 16) - due
    let bound = max(4 << 16, due / 2)
    if abs(playbackBalance) > bound, !driftReported {
      driftReported = true
      noteProtocolError("the host does not keep to the device's rate")
    }
  }

  public override func isochronousInput(endpoint: UInt8, length: Int) -> [UInt8]? {
    switch endpoint {
    case 0x81:
      // Frames in a frame, 10.14, or in a microframe, 16.16.
      if two {
        let value = deviceRate / 8000
        return (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
      }
      let value = (deviceRate / 1000) >> 2
      return (0..<3).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    case 0x84:
      // The implicit-feedback input carries audio data whose packet size
      // is the device's playback rate. Its contents are not the point.
      let frameBytes = playbackFrameBytes
      implicitCarry += deviceRate * UInt64(servicePeriod) / 1_000_000
      let frames = min(Int(implicitCarry >> 16), length / frameBytes)
      implicitCarry &= 0xffff
      return [UInt8](repeating: 0, count: frames * frameBytes)
    case 0x82:
      guard !captureSilent else { return nil }
      captureCarry += (UInt64(rate) << 16) * UInt64(servicePeriod) / 1_000_000
      let frames = min(Int(captureCarry >> 16), length / 2)
      captureCarry &= 0xffff
      var bytes: [UInt8] = []
      bytes.reserveCapacity(frames * 2)
      for _ in 0..<frames {
        bytes += [UInt8(captureSample & 0xff), UInt8(captureSample >> 8)]
        captureSample &+= 1
      }
      capturedFrames += frames
      return bytes
    default: return nil
    }
  }
}
