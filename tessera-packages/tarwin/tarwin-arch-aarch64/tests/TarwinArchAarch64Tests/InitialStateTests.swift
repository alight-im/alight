import TarwinArchAarch64
import Testing

@available(macOS 26, *)
@Test func firstEntryChecksPrivateMappingsAndStartsWithoutStaleRegisters() throws {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 16384, alignment: 16)
  defer { bytes.deallocate() }
  guard var tables = ArmUserTranslation(backing: bytes, physical: 0x80_000, layout: .guarded) else {
    Issue.record("missing root"); return
  }
  let page: UInt64 = 16384, code: UInt64 = 1 << 32, top = (UInt64(1) << 43) + 8 * page
  let rx = code..<code+20, stack = top-page..<top, tcb = top+page+64
  func state(
    _ h: UInt64, _ pc: UInt64, _ s: Range<UInt64>, _ tp: UInt64,
    control: ArmInitialControlStack? = nil
  ) -> ArmInitialState? {
    ArmInitialState(
      tables: tables, entry: pc, imageRX: rx, bootstrapChannel: h, stack: s, tcb: tp,
      controlStack: control)
  }
  func map(_ va: UInt64, _ pa: UInt64, _ w: Bool, _ x: Bool) -> Bool {
    tables.insert(virtual: va, physical: pa, write: w, execute: x)
  }
  func mapControl(_ va: UInt64, _ pa: UInt64) -> Bool {
    tables.insertControlPage(virtual: va, physical: pa)
  }
  #expect(map(code, 0x40000, false, true))
  #expect(map(top-page, 0x44000, true, false))
  #expect(state(7, code+16, stack, tcb) == nil)
  #expect(map(top+page, 0x48000, true, false))
  let shadow = top + 3 * page ..< top + 5 * page
  #expect(mapControl(shadow.lowerBound, 0x50000))
  #expect(mapControl(shadow.lowerBound + page, 0x54000))
  guard let control = ArmInitialControlStack(
    tables: tables, shadow: shadow, physical: 0x50000, stackBytes: 9 * page)
  else { Issue.record("missing initial control stack"); return }
  #expect(state(7, code+16, stack, tcb) != nil)
  let s = try #require(state(7, code+16, stack, tcb, control: control))
  #expect(s.elr == code+16 && s.sp == top && s.tpidr == tcb && s.spsr == 0)
  #expect(s.fpcr == 0 && s.fpsr == 0 && s.gpr[0] == 7)
  #expect(s.userGCSPointer == shadow.upperBound - 8)
  #expect(s.userPermissionOverlay == ArmPermissionOverlay.userInitialRegister)
  for i in 1..<31 { #expect(s.gpr[i] == 0) }
  for i in 0..<64 { #expect(s.vectorHalves[i] == 0) }

  let frame = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.size + 16, alignment: 16)
  defer { frame.deallocate() }
  frame[ArmTrapLayout.size] = 0xa5
  #expect(s.writeTrapFrame(into: frame))
  #expect(frame[ArmTrapLayout.size] == 0xa5)
  let frameBase = try #require(frame.baseAddress)
  #expect(frameBase.load(fromByteOffset: 0, as: UInt64.self) == 7)
  #expect(frameBase.load(fromByteOffset: 8, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.sp, as: UInt64.self) == top)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.elr, as: UInt64.self) == code+16)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.spsr, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.esr, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.tpidr, as: UInt64.self) == tcb)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.fpcr, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.fpsr, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self) == shadow.upperBound - 8)
  #expect(
    frameBase.load(fromByteOffset: ArmTrapLayout.userPermissionOverlay, as: UInt64.self)
      == ArmPermissionOverlay.userInitialRegister)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.userPACKeyBank, as: UInt64.self) == 0)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.vectors, as: UInt64.self) == 0)
  let short = UnsafeMutableRawBufferPointer(
    start: frameBase, count: ArmTrapLayout.size - 1)
  #expect(!s.writeTrapFrame(into: short))
  let unaligned = UnsafeMutableRawBufferPointer(
    start: frameBase + 1, count: ArmTrapLayout.size)
  #expect(!s.writeTrapFrame(into: unaligned))

  #expect(state(0, code+16, stack, tcb) == nil)
  #expect(state(7, code, stack, tcb) == nil)
  #expect(state(7, code+4, stack, tcb) == nil)
  #expect(state(7, code+20, stack, tcb) == nil)
  #expect(state(7, code+16, stack, tcb+8) == nil)
  #expect(state(7, code+16, stack, top-page) == nil)
  #expect(state(7, code+16, top-page..<top+page, tcb) == nil)
  #expect(map(top-5*page, 0x4c000, false, false))
  #expect(state(7, code+16, stack, tcb) == nil)
}
