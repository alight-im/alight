// The on-target case `device.hotplug-removal` (Tarwin.md §19.1 and §19.6
// step 5, the §34.1 Devices suite: hot-plug and surprise removal).
//
// A virtio block card is put into an empty PCI Express hot-plug slot, asked
// out of it by the slot's attention button, put back, torn out while a
// client holds it at queue depth, put back once more and ejected by
// software. Nothing here models the slot, the card, the translation unit or
// the kernel: the slot is QEMU's root port, driven by the kernel's slot
// controller (`PciHotPlugSlot`); the card's BARs are placed by the kernel's
// hot-plug resource assignment (`assignHotPluggedBars`); its arrival and
// departure go through `HardwareRegistry`'s staged reconciliation with the
// restart composition's teardown (`RestartTeardown`, `KernelDeviceRestarts`,
// `DeviceDataPaths`), as `KernelDeviceSpace.commit(restarts:teardown:hardware:)`
// sequences them; its DMA domain lives in the SMMUv3; and the requests are
// the block layer's (`PortBlockQueue`). What the case owns is the machine
// glue a board port owns, the client and the driver process's main loop.
//
// The machine's operator is conformance/check-device-hotplug-guest.sh: the
// image asks it for a card or for the button by writing the root port's
// Interrupt Line register, which the script reads on QEMU's monitor.
//
// QEMU's root port cannot have a powered card torn out by its operator
// (`device_del` only presses the button), so the surprise is made the one
// way the machine offers: the slot's power is cut by a write the controller
// knows nothing of. From the controller's side that is a surprise removal:
// presence and the link drop with no request, and the function is gone.

#if arch(arm64)

  import GuestPlatform
  import GuestSuite
  import TarwinBlock
  import TarwinBlockWire
  import TarwinDevice
  import TarwinDeviceKernel
  import TarwinDeviceRestartPaths
  import TarwinFirmware
  import TarwinIPC
  import TarwinIoCompletion
  import VirtioBlockService
  import VirtioGuest

  private let hotPlugGroup: UInt64 = 3
  private let hotPlugPathName: UInt64 = 41

  /// Configuration access for the kernel's hot-plug resource assignment.
  private struct HotPlugAccess: PciEnumerationAccess {
    /// Configuration space of bus 0, function 0.
    let configuration: UInt64
    mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
      guestRegisterRead32(configuration &+ UInt64(requester) << 12 &+ UInt64(offset))
    }
    mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
      guestRegisterWrite32(configuration &+ UInt64(requester) << 12 &+ UInt64(offset), value)
    }
  }

  /// The group teardown of a card that is leaving. A function that no
  /// longer answers has nothing left to reset.
  private struct HotPlugFence: GroupTeardown {
    let disk: RestartDisk
    mutating func maskInterrupts(group: UInt64) -> Bool { disk.mask() }
    mutating func revokeMaps(group: UInt64) -> Bool { disk.unmap() }
    mutating func retireDma(group: UInt64) -> Bool { disk.retire() }
    mutating func reset(group: UInt64) -> Bool {
      guestRegisterRead32(disk.function) == .max || disk.resetStep()
    }
  }

  private struct HotPlugOperation {
    var id: UInt64 = 0
    var key: UInt64 = 0
    var chunk = 0
    var write = false
    /// What a read is to return, or what a write stores.
    var seed: UInt64 = 0
    /// What the chunk held before a write.
    var previous: UInt64 = 0
  }

  private func hotPlugAndRemoval(_ context: inout CaseContext) {
    guard guestLowPowerPrepare() else { return context.fail("the machine has no boot clock") }
    guard let machine = guestDeviceMachine(unit: "arm,smmu-v3") else {
      return context.fail("the machine has no SMMUv3 in front of its PCI host bridge")
    }
    guard let translation = Translation(machine: machine, allRequestersBlocked: true) else {
      return context.fail("the translation unit did not start")
    }
    let arena = RestartArena()
    guard let port = restartOpenPort(&context, machine: machine) else { return }
    let portRequester = UInt16(truncatingIfNeeded: (port.address &- machine.configuration) >> 12)
    let function = machine.configuration &+ 1 << 20
    guard
      let facts = PciHotPlugSlotFacts.discover(
        read: { guestRegisterRead32(port.address &+ UInt64($0)) })
    else { return context.fail("the root port has no hot-plug slot") }
    guard context.expect(guestRegisterRead32(function) == .max, "the slot starts empty") else {
      return
    }
    var slot = PciHotPlugSlot(
      bus: RestartResetBus(function: function, bridge: port.address), facts: facts)
    guard slot.start() else { return context.fail("the slot controller did not start") }

    // The kernel's registry, restart table, path table and block queue.
    guard let registryBytes = HardwareRegistry.storageBytes(limit: 1) else {
      return context.fail("the hardware registry could not be sized")
    }
    let registryStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: registryBytes, alignment: 16)
    guard var registry = HardwareRegistry(limit: 1, storage: registryStorage) else {
      return context.fail("the hardware registry could not be built")
    }
    let devices = UnsafeMutableBufferPointer<HardwareDevice>.allocate(capacity: 1)
    let restartStorage = UnsafeMutablePointer<KernelDeviceRestarts>.allocate(capacity: 1)
    let pathStorage = UnsafeMutablePointer<DeviceDataPaths>.allocate(capacity: 1)
    let queue = UnsafeMutablePointer<PortBlockQueue>.allocate(capacity: 1)
    guard
      let restartTable = KernelDeviceRestarts(
        records: restartSlab(4) { DeviceRestartRecord() },
        groupIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8),
        nodeIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)),
      let pathTable = DeviceDataPaths(
        records: restartSlab(4) { DeviceDataPathRecord() },
        groupIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)),
      let completionPort = CompletionPort(storage: restartSlab(64) { PortSlot() })
    else { return context.fail("the restart tables could not be built") }
    restartStorage.initialize(to: restartTable)
    pathStorage.initialize(to: pathTable)
    let restarts = UnsafePointer(restartStorage)
    let paths = UnsafePointer(pathStorage)
    var ports = RestartPorts(port: completionPort)
    let blockMachine = RestartMachine(queue: queue, path: hotPlugPathName)
    var hardware = DeviceDataPathHardware(paths: paths, machine: blockMachine)
    // The slot names the device: whatever card is in it is the same node to
    // a policy that remembers it.
    let stable = StableDeviceID(high: 0x7465_7373, low: 0x1_0000 | UInt64(facts.physicalSlot))

    // One stay of the card in the slot.
    var disk: RestartDisk?
    var driver: RestartDriver?
    var kernel: RestartKernelRings?
    var lease: GroupLease?
    var node: RegistryNode?
    var path: DeviceDataPath?
    var owner: UInt64 = 0x200
    var asid: UInt16 = 1
    var lastNode: UInt64 = 0
    var lastLeaseEpoch: UInt64 = 0

    // The client and its model of what the disk holds.
    var operations = [HotPlugOperation](repeating: HotPlugOperation(), count: restartSlots)
    var chunkSeed = [UInt64](repeating: 0, count: restartChunks)
    /// The other content a chunk may hold after a write the removal cut off.
    var chunkOther = [UInt64?](repeating: nil, count: restartChunks)
    var chunkBusy = [Bool](repeating: false, count: restartChunks)
    var random: UInt64 = 0x2545_f491_4f6c_dd1d
    var serial: UInt64 = 0
    var outstanding = 0, completed = 0
    var errors = 0, wrongData = 0, unknown = 0, shortResults = 0
    var staleAccepted = 0, releaseFailures = 0, refusedSubmits = 0
    var uncertainChunks = 0

    func next() -> UInt64 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      return random
    }
    func data(_ slot: Int) -> UInt64 {
      arena.physical &+ UInt64(RestartArena.data &+ slot) &* 4096
    }

    // The operator.
    var requests: UInt8 = 0
    func ask(_ action: UInt8) {
      requests &+= 1
      guestRegisterWrite8(port.address &+ 0x3c, requests << 4 | action)
    }
    var unexpected: UInt64 = 0
    func code(_ event: PciHotPlugEvent) -> UInt64 {
      switch event {
      case .none: 0
      case .arrived: 1
      case .removalRequested: 2
      case .removed(.orderly): 3
      case .removed(.surprise): 4
      case .failed(let fault): 0x100 | UInt64(fault.rawValue)
      }
    }
    /// Run the slot until it reports `wanted`, doing `work` meanwhile.
    func waitFor(_ wanted: PciHotPlugEvent, seconds: UInt64, _ work: () -> Void) -> Bool {
      let deadline = guestBootNanoseconds() &+ seconds &* 1_000_000_000
      while true {
        let event = slot.service()
        if event == wanted { return true }
        if event != .none {
          unexpected = code(event)
          return false
        }
        if guestBootNanoseconds() > deadline { return false }
        work()
        guestRelax()
      }
    }
    /// Run the slot until it rests with nothing in it.
    func settle() -> Bool {
      let deadline = guestBootNanoseconds() &+ 5_000_000_000
      while slot.phase != .empty && slot.phase != .unpowered {
        let event = slot.service()
        if event != .none {
          unexpected = code(event)
          return false
        }
        if guestBootNanoseconds() > deadline { return false }
        guestRelax()
      }
      return true
    }

    func submit(chunk: Int, write: Bool) -> Bool {
      guard !chunkBusy[chunk], let slot = operations.firstIndex(where: { $0.id == 0 }) else {
        return false
      }
      var operation = HotPlugOperation()
      operation.key = serial &+ 1
      operation.chunk = chunk
      operation.write = write
      operation.previous = chunkSeed[chunk]
      if write {
        operation.seed = next() | 1
        restartFill(data(slot), seed: operation.seed)
      } else {
        operation.seed = chunkSeed[chunk]
        let target = UnsafeMutablePointer<UInt8>(bitPattern: UInt(data(slot)))!
        for index in 0..<4096 { target[index] = 0xee }
      }
      let list = arena.physical &+ UInt64(RestartArena.lists) &* 4096 &+ UInt64(slot) &* 16
      guestRegisterWrite64(list, arena.iova(page: RestartArena.data &+ slot))
      guestRegisterWrite32(list &+ 8, 4096)
      guestRegisterWrite32(list &+ 12, 0)
      let id = queue.pointee.submit(
        BlockCommand(
          op: write ? .write : .read, lba: UInt64(chunk) &* restartChunkSectors,
          blocks: restartChunkSectors, qos: .standard, queue: 0),
        object: 9, key: operation.key, port: restartPortKoid, ports: &ports)
      guard id != 0 else {
        refusedSubmits &+= 1
        return false
      }
      operation.id = id
      operations[slot] = operation
      chunkBusy[chunk] = true
      if write { chunkSeed[chunk] = operation.seed }
      serial &+= 1
      outstanding &+= 1
      return true
    }
    /// The client asks for one more operation on a chunk nothing is using.
    func offer() -> Bool {
      for _ in 0..<8 {
        let candidate = Int(next() >> 8) % restartChunks
        if !chunkBusy[candidate] { return submit(chunk: candidate, write: next() >> 8 & 3 != 0) }
      }
      return false
    }
    func publish() {
      guard kernel != nil else { return }
      while case .ring(.transferred) = queue.pointee.publish(
        queue: 0,
        payload: { id, _ in
          guard let slot = operations.firstIndex(where: { $0.id == id }) else { return nil }
          return BlockPayload(
            list: arena.iova(page: RestartArena.lists, UInt64(slot) &* 16), vectors: 1)
        }, ring: &kernel!.requests)
      {}
    }
    /// The client collects what its port holds. Returns how many operations
    /// ended in an error.
    func collect() -> Int {
      var failed = 0
      while let packet = ports.port.take() {
        guard let found = operations.firstIndex(where: { $0.id != 0 && $0.key == packet.key })
        else {
          unknown &+= 1
          continue
        }
        let operation = operations[found]
        if packet.error != 0 {
          failed &+= 1
          if operation.write {
            // The write may or may not have reached the disk.
            chunkOther[operation.chunk] = operation.previous
            uncertainChunks &+= 1
          }
        } else {
          if packet.result0 != 4096 { shortResults &+= 1 }
          if !operation.write {
            let other = chunkOther[operation.chunk]
            if restartHolds(data(found), seed: operation.seed) {
              chunkOther[operation.chunk] = nil
            } else if let other, restartHolds(data(found), seed: other) {
              chunkSeed[operation.chunk] = other
              chunkOther[operation.chunk] = nil
            } else {
              wrongData &+= 1
            }
          } else {
            chunkOther[operation.chunk] = nil
          }
        }
        operations[found] = HotPlugOperation()
        chunkBusy[operation.chunk] = false
        outstanding &-= 1
        completed &+= 1
      }
      return failed
    }
    /// One turn of the driver's loop and of the block layer behind it.
    func turn() {
      guard let driver, kernel != nil else { return }
      publish()
      if driver.pump(limit: 8) > 0 { driver.kick() }
      _ = driver.reap()
      _ = driver.acknowledge()
      var record = RingRecord()
      while case .transferred = kernel!.completions.pop(into: &record) {
        guard let id = queue.pointee.receive(queue: 0, record: record) else {
          staleAccepted &+= 1
          continue
        }
        if !queue.pointee.release(
          id: id, at: guestBootNanoseconds(), ports: &ports, retireBuffers: { _ in true })
        {
          releaseFailures &+= 1
        }
      }
      errors &+= collect()
    }
    /// Serve until nothing is outstanding.
    func drain() -> Bool {
      let deadline = guestBootNanoseconds() &+ 20_000_000_000
      while outstanding > 0 {
        if guestBootNanoseconds() > deadline { return false }
        turn()
        guestRelax()
      }
      return true
    }
    /// The client keeps the device at depth for `count` more completions.
    func load(_ count: Int) -> Bool {
      let goal = completed &+ count
      let deadline = guestBootNanoseconds() &+ 30_000_000_000
      while completed < goal {
        if guestBootNanoseconds() > deadline { return false }
        while outstanding < 8, offer() {}
        turn()
        guestRelax()
      }
      return true
    }
    /// Read every chunk back against what the client was told was stored.
    func readBack() -> Bool {
      var chunk = 0
      let deadline = guestBootNanoseconds() &+ 30_000_000_000
      while chunk < restartChunks || outstanding > 0 {
        if guestBootNanoseconds() > deadline { return false }
        while chunk < restartChunks, outstanding < 8, submit(chunk: chunk, write: false) {
          chunk &+= 1
        }
        turn()
        guestRelax()
      }
      return true
    }

    /// The operator puts a card in; the slot brings it up, the kernel gives
    /// it addresses and a node, and a driver takes it.
    func plug(_ context: inout CaseContext) -> Bool {
      let asked = guestBootNanoseconds()
      ask(1)
      guard waitFor(.arrived, seconds: 60, {}) else {
        context.capture.note("unexpected-slot-event", unexpected)
        context.capture.note("waited-nanoseconds", guestBootNanoseconds() &- asked)
        context.capture.note("slot-phase", UInt64(slot.phase.rawValue))
        context.capture.note(
          "slot-registers",
          UInt64(guestRegisterRead32(port.address &+ UInt64(facts.express) &+ 0x18)))
        context.fail("the slot did not report the card's arrival")
        return false
      }
      context.capture.note("arrival-nanoseconds", guestBootNanoseconds() &- asked)
      var access = HotPlugAccess(configuration: machine.configuration)
      guard
        case .success(let assignment) = assignHotPluggedBars(
          segment: 0, port: portRequester, access: &access),
        context.expect(
          assignment.unplaced.isEmpty && assignment.bridges.isEmpty && !assignment.placed.isEmpty,
          "every BAR of the card was given an address in the port's window")
      else {
        context.fail("the card's BARs could not be placed")
        return false
      }
      let place = machine.configuration &+ UInt64(assignment.bus) << 20
      guard
        context.expect(
          place == function && guestRegisterRead32(place) == 0x1042_1af4,
          "the card is a modern virtio block function"),
        context.expect(
          guestRegisterRead32(place &+ 4) & 0x7 == 0,
          "the card is left with decode and bus mastering off")
      else { return false }
      var sizes = [UInt64](repeating: 0, count: 6)
      var bases = [UInt64](repeating: 0, count: 6)
      for bar in assignment.placed where bar.function == 0 {
        sizes[Int(bar.index)] = bar.range.length
        bases[Int(bar.index)] = bar.range.base
        if bar.range.base < port.window
          || bar.range.base &+ bar.range.length > port.window &+ port.windowBytes
        {
          context.fail("a BAR was placed outside the port's window")
          return false
        }
      }
      let requester = UInt32(assignment.bus) << 8
      guard
        let fresh = restartDisk(
          &context, function: place, bridge: port.address, requester: requester, sizes: sizes,
          bases: bases, translation: translation, arena: arena)
      else { return false }

      var apertures = MmioApertureList()
      apertures.append(
        MmioAperture(
          range: DeviceRange(base: bases[Int(fresh.windows.common.bar)], length: 0x4000),
          frameBuffer: false))
      (devices.baseAddress!).initialize(
        to: HardwareDevice(
          location: .pci(segment: 0, requester: UInt16(requester)), parent: nil, stable: stable,
          identity: 0x1042_1af4, deviceClass: 0x010000, group: hotPlugGroup, mmio: apertures,
          wiredInterrupts: 0, powerStates: 1, wakeCapable: false))
      var nothing = RestartNoTeardown()
      let before = registry.revision
      guard
        registry.stage(
          UnsafeBufferPointer(devices), replaced: UnsafeBufferPointer(start: nil, count: 0),
          reason: .orderly), registry.commit(&nothing),
        case .added(let added)? = registry.event(at: 0), registry.event(at: 1) == nil,
        context.expect(
          registry.revision != before && added.device.stable == stable && added.id != lastNode
            && registry.snapshotNode(at: 0) == added,
          "the registry announces the card as a new node with the slot's stable identity")
      else {
        context.fail("the registry did not take the card")
        return false
      }
      lastNode = added.id

      owner &+= 1
      asid &+= 1
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
      guard
        let granted = registry.assign(
          deviceRoot: true, node: added.id, process: owner,
          isolate: { _, _ in fresh.isolate(asid: asid) }),
        context.expect(granted.epoch != lastLeaseEpoch, "the card's slot lease has a new epoch"),
        let rings = IoRingMapping(initializing: memory, count: 64, stride: 64),
        let kernelRings = RestartKernelRings(rings),
        let started = RestartDriver.start(disk: fresh, rings: rings)
      else {
        context.fail("no driver could take the card")
        return false
      }
      lastLeaseEpoch = granted.epoch
      guard
        context.expect(
          started.capacity >= UInt64(restartChunks) &* restartChunkSectors,
          "the disk holds the case's blocks"),
        let limits = BlockLimits(
          capacity: started.capacity, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
          discard: false, zero: false, readOnly: false),
        let blockQueue = PortBlockQueue(
          limits: limits, queueCount: 1, depth: 8,
          slots: restartSlab(restartSlots) { BlockPortSlot() })
      else {
        context.fail("the block queue could not be built")
        return false
      }
      queue.initialize(to: blockQueue)
      guard let attached = paths.pointee.attachBlock(group: hotPlugGroup, name: hotPlugPathName)
      else {
        context.fail("the block path could not be attached")
        return false
      }
      let budget = paths.pointee.budget(of: hotPlugGroup) ?? .other(100)
      guard
        context.expect(
          restarts.pointee.admit(granted, koid: owner, budget: budget, hardware: &hardware)
            == .tracked, "the card's driver is tracked from nothing")
      else { return false }
      started.epoch = queue.pointee.epoch
      blockMachine.attached = true
      disk = fresh
      driver = started
      kernel = kernelRings
      lease = granted
      node = added
      path = attached
      return true
    }

    /// The card has left: the registry drops its node, its group is torn
    /// down, and what the client still had pending ends as removed. Returns
    /// how many operations that was, or nil when the kernel did not get
    /// there.
    func depart(_ context: inout CaseContext, _ reason: Unplug) -> Int? {
      guard let old = disk, let oldLease = lease, let oldNode = node, let oldPath = path else {
        return nil
      }
      let pending = outstanding
      let completedBefore = completed
      let endsBefore = blockMachine.ends
      let before = registry.revision
      blockMachine.attached = false
      var teardown = RestartTeardown(
        restarts: restarts, inner: HotPlugFence(disk: old), hardware: hardware, announce: false)
      guard
        registry.stage(
          UnsafeBufferPointer(start: nil, count: 0),
          replaced: UnsafeBufferPointer(start: nil, count: 0), reason: reason)
      else {
        context.fail("the registry refused the snapshot without the card")
        return nil
      }
      let deadline = guestBootNanoseconds() &+ 5_000_000_000
      while !registry.commit(&teardown) {
        if guestBootNanoseconds() > deadline {
          context.fail("the card's group was not torn down")
          return nil
        }
        guestRelax()
      }
      var announced = false, forgotten = false
      var index = 0
      while let event = registry.event(at: index) {
        if case .removed(let id, let why) = event {
          announced = id == oldNode.id && why == reason
          forgotten = restarts.pointee.removed(node: id, hardware: &teardown.hardware)
        }
        index &+= 1
      }
      _ = restarts.pointee.poll(limit: 8, hardware: &teardown.hardware)
      context.expect(
        registry.revision != before && announced && index == 1
          && registry.snapshotNode(at: 0) == nil,
        "the registry announces the node's removal with its reason")
      context.expect(
        !registry.holds(oldLease) && old.isolation == nil && !old.registersMapped,
        "the driver's lease, DMA domain and register mappings are gone")
      context.expect(
        forgotten && restarts.pointee.phase(of: hotPlugGroup) == nil
          && paths.pointee.phase(of: oldPath) == .ended && blockMachine.ends == endsBefore &+ 1,
        "the device's data path ended and no replacement is awaited")

      // What was pending has its final status; the client reads it.
      for index in 0..<restartSlots where operations[index].id != 0 {
        if !queue.pointee.release(
          id: operations[index].id, at: guestBootNanoseconds(), ports: &ports,
          retireBuffers: { _ in true })
        {
          releaseFailures &+= 1
        }
      }
      let removed = collect()
      context.expect(
        removed == pending && outstanding == 0 && completed == completedBefore &+ pending,
        "every operation pending at the removal completed with an error, exactly once")
      let refusedBefore = refusedSubmits
      context.expect(
        !submit(chunk: 0, write: false) && refusedSubmits == refusedBefore &+ 1,
        "the departed device's queue takes no new operation")
      refusedSubmits = refusedBefore
      context.expect(paths.pointee.detach(oldPath), "the ended path is detached")
      queue.deinitialize(count: 1)
      disk = nil
      driver = nil
      kernel = nil
      lease = nil
      node = nil
      path = nil
      return removed
    }
    /// The driver stops in order: nothing outstanding, the device at rest.
    func stopDriver() -> Bool {
      guard drain(), let old = disk else { return false }
      guestRegisterWrite8(old.register(old.windows.common, 20), 0)
      old.setCommand(0x400)
      return true
    }
    func faults() -> Int {
      var count = 0
      while count < 1024 {
        if case .empty = translation.event() { return count }
        count &+= 1
      }
      return count
    }

    // 1. A card arrives in the empty slot and serves.
    guard plug(&context) else { return }
    guard context.expect(load(48), "the hot-plugged card serves the client") else { return }

    // 2. The attention button asks for it; it serves until the request
    //    stands, its driver stops in order, and the slot lets it go.
    let pressed = guestBootNanoseconds()
    let servedBefore = completed
    ask(2)
    guard
      waitFor(.removalRequested, seconds: 60, {
        while outstanding < 8, offer() {}
        turn()
      })
    else {
      context.capture.note("unexpected-slot-event", unexpected)
      return context.fail("the button's removal request did not arrive")
    }
    context.capture.note("removal-request-nanoseconds", guestBootNanoseconds() &- pressed)
    context.expect(
      completed > servedBefore, "the card goes on serving until the removal request stands")
    guard context.expect(stopDriver(), "the driver finished its work and stopped the device")
    else { return }
    guard context.expect(slot.release(), "the slot releases a card whose driver stopped"),
      waitFor(.removed(.orderly), seconds: 10, {})
    else {
      context.capture.note("unexpected-slot-event", unexpected)
      return context.fail("the slot did not report the orderly removal")
    }
    context.expect(guestRegisterRead32(function) == .max, "the released card no longer answers")
    guard let none = depart(&context, .orderly) else { return }
    context.expect(none == 0 && errors == 0, "an orderly removal fails no operation")
    guard context.expect(settle(), "the slot rests empty after the orderly removal") else {
      return
    }

    // 3. The card comes back: a new node, the same identity, the same data.
    guard plug(&context) else { return }
    guard context.expect(readBack(), "the returned card serves the client") else { return }
    context.expect(
      wrongData == 0 && errors == 0, "the returned card holds what was written before it left")
    guard context.expect(load(48), "the returned card takes the load") else { return }

    // 4. It is torn out with the client at depth: some operations wait in
    //    the block layer, some are in the device, some are finished and not
    //    yet reported.
    while outstanding < restartSlots, offer() {}
    publish()
    if let driver, driver.pump(limit: 6) > 0 { driver.kick() }
    let depth = outstanding
    let control = port.address &+ UInt64(facts.express) &+ 0x18
    let torn = guestBootNanoseconds()
    guestRegisterWrite16(control, guestRegisterRead16(control) | 0x0700)
    guard
      context.expect(
        guestRegisterRead32(function) == .max, "the card is gone from the bus without a request")
    else { return }
    guard waitFor(.removed(.surprise), seconds: 10, {}) else {
      context.capture.note("unexpected-slot-event", unexpected)
      return context.fail("the slot did not report the surprise removal")
    }
    let noticed = guestBootNanoseconds() &- torn
    context.expect(depth >= 8, "the removal struck with operations outstanding at depth")
    guard let lost = depart(&context, .surprise) else { return }
    context.capture.note("surprise-notice-nanoseconds", noticed)
    context.capture.note("surprise-teardown-nanoseconds", guestBootNanoseconds() &- torn &- noticed)
    context.expect(lost >= 8, "the operations the removal cut off ended as removed")
    guard context.expect(settle(), "the slot rests empty after the surprise removal") else {
      return
    }

    // 5. The slot takes a card again, and what was acknowledged before the
    //    removal is on the disk.
    guard plug(&context) else { return }
    guard context.expect(readBack(), "the card after the surprise serves the client") else {
      return
    }
    context.expect(
      wrongData == 0, "every acknowledged write survived the surprise removal")
    guard context.expect(load(32), "the card after the surprise takes the load") else { return }

    // 6. Software ejects it: the same orderly path without the button.
    guard context.expect(slot.eject(), "software may ask a running card out"),
      context.expect(stopDriver(), "the driver stopped for the eject"),
      context.expect(slot.release(), "the slot releases the ejected card"),
      waitFor(.removed(.orderly), seconds: 10, {})
    else {
      context.capture.note("unexpected-slot-event", unexpected)
      return context.fail("the slot did not report the eject")
    }
    guard let last = depart(&context, .orderly) else { return }
    context.expect(last == 0, "the eject fails no operation")
    context.expect(settle(), "the slot rests empty after the eject")

    context.expect(errors == 0, "no operation failed while a card was in the slot")
    context.expect(
      shortResults == 0 && unknown == 0 && staleAccepted == 0 && releaseFailures == 0
        && refusedSubmits == 0 && blockMachine.foreign == 0,
      "the block layer lost track of nothing")
    context.expect(faults() == 0, "no card reached outside its domain")
    context.expect(
      blockMachine.reports.isEmpty && blockMachine.resumes == 0,
      "no removal was taken for a driver restart")
    context.capture.row("arrivals", 3)
    context.capture.row("orderly-removals", 2)
    context.capture.row("surprise-removals", 1)
    context.capture.row("operations", UInt64(completed))
    context.capture.note("removed-operations", UInt64(lost))
    context.capture.note("uncertain-writes", UInt64(uncertainChunks))
  context.completeBehavior()
  }

  func deviceHotPlugCases() -> [GuestCase] {
    [GuestCase("device.hotplug-removal") { context in
      measuredCaseBehavior(
        &context, rowKind: "device-behavior", health: "tarwin-device-health",
        behavior: "hotplug-and-surprise-removal", hotPlugAndRemoval)
    }]
  }

#else

  import GuestSuite

  func deviceHotPlugCases() -> [GuestCase] { [] }

#endif
