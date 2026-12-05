import TarwinHVNested
import Testing

@testable import TarwinHV

private func withRadixView(
  _ format: GuestRadixFormat,
  rootFrames: Int,
  _ body: (inout GuestRadixTables, GuestRadixStageTwoView) -> Void
) {
  var pages = Array(repeating: UInt64(0), count: (rootFrames + 6) * 512)
  pages.withUnsafeMutableBufferPointer { arena in
    var tables = GuestRadixTables(format: format, arena: arena, physicalBase: 0x4000_0000)!
    let view = tables.makeNestedStageTwoView()
    body(&tables, view)
  }
}

private func withArmView(
  _ body: (inout ArmStageTwo, ArmNestedStageTwoView, UnsafeMutableBufferPointer<UInt64>) -> Void
) {
  var pages = Array(repeating: UInt64(0), count: 5 * 2048)
  pages.withUnsafeMutableBufferPointer { arena in
    var tables = ArmStageTwo(arena: arena, physicalBase: 0x4000_0000)!
    let view = tables.makeNestedStageTwoView()
    body(&tables, view, arena)
  }
}

@Test func nestedStageTwoViewTranslatesByteOffsetsAndRights() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    withRadixView(format, rootFrames: format == .sv48x4 ? 4 : 1) { tables, view in
      let installed = tables.install(ipa: 0x2000, bytes: 8192, pinnedPA: 0x80_0000, permissions: 7)
      #expect(installed)
      #expect(
        view.translate(intermediateAddress: 0x2123, operation: .read)
          == .translated(hostAddress: 0x80_0123, permissions: .all))
      #expect(
        view.translate(intermediateAddress: 0x2123, operation: .write)
          == .translated(hostAddress: 0x80_0123, permissions: .all))
      #expect(
        view.translate(intermediateAddress: 0x2123, operation: .execute)
          == .translated(hostAddress: 0x80_0123, permissions: .all))
    }
  }
}

@Test func nestedStageTwoViewSeparatesMissingFromPermission() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    withRadixView(format, rootFrames: format == .sv48x4 ? 4 : 1) { tables, view in
      let installed = tables.install(ipa: 0x4000, bytes: 4096, pinnedPA: 0x90_0000, permissions: 1)
      #expect(installed)
      #expect(
        view.translate(intermediateAddress: 0x4001, operation: .write)
          == .permission(intermediateAddress: 0x4001, operation: .write))
      #expect(
        view.translate(intermediateAddress: 0x5000, operation: .read)
          == .missing(intermediateAddress: 0x5000))
    }
  }
}

@Test func nestedStageTwoViewFollowsLiveDetachAndReinstall() {
  for format: GuestRadixFormat in [.sv48x4, .npt, .ept] {
    withRadixView(format, rootFrames: format == .sv48x4 ? 4 : 1) { tables, view in
      let installed = tables.install(ipa: 0x6000, bytes: 4096, pinnedPA: 0xa0_0000, permissions: 3)
      #expect(installed)
      #expect(
        view.translate(intermediateAddress: 0x6000, operation: .write)
          == .translated(hostAddress: 0xa0_0000, permissions: .readWrite))
      let detached = tables.detach(ipa: 0x6000, bytes: 4096)
      #expect(detached)
      #expect(
        view.translate(intermediateAddress: 0x6000, operation: .read)
          == .missing(intermediateAddress: 0x6000))
      let reinstalled = tables.install(ipa: 0x6000, bytes: 4096, pinnedPA: 0xb0_0000, permissions: 5)
      #expect(reinstalled)
      #expect(
        view.translate(intermediateAddress: 0x6000, operation: .execute)
          == .translated(hostAddress: 0xb0_0000, permissions: .readExecute))
      #expect(
        view.translate(intermediateAddress: 0x6000, operation: .write)
          == .permission(intermediateAddress: 0x6000, operation: .write))
    }
  }
}

@Test func armNestedStageTwoViewTranslatesGranuleOffsetsAndRights() {
  withArmView { tables, view, _ in
    let granule = ArmStageTwo.pageSize
    let installedRW = tables.install(ipa: 0, bytes: 2 * granule, pinnedPA: 0x80_0000, permissions: 3)
    #expect(installedRW)
    #expect(
      view.translate(intermediateAddress: granule + 0x123, operation: .write)
        == .translated(hostAddress: 0x80_0000 + granule + 0x123, permissions: .readWrite))
    #expect(
      view.translate(intermediateAddress: granule + 0x123, operation: .execute)
        == .permission(intermediateAddress: granule + 0x123, operation: .execute))

    let executableIPA = UInt64(1) << 25
    let installedRX = tables.install(ipa: executableIPA, bytes: granule, pinnedPA: 0xa0_0000, permissions: 5)
    #expect(installedRX)
    #expect(
      view.translate(intermediateAddress: executableIPA + 0x321, operation: .execute)
        == .translated(hostAddress: 0xa0_0321, permissions: .readExecute))
    #expect(
      view.translate(intermediateAddress: executableIPA + 0x321, operation: .write)
        == .permission(intermediateAddress: executableIPA + 0x321, operation: .write))
  }
}

@Test func armNestedStageTwoViewFollowsLiveDetachAndReinstall() {
  withArmView { tables, view, _ in
    let granule = ArmStageTwo.pageSize
    let installedRO = tables.install(ipa: 0, bytes: granule, pinnedPA: 0x80_0000, permissions: 1)
    #expect(installedRO)
    #expect(
      view.translate(intermediateAddress: 0, operation: .read)
        == .translated(hostAddress: 0x80_0000, permissions: .read))
    let detached = tables.detach(ipa: 0, bytes: granule)
    #expect(detached)
    #expect(
      view.translate(intermediateAddress: 0, operation: .read)
        == .missing(intermediateAddress: 0))
    let reinstalled = tables.install(ipa: 0, bytes: granule, pinnedPA: 0xa0_0000, permissions: 5)
    #expect(reinstalled)
    #expect(
      view.translate(intermediateAddress: 0, operation: .execute)
        == .translated(hostAddress: 0xa0_0000, permissions: .readExecute))
  }
}

@Test func armNestedStageTwoViewFailsMalformedTablesClosed() {
  withArmView { tables, view, arena in
    let granule = ArmStageTwo.pageSize
    let installed = tables.install(ipa: 0, bytes: granule, pinnedPA: 0x80_0000, permissions: 3)
    #expect(installed)
    #expect(
      view.translate(intermediateAddress: 0, operation: .write)
        == .translated(hostAddress: 0x80_0000, permissions: .readWrite))

    let leaf = arena[2048]
    // A read-write-execute leaf is outside this stage-two format's admitted
    // permission set even though its HAP/XN bits are independently decodable.
    arena[2048] = leaf & ~(UInt64(1) << 54)
    #expect(
      view.translate(intermediateAddress: 0, operation: .execute)
        == .missing(intermediateAddress: 0))

    arena[2048] = leaf
    arena[0] = leaf
    #expect(
      view.translate(intermediateAddress: 0, operation: .read)
        == .missing(intermediateAddress: 0))
  }
}
