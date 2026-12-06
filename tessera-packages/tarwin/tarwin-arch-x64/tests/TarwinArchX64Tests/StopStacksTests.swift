import TarwinArchX64
import Testing

private func insertStopStacks(
  _ tables: inout X64KernelTranslation, base: UInt64, pa: UInt64
) -> (outgoingVA: UInt64, schedulerVA: UInt64, outgoingPA: UInt64, schedulerPA: UInt64) {
  let outgoingVA = base + 4096
  let schedulerVA = base + 16 * 4096
  let schedulerPA = pa + 8 * 4096
  for page in 0..<2 {
    let offset = UInt64(page) * 4096
    let insertedOutgoing = tables.insert(
      virtual: outgoingVA + offset, physical: pa + offset,
      write: true, execute: false)
    let insertedScheduler = tables.insert(
      virtual: schedulerVA + offset, physical: schedulerPA + offset,
      write: true, execute: false)
    #expect(insertedOutgoing && insertedScheduler)
  }
  return (outgoingVA, schedulerVA, pa, schedulerPA)
}

@Test func stopStacksValidateExactGuardedKernelTopology() throws {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var tables = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else { Issue.record("missing translation"); return }
  let base = x64KernelHalfBase(la57: false) + (UInt64(1) << 32)
  let pa: UInt64 = 0x400000
  let shape = insertStopStacks(&tables, base: base, pa: pa)

  guard let stacks = X64StopStacks(
    tables: tables, outgoingVA: shape.outgoingVA, outgoingPA: shape.outgoingPA,
    schedulerVA: shape.schedulerVA, schedulerPA: shape.schedulerPA)
  else { Issue.record("valid stop stacks rejected"); return }
  #expect(
    stacks.outgoing == shape.outgoingVA..<(shape.outgoingVA + X64StopStacks.stackBytes)
      && stacks.scheduler == shape.schedulerVA..<(shape.schedulerVA + X64StopStacks.stackBytes)
      && stacks.outgoingPhysical == pa..<(pa + X64StopStacks.stackBytes)
      && stacks.schedulerPhysical == shape.schedulerPA..<(shape.schedulerPA + X64StopStacks.stackBytes))
}

@Test func stopStackDestinationRequiresExactFrameAndHostRoot() throws {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var tables = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else { Issue.record("missing translation"); return }
  let base = x64KernelHalfBase(la57: false) + (UInt64(1) << 32)
  let shape = insertStopStacks(&tables, base: base, pa: 0x400000)
  guard let stacks = X64StopStacks(
    tables: tables, outgoingVA: shape.outgoingVA, outgoingPA: shape.outgoingPA,
    schedulerVA: shape.schedulerVA, schedulerPA: shape.schedulerPA)
  else { Issue.record("valid stop stacks rejected"); return }
  let root = tables.physicalRoot
  let frame = shape.outgoingVA + 4096 - UInt64(X64TrapLayout.alignment)
  #expect(
    stacks.destination(frame: frame, hostRoot: root) == shape.schedulerVA + X64StopStacks.stackBytes
      && stacks.destination(frame: frame + 16, hostRoot: root) == nil
      && stacks.destination(frame: frame, hostRoot: root + 4096) == nil
      && stacks.destination(frame: shape.outgoingVA + X64StopStacks.stackBytes, hostRoot: root) == nil)
}

@Test func stopStacksRejectWrongBacking() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var tables = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else { Issue.record("missing translation"); return }
  let base = x64KernelHalfBase(la57: false) + (UInt64(1) << 32)
  let shape = insertStopStacks(&tables, base: base, pa: 0x400000)
  let wrong = X64StopStacks(
    tables: tables, outgoingVA: shape.outgoingVA, outgoingPA: shape.outgoingPA + 4096,
    schedulerVA: shape.schedulerVA, schedulerPA: shape.schedulerPA)
  #expect(wrong == nil)
}

@Test func stopStacksRejectAMappedGuardPage() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var tables = X64KernelTranslation(backing: backing, physical: 0x100000, paBits: 44)
  else { Issue.record("missing translation"); return }
  let base = x64KernelHalfBase(la57: false) + (UInt64(1) << 32)
  let shape = insertStopStacks(&tables, base: base, pa: 0x400000)
  let insertedGuard = tables.insert(
    virtual: base, physical: 0x700000, write: true, execute: false)
  let stacks = X64StopStacks(
    tables: tables, outgoingVA: shape.outgoingVA, outgoingPA: shape.outgoingPA,
    schedulerVA: shape.schedulerVA, schedulerPA: shape.schedulerPA)
  #expect(insertedGuard && stacks == nil)
}

@Test func stopStacksAdmitLA57KernelRangeAndWidePhysicalMemory() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 24 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var tables = X64KernelTranslation(
    backing: backing, physical: 0x100000, paBits: 44, la57: true)
  else { Issue.record("missing translation"); return }
  let base = x64KernelHalfBase(la57: true) + (UInt64(1) << 40)
  let pa: UInt64 = 1 << 43
  let shape = insertStopStacks(&tables, base: base, pa: pa)
  let stacks = X64StopStacks(
    tables: tables, outgoingVA: shape.outgoingVA, outgoingPA: shape.outgoingPA,
    schedulerVA: shape.schedulerVA, schedulerPA: shape.schedulerPA)
  #expect(stacks != nil)
}
