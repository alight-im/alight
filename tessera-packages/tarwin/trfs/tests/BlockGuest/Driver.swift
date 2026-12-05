import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import _Volatile

// The driver half of the guest: a polled virtio-blk driver over virtio-mmio
// (version 2), behind the kernel's A.4 ring pair. It is given what a Tarwin
// block driver is given: request records, and the DMA spans the kernel
// granted for the request in flight. It never holds a key, and it refuses an
// address outside the grants.

@inline(__always) private func load32(_ address: UInt) -> UInt32 {
  VolatileMappedRegister<UInt32>(unsafeBitPattern: address).load()
}
@inline(__always) private func store32(_ address: UInt, _ value: UInt32) {
  VolatileMappedRegister<UInt32>(unsafeBitPattern: address).store(value)
}
@inline(__always) private func load16(_ address: UInt) -> UInt16 {
  VolatileMappedRegister<UInt16>(unsafeBitPattern: address).load()
}
@inline(__always) private func store16(_ address: UInt, _ value: UInt16) {
  VolatileMappedRegister<UInt16>(unsafeBitPattern: address).store(value)
}
@inline(__always) private func store64(_ address: UInt, _ value: UInt64) {
  store32(address, UInt32(truncatingIfNeeded: value))
  store32(address + 4, UInt32(truncatingIfNeeded: value >> 32))
}

#if arch(x86_64)
  @_extern(c, "block_guest_out8") private func out8(_ port: UInt32, _ byte: UInt8)
#endif

func console(_ byte: UInt8) {
  #if arch(arm64)
    VolatileMappedRegister<UInt8>(unsafeBitPattern: 0x0900_0000).store(byte)
  #elseif arch(x86_64)
    out8(0x3f8, byte)
  #else
    VolatileMappedRegister<UInt8>(unsafeBitPattern: 0x1000_0000).store(byte)
  #endif
}

/// One virtio-blk device with one split queue of eight descriptors, polled.
/// `memory` is four pages the driver owns: descriptors, the driver ring, the
/// device ring, and the request header with its status byte.
struct VirtioBlock {
  private let base: UInt, memory: UInt
  private var published: UInt16 = 0
  let capacity: UInt64
  let flush: Bool
  let discard: Bool
  private let discardSectors: UInt32
  private let discardAlignment: UInt32

  private static var slots: (first: UInt, stride: UInt, count: UInt) {
    #if arch(arm64)
      (0x0a00_0000, 0x200, 32)
    #elseif arch(x86_64)
      // QEMU microvm's virtio-mmio slots, 512 bytes each. The devices are
      // assigned upward from the first slot; attached functions often sit
      // near the end, so scan them all.
      (0xfeb0_0000, 0x200, 24)
    #else
      (0x1000_1000, 0x1000, 8)
    #endif
  }

  init?(memory: UnsafeMutableRawPointer) {
    let slots = Self.slots
    var found: UInt?
    for index in 0..<slots.count {
      let at = slots.first + index * slots.stride
      if load32(at) == 0x7472_6976, load32(at + 4) == 2, load32(at + 8) == 2 {
        found = at
        break
      }
    }
    guard let base = found else { return nil }
    self.base = base
    self.memory = UInt(bitPattern: memory)
    store32(base + 0x70, 0)
    store32(base + 0x70, 1)
    store32(base + 0x70, 3)
    store32(base + 0x14, 0)
    let low = load32(base + 0x10)
    store32(base + 0x14, 1)
    let high = load32(base + 0x10)
    // VERSION_1 is required; FLUSH and DISCARD are taken when offered.
    guard high & 1 != 0 else { return nil }
    flush = low & (1 << 9) != 0
    let features = low & ((1 << 9) | (1 << 13))
    store32(base + 0x24, 0)
    store32(base + 0x20, features)
    store32(base + 0x24, 1)
    store32(base + 0x20, 1)
    store32(base + 0x70, 11)
    guard load32(base + 0x70) & 8 != 0 else { return nil }
    store32(base + 0x30, 0)
    guard load32(base + 0x44) == 0, load32(base + 0x34) >= 8 else { return nil }
    store32(base + 0x38, 8)
    store64(base + 0x80, UInt64(self.memory))
    store64(base + 0x90, UInt64(self.memory + 4096))
    store64(base + 0xa0, UInt64(self.memory + 8192))
    store32(base + 0x44, 1)
    store32(base + 0x70, 15)
    capacity = UInt64(load32(base + 0x100)) | UInt64(load32(base + 0x104)) << 32
    // The range fields exist once DISCARD was negotiated. One request uses
    // one range segment; a device whose limits cannot express that has no
    // usable discard command here.
    if features & (1 << 13) != 0 {
      discardSectors = load32(base + 0x124)
      discardAlignment = load32(base + 0x12c)
      discard = discardSectors != 0 && load32(base + 0x128) != 0
    } else {
      discardSectors = 0
      discardAlignment = 0
      discard = false
    }
  }

  private func descriptor(_ index: UInt, _ address: UInt64, _ bytes: UInt32, _ flags: UInt16,
    _ next: UInt16)
  {
    let at = memory + index * 16
    store64(at, address)
    store32(at + 8, bytes)
    store16(at + 12, flags)
    store16(at + 14, next)
  }

  /// One discard of device logical sectors. The 16-byte range record is in
  /// the driver's own header page, never in a client grant. Status 2 is the
  /// device protocol's unsupported answer and is also used locally when the
  /// request exceeds the negotiated limits.
  mutating func discardRange(sector: UInt64, sectors: UInt32) -> UInt8? {
    guard discard, sectors != 0, sectors <= discardSectors, sector < capacity,
      UInt64(sectors) <= capacity - sector,
      discardAlignment <= 1 || sector % UInt64(discardAlignment) == 0
    else { return 2 }
    let range = memory + 3 * 4096 + 128
    store64(range, sector)
    store32(range + 8, sectors)
    store32(range + 12, 0)
    return request(type: 11, sector: 0, data: UInt64(range), bytes: 16)
  }

  /// One request to its status. `data` is a device address the caller has
  /// checked against the grants or, for discard, the driver's private range
  /// record. Nil when the device did not answer.
  mutating func request(type: UInt32, sector: UInt64, data: UInt64, bytes: UInt32) -> UInt8? {
    let header = memory + 3 * 4096, status = header + 64
    store32(header, type)
    store32(header + 4, 0)
    store64(header + 8, sector)
    VolatileMappedRegister<UInt8>(unsafeBitPattern: status).store(0xff)
    if bytes != 0 {
      descriptor(0, UInt64(header), 16, 1, 1)
      descriptor(1, data, bytes, type == 0 ? 3 : 1, 2)
    } else {
      descriptor(0, UInt64(header), 16, 1, 2)
    }
    descriptor(2, UInt64(status), 1, 2, 0)
    let driver = memory + 4096, device = memory + 8192
    store16(driver + 4 + UInt(published % 8) * 2, 0)
    published &+= 1
    store16(driver + 2, published)
    store32(base + 0x50, 0)
    var spins = 0
    while load16(device + 2) != published {
      spins += 1
      if spins > 2_000_000_000 { return nil }
    }
    store32(base + 0x64, load32(base + 0x60))
    return VolatileMappedRegister<UInt8>(unsafeBitPattern: status).load()
  }
}

/// The device owner's side of the channel and the driver it hosts. The guest
/// has one processor and no interrupts, so sleeping for the driver is running
/// it. The guest runs unmapped: a device address is a guest address, and the
/// grants are the driver's DMA domain.
struct GuestLink: TrfsBlockLink, ~Copyable {
  var device: VirtioBlock
  var requests: RingEndpoint
  var completions: RingEndpoint
  let limits: BlockLimits
  private var data: UInt64 = 0, dataBytes: UInt64 = 0, dataWritable = false, list: UInt64 = 0
  private var granted = false, dead = false
  /// Requests served, requests refused, completed discards, and written
  /// spans that began with the TRFS magic in the clear.
  var served = 0, refused = 0, discards = 0, plaintext = 0
  /// The lowest and the highest device block transferred.
  var lowest = UInt64.max, highest = UInt64(0)

  init(
    device: consuming VirtioBlock, requests: consuming RingEndpoint,
    completions: consuming RingEndpoint, limits: BlockLimits
  ) {
    self.device = device
    self.requests = requests
    self.completions = completions
    self.limits = limits
  }

  mutating func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
    guard !granted else { return false }
    self.data = data
    dataBytes = UInt64(bytes)
    dataWritable = deviceWrites
    self.list = list
    granted = true
    return true
  }
  mutating func retire(data: UInt64, bytes: Int, list: UInt64) { granted = false }
  mutating func notify(queue: UInt32) {}
  mutating func fault(queue: UInt32) { dead = true }

  private func allowed(_ address: UInt64, _ bytes: UInt64, _ deviceWrites: Bool) -> Bool {
    guard granted else { return false }
    if !deviceWrites, address == list, bytes == 16 { return true }
    return address >= data && bytes <= dataBytes && address - data <= dataBytes - bytes
      && (!deviceWrites || dataWritable)
  }

  private mutating func perform(_ request: BlockRequest) -> BlockStatus {
    if request.op == .flush {
      guard limits.supports(request) else { return .unsupported }
      guard let status = device.request(type: 4, sector: 0, data: 0, bytes: 0) else {
        return .removed
      }
      return status == 0 ? .ok : status == 2 ? .unsupported : .media
    }
    if request.op == .discard {
      guard limits.supports(request), let sectors = UInt32(exactly: request.blocks)
      else { return .unsupported }
      lowest = min(lowest, request.lba)
      highest = max(highest, request.lba + request.blocks - 1)
      guard let status = device.discardRange(sector: request.lba, sectors: sectors) else {
        return .removed
      }
      if status == 0 { discards += 1 }
      return status == 0 ? .ok : status == 2 ? .unsupported : .media
    }
    guard request.op == .read || request.op == .write, request.payload.vectors == 1,
      allowed(request.payload.list, 16, false),
      let entry = UnsafeRawPointer(bitPattern: UInt(request.payload.list))
    else { return .unsupported }
    var vector = BlockDmaVector(
      address: UInt64(littleEndian: entry.loadUnaligned(as: UInt64.self)),
      bytes: UInt32(littleEndian: entry.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
    var order = UInt32(0)
    let valid = withUnsafeMutablePointer(to: &vector) { snapshot in
      withUnsafeMutablePointer(to: &order) { scratch in
        limits.checkDisjointVectors(
          request, snapshot: .init(start: snapshot, count: 1),
          scratch: .init(start: scratch, count: 1)
        ) { allowed($0, $1, $2) }
      }
    }
    guard valid else { return .unsupported }
    if request.op == .write, let bytes = UnsafeRawPointer(bitPattern: UInt(vector.address)) {
      var sector = 0
      while sector < Int(vector.bytes) {
        if bytes.load(fromByteOffset: sector, as: UInt8.self) == 0x54,
          bytes.load(fromByteOffset: sector + 1, as: UInt8.self) == 0x52,
          bytes.load(fromByteOffset: sector + 2, as: UInt8.self) == 0x46
        {
          plaintext += 1
        }
        sector += 4096
      }
    }
    lowest = min(lowest, request.lba)
    highest = max(highest, request.lba + request.blocks - 1)
    guard
      let status = device.request(
        type: request.op == .read ? 0 : 1, sector: request.lba, data: vector.address,
        bytes: vector.bytes)
    else { return .removed }
    return status == 0 ? .ok : status == 2 ? .unsupported : .media
  }

  mutating func wait(queue: UInt32) -> TrfsBlockEvent {
    if dead { return .removed }
    var record = RingRecord()
    var any = false
    while case .transferred = requests.pop(into: &record) {
      any = true
      guard let request = BlockRequest(record: record, epoch: 1, queue: queue) else {
        dead = true
        return .removed
      }
      let status = perform(request)
      if status == .ok { served += 1 } else { refused += 1 }
      guard
        case .transferred = completions.push(
          BlockCompletion(id: request.id, epoch: 1, queue: queue, status: status).record())
      else {
        dead = true
        return .removed
      }
    }
    // Sleeping with nothing published would never end.
    if !any { dead = true }
    return any ? .completion : .removed
  }
}
