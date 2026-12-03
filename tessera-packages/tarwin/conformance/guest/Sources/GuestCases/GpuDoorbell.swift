import GuestSuite
import KCore
import TarwinDevice
import TarwinGPU
import TarwinHV
import TarwinObject
import TvGpuGuest

#if arch(arm64)
  import TarwinArchAarch64
#elseif arch(riscv64)
  import TarwinArchRv64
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
// aarch64 and rv64 have a case. On aarch64 the image boots at EL2 and the
// world is a kernel at EL1 and a client at EL0 under a stage-2 translation;
// the device model's refusal reaches the kernel as a synchronous external
// abort. On rv64 the image is in HS-mode, the world is a kernel in VS-mode
// and a client in VU-mode under a G-stage translation, and the refusal
// reaches the kernel as an access fault; the hart needs the hypervisor
// extension, which the machine of the plan turns on (check-gpu-guest.sh).
// On the x64 machine the image has nothing it can put beneath itself, so
// the key gets no frame there.
//
// Each architecture supplies the same names below: the world's entry and
// registers, the client's tables, the hosting machine's exits and the leaves
// its port makes. The case itself is written once, after them.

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
      guard let memory = allocateZeroed(bytes) else { return nil }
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

  extension Probe {
    static func unmapped(_ address: UInt64) -> Probe {
      .dataAbort(status: 0x07, address: address, store: true)
    }
    static func refusedStore(_ address: UInt64) -> Probe {
      .dataAbort(status: 0x10, address: address, store: true)
    }
    static func refusedLoad(_ address: UInt64) -> Probe {
      .dataAbort(status: 0x10, address: address, store: false)
    }
    static func notExecutable(_ address: UInt64) -> Probe {
      .fetchAbort(status: 0x0f, address: address)
    }
    static func refusedFetch(_ address: UInt64) -> Probe {
      .fetchAbort(status: 0x10, address: address)
    }
  }

  private typealias WorldStageTwo = ArmStageTwo
  private func worldPresent() -> Bool { true }
  private func worldStageTwo(_ arena: UnsafeMutableBufferPointer<UInt64>) -> ArmStageTwo? {
    unsafe ArmStageTwo(arena: arena, physicalBase: UInt64(UInt(bitPattern: arena.baseAddress)))
  }
  private func kernelCodeLeaf(_ page: UInt64) -> UInt64 {
    page | 3 | 0x80 | 0x300 | 0x400 | (1 << 54)
  }
  private func clientCodeLeaf(_ page: UInt64) -> UInt64 {
    armUserPage(page, write: false, execute: true, lpa2: false)
  }
  /// The leaf the port makes for a user mapping of device memory.
  private func deviceLeaf(_ physical: UInt64, execute: Bool) -> UInt64 {
    armUserPageCached(
      physical, write: !execute, execute: execute, lpa2: false, cachePolicy: .device)
  }
  private func deviceLeafFacts(_ leaf: UInt64) -> DoorbellTranslationFacts {
    DoorbellTranslationFacts(
      writeWithoutRead: false,
      uncached: armUserLeafMatchesCachePolicy(leaf, cachePolicy: .device),
      neverExecutable: leaf & (3 << 53) == 3 << 53)
  }
  /// Turn the world's translations on; the answer is what `worldLeave` needs.
  private func worldInstall(stageTwoRoot: UInt64, tablesRoot: UInt64, kernelPage: UInt64) -> UInt64 {
    let control: [UInt64] = [
      stageTwoRoot | (1 << 48), ArmStageTwo.vtcr, 0x8000_0001, tablesRoot,
      28 | (3 << 12) | (2 << 14) | (1 << 23) | (2 << 32), armCacheMair, 0x30d0_0801, kernelPage,
    ]
    return control.withUnsafeBufferPointer { worldConfigure($0.baseAddress!) }
  }
  private func worldLeave(_ token: UInt64) { worldRestore(token, 0x30d0_0800) }
#elseif arch(riscv64)
  @_silgen_name("guest_world_enter")
  private func worldEnter(_ registers: UnsafeMutablePointer<UInt64>)
  @_silgen_name("guest_world_present") private func worldHypervisor() -> UInt64
  @_silgen_name("guest_world_configure")
  private func worldConfigure(_ words: UnsafePointer<UInt64>) -> UInt64
  @_silgen_name("guest_world_restore") private func worldRestore(_ enables: UInt64)
  @_silgen_name("guest_world_invalidate") private func worldInvalidate()
  @_silgen_name("guest_world_kernel_exception")
  private func worldKernelException(_ words: UnsafeMutablePointer<UInt64>)
  @_silgen_name("guest_world_deliver")
  private func worldDeliver(_ cause: UInt64, _ value: UInt64, _ pc: UInt64, _ level: UInt64)
  @_silgen_name("guest_world_kernel_page") private func worldKernelPage() -> UInt64
  @_silgen_name("guest_world_client_page") private func worldClientPage() -> UInt64

  private let pageBytes: UInt64 = 4096
  /// Where the device's doorbell page is in the world's physical address
  /// space, and where the kernel maps it in the client.
  private let doorbellPhysical: UInt64 = 0x3000_0000
  private let doorbellAddress: UInt64 = 0x1_0000_0000
  /// An executable alias of the same page that no kernel would make. It is
  /// here to reach the device model with a fetch.
  private let aliasAddress: UInt64 = 0x1_0200_0000

  /// What the kernel saw a client routine end with.
  private enum Probe: Equatable {
    /// The routine reached its system call, which names it.
    case completed(UInt64)
    /// A trap the kernel took from the client: its cause and its address.
    case fault(cause: UInt64, address: UInt64)
    /// Anything else: the world did something the case has no account of.
    case lost

    // Page faults are the client's own translation refusing; access faults
    // are what the hosting machine delivers when the device refuses.
    static func unmapped(_ address: UInt64) -> Probe { .fault(cause: 15, address: address) }
    static func refusedStore(_ address: UInt64) -> Probe { .fault(cause: 7, address: address) }
    static func refusedLoad(_ address: UInt64) -> Probe { .fault(cause: 5, address: address) }
    static func notExecutable(_ address: UInt64) -> Probe { .fault(cause: 12, address: address) }
    static func refusedFetch(_ address: UInt64) -> Probe { .fault(cause: 1, address: address) }
  }

  /// The client's Sv39 tables: a root and the tables under it.
  private struct ClientTables {
    private static let pages = 10
    let words: UnsafeMutablePointer<UInt64>
    var used = 1

    init?() {
      guard let memory = allocateZeroed(Self.pages * Int(pageBytes)) else { return nil }
      words = memory.assumingMemoryBound(to: UInt64.self)
    }
    var root: UInt64 { UInt64(UInt(bitPattern: words)) }
    var bytes: UInt64 { UInt64(Self.pages) * pageBytes }

    private mutating func slot(_ address: UInt64) -> UnsafeMutablePointer<UInt64>? {
      guard address < 1 << 38, address % pageBytes == 0 else { return nil }
      var table = 0
      for level in [2, 1] {
        let entry = words + table * 512 + Int((address >> (12 + 9 * UInt64(level))) & 511)
        if entry.pointee == 0 {
          guard used < Self.pages else { return nil }
          entry.pointee = (((root + UInt64(used) * pageBytes) >> 12) << 10) | 1
          used += 1
        }
        table = Int(((entry.pointee >> 10) << 12) - root) / Int(pageBytes)
      }
      return words + table * 512 + Int((address >> 12) & 511)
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

  /// The hosting machine: the G-stage translation, the doorbell device model
  /// and the exits of the world it runs.
  private struct Machine: ~Copyable {
    var stageTwo: GuestRadixTables
    var doorbell: TvGpuDoorbellPage
    let kernelVectors: UInt64
    /// Accesses the machine handed to the device model, by kind.
    var stores = 0
    var loads = 0
    var fetches = 0

    /// The scalar load or store the client was executing at `pc`, when it
    /// is one whose address is `address`: its width and whether it stores.
    /// The client's code page is mapped where it lies in the machine, so the
    /// instruction is read in place.
    private func access(pc: UInt64, address: UInt64, registers: UnsafePointer<UInt64>)
      -> (bytes: Int, store: Bool)?
    {
      let page = worldClientPage()
      guard pc % 4 == 0, pc >= page, pc - page <= pageBytes - 4,
        let code = UnsafePointer<UInt32>(bitPattern: UInt(pc))
      else { return nil }
      let instruction = UInt64(code.pointee)
      let store = instruction & 0x7f == 0x23
      guard store || instruction & 0x7f == 0x03 else { return nil }
      let kind = (instruction >> 12) & 7
      guard kind < (store ? 4 : 7) else { return nil }
      let field = store ? ((instruction >> 25) << 5) | ((instruction >> 7) & 31) : instruction >> 20
      let displacement = field & 0x800 == 0 ? field : field | ~UInt64(0xfff)
      let base = Int((instruction >> 15) & 31)
      guard (base == 0 ? 0 : registers[base]) &+ displacement == address else { return nil }
      return (1 << Int(kind & 3), store)
    }

    /// Run one client routine from user level until the kernel has an
    /// outcome for it. `value` is what the routine stores, and what a load
    /// would have to overwrite.
    mutating func run(routine: UInt64, address: UInt64, value: inout UInt64) -> Probe {
      let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: 40)
      registers.initialize(repeating: 0, count: 40)
      defer { registers.deallocate() }
      registers[10] = address
      registers[11] = value
      registers[32] = worldClientPage() + routine * 16
      // A world that keeps trapping without an outcome is cut off.
      for _ in 0..<64 {
        worldEnter(registers)
        let cause = registers[34]
        let user = registers[33] == 0
        if cause == 10 {
          // The kernel reporting that it took a trap.
          guard !user else { return .lost }
          value = registers[11]
          return kernelOutcome(routine: registers[17])
        }
        // A guest-page fault: the address the world's own translation
        // produced has no G-stage backing.
        let physical = (registers[36] << 2) | (registers[35] & 3)
        guard physical >= doorbellPhysical, physical - doorbellPhysical < pageBytes
        else { return .lost }
        var deliver: UInt64 = 0
        if cause == 21 || cause == 23 {
          guard
            let access = access(pc: registers[32], address: registers[35], registers: registers),
            access.store == (cause == 23)
          else { return .lost }
          if access.store { stores += 1 } else { loads += 1 }
          let outcome = doorbell.access(
            access.store ? .store : .load, offset: physical - doorbellPhysical,
            bytes: access.bytes)
          if outcome == .edge {
            registers[32] += 4
            continue
          }
          // An access fault on the access, to the kernel.
          deliver = access.store ? 7 : 5
        } else if cause == 20 {
          fetches += 1
          guard doorbell.access(.fetch, offset: physical - doorbellPhysical, bytes: 4) != .edge
          else { return .lost }
          deliver = 1
        } else {
          return .lost
        }
        worldDeliver(deliver, registers[35], registers[32], user ? 0 : 1)
        registers[32] = kernelVectors
        registers[33] = 1
      }
      return .lost
    }

    private func kernelOutcome(routine: UInt64) -> Probe {
      let words = UnsafeMutablePointer<UInt64>.allocate(capacity: 4)
      defer { words.deallocate() }
      worldKernelException(words)
      // Only a trap from the client is an outcome.
      guard words[3] & 0x100 == 0 else { return .lost }
      switch words[0] {
      case 8: return .completed(routine)
      case 1, 5, 7, 12, 13, 15: return .fault(cause: words[0], address: words[1])
      default: return .lost
      }
    }
  }

  private typealias WorldStageTwo = GuestRadixTables
  private func worldPresent() -> Bool { worldHypervisor() != 0 }
  private func worldStageTwo(_ arena: UnsafeMutableBufferPointer<UInt64>) -> GuestRadixTables? {
    unsafe GuestRadixTables(
      format: .sv48x4, arena: arena, physicalBase: UInt64(UInt(bitPattern: arena.baseAddress)))
  }
  private func kernelCodeLeaf(_ page: UInt64) -> UInt64 {
    rvKernelPage(page, write: false, execute: true)
  }
  // The world's kernel publishes its leaves with the accessed and dirty bits
  // set: it accounts no first access in this case.
  private func clientCodeLeaf(_ page: UInt64) -> UInt64 {
    rvUserPage(page, write: false, execute: true) | 0x40
  }
  /// The leaf the port makes for a user mapping of device memory.
  private func deviceLeaf(_ physical: UInt64, execute: Bool) -> UInt64 {
    let leaf = rvUserPageCached(
      physical, write: !execute, execute: execute, cachePolicy: .device)
    return leaf == 0 ? 0 : leaf | (execute ? 0x40 : 0xc0)
  }
  private func deviceLeafFacts(_ leaf: UInt64) -> DoorbellTranslationFacts {
    // A leaf that admits stores admits loads: W without R is reserved.
    DoorbellTranslationFacts(
      writeWithoutRead: false,
      uncached: rvUserLeafMatchesCachePolicy(leaf, cachePolicy: .device),
      neverExecutable: leaf & 8 == 0)
  }
  /// Turn the world's translations on; the answer is what `worldLeave` needs.
  /// The kernel takes the client's system calls and the page faults of its
  /// own translation itself; everything else comes to the hosting machine.
  private func worldInstall(stageTwoRoot: UInt64, tablesRoot: UInt64, kernelPage: UInt64) -> UInt64 {
    let control: [UInt64] = [
      (9 << 60) | (stageTwoRoot >> 12), (8 << 60) | (tablesRoot >> 12), kernelPage,
      (1 << 8) | (1 << 12) | (1 << 13) | (1 << 15),
    ]
    return control.withUnsafeBufferPointer { worldConfigure($0.baseAddress!) }
  }
  private func worldLeave(_ token: UInt64) { worldRestore(token) }
#endif

#if arch(arm64) || arch(riscv64)
  /// Zeroed memory at the alignment the largest table root of either
  /// architecture needs.
  private func allocateZeroed(_ bytes: Int) -> UnsafeMutableRawPointer? {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16384)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return memory.baseAddress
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
    guard context.expect(worldPresent(), "the processor can host a world beneath the image"),
      let arena = allocateZeroed(arenaWords * 8),
      var tables = ClientTables(),
      let capabilities = TvGpuParavirtualCapabilities(
        device: 55, slotEpoch: 1, features: TvGpuParavirtualFeature.validMask,
        maximumCommandCapacity: 64, maximumReceiptCapacity: 64),
      let negotiation = TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 7, context: 9, profileVersion: 1,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64),
      let model = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes),
      var stageTwo = worldStageTwo(
        UnsafeMutableBufferPointer(
          start: arena.assumingMemoryBound(to: UInt64.self), count: arenaWords))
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
        "the hosting machine maps the world's memory beneath it"),
      context.expect(
        stageTwo.leaf(doorbellPhysical) == nil, "the doorbell page has no backing beneath the world")
    else { return }
    var machine = Machine(stageTwo: stageTwo, doorbell: model, kernelVectors: kernelPage)

    // The kernel: its own vector page, the client's code, and the registry
    // state of one driver slot with one designated doorbell page.
    guard
      context.expect(
        tables.set(kernelPage, kernelCodeLeaf(kernelPage))
          && tables.set(clientPage, clientCodeLeaf(clientPage)),
        "the kernel builds the client's address space")
    else { return }
    let hostControl = worldInstall(
      stageTwoRoot: machine.stageTwo.rootPA, tablesRoot: tables.root, kernelPage: kernelPage)
    defer { worldLeave(hostControl) }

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
      let processName = name(handles.install(process, rights: 0)),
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
    let leaf = deviceLeaf(doorbellPhysical, execute: false)
    let facts = deviceLeafFacts(leaf)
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
        == .unmapped(doorbellAddress)
        && machine.stores == 0,
      "without a grant the client's store faults in its own translation and reaches no device")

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
        == .refusedLoad(doorbellAddress)
        && machine.loads == 1,
      "a load reaches the device model and comes back to the kernel as a fault")
    context.expect(
      value == 0x5eed && !machine.doorbell.takeEdge(),
      "the load returned no data and raised no edge")

    // The mapping cannot be executed, and a fetch that did reach the page
    // through a leaf no kernel makes is faulted by the device model.
    context.expect(
      machine.run(routine: 4, address: doorbellAddress, value: &value)
        == .notExecutable(doorbellAddress)
        && machine.fetches == 0,
      "executing the mapping faults in the client's own translation")
    let alias = deviceLeaf(doorbellPhysical, execute: true)
    context.expect(tables.set(aliasAddress, alias), "an executable alias is forced for the test")
    worldInvalidate()
    context.expect(
      machine.run(routine: 4, address: aliasAddress, value: &value)
        == .refusedFetch(aliasAddress)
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
        == .unmapped(doorbellAddress)
        && machine.stores == before,
      "after revocation the client's store faults in its own translation and reaches no device")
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
        == .refusedStore(doorbellAddress + 8)
        && !machine.doorbell.isOpen,
      "a store beside the notification bytes faults and closes the page")
    context.expect(
      machine.run(routine: 0, address: doorbellAddress, value: &value)
        == .refusedStore(doorbellAddress)
        && !machine.doorbell.takeEdge(),
      "a closed page takes no further notification")
    guard let third = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes)
    else { return context.fail("a third page could not be built") }
    machine.doorbell = third
    context.expect(
      machine.run(routine: 3, address: doorbellAddress, value: &value)
        == .refusedStore(doorbellAddress)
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
