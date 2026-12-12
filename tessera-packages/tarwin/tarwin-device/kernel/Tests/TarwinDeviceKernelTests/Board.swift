import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject

/// The hardware behind the registry of a test: configuration registers,
/// power and reset controls, the isolation of a group and its teardown.
/// Each records what reached it, so a test can tell an operation that
/// touched the device from one refused before it.
final class Board: @unchecked Sendable {
  private let lock = NSLock()
  /// Doorbell pages by node: (aperture index, byte offset) pairs the
  /// driver designated.
  struct Bell: Hashable { var aperture: Int, offset: UInt64 }
  var designated: [UInt64: Set<Bell>] = [:]
  /// The doorbell mappings that exist in clients.
  struct BellMapping: Equatable {
    var group: UInt64, epoch: UInt64, client: UInt64, physical: UInt64, bytes: UInt64
  }
  var bellMappings: [BellMapping] = []
  var refuseBells = false
  /// Unmaps attempted, including ones that did not finish ("bell-<group>"
  /// in `stuck`).
  var bellUnmaps = 0
  var registers: [UInt64: [UInt32: UInt32]] = [:]
  var withoutConfig: Set<UInt64> = []
  /// Nodes whose write filter the kernel classifies from their registers.
  var classified: Set<UInt64> = []
  var configReads = 0
  var configWrites = 0
  var recorded: [GroupLease] = []
  var isolated: [(group: UInt64, epoch: UInt64)] = []
  var refuseIsolation = false
  var power: [UInt64: DevicePowerState] = [:]
  var powerWrites = 0
  /// How many retries a power write stays unfinished.
  var powerPolls: [UInt64: Int] = [:]
  var resetsStarted: [UInt64: Int] = [:]
  /// How many polls a reset of a node stays unfinished.
  var resetPolls: [UInt64: Int] = [:]
  /// What the teardown of a group did, in order.
  var teardown: [String] = []
  /// The data paths behind groups (transparent driver restart): their steps
  /// are recorded in `teardown` as "keep-", "replay-", "net-", "gap-",
  /// "removed-" and "abandon-<group>".
  var clock: UInt64 = 0
  var diagnostics: [DeviceDiagnostic] = []
  var restartReports: [(group: UInt64, epoch: UInt64, report: DeviceRestartReport)] = []
  var admissions: [RestartAdmission] = []
  /// A step named here ("dma-7") does not finish.
  var stuck: Set<String> = []

  /// The unmasked interrupt sources by route, and the vectors allocated
  /// and remapped for each group.
  var unmasked: [Int: DeviceInterruptLine] = [:]
  /// Every route a group's sources were given, so masking a group costs
  /// its own sources only.
  var routes: [UInt64: Set<Int>] = [:]
  struct Vectors: Equatable { var epoch: UInt64, first: UInt32, count: UInt32, route: Int }
  var vectors: [UInt64: [Vectors]] = [:]
  var refuseVectors = false

  /// One register mapping in a process: what `mapRegisters` made.
  struct Mapping: Equatable {
    var group: UInt64, epoch: UInt64, process: UInt64
    var base: UInt64, bytes: UInt64, frameBuffer: Bool, address: UInt64
  }
  /// The register mappings that exist. Revoking a group's maps removes
  /// them, as an address space does.
  var mappings: [Mapping] = []
  var mapCalls = 0
  /// The next `mapRegisters` answers this instead of mapping.
  var mapRefusal: MmioMapOutcome? = nil
  private var nextAddress: UInt64 = 0x7000_0000

  /// One span of I/O addresses a group's translation unit resolves, and the
  /// pin behind it.
  struct Translation: Equatable {
    var group: UInt64, epoch: UInt64, address: UInt64, bytes: UInt64, pin: UInt64
    var deviceReads: Bool, deviceWrites: Bool
  }
  /// What each group's translation tables hold. A device reaches memory
  /// only through one of these.
  var tables: [UInt64: [Translation]] = [:]
  /// Translations the unit or a device of a group may still have cached
  /// after their removal from the tables, until the invalidations complete.
  var caches: [UInt64: [Translation]] = [:]
  var translations: [Translation] { note { $0.tables.values.flatMap { $0 } } }
  var cached: [Translation] { note { $0.caches.values.flatMap { $0 } } }
  /// Pinned Memory spans by token.
  var pins: [UInt64: (memory: UInt64, offset: UInt64, bytes: UInt64)] = [:]
  /// Live peer-consent mapping references by consent identifier.
  var peerConsents: [UInt64: UInt64] = [:]
  var refusePeerConsent = false
  var memoryBytes: [UInt64: UInt64] = [:]
  /// Groups whose isolation offers no DMA domain.
  var withoutDma: Set<UInt64> = []
  var aperture = DeviceRange(base: 0x10_0000, length: 1 << 30)
  var dmaRecords: [String] = []
  var refusePin = false
  /// The machine pins ahead of the call's locks (`DeviceDmaHardware.prepare`),
  /// as one whose memory manager may wait does.
  var preparesPins = false
  /// Pins made ahead of the locks, and questions about Memory asked under
  /// them although the call was prepared.
  var preparedPins = 0
  var lockedMemoryQuestions = 0
  /// A translation unit behind the groups (`IommuBoard.swift`): when set,
  /// isolation, DMA and the reset step go through the kernel's own unit
  /// driver instead of the tables above.
  var iommu: BoardIommu?
  private var nextPin: UInt64 = 1
  private var random: UInt64 = 0x9e37_79b9_7f4a_7c15

  /// Whether a device of `group` issuing a request at `address` reaches
  /// memory, through the tables or through a translation still cached.
  func reaches(group: UInt64, _ address: UInt64, write: Bool = false) -> Bool {
    note {
      (($0.tables[group] ?? []) + ($0.caches[group] ?? [])).contains {
        address >= $0.address && address - $0.address < $0.bytes
          && (write ? $0.deviceWrites : $0.deviceReads)
      }
    }
  }
  func nextRandom() -> UInt64 {
    note {
      $0.random = $0.random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return $0.random ^ ($0.random >> 29)
    }
  }
  func prepare(memory: UInt64, span: DmaSpan) -> DmaPrepared? {
    let size: UInt64? = note { $0.preparesPins ? $0.memoryBytes[memory] ?? 0 : nil }
    guard let size else { return nil }
    guard size != 0 else { return DmaPrepared(refusal: 23) }
    guard span.offset < size, span.bytes <= size - span.offset else {
      return DmaPrepared(refusal: 6)
    }
    let token = pin(memory: memory, span: span)
    guard token != 0 else { return DmaPrepared(refusal: 30) }
    note { $0.preparedPins += 1 }
    return DmaPrepared(pin: token, bytes: size)
  }
  func pin(memory: UInt64, span: DmaSpan) -> UInt64 {
    note {
      guard !$0.refusePin else { return 0 }
      let token = $0.nextPin
      $0.nextPin += 1
      $0.pins[token] = (memory, span.offset, span.bytes)
      return token
    }
  }

  func map(lease: GroupLease, process: UInt64, base: UInt64, bytes: UInt64, cache: DeviceCache)
    -> MmioMapOutcome
  {
    note {
      $0.mapCalls += 1
      if let refusal = $0.mapRefusal {
        $0.mapRefusal = nil
        return refusal
      }
      let address = $0.nextAddress
      $0.nextAddress += bytes + 4096
      $0.mappings.append(
        Mapping(
          group: lease.group, epoch: lease.epoch, process: process, base: base, bytes: bytes,
          frameBuffer: cache == .frameBuffer, address: address))
      return .mapped(address)
    }
  }

  /// The mediated firmware services of each node, in storage that lives as
  /// long as the board, as enumeration's tables do.
  fileprivate var serviceTables: [UInt64: UnsafeMutableBufferPointer<FirmwareService>] = [:]
  struct FirmwareRequest: Equatable {
    var node: UInt64, group: UInt64, epoch: UInt64, service: UInt32, input: [UInt64]
  }
  var firmwareRequests: [FirmwareRequest] = []
  /// What firmware answers to (node, service); a service not named here
  /// echoes its input words, each plus one, cut or padded to its outputs.
  var firmwareAnswers: [UInt64: [UInt32: FirmwareInvocation]] = [:]
  /// Run inside firmware, with the device lock held, before it answers.
  var duringFirmware: (() -> Void)? = nil

  func bindFirmware(_ node: UInt64, _ services: [(inputs: UInt8, outputs: UInt8)]) {
    let table = UnsafeMutableBufferPointer<FirmwareService>.allocate(capacity: services.count)
    for (index, service) in services.enumerated() {
      table.initializeElement(
        at: index, to: FirmwareService(inputs: service.inputs, outputs: service.outputs)!)
    }
    note {
      $0.serviceTables[node]?.deallocate()
      $0.serviceTables[node] = table
    }
  }
  fileprivate func services(_ node: UInt64) -> UnsafeBufferPointer<FirmwareService> {
    note { UnsafeBufferPointer($0.serviceTables[node] ?? .init(start: nil, count: 0)) }
  }
  deinit { for table in serviceTables.values { table.deallocate() } }

  func note<R>(_ body: (Board) -> R) -> R {
    lock.lock()
    defer { lock.unlock() }
    return body(self)
  }
  func hasConfig(_ node: UInt64) -> Bool { note { !$0.withoutConfig.contains(node) } }
  func isolate(_ group: UInt64, _ epoch: UInt64) -> Bool {
    note {
      guard !$0.refuseIsolation else { return false }
      $0.isolated.append((group, epoch))
      return true
    }
  }
  func step(_ name: String) -> Bool {
    note {
      $0.teardown.append(name)
      return !$0.stuck.contains(name)
    }
  }
}

/// Registers from 0x40 are ordinary read-write registers; lower ones are the
/// standard header, which a driver may only read.
struct BoardConfig: SlotConfigSpace {
  let board: Board
  let node: UInt64
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    let mask: UInt32 = width == 1 ? 0xff : width == 2 ? 0xffff : 0xffff_ffff
    return ConfigPolicy(writable: offset >= 0x40 ? mask : 0, plainReadWrite: offset >= 0x40)
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    board.note {
      $0.configReads += 1
      let word = $0.registers[node]?[offset & ~3] ?? 0
      let mask: UInt32 = width == 4 ? 0xffff_ffff : (1 << (8 * width)) - 1
      return .value(word >> (8 * (offset & 3)) & mask)
    }
  }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    board.note {
      $0.configWrites += 1
      let shift = 8 * (offset & 3)
      let mask: UInt32 = (width == 4 ? 0xffff_ffff : (1 << (8 * width)) - 1) << shift
      let old = $0.registers[node]?[offset & ~3] ?? 0
      $0.registers[node, default: [:]][offset & ~3] = old & ~mask | value << shift & mask
      return true
    }
  }
}

/// A node's configuration space as the composition hands it to the kernel:
/// behind the board's own rule, or behind the filter the kernel classifies
/// from the function's registers (`board.classified`).
enum BoardSpace: SlotConfigSpace {
  case plain(BoardConfig)
  case classified(FilteredSlotConfigSpace<BoardConfig>)

  init?(board: Board, node: UInt64) {
    let config = BoardConfig(board: board, node: node)
    guard board.note({ $0.classified.contains(node) }) else {
      self = .plain(config)
      return
    }
    let storage = UnsafeMutableBufferPointer<PciWritableConfigRegister>.allocate(
      capacity: PciConfigClassifier.registerCapacity)
    storage.initialize(
      repeating: PciWritableConfigRegister(offset: 0x40, width: 1, writableMask: 1)!)
    let reads = board.note { $0.configReads }
    let filtered = FilteredSlotConfigSpace(
      classifying: config, extendedSpace: true, storage: storage)
    // Classification is enumeration's work, not a driver's access.
    board.note { $0.configReads = reads }
    guard let filtered else { return nil }
    self = .classified(filtered)
  }
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    switch self {
    case .plain(let space): return space.policy(offset: offset, width: width)
    case .classified(let space): return space.policy(offset: offset, width: width)
    }
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    switch self {
    case .plain(var space): return space.read(offset: offset, width: width)
    case .classified(var space): return space.read(offset: offset, width: width)
    }
  }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    switch self {
    case .plain(var space): return space.write(offset: offset, width: width, value: value)
    case .classified(var space): return space.write(offset: offset, width: width, value: value)
    }
  }
}

struct BoardControl: DevicePowerHardware, DeviceResetHardware {
  let board: Board
  let node: UInt64
  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion {
    .complete
  }
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    board.note {
      $0.powerWrites += 1
      let left = $0.powerPolls[node] ?? 0
      guard left == 0 else {
        $0.powerPolls[node] = left - 1
        return .uncertain
      }
      $0.power[node] = target
      return .complete
    }
  }
  mutating func readBusPower() -> DevicePowerRead {
    board.note { .state($0.power[node] ?? .d0) }
  }
  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    board.note {
      $0.resetsStarted[node, default: 0] += 1
      return ($0.resetPolls[node] ?? 0) > 0 ? .uncertain : .complete
    }
  }
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    board.note {
      let left = $0.resetPolls[node] ?? 0
      guard left > 1 else {
        $0.resetPolls[node] = 0
        return .complete
      }
      $0.resetPolls[node] = left - 1
      return .uncertain
    }
  }
}

/// The translation unit and the pinning of the board. Removing a mapping is
/// what hardware makes it: gone from the tables at `detach`, gone from the
/// unit's cache at the first invalidation and from the devices' at the
/// second.
struct BoardDma: DeviceDmaHardware {
  let board: Board
  func geometry(group: UInt64, epoch: UInt64) -> DmaDomainGeometry? {
    board.note {
      $0.withoutDma.contains(group)
        ? nil : DmaDomainGeometry(aperture: $0.aperture, pageBytes: 4096)
    }
  }
  mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> DmaPrepared? {
    board.prepare(memory: memory.pointee.koid, span: span)
  }
  mutating func memoryBytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
    let koid = memory.pointee.koid
    return board.note {
      if $0.preparesPins { $0.lockedMemoryQuestions += 1 }
      return $0.memoryBytes[koid]
    }
  }
  mutating func randomWord() -> UInt64? { board.nextRandom() }
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
    board.note { if $0.preparesPins { $0.lockedMemoryQuestions += 1 } }
    return board.pin(memory: memory.pointee.koid, span: span)
  }
  mutating func map(
    lease: GroupLease, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool {
    board.note {
      $0.tables[lease.group, default: []].append(
        Board.Translation(
          group: lease.group, epoch: lease.epoch, address: address, bytes: span.bytes, pin: pin,
          deviceReads: span.access != .deviceWrite, deviceWrites: span.access != .deviceRead))
      return true
    }
  }
  private func covers(_ entry: Board.Translation, _ base: UInt64, _ bytes: UInt64) -> Bool {
    entry.address >= base && entry.address - base < bytes
  }
  mutating func detach(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    guard board.step("detach-\(group)") else { return false }
    board.note {
      let gone = ($0.tables[group] ?? []).filter { covers($0, base, bytes) }
      $0.tables[group]?.removeAll { covers($0, base, bytes) }
      $0.caches[group, default: []] += gone + gone
    }
    return true
  }
  private func uncache(_ group: UInt64, _ base: UInt64, _ bytes: UInt64) {
    board.note {
      if let at = $0.caches[group]?.firstIndex(where: { covers($0, base, bytes) }) {
        $0.caches[group]?.remove(at: at)
      }
    }
  }
  mutating func invalidateTranslations(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  {
    guard board.step("iotlb-\(group)") else { return false }
    uncache(group, base, bytes)
    return true
  }
  mutating func invalidateDeviceCaches(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  {
    guard board.step("atc-\(group)") else { return false }
    uncache(group, base, bytes)
    return true
  }
  mutating func drainWrites(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    board.step("drain-\(group)")
  }
  mutating func release(_ reservation: DmaReservation) -> Bool {
    guard case .memoryPin(let token) = reservation, board.step("unpin") else { return false }
    board.note { $0.pins[token] = nil }
    return true
  }
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64) {
    board.note { $0.dmaRecords.append("map-\(lease.group)") }
  }
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {
    board.note { $0.dmaRecords.append("unmap-\(lease.group)") }
  }
}

struct BoardDoorbells: DeviceDoorbellHardware {
  let board: Board
  func designates(node: RegistryNode, aperture: Int, offset: UInt64, bytes: UInt64) -> Bool {
    board.note {
      $0.designated[node.id]?.contains(Board.Bell(aperture: aperture, offset: offset)) ?? false
    }
  }
  mutating func install(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool {
    let koid = client.pointee.koid
    return board.note {
      guard !$0.refuseBells else { return false }
      $0.bellMappings.append(
        .init(
          group: lease.group, epoch: lease.epoch, client: koid, physical: physical, bytes: bytes))
      return true
    }
  }
  mutating func unmap(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool {
    let koid = client.pointee.koid
    return board.note {
      $0.bellUnmaps += 1
      $0.teardown.append("bell-\(lease.group)")
      guard !$0.stuck.contains("bell-\(lease.group)") else { return false }
      let mapping = Board.BellMapping(
        group: lease.group, epoch: lease.epoch, client: koid, physical: physical, bytes: bytes)
      // From the end: the newest mapping is found without passing the others.
      if let found = $0.bellMappings.lastIndex(of: mapping) { $0.bellMappings.remove(at: found) }
      return true
    }
  }
}

struct BoardTeardown: GroupTeardown {
  let board: Board
  mutating func maskInterrupts(group: UInt64) -> Bool {
    guard board.step("mask-\(group)") else { return false }
    board.note {
      for route in $0.routes[group] ?? [] { $0.unmasked[route] = nil }
      $0.routes[group] = nil
      $0.vectors[group] = nil
    }
    return true
  }
  mutating func revokeMaps(group: UInt64) -> Bool {
    guard board.step("maps-\(group)") else { return false }
    board.note { $0.mappings.removeAll { $0.group == group } }
    return true
  }
  mutating func retireDma(group: UInt64) -> Bool { board.step("dma-\(group)") }
  mutating func reset(group: UInt64) -> Bool {
    guard let iommu = board.note({ $0.iommu }) else { return board.step("reset-\(group)") }
    var teardown = IommuTeardown(
      inner: BoardReset(board: board), domains: iommu.domains, unit: iommu.unit)
    return teardown.reset(group: group)
  }
}

/// The reset of a group's devices on a board with a translation unit.
struct BoardReset: GroupTeardown {
  let board: Board
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { board.step("reset-\(group)") }
}

/// The block, network and stream data paths of the board's groups.
struct BoardRestart: DeviceRestartHardware {
  let board: Board
  mutating func now() -> UInt64 { board.note { $0.clock } }
  mutating func preserve(group: UInt64) -> Bool { board.step("keep-\(group)") }
  mutating func replayBlock(group: UInt64) -> Bool { board.step("replay-\(group)") }
  mutating func resumeNetwork(group: UInt64) -> Bool { board.step("net-\(group)") }
  mutating func signalStreamGap(group: UInt64) -> Bool { board.step("gap-\(group)") }
  mutating func completeRemoved(group: UInt64) { _ = board.step("removed-\(group)") }
  mutating func abandon(group: UInt64) { _ = board.step("abandon-\(group)") }
  mutating func report(_ diagnostic: DeviceDiagnostic) {
    board.note { $0.diagnostics.append(diagnostic) }
  }
  mutating func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport) {
    board.note { $0.restartReports.append((group, epoch, report)) }
  }
}

/// The interrupt controller and remapping of the board.
struct BoardInterrupts: DeviceInterruptHardware {
  let board: Board
  mutating func unmask(_ line: DeviceInterruptLine) {
    board.note {
      $0.unmasked[line.route] = line
      $0.routes[line.lease.group, default: []].insert(line.route)
    }
  }
  mutating func allocateVectors(lease: GroupLease, first: UInt32, count: UInt32, route: Int)
    -> Bool
  {
    board.note {
      guard !$0.refuseVectors else { return false }
      $0.vectors[lease.group, default: []].append(
        Board.Vectors(epoch: lease.epoch, first: first, count: count, route: route))
      return true
    }
  }
  mutating func releaseVectors(lease: GroupLease, first: UInt32, count: UInt32) {
    board.note {
      $0.vectors[lease.group]?.removeAll { $0.first == first && $0.count == count }
    }
  }
}

/// The ACPI methods and SCMI messages bound to the board's devices.
struct BoardFirmware: DeviceFirmwareHardware {
  let board: Board
  func services(of node: RegistryNode) -> UnsafeBufferPointer<FirmwareService> {
    board.services(node.id)
  }
  mutating func invoke(
    node: RegistryNode, lease: GroupLease, service: UInt32, input: UnsafeBufferPointer<UInt64>
  ) -> FirmwareInvocation {
    let (answer, during) = board.note { board -> (FirmwareInvocation, (() -> Void)?) in
      board.firmwareRequests.append(
        Board.FirmwareRequest(
          node: node.id, group: lease.group, epoch: lease.epoch, service: service,
          input: Array(input)))
      if let answer = board.firmwareAnswers[node.id]?[service] {
        return (answer, board.duringFirmware)
      }
      let outputs = Int(board.serviceTables[node.id]![Int(service)].outputs)
      var words = FirmwareWords()
      for index in 0..<outputs { words.append(index < input.count ? input[index] &+ 1 : 0) }
      return (.completed(words), board.duringFirmware)
    }
    during?()
    return answer
  }
}

/// One PCI function with its own IOMMU group (`group` nil: none), reporting
/// D0 and D3hot.
func function(
  _ id: UInt16, group: UInt64?, powerStates: UInt8 = 0b1001, mmio: [MmioAperture] = [],
  wired: UInt16 = 1, revision: UInt8 = 0
) -> HardwareDevice {
  HardwareDevice(
    location: .pci(segment: 0, requester: id), parent: nil,
    stable: StableDeviceID(high: 1, low: UInt64(id)), identity: UInt64(id), deviceClass: 0,
    revision: revision,
    group: group, mmio: mmio, wiredInterrupts: wired, powerStates: powerStates, wakeCapable: false)
}
