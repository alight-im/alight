import AudioDevice
import TarwinDeviceKit

// A USB audio function as its configuration descriptor describes it (USB
// Audio 1.0 and 2.0; DeviceKit.md section 6.4, "USB audio class"): an
// AudioControl interface whose class descriptors draw the function's
// terminals and units, and AudioStreaming interfaces whose alternate
// settings each carry one format over one isochronous endpoint.

public enum UsbAudioVersion: Equatable, Sendable {
  case one, two
}

/// How an isochronous data endpoint keeps time (USB 2.0, section 5.12.4.1).
public enum UsbAudioSync: UInt8, Equatable, Sendable {
  case none = 0
  /// The device's own clock; a playback device says how fast through
  /// its feedback endpoint.
  case asynchronous = 1
  /// The device follows the rate the host sends at.
  case adaptive = 2
  /// The device follows the bus's frames.
  case synchronous = 3
}

/// One alternate setting of a streaming interface.
public struct UsbAudioSetting: Equatable, Sendable {
  public let alternate: UInt8
  public let sample: AudioSampleFormat
  public let validBits: UInt8
  public let channels: UInt8
  public let layout: AudioChannelLayout
  /// The rates the setting's descriptors list; empty for revision 2,
  /// where the clock source says.
  public let rates: [AudioRateRange]
  public let endpoint: UsbEndpointDescription
  public let sync: UsbAudioSync
  /// The endpoint an asynchronous playback device reports its rate on.
  public let feedback: UsbEndpointDescription?
  /// The input data endpoint whose packet sizes pace an asynchronous
  /// playback device that uses implicit feedback.
  public let implicitFeedback: UsbEndpointDescription?
  /// Revision 1: the endpoint has a sampling frequency control.
  public let setsRate: Bool

  public var frameBytes: Int { sample.bytes * Int(channels) }
}

/// One input a selector unit or clock selector in a stream's path has to
/// be switched to for the path to carry the stream: the unit and the pin,
/// counting from one as the control's value does, with the control
/// selector byte the request carries (none in revision 1, the first in
/// revision 2). A stream that enters a selector over another pin is not
/// heard until the host selects the pin its terminal is on.
public struct UsbAudioSelection: Equatable, Sendable {
  public let unit: UInt8
  public let pin: UInt8
  public let control: UInt8
  public init(unit: UInt8, pin: UInt8, control: UInt8) {
    self.unit = unit
    self.pin = pin
    self.control = control
  }
}

/// One class-control address on the control interface: the selector and
/// channel or matrix-control number the request's value word carries.
public struct UsbAudioControlTarget: Equatable, Sendable {
  public let selector: UInt8
  public let channel: UInt8
  public init(selector: UInt8, channel: UInt8) {
    self.selector = selector
    self.channel = channel
  }
}

/// The controls in a stream's path. Volume and mute may be on different
/// entities: a mixer nearest the endpoint can carry the volume while a
/// feature unit nearer the source carries the mute. A feature unit's
/// volume targets have selector 2 and the channel numbers of the class;
/// a mixer's are already the matrix addresses of the stream's revision.
public struct UsbAudioControl: Equatable, Sendable {
  public let volumeUnit: UInt8?
  public let volumeTargets: [UsbAudioControlTarget]
  public let muteUnit: UInt8?
  public let muteChannels: [UInt8]

  public init(
    volumeUnit: UInt8?, volumeTargets: [UsbAudioControlTarget], muteUnit: UInt8?,
    muteChannels: [UInt8]
  ) {
    self.volumeUnit = volumeUnit
    self.volumeTargets = volumeTargets
    self.muteUnit = muteUnit
    self.muteChannels = muteChannels
  }

  /// A feature unit's controls: channel zero is the master.
  public init(unit: UInt8, volumeChannels: [UInt8], muteChannels: [UInt8]) {
    self.init(
      volumeUnit: volumeChannels.isEmpty ? nil : unit,
      volumeTargets: volumeChannels.map { UsbAudioControlTarget(selector: 2, channel: $0) },
      muteUnit: muteChannels.isEmpty ? nil : unit,
      muteChannels: muteChannels)
  }

  /// The unit of the only or first control, for a path that has one.
  public var unit: UInt8 { volumeUnit ?? muteUnit ?? 0 }
  /// The feature-unit channels of the volume, when it is one.
  public var volumeChannels: [UInt8] {
    volumeTargets.compactMap { $0.selector == 2 ? $0.channel : nil }
  }

  var isEmpty: Bool { volumeTargets.isEmpty && muteChannels.isEmpty }

  /// The nearer entity's volume or mute where it has one, the farther
  /// one's where it does not: each kind is governed by the control nearest
  /// the stream's end, however the two kinds are divided between units.
  func merged(farther: UsbAudioControl?) -> UsbAudioControl {
    guard let farther else { return self }
    return UsbAudioControl(
      volumeUnit: volumeUnit ?? farther.volumeUnit,
      volumeTargets: volumeTargets.isEmpty ? farther.volumeTargets : volumeTargets,
      muteUnit: muteUnit ?? farther.muteUnit,
      muteChannels: muteChannels.isEmpty ? farther.muteChannels : muteChannels)
  }
}

/// One streaming interface.
public struct UsbAudioStream: Equatable, Sendable {
  public let interface: UInt8
  public let direction: AudioDirection
  public let kind: AudioEndpointKind
  /// Revision 2: the clock source the stream's terminal runs on, and
  /// whether the host may set its frequency.
  public let clock: UInt8?
  public let clockSettable: Bool
  /// Revision 2: the terminal at the far end of the stream's path, when
  /// it has a connector control that tells whether something is plugged in.
  public let connector: UInt8?
  public let settings: [UsbAudioSetting]
  public let control: UsbAudioControl?
  /// The inputs the selector units and clock selectors on the stream's
  /// path have to take for the path to carry the stream, in the order
  /// the path meets them from the stream's end.
  public let selections: [UsbAudioSelection]
}

private func le16(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
}
private func le24(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  le16(bytes, at) | UInt32(bytes[at + 2]) << 16
}
private func le32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  le24(bytes, at) | UInt32(bytes[at + 3]) << 24
}

/// What the AudioControl interface's descriptors draw.
private enum Entity {
  case inputTerminal(type: UInt32, channels: UInt8, layout: UInt32, clock: UInt8?, connector: Bool)
  case outputTerminal(type: UInt32, source: UInt8, clock: UInt8?, connector: Bool)
  /// `controls[0]` is the master's, then one per channel.
  case feature(source: UInt8, volume: [Bool], mute: [Bool])
  case unit(sources: [UInt8])
  /// A mixer: the inputs, the channels of its output cluster, and the
  /// bytes of its input/output gain bitmap, most significant bit first.
  case mixer(sources: [UInt8], outputChannels: UInt8, controls: [UInt8])
  case selector(sources: [UInt8])
  case clockSource(settable: Bool)
  case clockSelector(sources: [UInt8])
  case clockMultiplier(source: UInt8)
}

private struct RawSetting {
  var terminal: UInt8?
  var formatTag: UInt32 = 0
  var channels: UInt8 = 0
  var layout: UInt32?
  var subslot: UInt8 = 0
  var bits: UInt8 = 0
  var typeOne = false
  var rates: [AudioRateRange] = []
  /// Endpoint address to bmAttributes, and to the class endpoint's.
  var attributes: [UInt8: UInt8] = [:]
  var classAttributes: [UInt8: UInt8] = [:]
}

public struct UsbAudioFunction: Equatable, Sendable {
  public let controlInterface: UInt8
  public let version: UsbAudioVersion
  public let streams: [UsbAudioStream]
  /// The interrupt endpoint on which the function says that one of its
  /// controls changed.
  public let status: UsbEndpointDescription?

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { Set(streams.map(\.interface)).union([controlInterface]) }

  /// The function whose AudioControl interface is `controlInterface`: nil
  /// when that interface is not one, its descriptors are malformed, or
  /// none of its streaming interfaces has a setting this driver can run
  /// (linear PCM of one to four bytes a sample, unsigned PCM8, or 32-bit
  /// float).
  public init?(
    configuration: UsbConfigurationDescription, bytes: [UInt8], controlInterface: UInt8
  ) {
    guard
      let control = configuration.interfaces.first(where: {
        $0.number == controlInterface && $0.alternateSetting == 0
      }), control.interfaceClass == 1, control.interfaceSubclass == 1,
      control.interfaceProtocol == 0 || control.interfaceProtocol == 0x20
    else { return nil }
    let two = control.interfaceProtocol == 0x20

    var entities: [UInt8: Entity] = [:]
    var raw: [UInt16: RawSetting] = [:]
    var order: [UInt8] = []
    // Where the walk is: this function's control interface, one of its
    // streaming settings, or elsewhere.
    var inControl = false
    var streaming: UInt16?
    var following = false
    var lastEndpoint: UInt8?
    var sawHeader = false
    var offset = 0
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      guard size >= 2, offset + size <= bytes.count else { return nil }
      let d = Array(bytes[offset..<offset + size])
      offset += size
      switch d[1] {
      case 4:
        guard size >= 9 else { return nil }
        inControl = false
        streaming = nil
        lastEndpoint = nil
        if d[5] == 1, d[6] == 1 {
          // Streaming interfaces belong to the control interface they follow.
          following = d[2] == controlInterface
          inControl = following && d[3] == 0
        } else if d[5] == 1, d[6] == 2, following, d[7] == control.interfaceProtocol {
          streaming = UInt16(d[2]) << 8 | UInt16(d[3])
          raw[streaming!] = RawSetting()
          if !order.contains(d[2]) { order.append(d[2]) }
        } else if d[5] != 1 {
          following = false
        }
      case 5:
        guard size >= 7 else { return nil }
        lastEndpoint = d[2]
        if let streaming { raw[streaming]!.attributes[d[2]] = d[3] }
      case 0x25:
        if let streaming, let lastEndpoint, size >= 4, d[2] == 1 {
          raw[streaming]!.classAttributes[lastEndpoint] = d[3]
        }
      case 0x24 where inControl && size >= 3:
        guard let entity = Self.entity(d, two: two, sawHeader: &sawHeader) else { return nil }
        if let (id, entity) = entity {
          // Two entities with one number describe no function.
          guard entities.updateValue(entity, forKey: id) == nil else { return nil }
        }
      case 0x24 where streaming != nil && size >= 3:
        var setting = raw[streaming!]!
        if two {
          if d[2] == 1, size >= 16 {
            setting.terminal = d[3]
            setting.typeOne = d[5] == 1
            setting.formatTag = le32(d, 6)
            setting.channels = d[10]
            setting.layout = le32(d, 11)
          } else if d[2] == 2, size >= 6, d[3] == 1 {
            setting.subslot = d[4]
            setting.bits = d[5]
          }
        } else {
          if d[2] == 1, size >= 7 {
            setting.terminal = d[3]
            setting.formatTag = le16(d, 5)
          } else if d[2] == 2, size >= 8, d[3] == 1 {
            setting.typeOne = true
            setting.channels = d[4]
            setting.subslot = d[5]
            setting.bits = d[6]
            let count = Int(d[7])
            if count == 0 {
              guard size >= 14 else { return nil }
              setting.rates = [AudioRateRange(le24(d, 8), le24(d, 11))]
            } else {
              guard size >= 8 + 3 * count else { return nil }
              setting.rates = (0..<count).map {
                let rate = le24(d, 8 + 3 * $0)
                return AudioRateRange(rate, rate)
              }
            }
          }
        }
        raw[streaming!] = setting
      default: break
      }
    }
    guard sawHeader else { return nil }

    var streams: [UsbAudioStream] = []
    for number in order {
      var settings: [UsbAudioSetting] = []
      var terminal: UInt8?
      var direction: AudioDirection?
      for interface in configuration.interfaces where interface.number == number {
        guard let found = raw[UInt16(number) << 8 | UInt16(interface.alternateSetting)],
          let link = found.terminal, found.typeOne, found.channels > 0,
          found.bits > 0, Int(found.bits) <= 8 * Int(found.subslot),
          let sample = Self.sample(found, two: two)
        else { continue }
        // The data endpoint, and for playback the one that reports the rate.
        // Usage 0 is stream data, 1 explicit feedback and 2 implicit
        // feedback (USB 2.0, table 9-13).
        func usage(_ endpoint: UsbEndpointDescription) -> UInt8 {
          (found.attributes[endpoint.address] ?? 0) >> 4 & 3
        }
        let isochronous = interface.endpoints.filter { $0.transferType == .isochronous }
        let dataEndpoints = isochronous.filter {
          let use = usage($0)
          return use != 1 && use != 2 && $0.maxPacketBytes > 4
        }
        guard
          let data = dataEndpoints.first(where: { !$0.isInput }) ?? dataEndpoints.first,
          found.rates.allSatisfy({ $0.minimum > 0 && $0.minimum <= $0.maximum })
        else { continue }
        let way: AudioDirection = data.isInput ? .capture : .playback
        // One interface is one stream: settings that disagree with the
        // first about its terminal or direction are left out.
        guard terminal ?? link == link, direction ?? way == way else { continue }
        terminal = link
        direction = way
        let sync = UsbAudioSync(rawValue: (found.attributes[data.address] ?? 0) >> 2 & 3) ?? .none
        var feedback: UsbEndpointDescription?
        var implicitFeedback: UsbEndpointDescription?
        if way == .playback, sync == .asynchronous || sync == .none {
          // Revision 1 says which endpoint paces this one in the data
          // endpoint's synchronisation address. Revision 2 marks the
          // pacing endpoint by its usage alone.
          func paced(_ endpoint: UsbEndpointDescription) -> Bool {
            guard let address = data.audioSynchAddress, address != 0 else { return true }
            return endpoint.number == address & 0x7f
          }
          feedback = isochronous.first(where: {
            $0.isInput && $0.address != data.address && usage($0) == 1 && paced($0)
          })
          if feedback == nil {
            feedback = isochronous.first(where: {
              $0.isInput && $0.address != data.address && usage($0) != 2
                && $0.maxPacketBytes <= 4 && paced($0)
            })
          }
          if feedback == nil {
            implicitFeedback = isochronous.first(where: {
              $0.isInput && $0.address != data.address && usage($0) == 2 && paced($0)
            })
          }
        }
        settings.append(
          UsbAudioSetting(
            alternate: interface.alternateSetting, sample: sample, validBits: found.bits,
            channels: found.channels, layout: AudioChannelLayout(rawValue: found.layout ?? 0),
            rates: found.rates, endpoint: data, sync: sync, feedback: feedback,
            implicitFeedback: implicitFeedback,
            setsRate: !two && (found.classAttributes[data.address] ?? 0) & 1 != 0))
      }
      guard let terminal, let direction, !settings.isEmpty,
        let path = Self.path(entities, terminal: terminal, direction: direction, two: two)
      else { continue }
      // Revision 1 says where the channels are at the terminal only.
      if !two, case .inputTerminal(_, let channels, let layout, _, _)? = entities[path.cluster] {
        settings = settings.map {
          UsbAudioSetting(
            alternate: $0.alternate, sample: $0.sample, validBits: $0.validBits,
            channels: $0.channels,
            layout: $0.channels == channels ? AudioChannelLayout(rawValue: layout) : [],
            rates: $0.rates, endpoint: $0.endpoint, sync: $0.sync, feedback: $0.feedback,
            implicitFeedback: $0.implicitFeedback, setsRate: $0.setsRate)
        }
      }
      var clock: UInt8?
      var settable = false
      var connector: UInt8?
      var selections = path.selections
      if two {
        // A stream whose clock cannot be found cannot be given a rate.
        guard let clockPath = Self.clockSource(entities, terminal: terminal) else { continue }
        clock = clockPath.clock
        selections += clockPath.selections
        if case .clockSource(true)? = entities[clockPath.clock] { settable = true }
        switch entities[path.far] {
        case .inputTerminal(_, _, _, _, true)?, .outputTerminal(_, _, _, true)?: connector = path.far
        default: break
        }
      }
      streams.append(
        UsbAudioStream(
          interface: number, direction: direction, kind: path.kind, clock: clock,
          clockSettable: settable, connector: connector, settings: settings,
          control: path.control, selections: selections))
    }
    guard !streams.isEmpty else { return nil }
    self.controlInterface = controlInterface
    version = two ? .two : .one
    status = control.endpoints.first { $0.transferType == .interrupt && $0.isInput }
    self.streams = streams
  }

  private static func sample(_ setting: RawSetting, two: Bool) -> AudioSampleFormat? {
    // Revision 1 carries the format's tag; revision 2 a bitmap in the
    // same order. PCM8 is the legacy unsigned 8-bit form; PCM is signed
    // two's-complement however wide the subframe is.
    let pcm = two ? setting.formatTag & 1 != 0 : setting.formatTag == 1
    let pcm8 = two ? setting.formatTag & 2 != 0 : setting.formatTag == 2
    let float = two ? setting.formatTag & 4 != 0 : setting.formatTag == 3
    switch setting.subslot {
    case 1 where pcm: return .signed8
    case 1 where pcm8: return .unsigned8
    case 2 where pcm: return .signed16
    case 3 where pcm: return .signed24
    case 4 where pcm: return .signed32
    case 4 where float: return .float32
    default: return nil
    }
  }

  /// One class descriptor of the control interface. The outer nil is a
  /// malformed descriptor; the inner one a descriptor that draws nothing.
  private static func entity(_ d: [UInt8], two: Bool, sawHeader: inout Bool) -> (UInt8, Entity)?? {
    let size = d.count
    func sources(count at: Int) -> [UInt8]? {
      guard size > at, size >= at + 1 + Int(d[at]) else { return nil }
      return Array(d[at + 1..<at + 1 + Int(d[at])])
    }
    switch (d[2], two) {
    case (1, _):
      guard size >= (two ? 9 : 8), !sawHeader else { return nil }
      sawHeader = true
      return .some(nil)
    case (2, false):
      guard size >= 12 else { return nil }
      return (d[3], .inputTerminal(
          type: le16(d, 4), channels: d[7], layout: le16(d, 8), clock: nil, connector: false)
      )
    case (2, true):
      guard size >= 17 else { return nil }
      return (d[3], .inputTerminal(
          type: le16(d, 4), channels: d[8], layout: le32(d, 9), clock: d[7],
          connector: d[14] & 0x04 != 0)
      )
    case (3, false):
      guard size >= 9 else { return nil }
      return (d[3], .outputTerminal(type: le16(d, 4), source: d[7], clock: nil, connector: false))
    case (3, true):
      guard size >= 12 else { return nil }
      return (d[3], .outputTerminal(type: le16(d, 4), source: d[7], clock: d[8], connector: d[9] & 0x04 != 0)
      )
    case (4, _):
      guard let sources = sources(count: 4), !sources.isEmpty else { return nil }
      let pins = sources.count
      guard size > 5 + pins else { return nil }
      let outputs = Int(d[5 + pins])
      guard outputs > 0 else { return nil }
      let matrixStart: Int
      let matrixBytes: Int
      if two {
        // Revision 2's matrix rows are its input pins, and the matrix
        // control number of a cell has to fit in the request's low byte.
        guard pins * outputs <= 256 else { return nil }
        matrixStart = 11 + pins
        matrixBytes = (pins * outputs + 7) / 8
        guard size >= matrixStart + matrixBytes + 2 else { return nil }
      } else {
        // Revision 1's rows are input channels. How many the sources
        // carry is topology, so the bitmap's exact use is checked when
        // the path is walked; here it only has to fit before iMixer.
        matrixStart = 9 + pins
        guard size >= matrixStart + 1 else { return nil }
        matrixBytes = size - matrixStart - 1
      }
      return (
        d[3],
        .mixer(
          sources: sources, outputChannels: UInt8(outputs),
          controls: Array(d[matrixStart..<matrixStart + matrixBytes]))
      )
    case (5, _):
      guard let sources = sources(count: 4) else { return nil }
      return (d[3], .selector(sources: sources))
    case (6, false):
      guard size >= 7, d[5] >= 1, (size - 7) % Int(d[5]) == 0, size - 7 >= Int(d[5]) else {
        return nil
      }
      let controls = stride(from: 6, to: size - 1, by: Int(d[5])).map { d[$0] }
      return (
        d[3],
        .feature(
          source: d[4], volume: controls.map { $0 & 2 != 0 }, mute: controls.map { $0 & 1 != 0 })
      )
    case (6, true):
      guard size >= 10, (size - 6) % 4 == 0 else { return nil }
      let controls = stride(from: 5, to: size - 1, by: 4).map { d[$0] }
      // Both bits of a pair: the host may set the control.
      return (
        d[3],
        .feature(
          source: d[4], volume: controls.map { $0 >> 2 & 3 == 3 },
          mute: controls.map { $0 & 3 == 3 })
      )
    case (7, false), (8, true), (8, false), (9, true):
      // Processing and extension units: bNrInPins after the type word.
      guard let sources = sources(count: 6) else { return nil }
      return (d[3], .unit(sources: sources))
    case (7, true):
      guard size >= 7 else { return nil }
      return (d[3], .unit(sources: [d[6]]))
    case (0x0a, true):
      guard size >= 8 else { return nil }
      // bmControls: both bits of the first pair, the frequency may be set.
      return (d[3], .clockSource(settable: d[5] & 3 == 3))
    case (0x0b, true):
      guard let sources = sources(count: 4) else { return nil }
      return (d[3], .clockSelector(sources: sources))
    case (0x0c, true):
      guard size >= 7 else { return nil }
      return (d[3], .clockMultiplier(source: d[4]))
    case (0x0d, true):
      guard size >= 8 else { return nil }
      return (d[3], .unit(sources: [d[4]]))
    default: return .some(nil)
    }
  }

  private static func kind(_ type: UInt32) -> AudioEndpointKind {
    switch type {
    case 0x0201...0x02ff: return .microphone
    case 0x0302: return .headphones
    case 0x0301, 0x0303...0x03ff: return .speaker
    case 0x0401: return .handset
    case 0x0402: return .headset
    case 0x0601, 0x0603: return .line
    case 0x0602, 0x0605: return .digital
    default: return .other
    }
  }

  /// From the stream's USB terminal to the terminal at the other end of
  /// its path: what kind that is, the feature unit passed on the way, the
  /// input terminal that says where the channels are, and the inputs the
  /// selector units on the way have to take.
  private static func path(
    _ entities: [UInt8: Entity], terminal: UInt8, direction: AudioDirection, two: Bool
  ) -> (
    kind: AudioEndpointKind, control: UsbAudioControl?, cluster: UInt8, far: UInt8,
    selections: [UsbAudioSelection]
  )? {
    func control(_ id: UInt8) -> UsbAudioControl? {
      guard case .feature(_, let volume, let mute)? = entities[id] else { return nil }
      func channels(_ has: [Bool]) -> [UInt8] {
        if has.first == true { return [0] }
        return has.indices.dropFirst().filter { has[$0] }.map { UInt8($0) }
      }
      let found = UsbAudioControl(
        unit: id, volumeChannels: channels(volume), muteChannels: channels(mute))
      return found.isEmpty ? nil : found
    }

    /// How many channels an entity carries onward, where the descriptor
    /// topology says it exactly. A processing unit or a selector whose
    /// inputs need not agree does not say, and a loop is none.
    func channelCount(of id: UInt8, depth: Int = 0) -> Int? {
      guard depth < 8, let entity = entities[id] else { return nil }
      switch entity {
      case .inputTerminal(_, let channels, _, _, _): return Int(channels)
      case .feature(let source, _, _): return channelCount(of: source, depth: depth + 1)
      case .mixer(_, let outputChannels, _): return Int(outputChannels)
      case .unit(let sources):
        return sources.count == 1 ? channelCount(of: sources[0], depth: depth + 1) : nil
      case .outputTerminal, .selector, .clockSource, .clockSelector, .clockMultiplier: return nil
      }
    }

    func matrixBit(_ bitmap: [UInt8], _ index: Int) -> Bool {
      guard index >= 0, index / 8 < bitmap.count else { return false }
      return bitmap[index / 8] & (0x80 >> UInt8(index % 8)) != 0
    }

    /// The matrix cells of the input of mixer `id` that carries this
    /// stream. Revision 1 addresses a cell by its input and output channel,
    /// both counting from one, and its rows are input channels across all
    /// pins. Revision 2's rows are pins and the request carries the flat
    /// matrix-control number under selector 1.
    func mixerControl(
      _ id: UInt8, sources: [UInt8], pin: Int, source: UInt8, outputChannels: UInt8,
      bitmap: [UInt8]
    ) -> UsbAudioControl? {
      let outputs = Int(outputChannels)
      var targets: [UsbAudioControlTarget] = []
      if two {
        for output in 0..<outputs {
          let index = pin * outputs + output
          if matrixBit(bitmap, index) {
            targets.append(UsbAudioControlTarget(selector: 1, channel: UInt8(index)))
          }
        }
      } else {
        var firstRow = 0
        for earlier in 0..<pin {
          guard let count = channelCount(of: sources[earlier]) else { return nil }
          firstRow += count
        }
        guard let inputChannels = channelCount(of: source), inputChannels > 0 else { return nil }
        for input in 0..<inputChannels {
          let row = firstRow + input
          guard row < 255 else { break }
          for output in 0..<outputs {
            guard matrixBit(bitmap, row * outputs + output) else { continue }
            targets.append(
              UsbAudioControlTarget(selector: UInt8(row + 1), channel: UInt8(output + 1)))
          }
        }
      }
      guard !targets.isEmpty else { return nil }
      return UsbAudioControl(
        volumeUnit: id, volumeTargets: targets, muteUnit: nil, muteChannels: [])
    }

    // Upstream from `id` to an input terminal `accepts` takes. Each kind
    // of control nearest the stream's end governs it, whether the kinds
    // are on one entity or divided between a mixer and a feature unit. A
    // selector unit's pin counts from one, and its control selector is the
    // first of revision 2, none of revision 1.
    var visited: Set<UInt8> = []
    func upstream(_ id: UInt8, _ accepts: (UInt8, UInt32) -> Bool) -> (
      UInt8, UInt32, UsbAudioControl?, [UsbAudioSelection]
    )? {
      guard visited.insert(id).inserted, let entity = entities[id] else { return nil }
      switch entity {
      case .inputTerminal(let type, _, _, _, _): return accepts(id, type) ? (id, type, nil, []) : nil
      case .feature(let source, _, _):
        guard let (end, type, further, selections) = upstream(source, accepts) else { return nil }
        return (end, type, control(id)?.merged(farther: further) ?? further, selections)
      case .unit(let sources):
        for source in sources {
          if let found = upstream(source, accepts) { return found }
        }
        return nil
      case .mixer(let sources, let outputChannels, let bitmap):
        for (pin, source) in sources.enumerated() {
          if let (end, type, further, selections) = upstream(source, accepts) {
            let own = mixerControl(
              id, sources: sources, pin: pin, source: source, outputChannels: outputChannels,
              bitmap: bitmap)
            return (end, type, own?.merged(farther: further) ?? further, selections)
          }
        }
        return nil
      case .selector(let sources):
        for (pin, source) in sources.enumerated() {
          if let (end, type, found, selections) = upstream(source, accepts) {
            return (
              end, type, found,
              [UsbAudioSelection(unit: id, pin: UInt8(pin + 1), control: two ? 1 : 0)] + selections)
          }
        }
        return nil
      case .outputTerminal, .clockSource, .clockSelector, .clockMultiplier: return nil
      }
    }
    switch direction {
    case .playback:
      // The stream enters at a USB input terminal; find an output terminal
      // that is not USB and is fed from it.
      guard case .inputTerminal(let type, _, _, _, _)? = entities[terminal], type >> 8 == 1 else {
        return nil
      }
      for id in entities.keys.sorted() {
        guard case .outputTerminal(let type, let source, _, _)? = entities[id], type >> 8 != 1 else {
          continue
        }
        visited = []
        if let (_, _, control, selections) = upstream(source, { found, _ in found == terminal }) {
          return (kind(type), control, terminal, id, selections)
        }
      }
      return nil
    case .capture:
      guard case .outputTerminal(let type, let source, _, _)? = entities[terminal], type >> 8 == 1
      else { return nil }
      guard let (end, type, control, selections) = upstream(source, { _, type in type >> 8 != 1 })
      else { return nil }
      return (kind(type), control, end, end, selections)
    }
  }

  /// The clock source the terminal runs on, through whatever multipliers
  /// and selectors stand between, and the inputs the selectors have to
  /// take for it to reach the terminal. A clock selector's sources are
  /// tried in pin order: the first that reaches a clock source is the
  /// stream's clock, and the host selects that pin.
  private static func clockSource(_ entities: [UInt8: Entity], terminal: UInt8) -> (
    clock: UInt8, selections: [UsbAudioSelection]
  )? {
    var id: UInt8
    switch entities[terminal] {
    case .inputTerminal(_, _, _, let clock?, _)?, .outputTerminal(_, _, let clock?, _)?: id = clock
    default: return nil
    }
    // The clock source at the end of a chain of multipliers, if there is
    // one within the depth a loop cannot fit in.
    func resolve(_ start: UInt8) -> UInt8? {
      var candidate = start
      for _ in 0..<8 {
        switch entities[candidate] {
        case .clockSource?: return candidate
        case .clockMultiplier(let upstream)?: candidate = upstream
        default: return nil
        }
      }
      return nil
    }
    var selections: [UsbAudioSelection] = []
    for _ in 0..<8 {
      switch entities[id] {
      case .clockSource?: return (id, selections)
      case .clockMultiplier(let source)?: id = source
      case .clockSelector(let sources)?:
        // The selector takes the pin of the first source that reaches a
        // clock; the others are for a clock this stream does not use.
        guard let pin = sources.firstIndex(where: { resolve($0) != nil }),
          let source = resolve(sources[pin])
        else { return nil }
        selections.append(UsbAudioSelection(unit: id, pin: UInt8(pin + 1), control: 1))
        id = source
      default: return nil
      }
    }
    return nil
  }

  /// Every audio function of a configuration, by AudioControl interface.
  public static func functions(configuration: UsbConfigurationDescription, bytes: [UInt8])
    -> [UsbAudioFunction]
  {
    var seen: Set<UInt8> = []
    var found: [UsbAudioFunction] = []
    for interface in configuration.interfaces where interface.alternateSetting == 0 {
      guard seen.insert(interface.number).inserted,
        let function = UsbAudioFunction(
          configuration: configuration, bytes: bytes, controlInterface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }
}
