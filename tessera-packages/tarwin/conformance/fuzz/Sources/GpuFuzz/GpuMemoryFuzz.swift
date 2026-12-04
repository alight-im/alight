import FuzzCore
import TarwinGPU
import TarwinObject

/// Malformed-input harness for the kernel's GPU memory validation (Tarwin.md
/// sections 13.9, 22.1 and Appendix A.2, and the GPU row of section 34.1:
/// memory charging and aliasing, device-local aperture validation, GPU
/// address-space validation).
///
/// An input is the shape of one process's GPU memory (`GpuScript`) and a
/// script of what a driver and its client then ask for: reservations of the
/// GPU region, objects of the device's aperture, bindings of allocations to
/// them, CPU aliases, translations of system, device-local and shared-virtual
/// memory, command ranges to resolve, unmaps whose invalidation fails, drains
/// that stop half way and charges given back. `GpuMemoryModel` says what each
/// must do.
public enum GpuMemoryFuzz: FuzzTarget {
  public static let name = "gpu-memory"
  public static let surface = "gpu-memory-validation"
  public static let maximumInputBytes = 364
  public static let failureVocabulary = [
    "value-rule-differs", "fixture-refused", "reservation-outside-region",
    "reservation-misplaced", "reservation-admitted-against-rule", "valid-reservation-refused",
    "reservation-release-differs", "reservation-not-held", "translation-admitted-against-rule",
    "valid-translation-refused", "translation-differs-from-request", "resolve-differs",
    "lookup-differs", "unmap-differs", "invalidated-other-translation", "drain-differs",
    "count-differs", "device-memory-admitted-against-rule", "valid-device-memory-refused",
    "device-memory-removal-differs", "binding-differs", "cpu-mapping-admitted-against-rule",
    "valid-cpu-mapping-refused", "cpu-mapping-differs-from-request", "cpu-alias-reused",
    "cpu-unmap-differs", "charge-release-differs", "asked-about-other-allocation",
  ]

  public static func seeds() -> [[UInt8]] { GpuSeeds.all().map(\.bytes) }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    run(GpuScript(input))
  }

  static let spaceBytes: UInt64 = 0x10_0000
  static let apertureBase: UInt64 = 0x1_0000_0000
  static let device: UInt64 = 55
  static let context: UInt64 = 44
  static let slotEpoch: UInt64 = 9
  /// System allocations 0 to 2 and device-local allocations 3 to 5; the last
  /// of each kind is never charged.
  static let allocationBytes: [UInt64] = [0x2_0000, 0x1_0000, 0x1_0000, 0x2_0000, 0x2_0000, 0x1_0000]

  static func run(_ script: GpuScript) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "ran")
    let page = script.page
    let select = GpuSelectors(page: page)

    // The process, its job, the driver's handle to it and the objects a
    // system allocation is made of.
    let ids = KoidSource()
    let policy = JobLimits(
      processes: 4, threadsPerProcess: 2, handlesPerProcess: 8, footprint: 1 << 24,
      cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2, entitlements: 0, denials: 0,
      killOnClose: false)
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    threads.initialize(repeating: ThreadSlot())
    let translationStorage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(
      capacity: script.translationRoom)
    translationStorage.initialize(repeating: GpuTranslationRecord())
    let reservationStorage = UnsafeMutableBufferPointer<GpuAddressReservationRecord>.allocate(
      capacity: script.reservationRoom)
    reservationStorage.initialize(repeating: GpuAddressReservationRecord())
    let deviceStorage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
    deviceStorage.initialize(repeating: DeviceMemoryRecord())
    let allocations = UnsafeMutablePointer<GpuAllocation>.allocate(capacity: 6)
    var headers: [UnsafeMutablePointer<ObjectHeader>] = []
    var allocationsMade = 0
    defer {
      for header in headers {
        _ = header.pointee.release()
        header.deinitialize(count: 1)
        header.deallocate()
      }
      allocations.deinitialize(count: allocationsMade)
      allocations.deallocate()
      for storage in [UnsafeMutableRawBufferPointer(jobs), UnsafeMutableRawBufferPointer(members),
        UnsafeMutableRawBufferPointer(threads), UnsafeMutableRawBufferPointer(clientCells),
        UnsafeMutableRawBufferPointer(driverCells), UnsafeMutableRawBufferPointer(translationStorage),
        UnsafeMutableRawBufferPointer(reservationStorage), UnsafeMutableRawBufferPointer(deviceStorage)]
      { storage.deallocate() }
    }
    func object(_ kind: UInt32, job: UInt64) -> UnsafePointer<ObjectHeader>? {
      guard let header = ObjectHeader(source: ids, ownerJob: job, kind: kind, maximumRights: 0x300)
      else { return nil }
      let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      pointer.initialize(to: header)
      headers.append(pointer)
      return UnsafePointer(pointer)
    }
    guard let rootHeader = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0),
      var tree = JobTree(jobs: jobs, members: members, root: rootHeader, limits: policy),
      let childHeader = ObjectHeader(
        source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0),
      let child = tree.create(childHeader, under: tree.root, policy: policy),
      let processHeader = object(TarwinKind.process, job: child.id),
      let siblingHeader = object(TarwinKind.process, job: tree.root.id),
      let client = ProcessExecution(
        header: processHeader, job: child, tree: tree, slots: threads, cells: clientCells,
        salt: 1, executableEntitlements: 0),
      let sibling = tree.attach(siblingHeader.pointee, to: tree.root),
      var driver = HandleTable(storage: driverCells, salt: 2),
      case .installed(let clientName) = driver.install(client.header, rights: 0x200),
      let memory = object(TarwinKind.memory, job: 0), let otherMemory = object(TarwinKind.memory, job: 0),
      let buffer = object(TarwinKind.dmaBuffer, job: 0), let domain = object(TarwinKind.iommuDomain, job: 0)
    else {
      result.fail("fixture-refused")
      return result
    }
    defer {
      driver.drain { _ in }
      _ = tree.detach(client.member)
      _ = tree.detach(sibling)
    }
    let process = client.member

    var model = GpuMemoryModel(
      page: page, granule: script.granule, spaceBase: 0, spaceBytes: spaceBytes,
      sharedVirtual: script.sharedVirtual,
      spaceDevice: script.foreignDevice ? device + 1 : device, tableDevice: device,
      translationRoom: script.translationRoom, reservationRoom: script.reservationRoom,
      deviceRoom: deviceStorage.count, apertureBase: apertureBase, apertureBytes: 0x10_0000,
      cpuBase: apertureBase + 0x1_0000, cpuBytes: 0x3_0000)

    // Allocations and their charges.
    var footprint = GpuFootprint(member: process, limit: .max, objectLimit: 4)
    for index in 0..<6 {
      guard let allocation = GpuAllocation(
        id: UInt64(31 + index), bytes: allocationBytes[index],
        backing: index < 3 ? .system : .deviceLocal)
      else {
        result.fail("fixture-refused")
        return result
      }
      (allocations + index).initialize(to: allocation)
      allocationsMade += 1
      let charge = index % 3 != 2
      if charge {
        guard footprint.charge(
          &allocations[index], client: client, name: clientName, driver: driver.reader,
          nonGpu: 0, tree: tree, retire: { _ in })
        else {
          result.fail("fixture-refused")
          return result
        }
      }
      model.allocations.append(
        .init(
          id: UInt64(31 + index), bytes: allocationBytes[index], deviceLocal: index >= 3,
          charge: charge ? .charged : .fresh))
    }

    // The reservations, the space inside the first, and the aperture.
    guard var reservations = GpuAddressReservations(
      process: process, pageBytes: script.cpuPage, granuleBytes: script.granule,
      storage: reservationStorage),
      let aperture = GpuMemoryAperture(
        deviceBase: model.apertureBase, deviceBytes: model.apertureBytes, cpuBase: model.cpuBase,
        cpuBytes: model.cpuBytes, pageBytes: page),
      var table = DeviceMemoryTable(storage: deviceStorage, aperture: aperture, device: device)
    else {
      result.fail("fixture-refused")
      return result
    }
    var held: [GpuAddressReservation] = []

    /// One reservation, judged against section 13.9.
    func judge(
      _ got: GpuAddressReservation?, bytes: UInt64, word: UInt64, _ result: inout FuzzEvaluation
    ) -> GpuAddressReservation? {
      let expected = model.reserve(bytes: bytes, word: word)
      switch (got, expected) {
      case (nil, .refused(let reason)):
        result.edge("reserve:\(reason)")
        return nil
      case (nil, .placed):
        result.fail("valid-reservation-refused")
        return nil
      case (let reservation?, .refused):
        result.fail("reservation-admitted-against-rule")
        return reservation
      case (let reservation?, .placed(let base)):
        result.require(
          reservation.base >= GpuMemoryModel.regionLow
            && reservation.bytes <= GpuMemoryModel.regionHigh - reservation.base,
          "reservation-outside-region")
        result.require(
          reservation.base == base && reservation.bytes == bytes && reservation.process == process,
          "reservation-misplaced")
        let step = model.step(bytes: bytes) ?? 1
        let start = GpuMemoryModel.regionLow + (word & 0xff_ffff) * step
        result.edge(
          "reserve:placed:" + (base == start ? "drawn" : base > start ? "above" : "wrapped"))
        return reservation
      }
    }

    let first = judge(
      reservations.reserve(bytes: spaceBytes, randomWord: UInt64(script.draw)), bytes: spaceBytes,
      word: UInt64(script.draw), &result)
    guard let first else { return result }
    held.append(first)
    model.reservations.append(.init(base: first.base, bytes: first.bytes))
    let geometry = first.geometry(pageBytes: page)
    result.require((geometry == nil) == (first.base % page != 0), "value-rule-differs")
    guard let geometry else {
      result.edge("geometry:unaligned")
      return result
    }
    model = GpuMemoryModel(
      page: page, granule: script.granule, spaceBase: first.base, spaceBytes: spaceBytes,
      sharedVirtual: script.sharedVirtual, spaceDevice: model.spaceDevice, tableDevice: device,
      translationRoom: script.translationRoom, reservationRoom: script.reservationRoom,
      deviceRoom: deviceStorage.count, apertureBase: apertureBase, apertureBytes: 0x10_0000,
      cpuBase: apertureBase + 0x1_0000, cpuBytes: 0x3_0000, reservations: model.reservations,
      allocations: model.allocations)
    guard var space = GpuAddressSpace(
      process: process, context: context, device: model.spaceDevice, slotEpoch: slotEpoch,
      kind: script.sharedVirtual ? .sharedVirtual(pasid: 7) : .driverManaged, geometry: geometry,
      storage: translationStorage)
    else {
      result.fail("fixture-refused")
      return result
    }
    result.edge("shape:\(page >> 12):\(script.granule >> 12):\(script.sharedVirtual):\(script.foreignDevice)")

    var tickets: [GpuDeviceCpuMapping] = []
    var consumed: [GpuDeviceCpuMapping] = []
    var aliases: Set<UInt64> = []

    func access(_ bits: UInt8, _ result: inout FuzzEvaluation) -> GpuTranslationAccess? {
      let read = bits & 1 != 0
      let write = bits & 2 != 0
      let execute = bits & 4 != 0
      let value = GpuTranslationAccess(read: read, write: write, execute: execute)
      result.require(
        (value == nil) == (!(read || write || execute) || (write && execute)), "value-rule-differs")
      if value == nil { result.edge("access:refused") }
      return value
    }
    /// A map's answer against the rule, and the model's new translation.
    func settle(
      _ operation: String, _ got: GpuTranslation?, refusal: String?, allocation: Int,
      address: UInt64, bytes: UInt64, offset: UInt64, access: GpuTranslationAccess,
      backing: (GpuMemoryBackingProof) -> Bool, _ result: inout FuzzEvaluation
    ) {
      switch (got, refusal) {
      case (nil, let reason?): result.edge("\(operation):\(reason)")
      case (nil, nil): result.fail("valid-translation-refused")
      case (let translation?, let reason):
        if reason != nil { result.fail("translation-admitted-against-rule") }
        result.require(
          translation.gpuAddress == address && translation.bytes == bytes
            && translation.allocation == model.allocations[allocation].id
            && translation.allocationOffset == offset && translation.access == access
            && backing(translation.backing), "translation-differs-from-request")
        result.edge("\(operation):ok")
        model.translations.append(.init(value: translation, allocation: allocation))
      }
    }

    for operation in script.operations {
      switch operation {
      case .reserve(let size, let word):
        let granule = script.granule
        let region = GpuMemoryModel.regionHigh - GpuMemoryModel.regionLow
        let most = region - (GpuMemoryModel.positions - 1) * granule
        let sizes: [UInt64] = [
          granule, 16 * granule, 0x10_0000, 1 << 30, 1 << 36, 1 << 40, 1 << 43, 1 << 44, 1 << 45,
          most, most + granule, region, granule / 2, 0, 3 * granule / 2, 5 << 43,
        ]
        let bytes = sizes[Int(size % 16)]
        // The bits above the entropy the kernel uses must not matter.
        let random = UInt64(word) | (size & 0x80 != 0 ? 0xffff_ffff_0000_0000 : 0)
        if let reservation = judge(
          reservations.reserve(bytes: bytes, randomWord: random), bytes: bytes, word: random,
          &result)
        {
          held.append(reservation)
          model.reservations.append(.init(base: reservation.base, bytes: reservation.bytes))
        }

      case .release(let which):
        let stale = which & 0x80 != 0
        let pool = stale ? model.released : held
        guard !pool.isEmpty else {
          result.edge("release:none")
          continue
        }
        let reservation = pool[Int(which & 0x7f) % pool.count]
        let at = model.reservations.firstIndex {
          $0.base == reservation.base && $0.bytes == reservation.bytes
        }
        result.require(reservations.holds(reservation) == (at != nil), "reservation-not-held")
        let released = reservations.release(reservation)
        result.require(released == (at != nil), "reservation-release-differs")
        result.edge("release:\(stale ? "stale" : "held"):\(released)")
        if released, let at {
          model.reservations.remove(at: at)
          held.removeAll { $0 == reservation }
          model.released.append(reservation)
          if model.released.count > 8 { model.released.removeFirst() }
          result.require(!reservations.holds(reservation), "reservation-not-held")
        }

      case .mapSystem(let which, let defects, let shape, let offsetSelector, let bytesSelector, let addressSelector, let accessBits):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let memoryPointer = defects & 1 != 0 ? buffer : memory
        let bufferPointer = defects & 4 != 0 ? memory : buffer
        let domainPointer = defects & 16 != 0 ? memory : domain
        let factsBytes = defects & 128 != 0 ? allocation.bytes + page : allocation.bytes
        let direction: GpuSystemMemoryAccess = [.both, .deviceRead, .deviceWrite, .both][Int(shape & 3)]
        let factsOffset: UInt64 = [0, page, page / 2, 2 * page][Int(shape >> 2 & 3)]
        let memoryBytes: UInt64 = [allocation.bytes + 2 * page, allocation.bytes, 0, .max][Int(shape >> 4 & 3)]
        let ioAddress: UInt64 = [0x8000_0000, 0x8000_0000 + page / 2, .max - page + 1, 0][Int(shape >> 6 & 3)]
        let offset = select.length(offsetSelector, size: allocation.bytes)
        let bytes = select.length(bytesSelector, size: allocation.bytes)
        let address = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
        guard let access = access(accessBits, &result) else { continue }
        guard let facts = GpuSystemMemoryMappingFacts(
          mapping: 77, buffer: defects & 8 != 0 ? otherMemory.pointee.koid : bufferPointer.pointee.koid,
          memory: defects & 2 != 0 ? otherMemory.pointee.koid : memoryPointer.pointee.koid,
          domain: defects & 32 != 0 ? otherMemory.pointee.koid : domainPointer.pointee.koid,
          device: defects & 64 != 0 ? device + 1 : device, offset: factsOffset, bytes: factsBytes,
          ioAddress: ioAddress, access: direction)
        else {
          result.fail("value-rule-differs")
          continue
        }
        var refusal: String?
        if model.sharedVirtual {
          refusal = "kind"
        } else if let reason = model.allocationRange(index, offset: offset, bytes: bytes) {
          refusal = reason
        } else if allocation.deviceLocal {
          refusal = "backing"
        } else if factsBytes != allocation.bytes {
          refusal = "facts-size"
        } else if factsOffset >= memoryBytes || factsBytes > memoryBytes - factsOffset {
          refusal = "facts-range"
        } else if defects & 0x15 != 0 {
          refusal = "object-kind"
        } else if defects & 0x2a != 0 {
          refusal = "object-identity"
        } else if facts.device != model.spaceDevice {
          refusal = "device"
        } else if (factsOffset &+ offset) % page != 0 || (ioAddress &+ offset) % page != 0 {
          refusal = "backing-unaligned"
        } else if ((access.read || access.execute) && direction == .deviceWrite)
          || (access.write && direction == .deviceRead)
        {
          refusal = "direction"
        } else {
          refusal = model.insertion(address, bytes)
        }
        let got = space.mapSystem(
          allocation: allocations[index], memory: memoryPointer, memoryBytes: memoryBytes,
          buffer: bufferPointer, domain: domainPointer, facts: facts, allocationOffset: offset,
          bytes: bytes, gpuAddress: address, access: access)
        settle(
          "map-system", got, refusal: refusal, allocation: index, address: address, bytes: bytes,
          offset: offset, access: access,
          backing: {
            guard case .system(let binding) = $0 else { return false }
            return binding.allocation == allocation.id && binding.mapping == facts.mapping
              && binding.buffer == facts.buffer && binding.memory == facts.memory
              && binding.domain == facts.domain && binding.device == facts.device
              && binding.offset == facts.offset && binding.bytes == facts.bytes
              && binding.ioAddress == facts.ioAddress && binding.access == facts.access
          }, &result)

      case .mapDeviceLocal(let which, let flags, let offsetSelector, let bytesSelector, let addressSelector, let accessBits):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let bound = allocation.boundBase ?? model.apertureBase
        let memoryBase: UInt64 = [
          bound, bound + page,
          model.objects.first { $0.allocation != index }?.base ?? model.apertureBase, 0,
        ][Int(flags & 3)]
        let memoryBytes: UInt64 = [allocation.bytes, allocation.bytes + page, allocation.bytes - page, 0][Int(flags >> 2 & 3)]
        let offset = select.length(offsetSelector, size: allocation.bytes)
        let bytes = select.length(bytesSelector, size: allocation.bytes)
        let address = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
        guard let access = access(accessBits, &result) else { continue }
        var refusal: String?
        if model.sharedVirtual {
          refusal = "kind"
        } else if !allocation.deviceLocal {
          refusal = "backing"
        } else if let reason = model.allocationRange(index, offset: offset, bytes: bytes) {
          refusal = reason
        } else if memoryBytes != allocation.bytes {
          refusal = "object-size"
        } else if allocation.boundBase != memoryBase || !model.bound(index, base: memoryBase, bytes: memoryBytes) {
          refusal = "unbound"
        } else if model.tableDevice != model.spaceDevice {
          refusal = "device"
        } else if (memoryBase &+ offset) % page != 0 {
          refusal = "backing-unaligned"
        } else {
          refusal = model.insertion(address, bytes)
        }
        let got = space.mapDeviceLocal(
          allocation: allocations[index], memoryBase: memoryBase, memoryBytes: memoryBytes,
          table: table, allocationOffset: offset, bytes: bytes, gpuAddress: address, access: access)
        settle(
          "map-device", got, refusal: refusal, allocation: index, address: address, bytes: bytes,
          offset: offset, access: access,
          backing: { $0 == .deviceLocal(base: memoryBase, bytes: memoryBytes) }, &result)

      case .mapShared(let which, let flags, let addressSelector, let mappingOffsetSelector, let offsetSelector, let bytesSelector, let accessBits):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let pointer = flags & 4 != 0 ? buffer : memory
        let koid = flags & 2 != 0 ? otherMemory.pointee.koid : pointer.pointee.koid
        let mappingBytes = flags & 8 != 0 ? allocation.bytes + page : allocation.bytes
        let mappingAddress = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
        let mappingOffset = select.length(mappingOffsetSelector, size: allocation.bytes)
        let memoryBytes: UInt64 = [mappingOffset &+ allocation.bytes, allocation.bytes, 0, .max][Int(flags >> 4 & 3)]
        let readable = flags & 64 != 0
        let writable = flags & 128 != 0
        let offset = select.length(offsetSelector, size: allocation.bytes)
        let bytes = select.length(bytesSelector, size: allocation.bytes)
        guard let access = access(accessBits, &result) else { continue }
        let mapping = GpuProcessMappingFacts(
          process: flags & 1 != 0 ? sibling : process, memory: koid, address: mappingAddress,
          offset: mappingOffset, bytes: mappingBytes, read: readable, write: writable)
        result.require(
          (mapping == nil)
            == (mappingBytes - 1 > .max - mappingAddress || mappingBytes - 1 > .max - mappingOffset
              || !(readable || writable)), "value-rule-differs")
        guard let mapping else {
          result.edge("mapping:refused")
          continue
        }
        var refusal: String?
        if !model.sharedVirtual {
          refusal = "kind"
        } else if allocation.deviceLocal {
          refusal = "backing"
        } else if bytes == 0 {
          refusal = "empty"
        } else if let reason = model.allocationRange(index, offset: offset, bytes: bytes) {
          refusal = reason
        } else if flags & 1 != 0 {
          refusal = "process"
        } else if mappingBytes != allocation.bytes {
          refusal = "mapping-size"
        } else if mappingOffset >= memoryBytes || mappingBytes > memoryBytes - mappingOffset {
          refusal = "mapping-range"
        } else if flags & 4 != 0 {
          refusal = "object-kind"
        } else if flags & 2 != 0 {
          refusal = "object-identity"
        } else if (mappingAddress &+ offset) % page != 0 || (mappingOffset &+ offset) % page != 0 {
          refusal = "backing-unaligned"
        } else if ((access.read || access.execute) && !readable) || (access.write && !writable) {
          refusal = "permission"
        } else {
          refusal = model.insertion(mappingAddress + offset, bytes)
        }
        let got = space.mapShared(
          allocation: allocations[index], memory: pointer, memoryBytes: memoryBytes,
          mapping: mapping, allocationOffset: offset, bytes: bytes, access: access)
        settle(
          "map-shared", got, refusal: refusal, allocation: index,
          address: mappingAddress &+ offset, bytes: bytes, offset: offset, access: access,
          backing: {
            $0 == .processMapping(memory: koid, address: mappingAddress, bytes: mappingBytes)
          }, &result)

      case .resolve(let addressSelector, let fine, let bytesSelector, let adjust, let accessBits):
        let address = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
          &+ UInt64(fine)
        let bytes = select.length(bytesSelector, size: spaceBytes)
          &+ UInt64(bitPattern: Int64(Int8(bitPattern: adjust)))
        guard let access = access(accessBits, &result) else { continue }
        var expected: GpuTranslation?
        var why = "uncovered"
        if model.disconnected {
          why = "disconnected"
        } else if let covering = model.covering(address, bytes) {
          let granted = covering.value.access
          if (access.read && !granted.read) || (access.write && !granted.write)
            || (access.execute && !granted.execute)
          {
            why = "access"
          } else {
            expected = covering.value
            why = address == covering.value.gpuAddress ? "at-base" : "inside"
          }
        }
        result.require(
          space.resolve(gpuAddress: address, bytes: bytes, access: access) == expected,
          "resolve-differs")
        result.edge("resolve:\(why)")

      case .unmap(let addressSelector, let bytesSelector, let invalidated):
        let address = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
        let bytes = select.length(bytesSelector, size: spaceBytes)
        let at = model.exact(address, bytes)
        var asked: [GpuTranslation] = []
        let done = space.unmap(gpuAddress: address, bytes: bytes) {
          asked.append($0)
          return invalidated & 1 == 0
        }
        result.require(done == (at != nil && invalidated & 1 == 0), "unmap-differs")
        result.require(
          asked == (at.map { [model.translations[$0].value] } ?? []), "invalidated-other-translation")
        result.edge("unmap:\(at != nil):\(done)")
        if done, let at { model.translations.remove(at: at) }

      case .lookup(let addressSelector, let bytesSelector):
        let address = select.address(addressSelector, base: model.spaceBase, size: spaceBytes)
        let bytes = select.length(bytesSelector, size: spaceBytes)
        let at = model.exact(address, bytes)
        result.require(
          space.lookup(gpuAddress: address, bytes: bytes) == at.map { model.translations[$0].value },
          "lookup-differs")
        result.edge("lookup:\(at != nil)")

      case .disconnect:
        space.disconnect()
        model.disconnected = true
        result.edge("disconnect")

      case .drain(let failAt):
        let order = model.translations.sorted { $0.value.gpuAddress < $1.value.gpuAddress }
        var asked: [GpuTranslation] = []
        let done = space.drain {
          asked.append($0)
          return asked.count - 1 != Int(failAt)
        }
        let stops = Int(failAt) < order.count
        result.require(
          done == !stops
            && asked == order.prefix(stops ? Int(failAt) + 1 : order.count).map(\.value),
          "drain-differs")
        model.translations = stops ? Array(order.dropFirst(Int(failAt))) : []
        model.disconnected = true
        result.edge("drain:\(stops ? "stopped" : "emptied"):\(min(order.count, 3))")

      case .releaseCharge(let which):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let retired = !model.references(index)
          && !model.objects.contains { $0.allocation == index && $0.cpuMappings != 0 }
        var others = false
        let done = footprint.release(&allocations[index], nonGpu: 0, tree: tree) {
          if $0 != allocation.id { others = true }
          return retired
        }
        let expected = allocation.charge == .charged
          && (!allocation.deviceLocal || allocation.boundBase == nil) && retired
        result.require(done == expected, "charge-release-differs")
        result.require(!others, "asked-about-other-allocation")
        result.edge("release-charge:\(allocation.charge):\(done)")
        if done { model.allocations[index].charge = .retired }

      case .register(let addressSelector, let bytesSelector, let cpuVisible):
        let base = select.address(addressSelector, base: model.apertureBase, size: model.apertureBytes)
        let bytes = select.length(bytesSelector, size: model.apertureBytes)
        let refusal = model.registration(base: base, bytes: bytes, cpuVisible: cpuVisible & 1 != 0)
        let done = table.register(base: base, bytes: bytes, cpuVisible: cpuVisible & 1 != 0)
        if done, refusal != nil { result.fail("device-memory-admitted-against-rule") }
        if !done, refusal == nil { result.fail("valid-device-memory-refused") }
        result.edge("register:\(refusal ?? "ok")")
        if done {
          model.objects.append(.init(base: base, bytes: bytes, cpuVisible: cpuVisible & 1 != 0))
        }

      case .unregister(let addressSelector, let bytesSelector):
        let base = select.address(addressSelector, base: model.apertureBase, size: model.apertureBytes)
        let bytes = select.length(bytesSelector, size: model.apertureBytes)
        let at = model.objects.firstIndex { $0.base == base && $0.bytes == bytes }
        let free = at.map { model.objects[$0].allocation == nil && model.objects[$0].cpuMappings == 0 }
        let done = table.unregister(base: base, bytes: bytes)
        result.require(done == (free == true), "device-memory-removal-differs")
        result.edge("unregister:\(free.map { "\($0)" } ?? "unknown")")
        if done, let at { model.objects.remove(at: at) }

      case .bind(let which, let addressSelector, let wrongKind):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let base = select.address(addressSelector, base: model.apertureBase, size: model.apertureBytes)
        let at = model.object(at: base)
        var refusal: String?
        if !allocation.deviceLocal {
          refusal = "backing"
        } else if allocation.charge != .charged {
          refusal = "uncharged"
        } else if allocation.boundBase != nil {
          refusal = "bound"
        } else if wrongKind & 1 != 0 {
          refusal = "object-kind"
        } else if let at, model.objects[at].bytes == allocation.bytes {
          if model.objects[at].allocation != nil { refusal = "taken" }
        } else {
          refusal = "unregistered"
        }
        let done = table.bindAllocation(
          &allocations[index], base: base, memoryObject: wrongKind & 1 != 0 ? buffer : memory)
        result.require(done == (refusal == nil), "binding-differs")
        result.edge("bind:\(refusal ?? "ok")")
        if done, let at {
          model.objects[at].allocation = index
          model.allocations[index].boundBase = base
        }

      case .unbind(let which, let refuse):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let drained = refuse & 1 == 0 && !model.references(index)
        var others = false
        let done = table.unbindAllocation(&allocations[index]) {
          if $0 != allocation.id { others = true }
          return drained
        }
        let at = allocation.boundBase.flatMap { model.object(at: $0) }
        let expected = allocation.deviceLocal && at.map { model.objects[$0].cpuMappings == 0 } == true
          && drained
        result.require(done == expected, "binding-differs")
        result.require(!others, "asked-about-other-allocation")
        result.edge("unbind:\(at != nil):\(done)")
        if done, let at {
          model.objects[at].allocation = nil
          model.allocations[index].boundBase = nil
        }

      case .mapCpu(let which, let flags, let accessBits):
        let index = Int(which) % 6
        let allocation = model.allocations[index]
        let bound = allocation.boundBase ?? model.apertureBase
        let memoryBase: UInt64 = [
          bound, bound + page,
          model.objects.first { $0.allocation != index }?.base ?? model.apertureBase, 0,
        ][Int(flags & 3)]
        let memoryBytes: UInt64 = [allocation.bytes, allocation.bytes + page, allocation.bytes - page, 0][Int(flags >> 2 & 3)]
        let owner = flags & 16 != 0 ? sibling : process
        let mappingContext: UInt64 = flags & 32 != 0 ? 0 : context
        let epoch: UInt64 = flags & 64 != 0 ? 0 : slotEpoch
        let cpuAccess = GpuDeviceCpuAccess(read: accessBits & 1 != 0, write: accessBits & 2 != 0)
        result.require((cpuAccess == nil) == (accessBits & 3 == 0), "value-rule-differs")
        guard let cpuAccess else {
          result.edge("cpu-access:refused")
          continue
        }
        var refusal: String?
        if mappingContext == 0 || epoch == 0 {
          refusal = "identity"
        } else if !allocation.deviceLocal {
          refusal = "backing"
        } else if allocation.charge != .charged {
          refusal = "uncharged"
        } else if flags & 16 != 0 {
          refusal = "process"
        } else if memoryBytes != allocation.bytes || !model.bound(index, base: memoryBase, bytes: memoryBytes) {
          refusal = "unbound"
        } else if let at = model.object(at: memoryBase), !model.objects[at].cpuVisible {
          refusal = "not-cpu-visible"
        }
        var offered: [GpuDeviceCpuMapping] = []
        let got = table.mapCpu(
          allocation: allocations[index], memoryBase: memoryBase, memoryBytes: memoryBytes,
          process: owner, context: mappingContext, slotEpoch: epoch, access: cpuAccess
        ) {
          offered.append($0)
          return flags & 128 == 0
        }
        // The platform is asked to install only what passed, once.
        if offered.count != (refusal == nil ? 1 : 0) {
          result.fail(refusal == nil ? "valid-cpu-mapping-refused" : "cpu-mapping-admitted-against-rule")
        }
        if refusal == nil, flags & 128 != 0 { refusal = "install-failed" }
        if let got {
          if refusal != nil { result.fail("cpu-mapping-admitted-against-rule") }
          result.require(
            got.process == process.id && got.context == mappingContext && got.device == device
              && got.allocation == allocation.id && got.base == memoryBase
              && got.bytes == memoryBytes && got.slotEpoch == epoch && got.access == cpuAccess
              && offered == [got], "cpu-mapping-differs-from-request")
          result.require(got.alias != 0 && aliases.insert(got.alias).inserted, "cpu-alias-reused")
          tickets.append(got)
          if let at = model.object(at: memoryBase) { model.objects[at].cpuMappings += 1 }
        } else if refusal == nil {
          result.fail("valid-cpu-mapping-refused")
        }
        result.edge("map-cpu:\(refusal ?? "ok")")

      case .unmapCpu(let which, let unmapped):
        let stale = which & 0x80 != 0
        let pool = stale ? consumed : tickets
        guard !pool.isEmpty else {
          result.edge("unmap-cpu:none")
          continue
        }
        let ticket = pool[Int(which & 0x7f) % pool.count]
        // The platform owns the ticket: it unmaps a live alias once.
        let live = !stale
        let done = table.unmapCpu(ticket) { $0 == ticket && live && unmapped & 1 == 0 }
        result.require(done == (live && unmapped & 1 == 0), "cpu-unmap-differs")
        result.edge("unmap-cpu:\(stale ? "stale" : "live"):\(done)")
        if done {
          tickets.removeAll { $0 == ticket }
          consumed.append(ticket)
          if consumed.count > 8 { consumed.removeFirst() }
          if let at = model.object(at: ticket.base) { model.objects[at].cpuMappings -= 1 }
        }
      }
      result.require(
        space.count == model.translations.count && reservations.count == model.reservations.count
          && table.count == model.objects.count && space.disconnected == model.disconnected,
        "count-differs")
    }

    // What is left is what the model says is left.
    for translation in model.translations {
      result.require(
        space.lookup(gpuAddress: translation.value.gpuAddress, bytes: translation.value.bytes)
          == translation.value, "lookup-differs")
    }
    for reservation in held {
      result.require(reservations.holds(reservation), "reservation-not-held")
    }
    for object in model.objects {
      let record = table.lookup(base: object.base, bytes: object.bytes)
      result.require(record != nil && record?.cpuVisible == object.cpuVisible, "device-memory-removal-differs")
    }
    result.edge("left:\(min(model.translations.count, 4)):\(min(model.reservations.count, 4)):\(min(model.objects.count, 4))")
    return result
  }
}
