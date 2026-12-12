import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject

typealias BoardUnit = RiscvIommuTranslation<IommuModelRegisters, IommuModelMemory>

/// A translation unit on the board: the model's hardware, the kernel's
/// driver of it, and the pinned records of its group domains.
final class BoardIommu {
  let model = IommuModel()
  let unit: BoardUnit
  let domains: IommuDomains<BoardUnit>
  /// The requester identifiers of each group's functions, as the machine's
  /// inventory names them.
  var requesters: [UInt64: [UInt32]] = [:]
  var offerCaches = false
  private let storage: [UnsafeMutableRawPointer]

  init(
    groups: Int, requestersPerGroup: Int = 2, sharedPasidBits: UInt8 = 0,
    _ change: (IommuModel) -> Void = { _ in }
  ) {
    change(model)
    var memory = IommuModelMemory(m: model)
    var registers = IommuModelRegisters(m: model)
    let driver = RiscvIommuUnit(
      registerBytes: 0x1000, deviceBits: 16, registers: &registers, memory: &memory)!
    precondition(driver.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    unit = BoardUnit(
      unit: driver, registers: registers, memory: memory, sharedPasidBits: sharedPasidBits)
    let records = UnsafeMutableBufferPointer<IommuGroupRecord<BoardUnit>>.allocate(capacity: groups)
    for index in records.indices { records.initializeElement(at: index, to: IommuGroupRecord()) }
    let bound = UnsafeMutableBufferPointer<IommuRequesterRecord<BoardUnit>>.allocate(
      capacity: groups * requestersPerGroup)
    for index in bound.indices { bound.initializeElement(at: index, to: IommuRequesterRecord()) }
    var buckets = 2
    while buckets < groups * 2 { buckets *= 2 }
    let index = UnsafeMutableBufferPointer<Int32>.allocate(capacity: buckets)
    index.initialize(repeating: 0)
    storage = [
      UnsafeMutableRawPointer(records.baseAddress!), UnsafeMutableRawPointer(bound.baseAddress!),
      UnsafeMutableRawPointer(index.baseAddress!),
    ]
    domains = IommuDomains(records: records, requesters: bound, index: index)!
  }
  deinit { for pointer in storage { pointer.deallocate() } }

  func attach(group: UInt64, epoch: UInt64) -> Bool {
    var unit = unit
    return (requesters[group] ?? []).withUnsafeBufferPointer {
      domains.attach(
        group: group, epoch: epoch, requesters: $0, deviceCaches: offerCaches, unit: &unit)
    }
  }
  /// What a device of `requester` reaches at `address`, by the unit's walk.
  func reach(_ requester: UInt32, _ address: UInt64, write: Bool = false) -> UInt64? {
    model.reach(requester, address, write: write)
  }
}

extension Board {
  /// Where page `page` of a Memory object lies in physical memory.
  static func frame(memory: UInt64, page: UInt64) -> UInt64 {
    0x1_0000_0000 + (memory & 0xfff) << 28 + page * 4096
  }
}

/// The memory manager's side of DMA on the board.
struct BoardPins: DmaMemoryPins {
  let board: Board
  mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> DmaPrepared? {
    board.prepare(memory: memory.pointee.koid, span: span)
  }
  mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
    let koid = memory.pointee.koid
    return board.note {
      if $0.preparesPins { $0.lockedMemoryQuestions += 1 }
      return $0.memoryBytes[koid]
    }
  }
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
    board.note { if $0.preparesPins { $0.lockedMemoryQuestions += 1 } }
    return board.pin(memory: memory.pointee.koid, span: span)
  }
  mutating func frame(pin: UInt64, page: UInt64) -> UInt64? {
    board.note {
      guard let pinned = $0.pins[pin], page < pinned.bytes / 4096,
        !$0.stuck.contains("frame-\(page)")
      else { return nil }
      return Board.frame(memory: pinned.memory, page: pinned.offset / 4096 + page)
    }
  }
  mutating func unpin(_ pin: UInt64) -> Bool {
    guard board.step("unpin") else { return false }
    board.note { $0.pins[pin] = nil }
    return true
  }
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    board.note {
      guard consent != 0, !$0.refusePeerConsent else { return false }
      $0.peerConsents[consent, default: 0] += 1
      return true
    }
  }
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool {
    guard board.step("consent") else { return false }
    return board.note {
      guard let references = $0.peerConsents[consent], references != 0 else { return false }
      // Zero references of a live consent remain the same continuing
      // reservation: the consent may validly be mapped again. Only consent
      // revocation, not an ordinary mapping retirement, releases that
      // underlying reservation.
      $0.peerConsents[consent] = references - 1
      return true
    }
  }
  mutating func randomWord() -> UInt64? { board.nextRandom() }
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64) {
    board.note { $0.dmaRecords.append("map-\(lease.group)") }
  }
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {
    board.note { $0.dmaRecords.append("unmap-\(lease.group)") }
  }
}

/// The DMA hardware of the host: the kernel's `IommuDma` over the board's
/// translation unit when it has one, else the board's own tables.
struct HostDma: DeviceDmaHardware {
  var plain: BoardDma
  var unit: IommuDma<BoardUnit, BoardPins>?

  init(board: Board) {
    plain = BoardDma(board: board)
    if let iommu = board.note({ $0.iommu }) {
      unit = IommuDma(domains: iommu.domains, unit: iommu.unit, pins: BoardPins(board: board))
    }
  }
  func geometry(group: UInt64, epoch: UInt64) -> DmaDomainGeometry? {
    if let unit { return unit.geometry(group: group, epoch: epoch) }
    return plain.geometry(group: group, epoch: epoch)
  }
  mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> DmaPrepared? {
    if unit != nil { return unit!.prepare(memory, span: span) }
    return plain.prepare(memory, span: span)
  }
  mutating func memoryBytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
    if unit != nil { return unit!.memoryBytes(of: memory) }
    return plain.memoryBytes(of: memory)
  }
  mutating func randomWord() -> UInt64? {
    if unit != nil { return unit!.randomWord() }
    return plain.randomWord()
  }
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
    if unit != nil { return unit!.pin(memory, span: span) }
    return plain.pin(memory, span: span)
  }
  mutating func map(
    lease: GroupLease, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool {
    if unit != nil {
      return unit!.map(
        lease: lease, address: address, pin: pin, span: span, memoryReadable: memoryReadable)
    }
    return plain.map(
      lease: lease, address: address, pin: pin, span: span, memoryReadable: memoryReadable)
  }
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    if unit != nil { return unit!.acquirePeerConsent(consent) }
    return plain.acquirePeerConsent(consent)
  }
  mutating func mapPeer(
    lease: GroupLease, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool {
    if unit != nil {
      return unit!.mapPeer(lease: lease, address: address, aperture: aperture, access: access)
    }
    return plain.mapPeer(lease: lease, address: address, aperture: aperture, access: access)
  }
  mutating func detach(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    if unit != nil { return unit!.detach(group: group, epoch: epoch, base: base, bytes: bytes) }
    return plain.detach(group: group, epoch: epoch, base: base, bytes: bytes)
  }
  mutating func invalidateTranslations(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  {
    if unit != nil {
      return unit!.invalidateTranslations(group: group, epoch: epoch, base: base, bytes: bytes)
    }
    return plain.invalidateTranslations(group: group, epoch: epoch, base: base, bytes: bytes)
  }
  mutating func invalidateDeviceCaches(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  {
    if unit != nil {
      return unit!.invalidateDeviceCaches(group: group, epoch: epoch, base: base, bytes: bytes)
    }
    return plain.invalidateDeviceCaches(group: group, epoch: epoch, base: base, bytes: bytes)
  }
  mutating func drainWrites(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    if unit != nil {
      return unit!.drainWrites(group: group, epoch: epoch, base: base, bytes: bytes)
    }
    return plain.drainWrites(group: group, epoch: epoch, base: base, bytes: bytes)
  }
  mutating func release(_ reservation: DmaReservation) -> Bool {
    if unit != nil { return unit!.release(reservation) }
    return plain.release(reservation)
  }
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64) {
    if unit != nil {
      unit!.recordDmaMap(lease: lease, memory: memory, span: span, iova: iova)
    } else {
      plain.recordDmaMap(lease: lease, memory: memory, span: span, iova: iova)
    }
  }
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {
    if unit != nil {
      unit!.recordDmaUnmap(lease: lease, iova: iova, bytes: bytes)
    } else {
      plain.recordDmaUnmap(lease: lease, iova: iova, bytes: bytes)
    }
  }
}
