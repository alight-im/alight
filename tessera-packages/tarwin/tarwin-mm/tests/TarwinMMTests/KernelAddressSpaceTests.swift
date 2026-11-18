import TarwinMM
import Testing

@Test func kernelRegionsAreDisjointRandomizedAndNeverWritableExecutable() {
  var storage = [KernelRegion](repeating: KernelRegion(), count: 5)
  storage.withUnsafeMutableBufferPointer { regions in
    let layout = KernelAddressLayout(regions: regions)
    let direct = layout.install(kind: .directMap, base: 0x1000, size: 0x10000, randomSlide: nil)
    let stack = layout.install(kind: .kernelStack, base: 0x20000, size: 0x4000, randomSlide: 0)
    let overlap = layout.install(kind: .perCPU, base: 0x21000, size: 0x4000, randomSlide: 0)
    let unrandomized = layout.install(kind: .perCPU, base: 0x30000, size: 0x4000, randomSlide: nil)
    let percpu = layout.install(kind: .perCPU, base: 0x30000, size: 0x4000, randomSlide: 4096)
    let code = layout.install(kind: .code, base: 0x40000, size: 0x4000, randomSlide: nil)
    let tables = layout.install(kind: .pageTables, base: 0x50000, size: 0x4000, randomSlide: nil)
    #expect(direct && stack && !overlap && !unrandomized && percpu && code && tables)

    let directExecute = layout.permits(0x1000, length: 16, write: false, execute: true)
    let directWrite = layout.permits(0x1000, length: 16, write: true, execute: false)
    let stackWrite = layout.permits(0x20000, length: 16, write: true, execute: false)
    let stackExecute = layout.permits(0x20000, length: 16, write: false, execute: true)
    let codeExecute = layout.permits(0x40000, length: 16, write: false, execute: true)
    let codeWrite = layout.permits(0x40000, length: 16, write: true, execute: false)
    let writableTables = layout.pageTablesWritable()
    let tableWrite = layout.permits(0x50000, length: 16, write: true, execute: false)
    #expect(!directExecute && directWrite && stackWrite && !stackExecute)
    #expect(codeExecute && !codeWrite && writableTables && tableWrite)
  }
}

@Test func bootFinishSealsPageTablesAndBranchTargetsRejectWritableMemory() {
  var storage = [KernelRegion](repeating: KernelRegion(), count: 2)
  storage.withUnsafeMutableBufferPointer { regions in
    var layout = KernelAddressLayout(regions: regions)
    let installed = layout.install(kind: .pageTables, base: 0x50000, size: 0x4000, randomSlide: nil)
    let writableBefore = layout.pageTablesWritable()
    layout.finishBoot()
    let writableAfter = layout.pageTablesWritable()
    let writeAfter = layout.permits(0x50000, length: 16, write: true, execute: false)
    let readAfter = layout.permits(0x50000, length: 16, write: false, execute: false)
    #expect(installed && writableBefore && !writableAfter && !writeAfter && readAfter)

    let pads: [UInt64] = [0x41000, 0x42000]
    pads.withUnsafeBufferPointer { landingPads in
      let valid = validKernelBranchTarget(target: 0x41000, landingPads: landingPads, writable: false)
      let writable = validKernelBranchTarget(target: 0x41000, landingPads: landingPads, writable: true)
      let missing = validKernelBranchTarget(target: 0x43000, landingPads: landingPads, writable: false)
      #expect(valid && !writable && !missing)
    }
  }
}
