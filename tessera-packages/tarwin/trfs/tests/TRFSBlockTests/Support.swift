import Foundation
import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import XCTest

/// Pinned memory reachable by DMA address. The addresses are unrelated to the
/// host pointers, so a driver model can only reach what an address names.
final class Ram {
  private var spans = [(UInt64, UnsafeMutableRawBufferPointer)]()
  private var next: UInt64 = 0x10_0000
  deinit { for span in spans { span.1.deallocate() } }
  func pin(_ bytes: Int) -> SectorPin {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    spans.append((next, memory))
    defer { next += 0x10_0000 }
    return SectorPin(physical: next, bytes: memory)!
  }
  func page() -> UnsafeMutableRawBufferPointer { pin(4096).bytes }
  func memory(_ address: UInt64, _ bytes: Int) -> UnsafeMutableRawBufferPointer? {
    for (base, memory) in spans
    where address >= base && address - base <= UInt64(memory.count)
      && bytes <= memory.count - Int(address - base)
    {
      return UnsafeMutableRawBufferPointer(rebasing: memory[Int(address - base)..<Int(address - base) + bytes])
    }
    return nil
  }
}

/// A block device whose cache behavior follows its registration and the
/// user-space driver in front of it, attached to the kernel through a real
/// A.4 ring pair. The driver sees exactly what a Tarwin driver sees: ring
/// records and the DMA spans currently granted to it.
final class Drive: TrfsBlockLink {
  struct Grant: Equatable { var address: UInt64, bytes: Int, deviceWrites: Bool }
  let limits: BlockLimits
  let ram: Ram
  var stable: [Data]
  var cache = [UInt64: Data]()
  /// Live grants by first address; the driver model reaches a span only by
  /// naming its start, as the vector list and its elements do.
  var grants = [UInt64: Grant]()
  private var rings = [UnsafeMutableRawBufferPointer]()
  private var mapping: RingMapping
  private var requests: RingEndpoint
  private var completions: RingEndpoint
  var epoch: UInt64 = 1

  // What the driver observed.
  var seen = [Data]()
  var recording = true
  var served = [BlockRequest]()
  var violations = 0, faults = 0, notifications = 0, grantCalls = 0, mostGrants = 0

  // Fault injection.
  var crashAtRequest: Int?
  var forgeAtRequest: Int?
  var cutAtWrite: Int?
  var unreadable: UInt64?
  var discardFails = false
  var gone = false
  private var restartPending = false
  private var ordinal = 0, writes = 0
  var deviceWrites: Int { writes }
  /// Well-formed requests this device's drivers have taken off the ring.
  var received: Int { ordinal }

  init(limits: BlockLimits, ram: Ram, stable: [Data]? = nil) {
    self.limits = limits
    self.ram = ram
    self.stable =
      stable
      ?? (0..<Int(limits.capacity)).map { Data(repeating: UInt8(truncatingIfNeeded: $0 &* 7 | 1), count: Int(limits.blockBytes)) }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    rings.append(memory)
    mapping = RingMapping(initializing: memory, count: 64, stride: 64)!
    requests = mapping.endpoint(completion: false, producer: false)!
    completions = mapping.endpoint(completion: true, producer: true)!
  }
  deinit { for memory in rings { memory.deallocate() } }

  func kernelRings() -> TrfsBlockRings {
    TrfsBlockRings(
      requests: mapping.endpoint(completion: false, producer: true)!,
      completions: mapping.endpoint(completion: true, producer: false)!)
  }
  private func reattach() -> TrfsBlockRings {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    rings.append(memory)
    mapping = RingMapping(initializing: memory, count: 64, stride: 64)!
    requests = mapping.endpoint(completion: false, producer: false)!
    completions = mapping.endpoint(completion: true, producer: true)!
    epoch += 1
    grants.removeAll()  // the old DMA domain is destroyed with the old driver
    return kernelRings()
  }

  func grant(data: UInt64, bytes: Int, deviceWrites: Bool, list: UInt64) -> Bool {
    grantCalls += 1
    grants[data] = Grant(address: data, bytes: bytes, deviceWrites: deviceWrites)
    grants[list] = Grant(address: list, bytes: 16, deviceWrites: false)
    mostGrants = max(mostGrants, grants.count)
    return true
  }
  func retire(data: UInt64, bytes: Int, list: UInt64) {
    if grants[data]?.bytes == bytes { grants[data] = nil }
    grants[list] = nil
  }
  func notify(queue: UInt32) { notifications += 1 }
  /// The class of the thread the model kernel is running, as the device
  /// owner would report it.
  var issuerClass: IoQos?
  func issuer() -> IoQos? { issuerClass }
  var events: [BlockEvent] = []
  func observe(_ event: BlockEvent) { events.append(event) }
  func fault(queue: UInt32) {
    faults += 1
    restartPending = true
  }

  private func granted(_ address: UInt64, _ bytes: UInt64, _ deviceWrites: Bool) -> Bool {
    guard let grant = grants[address] else { return false }
    return bytes <= UInt64(grant.bytes) && (!deviceWrites || grant.deviceWrites)
  }

  func wait(queue: UInt32) -> TrfsBlockEvent {
    if gone { return .removed }
    if restartPending {
      restartPending = false
      return .restarted(reattach())
    }
    var record = RingRecord()
    var any = false
    while case .transferred = requests.pop(into: &record) {
      any = true
      guard let request = BlockRequest(record: record, epoch: epoch, queue: queue) else {
        violations += 1
        continue
      }
      ordinal += 1
      if crashAtRequest == ordinal {
        crashAtRequest = nil
        return .restarted(reattach())
      }
      let status = perform(request)
      if gone { return .removed }
      let id = forgeAtRequest == ordinal ? request.id &+ 1000 : request.id
      _ = completions.push(
        BlockCompletion(id: id, epoch: epoch, queue: queue, status: status).record())
    }
    if !any {
      XCTFail("the kernel slept with nothing published to the driver")
      gone = true
      return .removed
    }
    return .completion
  }

  private func perform(_ request: BlockRequest) -> BlockStatus {
    if recording { served.append(request) }
    if request.op == .flush {
      guard limits.supports(request) else { return .unsupported }
      for (lba, data) in cache { stable[Int(lba)] = data }
      cache.removeAll()
      return .ok
    }
    if request.op == .discard {
      guard limits.supports(request), request.payload.vectors == 0 else {
        violations += 1
        return .unsupported
      }
      if discardFails { return .media }
      // A benchmark of the kernel's side leaves the model's media alone.
      if !recording { return .ok }
      // The device keeps nothing of a discarded block: it reads as a
      // pattern of the device's own, whatever was cached or stable.
      for block in 0..<request.blocks {
        let lba = request.lba + block
        cache[lba] = nil
        stable[Int(lba)] = Data(repeating: 0xd1, count: Int(limits.blockBytes))
      }
      return .ok
    }
    let durable = request.op == .fua
    guard request.op == .read || request.op == .write || (durable && limits.fua),
      request.payload.vectors == 1,
      granted(request.payload.list, 16, false),
      let list = ram.memory(request.payload.list, 16)
    else {
      violations += 1
      return .unsupported
    }
    let vector = [
      BlockDmaVector(
        address: UInt64(littleEndian: list.loadUnaligned(as: UInt64.self)),
        bytes: UInt32(littleEndian: list.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
    ]
    var scratch = [UInt32(0)]
    let valid = vector.withUnsafeBufferPointer { snapshot in
      scratch.withUnsafeMutableBufferPointer { order in
        limits.checkDisjointVectors(request, snapshot: snapshot, scratch: order) {
          self.granted($0, $1, $2)
        }
      }
    }
    guard valid, let data = ram.memory(vector[0].address, Int(vector[0].bytes)) else {
      violations += 1
      return .unsupported
    }
    let size = Int(limits.blockBytes)
    if let bad = unreadable, bad >= request.lba, bad - request.lba < request.blocks {
      return .media
    }
    if request.op == .write || durable {
      if cutAtWrite == writes {
        // Power is lost: nothing in the volatile cache survives.
        cache.removeAll()
        gone = true
        return .removed
      }
      writes += 1
      if recording { seen.append(Data(data)) }
      for block in 0..<Int(request.blocks) {
        let lba = request.lba + UInt64(block), bytes = Data(data[block * size..<(block + 1) * size])
        if durable || limits.writeCache == .none || limits.writeCache == .writeThrough {
          // Forced unit access, media with no volatile cache and a
          // write-through cache all retire this write on stable media. FUA
          // does not flush any other cached block.
          cache[lba] = nil
          stable[Int(lba)] = bytes
        } else {
          cache[lba] = bytes
        }
      }
    } else {
      for block in 0..<Int(request.blocks) {
        let lba = request.lba + UInt64(block)
        (cache[lba] ?? stable[Int(lba)]).copyBytes(
          to: UnsafeMutableRawBufferPointer(rebasing: data[block * size..<(block + 1) * size]))
      }
      if recording { seen.append(Data(data)) }
    }
    return .ok
  }
}

/// The kernel side: scheduler, channel, key and pins for one device.
final class Kernel {
  typealias IO = TrfsBlockIO<Drive>
  typealias Sealed = TrfsEncryptedMedia<IO, TrfsAes256XtsCipher>
  static let tweakKey = [UInt8]((0..<32).map { UInt8($0) &* 3 &+ 1 })
  static let dataKey = [UInt8]((0..<32).map { UInt8($0) &* 5 &+ 2 })
  static var partition: TrfsPartitionIdentity { TrfsPartitionIdentity(low: 0x51, high: 0x9)! }
  static let firstLBA: UInt64 = 64
  static let lbaCount: UInt64 = 40 * 8 + 3

  let ram: Ram
  let drive: Drive
  let channel: UnsafeMutablePointer<TrfsBlockChannel<Drive>>
  let cipher: UnsafeMutablePointer<TrfsAes256XtsCipher>
  let slots: UnsafeMutableBufferPointer<BlockSlot>
  let submissions: UnsafeMutableBufferPointer<TrfsBlockSubmission>
  let cache: SectorPin, stage: SectorPin, list: SectorPin
  let scratch: UnsafeMutableRawBufferPointer, spare: UnsafeMutableRawBufferPointer

  static func limits(
    flush: Bool = true, readOnly: Bool = false, fua: Bool = false, discard: Bool = false,
    blockBytes: UInt32 = 512, zoneBlocks: UInt64 = 0, zoneModel: BlockZoneModel = .none,
    writeCache: BlockWriteCache = .unknown
  ) -> BlockLimits {
    BlockLimits(
      capacity: 512, blockBytes: blockBytes, maxVectors: 4, flush: flush, fua: fua,
      discard: discard, zero: false, readOnly: readOnly, zoneBlocks: zoneBlocks,
      writeCache: writeCache, zoneModel: zoneModel)!
  }

  init(_ drive: Drive, depth: UInt32 = 4, pending: Int = 4) {
    self.drive = drive
    ram = drive.ram
    cache = ram.pin(4096)
    stage = ram.pin(4096)
    list = ram.pin(16 * pending)
    scratch = ram.page()
    spare = ram.page()
    slots = .allocate(capacity: pending)
    submissions = .allocate(capacity: pending)
    for index in slots.indices { slots.baseAddress!.advanced(by: index).initialize(to: BlockSlot()) }
    let scheduler = BlockQueue(
      limits: drive.limits, queueCount: 1, pendingLimit: pending, depth: depth, slots: slots)!
    channel = .allocate(capacity: 1)
    channel.initialize(
      to: TrfsBlockChannel(
        scheduler: scheduler, rings: drive.kernelRings(), link: drive, vectorList: list,
        submissions: submissions)!)
    cipher = .allocate(capacity: 1)
    cipher.initialize(
      to: Self.tweakKey.withUnsafeBytes { tweak in
        Self.dataKey.withUnsafeBytes { data in
          TrfsAes256XtsCipher(keyObject: 77, tweakKey: tweak, dataKey: data)!
        }
      })
  }
  deinit {
    channel.deinitialize(count: 1)
    channel.deallocate()
    cipher.deinitialize(count: 1)
    cipher.deallocate()
    slots.deinitialize()
    slots.deallocate()
    submissions.deallocate()
  }

  func io(_ qos: IoQos = .standard, durableWrites: Bool = false) -> IO? {
    IO(
      channel: channel, partition: Self.partition, firstLBA: Self.firstLBA,
      lbaCount: Self.lbaCount, qos: qos, queue: 0, durableWrites: durableWrites)
  }
  func sealed(_ qos: IoQos = .standard) -> Sealed? {
    guard let io = io(qos),
      let binding = TrfsVolumeCryptoBinding(
        partition: Self.partition, keyEpoch: 1, keyObject: 77, blocks: io.blocks)
    else { return nil }
    return Sealed(io: io, cipher: cipher, privatePage: cache, ciphertext: stage, binding: binding)
  }
  /// Privileged provisioning: blank anchors, as plaintext through `media`.
  func provision<M: TrfsMedia>(_ media: M) -> Bool {
    spare.initializeMemory(as: UInt8.self, repeating: 0)
    return media.write(0, from: .init(spare)) && media.write(1, from: .init(spare))
  }
}
