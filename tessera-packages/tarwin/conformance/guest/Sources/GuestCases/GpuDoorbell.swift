import GuestSuite
import KCore
import TarwinDevice
import TarwinGPU
import TarwinHV
import TarwinObject
import TvGpuGuest

#if arch(arm64)
  import TarwinArchAarch64
#endif

// `gpu.doorbell-revocation` (Tarwin.md sections 22.3 and 34.1): a write-only,
// uncached, never-executable doorbell page in a client's page tables, and its
// going away with the driver's slot.
//
// A page can be write-only only over a device model that receives every
// access and faults loads and fetches (decisions GP-044, GP-045). The image
// is therefore three parties here. It stays the hosting machine at the
// highest level it boots in, with a stage-2 translation that leaves the
// doorbell page unbacked and hands each access to the paravirtual GPU's
// doorbell model. Under it run a kernel, whose page tables are the client's
// address space, and a client at user level that touches the page. The
// kernel's exceptions are read from the kernel's own exception registers.
//
// Only aarch64 has a case: the image boots there at EL2. On the x64 and rv64
// machines it boots at the kernel's level with nothing it can put beneath
// itself, so the key gets no frame on them.

#if arch(arm64)
  @_silgen_name("guest_world_enter")
  private func worldEnter(_ registers: UnsafeMutablePointer<UInt64>)
  @_silgen_name("guest_world_configure")
  private func worldConfigure(_ words: UnsafePointer<UInt64>) -> UInt64
  @_silgen_name("guest_world_restore")
  private func worldRestore(_ control: UInt64, _ kernelControl: UInt64)
  @_silgen_name("guest_world_invalidate") private func worldInvalidate()
  @_silgen_name("guest_world_kernel_exception")
  private func worldKernelException(_ words: UnsafeMutablePointer<UInt64>)
  @_silgen_name("guest_world_deliver")
  private func worldDeliver(_ syndrome: UInt64, _ address: UInt64, _ pc: UInt64, _ state: UInt64)
  @_silgen_name("guest_world_kernel_page") private func worldKernelPage() -> UInt64
  @_silgen_name("guest_world_client_page") private func worldClientPage() -> UInt64

  private let pageBytes: UInt64 = 16384
  /// Where the device's doorbell page is in the machine's physical address
  /// space, and where the kernel maps it in the client.
  private let doorbellPhysical: UInt64 = 0x3000_0000
  private let doorbellAddress: UInt64 = 0x1_0000_0000
  /// An executable alias of the same page that no kernel would make. It is
  /// here to reach the device model with a fetch.
  private let aliasAddress: UInt64 = 0x1_0200_0000

  /// What the kernel saw a client routine end with.
  private enum Probe: Equatable {
    /// The routine reached its system call.
    case completed(UInt64)
    /// A data abort: fault status code, the address, whether it was a store.
    case dataAbort(status: UInt64, address: UInt64, store: Bool)
    case fetchAbort(status: UInt64, address: UInt64)
    /// Anything else: the world did something the case has no account of.
    case lost
  }

  /// The client's stage-1 tables at the 16 KiB granule with a 36-bit address
  /// space: one level-2 table and level-3 tables under it.
  private struct ClientTables {
    let words: UnsafeMutablePointer<UInt64>
    var used = 1

    init?() {
      let bytes = 6 * Int(pageBytes)
      guard let memory = UnsafeMutableRawPointer.allocateZeroed(bytes) else { return nil }
      words = memory.assumingMemoryBound(to: UInt64.self)
    }
    var root: UInt64 { UInt64(UInt(bitPattern: words)) }
    var bytes: UInt64 { 6 * pageBytes }

    private mutating func slot(_ address: UInt64) -> UnsafeMutablePointer<UInt64>? {
      guard address < 1 << 36, address % pageBytes == 0 else { return nil }
      let top = Int(address >> 25)
      if words[top] == 0 {
        guard used < 6 else { return nil }
        words[top] = (root + UInt64(used) * pageBytes) | 3
        used += 1
      }
      let table = Int((words[top] & ~UInt64(0x3fff)) - root) / 8
      return words + table + Int((address >> 14) & 2047)
    }
    mutating func set(_ address: UInt64, _ leaf: UInt64) -> Bool {
      guard leaf != 0, let entry = slot(address) else { return false }
      entry.pointee = leaf
      return true
    }
    mutating func clear(_ address: UInt64) -> Bool {
      guard let entry = slot(address), entry.pointee != 0 else { return false }
      entry.pointee = 0
      return true
    }
    mutating func leaf(_ address: UInt64) -> UInt64 { slot(address)?.pointee ?? 0 }
  }

  extension UnsafeMutableRawPointer {
    fileprivate static func allocateZeroed(_ bytes: Int) -> UnsafeMutableRawPointer? {
      let memory = UnsafeMutableRawBufferPointer.allocate(
        byteCount: bytes, alignment: Int(pageBytes))
      memory.initializeMemory(as: UInt8.self, repeating: 0)
      return memory.baseAddress
    }
  }

  /// The hosting machine: the stage-2 translation, the doorbell device model
  /// and the exits of the world it runs.
  private struct Machine: ~Copyable {
    var stageTwo: ArmStageTwo
    var doorbell: TvGpuDoorbellPage
    let kernelVectors: UInt64
    /// Accesses the machine handed to the device model, by kind.
    var stores = 0
    var loads = 0
    var fetches = 0

    /// Run one client routine from user level until the kernel has an
    /// outcome for it. `value` is what the routine stores, and what a load
    /// would have to overwrite.
    mutating func run(routine: UInt64, address: UInt64, value: inout UInt64) -> Probe {
      let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: 39)
      registers.initialize(repeating: 0, count: 39)
      defer { registers.deallocate() }
      registers[0] = address
      registers[1] = value
      registers[32] = worldClientPage() + routine * 16
      registers[33] = 0x3c0  // EL0, interrupts masked
      // A world that keeps trapping without an outcome is cut off.
      for _ in 0..<64 {
        worldEnter(registers)
        guard registers[38] == 8 else { return .lost }  // synchronous, from below
        let syndrome = registers[34]
        let kind = (syndrome >> 26) & 63
        let user = registers[33] & 15 == 0
        if kind == 0x16 {
          // The kernel reporting the vector it took.
          guard syndrome & 0xffff == 8 else { return .lost }
          value = registers[1]
          return kernelOutcome()
        }
        let physical = ((registers[36] & 0xff_ffff_fff0) << 8) | (registers[35] & 0xfff)
        let inPage = physical >= doorbellPhysical && physical - doorbellPhysical < pageBytes
        var deliver: UInt64 = 0
        if kind == 0x24 || kind == 0x25 {
          guard
            let access = ArmMMIOAccess(
              esr: syndrome, far: registers[35], hpfar: registers[36],
              registered: { at, _ in at >= doorbellPhysical && at - doorbellPhysical < pageBytes })
          else { return .lost }
          if access.write { stores += 1 } else { loads += 1 }
          let outcome = doorbell.access(
            access.write ? .store : .load, offset: access.address - doorbellPhysical,
            bytes: Int(access.width))
          if outcome == .edge {
            registers[32] += 4
            continue
          }
          // A synchronous external abort on the access, to the kernel.
          deliver = ((user ? 0x24 : 0x25) << 26) | (1 << 25) | 0x10 | (access.write ? 0x40 : 0)
        } else if (kind == 0x20 || kind == 0x21) && inPage {
          fetches += 1
          guard doorbell.access(.fetch, offset: physical - doorbellPhysical, bytes: 4) != .edge
          else { return .lost }
          deliver = ((user ? 0x20 : 0x21) << 26) | (1 << 25) | 0x10
        } else {
          return .lost
        }
        worldDeliver(deliver, registers[35], registers[32], registers[33])
        registers[32] = kernelVectors + (user ? 0x400 : 0x200)
        registers[33] = 0x3c5  // the kernel's level, interrupts masked
      }
      return .lost
    }

    private func kernelOutcome() -> Probe {
      let words = UnsafeMutablePointer<UInt64>.allocate(capacity: 4)
      defer { words.deallocate() }
      worldKernelException(words)
      let syndrome = words[0]
      switch (syndrome >> 26) & 63 {
      case 0x15: return .completed(syndrome & 0xffff)
      case 0x24:
        return .dataAbort(status: syndrome & 0x3f, address: words[1], store: syndrome & 0x40 != 0)
      case 0x20: return .fetchAbort(status: syndrome & 0x3f, address: words[1])
      default: return .lost
      }
    }
  }

  private func header(_ ids: borrowing KoidSource, _ kind: UInt32)
    -> UnsafeMutablePointer<ObjectHeader>?
  {
    guard let value = ObjectHeader(source: ids, ownerJob: 1, kind: kind, maximumRights: 0x3ff)
    else { return nil }
    let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    pointer.initialize(to: value)
    return pointer
  }

  private func name(_ result: HandleMutation) -> UInt64? {
    if case .installed(let name) = result { return name }
    return nil
  }

  private func doorbellRevocation(_ context: inout CaseContext) {
    // The hosting machine.
    let arenaWords = 8 * 2048
    guard let arena = UnsafeMutableRawPointer.allocateZeroed(arenaWords * 8),
      var tables = ClientTables(),
      let capabilities = TvGpuParavirtualCapabilities(
        device: 55, slotEpoch: 1, features: TvGpuParavirtualFeature.validMask,
        maximumCommandCapacity: 64, maximumReceiptCapacity: 64),
      let negotiation = TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 7, context: 9, profileVersion: 1,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64),
      let model = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
      var stageTwo = unsafe ArmStageTwo(
        arena: UnsafeMutableBufferPointer(
          start: arena.assumingMemoryBound(to: UInt64.self), count: arenaWords),
        physicalBase: UInt64(UInt(bitPattern: arena)))
    else { return context.fail("the hosting machine could not be built") }
    let kernelPage = worldKernelPage()
    let clientPage = worldClientPage()
    // The world's memory is the kernel's vector page, the client's code page
    // and the client's page tables. The doorbell page has no backing.
    guard
      context.expect(
        stageTwo.install(ipa: kernelPage, bytes: pageBytes, pinnedPA: kernelPage, permissions: 5)
          && stageTwo.install(
            ipa: clientPage, bytes: pageBytes, pinnedPA: clientPage, permissions: 5)
          && stageTwo.install(
            ipa: tables.root, bytes: tables.bytes, pinnedPA: tables.root, permissions: 3),
        "the hosting machine maps the world's memory at stage 2"),
      context.expect(
        stageTwo.leaf(doorbellPhysical) == nil, "the doorbell page has no stage-2 backing")
    else { return }
    var machine = Machine(stageTwo: stageTwo, doorbell: model, kernelVectors: kernelPage)

    // The kernel: its own vector page, the client's code, and the registry
    // state of one driver slot with one designated doorbell page.
    let kernelLeaf: UInt64 = kernelPage | 3 | 0x80 | 0x300 | 0x400 | (1 << 54)
    guard
      context.expect(
        tables.set(kernelPage, kernelLeaf)
          && tables.set(
            clientPage, armUserPage(clientPage, write: false, execute: true, lpa2: false)),
        "the kernel builds the client's address space")
    else { return }
    let control: [UInt64] = [
      machine.stageTwo.rootPA | (1 << 48), ArmStageTwo.vtcr, 0x8000_0001, tables.root,
      28 | (3 << 12) | (2 << 14) | (1 << 23) | (2 << 32), armCacheMair, 0x30d0_0801, kernelPage,
    ]
    let hostControl = control.withUnsafeBufferPointer { worldConfigure($0.baseAddress!) }
    defer { worldRestore(hostControl, 0x30d0_0800) }

    let ids = KoidSource()
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let pages = UnsafeMutableBufferPointer<DoorbellPage>.allocate(capacity: 1)
    let offsets = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    pages.initialize(repeating: DoorbellPage(offset: 0))
    offsets.initialize(repeating: 0)
    defer {
      cells.deinitialize()
      cells.deallocate()
      pages.deallocate()
      offsets.deallocate()
    }
    var slot = DeviceSlotState(group: 3)
    guard let range = header(ids, TarwinKind.mmioRange),
      let process = header(ids, TarwinKind.process), let driver = header(ids, TarwinKind.process),
      var handles = HandleTable(storage: cells, salt: 5),
      let rangeName = name(
        handles.install(range, rights: TarwinRights.map | TarwinRights.manage)),
      let processName = name(handles.install(process, rights: TarwinRights.manage)),
      slot.assign(true, driver.pointee.koid, { _, _ in true }),
      var mappings = DoorbellMappings(
        range: range, slot: slot,
        aperture: DeviceRange(base: doorbellPhysical, length: pageBytes),
        pageBytes: pageBytes, pages: pages),
      let designated = DoorbellPageSet(
        storage: UnsafeBufferPointer(offsets), apertureBytes: pageBytes, pageBytes: pageBytes)
    else { return context.fail("the driver's slot could not be built") }
    var retired = 0
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired &+= 1 }

    // The leaf the architecture port makes for a user mapping of device
    // memory that is writable and not executable, and what that leaf alone
    // enforces: this translation has no store-only user leaf.
    let leaf = armUserPageCached(
      doorbellPhysical, write: true, execute: false, lpa2: false, cachePolicy: .device)
    let facts = DoorbellTranslationFacts(
      writeWithoutRead: false,
      uncached: armUserLeafMatchesCachePolicy(leaf, cachePolicy: .device),
      neverExecutable: leaf & (3 << 53) == 3 << 53)
    context.expect(
      leaf != 0 && facts == .nativeStageOne,
      "the port's device leaf is uncached and never executable, and admits loads")
    let grant = DoorbellGrant(process: process.pointee.koid, page: 0, slotEpoch: slot.epoch)
    var hookRuns = 0
    func request(_ backing: DoorbellBacking) -> Bool {
      grantDoorbell(
        designated, grant, slot.epoch,
        enforcement: DoorbellEnforcement.decide(translation: facts, backing: backing)
      ) { _, page, _, _ in
        hookRuns += 1
        return mappings.grant(
          rangeName: rangeName, processName: processName, offset: page, slot: slot,
          callerProcess: driver.pointee.koid, caller: handles.reader,
          installWriteOnlyUcNx: { mapping, _ in
            guard mapping.physical == doorbellPhysical, mapping.bytes == pageBytes,
              tables.set(doorbellAddress, leaf)
            else { return .unchanged }
            worldInvalidate()
            return .installed
          }, retire: retire) == .mapped
      }
    }

    // Ordinary device memory behind the page: refused before any mapping.
    var value: UInt64 = 0x5eed
    context.expect(
      !request(.memoryMapped) && hookRuns == 0 && tables.leaf(doorbellAddress) == 0,
      "a page of ordinary device memory is refused and nothing is mapped")
    context.expect(
      machine.run(routine: 0, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x07, address: doorbellAddress, store: true)
        && machine.stores == 0,
      "without a grant the client's store is a translation fault and reaches no device")

    // The paravirtual GPU's page: every access goes to its device model,
    // which faults loads and fetches (the negotiated trapped-doorbell bit).
    let trapped = negotiation.features & TvGpuParavirtualFeature.trappedDoorbell != 0
    context.expect(
      request(.trapped(loadsFault: trapped, fetchesFault: trapped)) && hookRuns == 1,
      "the trapped doorbell page is granted")
    context.expect(
      tables.leaf(doorbellAddress) == leaf, "the client's leaf is the port's device leaf")

    // Stores are edges, and edges coalesce.
    var edges = true
    for _ in 0..<3 {
      edges =
        edges && machine.run(routine: 0, address: doorbellAddress, value: &value) == .completed(0)
    }
    context.expect(
      edges && machine.stores == 3, "the client's notification stores complete in the device")
    context.expect(
      machine.doorbell.takeEdge() && !machine.doorbell.takeEdge(),
      "three stores are one edge for the device")

    // A load faults in the kernel, returns nothing and tells the device
    // nothing.
    value = 0x5eed
    context.expect(
      machine.run(routine: 1, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x10, address: doorbellAddress, store: false)
        && machine.loads == 1,
      "a load reaches the device model and comes back to the kernel as a fault")
    context.expect(
      value == 0x5eed && !machine.doorbell.takeEdge(),
      "the load returned no data and raised no edge")

    // The mapping cannot be executed, and a fetch that did reach the page
    // through a leaf no kernel makes is faulted by the device model.
    context.expect(
      machine.run(routine: 4, address: doorbellAddress, value: &value)
        == .fetchAbort(status: 0x0f, address: doorbellAddress)
        && machine.fetches == 0,
      "executing the mapping is a permission fault in the client's own translation")
    let alias = armUserPageCached(
      doorbellPhysical, write: false, execute: true, lpa2: false, cachePolicy: .device)
    context.expect(tables.set(aliasAddress, alias), "an executable alias is forced for the test")
    worldInvalidate()
    context.expect(
      machine.run(routine: 4, address: aliasAddress, value: &value)
        == .fetchAbort(status: 0x10, address: aliasAddress)
        && machine.fetches == 1 && machine.doorbell.isOpen,
      "a fetch from the page is faulted by the device model")
    context.expect(tables.clear(aliasAddress), "the alias is removed")
    worldInvalidate()

    // A second grant of the same page is refused while the first stands.
    context.expect(
      !request(.trapped(loadsFault: true, fetchesFault: true)) && hookRuns == 2
        && tables.leaf(doorbellAddress) == leaf,
      "the granted page is not granted a second time")

    // The driver's slot goes: the record of the grant unmaps the page and
    // synchronizes translations, and the device stops the page.
    context.expect(
      machine.run(routine: 0, address: doorbellAddress, value: &value) == .completed(0),
      "the mapping still notifies immediately before revocation")
    var unmapped = 0
    let revoked = mappings.revoke(
      group: slot.group, epoch: slot.epoch,
      unmapAndSync: { mapping, client in
        guard client == UnsafePointer(process), mapping.offset == 0,
          tables.clear(doorbellAddress)
        else { return false }
        worldInvalidate()
        unmapped += 1
        return machine.doorbell.stop()
      }, retire: retire)
    context.expect(revoked && unmapped == 1, "revoking the slot unmaps its one granted doorbell")
    let before = machine.stores
    context.expect(
      machine.run(routine: 0, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x07, address: doorbellAddress, store: true)
        && machine.stores == before,
      "after revocation the client's store is a translation fault and reaches no device")
    context.expect(
      !machine.doorbell.takeEdge() && !machine.doorbell.isOpen,
      "the edge stored before revocation is discarded and the page is stopped")
    context.expect(
      !request(.trapped(loadsFault: true, fetchesFault: true))
        && tables.leaf(doorbellAddress) == 0,
      "the revoked slot grants nothing more")

    // A store outside the notification bytes, on a fresh page of the same
    // device: the device faults it and closes the page.
    guard let second = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
      context.expect(tables.set(doorbellAddress, leaf), "the page is mapped for a second lane")
    else { return }
    worldInvalidate()
    machine.doorbell = second
    context.expect(
      machine.run(routine: 2, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x10, address: doorbellAddress + 8, store: true)
        && !machine.doorbell.isOpen,
      "a store beside the notification bytes faults and closes the page")
    context.expect(
      machine.run(routine: 0, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x10, address: doorbellAddress, store: true)
        && !machine.doorbell.takeEdge(),
      "a closed page takes no further notification")
    guard let third = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes)
    else { return context.fail("a third page could not be built") }
    machine.doorbell = third
    context.expect(
      machine.run(routine: 3, address: doorbellAddress, value: &value)
        == .dataAbort(status: 0x10, address: doorbellAddress, store: true)
        && !machine.doorbell.isOpen,
      "a store of the wrong width faults and closes the page")
    context.expect(tables.clear(doorbellAddress), "the second lane's mapping is removed")
    worldInvalidate()

    var stray = false
    handles.drain { _ in stray = true }
    context.expect(!stray && retired == 0, "no object was retired while the driver held handles")
    for object in [range, process, driver] {
      context.expect(object.pointee.release() == .destroy, "the last reference destroys the object")
      object.deinitialize(count: 1)
      object.deallocate()
    }
  }

  public func gpuDoorbellCases() -> [GuestCase] {
    [GuestCase("gpu.doorbell-revocation") { context in doorbellRevocation(&context) }]
  }
#else
  public func gpuDoorbellCases() -> [GuestCase] { [] }
#endif
