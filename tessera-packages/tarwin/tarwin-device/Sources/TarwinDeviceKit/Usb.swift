// USB enumeration and configuration decision logic (DeviceKit.md section
// 10.2). The xHCI driver owns control transfers, port state machines, schedule
// construction and xHCI register access. This portable core validates the
// untrusted descriptor bytes those control transfers return, decides whether a
// configuration fits the port's power budget, and forms the DeviceKit node
// properties of the device and interface nodes.
//
// Every byte in a descriptor is device-controlled evidence. The parser is
// fail-closed: malformed lengths, duplicate interface or endpoint identities,
// endpoint-zero use in an interface, impossible reserved fields and missing
// SuperSpeed companions are not repaired into a partially usable device.

/// USB signaling speed as DeviceKit publishes it in `usb.speed`. The numeric
/// values are the xHCI protocol speed IDs: full speed is 1 and low speed is 2
/// even though both are USB 1.x signaling rates. Drivers match exact values or
/// sets; the numeric order is not a bandwidth ordering.
public enum UsbSpeed: UInt8, Equatable, Sendable {
  case full = 1
  case low = 2
  case high = 3
  case superSpeed = 4
  case superSpeedPlus = 5

  public var usesSuperSpeedEndpointCompanions: Bool {
    self == .superSpeed || self == .superSpeedPlus
  }
}

@inline(__always)
private func usbLE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
  UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
}

@inline(__always)
private func usbLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16)
    | (UInt32(bytes[offset + 3]) << 24)
}

private func usbValidBcd(_ value: UInt16) -> Bool {
  guard value != 0 else { return false }
  for shift in stride(from: 0, through: 12, by: 4) {
    if ((value >> UInt16(shift)) & 0xf) > 9 { return false }
  }
  return true
}

/// The validated standard device descriptor. String indices are carried as
/// indices only; the USB core reads and validates string descriptors in a
/// separate control transfer before using them as identity evidence.
public struct UsbDeviceDescriptor: Equatable, Sendable {
  public let usbVersion: UInt16
  public let deviceClass: UInt8
  public let deviceSubclass: UInt8
  public let deviceProtocol: UInt8
  /// The control-endpoint maximum packet size in bytes, after decoding the
  /// SuperSpeed exponent form. This is never the raw mixed-encoding field.
  public let maxPacketZeroBytes: UInt16
  public let vendor: UInt16
  public let product: UInt16
  public let deviceVersion: UInt16
  public let manufacturerIndex: UInt8
  public let productIndex: UInt8
  public let serialNumberIndex: UInt8
  public let configurationCount: UInt8

  /// Validate exactly one 18-byte standard device descriptor for the speed at
  /// which it was read. The speed is port evidence, not device-supplied input.
  public init?(bytes: [UInt8], speed: UsbSpeed) {
    guard bytes.count == 18, bytes[0] == 18, bytes[1] == 1 else { return nil }
    let usbVersion = usbLE16(bytes, 2)
    let deviceVersion = usbLE16(bytes, 12)
    // A device release of 0.00 is legal and common (bcdDevice is the
    // manufacturer's own number); only the specification release must be set.
    guard usbValidBcd(usbVersion), deviceVersion == 0 || usbValidBcd(deviceVersion),
      usbVersion >= 0x0100
    else { return nil }

    let rawPacketZero = bytes[7]
    let maxPacketZeroBytes: UInt16
    switch speed {
    case .low:
      guard rawPacketZero == 8 else { return nil }
      maxPacketZeroBytes = 8
    case .full:
      guard rawPacketZero == 8 || rawPacketZero == 16 || rawPacketZero == 32
        || rawPacketZero == 64
      else { return nil }
      maxPacketZeroBytes = UInt16(rawPacketZero)
    case .high:
      guard rawPacketZero == 64, usbVersion >= 0x0200 else { return nil }
      maxPacketZeroBytes = 64
    case .superSpeed:
      // USB 3.x encodes bMaxPacketSize0 as log2(bytes). Endpoint zero is
      // exactly 512 bytes, so the only valid encoding is 9.
      guard rawPacketZero == 9, usbVersion >= 0x0300 else { return nil }
      maxPacketZeroBytes = 512
    case .superSpeedPlus:
      guard rawPacketZero == 9, usbVersion >= 0x0310 else { return nil }
      maxPacketZeroBytes = 512
    }

    let configurationCount = bytes[17]
    guard configurationCount != 0 else { return nil }
    self.usbVersion = usbVersion
    self.deviceClass = bytes[4]
    self.deviceSubclass = bytes[5]
    self.deviceProtocol = bytes[6]
    self.maxPacketZeroBytes = maxPacketZeroBytes
    self.vendor = usbLE16(bytes, 8)
    self.product = usbLE16(bytes, 10)
    self.deviceVersion = deviceVersion
    self.manufacturerIndex = bytes[14]
    self.productIndex = bytes[15]
    self.serialNumberIndex = bytes[16]
    self.configurationCount = configurationCount
  }
}

public enum UsbEndpointTransferType: UInt8, Equatable, Sendable {
  case isochronous = 1
  case bulk = 2
  case interrupt = 3
}

/// The SuperSpeed endpoint companion evidence needed by a consumer. Numeric
/// fields are decoded into capabilities where the standard assigns a meaning;
/// raw reserved-bit policy remains part of endpoint validation below.
public enum UsbEndpointCompanion: Equatable, Sendable {
  /// Bulk streams use the encoded power-of-two count. Zero means streams are
  /// not supported; the USB 3.x encoding permits at most 65,536 streams.
  case bulk(maximumStreams: UInt32)
  /// Isochronous and interrupt companions carry the burst count, service
  /// opportunities per burst and the effective payload bytes in one service
  /// interval. A SuperSpeedPlus isochronous endpoint's count comes from its
  /// secondary companion's 32-bit field and may exceed one 16-bit burst
  /// capacity word; every other endpoint's count fits the primary field.
  case periodic(maximumBurst: UInt8, opportunitiesPerBurst: UInt8, bytesPerServiceInterval: UInt32)
}

public struct UsbEndpointDescription: Equatable, Sendable {
  public let address: UInt8
  public let number: UInt8
  public let isInput: Bool
  public let transferType: UsbEndpointTransferType
  public let maxPacketBytes: UInt16
  /// High-speed periodic endpoints may use one, two or three transactions in
  /// a microframe. Every other endpoint reports one here.
  public let transactionsPerMicroframe: UInt8
  public let interval: UInt8
  /// USB Audio's two historical endpoint-extension bytes, when the descriptor
  /// length carries them. They are evidence for the audio class driver; the
  /// bus core does not interpret them.
  public let audioRefresh: UInt8?
  public let audioSynchAddress: UInt8?
  public internal(set) var companion: UsbEndpointCompanion?

  public init(
    address: UInt8, number: UInt8, isInput: Bool, transferType: UsbEndpointTransferType,
    maxPacketBytes: UInt16, transactionsPerMicroframe: UInt8, interval: UInt8,
    audioRefresh: UInt8?, audioSynchAddress: UInt8?, companion: UsbEndpointCompanion?
  ) {
    self.address = address
    self.number = number
    self.isInput = isInput
    self.transferType = transferType
    self.maxPacketBytes = maxPacketBytes
    self.transactionsPerMicroframe = transactionsPerMicroframe
    self.interval = interval
    self.audioRefresh = audioRefresh
    self.audioSynchAddress = audioSynchAddress
    self.companion = companion
  }
}

public struct UsbInterfaceDescription: Equatable, Sendable {
  public let number: UInt8
  public let alternateSetting: UInt8
  public let declaredEndpointCount: UInt8
  public let interfaceClass: UInt8
  public let interfaceSubclass: UInt8
  public let interfaceProtocol: UInt8
  public let interfaceStringIndex: UInt8
  public internal(set) var endpoints: [UsbEndpointDescription]

  public init(
    number: UInt8, alternateSetting: UInt8, declaredEndpointCount: UInt8,
    interfaceClass: UInt8, interfaceSubclass: UInt8, interfaceProtocol: UInt8,
    interfaceStringIndex: UInt8, endpoints: [UsbEndpointDescription] = []
  ) {
    self.number = number
    self.alternateSetting = alternateSetting
    self.declaredEndpointCount = declaredEndpointCount
    self.interfaceClass = interfaceClass
    self.interfaceSubclass = interfaceSubclass
    self.interfaceProtocol = interfaceProtocol
    self.interfaceStringIndex = interfaceStringIndex
    self.endpoints = endpoints
  }
}

/// A complete configuration hierarchy. `interfaces` contains every alternate
/// setting in descriptor order; DeviceKit node publication groups them by
/// interface number and publishes the default alternate zero.
public struct UsbConfigurationDescription: Equatable, Sendable {
  public let configurationValue: UInt8
  public let declaredInterfaceCount: UInt8
  public let configurationStringIndex: UInt8
  public let selfPowered: Bool
  public let remoteWakeup: Bool
  public let batteryPowered: Bool
  public let encodedMaxPower: UInt8
  public let interfaces: [UsbInterfaceDescription]

  public init(
    configurationValue: UInt8, declaredInterfaceCount: UInt8,
    configurationStringIndex: UInt8, selfPowered: Bool, remoteWakeup: Bool,
    batteryPowered: Bool, encodedMaxPower: UInt8, interfaces: [UsbInterfaceDescription]
  ) {
    self.configurationValue = configurationValue
    self.declaredInterfaceCount = declaredInterfaceCount
    self.configurationStringIndex = configurationStringIndex
    self.selfPowered = selfPowered
    self.remoteWakeup = remoteWakeup
    self.batteryPowered = batteryPowered
    self.encodedMaxPower = encodedMaxPower
    self.interfaces = interfaces
  }
}

public enum UsbEnumerationError: Error, Equatable, Sendable {
  case truncatedConfigurationHeader
  case malformedConfigurationHeader
  case configurationLengthMismatch
  case invalidConfigurationAttributes
  case zeroConfigurationValue
  case zeroInterfaceCount
  case truncatedDescriptorHeader
  case invalidDescriptorLength(offset: Int)
  case descriptorOverrunsConfiguration(offset: Int)
  case malformedInterfaceDescriptor(offset: Int)
  case duplicateInterface(number: UInt8, alternateSetting: UInt8)
  case interfaceWithoutDefaultAlternate(UInt8)
  case interfaceCountMismatch(declared: UInt8, found: Int)
  case missingInterfaceNumber(UInt8)
  case endpointWithoutInterface(offset: Int)
  case malformedEndpointDescriptor(offset: Int)
  case invalidEndpoint(offset: Int)
  case duplicateEndpoint(interface: UInt8, alternateSetting: UInt8, address: UInt8)
  case tooManyEndpoints(interface: UInt8, alternateSetting: UInt8)
  case endpointCountMismatch(interface: UInt8, alternateSetting: UInt8, declared: UInt8, found: Int)
  case misplacedEndpointCompanion(offset: Int)
  case missingEndpointCompanion(interface: UInt8, alternateSetting: UInt8, address: UInt8)
  case malformedEndpointCompanion(offset: Int)
  case misplacedSuperSpeedPlusCompanion(offset: Int)
  case missingSuperSpeedPlusCompanion(interface: UInt8, alternateSetting: UInt8, address: UInt8)
  case malformedSuperSpeedPlusCompanion(offset: Int)
}

private func usbValidateEndpoint(
  _ bytes: [UInt8], offset: Int, length: Int, speed: UsbSpeed,
  alternateSetting: UInt8
) -> UsbEndpointDescription? {
  guard length == 7 || length == 9 else { return nil }
  let address = bytes[offset + 2]
  let attributes = bytes[offset + 3]
  let number = address & 0x0f
  // Endpoint zero is the default control pipe and never an interface endpoint;
  // endpoint-address bits 6...4 are reserved.
  guard number != 0, address & 0x70 == 0, attributes & 0xc0 == 0 else { return nil }
  guard attributes & 0x03 != 0, let transferType = UsbEndpointTransferType(rawValue: attributes & 0x03)
  else { return nil }
  switch transferType {
  case .bulk, .interrupt:
    // Synchronization and usage encodings exist only for isochronous
    // endpoints; the corresponding bits are reserved for every other type.
    guard attributes & 0x3c == 0 else { return nil }
  case .isochronous:
    // Usage value three is reserved; the four synchronization encodings in
    // bits 3...2 are all defined device capabilities.
    guard attributes & 0x30 != 0x30 else { return nil }
  }

  let rawMaxPacket = usbLE16(bytes, offset + 4)
  let maxPacket = rawMaxPacket & 0x07ff
  let additional = UInt8((rawMaxPacket >> 11) & 0x03)
  // A zero-bandwidth isochronous endpoint in alternate setting zero is a
  // defined idle form of that interface. Every other endpoint must carry a
  // nonzero packet capability.
  let zeroBandwidthIsochronous = transferType == .isochronous && alternateSetting == 0
    && maxPacket == 0
  guard maxPacket != 0 || zeroBandwidthIsochronous, rawMaxPacket & 0xe000 == 0
  else { return nil }

  var transactions: UInt8 = 1
  switch transferType {
  case .isochronous, .interrupt:
    if speed == .high {
      // The high-speed multiplier field is zero-based and the value three is
      // reserved. Periodic low/full-speed and SuperSpeed endpoints do not use it.
      guard additional <= 2, !(zeroBandwidthIsochronous && additional != 0) else { return nil }
      transactions = additional + 1
    } else {
      guard additional == 0 else { return nil }
    }
  case .bulk:
    guard additional == 0 else { return nil }
  }

  let interval = bytes[offset + 6]
  switch speed {
  case .low:
    // Low-speed USB has only control and interrupt transfers. Its interrupt
    // polling interval is bounded below by the 10 ms architectural minimum.
    guard transferType == .interrupt, maxPacket <= 8, interval >= 10 else { return nil }
  case .full:
    switch transferType {
    case .bulk:
      guard maxPacket == 8 || maxPacket == 16 || maxPacket == 32 || maxPacket == 64
      else { return nil }
    case .interrupt:
      guard maxPacket <= 64, interval != 0 else { return nil }
    case .isochronous:
      guard maxPacket <= 1_023, (1...16).contains(interval) else { return nil }
    }
  case .high:
    switch transferType {
    case .bulk:
      guard maxPacket == 512 else { return nil }
    case .interrupt, .isochronous:
      guard maxPacket <= 1_024, (1...16).contains(interval) else { return nil }
    }
  case .superSpeed, .superSpeedPlus:
    if transferType == .bulk {
      // USB 3.x bulk endpoints have one exact maximum packet size. Periodic
      // endpoints are bounded instead; control endpoints cannot appear here.
      guard maxPacket == 1_024 else { return nil }
    } else {
      guard maxPacket <= 1_024, (1...16).contains(interval) else { return nil }
    }
  }

  return UsbEndpointDescription(
    address: address, number: number, isInput: address & 0x80 != 0,
    transferType: transferType, maxPacketBytes: maxPacket,
    transactionsPerMicroframe: transactions, interval: interval,
    audioRefresh: length == 9 ? bytes[offset + 7] : nil,
    audioSynchAddress: length == 9 ? bytes[offset + 8] : nil,
    companion: nil)
}

private func usbValidateCompanion(
  _ bytes: [UInt8], offset: Int, transferType: UsbEndpointTransferType,
  maxPacketBytes: UInt16, speed: UsbSpeed
) -> (companion: UsbEndpointCompanion, owesSuperSpeedPlusCompanion: Bool)? {
  guard bytes[offset] == 6 else { return nil }
  let encodedMaxBurst = bytes[offset + 2]
  let attributes = bytes[offset + 3]
  let bytesPerInterval = usbLE16(bytes, offset + 4)
  // bMaxBurst is the zero-based four-bit burst count; values above fifteen
  // are outside the encodable capability even though the byte can carry them.
  guard encodedMaxBurst <= 15 else { return nil }
  let maximumBurst = encodedMaxBurst &+ 1
  switch transferType {
  case .bulk:
    // For bulk the attribute field carries the power-of-two stream count in
    // bits 4...0. Encodings above sixteen and the reserved high bits are not a
    // representable stream inventory. The byte-count field is periodic-only.
    let encodedStreams = attributes & 0x1f
    guard attributes & 0xe0 == 0, encodedStreams <= 16, bytesPerInterval == 0
    else { return nil }
    return (
      .bulk(maximumStreams: encodedStreams == 0 ? 0 : UInt32(1) << UInt32(encodedStreams)), false)
  case .interrupt:
    // Interrupt companions do not use the isochronous Mult field: every
    // attribute bit is reserved. Their interval byte count is bounded by one
    // maximum packet in each burst of the service interval.
    let capacity = UInt32(maxPacketBytes) * UInt32(maximumBurst)
    guard attributes == 0, bytesPerInterval != 0, UInt32(bytesPerInterval) <= capacity
    else { return nil }
    return (
      .periodic(
        maximumBurst: maximumBurst, opportunitiesPerBurst: 1,
        bytesPerServiceInterval: UInt32(bytesPerInterval)), false)
  case .isochronous:
    // Isochronous Mult is the zero-based value in bits 1...0; bits 6...2 are
    // always reserved. Bit 7 declares that a SuperSpeedPlus isochronous
    // endpoint companion descriptor immediately follows: only a device
    // operating at SuperSpeedPlus may make that declaration, only then is the
    // four-opportunity Mult encoding representable, and the primary 16-bit
    // byte count is superseded by the secondary descriptor's 32-bit field,
    // so it carries zero here.
    let multBits = attributes & 0x03
    let declaresSecondary = attributes & 0x80 != 0
    guard attributes & 0x7c == 0, speed.usesSuperSpeedEndpointCompanions
    else { return nil }
    if declaresSecondary {
      guard speed == .superSpeedPlus, bytesPerInterval == 0 else { return nil }
    } else {
      guard multBits <= 2 else { return nil }
    }
    let opportunities = multBits + 1
    let capacity = UInt32(maxPacketBytes) * UInt32(maximumBurst) * UInt32(opportunities)
    if maxPacketBytes == 0 {
      // Zero-bandwidth alternate-zero isochronous endpoints have no service
      // interval payload even though the companion itself remains mandatory.
      guard bytesPerInterval == 0 else { return nil }
    } else if !declaresSecondary {
      guard bytesPerInterval != 0, UInt32(bytesPerInterval) <= capacity else { return nil }
    }
    // A declared secondary companion owns the byte-count evidence: the
    // interim zero is replaced when that descriptor is validated.
    return (
      .periodic(
        maximumBurst: maximumBurst, opportunitiesPerBurst: opportunities,
        bytesPerServiceInterval: UInt32(bytesPerInterval)), declaresSecondary)
  }
}

/// Validate one SuperSpeedPlus isochronous endpoint companion descriptor.
/// Its only evidence is the 32-bit service-interval byte count that the
/// primary companion's 16-bit field cannot carry; both reserved bytes are
/// architecturally zero. The count is bounded by the endpoint's packet,
/// burst and opportunity capacity, whose product can reach 65,536 bytes and
/// therefore genuinely needs the wide field.
private func usbValidateSuperSpeedPlusCompanion(
  _ bytes: [UInt8], offset: Int, maxPacketBytes: UInt16,
  maximumBurst: UInt8, opportunitiesPerBurst: UInt8
) -> UInt32? {
  guard bytes[offset] == 8, bytes[offset + 2] == 0, bytes[offset + 3] == 0 else { return nil }
  let bytesPerInterval = usbLE32(bytes, offset + 4)
  let capacity = UInt32(maxPacketBytes) * UInt32(maximumBurst) * UInt32(opportunitiesPerBurst)
  if maxPacketBytes == 0 {
    guard bytesPerInterval == 0 else { return nil }
  } else {
    guard bytesPerInterval != 0, bytesPerInterval <= capacity else { return nil }
  }
  return bytesPerInterval
}

/// Parse exactly the bytes of one standard configuration descriptor hierarchy.
/// Unknown class- and vendor-specific descriptors are skipped only when their
/// length is self-consistent; they are never interpreted as standard hierarchy.
public func parseUsbConfiguration(
  bytes: [UInt8], speed: UsbSpeed
) -> Result<UsbConfigurationDescription, UsbEnumerationError> {
  guard bytes.count >= 9 else { return .failure(.truncatedConfigurationHeader) }
  guard bytes[0] == 9, bytes[1] == 2 else { return .failure(.malformedConfigurationHeader) }
  guard Int(usbLE16(bytes, 2)) == bytes.count else { return .failure(.configurationLengthMismatch) }

  let interfaceCount = bytes[4]
  let configurationValue = bytes[5]
  let attributes = bytes[7]
  guard interfaceCount != 0 else { return .failure(.zeroInterfaceCount) }
  guard configurationValue != 0 else { return .failure(.zeroConfigurationValue) }
  // Bit seven is the legacy must-be-one bit. Bit four is battery-powered in
  // contemporary USB; bits three through zero remain reserved.
  guard attributes & 0x80 != 0, attributes & 0x0f == 0 else {
    return .failure(.invalidConfigurationAttributes)
  }

  var interfaces: [UsbInterfaceDescription] = []
  var seenInterfaces = Set<UInt16>()
  var currentInterface: Int?
  var endpointAwaitingCompanion: (interface: Int, endpoint: Int, address: UInt8)?
  var endpointAwaitingSecondary: (interface: Int, endpoint: Int, address: UInt8)?
  var offset = 9

  func missingCompanionError() -> UsbEnumerationError? {
    guard let pending = endpointAwaitingCompanion else { return nil }
    let interface = interfaces[pending.interface]
    return .missingEndpointCompanion(
      interface: interface.number, alternateSetting: interface.alternateSetting,
      address: pending.address)
  }

  func missingSecondaryError() -> UsbEnumerationError? {
    guard let pending = endpointAwaitingSecondary else { return nil }
    let interface = interfaces[pending.interface]
    return .missingSuperSpeedPlusCompanion(
      interface: interface.number, alternateSetting: interface.alternateSetting,
      address: pending.address)
  }

  func missingOwedDescriptorError() -> UsbEnumerationError? {
    missingCompanionError() ?? missingSecondaryError()
  }

  while offset < bytes.count {
    guard offset + 2 <= bytes.count else { return .failure(.truncatedDescriptorHeader) }
    let length = Int(bytes[offset])
    let type = bytes[offset + 1]
    guard length >= 2 else { return .failure(.invalidDescriptorLength(offset: offset)) }
    guard offset + length <= bytes.count else {
      return .failure(.descriptorOverrunsConfiguration(offset: offset))
    }

    switch type {
    case 4:
      guard length == 9 else { return .failure(.malformedInterfaceDescriptor(offset: offset)) }
      if let error = missingOwedDescriptorError() { return .failure(error) }
      let number = bytes[offset + 2]
      let alternate = bytes[offset + 3]
      let key = UInt16(number) << 8 | UInt16(alternate)
      guard seenInterfaces.insert(key).inserted else {
        return .failure(.duplicateInterface(number: number, alternateSetting: alternate))
      }
      interfaces.append(
        UsbInterfaceDescription(
          number: number, alternateSetting: alternate, declaredEndpointCount: bytes[offset + 4],
          interfaceClass: bytes[offset + 5], interfaceSubclass: bytes[offset + 6],
          interfaceProtocol: bytes[offset + 7], interfaceStringIndex: bytes[offset + 8]))
      currentInterface = interfaces.count - 1

    case 5:
      guard let interfaceIndex = currentInterface else {
        return .failure(.endpointWithoutInterface(offset: offset))
      }
      if let error = missingOwedDescriptorError() { return .failure(error) }
      guard let endpoint = usbValidateEndpoint(
        bytes, offset: offset, length: length, speed: speed,
        alternateSetting: interfaces[interfaceIndex].alternateSetting)
      else { return .failure(.malformedEndpointDescriptor(offset: offset)) }
      guard interfaces[interfaceIndex].endpoints.count
        < Int(interfaces[interfaceIndex].declaredEndpointCount)
      else {
        return .failure(
          .tooManyEndpoints(
            interface: interfaces[interfaceIndex].number,
            alternateSetting: interfaces[interfaceIndex].alternateSetting))
      }
      // Endpoint ownership is checked in one pass after parsing. Deferring it
      // keeps malformed-input cost linear in the descriptor window instead of
      // comparing each endpoint with every earlier interface.
      interfaces[interfaceIndex].endpoints.append(endpoint)
      if speed.usesSuperSpeedEndpointCompanions {
        endpointAwaitingCompanion = (
          interface: interfaceIndex, endpoint: interfaces[interfaceIndex].endpoints.count - 1,
          address: endpoint.address)
      }

    case 48:
      // A primary companion cannot take the position of an owed SuperSpeedPlus
      // secondary companion either: the endpoint that declared one never
      // received it.
      if let error = missingSecondaryError() { return .failure(error) }
      guard speed.usesSuperSpeedEndpointCompanions, let pending = endpointAwaitingCompanion
      else { return .failure(.misplacedEndpointCompanion(offset: offset)) }
      guard length == 6 else { return .failure(.malformedEndpointCompanion(offset: offset)) }
      let endpointIndex = pending.endpoint
      let type = interfaces[pending.interface].endpoints[endpointIndex].transferType
      let maxPacket = interfaces[pending.interface].endpoints[endpointIndex].maxPacketBytes
      guard let validated = usbValidateCompanion(
        bytes, offset: offset, transferType: type, maxPacketBytes: maxPacket, speed: speed)
      else { return .failure(.malformedEndpointCompanion(offset: offset)) }
      interfaces[pending.interface].endpoints[endpointIndex].companion = validated.companion
      endpointAwaitingCompanion = nil
      if validated.owesSuperSpeedPlusCompanion {
        endpointAwaitingSecondary = pending
      }

    case 49:
      // The SuperSpeedPlus isochronous companion is architecturally part of
      // the same endpoint descriptor sequence, immediately after the primary
      // companion that declared it. Any other position is malformed evidence.
      if let error = missingCompanionError() { return .failure(error) }
      guard let pending = endpointAwaitingSecondary
      else { return .failure(.misplacedSuperSpeedPlusCompanion(offset: offset)) }
      guard length == 8 else { return .failure(.malformedSuperSpeedPlusCompanion(offset: offset)) }
      let endpointIndex = pending.endpoint
      let endpoint = interfaces[pending.interface].endpoints[endpointIndex]
      guard case .periodic(let maximumBurst, let opportunities, _) = endpoint.companion,
        let bytesPerInterval = usbValidateSuperSpeedPlusCompanion(
          bytes, offset: offset, maxPacketBytes: endpoint.maxPacketBytes,
          maximumBurst: maximumBurst, opportunitiesPerBurst: opportunities)
      else { return .failure(.malformedSuperSpeedPlusCompanion(offset: offset)) }
      interfaces[pending.interface].endpoints[endpointIndex].companion = .periodic(
        maximumBurst: maximumBurst, opportunitiesPerBurst: opportunities,
        bytesPerServiceInterval: bytesPerInterval)
      endpointAwaitingSecondary = nil

    default:
      // Class-specific descriptors may describe the interface or endpoint,
      // but a SuperSpeed companion is architecturally part of the endpoint
      // descriptor sequence. If one is owed, no other descriptor may take its
      // position and then silently leave the endpoint without capabilities.
      if let error = missingOwedDescriptorError() { return .failure(error) }
    }
    offset += length
  }

  if let error = missingOwedDescriptorError() { return .failure(error) }

  var distinctInterfaceNumbers = Set<UInt8>()
  for interface in interfaces {
    distinctInterfaceNumbers.insert(interface.number)
    guard interface.endpoints.count == Int(interface.declaredEndpointCount) else {
      return .failure(
        .endpointCountMismatch(
          interface: interface.number, alternateSetting: interface.alternateSetting,
          declared: interface.declaredEndpointCount, found: interface.endpoints.count))
    }
  }
  var endpointOwners: [UInt8: (interface: UInt8, alternateSetting: UInt8)] = [:]
  for interface in interfaces {
    for endpoint in interface.endpoints {
      if let prior = endpointOwners[endpoint.address] {
        // Only another alternate setting of the same interface may reuse an
        // endpoint address: those alternates are never active together. Every
        // sharing inside one alternate or across different interfaces is a
        // device-global endpoint identity collision.
        let legalAlternateReuse = prior.interface == interface.number
          && prior.alternateSetting != interface.alternateSetting
        if !legalAlternateReuse {
          return .failure(
            .duplicateEndpoint(
              interface: interface.number, alternateSetting: interface.alternateSetting,
              address: endpoint.address))
        }
      }
      endpointOwners[endpoint.address] = (interface.number, interface.alternateSetting)
    }
  }
  guard distinctInterfaceNumbers.count == Int(interfaceCount) else {
    return .failure(.interfaceCountMismatch(declared: interfaceCount, found: distinctInterfaceNumbers.count))
  }
  // Interface numbers are the zero-based indices of the configuration's
  // interface array. A hole would leave an index named by bNumInterfaces with
  // no meaning to class drivers.
  for index in 0..<Int(interfaceCount) {
    guard let number = UInt8(exactly: index), distinctInterfaceNumbers.contains(number)
    else { return .failure(.missingInterfaceNumber(UInt8(index))) }
  }
  for number in distinctInterfaceNumbers {
    guard interfaces.contains(where: { $0.number == number && $0.alternateSetting == 0 })
    else { return .failure(.interfaceWithoutDefaultAlternate(number)) }
  }

  return .success(
    UsbConfigurationDescription(
      configurationValue: configurationValue, declaredInterfaceCount: interfaceCount,
      configurationStringIndex: bytes[6], selfPowered: attributes & 0x40 != 0,
      remoteWakeup: attributes & 0x20 != 0, batteryPowered: attributes & 0x10 != 0,
      encodedMaxPower: bytes[8], interfaces: interfaces))
}

/// The power the configuration asks to draw from its upstream port. USB 1/2
/// encodes bMaxPower in 2 mA units; USB 3.x encodes it in 8 mA units.
public func usbConfigurationRequiredMilliamps(encodedMaxPower: UInt8, speed: UsbSpeed) -> UInt32 {
  UInt32(encodedMaxPower) * (speed.usesSuperSpeedEndpointCompanions ? 8 : 2)
}

public enum UsbPowerAdmission: Equatable, Sendable {
  case admit
  case insufficientPortPower(requiredMilliamps: UInt32, availableMilliamps: UInt32)
}

/// Power admission for one configuration on one port. Self-powered and
/// battery-powered bits do not erase bMaxPower: they describe the device's
/// other source, while this field remains the maximum bus draw the hub must
/// budget before selecting the configuration.
public func admitUsbConfigurationPower(
  encodedMaxPower: UInt8, speed: UsbSpeed, availableMilliamps: UInt32
) -> UsbPowerAdmission {
  let required = usbConfigurationRequiredMilliamps(encodedMaxPower: encodedMaxPower, speed: speed)
  return required <= availableMilliamps
    ? .admit
    : .insufficientPortPower(requiredMilliamps: required, availableMilliamps: availableMilliamps)
}

/// The complete, power-selectable configuration inventory of one device.
/// Configuration zero is the unconfigured state, so duplicate or missing
/// nonzero values make the inventory malformed rather than merely unusual.
public struct UsbConfigurationSet: Equatable, Sendable {
  public let configurations: [UsbConfigurationDescription]

  public init?(_ configurations: [UsbConfigurationDescription], expectedCount: UInt8) {
    guard configurations.count == Int(expectedCount), expectedCount != 0 else { return nil }
    var values = Set<UInt8>()
    for configuration in configurations {
      guard configuration.configurationValue != 0,
        values.insert(configuration.configurationValue).inserted
      else { return nil }
    }
    self.configurations = configurations
  }

  /// Select the lowest-valued configuration that fits the upstream port's
  /// power budget. This deterministic rule is independent of descriptor-read
  /// order and avoids surprising devices by probing several configurations.
  public func select(speed: UsbSpeed, availableMilliamps: UInt32) -> UsbConfigurationDescription? {
    var selected: UsbConfigurationDescription?
    for configuration in configurations {
      guard admitUsbConfigurationPower(
        encodedMaxPower: configuration.encodedMaxPower, speed: speed,
        availableMilliamps: availableMilliamps) == .admit
      else { continue }
      if let existing = selected {
        guard configuration.configurationValue < existing.configurationValue else { continue }
      }
      selected = configuration
    }
    return selected
  }
}

/// Device-node properties using the Appendix A.3 spellings. Numeric USB IDs
/// and BCD values are unsigned registry numbers so exact, list, range and mask
/// match forms all operate on the same evidence.
public func usbDeviceProperties(
  device: UsbDeviceDescriptor, speed: UsbSpeed
) -> [String: PropertyValue] {
  [
    "usb.vendor": .u64(UInt64(device.vendor)),
    "usb.product": .u64(UInt64(device.product)),
    "usb.bcdDevice": .u64(UInt64(device.deviceVersion)),
    "usb.deviceClass": .u64(UInt64(device.deviceClass)),
    "usb.deviceSubclass": .u64(UInt64(device.deviceSubclass)),
    "usb.deviceProtocol": .u64(UInt64(device.deviceProtocol)),
    "usb.speed": .u64(UInt64(speed.rawValue)),
  ]
}

/// Interface-node properties. Vendor and product are repeated on every
/// interface because Appendix A.3's vendor-and-product bus identity is a
/// matching property of USB interface nodes as well as device nodes.
public func usbInterfaceProperties(
  device: UsbDeviceDescriptor, speed: UsbSpeed,
  configuration: UsbConfigurationDescription, interface: UsbInterfaceDescription
) -> [String: PropertyValue] {
  var properties = usbDeviceProperties(device: device, speed: speed)
  properties["usb.interfaceClass"] = .u64(UInt64(interface.interfaceClass))
  properties["usb.interfaceSubclass"] = .u64(UInt64(interface.interfaceSubclass))
  properties["usb.interfaceProtocol"] = .u64(UInt64(interface.interfaceProtocol))
  properties["usb.interfaceNumber"] = .u64(UInt64(interface.number))
  properties["power.wakeCapable"] = .bool(configuration.remoteWakeup)
  properties["power.selfPowered"] = .bool(configuration.selfPowered)
  return properties
}

/// One upstream USB port path byte string. Each byte is a downstream port
/// number. USB hub downstream-port numbering is bounded by the five-bit hub
/// descriptor field, and USB's seven-tier topology permits at most six port
/// bytes from the root hub to a device; a longer chain is outside the
/// architecture.
public struct UsbPortPath: Equatable, Sendable {
  public let bytes: [UInt8]

  public init?(bytes: [UInt8]) {
    guard !bytes.isEmpty, bytes.count <= 6, bytes.allSatisfy({ (1...31).contains($0) })
    else { return nil }
    self.bytes = bytes
  }
}

/// Form the DeviceKit publication input for one USB device node. `serial` is
/// the exact serial-number bytes after the caller has read and validated the
/// device's string descriptor encoding; empty means the device has none.
public func usbDeviceNodeDescription(
  device: UsbDeviceDescriptor, speed: UsbSpeed, portPath: UsbPortPath,
  serial: [UInt8] = []
) -> NodeDescriptionInput? {
  guard serial.count <= StableNodeIdentityLimits.serialBytes else { return nil }
  return NodeDescriptionInput(
    name: "usb-device", busLocalAddress: portPath.bytes, serial: serial,
    properties: usbDeviceProperties(device: device, speed: speed))
}

/// Form one publication input for each interface's default alternate setting,
/// ordered by interface number. Alternate settings are modes of the interface,
/// not separate DeviceKit devices; drivers own alternate-setting selection
/// after binding to the interface node.
public func usbInterfaceNodeDescriptions(
  device: UsbDeviceDescriptor, speed: UsbSpeed,
  configuration: UsbConfigurationDescription
) -> [NodeDescriptionInput] {
  var defaultInterfaces: [UInt8: UsbInterfaceDescription] = [:]
  for interface in configuration.interfaces where interface.alternateSetting == 0 {
    defaultInterfaces[interface.number] = interface
  }
  return defaultInterfaces.keys.sorted().map { number in
    let interface = defaultInterfaces[number]!
    return NodeDescriptionInput(
      name: "usb-interface-\(number)", busLocalAddress: [number], serial: [],
      properties: usbInterfaceProperties(
        device: device, speed: speed, configuration: configuration, interface: interface))
  }
}
