import Testing

@testable import TarwinHV

private func portIO(
  port: UInt64, sizeCode: UInt64, bits: UInt64 = 0,
  rax: UInt64 = 0, rcx: UInt64 = 0, memory: UInt64 = 0
) -> ExitRecord? {
  x64PortIOExit(
    qualification: port << 16 | bits << 3 | sizeCode,
    rax: rax, rcx: rcx, memoryAddress: memory)
}

@Test func x64ScalarPortIOUsesExactWidthDirectionAndData() throws {
  let out32 = try #require(portIO(port: 0x3f8, sizeCode: 3, rax: 0x1234_5678_9abc_def0))
  #expect(out32.reason == .portIo)
  #expect(out32.address == 0x3f8 && out32.width == 4)
  #expect(out32.write && out32.data == 0x9abc_def0)
  #expect(out32.registerIndex == 0)
  let outInfo = try #require(out32.portIO)
  #expect(outInfo.port == 0x3f8 && outInfo.width == 4 && !outInfo.input)
  #expect(!outInfo.string && !outInfo.repeated && !outInfo.immediatePort)
  #expect(outInfo.count == 1 && outInfo.memoryAddress == 0 && outInfo.data == 0x9abc_def0)

  let out8 = try #require(portIO(port: 0x80, sizeCode: 0, bits: 8, rax: 0xffff_ffff_ffff_ffa5))
  #expect(out8.write && out8.data == 0xa5 && out8.portIO?.immediatePort == true)
  let out16 = try #require(portIO(port: 0xcf8, sizeCode: 1, rax: 0xffff_ffff_ffff_1234))
  #expect(out16.write && out16.data == 0x1234)

  let input = try #require(portIO(port: 0x60, sizeCode: 0, bits: 1, rax: 0xffff))
  #expect(!input.write && input.data == 0)
  let inputInfo = try #require(input.portIO)
  #expect(inputInfo.input && !inputInfo.immediatePort && inputInfo.data == 0)
}

@Test func x64StringPortIOCarriesLinearMemoryAndArchitecturalCount() throws {
  let outs = try #require(
    portIO(port: 0x2f8, sizeCode: 1, bits: 6, rcx: 7, memory: 0x20_0000_1000))
  #expect(outs.write && outs.data == 0)
  let info = try #require(outs.portIO)
  #expect(info.string && info.repeated && !info.input)
  #expect(info.count == 7 && info.memoryAddress == 0x20_0000_1000)
  #expect(info.data == 0 && !info.immediatePort)

  let insOnce = try #require(
    portIO(port: 0x170, sizeCode: 3, bits: 3, memory: 0xffff_8000))
  let insInfo = try #require(insOnce.portIO)
  #expect(!insOnce.write && insInfo.input && insInfo.string && !insInfo.repeated)
  #expect(insInfo.count == 1 && insInfo.memoryAddress == 0xffff_8000)
}

@Test func x64ScalarRepPrefixIsReportedWithoutIteration() throws {
  let exit = try #require(portIO(port: 0x80, sizeCode: 0, bits: 4, rax: 0x5a))
  let info = try #require(exit.portIO)
  #expect(info.repeated && !info.string && info.count == 1)
  #expect(exit.write && exit.data == 0x5a)
}

@Test func x64PortIORejectsImpossibleOrReservedExitShape() {
  // Only byte, word and doubleword sizes exist in the architectural encoding.
  for sizeCode in [UInt64(2), 4, 5, 6, 7] {
    #expect(portIO(port: 0x80, sizeCode: sizeCode) == nil)
  }
  // Reserved low and high qualification bits cannot become policy input.
  for qualification in [UInt64(1 << 7), 1 << 15, 1 << 32, 0x8000_0000_0000_0000] {
    #expect(
      x64PortIOExit(qualification: qualification, rax: 0, rcx: 0, memoryAddress: 0) == nil)
  }
  // String instructions never have an immediate port, REP applies only to
  // string instructions, immediate ports are imm8, and REP with RCX=0 performs
  // no access and therefore cannot be the reported exit.
  #expect(portIO(port: 0x80, sizeCode: 0, bits: 2 | 8) == nil)
  #expect(portIO(port: 0x100, sizeCode: 0, bits: 8) == nil)
  #expect(portIO(port: 0x80, sizeCode: 0, bits: 2 | 4, rcx: 0) == nil)
}

@Test func x64PortIODecodeCostDoesNotGrowWithRepeatCount() {
  // A repeat count is reported, never walked: the largest count costs what
  // the smallest does, up to scheduling noise.
  var checksum: UInt64 = 0
  var elapsed: [Duration] = []
  for count in [UInt64(1), 4096, 0xffff_ffff] {
    var best = Duration.seconds(1)
    for _ in 0..<5 {
      let start = ContinuousClock.now
      for _ in 0..<500 {
        let exit = x64PortIOExit(
          qualification: 0x2f8 << 16 | 6 << 3 | 1,
          rax: 0, rcx: count, memoryAddress: 0x2000)
        if let exit { checksum &+= exit.address &+ UInt64(exit.portIO?.count ?? 0) }
      }
      best = min(best, ContinuousClock.now - start)
    }
    elapsed.append(best)
  }
  #expect(elapsed[2] <= max(elapsed[0] * 4, .milliseconds(5)))
  #expect(checksum != 0)
}
