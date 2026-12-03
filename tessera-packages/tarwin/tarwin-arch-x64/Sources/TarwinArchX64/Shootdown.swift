import KCore

/// Tarwin section 18.3: "TLB invalidation uses broadcast instructions where
/// the architecture has them (… `invlpgb` and `tlbsync` on x64 CPUs that
/// support them …) and IPIs otherwise." This file is the x64 execution of
/// one `X64LiveEditInvalidation` on the CPUs that may hold the translation:
/// the instructions one CPU runs for it, the request another CPU is sent
/// through a kcore remote call, and the INVLPGB form.

/// The address space an invalidation belongs to, as the CPUs know it.
public struct X64ShootdownAddressSpace: Equatable, Sendable {
  /// The PCID the allocator gave the address space, in `generation`.
  public let pcid: UInt16
  public let generation: UInt64
  /// The epoch the edit started (`X64TranslationEpoch.advance`).
  public let epoch: UInt64

  @_semantics("tarwin.context.any")
  public init?(pcid: UInt16, generation: UInt64, epoch: UInt64) {
    guard pcid & 0xf000 == 0, epoch != 0 else { return nil }
    self.pcid = pcid
    self.generation = generation
    self.epoch = epoch
  }
}

/// One invalidation to run on a CPU. `addressSpace` is nil for the kernel
/// half, whose translations are global and held by every CPU under every
/// PCID, and for every edit on a machine that runs without PCIDs, where a
/// CPU holds user translations of the root it has installed only.
public struct X64Shootdown: Equatable, Sendable {
  public let invalidation: X64LiveEditInvalidation
  public let addressSpace: X64ShootdownAddressSpace?
  public let la57: Bool

  /// Refuses a page list that is not one: unaligned or non-canonical
  /// bounds, a stride that is not a power of two of at least a page, or
  /// more pages than one edit may name.
  @_semantics("tarwin.context.any")
  public init?(
    _ invalidation: X64LiveEditInvalidation, addressSpace: X64ShootdownAddressSpace?, la57: Bool
  ) {
    if case .pages(let start, let end, let stride, _) = invalidation {
      guard stride >= 4096, stride & (stride - 1) == 0, start & (stride - 1) == 0,
        end & (stride - 1) == 0, end == 0 || end > start,
        x64InvlpgCanonical(start, la57: la57) != nil,
        ((end &- start) &- 1) / stride < x64LiveEditMaximumInvalidations
      else { return nil }
    }
    self.invalidation = invalidation
    self.addressSpace = addressSpace
    self.la57 = la57
  }
}

/// What one CPU executes for a shootdown.
public enum X64LocalInvalidation: Equatable, Sendable {
  /// INVLPG at `start` and every `stride` after it below `end`: the
  /// translations of the installed PCID, and global ones, for each address.
  case pages(start: UInt64, end: UInt64, stride: UInt64)
  /// INVPCID type 0 for the same addresses under a PCID that is not
  /// installed.
  case pagesOfContext(pcid: UInt16, start: UInt64, end: UInt64, stride: UInt64)
  /// Write CR3 again with its own value and bit 63 clear: every non-global
  /// translation of the installed PCID.
  case reloadRoot
  /// INVPCID type 1: every non-global translation of one PCID.
  case context(pcid: UInt16)
  /// INVPCID type 2: everything, global translations included.
  case everything
  /// Clear and restore CR4.PGE: everything, on a CPU without INVPCID.
  case toggleGlobal
  /// Nothing this CPU can execute reaches the translations: they are cached
  /// under a PCID that is not installed and the CPU has no INVPCID. The CPU
  /// does not acknowledge the epoch, so its next switch to the address
  /// space drops the PCID (`X64ProcessorPCIDs.enter`).
  case deferredToSwitch
}

/// The instructions for `shootdown` on a CPU whose CR3 holds
/// `installedPCID` and that has INVPCID or not. `installedPCID` is nil on a
/// CPU that runs without PCIDs: it holds the translations of the installed
/// root only, so nothing is cached for another address space.
@_semantics("tarwin.context.any")
public func x64LocalInvalidation(
  _ shootdown: X64Shootdown, installedPCID: UInt16?, invpcid: Bool
) -> X64LocalInvalidation {
  let foreign: Bool
  if let installedPCID, let space = shootdown.addressSpace {
    foreign = space.pcid != installedPCID
  } else {
    foreign = false
  }
  switch shootdown.invalidation {
  case .pages(let start, let end, let stride, _):
    guard foreign, let space = shootdown.addressSpace else {
      return .pages(start: start, end: end, stride: stride)
    }
    return invpcid
      ? .pagesOfContext(pcid: space.pcid, start: start, end: end, stride: stride)
      : .deferredToSwitch
  case .addressSpace:
    guard let space = shootdown.addressSpace else {
      // Without PCIDs this is the installed root's non-global translations
      // (a CPU running another root holds none of them). With PCIDs and no
      // PCID named, only dropping everything is known to reach them.
      if installedPCID == nil { return .reloadRoot }
      return invpcid ? .everything : .toggleGlobal
    }
    if foreign { return invpcid ? .context(pcid: space.pcid) : .deferredToSwitch }
    return .reloadRoot
  case .everything:
    return invpcid ? .everything : .toggleGlobal
  }
}

/// CPUID.80000008H:EBX bit 3: INVLPGB and TLBSYNC.
@_semantics("tarwin.context.any")
public func x64InvlpgbSupported(cpuid80000008EBX: UInt32) -> Bool {
  cpuid80000008EBX & (1 << 3) != 0
}

/// Most pages one INVLPGB may name on this CPU: CPUID.80000008H:EDX[15:0]
/// is that count less one.
@_semantics("tarwin.context.any")
public func x64InvlpgbMaximumPages(cpuid80000008EDX: UInt32) -> UInt32 {
  (cpuid80000008EDX & 0xffff) + 1
}

/// The INVLPGB register triples for `shootdown`, in order, on a CPU whose
/// one instruction names at most `maximumPages` pages. `next` returns nil
/// after the last. A stride INVLPGB has no form for (neither 4 KiB nor
/// 2 MiB) is one instruction per address.
public struct X64BroadcastInvalidationPlan: Sendable {
  private let shootdown: X64Shootdown
  private let maximumPages: UInt64
  private var cursor: UInt64
  private var finished = false

  @_semantics("tarwin.context.any")
  public init?(_ shootdown: X64Shootdown, maximumPages: UInt32) {
    guard maximumPages != 0, maximumPages <= 65536 else { return nil }
    self.shootdown = shootdown
    self.maximumPages = UInt64(maximumPages)
    if case .pages(let start, _, _, _) = shootdown.invalidation { cursor = start } else { cursor = 0 }
  }

  @_semantics("tarwin.context.any")
  public mutating func next() -> (rax: UInt64, rcx: UInt64, rdx: UInt64)? {
    guard !finished else { return nil }
    let space = shootdown.addressSpace
    switch shootdown.invalidation {
    case .pages(_, let end, let stride, let leafOnly):
      let remaining = ((end &- cursor) &- 1) / stride + 1
      let form: X64InvlpgbStride? =
        stride == 4096 ? .page : stride == 2 * 1024 * 1024 ? .largePage : nil
      let count = form == nil ? 1 : min(remaining, maximumPages)
      guard
        let operands = x64InvlpgbOperands(
          va: cursor, pcid: space?.pcid ?? 0, pageCount: UInt16(truncatingIfNeeded: count),
          stride: form ?? .page, matchVirtualAddress: true, matchPCID: space != nil,
          includeGlobal: space == nil, finalOnly: leafOnly, includeNested: false,
          la57: shootdown.la57)
      else {
        finished = true
        return nil
      }
      cursor = cursor &+ count &* stride
      finished = count == remaining
      return operands
    case .addressSpace:
      finished = true
      guard let space else { return x64InvlpgbAllIncludingGlobalOperands() }
      return x64InvlpgbOperands(
        va: 0, pcid: space.pcid, pageCount: 1, stride: .page, matchVirtualAddress: false,
        matchPCID: true, includeGlobal: false, finalOnly: false, includeNested: false,
        la57: shootdown.la57)
    case .everything:
      finished = true
      return x64InvlpgbAllIncludingGlobalOperands()
    }
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Run `shootdown` on this CPU and return what was executed. The caller
  /// has interrupts masked, so the CPU's CR3 does not change under it.
  @_semantics("tarwin.context.any")
  public func x64InvalidateLocally(_ shootdown: X64Shootdown, invpcid: Bool) -> X64LocalInvalidation {
    let control = x64ReadControl3()
    let installed: UInt16? = x64PCIDsEnabled() ? UInt16(truncatingIfNeeded: control & 0xfff) : nil
    let action = x64LocalInvalidation(shootdown, installedPCID: installed, invpcid: invpcid)
    var descriptor = InlineArray<2, UInt64>(repeating: 0)
    switch action {
    case .pages(let start, let end, let stride):
      var page = start
      repeat {
        _ = x64InvalidatePage(page, la57: shootdown.la57)
        page = page &+ stride
      } while page != end
    case .pagesOfContext(let pcid, let start, let end, let stride):
      var page = start
      repeat {
        // Invariant: the descriptor is this frame's own 16 bytes, read by
        // INVPCID before the closure returns.
        _ = withUnsafeMutableBytes(of: &descriptor) {
          unsafe x64InvalidatePCID(
            .individualAddress, pcid: pcid, va: page, la57: shootdown.la57, storage: $0)
        }
        page = page &+ stride
      } while page != end
    case .reloadRoot:
      x64WriteControl3(control & ~(UInt64(1) << 63))
    case .context(let pcid):
      // Invariant: as above.
      _ = withUnsafeMutableBytes(of: &descriptor) {
        unsafe x64InvalidatePCID(
          .singleContext, pcid: pcid, va: 0, la57: shootdown.la57, storage: $0)
      }
    case .everything:
      // Invariant: as above.
      _ = withUnsafeMutableBytes(of: &descriptor) {
        unsafe x64InvalidatePCID(
          .allIncludingGlobal, pcid: 0, va: 0, la57: shootdown.la57, storage: $0)
      }
    case .toggleGlobal:
      x64InvalidateLocalContexts(invpcid: false)
    case .deferredToSwitch:
      break
    }
    return action
  }

  /// Run `shootdown` on this CPU, whose record is `processor`, and when the
  /// translations were reached record that the CPU has seen the edit's
  /// epoch. The initiating CPU calls this for itself; the others reach it
  /// through `x64ServeShootdown`. Interrupts are masked.
  @_semantics("tarwin.context.any")
  public func x64RunShootdown(
    _ shootdown: X64Shootdown, processor: inout X64ProcessorPCIDs, invpcid: Bool
  ) -> X64LocalInvalidation {
    let action = x64InvalidateLocally(shootdown, invpcid: invpcid)
    if action != .deferredToSwitch, let space = shootdown.addressSpace {
      processor.acknowledge(
        identifier: space.pcid, generation: space.generation, epoch: space.epoch)
    }
    return action
  }

  /// The remote-call routine of a shootdown: run the request `argument`
  /// names on this CPU (`x64RunShootdown`) and return what was executed,
  /// or nil for a word that names no request. Called from the CPU's
  /// remote-call drain with interrupts masked.
  // Invariant: The caller of this `@unsafe` function passes the argument
  // word of a call posted by `x64SendShootdown`, whose sender keeps the
  // request it names pinned and unchanged until that call is idle, which it
  // is not before this routine returns.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ServeShootdown(
    argument: UInt64, processor: inout X64ProcessorPCIDs, invpcid: Bool
  ) -> X64LocalInvalidation? {
    guard let request = unsafe UnsafePointer<X64Shootdown>(bitPattern: UInt(argument)) else {
      return nil
    }
    return x64RunShootdown(unsafe request.pointee, processor: &processor, invpcid: invpcid)
  }

  /// Ask the CPU that owns `queue` to run `request`: post `call` for it
  /// under the composition's `routine` word and, when the queue was empty,
  /// send that CPU the remote-call IPI. The invalidation is complete on the
  /// target once `call` is idle again; a sender that waits must keep
  /// answering calls made to its own CPU. false means `call` is still
  /// posted from an earlier use or the IPI could not be sent.
  // Invariant: The caller of this `@unsafe` function keeps `request` and
  // `call` pinned, and `request` unchanged, until `call` is idle again;
  // `queue` is the one the CPU with x2APIC identifier `apicID` drains with
  // `x64ServeShootdown` for `routine`.
  @_semantics("tarwin.context.any")
  @unsafe public func x64SendShootdown(
    _ request: UnsafePointer<X64Shootdown>, call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64, apicID: UInt32
  ) -> Bool {
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: request))) {
    case .busy: return false
    case .queued(let interruptTarget):
      return interruptTarget ? x64SendKernelIPI(.remoteCall, to: apicID) : true
    }
  }

  /// Run `shootdown` on every CPU with INVLPGB and wait for it with
  /// TLBSYNC. The caller has proved `x64InvlpgbSupported`, passes the
  /// CPU's `x64InvlpgbMaximumPages`, and cannot migrate during the call:
  /// TLBSYNC waits for the broadcasts of the CPU it runs on.
  @_semantics("tarwin.context.any")
  public func x64BroadcastShootdown(_ shootdown: X64Shootdown, maximumPages: UInt32) -> Bool {
    guard var plan = X64BroadcastInvalidationPlan(shootdown, maximumPages: maximumPages) else {
      return false
    }
    var issued = false
    while let operands = plan.next() {
      x64BroadcastInvalidate(rax: operands.rax, rcx: operands.rcx, rdx: operands.rdx)
      issued = true
    }
    guard issued else { return false }
    x64TLBSynchronize()
    return true
  }
#endif
