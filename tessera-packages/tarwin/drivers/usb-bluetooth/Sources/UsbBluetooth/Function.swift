import TarwinDeviceKit

// The USB transport of the host controller interface (Bluetooth Core 5.4,
// Vol 4, Part B; DeviceKit.md section 15, "HCI transports over ... USB"):
// a controller as a function whose first interface has three endpoints.
// Commands go to the default endpoint as a class request, events arrive on
// the interrupt endpoint, and data travels the bulk pair.

/// What a configuration descriptor says about one Bluetooth controller.
public struct UsbBluetoothFunction: Equatable, Sendable {
  /// How the class request that carries a command is addressed.
  public enum CommandRecipient: Equatable, Sendable {
    /// The device: a device that is nothing but a controller.
    case device
    /// The controller's interface, in a composite device.
    case interface
  }

  public let interface: UInt8
  public let events: UsbEndpointDescription
  public let dataIn: UsbEndpointDescription
  public let dataOut: UsbEndpointDescription
  public let commandRecipient: CommandRecipient
  /// The voice interface's number, and its isochronous endpoints by
  /// alternate setting that has both, ascending. Empty on a controller
  /// without a voice interface.
  public private(set) var voice: VoiceInterface?

  /// A controller's second interface: the same class triplet, whose
  /// alternate settings reserve bandwidth for synchronous voice. Setting
  /// zero has no endpoints, and is therefore not in `settings`.
  public struct VoiceInterface: Equatable, Sendable {
    public let number: UInt8
    public let settings: [Setting]

    public struct Setting: Equatable, Sendable {
      public let alternate: UInt8
      public let input: UsbEndpointDescription
      public let output: UsbEndpointDescription
      /// The largest packet of the smaller direction.
      public var packetBytes: Int {
        min(Int(input.maxPacketBytes), Int(output.maxPacketBytes))
      }
    }

    /// The largest packet any setting carries.
    public var largestPacketBytes: Int { settings.map(\.packetBytes).max() ?? 0 }
  }

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> {
    guard let voice else { return [interface] }
    return [interface, voice.number]
  }

  /// Wireless controller, radio frequency, Bluetooth programming interface.
  public static let classCode: (class: UInt8, subclass: UInt8, protocol: UInt8) = (0xe0, 0x01, 0x01)

  private static func isController(_ interface: UsbInterfaceDescription) -> Bool {
    interface.interfaceClass == classCode.class && interface.interfaceSubclass == classCode.subclass
      && interface.interfaceProtocol == classCode.protocol
  }

  /// The controller whose first interface is `interface`. Nil when that
  /// interface is not one: not of the class, or its default setting lacks
  /// the interrupt endpoint or the bulk pair. `device` is the device
  /// descriptor: commands are addressed to the device when the device as
  /// a whole declares the class, and to the interface otherwise.
  public init?(
    device: UsbDeviceDescriptor, configuration: UsbConfigurationDescription, interface: UInt8
  ) {
    guard
      let setting = configuration.interfaces.first(where: {
        $0.number == interface && $0.alternateSetting == 0
      }), Self.isController(setting),
      let events = setting.endpoints.first(where: { $0.isInput && $0.transferType == .interrupt }),
      let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
      let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk }),
      events.maxPacketBytes > 0, input.maxPacketBytes > 0, output.maxPacketBytes > 0
    else { return nil }
    self.interface = interface
    self.events = events
    dataIn = input
    dataOut = output
    commandRecipient = device.deviceClass == Self.classCode.class ? .device : .interface

    // The voice interface is another interface of the class whose
    // settings carry isochronous endpoints; more than one is not a
    // controller this driver knows.
    var voiceInterface: VoiceInterface?
    let numbers = Set(configuration.interfaces.map(\.number)).sorted()
    for number in numbers where number != interface {
      let settings = configuration.interfaces.filter {
        $0.number == number && Self.isController($0)
      }
      guard !settings.isEmpty else { continue }
      var alternates: [VoiceInterface.Setting] = []
      var usable = true
      for candidate in settings.sorted(by: { $0.alternateSetting < $1.alternateSetting }) {
        let isoIn = candidate.endpoints.first {
          $0.isInput && $0.transferType == .isochronous && $0.maxPacketBytes > 0
        }
        let isoOut = candidate.endpoints.first {
          !$0.isInput && $0.transferType == .isochronous && $0.maxPacketBytes > 0
        }
        if let isoIn, let isoOut {
          alternates.append(
            VoiceInterface.Setting(
              alternate: candidate.alternateSetting, input: isoIn, output: isoOut))
        } else if candidate.alternateSetting != 0 || !candidate.endpoints.isEmpty {
          usable = false
          break
        }
      }
      guard usable, !alternates.isEmpty else { continue }
      if voiceInterface != nil {
        voiceInterface = nil
        break
      }
      voiceInterface = VoiceInterface(number: number, settings: alternates)
    }
    voice = voiceInterface
  }

  /// The same function without its voice interface: for a node that does
  /// not reach it. What is not reached is not claimed.
  public func droppingVoice() -> UsbBluetoothFunction {
    var copy = self
    copy.voice = nil
    return copy
  }

  /// The first controller of a configuration, lowest interface number
  /// first.
  public static func first(
    device: UsbDeviceDescriptor, configuration: UsbConfigurationDescription
  ) -> UsbBluetoothFunction? {
    let numbers = Set(configuration.interfaces.map(\.number)).sorted()
    for number in numbers {
      if let function = UsbBluetoothFunction(
        device: device, configuration: configuration, interface: number)
      {
        return function
      }
    }
    return nil
  }
}
