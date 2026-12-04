import TarwinImage

// Addresses defined by kernel.ld. They are declared as functions only so
// that Swift can name them; none is ever called.
@_extern(c, "__tarwin_image_code_start") private func imageCodeStart()
@_extern(c, "__tarwin_image_code_end") private func imageCodeEnd()
@_extern(c, "__tarwin_image_read_only_end") private func imageReadOnlyEnd()
@_extern(c, "__tarwin_image_relocated_end") private func imageRelocatedEnd()
@_extern(c, "__tarwin_image_end") private func imageEnd()
@_extern(c, "__tarwin_image_got_start") private func imageOffsetsStart()
@_extern(c, "__tarwin_image_got_end") private func imageOffsetsEnd()
@_extern(c, "__stack_chk_guard") private func stackGuardWord()
@_extern(c, "__tarwin_boot_tables") private func bootTables()
@_extern(c, "__tarwin_boot_tables_end") private func bootTablesEnd()
@_extern(c, "__tarwin_boot_record") private func bootRecord()
@_extern(c, "__tarwin_boot_cpu") private func bootCPU()
@_extern(c, "__tarwin_boot_contexts") private func bootContexts()
@_extern(c, "__tarwin_boot_contexts_end") private func bootContextsEnd()
@_extern(c, "__tarwin_boot_shadow_stack") private func bootShadowStack()
@_extern(c, "__tarwin_boot_shadow_stack_top") private func bootShadowStackTop()
@_extern(c, "__tarwin_boot_thread_stack") private func bootThreadStack()
@_extern(c, "__tarwin_boot_thread_stack_top") private func bootThreadStackTop()
@_extern(c, "__tarwin_boot_exception_stack") private func bootExceptionStack()
@_extern(c, "__tarwin_boot_exception_stack_top") private func bootExceptionStackTop()

#if arch(riscv64)
  @_extern(c, "tarwin_rv64_trap_entry") private func trapVector()
  @_extern(c, "tarwin_rv64_boot_shadow_stack") private func rvEntryShadowStack()
  @_extern(c, "tarwin_rv64_boot_shadow_stack_top") private func rvEntryShadowStackTop()
#elseif arch(arm64)
  @_extern(c, "tarwin_aarch64_vectors") private func trapVector()
#elseif arch(x86_64)
  @_extern(c, "tarwin_x64_vector_stub_base") private func trapVector()
#endif

private typealias Address = @convention(c) () -> Void

/// A function of this module whose address the compiler materializes
/// relative to the program counter: where the kernel is executing now.
private let anchor: Address = {}

/// Entry of the first thread: the virtual stage of the bootstrap.
private let virtualStage: Address = { bootstrapAtVirtualBase() }

/// Where the first thread continues on its placed stack: the memory stage.
private let memoryStage: Address = { bootstrapOnPlacedStack() }

private struct AddressSlots {
  var anchor: Address
  var codeStart: Address
  var codeEnd: Address
  var readOnlyEnd: Address
  var relocatedEnd: Address
  var imageEnd: Address
  var stackGuard: Address
  var tables: Address
  var tablesEnd: Address
  var record: Address
  var contexts: Address
  var contextsEnd: Address
  var shadowStack: Address
  var shadowStackTop: Address
  var threadStack: Address
  var threadStackTop: Address
  var exceptionStack: Address
  var exceptionStackTop: Address
  var virtualStage: Address
  var memoryStage: Address
  var trapVector: Address
  #if arch(riscv64)
    var rvEntryShadowStack: Address
    var rvEntryShadowStackTop: Address
  #endif
  var offsetsStart: Address
  var offsetsEnd: Address
  var cpu: Address
}

/// Relocated data: each slot holds a link-time address to which tarboot adds
/// the randomized virtual base (Tarwin §7.5). Reading a slot therefore yields
/// a virtual address wherever the kernel is executing, which is both how the
/// kernel learns its own layout before its virtual base is mapped and its
/// evidence that the relocations were applied for the handed-off base.
#if arch(riscv64)
  nonisolated(unsafe) private var slots = AddressSlots(
    anchor: anchor, codeStart: imageCodeStart, codeEnd: imageCodeEnd,
    readOnlyEnd: imageReadOnlyEnd, relocatedEnd: imageRelocatedEnd, imageEnd: imageEnd,
    stackGuard: stackGuardWord, tables: bootTables, tablesEnd: bootTablesEnd, record: bootRecord,
    contexts: bootContexts, contextsEnd: bootContextsEnd, shadowStack: bootShadowStack,
    shadowStackTop: bootShadowStackTop, threadStack: bootThreadStack,
    threadStackTop: bootThreadStackTop, exceptionStack: bootExceptionStack,
    exceptionStackTop: bootExceptionStackTop, virtualStage: virtualStage, memoryStage: memoryStage,
    trapVector: trapVector,
    rvEntryShadowStack: rvEntryShadowStack, rvEntryShadowStackTop: rvEntryShadowStackTop,
    offsetsStart: imageOffsetsStart, offsetsEnd: imageOffsetsEnd, cpu: bootCPU)
#else
  nonisolated(unsafe) private var slots = AddressSlots(
    anchor: anchor, codeStart: imageCodeStart, codeEnd: imageCodeEnd,
    readOnlyEnd: imageReadOnlyEnd, relocatedEnd: imageRelocatedEnd, imageEnd: imageEnd,
    stackGuard: stackGuardWord, tables: bootTables, tablesEnd: bootTablesEnd, record: bootRecord,
    contexts: bootContexts, contextsEnd: bootContextsEnd, shadowStack: bootShadowStack,
    shadowStackTop: bootShadowStackTop, threadStack: bootThreadStack,
    threadStackTop: bootThreadStackTop, exceptionStack: bootExceptionStack,
    exceptionStackTop: bootExceptionStackTop, virtualStage: virtualStage, memoryStage: memoryStage,
    trapVector: trapVector,
    offsetsStart: imageOffsetsStart, offsetsEnd: imageOffsetsEnd, cpu: bootCPU)
#endif

/// Virtual address at which the first thread starts.
@inline(never)
func virtualStageEntryAddress() -> UInt64 { value(slots.virtualStage) }

/// Virtual address at which the first thread continues on its placed stack.
@inline(never)
func memoryStageEntryAddress() -> UInt64 { value(slots.memoryStage) }

/// Virtual address of the architecture package's trap entry.
@inline(never)
func trapVectorAddress() -> UInt64 { value(slots.trapVector) }

#if arch(riscv64)
  /// Virtual range of the rv64 entry assembly's first shadow stack inside
  /// the image. The physical stage converts it to the placement before it
  /// chooses the image's first leaf encodings.
  @inline(never)
  func rvEntryShadowRange() -> Range<UInt64> {
    value(slots.rvEntryShadowStack)..<value(slots.rvEntryShadowStackTop)
  }
#endif

/// The slots stay opaque to the optimizer: a table it could prove constant
/// would be folded into program-counter-relative code and lose its
/// relocations.
@inline(never)
func scrubImageBoundarySlots() {
  slots.codeEnd = slots.codeStart
  slots.readOnlyEnd = slots.codeStart
  slots.relocatedEnd = slots.codeStart
}

@_semantics("tarwin.context.any")
@inline(__always)
private func value(_ address: Address) -> UInt64 {
  UInt64(UInt(bitPattern: unsafeBitCast(address, to: UnsafeRawPointer.self)))
}

/// Virtual addresses of the storage kernel.ld reserves for the bootstrap.
struct BootStorage {
  let stackGuard: UInt64
  let tables: UInt64
  let tablesEnd: UInt64
  let record: UInt64
  let cpu: UInt64
  let contexts: UInt64
  let contextsEnd: UInt64
  let shadowStack: UInt64
  let shadowStackTop: UInt64
  let threadStack: UInt64
  let threadStackTop: UInt64
  let exceptionStack: UInt64
  let exceptionStackTop: UInt64
}

@_semantics("tarwin.context.any")
@inline(never)
func bootStorage() -> BootStorage {
  BootStorage(
    stackGuard: value(slots.stackGuard), tables: value(slots.tables),
    tablesEnd: value(slots.tablesEnd), record: value(slots.record),
    cpu: value(slots.cpu),
    contexts: value(slots.contexts), contextsEnd: value(slots.contextsEnd),
    shadowStack: value(slots.shadowStack), shadowStackTop: value(slots.shadowStackTop),
    threadStack: value(slots.threadStack), threadStackTop: value(slots.threadStackTop),
    exceptionStack: value(slots.exceptionStack),
    exceptionStackTop: value(slots.exceptionStackTop))
}

/// Admit the handed-off placement against this image's own layout
/// (Tarwin §7.5, §7.6). The anchor's relocated slot gives its virtual
/// address; its program-counter-relative address gives where it runs.
@inline(never)
func admitOwnPlacement(virtualBase: UInt64, physicalBase: UInt64) -> KernelImageMap? {
  guard let architecture = KernelImageArchitecture.current else { return nil }
  let anchorVirtual = value(slots.anchor)
  let codeStart = value(slots.codeStart)
  let running = value(anchor)
  guard anchorVirtual >= codeStart, running >= anchorVirtual - codeStart else { return nil }
  return admitKernelPlacement(
    architecture, virtualBase: virtualBase, physicalBase: physicalBase,
    runningCodeStart: running - (anchorVirtual - codeStart),
    boundaries: (
      codeStart: codeStart, codeEnd: value(slots.codeEnd),
      readOnlyEnd: value(slots.readOnlyEnd), relocatedEnd: value(slots.relocatedEnd),
      imageEnd: value(slots.imageEnd)
    ))
}

/// Make the global offset table usable at the physical placement.
///
/// tarboot relocated the table for the virtual base, which is not mapped
/// yet, so code that reaches a symbol through the table — every function the
/// stack protector guards, on aarch64 and rv64 — would dereference unmapped
/// memory. This moves each entry to where the image is now. It must be the
/// first thing the kernel runs and must itself use no table entry: it is
/// plain arithmetic over module-local data, and build-kernel.sh refuses an
/// image in which this function or its caller references the table.
@_cdecl("tarwin_kernel_rebase_offsets")
public func rebaseGlobalOffsetsToPlacement() {
  let delta = value(anchor) &- value(slots.anchor)
  var at = value(slots.offsetsStart) &+ delta
  let end = value(slots.offsetsEnd) &+ delta
  while at < end {
    if let entry = UnsafeMutablePointer<UInt64>(bitPattern: UInt(at)), entry.pointee != 0 {
      entry.pointee = entry.pointee &+ delta
    }
    at += 8
  }
}

/// Undo `rebaseGlobalOffsetsToPlacement` once the virtual base is mapped.
/// The table is read-only in the image's own mapping, so it is written
/// through `alias`, a writable mapping of the table's memory; `delta` is the
/// image's physical base minus its virtual base.
func restoreGlobalOffsets(delta: UInt64, alias: (UInt64) -> UInt64?) -> Bool {
  var at = value(slots.offsetsStart)
  let end = value(slots.offsetsEnd)
  while at < end {
    guard let writable = alias(at &+ delta),
      let entry = UnsafeMutablePointer<UInt64>(bitPattern: UInt(writable))
    else { return false }
    if entry.pointee != 0 { entry.pointee = entry.pointee &- delta }
    at += 8
  }
  return true
}
