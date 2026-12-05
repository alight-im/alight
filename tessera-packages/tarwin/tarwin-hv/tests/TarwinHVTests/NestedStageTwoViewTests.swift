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
