import Foundation
import TarwinArchAarch64
import Testing

private let page: UInt64 = 16384
private let high: UInt64 = 0xffff_b000_0000_0000
private let frame: UInt64 = 0x10_0000
/// Page `n` of the test's virtual extent and of its physical extent.
private func va(_ n: UInt64) -> UInt64 { high + n * page }
private func pa(_ n: UInt64) -> UInt64 { frame + n * page }

/// What a stage-one permission-indirection register grants the leaf: the
/// four-bit field its {UXN, PXN, DBM, AP[1]} index selects.
private func granted(_ register: UInt64, _ leaf: UInt64) -> UInt64 {
  let index = ((leaf >> 6) & 1) | (((leaf >> 51) & 1) << 1) | (((leaf >> 53) & 3) << 2)
  return (register >> (4 * index)) & 15
}

private struct NoKernelRoot: Error {}

private func withTables<R>(
  _ layout: ArmPermissionLayout, _ body: (inout ArmKernelTranslation) throws -> R
) throws -> R {
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * Int(page), alignment: 16384)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(backing: arena, physical: 0x80_000, layout: layout)
  else { throw NoKernelRoot() }
  return try body(&tables)
}

/// Tarwin §8.3: a kernel shadow-stack page is one the kernel's calls and
/// returns use and its ordinary stores cannot write; EL0 gets nothing. The
/// permission-indirection encodings are the architecture's: 9 is read plus
/// guarded control stack, and no write bit is in it.
@Test func kernelShadowStackLeafSelectsTheGuardedControlStackPermission() {
  let leaf = armKernelShadowStackPage(frame, layout: .guarded)
  #expect(leaf != 0 && leaf & 3 == 3)
  #expect(granted(ArmPermissionLayout.pir, leaf) == 9)
  #expect(granted(ArmPermissionLayout.pire0, leaf) == 0)
  // No other kernel leaf selects it, and it selects no other leaf's.
  for access in [ArmKernelLeafAccess.code, .readOnly, .data] {
    let other = armKernelPage(frame, access: access, layout: .guarded)
    #expect(granted(ArmPermissionLayout.pir, other) != 9)
    #expect(other != leaf)
  }
  // The same bits under the direct layout would be user-writable memory.
  #expect(armKernelShadowStackPage(frame, layout: .direct) == 0)
  #expect(armKernelShadowStackPage(0, layout: .guarded) == 0)
  #expect(armKernelShadowStackPage(frame + 8, layout: .guarded) == 0)
  #expect(armKernelShadowStackPage(1 << 48, layout: .guarded) == 0)
  #expect(armKernelShadowStackPage(1 << 48, layout: .guarded, format: .bits52) != 0)
}

@Test func kernelRootMapsAndProtectsShadowStackPages() throws {
  try withTables(.guarded) { tables in
    let mapped = tables.insertShadowStack(virtual: va(1), physical: pa(0))
    #expect(mapped)
    let seen1 = tables.mapsShadowStackPage(va(1), physical: pa(0))
    #expect(seen1)
    let seen2 = tables.mapsPrivateDataPage(va(1), physical: pa(0))
    #expect(!seen2)
    let seen3 = tables.mapsShadowStackPage(va(1), physical: pa(1))
    #expect(!seen3)
    let low = tables.insertShadowStack(virtual: 1 << 40, physical: pa(0))
    #expect(!low)
    // A new thread's stack: data while its first entry is stored, then a
    // shadow-stack page of the same frame.
    let data = tables.insert(virtual: va(3), physical: pa(1), write: true, execute: false)
    let wrongFrame = tables.protectShadowStack(virtual: va(3), physical: pa(0))
    let protected = tables.protectShadowStack(virtual: va(3), physical: pa(1))
    #expect(data && !wrongFrame && protected)
    let seen4 = tables.mapsShadowStackPage(va(3), physical: pa(1))
    #expect(seen4)
    let seen5 = tables.mapsPrivateDataPage(va(3), physical: pa(1))
    #expect(!seen5)
    let again = tables.protectShadowStack(virtual: va(3), physical: pa(1))
    #expect(!again)
    // Read-only and absent pages are not turned into shadow stacks.
    let readOnly = tables.insert(virtual: va(5), physical: pa(2), write: false, execute: false)
    let fromReadOnly = tables.protectShadowStack(virtual: va(5), physical: pa(2))
    let fromAbsent = tables.protectShadowStack(virtual: va(7), physical: pa(3))
    #expect(readOnly && !fromReadOnly && !fromAbsent)
  }
  try withTables(.direct) { tables in
    let shadow = tables.insertShadowStack(virtual: va(1), physical: pa(0))
    let data = tables.insert(virtual: va(1), physical: pa(0), write: true, execute: false)
    let protected = tables.protectShadowStack(virtual: va(1), physical: pa(0))
    #expect(!shadow && data && !protected)
    let seen6 = tables.mapsPrivateDataPage(va(1), physical: pa(0))
    #expect(seen6)
  }
}

/// The proof a CPU needs before it turns its guarded control stack on.
@Test func kernelShadowStacksAreProvedAgainstTheKernelRoot() throws {
  let all: ArmOptionalProcessorFeatures = [
    .gcs, .translationControl2, .stage1PermissionIndirection,
  ]
  let thread: Range<UInt64> = va(1)..<va(3)
  let exception: Range<UInt64> = va(4)..<va(5)
  try withTables(.guarded) { tables in
    let first = tables.insertShadowStack(virtual: va(1), physical: pa(0))
    let second = tables.insertShadowStack(virtual: va(2), physical: pa(1))
    let third = tables.insertShadowStack(virtual: va(4), physical: pa(4))
    #expect(first && second && third)
    func stacks(
      _ features: ArmOptionalProcessorFeatures, _ thread: Range<UInt64>, _ threadFrame: UInt64,
      _ exception: Range<UInt64>, _ exceptionFrame: UInt64
    ) -> Bool {
      ArmKernelShadowStacks(
        tables: tables, machineWideFeatures: features, thread: thread,
        threadPhysical: threadFrame, exception: exception, exceptionPhysical: exceptionFrame)
        != nil
    }
    let made = ArmKernelShadowStacks(
      tables: tables, machineWideFeatures: all, thread: thread, threadPhysical: pa(0),
      exception: exception, exceptionPhysical: pa(4))
    let proved = try #require(made)
    #expect(proved.threadPointer == thread.upperBound)
    #expect(proved.exceptionPointer == exception.upperBound)
    // A machine where some CPU lacks the feature runs without it.
    #expect(!stacks(all.subtracting(.gcs), thread, pa(0), exception, pa(4)))
    #expect(!ArmKernelShadowStacks.admitted(machineWideFeatures: all, layout: .direct))
    #expect(ArmKernelShadowStacks.admitted(machineWideFeatures: all, layout: .guarded))
    // Wrong frame, one stack for both roles, shared backing, a missing
    // page, and an extent that is not whole pages.
    #expect(!stacks(all, thread, pa(1), exception, pa(4)))
    #expect(!stacks(all, thread, pa(0), thread, pa(0)))
    #expect(!stacks(all, thread, pa(0), exception, pa(1)))
    let longer: Range<UInt64> = va(1)..<va(4)
    #expect(!stacks(all, longer, pa(0), exception, pa(4)))
    let ragged: Range<UInt64> = (va(1) + 8)..<va(3)
    #expect(!stacks(all, ragged, pa(0), exception, pa(4)))
    // No guard page below: the page under this exception stack is mapped.
    let below = tables.insert(virtual: va(6), physical: pa(6), write: true, execute: false)
    let above = tables.insertShadowStack(virtual: va(7), physical: pa(7))
    #expect(below && above)
    let unguarded: Range<UInt64> = va(7)..<va(8)
    #expect(!stacks(all, thread, pa(0), unguarded, pa(7)))
    // A stack that is still data is not one.
    let plain: Range<UInt64> = va(6)..<va(7)
    #expect(!stacks(all, thread, pa(0), plain, pa(6)))
  }
}
