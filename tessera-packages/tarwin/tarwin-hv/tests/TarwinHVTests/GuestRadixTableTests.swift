import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func radixClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func radixTablesCountMissingLevelsAndPreserveWholeExtents() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    let rootFrames = format == .sv48x4 ? 4 : 1
    let pa: UInt64 = 0x4000_0000
    var pages = Array(repeating: UInt64.max, count: (rootFrames + 4) * 512)
    pages.withUnsafeMutableBufferPointer { p in
      var t = GuestRadixTables(format: format, arena: p, physicalBase: pa)!
      let boundary: UInt64 = 1 << 21
      #expect(
        t.install(ipa: boundary - 4096, bytes: 8192, pinnedPA: 0x8000, permissions: 3) == true)
      let expected: UInt64
      switch format {
      case .sv48x4: expected = (0x9000 >> 2) | 0xd7
      case .npt: expected = 0x9007 | (1 << 63)
      case .ept: expected = 0x9033
      }
      #expect(p[(rootFrames + 3) * 512] == expected)
      #expect(t.install(ipa: 1 << 30, bytes: 4096, pinnedPA: 0, permissions: 1) == false)
      #expect(p[rootFrames * 512 + 1] == 0)
      #expect(t.detach(ipa: boundary - 8192, bytes: 12288) == false)
      #expect(p[(rootFrames + 3) * 512] == expected)
      #expect(t.detach(ipa: boundary - 4096, bytes: 8192) == true)
      #expect(t.install(ipa: boundary, bytes: 4096, pinnedPA: pa, permissions: 1) == false)
    }
  }
}

@Test func sv48x4UsesAllElevenRootIndexBits() {
  var storage = Array(repeating: UInt64(0), count: 7 * 512)
  storage.withUnsafeMutableBufferPointer { buf in
    var t = GuestRadixTables(format: .sv48x4, arena: buf, physicalBase: 0)!
    let top = (UInt64(1) << 50) - 4096
    #expect(t.install(ipa: top, bytes: 4096, pinnedPA: 1 << 30, permissions: 5) == true)
    #expect(buf[2047] == 0x1001)
    #expect(buf[511] == 0)
    #expect(t.install(ipa: top, bytes: 8192, pinnedPA: 1 << 30, permissions: 1) == false)
  }
}

@Test func radixLeafReadBackMatchesInstalledEncoding() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    let rootFrames = format == .sv48x4 ? 4 : 1
    let pa: UInt64 = 0x4000_0000
    var pages = Array(repeating: UInt64(0), count: (rootFrames + 4) * 512)
    pages.withUnsafeMutableBufferPointer { p in
      var t = GuestRadixTables(format: format, arena: p, physicalBase: pa)!
      let ipa: UInt64 = 1 << 22
      #expect(t.install(ipa: ipa, bytes: 8192, pinnedPA: 0x20000, permissions: 3) == true)
      #expect(t.leaf(ipa) != nil)
      #expect(t.leaf(ipa + 4096) != nil)
      #expect(t.leaf(ipa + 8192) == nil)
      #expect(t.leaf(ipa + 1) == nil)
      #expect(t.detach(ipa: ipa, bytes: 8192) == true)
      #expect(t.leaf(ipa) == nil)
    }
  }
}

@Test func radixLeavesTellEveryGuestRightApart() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    let rootFrames = format == .sv48x4 ? 4 : 1
    var pages = Array(repeating: UInt64(0), count: (rootFrames + 4) * 512)
    pages.withUnsafeMutableBufferPointer { p in
      var t = GuestRadixTables(format: format, arena: p, physicalBase: 0x4000_0000)!
      var seen: [UInt64] = []
      // Read; read and write; read and execute; all three. Nothing else.
      for (page, rights) in [UInt64(1), 3, 5, 7].enumerated() {
        let ipa = UInt64(page) << 12
        let installed = t.install(ipa: ipa, bytes: 4096, pinnedPA: 0x20000, permissions: rights)
        #expect(installed)
        let leaf = t.leaf(ipa) ?? 0
        #expect(leaf != 0 && !seen.contains(leaf))
        seen.append(leaf)
      }
      for rights: UInt64 in [0, 2, 4, 6, 8] {
        let refused = !t.install(ipa: 1 << 20, bytes: 4096, pinnedPA: 0x20000, permissions: rights)
        #expect(refused)
      }
    }
  }
}

@Test func radixTablesChangeOnePinnedPageWithoutDisturbingNeighbors() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    let rootFrames = format == .sv48x4 ? 4 : 1
    var pages = Array(repeating: UInt64(0), count: (rootFrames + 4) * 512)
    pages.withUnsafeMutableBufferPointer { storage in
      guard var table = GuestRadixTables(
        format: format, arena: storage, physicalBase: 0x4000_0000)
      else {
        Issue.record("init")
        return
      }
      let extentStart: UInt64 = 1 << 22
      let pinnedBase: UInt64 = 0x20000
      let installed = table.install(
        ipa: extentStart, bytes: 8192, pinnedPA: pinnedBase, permissions: 3)
      #expect(installed)
      let secondPage = extentStart + 4096
      guard let firstBefore = table.leaf(extentStart), let secondBefore = table.leaf(secondPage)
      else {
        Issue.record("installed leaves missing")
        return
      }
      var invalidations: [(ipa: UInt64, bytes: UInt64)] = []
      let trapped = table.changePinnedPagePermissions(
        extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase, permissions: 1,
        invalidate: { ipa, bytes in
          invalidations.append((ipa, bytes))
          return true
        })
      #expect(trapped)
      #expect(invalidations.count == 2)
      #expect(invalidations.allSatisfy { $0.ipa == secondPage && $0.bytes == 4096 })
      guard let secondTrapped = table.leaf(secondPage) else {
        Issue.record("changed leaf missing")
        return
      }
      #expect(table.leaf(extentStart) == firstBefore)
      #expect(secondTrapped != secondBefore)

      let wrongBackingAccepted = table.changePinnedPagePermissions(
        extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase + 4096,
        permissions: 3,
        invalidate: { _, _ in true })
      #expect(!wrongBackingAccepted)
      #expect(table.leaf(secondPage) == secondTrapped)
      #expect(invalidations.count == 2)

      let untrapped = table.changePinnedPagePermissions(
        extentStart: extentStart, ipa: secondPage, pinnedExtentBase: pinnedBase, permissions: 3,
        invalidate: { ipa, bytes in
          invalidations.append((ipa, bytes))
          return true
        })
      #expect(untrapped)
      #expect(table.leaf(secondPage) == secondBefore)
      #expect(invalidations.count == 4)
    }
  }
}

@Test func radixPinnedPagePermissionCostDoesNotGrowWithHistory() {
  var pages = Array(repeating: UInt64(0), count: 6 * 512)
  pages.withUnsafeMutableBufferPointer { storage in
    guard var table = GuestRadixTables(format: .ept, arena: storage, physicalBase: 0x4000_0000)
    else {
      Issue.record("init")
      return
    }
    let extentStart: UInt64 = 1 << 22
    let installed = table.install(ipa: extentStart, bytes: 4096, pinnedPA: 0x20000, permissions: 3)
    #expect(installed)
    let batch = 400
    var times: [UInt64] = []
    var failures = 0
    for round in 0..<10 {
      let start = radixClockNanoseconds()
      for iteration in 0..<batch {
        let changed = table.changePinnedPagePermissions(
          extentStart: extentStart, ipa: extentStart, pinnedExtentBase: 0x20000,
          permissions: (iteration & 1) == 0 ? 1 : 3,
          invalidate: { _, _ in true })
        if !changed { failures += 1 }
      }
      times.append(radixClockNanoseconds() - start)
    }
    print("radix pinned-page permission batch times (ns per \(batch)): \(times)")
    #expect(failures == 0)
    let early = times[..<5].sorted()[2]
    let late = times[5...].sorted()[2]
    #expect(late <= max(early * 2, 1_000_000))
  }
}

@Test func radixDeviceLeavesUseArchitecturalMMIOAttributesAndStayNonExecutable() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    let rootFrames = format == .sv48x4 ? 4 : 1
    var pages = Array(repeating: UInt64(0), count: (rootFrames + 4) * 512)
    pages.withUnsafeMutableBufferPointer { storage in
      guard var table = GuestRadixTables(
        format: format, arena: storage, physicalBase: 0x4000_0000, svpbmt: true)
      else {
        Issue.record("init")
        return
      }
      let ipa: UInt64 = 1 << 22
      let executeOnlyRefused = !table.installDevice(
        ipa: ipa, bytes: 4096, devicePA: 0x20000, permissions: 5)
      let executableWritableRefused = !table.installDevice(
        ipa: ipa, bytes: 4096, devicePA: 0x20000, permissions: 7)
      let deviceInstalled = table.installDevice(
        ipa: ipa, bytes: 4096, devicePA: 0x20000, permissions: 3)
      #expect(executeOnlyRefused)
      #expect(executableWritableRefused)
      #expect(deviceInstalled)
      guard let leaf = table.leaf(ipa) else {
        Issue.record("device leaf missing")
        return
      }
      switch format {
      case .sv48x4: #expect(leaf >> 61 & 3 == 2)
      case .npt: #expect(leaf & 0x18 == 0x18)
      case .ept: #expect(leaf >> 3 & 7 == 0)
      }
      let view = table.makeNestedStageTwoView()
      if case .translated(let host, let permissions) = view.translate(
        intermediateAddress: ipa + 0x40, operation: .write)
      {
        #expect(host == 0x20040)
        #expect(permissions.contains(.read))
        #expect(permissions.contains(.write))
        #expect(!permissions.contains(.execute))
      } else {
        Issue.record("device write did not translate")
      }
      if case .permission = view.translate(intermediateAddress: ipa, operation: .execute) {} else {
        Issue.record("device execute was not refused")
      }
    }
  }
}
