import KCore

// Section 5.2: boot storage is NVMe 1.4 or later (or UFS 4.0 or later) of at
// least 256 GB. On UEFI systems tarboot asks the device it was started from:
// the NVM Express controller above the loaded image's device path answers
// Identify Controller and Identify Namespace (decision BO-058), or the UFS
// host controller above it answers for the device's Device and Geometry
// descriptors (decision BO-073).

/// What the boot storage device reports about itself.
public struct BootStorageFacts: Equatable, Sendable {
  public let nvme: Bool
  public let major: UInt16
  public let minor: UInt16
  public let bytes: UInt64

  public init(nvme: Bool, major: UInt16, minor: UInt16, bytes: UInt64) {
    self.nvme = nvme
    self.major = major
    self.minor = minor
    self.bytes = bytes
  }
}

/// The NVM Express version an Identify Controller data structure reports
/// (VER, bytes 80..<84). Controllers older than 1.2 may report zero there;
/// zero is "no version", never a compliant one.
public func nvmeVersion<S: ByteSource>(identifyController: S) -> (major: UInt16, minor: UInt16)? {
  guard identifyController.byteCount() == 4096 else { return nil }
  let version = little(identifyController, at: 80, bytes: 4)
  guard version != 0 else { return nil }
  return (UInt16(version >> 16), UInt16((version >> 8) & 0xff))
}

/// Capacity in bytes of the namespace an Identify Namespace data structure
/// describes: NSZE logical blocks of the formatted LBA size. An inactive
/// namespace (all zero), a block size below 512 bytes or a size that does
/// not fit 64 bits is no capacity.
public func nvmeNamespaceBytes<S: ByteSource>(identifyNamespace: S) -> UInt64? {
  guard identifyNamespace.byteCount() == 4096 else { return nil }
  let blocks = little(identifyNamespace, at: 0, bytes: 8)
  let formats = little(identifyNamespace, at: 25, bytes: 1)  // NLBAF, zero based
  let selector = little(identifyNamespace, at: 26, bytes: 1)
  // The format index is FLBAS[3:0], extended by FLBAS[6:5] when the
  // namespace has more than 16 formats.
  let index = formats > 15 ? (selector & 0xf) | ((selector >> 5) & 3) << 4 : selector & 0xf
  guard blocks != 0, index <= formats, index < 64 else { return nil }
  let shift = little(identifyNamespace, at: 128 + index * 4 + 2, bytes: 1)
  guard shift >= 9, shift < 64, blocks <= UInt64.max >> shift else { return nil }
  return blocks << shift
}

/// The namespace identifier of the first node of a UEFI device path when
/// that node is an NVM Express namespace (type 3, subtype 23, 16 bytes).
public func nvmeNamespaceNode<S: ByteSource>(_ path: S) -> UInt32? {
  guard path.byteCount() >= 16, path.byteAt(0) == 3, path.byteAt(1) == 23,
    little(path, at: 2, bytes: 2) == 16
  else { return nil }
  let namespace = UInt32(little(path, at: 4, bytes: 4))
  return namespace != 0 && namespace != UInt32.max ? namespace : nil
}

/// The logical unit number of the first node of a UEFI device path when
/// that node is a UFS logical unit (type 3, subtype 25, 6 bytes: target,
/// then unit). A well-known logical unit (bit 7 set: report, boot, RPMB,
/// device) holds no file system an image can be started from.
public func ufsUnitNode<S: ByteSource>(_ path: S) -> UInt8? {
  guard path.byteCount() >= 6, path.byteAt(0) == 3, path.byteAt(1) == 25,
    little(path, at: 2, bytes: 2) == 6
  else { return nil }
  let unit = path.byteAt(5)
  return unit < 0x80 ? unit : nil
}

/// A UFS descriptor as a query returned it, when it is the kind asked for
/// and whole: byte 0 is its length, byte 1 its type, and the device sent at
/// least `minimum` bytes, all of them inside the transfer.
private func ufsDescriptor<S: ByteSource>(_ bytes: S, type: UInt8, minimum: UInt64) -> Bool {
  guard bytes.byteCount() >= 2 else { return false }
  let length = UInt64(bytes.byteAt(0))
  return bytes.byteAt(1) == type && length >= minimum && length <= bytes.byteCount()
}

private func big<S: ByteSource>(_ bytes: S, at offset: UInt64, bytes count: UInt64) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value = value << 8 | UInt64(bytes.byteAt(offset + index)) }
  return value
}

/// The UFS version a Device descriptor reports (wSpecVersion, bytes
/// 16..<18, big-endian: major in bits 15..8, minor in bits 7..4, both
/// binary-coded decimal). Zero, a digit past nine or a nonzero reserved low
/// minor nibble is no version.
public func ufsVersion<S: ByteSource>(deviceDescriptor: S) -> (major: UInt16, minor: UInt16)? {
  guard ufsDescriptor(deviceDescriptor, type: 0, minimum: 18) else { return nil }
  let version = big(deviceDescriptor, at: 16, bytes: 2)
  let tens = version >> 12
  let ones = (version >> 8) & 0xf
  let minor = (version >> 4) & 0xf
  guard version != 0, tens <= 9, ones <= 9, minor <= 9, version & 0xf == 0 else { return nil }
  return (UInt16(tens * 10 + ones), UInt16(minor))
}

/// Capacity in bytes of the UFS device a Geometry descriptor describes
/// (qTotalRawDeviceCapacity, bytes 4..<12, big-endian, in 512-byte units).
/// Zero or a size that does not fit 64 bits is no capacity.
public func ufsDeviceBytes<S: ByteSource>(geometryDescriptor: S) -> UInt64? {
  guard ufsDescriptor(geometryDescriptor, type: 7, minimum: 12) else { return nil }
  let units = big(geometryDescriptor, at: 4, bytes: 8)
  guard units != 0, units <= UInt64.max >> 9 else { return nil }
  return units << 9
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  private struct FirmwareBytes: ByteSource {
    let base: UnsafeRawPointer
    let count: UInt64
    func byteCount() -> UInt64 { count }
    func byteAt(_ offset: UInt64) -> UInt8 {
      base.load(fromByteOffset: Int(offset), as: UInt8.self)
    }
  }

  /// Ask the device this image was loaded from what it is.
  ///
  /// `image` and `system` are the EFI entry's arguments; `scratch` is at
  /// least two whole pages of page-aligned loader memory (the Identify
  /// transfer buffers). Valid only while boot services are live. Nil when
  /// the image came neither from a namespace behind an NVM Express
  /// controller nor from a logical unit behind a UFS host controller, or
  /// the controller does not answer.
  @unsafe public func firmwareBootStorage(
    image: UnsafeRawPointer, system: UnsafeRawPointer, scratch: UnsafeMutableRawBufferPointer
  ) -> BootStorageFacts? {
    typealias LocateDevicePath =
      @convention(c) (
        UnsafeRawPointer, UnsafeMutablePointer<UnsafeRawPointer?>,
        UnsafeMutablePointer<UnsafeRawPointer?>
      ) -> UInt
    typealias PassThrough =
      @convention(c) (UnsafeRawPointer, UInt32, UnsafeMutableRawPointer, UnsafeRawPointer?) -> UInt
    guard let buffer = scratch.baseAddress, scratch.count >= 8192,
      UInt(bitPattern: buffer) & 4095 == 0,
      FirmwareBootServices.valid(system, signature: 0x5453_5953_2049_4249, minimum: 120),
      let boot = system.load(fromByteOffset: 96, as: UnsafeRawPointer?.self),
      FirmwareBootServices.valid(boot, signature: 0x5652_4553_544f_4f42, minimum: 240),
      let protocolFor = boot.load(fromByteOffset: 152, as: HandleProtocol?.self),
      let locatePath = boot.load(fromByteOffset: 184, as: LocateDevicePath?.self)
    else { return nil }
    var loadedImageID = (UInt64(0x11d2_9562_5b1b_31a1), UInt64(0x3b72_69c9_a000_3f8e))
    var devicePathID = (UInt64(0x11d2_6d3f_0957_6e91), UInt64(0x3b72_69c9_a000_398e))
    var passThroughID = (UInt64(0x4233_8edc_52c7_8312), UInt64(0xa588_e3a5_1a1a_f298))
    var loaded: UnsafeRawPointer?
    guard
      withUnsafeBytes(of: &loadedImageID, { protocolFor(image, $0.baseAddress!, &loaded) }) == 0,
      let loaded, let device = loaded.load(fromByteOffset: 24, as: UnsafeRawPointer?.self)
    else { return nil }
    var path: UnsafeRawPointer?
    guard withUnsafeBytes(of: &devicePathID, { protocolFor(device, $0.baseAddress!, &path) }) == 0,
      path != nil
    else { return nil }
    // The controller is the deepest handle on the path that speaks the
    // pass-through protocol; what remains starts at the namespace.
    let whole = path
    var controller: UnsafeRawPointer?
    var instance: UnsafeRawPointer?
    guard
      withUnsafeBytes(of: &passThroughID, { locatePath($0.baseAddress!, &path, &controller) }) == 0,
      let controller, let remaining = path,
      let namespace = nvmeNamespaceNode(FirmwareBytes(base: remaining, count: 16)),
      withUnsafeBytes(of: &passThroughID, { protocolFor(controller, $0.baseAddress!, &instance) })
        == 0,
      let instance, let send = instance.load(fromByteOffset: 8, as: PassThrough?.self)
    else {
      return firmwareUFSBootStorage(
        path: whole, buffer: buffer, protocolFor: protocolFor, locatePath: locatePath)
    }

    // Identify (admin opcode 6): CNS 1 is the controller, CNS 0 a namespace.
    func identify(_ selector: UInt32, namespace: UInt32, into data: UnsafeMutableRawPointer) -> Bool
    {
      var command = InlineArray<10, UInt32>(repeating: 0)
      var completion = InlineArray<4, UInt32>(repeating: 0)
      var packet = InlineArray<7, UInt64>(repeating: 0)
      command[0] = 6
      command[1] = 4  // CDW10 is valid
      command[2] = namespace
      command[5] = selector
      for index in 0..<4096 { data.storeBytes(of: 0, toByteOffset: index, as: UInt8.self) }
      return withUnsafeMutableBytes(of: &command) { commandBytes in
        withUnsafeMutableBytes(of: &completion) { completionBytes in
          packet[0] = 50_000_000  // five seconds in 100 ns units
          packet[1] = UInt64(UInt(bitPattern: data))
          packet[2] = 4096
          packet[5] = UInt64(UInt(bitPattern: commandBytes.baseAddress))
          packet[6] = UInt64(UInt(bitPattern: completionBytes.baseAddress))
          return withUnsafeMutableBytes(of: &packet) {
            send(instance, namespace, $0.baseAddress!, nil) == 0
          }
        }
      }
    }
    let namespaceData = buffer + 4096
    guard identify(1, namespace: 0, into: buffer),
      let version = nvmeVersion(identifyController: FirmwareBytes(base: buffer, count: 4096)),
      identify(0, namespace: namespace, into: namespaceData),
      let bytes = nvmeNamespaceBytes(
        identifyNamespace: FirmwareBytes(base: namespaceData, count: 4096))
    else { return nil }
    return BootStorageFacts(nvme: true, major: version.major, minor: version.minor, bytes: bytes)
  }

  /// The facts of a UFS device when `path`, the device path of the volume
  /// the image was loaded from, runs through a UFS host controller to one
  /// of its logical units. The host controller is the deepest handle on the
  /// path that speaks EFI_UFS_DEVICE_CONFIG_PROTOCOL; it reads the device's
  /// Device descriptor (IDN 0) and Geometry descriptor (IDN 7) into
  /// `buffer` (decision BO-073).
  @unsafe private func firmwareUFSBootStorage(
    path whole: UnsafeRawPointer?, buffer: UnsafeMutableRawPointer,
    protocolFor: HandleProtocol,
    locatePath: @convention(c) (
      UnsafeRawPointer, UnsafeMutablePointer<UnsafeRawPointer?>,
      UnsafeMutablePointer<UnsafeRawPointer?>
    ) -> UInt
  ) -> BootStorageFacts? {
    typealias ReadWriteDescriptor =
      @convention(c) (
        UnsafeRawPointer, UInt8, UInt8, UInt8, UInt8, UnsafeMutableRawPointer,
        UnsafeMutablePointer<UInt32>
      ) -> UInt
    var configurationID = (UInt64(0x4cf9_0eb3_b81b_fab0), UInt64(0x6416_3686_a97f_6584))
    var path = whole
    var controller: UnsafeRawPointer?
    var instance: UnsafeRawPointer?
    guard
      withUnsafeBytes(of: &configurationID, { locatePath($0.baseAddress!, &path, &controller) })
        == 0,
      let controller, let remaining = path,
      ufsUnitNode(FirmwareBytes(base: remaining, count: 6)) != nil,
      withUnsafeBytes(
        of: &configurationID, { protocolFor(controller, $0.baseAddress!, &instance) }) == 0,
      let instance, let query = instance.load(fromByteOffset: 0, as: ReadWriteDescriptor?.self)
    else { return nil }

    // A descriptor is at most 255 bytes; the device says how many it sent.
    func descriptor(_ identifier: UInt8) -> FirmwareBytes? {
      for index in 0..<255 { buffer.storeBytes(of: 0, toByteOffset: index, as: UInt8.self) }
      var size: UInt32 = 255
      guard query(instance, 1, identifier, 0, 0, buffer, &size) == 0, size <= 255 else {
        return nil
      }
      return FirmwareBytes(base: buffer, count: UInt64(size))
    }
    guard let device = descriptor(0), let version = ufsVersion(deviceDescriptor: device),
      let geometry = descriptor(7), let bytes = ufsDeviceBytes(geometryDescriptor: geometry)
    else { return nil }
    return BootStorageFacts(nvme: false, major: version.major, minor: version.minor, bytes: bytes)
  }

  /// UTC seconds from firmware's real-time clock (GetTime), or nil when the
  /// runtime service is absent, fails or reports a time-zone offset.
  @unsafe public func firmwareClockUTC(system: UnsafeRawPointer) -> UInt64? {
    typealias GetTime = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> UInt
    guard FirmwareBootServices.valid(system, signature: 0x5453_5953_2049_4249, minimum: 120),
      let runtime = system.load(fromByteOffset: 88, as: UnsafeRawPointer?.self),
      FirmwareBootServices.valid(runtime, signature: 0x5652_4553_544e_5552, minimum: 32),
      let get = runtime.load(fromByteOffset: 24, as: GetTime?.self)
    else { return nil }
    var time = (UInt64(0), UInt64(0))
    return withUnsafeMutableBytes(of: &time) { raw in
      guard get(raw.baseAddress!, nil) == 0 else { return nil }
      return emulatorUTC(UnsafeRawBufferPointer(raw))
    }
  }
#endif

/// The instant tarboot checks certificate validity and revocation against
/// (decision BO-058): the firmware clock, but never earlier than the first
/// second of the month of the train this tarboot was built for. A clock that
/// is absent, unreadable or set back cannot make an expired signer valid
/// again beyond that bound, and Secure Boot's own image check is what pins
/// the train. Nil when the train is not a calendar month.
public func trustedBootUTC(firmwareClock: UInt64?, trainYear: UInt8, trainMonth: UInt8) -> Int64? {
  guard (1...12).contains(trainMonth) else { return nil }
  var stamp = (UInt64(0), UInt64(0))
  let floor: UInt64? = withUnsafeMutableBytes(of: &stamp) { raw in
    let year = 2000 + UInt16(trainYear)
    raw[0] = UInt8(year & 0xff)
    raw[1] = UInt8(year >> 8)
    raw[2] = trainMonth
    raw[3] = 1
    return emulatorUTC(UnsafeRawBufferPointer(raw))
  }
  guard let floor else { return nil }
  guard let firmwareClock else { return Int64(floor) }
  return Int64(max(firmwareClock, floor))
}
