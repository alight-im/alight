import Testing
import TarwinArchX64

private let tssImageBytes = X64IOPermissionLayout.tssBytesWithBitmap

private func withCompleteTSS<R>(
  _ body: (UnsafeMutableRawBufferPointer) throws -> R
) rethrows -> R {
  var image = [UInt8](repeating: 0, count: tssImageBytes)
  return try image.withUnsafeMutableBytes { storage in
    let written = x64WriteTSSWithIOPermissions(
      into: storage,
      rsp0: 0xffff_8000_0010_0000,
      ist: (0xffff_8000_0020_0000, 0xffff_8000_0021_0000, 0xffff_8000_0022_0000,
            0xffff_8000_0023_0000, 0xffff_8000_0024_0000, 0xffff_8000_0025_0000,
            0xffff_8000_0026_0000))
    #expect(written)
    return try body(storage)
  }
}

private func withThreadBitmap<R>(
  _ body: (UnsafeMutableRawBufferPointer) throws -> R
) rethrows -> R {
  var bitmap = [UInt8](repeating: 0, count: X64IOPermissionLayout.totalBitmapBytes)
  return try bitmap.withUnsafeMutableBytes { storage in
    #expect(x64InitializeIOPermissionBitmap(into: storage))
    return try body(storage)
  }
}

private func tssBitmapSlice(
  of tss: UnsafeMutableRawBufferPointer
) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer(
    start: tss.baseAddress!.advanced(by: X64IOPermissionLayout.tssBytes),
    count: X64IOPermissionLayout.totalBitmapBytes)
}

@Test func completeTSSPublicationStartsWithActiveFailClosedBitmap() {
  withCompleteTSS { tss in
    #expect(x64ReadTSSIOMapBase(in: UnsafeRawBufferPointer(tss)) == X64TSSIOMapBase.bitmap)
    #expect(x64TSSIOBitmapActive(in: UnsafeRawBufferPointer(tss)) == true)
    // The serialized bitmap refuses every port before composition clears any.
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(tssBitmapSlice(of: tss)), port: 0x3f8) == false)
  }
}

@Test func switchingToARightslessThreadPublishesDenyAllWithoutCopying() {
  withCompleteTSS { tss in
    let bitmapBefore = Array(tssBitmapSlice(of: tss))
    #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: nil))
    #expect(x64ReadTSSIOMapBase(in: UnsafeRawBufferPointer(tss)) == X64TSSIOMapBase.denyAll)
    #expect(x64TSSIOBitmapActive(in: UnsafeRawBufferPointer(tss)) == false)
    // The deny-all install is the two-byte base store alone: nothing in the
    // in-segment bitmap area is touched on the rightsless path.
    #expect(Array(tssBitmapSlice(of: tss)) == bitmapBefore)
  }
}

@Test func switchingToAPortOwningThreadInstallsItsExactRights() {
  withCompleteTSS { tss in
    withThreadBitmap { thread in
      #expect(x64SetIOPortPermission(in: thread, port: 0x3f8, allowed: true))
      #expect(x64SetIOPortRangePermission(in: thread, start: 0x60, count: 2, allowed: true))
      // Start from the rightsless state so the install must both copy and
      // reactivate.
      #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: nil))
      #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(thread)))
      #expect(x64ReadTSSIOMapBase(in: UnsafeRawBufferPointer(tss)) == X64TSSIOMapBase.bitmap)
      let installed = UnsafeRawBufferPointer(tssBitmapSlice(of: tss))
      #expect(x64IOPortAllowed(in: installed, port: 0x3f8) == true)
      #expect(x64IOPortAllowed(in: installed, port: 0x60) == true)
      #expect(x64IOPortAllowed(in: installed, port: 0x61) == true)
      #expect(x64IOPortAllowed(in: installed, port: 0x62) == false)
      #expect(x64IOPortAllowed(in: installed, port: 0x3f7) == false)
      #expect(x64IOPortAccessAllowed(in: installed, port: 0x3f8, width: 4) == false)
      #expect(x64IOPortAccessAllowed(in: installed, port: 0x60, width: 2) == true)
    }
  }
}

@Test func aSecondSwitchReplacesRightsExactly() {
  withCompleteTSS { tss in
    withThreadBitmap { first in
      #expect(x64SetIOPortPermission(in: first, port: 0x3f8, allowed: true))
      #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(first)))
    }
    withThreadBitmap { second in
      #expect(x64SetIOPortPermission(in: second, port: 0x2f8, allowed: true))
      #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(second)))
      let installed = UnsafeRawBufferPointer(tssBitmapSlice(of: tss))
      // The first thread's port is revoked by the replacement install, not
      // merged: rights are the incoming thread's complete bitmap.
      #expect(x64IOPortAllowed(in: installed, port: 0x3f8) == false)
      #expect(x64IOPortAllowed(in: installed, port: 0x2f8) == true)
    }
  }
}

@Test func malformedThreadBitmapMutatesNoTSSState() {
  withCompleteTSS { tss in
    // Put the TSS into a known active state with one port permitted.
    withThreadBitmap { valid in
      #expect(x64SetIOPortPermission(in: valid, port: 0x3f8, allowed: true))
      #expect(x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(valid)))
    }
    let imageBefore = Array(tss)

    // Wrong byte count: not the architectural bitmap image at all.
    var short = [UInt8](repeating: 0xff, count: X64IOPermissionLayout.totalBitmapBytes - 1)
    short.withUnsafeMutableBytes { storage in
      #expect(!x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(storage)))
    }
    // Corrupted terminator: the source's evidence of completeness is gone.
    withThreadBitmap { corrupt in
      corrupt[X64IOPermissionLayout.bitmapBytes] = 0
      #expect(!x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(corrupt)))
    }
    #expect(Array(tss) == imageBefore)
    #expect(x64IOPortAllowed(
      in: UnsafeRawBufferPointer(tssBitmapSlice(of: tss)), port: 0x3f8) == true)
  }
}

@Test func onlyTheTwoTarwinIOMapBasesArePublishable() {
  withCompleteTSS { tss in
    let before = Array(tss)
    for refused: UInt16 in [0, 1, 103, 105, 8_296, 8_297, 0xfffe] {
      #expect(!x64PublishTSSIOMapBase(in: tss, base: refused))
      #expect(!X64TSSIOMapBase.publishable(refused))
    }
    #expect(Array(tss) == before)
    #expect(X64TSSIOMapBase.publishable(X64TSSIOMapBase.bitmap))
    #expect(X64TSSIOMapBase.publishable(X64TSSIOMapBase.denyAll))
  }
}

@Test func activatingTheBitmapRequiresTheCompleteImageShape() {
  // A 104-byte TSS storage cannot activate an in-segment bitmap it does not
  // contain, while the deny-all publication is valid there: no bitmap is
  // consulted in that state, so no memory beyond the base TSS is read.
  var short = [UInt8](repeating: 0, count: X64IOPermissionLayout.tssBytes)
  short.withUnsafeMutableBytes { storage in
    #expect(!x64PublishTSSIOMapBase(in: storage, base: X64TSSIOMapBase.bitmap))
    #expect(x64PublishTSSIOMapBase(in: storage, base: X64TSSIOMapBase.denyAll))
    #expect(x64ReadTSSIOMapBase(in: UnsafeRawBufferPointer(storage)) == X64TSSIOMapBase.denyAll)
  }
  // Truncated reads are malformed evidence, not a bitmap state.
  var tiny = [UInt8](repeating: 0, count: 100)
  tiny.withUnsafeMutableBytes { storage in
    #expect(x64ReadTSSIOMapBase(in: UnsafeRawBufferPointer(storage)) == nil)
    #expect(x64TSSIOBitmapActive(in: UnsafeRawBufferPointer(storage)) == nil)
    #expect(!x64SwitchIOPermissions(inTSS: storage, copyFrom: nil))
  }
}

// The rightsless install is the hot path of every ordinary thread switch:
// its cost must stay the fixed two-byte publication however many switches
// the CPU has already performed.
@Test func rightslessSwitchCostIsFlatAcrossSwitchHistory() {
  withCompleteTSS { tss in
    withThreadBitmap { thread in
      let clock = ContinuousClock()
      func roundTrip() {
        // Alternate the two states so neither install is a hardware no-op
        // the composition could skip.
        if !x64SwitchIOPermissions(inTSS: tss, copyFrom: UnsafeRawBufferPointer(thread))
          || !x64SwitchIOPermissions(inTSS: tss, copyFrom: nil)
        {
          Issue.record("switch round trip failed")
        }
      }
      func measure(_ count: Int) -> Duration {
        clock.measure { for _ in 0..<count { roundTrip() } }
      }
      let early = measure(2_000)
      _ = measure(100_000)
      let late = measure(2_000)
      print("x64 io-permission switch round trip: \(early / 2_000) early, \(late / 2_000) after 100,000 round trips")
      #expect(late < early * 8 + .milliseconds(5))
    }
  }
}

private func withUserFrame<R>(
  flags: UInt64, _ body: (inout X64TrapFrame) throws -> R
) rethrows -> R {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  func store(_ offset: Int, _ value: UInt64) {
    bytes.baseAddress!.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }
  store(X64TrapLayout.fromUser, 1)
  store(X64TrapLayout.rflags, flags)
  store(X64TrapLayout.rip, 0x1_0000_0000)
  store(X64TrapLayout.rsp, 0x1_0000_1000)
  store(X64TrapLayout.cs, 0x1b)
  store(X64TrapLayout.ss, 0x23)
  var frame = X64TrapFrame(bytes: bytes)!
  return try body(&frame)
}

@Test func userFrameProtectionShapeIsProvedAtResume() {
  // Ordinary user state: IF set, plus condition, trap, direction, resume and
  // alignment-check bits user mode may legitimately carry.
  withUserFrame(flags: 0x202 | 1 | 0x40 | 1 << 8 | 1 << 10 | 1 << 16 | 1 << 18) { frame in
    let canResume = frame.canResumeUser(la57: false)
    #expect(canResume)
  }
  // IOPL in either bit would bypass every port-permission decision and hand
  // ring three control of the interrupt flag through POPF.
  for ioplShift: UInt64 in [12, 13] {
    withUserFrame(flags: 0x202 | 1 << ioplShift) { frame in
      let canResume = frame.canResumeUser(la57: false)
      #expect(!canResume)
    }
  }
  // Nested-task and virtual-8086 state are not long-mode user shapes.
  withUserFrame(flags: 0x202 | 1 << 14) { frame in
    let canResume = frame.canResumeUser(la57: false)
    #expect(!canResume)
  }
  withUserFrame(flags: 0x202 | 1 << 17) { frame in
    let canResume = frame.canResumeUser(la57: false)
    #expect(!canResume)
  }
  // The fixed-one bit is architectural encoding, not optional state.
  withUserFrame(flags: 0x200) { frame in
    let canResume = frame.canResumeUser(la57: false)
    #expect(!canResume)
  }
  #expect(X64TrapFrame.x64UserFrameFlagsValid(0x202))
  #expect(!X64TrapFrame.x64UserFrameFlagsValid(0x202 | 3 << 12))
  #expect(!X64TrapFrame.x64UserFrameFlagsValid(0x202 | 1 << 14))
  #expect(!X64TrapFrame.x64UserFrameFlagsValid(0x202 | 1 << 17))
  #expect(!X64TrapFrame.x64UserFrameFlagsValid(0x200))
}
