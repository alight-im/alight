import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func armStageTwoClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func stageTwoBuildsOnlyPinnedPagesAndChecksWholeExtentBeforeEdits() {
  let granule = ArmStageTwo.pageSize
  let root: UInt64 = 0x4800_0000
  var backing = Array(repeating: UInt64.max, count: 3 * 2048)
  backing.withUnsafeMutableBufferPointer { buf in
    var table = ArmStageTwo(arena: buf, physicalBase: root)!
    let boundary = UInt64(1 << 25)
    #expect(table.install(ipa: 0, bytes: granule, pinnedPA: root, permissions: 3) == false)
    #expect(table.install(ipa: 0, bytes: granule, pinnedPA: 0x100, permissions: 1) == false)
    #expect(
      table.install(
        ipa: ArmStageTwo.ipaLimit - granule, bytes: 2 * granule, pinnedPA: 0, permissions: 1)
        == false)
    #expect(
      table.install(
        ipa: 0, bytes: 2 * granule, pinnedPA: ArmStageTwo.outputLimit - granule, permissions: 1)
        == false)
    #expect(table.install(ipa: 0, bytes: granule, pinnedPA: 0, permissions: 7) == true)
    #expect(table.detach(ipa: 0, bytes: granule) == true)
    #expect(table.install(ipa: boundary, bytes: granule, pinnedPA: 0x8000, permissions: 5) == true)
    #expect(
      table.install(ipa: boundary - granule, bytes: 2 * granule, pinnedPA: 0, permissions: 3)
        == false)
    #expect(buf[0] == 0 && buf[1] == root + granule + 3)
    #expect(buf[2048] == 0x877f)
    #expect(table.detach(ipa: boundary, bytes: 2 * granule) == false)
    #expect(buf[2048] == 0x877f)
    #expect(table.detach(ipa: boundary, bytes: granule) == true)
    #expect(
      table.install(ipa: boundary - granule, bytes: 2 * granule, pinnedPA: 0, permissions: 3)
        == true)
    #expect(buf[2048] == (1 << 54) | granule | 0x7ff)
    #expect(buf[6143] == (1 << 54) | 0x7ff)
    #expect(
      table.install(ipa: boundary * 2, bytes: granule, pinnedPA: 0x14000, permissions: 1) == false)
    #expect(buf[2] == 0)
  }
}

@Test func armStageTwoLeafReadBackMatchesInstalledEncoding() {
  var pages = Array(repeating: UInt64(0), count: 5 * 2048)
  pages.withUnsafeMutableBufferPointer { p in
    guard var t = ArmStageTwo(arena: p, physicalBase: 0x800000) else {
      Issue.record("init")
      return
    }
    let ipa: UInt64 = 1 << 20
    #expect(t.install(ipa: ipa, bytes: 32768, pinnedPA: 0x400000, permissions: 3) == true)
    let installed = t.leaf(ipa)
    #expect(installed != nil && installed! & 3 == 3)
    #expect(t.leaf(ipa + 16384) != nil)
    #expect(t.leaf(ipa + 32768) == nil)
    #expect(t.leaf(ipa + 1) == nil)
    #expect(t.leaf(UInt64(1) << 36) == nil)
    #expect(t.detach(ipa: ipa, bytes: 32768) == true)
    #expect(t.leaf(ipa) == nil)
  }
}

@Test func stageTwoChangesOnePinnedPageWithoutDisturbingNeighbors() {
  let granule = ArmStageTwo.pageSize
  var arena = Array(repeating: UInt64(0), count: 5 * 2048)
  arena.withUnsafeMutableBufferPointer { storage in
    guard var table = ArmStageTwo(arena: storage, physicalBase: 0x800000) else {
      Issue.record("init")
      return
    }
    let extentStart: UInt64 = 1 << 20
    let pinnedBase: UInt64 = 0x400000
    let installed = table.install(
      ipa: extentStart, bytes: 2 * granule, pinnedPA: pinnedBase, permissions: 3)
    #expect(installed)
    let secondPage = extentStart + granule
    var invalidations: [(ipa: UInt64, bytes: UInt64)] = []
    let trapped = table.changePinnedPagePermissions(
      extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase, permissions: 1,
      invalidate: { ipa, bytes in
        invalidations.append((ipa, bytes))
        return true
      })
    #expect(trapped)
    #expect(invalidations.count == 2)
    #expect(invalidations.allSatisfy { $0.ipa == secondPage && $0.bytes == granule })
    guard let firstLeaf = table.leaf(extentStart), let secondLeaf = table.leaf(secondPage) else {
      Issue.record("changed leaves missing")
      return
    }
    #expect(firstLeaf & 0xc0 == 0xc0)
    #expect(secondLeaf & 0xc0 == 0x40)
    #expect(secondLeaf & (ArmStageTwo.outputLimit - 1) & ~(granule - 1) == pinnedBase + granule)

    let wrongBackingAccepted = table.changePinnedPagePermissions(
      extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase + granule,
      permissions: 3,
      invalidate: { _, _ in true })
    #expect(!wrongBackingAccepted)
    #expect(invalidations.count == 2)
    #expect(table.leaf(secondPage)! & 0xc0 == 0x40)

    let untrapped = table.changePinnedPagePermissions(
      extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase, permissions: 3,
      invalidate: { ipa, bytes in
        invalidations.append((ipa, bytes))
        return true
      })
    #expect(untrapped)
    #expect(table.leaf(secondPage)! & 0xc0 == 0xc0)
    #expect(invalidations.count == 4)
  }
}

@Test func armPinnedPagePermissionCostDoesNotGrowWithHistory() {
  let granule = ArmStageTwo.pageSize
  var arena = Array(repeating: UInt64(0), count: 5 * 2048)
  arena.withUnsafeMutableBufferPointer { storage in
    guard var table = ArmStageTwo(arena: storage, physicalBase: 0x800000) else {
      Issue.record("init")
      return
    }
    let extentStart: UInt64 = 1 << 20
    let installed = table.install(
      ipa: extentStart, bytes: granule, pinnedPA: 0x400000, permissions: 3)
    #expect(installed)
    let batch = 400
    var times: [UInt64] = []
    var failures = 0
    for _ in 0..<10 {
      let start = armStageTwoClockNanoseconds()
      for iteration in 0..<batch {
        let changed = table.changePinnedPagePermissions(
          extentStart: extentStart, ipa: extentStart, pinnedExtentBase: 0x400000,
          permissions: (iteration & 1) == 0 ? 1 : 3,
          invalidate: { _, _ in true })
        if !changed { failures += 1 }
      }
      times.append(armStageTwoClockNanoseconds() - start)
    }
    print("arm pinned-page permission batch times (ns per \(batch)): \(times)")
    #expect(failures == 0)
    let early = times[..<5].sorted()[2]
    let late = times[5...].sorted()[2]
    #expect(late <= max(early * 2, 1_000_000))
  }
}

@Test func armStageTwoPublishesDeviceMMIOWithoutExecuteOrWritableRAMType() {
  let granule = ArmStageTwo.pageSize
  var arena = Array(repeating: UInt64(0), count: 5 * 2048)
  arena.withUnsafeMutableBufferPointer { storage in
    guard var table = ArmStageTwo(arena: storage, physicalBase: 0x800000) else {
      Issue.record("init")
      return
    }
    let ipa: UInt64 = 1 << 21
    let executeOnlyRefused = !table.installDevice(
      ipa: ipa, bytes: granule, devicePA: 0x400000, permissions: 5)
    let executableWritableRefused = !table.installDevice(
      ipa: ipa, bytes: granule, devicePA: 0x400000, permissions: 7)
    let deviceInstalled = table.installDevice(
      ipa: ipa, bytes: granule, devicePA: 0x400000, permissions: 3)
    #expect(executeOnlyRefused)
    #expect(executableWritableRefused)
    #expect(deviceInstalled)
    guard let leaf = table.leaf(ipa) else {
      Issue.record("device leaf missing")
      return
    }
    #expect(leaf & (0xf << 2) == 1 << 2)
    #expect(leaf & (1 << 54) != 0)
    #expect(leaf & 0xc0 == 0xc0)
    let view = table.makeNestedStageTwoView()
    if case .translated(let host, let permissions) = view.translate(
      intermediateAddress: ipa + 0x40, operation: .write)
    {
      #expect(host == 0x400040)
      #expect(permissions.contains(.read))
      #expect(permissions.contains(.write))
      #expect(!permissions.contains(.execute))
    } else {
      Issue.record("device write did not translate")
    }
    if case .permission = view.translate(intermediateAddress: ipa, operation: .execute) {} else {
      Issue.record("device execute was not refused")
    }
    var invalidations = 0
    let permissionChange = table.changePinnedPagePermissions(
      extentStart: ipa, ipa: ipa, pinnedExtentBase: 0x400000, permissions: 1,
      invalidate: { _, _ in
        invalidations += 1
        return true
      })
    #expect(permissionChange)
    #expect(table.leaf(ipa)! & (0xf << 2) == 1 << 2)
    #expect(table.leaf(ipa)! & 0xc0 == 0x40)
    #expect(invalidations == 2)
  }
}
