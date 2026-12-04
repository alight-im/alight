import FuzzCore

/// One operation of a GPU memory script. Every field is a selector the
/// harness turns into a value (`GpuSelectors`), so any byte means something.
enum GpuOperation: Equatable {
  case reserve(size: UInt8, word: UInt32)
  case release(UInt8)
  case mapSystem(
    allocation: UInt8, defects: UInt8, shape: UInt8, offset: UInt8, bytes: UInt8,
    address: UInt8, access: UInt8)
  case mapDeviceLocal(
    allocation: UInt8, flags: UInt8, offset: UInt8, bytes: UInt8, address: UInt8, access: UInt8)
  case mapShared(
    allocation: UInt8, flags: UInt8, address: UInt8, mappingOffset: UInt8, offset: UInt8,
    bytes: UInt8, access: UInt8)
  case resolve(address: UInt8, fine: UInt8, bytes: UInt8, adjust: UInt8, access: UInt8)
  case unmap(address: UInt8, bytes: UInt8, invalidated: UInt8)
  case lookup(address: UInt8, bytes: UInt8)
  case disconnect
  case drain(failAt: UInt8)
  case releaseCharge(allocation: UInt8)
  case register(address: UInt8, bytes: UInt8, cpuVisible: UInt8)
  case unregister(address: UInt8, bytes: UInt8)
  case bind(allocation: UInt8, address: UInt8, wrongKind: UInt8)
  case unbind(allocation: UInt8, refuse: UInt8)
  case mapCpu(allocation: UInt8, flags: UInt8, access: UInt8)
  case unmapCpu(ticket: UInt8, unmapped: UInt8)

  static let kinds: UInt8 = 17

  static func read(_ bytes: inout FuzzBytes) -> GpuOperation {
    switch bytes.u8() % kinds {
    case 0:
      let size = bytes.u8()
      return .reserve(size: size, word: bytes.u32())
    case 1: return .release(bytes.u8())
    case 2:
      return .mapSystem(
        allocation: bytes.u8(), defects: bytes.u8(), shape: bytes.u8(), offset: bytes.u8(),
        bytes: bytes.u8(), address: bytes.u8(), access: bytes.u8())
    case 3:
      return .mapDeviceLocal(
        allocation: bytes.u8(), flags: bytes.u8(), offset: bytes.u8(), bytes: bytes.u8(),
        address: bytes.u8(), access: bytes.u8())
    case 4:
      return .mapShared(
        allocation: bytes.u8(), flags: bytes.u8(), address: bytes.u8(),
        mappingOffset: bytes.u8(), offset: bytes.u8(), bytes: bytes.u8(), access: bytes.u8())
    case 5:
      return .resolve(
        address: bytes.u8(), fine: bytes.u8(), bytes: bytes.u8(), adjust: bytes.u8(),
        access: bytes.u8())
    case 6: return .unmap(address: bytes.u8(), bytes: bytes.u8(), invalidated: bytes.u8())
    case 7: return .lookup(address: bytes.u8(), bytes: bytes.u8())
    case 8: return .disconnect
    case 9: return .drain(failAt: bytes.u8())
    case 10: return .releaseCharge(allocation: bytes.u8())
    case 11: return .register(address: bytes.u8(), bytes: bytes.u8(), cpuVisible: bytes.u8())
    case 12: return .unregister(address: bytes.u8(), bytes: bytes.u8())
    case 13: return .bind(allocation: bytes.u8(), address: bytes.u8(), wrongKind: bytes.u8())
    case 14: return .unbind(allocation: bytes.u8(), refuse: bytes.u8())
    case 15: return .mapCpu(allocation: bytes.u8(), flags: bytes.u8(), access: bytes.u8())
    default: return .unmapCpu(ticket: bytes.u8(), unmapped: bytes.u8())
    }
  }

  func write(_ out: inout FuzzWriter) {
    func put(_ kind: UInt8, _ fields: UInt8...) {
      out.u8(kind)
      for field in fields { out.u8(field) }
    }
    switch self {
    case .reserve(let size, let word):
      put(0, size)
      out.u32(word)
    case .release(let which): put(1, which)
    case .mapSystem(let allocation, let defects, let shape, let offset, let bytes, let address, let access):
      put(2, allocation, defects, shape, offset, bytes, address, access)
    case .mapDeviceLocal(let allocation, let flags, let offset, let bytes, let address, let access):
      put(3, allocation, flags, offset, bytes, address, access)
    case .mapShared(let allocation, let flags, let address, let mappingOffset, let offset, let bytes, let access):
      put(4, allocation, flags, address, mappingOffset, offset, bytes, access)
    case .resolve(let address, let fine, let bytes, let adjust, let access):
      put(5, address, fine, bytes, adjust, access)
    case .unmap(let address, let bytes, let invalidated): put(6, address, bytes, invalidated)
    case .lookup(let address, let bytes): put(7, address, bytes)
    case .disconnect: put(8)
    case .drain(let failAt): put(9, failAt)
    case .releaseCharge(let allocation): put(10, allocation)
    case .register(let address, let bytes, let cpuVisible): put(11, address, bytes, cpuVisible)
    case .unregister(let address, let bytes): put(12, address, bytes)
    case .bind(let allocation, let address, let wrongKind): put(13, allocation, address, wrongKind)
    case .unbind(let allocation, let refuse): put(14, allocation, refuse)
    case .mapCpu(let allocation, let flags, let access): put(15, allocation, flags, access)
    case .unmapCpu(let ticket, let unmapped): put(16, ticket, unmapped)
    }
  }
}

/// A whole input: the shape of the process's GPU memory and what is done
/// with it.
struct GpuScript: Equatable {
  /// Bits 0 and 1 the device's translation granule (4, 16, 64 KiB), bit 2 a
  /// 16 KiB CPU page, bit 3 a 64 KiB reservation granule, bit 4 a
  /// shared-virtual space, bit 5 a space of another device than the one
  /// whose memory is offered, bit 6 room for two translations instead of
  /// twelve, bit 7 room for two reservations instead of eight.
  var shape: UInt8
  /// The kernel's draw for the space's own reservation.
  var draw: UInt32
  var operations: [GpuOperation]

  static let maximumOperations = 40

  init(shape: UInt8, draw: UInt32, _ operations: [GpuOperation]) {
    self.shape = shape
    self.draw = draw
    self.operations = operations
  }

  init(_ input: [UInt8]) {
    var bytes = FuzzBytes(input)
    shape = bytes.u8()
    draw = UInt32(bytes.u8()) | UInt32(bytes.u8()) << 8 | UInt32(bytes.u8()) << 16
    operations = []
    while !bytes.exhausted, operations.count < Self.maximumOperations {
      operations.append(GpuOperation.read(&bytes))
    }
  }

  var bytes: [UInt8] {
    var out = FuzzWriter()
    out.u8(shape)
    for shift in [0, 8, 16] { out.u8(UInt8(truncatingIfNeeded: draw >> UInt32(shift))) }
    for operation in operations { operation.write(&out) }
    return out.bytes
  }

  var page: UInt64 { [4096, 16384, 65536, 4096][Int(shape & 3)] }
  var cpuPage: UInt64 { shape & 4 != 0 ? 16384 : 4096 }
  var granule: UInt64 { shape & 8 != 0 ? 65536 : cpuPage }
  var sharedVirtual: Bool { shape & 16 != 0 }
  var foreignDevice: Bool { shape & 32 != 0 }
  var translationRoom: Int { shape & 64 != 0 ? 2 : 12 }
  var reservationRoom: Int { shape & 128 != 0 ? 2 : 8 }
}
