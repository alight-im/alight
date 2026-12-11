// What both halves of the probe agree on before the run: the values the
// kernel half publishes and the records the process half logs. Each half
// compiles its own copy; nothing but system calls passes between them.

enum Published {
  static let osCalVer: UInt32 = 202_611
  static let libTesseraAbi: UInt32 = 1
  static let buildId: UInt64 = 0x7461_7277_696e_3331
  /// Where the kernel half publishes the time page (Tarwin.md section
  /// 10.4), as a distance from the start of the process image, and how long
  /// the page is. The image and its stack leave the pages between untouched.
  /// A whole kernel maps the page read-only at the address of Appendix A.2;
  /// this probe has no memory manager, so the page is one of the process's
  /// own and only its content and the counter under it are the kernel's.
  static let timePageOffset: UInt64 = 0x10_0000
  static let timePageBytes = 4096
  /// The generation page follows the time page in the process image, as
  /// section 10.4 places it after the time page in the shared region.
  static let generationPageOffset: UInt64 = 0x10_1000
  static let generationPageBytes = 4096
  /// The generation page's fixed header (LT-031), and the virtual machine
  /// generation the kernel half publishes for the process.
  static let generationHeader: UInt64 = 0x314e_4547_0000_0000
  static let generationLow: UInt64 = 0x9e37_79b9_7f4a_7c15
  static let generationHigh: UInt64 = 0xd1b5_4a32_d192_ed03
  /// The system-information page follows the generation page, as Appendix
  /// A.2 places it in the shared region.
  static let systemInfoPageOffset: UInt64 = 0x10_2000
  static let systemInfoPageBytes = 4096
  /// The memory-object backing store: sixteen pages of the process image's
  /// memory after the shared pages, so the frames behind a memory object
  /// are memory the process reaches directly. A ring-backed port's rings
  /// live in those frames (Tarwin.md section 10.5): the kernel pins them
  /// and the process reads its completions without a kernel entry. The
  /// image and its stack leave these pages untouched.
  static let backingOffset: UInt64 = 0x10_4000
  static let backingPages = 16
  /// The process-wide trace enable map and this thread's canonical trace
  /// rings, placed immediately after the memory-object backing pages in the
  /// same user mapping. They are fixed probe pages rather than Memory-object
  /// frames: the machine publishes no translations for mappings it composes,
  /// while the no-entry trace surface still needs shared memory both halves
  /// can inspect byte for byte.
  static let traceEnableMapOffset: UInt64 = 0x11_4000
  static let traceEnableMapBytes = 4096
  /// The one thread control block used as the trace writer's opaque native
  /// thread identity. It occupies only the first 64 bytes of the otherwise
  /// unused page between the bitmap and rings.
  static let traceThreadControlBlockOffset: UInt64 = 0x11_5000
  static let traceRingOffset: UInt64 = 0x11_8000
  static let traceRingCapacity: UInt64 = 64
  static let traceRingBytes = 20_480
  /// A second ring exercises full-ring loss after the first keeps its exact
  /// one-record-of-each-kind history. It begins where the first ends. The
  /// third follows it and exercises reuse of a consumed slot.
  static let traceFullRingOffset: UInt64 = 0x11_d000
  static let traceReuseRingOffset: UInt64 = 0x12_2000
  /// The one-CPU probe machine the kernel half describes. `arch` is the
  /// wire value of the instruction set this half is compiled for.
  static var machineArch: UInt32 {
    #if arch(arm64)
      return 0
    #elseif arch(x86_64)
      return 1
    #else
      return 2
    #endif
  }
  static let machineMemoryTotal: UInt64 = 128 << 20
  static let machineCacheLineSize: UInt32 = 64
  static let kernelVersionMajor: UInt32 = 0
  static let kernelVersionMinor: UInt32 = 1
  static let kernelVersionPatch: UInt32 = 0
}

enum Script {
  static let subsystem: StaticString = "tessera.libtessera"
  static let category: StaticString = "target-probe"
  static let shortMessage: StaticString = "an unprivileged process reached the kernel"
  /// Long enough that the kernel's copy of it spans many words and ends
  /// inside one.
  static let longMessage: StaticString =
    "Log.write takes seven words, so they travel in a block the kernel copies from this process"
  /// What the process names its event.
  static let objectName: StaticString = "probe event"
  /// The startup entitlement set carries these two names in sorted order.
  static let powerWakeEntitlement: StaticString = "tessera.power.wake"
  static let realtimeEntitlement: StaticString = "tessera.thread.realtime"
  static let missingEntitlement: StaticString = "tessera.probe.absent"
  /// The levels of the two records, as the numbers that cross the boundary.
  static let shortLevel: UInt32 = 3
  static let longLevel: UInt32 = 5
  /// How often the process asks the kernel for a clock it has; every other
  /// reading comes from the time page.
  static let clockReads: UInt64 = 2
  /// Two thread generators are seeded: one seed each, however often they draw.
  static let randomSeeds: UInt64 = 2
  /// The trace ring carries one record of each kind, all in this enabled
  /// category. A second category stays disabled, so its events leave no
  /// record, no drop count and no kernel entry.
  static let traceCategory: StaticString = "probe-trace"
  static let traceDisabledCategory: StaticString = "probe-trace-disabled"
  static let traceSliceName: StaticString = "slice"
  static let traceArguments: StaticString = "alpha"
  static let traceInstantName: StaticString = "mark"
  static let traceLongInstantName: StaticString = "probe-target-long-name-0123456789abcdef0123456789"
  static let traceCounterName: StaticString = "count"
  static let traceFlowName: StaticString = "flow"
  static let traceCounterValue: Int64 = -7
  static let traceFlowId: UInt64 = 0x5441_5257_494e_4657
  static let traceEventCount: UInt64 = 5

  static func traceHash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
    var hash = digestSeed
    for byte in bytes {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
  }

  /// The bit of `traceCategory` in LibTessera's fixed 4 KiB enable bitmap.
  static func traceEnableBit() -> UInt64 {
    let hash = traceHash(bytes(traceCategory))
    return (hash ^ (hash >> 32)) & UInt64((Published.traceEnableMapBytes * 8) - 1)
  }

  static func mix(_ part: UnsafeRawBufferPointer, into digest: inout UInt64) {
    for byte in part { digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    digest = (digest ^ UInt64(part.count)) &* 0x0000_0100_0000_01b3
  }
  static func mix(level: UInt32, into digest: inout UInt64) {
    digest = (digest ^ UInt64(level)) &* 0x0000_0100_0000_01b3
  }
  static func bytes(_ text: StaticString) -> UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
  }
  static let digestSeed: UInt64 = 0xcbf2_9ce4_8422_2325
  /// The digest a log holds after exactly the two scripted records.
  static func expectedDigest() -> UInt64 {
    var digest = digestSeed
    mix(level: shortLevel, into: &digest)
    mix(bytes(subsystem), into: &digest)
    mix(bytes(category), into: &digest)
    mix(bytes(shortMessage), into: &digest)
    mix(level: longLevel, into: &digest)
    mix(bytes(subsystem), into: &digest)
    mix(bytes(category), into: &digest)
    mix(bytes(longMessage), into: &digest)
    return digest
  }
}
