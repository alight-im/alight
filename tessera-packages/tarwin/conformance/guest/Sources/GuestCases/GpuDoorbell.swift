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
#elseif arch(x86_64)
  import TarwinArchX64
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
// On aarch64 the image boots at EL2 and the world is a kernel at EL1 and a
// client at EL0 under a stage-2 translation; the device model's refusal
// reaches the kernel as a synchronous external abort. On rv64 the image is
// in HS-mode, the world is a kernel in VS-mode and a client in VU-mode under
// a G-stage translation, and the refusal reaches the kernel as an access
// fault; the hart needs the hypervisor extension. On x64 the image is the
// host of an SVM guest: the world is a kernel at CPL 0 and a client at CPL 3
// under nested page tables, and the refusal reaches the kernel as a
// general-protection exception with error code zero; the processor needs
// SVM with nested paging. The machines of the plan turn both extensions on
// (check-gpu-guest.sh).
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
#elseif arch(x86_64)
  @_silgen_name("guest_world_enter")
  private func worldEnter(
    _ block: UnsafeMutableRawPointer, _ registers: UnsafeMutablePointer<UInt64>,
    _ host: UnsafeMutableRawPointer)
  @_silgen_name("guest_world_present") private func worldPhysicalBits() -> UInt64
  @_silgen_name("guest_world_configure") private func worldConfigure(_ hostSave: UInt64) -> UInt64
  @_silgen_name("guest_world_restore") private func worldRestore(_ extendedFeatures: UInt64)
  @_silgen_name("guest_world_kernel_page") private func worldKernelPage() -> UInt64
  @_silgen_name("guest_world_client_page") private func worldClientPage() -> UInt64

  private let pageBytes: UInt64 = 4096
  /// Where the device's doorbell page is in the machine's physical address
  /// space, and where the kernel maps it in the client.
  private let doorbellPhysical: UInt64 = 0x3000_0000
  private let doorbellAddress: UInt64 = 0x1_0000_0000
  private let aliasAddress: UInt64 = 0x1_0200_0000

  /// The world's control block while a world is installed: the VMCB, then a
  /// page for the image's own state around a run, then the page the
  /// processor saves host state in. Zero when there is none.
  nonisolated(unsafe) private var worldBlock: UInt = 0
  /// The world kernel's descriptor tables, task state and stack.
  nonisolated(unsafe) private var worldKernelData: UInt64 = 0

  /// Fields of the control block the case reads and writes (AMD64
  /// Architecture Programmer's Manual volume 2, appendix B).
  private enum Block {
    static let tlbControl = 0x05c
    static let exitCode = 0x070
    static let exitInfo1 = 0x078
    static let exitInfo2 = 0x080
    static let eventInjection = 0x0a8
    static let cpl = 0x4cb
    static let rip = 0x578
    static let rsp = 0x5d8
    static let rax = 0x5f8
    static let cr2 = 0x640
  }
  /// The world kernel's selectors: its code and stack, then the client's
  /// stack and code, then the task state.
  private enum Selector {
    static let kernelCode: UInt16 = 0x08
    static let clientData: UInt16 = 0x18
    static let clientCode: UInt16 = 0x20
    static let task: UInt16 = 0x28
  }

  /// What the kernel saw a client routine end with.
  private enum Probe: Equatable {
    /// The routine reached its system call, which names it.
    case completed(UInt64)
    /// A page fault the kernel took from the client: the error code and the
    /// address in CR2. This is the client's own translation refusing.
    case pageFault(error: UInt64, address: UInt64)
    /// A general-protection exception with error code zero that the kernel
    /// took from the client, which is what the hosting machine delivers
    /// when the device refuses. The exception carries no address: the
    /// kernel has it from the instruction the client was at (0 a load, 1 a
    /// store), or from the instruction pointer itself when that is not in
    /// the client's code (2, a fetch).
    case protection(kind: UInt8, address: UInt64)
    /// Anything else: the world did something the case has no account of.
    case lost

    // Error code bits: 0 present, 1 a store, 2 from user level, 4 a fetch.
    static func unmapped(_ address: UInt64) -> Probe { .pageFault(error: 6, address: address) }
    static func notExecutable(_ address: UInt64) -> Probe {
      .pageFault(error: 0x15, address: address)
    }
    static func refusedLoad(_ address: UInt64) -> Probe { .protection(kind: 0, address: address) }
    static func refusedStore(_ address: UInt64) -> Probe { .protection(kind: 1, address: address) }
    static func refusedFetch(_ address: UInt64) -> Probe { .protection(kind: 2, address: address) }
  }

  /// The client's four-level tables: a root and the tables under it, and
  /// after them the page of the kernel's own data, which the kernel maps
  /// for itself when the tables are made.
  private struct ClientTables {
    private static let pages = 16
    /// Where the kernel's data page is, from the root.
    static var dataOffset: UInt64 { UInt64(pages) * pageBytes }
    let words: UnsafeMutablePointer<UInt64>
    var used = 1

    init?() {
      guard let memory = allocateZeroed((Self.pages + 1) * Int(pageBytes)) else { return nil }
      words = memory.assumingMemoryBound(to: UInt64.self)
      let data = root + Self.dataOffset
      let leaf = x64KernelPageCached(
        data, paBits: UInt8(truncatingIfNeeded: worldPhysicalBits()), write: true, execute: false,
        cachePolicy: .writeBack)
      guard leaf != 0, set(data, leaf | 0x60) else { return nil }
    }
    var root: UInt64 { UInt64(UInt(bitPattern: words)) }
    var bytes: UInt64 { UInt64(Self.pages + 1) * pageBytes }

    private mutating func slot(_ address: UInt64) -> UnsafeMutablePointer<UInt64>? {
      guard address < 1 << 47, address % pageBytes == 0 else { return nil }
      var table = 0
      for level in [3, 2, 1] {
        let entry = words + table * 512 + Int((address >> (12 + 9 * UInt64(level))) & 511)
        if entry.pointee == 0 {
          guard used < Self.pages else { return nil }
          // Present, writable, user and already accessed: the leaf decides.
          entry.pointee = (root + UInt64(used) * pageBytes) | 0x27
          used += 1
        }
        table = Int((entry.pointee & 0x000f_ffff_ffff_f000) - root) / Int(pageBytes)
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

  /// The scalar load or store at `pc` in the client's code: its address, its
  /// width, whether it stores and how long the instruction is. The client's
  /// code page is mapped where it lies in the machine, so the instruction is
  /// read in place. `registers` is in the processor's register order.
  private func clientAccess(pc: UInt64, registers: UnsafePointer<UInt64>)
    -> (address: UInt64, bytes: Int, store: Bool, length: UInt64)?
  {
    let page = worldClientPage()
    guard pc >= page, pc - page <= pageBytes - 8,
      let code = UnsafePointer<UInt8>(bitPattern: UInt(pc))
    else { return nil }
    var at = 0
    var prefix: UInt8 = 0
    if code[0] & 0xf0 == 0x40 {
      prefix = code[0]
      at = 1
    }
    // MOV between a register and memory, in either direction, of a byte or
    // of the operand size.
    let operation = code[at]
    guard operation >= 0x88, operation <= 0x8b else { return nil }
    let form = code[at + 1]
    let mode = form >> 6
    // A register operand, an index byte and an address relative to the
    // instruction are forms the client does not use.
    guard mode != 3, form & 7 != 4, !(mode == 0 && form & 7 == 5) else { return nil }
    var displacement: UInt64 = 0
    var length = at + 2
    if mode == 1 {
      displacement = UInt64(bitPattern: Int64(Int8(bitPattern: code[length])))
      length += 1
    } else if mode == 2 {
      var word: UInt32 = 0
      for index in 0..<4 { word |= UInt32(code[length + index]) << UInt32(8 * index) }
      displacement = UInt64(bitPattern: Int64(Int32(bitPattern: word)))
      length += 4
    }
    let base = Int(form & 7) | (prefix & 1 != 0 ? 8 : 0)
    return (
      registers[base] &+ displacement,
      operation & 1 == 0 ? 1 : (prefix & 8 != 0 ? 8 : 4), operation & 2 == 0, UInt64(length)
    )
  }

  /// The hosting machine: the nested translation, the doorbell device model
  /// and the exits of the world it runs.
  private struct Machine: ~Copyable {
    var stageTwo: GuestRadixTables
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
      guard let block = UnsafeMutableRawPointer(bitPattern: worldBlock) else { return .lost }
      let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: 16)
      registers.initialize(repeating: 0, count: 16)
      defer { registers.deallocate() }
      registers[7] = address
      registers[6] = value
      // The client: user-level segments, no stack (it uses none) and
      // interrupts off, at its routine.
      segment(block, 0x410, Selector.clientCode | 3, 0xafb)
      for offset in [0x400, 0x420, 0x430] { segment(block, offset, Selector.clientData | 3, 0xcf3) }
      block.storeBytes(of: 3, toByteOffset: Block.cpl, as: UInt8.self)
      block.storeBytes(of: 2, toByteOffset: 0x570, as: UInt64.self)
      block.storeBytes(of: worldClientPage() + routine * 16, toByteOffset: Block.rip, as: UInt64.self)
      block.storeBytes(of: 0, toByteOffset: Block.rsp, as: UInt64.self)
      block.storeBytes(of: 0, toByteOffset: Block.rax, as: UInt64.self)
      block.storeBytes(of: 0, toByteOffset: Block.cr2, as: UInt64.self)
      // A world that keeps trapping without an outcome is cut off.
      for _ in 0..<64 {
        worldEnter(block, registers, block + Int(pageBytes))
        block.storeBytes(of: 0, toByteOffset: Block.eventInjection, as: UInt64.self)
        block.storeBytes(of: 0, toByteOffset: Block.tlbControl, as: UInt8.self)
        let code = block.load(fromByteOffset: Block.exitCode, as: UInt64.self)
        let user = block.load(fromByteOffset: Block.cpl, as: UInt8.self) == 3
        // An interrupt of the image's own: it was taken on the way out.
        if code == 0x60 { continue }
        if code == 0x81 {
          // The kernel reporting that it took a trap.
          guard !user else { return .lost }
          value = registers[6]
          return kernelOutcome(block, registers)
        }
        // A nested page fault: the address the world's own translation
        // produced has no backing beneath it. Only the client reaches the
        // doorbell page.
        let information = block.load(fromByteOffset: Block.exitInfo1, as: UInt64.self)
        let physical = block.load(fromByteOffset: Block.exitInfo2, as: UInt64.self)
        let pc = block.load(fromByteOffset: Block.rip, as: UInt64.self)
        guard code == 0x400, user, physical & ~(pageBytes - 1) == doorbellPhysical
        else { return .lost }
        if information & 0x10 != 0 {
          fetches += 1
          guard doorbell.access(.fetch, offset: pc % pageBytes, bytes: 1) != .edge
          else { return .lost }
        } else {
          // The processor reports the direction; the width, and that this
          // instruction is the one that faulted, come from the instruction.
          guard let access = clientAccess(pc: pc, registers: registers),
            access.store == (information & 2 != 0),
            tables(block, translate: access.address) == doorbellPhysical
          else { return .lost }
          if access.store { stores += 1 } else { loads += 1 }
          let outcome = doorbell.access(
            access.store ? .store : .load, offset: access.address % pageBytes, bytes: access.bytes)
          if outcome == .edge {
            block.storeBytes(of: pc + access.length, toByteOffset: Block.rip, as: UInt64.self)
            continue
          }
        }
        // The device refused: a general-protection exception with error
        // code zero on the access, taken by the kernel when the world
        // resumes.
        block.storeBytes(
          of: 13 | (3 << 8) | (1 << 11) | (1 << 31), toByteOffset: Block.eventInjection,
          as: UInt64.self)
      }
      return .lost
    }

    private func segment(
      _ block: UnsafeMutableRawPointer, _ offset: Int, _ selector: UInt16, _ attributes: UInt16
    ) {
      block.storeBytes(of: selector, toByteOffset: offset, as: UInt16.self)
      block.storeBytes(of: attributes, toByteOffset: offset + 2, as: UInt16.self)
      block.storeBytes(of: UInt32.max, toByteOffset: offset + 4, as: UInt32.self)
      block.storeBytes(of: 0, toByteOffset: offset + 8, as: UInt64.self)
    }

    /// The page the world's own tables give a client address, read from the
    /// tables where they lie in the machine.
    private func tables(_ block: UnsafeMutableRawPointer, translate address: UInt64) -> UInt64? {
      var table = block.load(fromByteOffset: 0x550, as: UInt64.self)
      for level in [3, 2, 1, 0] {
        guard let words = UnsafePointer<UInt64>(bitPattern: UInt(table)) else { return nil }
        let entry = words[Int((address >> (12 + 9 * UInt64(level))) & 511)]
        guard entry & 1 != 0, level == 0 || entry & 0x80 == 0 else { return nil }
        table = entry & 0x000f_ffff_ffff_f000
      }
      return table
    }

    /// What the kernel took, from what it reported and from its own state:
    /// the frame the processor pushed on the kernel's stack, and CR2.
    private func kernelOutcome(
      _ block: UnsafeMutableRawPointer, _ registers: UnsafePointer<UInt64>
    ) -> Probe {
      let page = worldClientPage()
      let report = block.load(fromByteOffset: Block.rax, as: UInt64.self) & 0xffff_ffff
      if report == 0x100 {
        // The system call left the client's next instruction in RCX.
        guard registers[1] >= page, registers[1] - page < pageBytes else { return .lost }
        return .completed(registers[7])
      }
      // Both exceptions push an error code under the interrupted state.
      let stack = block.load(fromByteOffset: Block.rsp, as: UInt64.self)
      guard report == 13 || report == 14, stack % 8 == 0, stack >= worldKernelData,
        stack - worldKernelData <= pageBytes - 48,
        let frame = UnsafePointer<UInt64>(bitPattern: UInt(stack))
      else { return .lost }
      // Only a trap from the client is an outcome.
      guard frame[2] & 3 == 3 else { return .lost }
      if report == 14 {
        return .pageFault(
          error: frame[0], address: block.load(fromByteOffset: Block.cr2, as: UInt64.self))
      }
      guard frame[0] == 0 else { return .lost }
      guard frame[1] >= page, frame[1] - page < pageBytes else {
        return .protection(kind: 2, address: frame[1])
      }
      guard let access = clientAccess(pc: frame[1], registers: registers) else { return .lost }
      return .protection(kind: access.store ? 1 : 0, address: access.address)
    }
  }

  private typealias WorldStageTwo = GuestRadixTables
  private func worldPresent() -> Bool { worldPhysicalBits() != 0 }
  private func worldStageTwo(_ arena: UnsafeMutableBufferPointer<UInt64>) -> GuestRadixTables? {
    unsafe GuestRadixTables(
      format: .npt, arena: arena, physicalBase: UInt64(UInt(bitPattern: arena.baseAddress)))
  }
  private func physicalBits() -> UInt8 { UInt8(truncatingIfNeeded: worldPhysicalBits()) }
  // The world's kernel publishes its leaves with the accessed bit set, and
  // the dirty bit where they can be written: it accounts no first access in
  // this case.
  private func kernelCodeLeaf(_ page: UInt64) -> UInt64 {
    let leaf = x64KernelPageCached(
      page, paBits: physicalBits(), write: false, execute: true, cachePolicy: .writeBack)
    return leaf == 0 ? 0 : leaf | 0x20
  }
  private func clientCodeLeaf(_ page: UInt64) -> UInt64 {
    let leaf = x64UserPage(page, paBits: physicalBits(), write: false, execute: true)
    return leaf == 0 ? 0 : leaf | 0x20
  }
  /// The leaf the port makes for a user mapping of device memory.
  private func deviceLeaf(_ physical: UInt64, execute: Bool) -> UInt64 {
    let leaf = x64UserPageCached(
      physical, paBits: physicalBits(), write: !execute, execute: execute, cachePolicy: .device)
    return leaf == 0 ? 0 : leaf | (execute ? 0x20 : 0x60)
  }
  private func deviceLeafFacts(_ leaf: UInt64) -> DoorbellTranslationFacts {
    // A leaf that admits stores admits loads: there is no writable page
    // that cannot be read.
    DoorbellTranslationFacts(
      writeWithoutRead: false,
      uncached: x64UserLeafMatchesCachePolicy(leaf, cachePolicy: .device),
      neverExecutable: leaf >> 63 == 1)
  }
  /// The world's translations change between runs only; the next run starts
  /// with none of them cached.
  private func worldInvalidate() {
    UnsafeMutableRawPointer(bitPattern: worldBlock)?.storeBytes(
      of: 1, toByteOffset: Block.tlbControl, as: UInt8.self)
  }
  /// Build the world: the kernel's descriptor tables, task state and stack
  /// in its data page (the page after the client's tables, which the tables
  /// map for the kernel), and the control block that runs it under the
  /// nested translation. The kernel takes the client's system calls and
  /// every exception itself; the answer is what `worldLeave` needs.
  private func worldInstall(stageTwoRoot: UInt64, tablesRoot: UInt64, kernelPage: UInt64) -> UInt64 {
    guard let block = allocateZeroed(3 * Int(pageBytes)) else { return 0 }
    let data = tablesRoot + ClientTables.dataOffset
    guard let memory = UnsafeMutableRawPointer(bitPattern: UInt(data)) else { return 0 }
    let descriptors = memory.assumingMemoryBound(to: UInt64.self)
    let task = data + 0x100
    let gates = data + 0x200
    // Flat 64-bit code and data for the kernel, data and code for the
    // client, then the task state the processor takes the kernel's stack
    // from when the client traps.
    descriptors[1] = 0x00af_9b00_0000_ffff
    descriptors[2] = 0x00cf_9300_0000_ffff
    descriptors[3] = 0x00cf_f300_0000_ffff
    descriptors[4] = 0x00af_fb00_0000_ffff
    descriptors[5] =
      0x67 | ((task & 0xff_ffff) << 16) | (0x89 << 40) | (((task >> 24) & 0xff) << 56)
    descriptors[6] = task >> 32
    memory.storeBytes(of: data + pageBytes, toByteOffset: 0x104, as: UInt64.self)
    memory.storeBytes(of: 0x68, toByteOffset: 0x166, as: UInt16.self)
    for vector in 0..<32 {
      let entry = kernelPage + UInt64(vector) * 16
      let gate = 0x200 + vector * 16
      memory.storeBytes(
        of: (entry & 0xffff) | (UInt64(Selector.kernelCode) << 16) | (0x8e << 40)
          | (((entry >> 16) & 0xffff) << 48),
        toByteOffset: gate, as: UInt64.self)
      memory.storeBytes(of: entry >> 32, toByteOffset: gate + 8, as: UInt64.self)
    }

    // Leave only on what the hosting machine handles: every intercept is
    // on, so anything the world does that the case has no account of ends
    // the run instead of going on unseen. No exception is intercepted.
    block.storeBytes(of: UInt32.max, toByteOffset: 0x00c, as: UInt32.self)
    block.storeBytes(of: UInt32.max, toByteOffset: 0x010, as: UInt32.self)
    block.storeBytes(of: 1, toByteOffset: 0x058, as: UInt32.self)
    block.storeBytes(of: 1, toByteOffset: 0x090, as: UInt64.self)
    block.storeBytes(of: stageTwoRoot, toByteOffset: 0x0b0, as: UInt64.self)
    func table(_ offset: Int, _ base: UInt64, _ limit: UInt32) {
      block.storeBytes(of: limit, toByteOffset: offset + 4, as: UInt32.self)
      block.storeBytes(of: base, toByteOffset: offset + 8, as: UInt64.self)
    }
    table(0x460, data, 0x37)
    table(0x480, gates, 0x1ff)
    block.storeBytes(of: Selector.task, toByteOffset: 0x490, as: UInt16.self)
    block.storeBytes(of: 0x8b, toByteOffset: 0x492, as: UInt16.self)
    table(0x490, task, 0x67)
    // Long mode with the no-execute bit and system calls; SVME stays set in
    // the world's own register as the processor requires.
    block.storeBytes(of: 0x1d01, toByteOffset: 0x4d0, as: UInt64.self)
    block.storeBytes(of: 0x20, toByteOffset: 0x548, as: UInt64.self)
    block.storeBytes(of: tablesRoot, toByteOffset: 0x550, as: UInt64.self)
    block.storeBytes(of: 0x8001_0031, toByteOffset: 0x558, as: UInt64.self)
    block.storeBytes(of: 0x400, toByteOffset: 0x560, as: UInt64.self)
    block.storeBytes(of: 0xffff_0ff0, toByteOffset: 0x568, as: UInt64.self)
    // System calls enter the kernel at its vector page's second half, with
    // the kernel's code and stack selectors and interrupts off.
    block.storeBytes(
      of: UInt64(Selector.kernelCode) << 32, toByteOffset: 0x600, as: UInt64.self)
    block.storeBytes(of: kernelPage + 0x200, toByteOffset: 0x608, as: UInt64.self)
    block.storeBytes(of: 0x200, toByteOffset: 0x618, as: UInt64.self)
    // The memory types the port's leaves index.
    block.storeBytes(of: x64CachePat, toByteOffset: 0x668, as: UInt64.self)

    worldKernelData = data
    worldBlock = UInt(bitPattern: block)
    return worldConfigure(UInt64(UInt(bitPattern: block)) + 2 * pageBytes)
  }
  private func worldLeave(_ token: UInt64) {
    guard worldBlock != 0 else { return }
    worldRestore(token)
    UnsafeMutableRawPointer(bitPattern: worldBlock)?.deallocate()
    worldBlock = 0
    worldKernelData = 0
  }
#endif

#if arch(arm64) || arch(riscv64) || arch(x86_64)
  /// Zeroed memory at the alignment the largest table root of any of the
  /// architectures needs.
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
  context.completeBehavior()
  }

  public func gpuDoorbellCases() -> [GuestCase] {
    [GuestCase("gpu.doorbell-revocation") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "doorbell-attributes-and-revocation", doorbellRevocation)
    }]
  }
#else
  public func gpuDoorbellCases() -> [GuestCase] { [] }
#endif
