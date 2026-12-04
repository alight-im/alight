import FuzzCore
import TVMM

/// How the machine answers until told otherwise.
struct IommuMood {
  var refusesInstall = false
  var refusesPin = false
  var refusesReset = false
  var refusesInterrupt = false

  var refuses: Bool { refusesPin || refusesReset || refusesInterrupt }
}

/// The machine a tvmm virtio-iommu runs in: the guest's memory, the
/// endpoints machine composition gave it, and the nested translations of
/// the host IOMMU. It judges everything the device does to them: its
/// accesses to guest memory (Tarwin section 25.2), and that every set of
/// translations it asks the host to install gives an endpoint only what
/// the composition allows (Virtio 1.3 section 5.13, tvmm decision VM-022).
final class IommuMachine: IommuHost {
  struct Ring {
    var size: Int
    var descriptor: UInt64
    var driver: UInt64
    var device: UInt64
    var used: UInt16 = 0
    var head: UInt32?
    var length: UInt32?
  }
  struct Posted {
    var head: UInt16
    var parts: [(address: UInt64, length: UInt64)]
    var size: UInt64 { parts.reduce(0) { $0 + $1.length } }
  }

  let composition: IommuComposition
  var ram: GuestAperture { composition.ram }
  let queueSize: Int
  var memory: [UInt8]
  var mood = IommuMood()
  var evaluation = FuzzEvaluation(outcome: "ran")

  // What the device holds.
  var rings: [Int: Ring] = [:]
  var master = false
  var line = false
  var injected = 0

  /// The translations the host IOMMU enforces: the last set it accepted.
  var installed: [IommuDomainModel] = []
  /// The translations the requests so far leave.
  var reference: [IommuDomainModel] = []
  /// Faults the device accepted and has not reported, oldest first.
  var pending: [VirtioIommuFault] = []
  /// Event buffers the guest posted that the device still owns.
  var posted: [Posted] = []

  // Set by the harness before each access it makes.
  var ready = false
  var accepted: UInt64 = 0
  /// What the device published on the used rings during the access.
  var published: [(queue: Int, head: UInt32, length: UInt32)] = []
  var installs = 0
  var resets = 0

  private var spans: [Segment]?

  init(composition: IommuComposition, queueSize: Int) {
    self.composition = composition
    self.queueSize = queueSize
    memory = [UInt8](repeating: 0, count: Int(composition.ram.length))
  }

  private func fail(_ name: String) { evaluation.fail(name) }
  private func require(_ condition: Bool, _ name: String) { evaluation.require(condition, name) }

  // MARK: Guest memory

  func peek(_ address: UInt64, _ width: Int) -> UInt64 {
    guard composition.inRam(address, UInt64(width)) else { return 0 }
    var value: UInt64 = 0
    let at = Int(address - ram.base)
    for i in 0..<width { value |= UInt64(memory[at + i]) << UInt64(8 * i) }
    return value
  }
  func poke(_ address: UInt64, _ width: Int, _ value: UInt64) {
    guard composition.inRam(address, UInt64(width)) else { return }
    let at = Int(address - ram.base)
    for i in 0..<width { memory[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
  }
  func poke(_ address: UInt64, _ bytes: [UInt8]) {
    guard composition.inRam(address, UInt64(bytes.count)) else { return }
    let at = Int(address - ram.base)
    memory.replaceSubrange(at..<(at + bytes.count), with: bytes)
  }
  func bytes(_ address: UInt64, _ count: Int) -> [UInt8] {
    guard composition.inRam(address, UInt64(count)) else { return [] }
    let at = Int(address - ram.base)
    return Array(memory[at..<(at + count)])
  }

  private enum Area { case descriptor, driver, device }
  private func ring(_ address: UInt64, _ count: UInt64) -> (Int, Area, UInt64)? {
    for (queue, ring) in rings {
      let n = UInt64(ring.size)
      for (area, base, length) in [
        (Area.descriptor, ring.descriptor, n * 16), (Area.driver, ring.driver, 4 + 2 * n),
        (Area.device, ring.device, 4 + 8 * n),
      ] where address >= base && address - base <= length && count <= length - (address - base) {
        return (queue, area, address - base)
      }
    }
    return nil
  }

  private func access() {
    require(master, "dma-while-bus-master-off")
    require(ready, "dma-before-driver-ok")
  }

  func load16Acquire(_ guest: UInt64) -> UInt16 {
    access()
    guard let (_, area, _) = ring(guest, 2), area != .descriptor else {
      fail("ring-access-outside-pinned-rings")
      return UInt16(peek(guest, 2))
    }
    return UInt16(peek(guest, 2))
  }

  func store32(_ guest: UInt64, _ value: UInt32) {
    access()
    guard let (queue, area, offset) = ring(guest, 4), area == .device, offset >= 4,
      offset % 4 == 0
    else {
      fail("wrote-outside-used-ring")
      return
    }
    require(
      Int(offset - 4) / 8 == Int(rings[queue]!.used) % rings[queue]!.size,
      "used-ring-differs-from-transfers")
    if (offset - 4) % 8 == 0 { rings[queue]!.head = value } else { rings[queue]!.length = value }
    poke(guest, 4, UInt64(value))
  }

  func store16Release(_ guest: UInt64, _ value: UInt16) {
    access()
    guard let (queue, area, offset) = ring(guest, 2), area == .device, offset == 2 else {
      fail("wrote-outside-used-ring")
      return
    }
    let ring = rings[queue]!
    if let head = ring.head, let length = ring.length, value == ring.used &+ 1 {
      published.append((queue, head, length))
    } else {
      fail("used-ring-differs-from-transfers")
    }
    rings[queue]!.used = value
    rings[queue]!.head = nil
    rings[queue]!.length = nil
    poke(guest, 2, UInt64(value))
  }

  func read(_ guest: UInt64, count: Int) -> [UInt8] {
    access()
    guard count >= 0, composition.inRam(guest, UInt64(count)) else {
      fail("access-outside-guest-memory")
      return [UInt8](repeating: 0, count: max(0, min(count, memory.count)))
    }
    return bytes(guest, count)
  }

  func beforeNotificationCheck() {}

  private func inSpan(_ address: UInt64, writable: Bool) -> Bool {
    guard let spans else { return false }
    return spans.contains {
      $0.writable == writable && address >= $0.address && address - $0.address < $0.length
    }
  }

  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    access()
    require(self.spans == nil, "request-inside-request")
    for span in spans where span.length != 0 {
      require(composition.inRam(span.address, span.length), "access-outside-guest-memory")
    }
    self.spans = spans
    let result = body()
    self.spans = nil
    return result
  }

  func readByte(_ address: UInt64) -> UInt8 {
    access()
    require(inSpan(address, writable: false), "read-outside-request")
    return UInt8(peek(address, 1))
  }

  func writeByte(_ address: UInt64, _ value: UInt8) {
    access()
    guard inSpan(address, writable: true) else {
      fail("wrote-outside-writable-buffers")
      return
    }
    poke(address, 1, UInt64(value))
  }

  // MARK: Queues and lines

  func sound(size: UInt16, descriptor: UInt64, driver: UInt64, device: UInt64) -> Bool {
    let n = UInt64(size)
    guard n != 0, n & (n - 1) == 0, n <= UInt64(queueSize), descriptor % 16 == 0, driver % 2 == 0,
      device % 4 == 0
    else { return false }
    let parts = [(descriptor, n * 16), (driver, 4 + 2 * n), (device, 4 + 8 * n)]
    for (index, part) in parts.enumerated() {
      guard composition.inRam(part.0, part.1) else { return false }
      for other in parts[..<index] where part.0 < other.0 + other.1 && other.0 < part.0 + part.1 {
        return false
      }
    }
    return true
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    require(queue == 0 || queue == 1, "pinned-unknown-queue")
    require(
      sound(
        size: layout.size, descriptor: layout.descriptor, driver: layout.driver,
        device: layout.device), "pinned-invalid-queue")
    require(rings[queue] == nil, "pinned-queue-twice")
    guard !mood.refusesPin else { return false }
    rings[queue] = Ring(
      size: Int(layout.size), descriptor: layout.descriptor, driver: layout.driver,
      device: layout.device)
    return true
  }

  /// The host's reset withdraws the nested translations with the rings.
  func reset() -> Bool {
    require(spans == nil, "reset-inside-request")
    guard !mood.refusesReset else { return false }
    rings = [:]
    installed = []
    reference = []
    pending = []
    posted = []
    resets += 1
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }

  /// Times the device asked the host to run it again.
  var scheduled = 0
  func schedule(waitingForHost: Bool) { scheduled += 1 }

  func inject(message: UInt64, data: UInt32) -> Bool {
    require(master, "interrupt-while-bus-master-off")
    guard !mood.refusesInterrupt else { return false }
    injected += 1
    return true
  }

  func setINTx(asserted: Bool) { line = asserted }

  // MARK: The composition

  func endpointExists(_ endpoint: UInt32) -> Bool { composition.exists(endpoint) }
  func reservedMemory(for endpoint: UInt32) -> [VirtioIommuReservedMemory] {
    composition.reserved[endpoint] ?? []
  }
  func mmioApertures(for endpoint: UInt32) -> [VirtioIommuMemoryAperture] {
    composition.apertures[endpoint] ?? []
  }

  // MARK: The host IOMMU

  /// Every set of translations the device asks for is judged, whether the
  /// host then takes it or not: an endpoint reaches only guest memory and
  /// its own device-memory windows, through whole pages inside the input
  /// range and outside its reserved ranges, and only as the endpoints of
  /// one domain, each in one domain.
  func installTranslations(_ domains: [VirtioIommuDomainState]) -> Bool {
    require(spans != nil, "install-outside-request")
    installs += 1
    var snapshot: [IommuDomainModel] = []
    var seen = Set<UInt32>()
    for domain in domains {
      let id = domain.translations.id
      require(
        id >= UInt64(composition.domainStart) && id <= UInt64(composition.domainEnd),
        "snapshot-domain-out-of-range")
      require(!snapshot.contains { UInt64($0.id) == id }, "snapshot-duplicate-domain")
      require(!domain.endpoints.isEmpty, "snapshot-empty-domain")
      for endpoint in domain.endpoints {
        require(composition.exists(endpoint), "snapshot-unknown-endpoint")
        require(seen.insert(endpoint).inserted, "snapshot-endpoint-in-two-domains")
      }
      if let first = domain.endpoints.first {
        let reservations = composition.reservations(first)
        let windows = composition.windows(first)
        for endpoint in domain.endpoints {
          require(
            reservations != nil && windows != nil
              && composition.reservations(endpoint) == reservations
              && composition.windows(endpoint) == windows, "snapshot-incompatible-endpoints")
        }
      }
      let page = composition.pageSize
      require(domain.translations.maps.count <= composition.mappingLimit, "snapshot-above-mapping-limit")
      var maps: [IommuMapModel] = []
      for map in domain.translations.maps {
        guard map.start <= map.end, map.end - map.start != UInt64.max else {
          fail("snapshot-translation-misaligned")
          continue
        }
        let size = map.end - map.start + 1
        require(
          map.start % page == 0 && size % page == 0 && map.physical % page == 0,
          "snapshot-translation-misaligned")
        require(
          map.start >= composition.inputStart && map.end <= composition.inputEnd,
          "snapshot-translation-outside-input-range")
        require(map.flags != 0 && map.flags & ~7 == 0, "snapshot-flags-invalid")
        require(
          !maps.contains { $0.start <= map.end && map.start <= $0.end },
          "snapshot-translations-overlap")
        for endpoint in domain.endpoints {
          require(
            !(composition.reserved[endpoint] ?? []).contains {
              $0.start <= map.end && map.start <= $0.end
            }, "snapshot-translation-over-reserved")
          if map.flags & 4 != 0 {
            require(
              composition.inWindow(endpoint, map.physical, size),
              "snapshot-mmio-translation-outside-window")
          }
        }
        if map.flags & 4 != 0 {
          require(accepted & 32 != 0, "snapshot-mmio-not-negotiated")
        } else {
          require(composition.inRam(map.physical, size), "snapshot-translation-outside-guest-memory")
        }
        maps.append(
          IommuMapModel(start: map.start, end: map.end, physical: map.physical, flags: map.flags))
      }
      require(accepted & 4 != 0 || maps.isEmpty, "snapshot-map-not-negotiated")
      snapshot.append(
        IommuDomainModel(
          id: UInt32(truncatingIfNeeded: id), endpoints: domain.endpoints.sorted(),
          maps: maps.sorted { $0.start < $1.start }))
    }
    guard !mood.refusesInstall else { return false }
    installed = snapshot.sorted { $0.id < $1.id }
    return true
  }
}
