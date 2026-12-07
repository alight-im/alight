import TarwinDeviceKit
import UsbHost

// Native USB4 router operations and the device ROM (DROM) evidence they
// expose. Router operations are not a third control-packet kind: they are a
// serialized transaction in the target router's configuration space. The
// connection manager writes operation metadata and input data, starts the
// operation with ROUTER_CS_26.OV, and polls the same dword until the router
// clears OV. The layout and bit positions are cross-checked against the
// public Linux Thunderbolt implementation.

/// Router configuration-space registers used by a native USB4 router
/// operation.
public enum Usb4RouterOperationRegisters {
  /// ROUTER_CS_9 through ROUTER_CS_24: the sixteen-dword operation data
  /// buffer.
  public static let data = 9
  public static let dataDwords = 16
  /// ROUTER_CS_25: operation metadata.
  public static let metadata = 25
  /// ROUTER_CS_26: opcode in bits 15:0, completion status in bits 29:24,
  /// operation-not-supported in bit 30 and operation-valid in bit 31.
  public static let control = 26
  public static let valid: UInt32 = 1 << 31
  public static let notSupported: UInt32 = 1 << 30
  public static let statusMask: UInt32 = 0x3f << 24
}

/// Native USB4 router operation opcodes implemented or recognised by the
/// connection manager.
public enum Usb4RouterOperationOpcode: UInt16, Sendable {
  case queryDisplayPortResource = 0x10
  case allocateDisplayPortResource = 0x11
  case deallocateDisplayPortResource = 0x12
  case nvmWrite = 0x20
  case nvmAuthenticate = 0x21
  case nvmRead = 0x22
  case nvmSetOffset = 0x23
  case dromRead = 0x24
  case nvmSectorSize = 0x25
  case bufferAllocation = 0x33
}

/// The successful output of one router operation.
public struct Usb4RouterOperationResult: Equatable, Sendable {
  /// Metadata as the router left it after completion.
  public var metadata: UInt32
  /// The operation data buffer as the router left it, first dword first.
  public var data: [UInt32]
}

/// Why a router operation did not produce trustworthy output.
public enum Usb4RouterOperationError: Error, Equatable, Sendable {
  /// The caller asked for more input or output data than the architectural
  /// sixteen-dword operation buffer carries.
  case invalidRequest
  /// A configuration access of the transaction failed.
  case access(Usb4AccessError)
  /// The router completed the transaction with ONS set: it does not implement
  /// the operation. This is evidence of absence, not a fabric malfunction.
  case unsupported
  /// The operation completed with a nonzero operation-specific status.
  case failed(UInt8)
  /// OV did not clear inside the bounded operation wait.
  case timedOut
}

extension Usb4ControlChannel {
  /// Runs one native router operation and waits for its completion.
  ///
  /// The transaction is serialized by the waited-for configuration accesses:
  /// metadata, input data, operation-valid, then bounded polling of the same
  /// control dword. A nonzero completion status and an unsupported operation
  /// are distinct answers because the first is device failure evidence while
  /// the second is a legitimate capability boundary.
  ///
  /// `txData` and `rxDwords` are bounded by the sixteen-dword ROUTER_CS_9
  /// data buffer. Time is advanced only through `delay`, exactly as with the
  /// configuration operations on which this transaction is built.
  public func performRouterOperation(
    route: Usb4Route, opcode: Usb4RouterOperationOpcode, metadata: UInt32 = 0,
    txData: [UInt32] = [], rxDwords: Int = 0,
    delay: any UsbDelay, now: inout UInt64
  ) -> Result<Usb4RouterOperationResult, Usb4RouterOperationError> {
    guard txData.count <= Usb4RouterOperationRegisters.dataDwords,
      rxDwords >= 0, rxDwords <= Usb4RouterOperationRegisters.dataDwords
    else { return .failure(.invalidRequest) }

    func access<T>(_ result: Result<T, Usb4AccessError>) -> Result<T, Usb4RouterOperationError> {
      switch result {
      case let .success(value): return .success(value)
      case let .failure(error): return .failure(.access(error))
      }
    }

    switch access(writeConfig(
      route: route, space: .router, offset: Usb4RouterOperationRegisters.metadata,
      data: [metadata], delay: delay, now: &now))
    {
    case .success: break
    case let .failure(error): return .failure(error)
    }
    if !txData.isEmpty {
      switch access(writeConfig(
        route: route, space: .router, offset: Usb4RouterOperationRegisters.data,
        data: txData, delay: delay, now: &now))
      {
      case .success: break
      case let .failure(error): return .failure(error)
      }
    }
    switch access(writeConfig(
      route: route, space: .router, offset: Usb4RouterOperationRegisters.control,
      data: [UInt32(opcode.rawValue) | Usb4RouterOperationRegisters.valid], delay: delay, now: &now))
    {
    case .success: break
    case let .failure(error): return .failure(error)
    }

    // Linux's public implementation waits 500 ms for a native operation and
    // sleeps 50-100 us between polls. Use the shorter end of that evidence:
    // the operation is router-local and every poll is itself a control
    // round trip. A router that never clears OV is failed closed.
    let limit: UInt64 = 500_000
    let started = now
    var completion: UInt32?
    while now &- started < limit {
      switch access(readConfig(
        route: route, space: .router, offset: Usb4RouterOperationRegisters.control,
        length: 1, delay: delay, now: &now))
      {
      case let .success(words):
        if words.count == 1, words[0] & Usb4RouterOperationRegisters.valid == 0 {
          completion = words[0]
        }
      case let .failure(error): return .failure(error)
      }
      if completion == nil {
        delay.wait(microseconds: 50)
        now &+= 50
      }
    }
    guard let word = completion else { return .failure(.timedOut) }
    if word & Usb4RouterOperationRegisters.notSupported != 0 { return .failure(.unsupported) }
    let status = UInt8(truncatingIfNeeded: (word & Usb4RouterOperationRegisters.statusMask) >> 24)
    guard status == 0 else { return .failure(.failed(status)) }

    var finalMetadata: UInt32 = 0
    switch access(readConfig(
      route: route, space: .router, offset: Usb4RouterOperationRegisters.metadata,
      length: 1, delay: delay, now: &now))
    {
    case let .success(words):
      guard words.count == 1 else { return .failure(.access(.refused(.invalidConfigSpace))) }
      finalMetadata = words[0]
    case let .failure(error): return .failure(error)
    }
    var output: [UInt32] = []
    if rxDwords != 0 {
      switch access(readConfig(
        route: route, space: .router, offset: Usb4RouterOperationRegisters.data,
        length: rxDwords, delay: delay, now: &now))
      {
      case let .success(words): output = words
      case let .failure(error): return .failure(error)
      }
    }
    return .success(Usb4RouterOperationResult(metadata: finalMetadata, data: output))
  }
}

/// CRC-8/SMBus, the polynomial and zero initial state the DROM UID checksum uses.
///
/// The published check value for the ASCII string `123456789` is `0xf4`.
/// This is a bitwise implementation because at most eight bytes are checked
/// for one router identity; a table would cost more than it saves.
public func usb4DromCRC8(_ bytes: [UInt8]) -> UInt8 {
  var value: UInt8 = 0
  for byte in bytes {
    value ^= byte
    for _ in 0..<8 {
      value = value & 0x80 != 0 ? (value << 1) ^ 0x07 : value << 1
    }
  }
  return value
}

/// Why DROM evidence is absent or untrusted.
public enum Usb4DromError: Error, Equatable, Sendable {
  /// The read transaction or one of its configuration accesses failed.
  case operation(Usb4RouterOperationError)
  /// The header is too small, internally inconsistent or reserves nonzero
  /// bits in the length field.
  case malformedHeader
  /// The UID checksum does not match the UID bytes.
  case uidCRCMismatch
  /// The data checksum does not match the bytes it covers.
  case dataCRCMismatch
  /// An entry overruns the ROM image, is truncated or has a shape its type
  /// and index do not permit.
  case malformedEntry
  /// A text entry is not the printable ASCII the DROM format carries.
  case malformedText
}

/// The USB4 product descriptor of DROM generic entry index 9.
///
/// Numeric fields retain the byte significance of the ROM format: they are
/// little-endian inside the byte stream, unlike control packets on the wire.
public struct Usb4DromProductDescriptor: Equatable, Sendable {
  public var usbSpecificationBCD: UInt16
  public var vendorID: UInt16
  public var productID: UInt16
  public var firmwareRevisionBCD: UInt16
  /// The USB-IF test identifier carried by the product descriptor. It is
  /// evidence for the approval display and audit trail, never by itself an
  /// authorization decision.
  public var testID: UInt32
  public var hardwareRevision: UInt8
}

/// One port entry of a DROM. Only facts the connection manager can use are
/// interpreted; unknown port microcode fields remain uninterpreted rather
/// than guessed.
public struct Usb4DromPort: Equatable, Sendable {
  public var number: UInt8
  public var disabled: Bool
  public var linkNumber: UInt8
  public var dualLinkPort: UInt8?
}

/// The validated contents of one USB4 device ROM.
///
/// A value of this type exists only after both checksums and every entry
/// boundary have validated. Unknown well-formed entries are allowed because
/// the format is extensible; malformed entries make the whole identity
/// unusable because approval must never consume a partially truthful ROM.
public struct Usb4DromIdentity: Equatable, Sendable {
  public var uid: UInt64
  public var revision: UInt8
  public var vendorName: String?
  public var deviceName: String?
  public var product: Usb4DromProductDescriptor?
  public var ports: [Usb4DromPort]
}

/// The identity a PCIe tunnel approval decision may present and remember.
/// `vendorID` and `deviceID` are the router configuration-space silicon
/// identity. `uid` is the router-unique identity from the same space. `drom`
/// is the richer product identity when the router proves one; its absence is
/// explicit rather than filled in by guesswork.
public struct Usb4DeviceIdentity: Equatable, Sendable {
  public var vendorID: UInt16
  public var deviceID: UInt16
  public var uid: UInt64?
  public var drom: Usb4DromIdentity?

  /// The most specific human-readable vendor evidence available.
  public var vendorName: String? { drom?.vendorName }
  /// The most specific human-readable product evidence available.
  public var productName: String? { drom?.deviceName }
  /// The product descriptor's USB vendor identity when DROM evidence exists.
  public var productVendorID: UInt16? { drom?.product?.vendorID }
  /// The product descriptor's USB product identity when DROM evidence exists.
  public var productID: UInt16? { drom?.product?.productID }
}

extension Usb4DromIdentity {
  /// Parses one complete USB4 DROM image. The input must be exactly the
  /// image: header length, checksum coverage and entry walking are all
  /// checked against the same terminal byte count.
  public static func parse(_ bytes: [UInt8]) throws -> Usb4DromIdentity {
    guard bytes.count >= 16 else { throw Usb4DromError.malformedHeader }
    let uidBytes = Array(bytes[1..<9])
    guard usb4DromCRC8(uidBytes) == bytes[0] else { throw Usb4DromError.uidCRCMismatch }
    var uid: UInt64 = 0
    for index in uidBytes.indices { uid |= UInt64(uidBytes[index]) << UInt64(index * 8) }

    let expectedCRC = UInt32(bytes[9]) | UInt32(bytes[10]) << 8 | UInt32(bytes[11]) << 16
      | UInt32(bytes[12]) << 24
    let dataLength = Int(bytes[14]) | Int(bytes[15] & 0x0f) << 8
    guard bytes[15] & 0xf0 == 0, dataLength >= 3, dataLength + 13 == bytes.count else {
      throw Usb4DromError.malformedHeader
    }
    guard Crc32c.checksum(Array(bytes[13..<bytes.count])) == expectedCRC else {
      throw Usb4DromError.dataCRCMismatch
    }
    let revision = bytes[13]
    // Revision 3 is the USB4 DROM layout. Legacy Thunderbolt layouts carry a
    // different header size and are deliberately not reinterpreted here.
    guard revision == 3 else { throw Usb4DromError.malformedHeader }

    var vendorName: String?
    var deviceName: String?
    var product: Usb4DromProductDescriptor?
    var ports: [Usb4DromPort] = []
    var position = 16
    func ascii(_ payload: ArraySlice<UInt8>) throws -> String {
      guard payload.allSatisfy({ $0 == 0 || (0x20...0x7e).contains($0) }) else {
        throw Usb4DromError.malformedText
      }
      return String(decoding: payload.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    func u16(_ at: Int) -> UInt16 {
      UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }
    while position < bytes.count {
      guard bytes.count - position >= 2 else { throw Usb4DromError.malformedEntry }
      let length = Int(bytes[position])
      guard length >= 2, length <= bytes.count - position else { throw Usb4DromError.malformedEntry }
      let descriptor = bytes[position + 1]
      let index = descriptor & 0x3f
      let isPortEntry = descriptor & 0x80 != 0
      if isPortEntry {
        // A lane-port entry is eight bytes in the public reference layout.
        // Port entries for other adapter types may carry only the common
        // header and disable bit, so length two remains structurally valid.
        guard length == 2 || length == 8 else { throw Usb4DromError.malformedEntry }
        if length == 8 {
          let flags = bytes[position + 2]
          let dual = flags & 0x80 != 0 ? bytes[position + 3] & 0x3f : nil
          ports.append(Usb4DromPort(
            number: index, disabled: descriptor & 0x40 != 0,
            linkNumber: flags >> 4 & 1, dualLinkPort: dual))
        } else {
          ports.append(Usb4DromPort(number: index, disabled: descriptor & 0x40 != 0, linkNumber: 0, dualLinkPort: nil))
        }
      } else {
        let payload = bytes[(position + 2)..<(position + length)]
        switch index {
        case 1:
          vendorName = try ascii(payload)
        case 2:
          deviceName = try ascii(payload)
        case 9:
          guard length == 15 else { throw Usb4DromError.malformedEntry }
          product = Usb4DromProductDescriptor(
            usbSpecificationBCD: u16(position + 2), vendorID: u16(position + 4),
            productID: u16(position + 6), firmwareRevisionBCD: u16(position + 8),
            testID: UInt32(bytes[position + 10]) | UInt32(bytes[position + 11]) << 8
              | UInt32(bytes[position + 12]) << 16 | UInt32(bytes[position + 13]) << 24,
            hardwareRevision: bytes[position + 14])
        default:
          // DROM generic entries are extensible. Unknown indexes carry no
          // approval semantics, but their boundaries were still validated.
          break
        }
      }
      position += length
    }
    return Usb4DromIdentity(
      uid: uid, revision: revision, vendorName: vendorName, deviceName: deviceName,
      product: product, ports: ports)
  }
}

extension Usb4ControlChannel {
  /// Reads `byteCount` bytes of a router's DROM starting at `byteOffset`.
  ///
  /// The hardware operation is dword-aligned and returns at most sixteen
  /// dwords. This function performs the alignment and chunking once, copying
  /// each operation data dword into the byte stream least-significant byte
  /// first — the byte significance the router data buffer architecture uses
  /// and the public reference implementation relies on when it treats the
  /// buffer as bytes.
  public func readDromBytes(
    route: Usb4Route, byteOffset: Int, byteCount: Int,
    delay: any UsbDelay, now: inout UInt64
  ) -> Result<[UInt8], Usb4DromError> {
    guard byteOffset >= 0, byteCount >= 0, byteOffset + byteCount <= 1 << 16 else {
      return .failure(.operation(.invalidRequest))
    }
    var output: [UInt8] = []
    output.reserveCapacity(byteCount)
    while output.count < byteCount {
      let absolute = byteOffset + output.count
      let dwordAddress = absolute / 4
      let byteInDword = absolute % 4
      let remaining = byteCount - output.count
      let dwords = min(
        Usb4RouterOperationRegisters.dataDwords,
        (byteInDword + remaining + 3) / 4)
      // DROM metadata: dword address in bits 14:2 and dword count in bits
      // 19:15. Those positions are wire contract, not policy constants.
      let metadata = UInt32(dwordAddress) << 2 | UInt32(dwords) << 15
      switch performRouterOperation(
        route: route, opcode: .dromRead, metadata: metadata, rxDwords: dwords,
        delay: delay, now: &now)
      {
      case let .failure(error): return .failure(.operation(error))
      case let .success(result):
        guard result.data.count == dwords else { return .failure(.malformedEntry) }
        var chunk: [UInt8] = []
        chunk.reserveCapacity(dwords * 4)
        for word in result.data {
          chunk.append(UInt8(truncatingIfNeeded: word))
          chunk.append(UInt8(truncatingIfNeeded: word >> 8))
          chunk.append(UInt8(truncatingIfNeeded: word >> 16))
          chunk.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        let available = chunk.count - byteInDword
        let take = min(remaining, available)
        output.append(contentsOf: chunk[byteInDword..<(byteInDword + take)])
        if take == 0 { return .failure(.malformedEntry) }
      }
    }
    return .success(output)
  }

  /// Reads and validates one router's complete DROM.
  ///
  /// The first sixteen bytes establish the checksum-protected data length;
  /// the rest of the image is then read exactly once. Length and checksum
  /// evidence must agree before any entry is interpreted, so a corrupt ROM
  /// cannot influence PCIe tunnel approval with a partial vendor or product
  /// string.
  public func readDrom(
    route: Usb4Route, delay: any UsbDelay, now: inout UInt64
  ) -> Result<Usb4DromIdentity, Usb4DromError> {
    switch readDromBytes(route: route, byteOffset: 0, byteCount: 16, delay: delay, now: &now) {
    case let .failure(error): return .failure(error)
    case let .success(prefix):
      guard prefix.count == 16, prefix[15] & 0xf0 == 0 else { return .failure(.malformedHeader) }
      let dataLength = Int(prefix[14]) | Int(prefix[15] & 0x0f) << 8
      let total = dataLength + 13
      guard dataLength >= 3, total >= 16 else { return .failure(.malformedHeader) }
      var image = prefix
      if total > 16 {
        switch readDromBytes(
          route: route, byteOffset: 16, byteCount: total - 16, delay: delay, now: &now)
        {
        case let .failure(error): return .failure(error)
        case let .success(rest): image.append(contentsOf: rest)
        }
      }
      do {
        return .success(try Usb4DromIdentity.parse(image))
      } catch let error as Usb4DromError {
        return .failure(error)
      } catch {
        return .failure(.malformedEntry)
      }
    }
  }
}
