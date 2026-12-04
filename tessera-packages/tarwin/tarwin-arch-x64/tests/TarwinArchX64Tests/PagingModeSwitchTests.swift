import TarwinArchX64
import Testing

private let high = x64KernelHalfBase(la57: true)

/// A page as the composition has it before publishing: the template's magic
/// in place, everything else not yet written.
private func switchPage() -> UnsafeMutableRawBufferPointer {
  let page = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64FiveLevelSwitch.pageBytes, alignment: 4096)
  page.initializeMemory(as: UInt8.self, repeating: 0xf4)
  page.storeBytes(
    of: X64FiveLevelSwitch.magic.littleEndian, toByteOffset: X64FiveLevelSwitch.magicOffset,
    as: UInt32.self)
  return page
}

@Test func fiveLevelSwitchPublicationNamesThePageItLiesIn() {
  let page = switchPage()
  defer { page.deallocate() }
  let physical: UInt64 = 0x9_f000
  #expect(
    X64FiveLevelSwitch.encode(
      into: page, physical: physical, root: 0x20_0000, continuation: high + 0x10_1000,
      stackTop: high + 0x20_0000, argument: 0x1234_5678_9abc_def0, entry32: 0x94, entry64: 0xd3))
  guard let decoded = X64FiveLevelSwitch.decode(UnsafeRawBufferPointer(page)) else {
    Issue.record("decode failed")
    return
  }
  #expect(decoded.root == 0x20_0000)
  #expect(decoded.continuation == high + 0x10_1000)
  #expect(decoded.stackTop == high + 0x20_0000)
  #expect(decoded.argument == 0x1234_5678_9abc_def0)
  // Both far targets and the descriptor table are addresses inside the
  // page, wherever it was placed.
  #expect(UInt64(decoded.far32) == physical + 0x94)
  #expect(UInt64(decoded.far64) == physical + 0xd3)
  #expect(decoded.descriptors > physical)
  #expect(decoded.descriptors < physical + 4096)

  // The same template published at another address moves all three with it.
  let other = switchPage()
  defer { other.deallocate() }
  #expect(
    X64FiveLevelSwitch.encode(
      into: other, physical: physical + 0x3000, root: 0x20_0000, continuation: high + 0x10_1000,
      stackTop: high + 0x20_0000, argument: 0, entry32: 0x94, entry64: 0xd3))
  guard let moved = X64FiveLevelSwitch.decode(UnsafeRawBufferPointer(other)) else {
    Issue.record("decode failed")
    return
  }
  #expect(moved.far32 == decoded.far32 + 0x3000)
  #expect(moved.far64 == decoded.far64 + 0x3000)
  #expect(moved.descriptors == decoded.descriptors + 0x3000)
}

@Test func fiveLevelSwitchPublicationLeavesTheTemplateBytesAlone() {
  let page = switchPage()
  defer { page.deallocate() }
  #expect(
    X64FiveLevelSwitch.encode(
      into: page, physical: 0x8000, root: 0x20_0000, continuation: high + 0x1000,
      stackTop: high + 0x8000, argument: 7, entry32: 0x94, entry64: 0xd3))
  // The entry, the selectors after the far offsets, the limit of the
  // descriptor-table register image, the descriptors and the code are the
  // template's: none of them is rewritten.
  var untouched = [0, 1, 2, 3, 4, 5, 6, 7]
  untouched += [X64FiveLevelSwitch.far32Offset + 4, X64FiveLevelSwitch.far32Offset + 5]
  untouched += [X64FiveLevelSwitch.far64Offset + 4, X64FiveLevelSwitch.far64Offset + 5]
  untouched += [
    X64FiveLevelSwitch.descriptorRegisterOffset, X64FiveLevelSwitch.descriptorRegisterOffset + 1,
  ]
  untouched += Array(X64FiveLevelSwitch.descriptorsOffset..<X64FiveLevelSwitch.pageBytes)
  for offset in untouched {
    #expect(page[offset] == 0xf4, "offset \(offset)")
  }
}

@Test func fiveLevelSwitchPublicationRefusesWhatThe32BitPartCannotLoad() {
  let page = switchPage()
  defer { page.deallocate() }
  let before = Array(page)
  func refused(
    physical: UInt64 = 0x8000, root: UInt64 = 0x20_0000, continuation: UInt64 = high + 0x1000,
    stackTop: UInt64 = high + 0x8000, entry32: UInt16 = 0x94, entry64: UInt16 = 0xd3
  ) -> Bool {
    !X64FiveLevelSwitch.encode(
      into: page, physical: physical, root: root, continuation: continuation,
      stackTop: stackTop, argument: 0, entry32: entry32, entry64: entry64)
      && Array(page) == before
  }
  // The page and the root are loaded as 32-bit values and are whole pages.
  #expect(refused(physical: 0))
  #expect(refused(physical: 0x8010))
  #expect(refused(physical: 1 << 32))
  #expect(refused(root: 0))
  #expect(refused(root: 0x20_0800))
  #expect(refused(root: 1 << 32))
  #expect(refused(root: 0x8000))
  // The continuation and the stack are in the five-level kernel half.
  #expect(refused(continuation: 0x10_0000))
  #expect(refused(continuation: 0x00ff_ffff_ffff_f000))
  #expect(refused(stackTop: 0))
  #expect(refused(stackTop: 0x20_0000))
  #expect(refused(stackTop: high + 0x8008))
  // Far targets lie in the page's code and are distinct.
  #expect(refused(entry32: 0x10))
  #expect(refused(entry64: 0x10))
  #expect(refused(entry32: 0xd3))
  #expect(refused(entry64: 4096))
  // A four-level kernel address is a five-level one too.
  #expect(
    X64FiveLevelSwitch.encode(
      into: page, physical: 0x8000, root: 0x20_0000,
      continuation: x64KernelHalfBase(la57: false) + 0x1000,
      stackTop: x64KernelHalfBase(la57: false) + 0x8000, argument: 0, entry32: 0x94,
      entry64: 0xd3))
}

@Test func fiveLevelSwitchPublicationNeedsTheTemplateInThePage() {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { page.deallocate() }
  page.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(
    !X64FiveLevelSwitch.encode(
      into: page, physical: 0x8000, root: 0x20_0000, continuation: high + 0x1000,
      stackTop: high + 0x8000, argument: 0, entry32: 0x94, entry64: 0xd3))
  #expect(page.allSatisfy { $0 == 0 })
  #expect(X64FiveLevelSwitch.decode(UnsafeRawBufferPointer(page)) == nil)
  let short = UnsafeMutableRawBufferPointer(rebasing: switchPage()[0..<2048])
  defer { short.deallocate() }
  #expect(
    !X64FiveLevelSwitch.encode(
      into: short, physical: 0x8000, root: 0x20_0000, continuation: high + 0x1000,
      stackTop: high + 0x8000, argument: 0, entry32: 0x94, entry64: 0xd3))
}

/// Build a root that identity-maps `mapped` and try to finish it as a hop
/// root for `page`. Returns the finished root's address and page, or nil.
private func hopRoot(
  mapping mapped: [UInt64], page: UInt64, la57: Bool = false, kernelHalf: Bool = false
) -> (physical: UInt64, switchPage: UInt64)? {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate(); kernelBacking.deallocate() }
  guard
    var root = X64TransitionTranslation(
      backing: backing, physical: 0x110_0000, paBits: 40, la57: la57),
    var kernel = X64KernelTranslation(
      backing: kernelBacking, physical: 0x800_0000, paBits: 40, la57: la57)
  else { return nil }
  for physical in mapped {
    guard root.insertIdentityCode(physical: physical) else { return nil }
  }
  let before = root.hasKernelHalf
  if kernelHalf {
    guard
      kernel.insert(
        virtual: x64KernelHalfBase(la57: la57), physical: 0x90_0000, write: false, execute: true),
      kernel.freezeTemplate(), root.importKernelHalf(kernel), !before, root.hasKernelHalf
    else { return nil }
  } else if before {
    return nil
  }
  guard let finished = root.finishFiveLevelHop(switchPage: page) else { return nil }
  return (finished.physical, finished.switchPage)
}

@Test func fiveLevelHopRootIsFourLevelMapsThePageAndHasNoKernelHalf() {
  let page: UInt64 = 0x9_f000
  // A four-level root that maps the page finishes and names it.
  let finished = hopRoot(mapping: [0x20_0000, page], page: page)
  #expect(finished?.physical == 0x110_0000)
  #expect(finished?.switchPage == page)
  // One that does not map the page, whose page is above 4 GiB or not a
  // page, or that is five-level, does not.
  #expect(hopRoot(mapping: [0x20_0000], page: page) == nil)
  #expect(hopRoot(mapping: [1 << 32], page: 1 << 32) == nil)
  #expect(hopRoot(mapping: [page], page: page + 8) == nil)
  #expect(hopRoot(mapping: [page], page: page, la57: true) == nil)
  // A root that shares a kernel half is a transition root, not a hop root.
  #expect(hopRoot(mapping: [page], page: page, kernelHalf: true) == nil)
}
