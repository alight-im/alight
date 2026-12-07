import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinKernelCalls
import Testing

// Each test drives the typed surface and checks what the kernel's own
// decoder understood, on every instruction set.

@Test func logRecordsReachTheKernelAsWritten() throws {
  try onEveryISA { tessera, seen in
    let subsystem = bytes("app.sync"), category = bytes("net"), message = bytes("connected")
    try subsystem.withUnsafeBytes { s in
      try category.withUnsafeBytes { c in
        try message.withUnsafeBytes { m in
          try tessera.logWrite(.warning, subsystem: s, category: c, message: m)
        }
      }
    }
    #expect(seen.log.count == 1)
    #expect(seen.log[0].level == LogLevel.warning.rawValue)
    #expect(seen.log[0].subsystem == "app.sync")
    #expect(seen.log[0].category == "net")
    #expect(seen.log[0].message == "connected")
  }
}

@Test func anOverlongLogMessageIsCutNotRefused() throws {
  try onEveryISA { tessera, seen in
    let long = [UInt8](repeating: UInt8(ascii: "x"), count: 10_000)
    try long.withUnsafeBytes { m in
      try tessera.logWrite(
        .info, subsystem: UnsafeRawBufferPointer(start: nil, count: 0),
        category: UnsafeRawBufferPointer(start: nil, count: 0), message: m)
    }
    #expect(seen.log.count == 1)
    #expect(long.starts(with: Array(seen.log[0].message.utf8)))
    #expect(!seen.log[0].message.isEmpty)
  }
}

@Test func logAndTraceTextIsUTF8BeforeEntry() throws {
  try onEveryISA { tessera, seen in
    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    try malformed.withUnsafeBytes { bad in
      refused { try tessera.logWrite(.info, subsystem: bad, category: bad, message: bad) }
      let malformedCategoryEnabled = tessera.traceEnabled(category: bad)
      #expect(!malformedCategoryEnabled)
      refused { try tessera.traceBegin(category: bad, name: bad) }
      refused { try tessera.traceInstant(category: bad, name: bad) }
      refused { try tessera.traceCounter(category: bad, name: bad, value: 1) }
      refused { try tessera.traceFlow(category: bad, name: bad, flowId: 1, phase: .start) }
      refused { try tessera.traceEnd(category: bad) }
    }
    let truncated: [UInt8] = [0xC3]
    refused {
      try truncated.withUnsafeBytes {
        try tessera.logWrite(
          .info, subsystem: UnsafeRawBufferPointer(start: nil, count: 0),
          category: UnsafeRawBufferPointer(start: nil, count: 0), message: $0)
      }
    }
    #expect(seen.log.isEmpty && seen.trace.isEmpty)
    #expect(tessera.gate.entries == 0)
  }
}

@Test func anOverlongLogMessageIsCutAtAScalarBoundary() throws {
  try onEveryISA { tessera, seen in
    var long = [UInt8](repeating: UInt8(ascii: "x"), count: 4_095)
    long += [0xC3, 0xA9, UInt8(ascii: "z")]
    try long.withUnsafeBytes { message in
      try tessera.logWrite(
        .info, subsystem: UnsafeRawBufferPointer(start: nil, count: 0),
        category: UnsafeRawBufferPointer(start: nil, count: 0), message: message)
    }
    #expect(seen.log.count == 1)
    #expect(seen.log[0].message == String(repeating: "x", count: 4_095))
  }
}

@Test func traceEventsCarryTheirNamesAndValues() throws {
  try onEveryISA { tessera, seen in
    seen.enabledCategories = ["render"]
    let render = bytes("render"), idle = bytes("idle"), frame = bytes("frame"), args = bytes("n=3")
    try render.withUnsafeBytes { category in
      try frame.withUnsafeBytes { name in
        try args.withUnsafeBytes { arguments in
          let on = tessera.traceEnabled(category: category)
          let off = idle.withUnsafeBytes { tessera.traceEnabled(category: $0) }
          #expect(on && !off)
          try tessera.traceBegin(category: category, name: name, arguments: arguments)
          try tessera.traceCounter(category: category, name: name, value: -7)
          try tessera.traceFlow(category: category, name: name, flowId: 99, phase: .end)
          try tessera.traceInstant(category: category, name: name)
          try tessera.traceEnd(category: category)
        }
      }
    }
    #expect(
      seen.trace == [
        "begin render frame n=3", "counter render frame -7",
        "flow render frame 99 \(FlowPhase.end.rawValue)", "instant render frame ", "end render",
      ])
  }
}

@Test func powerReadDecodesTheKernelRecord() throws {
  try onEveryISA { tessera, seen in
    seen.power.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: UInt32(81).littleEndian, toByteOffset: 0, as: UInt32.self)
      raw.storeBytes(of: UInt32(2).littleEndian, toByteOffset: 4, as: UInt32.self)
      raw.storeBytes(of: UInt8(1), toByteOffset: 16, as: UInt8.self)
      raw.storeBytes(of: UInt64(5_000).littleEndian, toByteOffset: 56, as: UInt64.self)
    }
    let info = try tessera.powerRead()
    #expect(info.batteryPercent == 81)
    #expect(info.batteryState == 2)
    #expect(info.lowPowerMode)
    #expect(info.updated == 5_000)
  }
}

@Test func wakeLocksAndScheduledWakesArriveWhole() throws {
  try onEveryISA { tessera, seen in
    let reason = bytes("upload")
    try reason.withUnsafeBytes {
      try tessera.wakeLockAcquire(
        kind: .network, reason: $0, timeout: 30, port: Handle(raw: 9), key: 4)
    }
    try tessera.powerScheduleWake(deadline: 1_000, tolerance: 50, port: Handle(raw: 9), key: 5)
    #expect(seen.wakeLocks.count == 1)
    #expect(seen.wakeLocks[0].kind == WakeLockKind.network.rawValue)
    #expect(seen.wakeLocks[0].reason == "upload")
    #expect(seen.wakeLocks[0].timeout == 30)
    #expect(seen.wakeLocks[0].key == 4)
    #expect(seen.wakes.count == 1)
    #expect(seen.wakes[0].deadline == 1_000 && seen.wakes[0].tolerance == 50)
    #expect(seen.wakes[0].port == 9 && seen.wakes[0].key == 5)

    let long = [UInt8](repeating: 1, count: 500)
    refused {
      try long.withUnsafeBytes {
        try tessera.wakeLockAcquire(
          kind: .cpu, reason: $0, timeout: 0, port: Handle(raw: 9), key: 4)
      }
    }
    #expect(seen.wakeLocks.count == 1)

    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    refused {
      try malformed.withUnsafeBytes {
        try tessera.wakeLockAcquire(
          kind: .cpu, reason: $0, timeout: 0, port: Handle(raw: 9), key: 4)
      }
    }
    #expect(seen.wakeLocks.count == 1)
  }
}

@Test func clocksReadThroughTheKernel() throws {
  try onEveryISA { tessera, seen in
    seen.clocks = [Clock.threadCpu.rawValue: 123, Clock.monotonic.rawValue: 77]
    seen.details = RealtimeDetailsState(
      monotonicOffset: -40, synchronised: true, lastSet: 11, errorBound: 3)
    let cpu = try tessera.timeRead(.threadCpu)
    let monotonic = try tessera.timeRead(.monotonic)
    #expect(cpu == 123 && monotonic == 77)
    // A clock the kernel cannot serve is an error, never a zero.
    refused { try tessera.timeRead(.realtime) }
    let details = try tessera.timeRealtimeDetails()
    #expect(details.monotonicOffset == -40)
    #expect(details.synchronised)
    #expect(details.lastSet == 11 && details.errorBound == 3)
  }
}

@Test func threadSpawnPassesItsOptionsAndName() throws {
  try onEveryISA { tessera, seen in
    var options = ThreadOptions()
    options.stackSize = 1 << 20
    options.guardSize = 1 << 14
    options.qos = .utility
    options.detached = true
    let name = bytes("worker-3")
    let thread = try name.withUnsafeBytes {
      try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0xABCD, options: options, name: $0)
    }
    #expect(thread.isValid)
    #expect(seen.spawns.count == 1)
    let spawn = seen.spawns[0]
    #expect(spawn.entry == 0x4000 && spawn.argument == 0xABCD)
    #expect(spawn.stack == 1 << 20 && spawn.guardSize == 1 << 14)
    #expect(spawn.qos == Qos.utility.rawValue)
    #expect(spawn.detached)
    #expect(spawn.name == "worker-3")
  }
}

@Test func launchMovesOnlyHandlesAParentMaySupply() throws {
  try onEveryISA { tessera, seen in
    var options = LaunchOptions()
    options.flags = [.suspended]
    options.job = Handle(raw: 0x33)
    options.arguments = Handle(raw: 0x44)
    options.stackSize = 1 << 21
    let entries = [
      StartupEntry(tag: .stdOut, rights: 0xC, handle: Handle(raw: 0x71)),
      StartupEntry(tag: StartupTag(rawValue: 5000), rights: 0x4, handle: Handle(raw: 0x72)),
    ]
    let name = bytes("helper")
    try name.withUnsafeBytes { name in
      try entries.withUnsafeBufferPointer { entries in
        try tessera.processLaunch(
          executable: Handle(raw: 0x21), options: options, name: name, initialHandles: entries,
          port: Handle(raw: 0x9), key: 606)
      }
    }
    #expect(seen.launches.count == 1)
    let launch = seen.launches[0]
    #expect(launch.executable == 0x21 && launch.name == "helper")
    #expect(launch.arguments == 0x44 && launch.job == 0x33 && launch.stack == 1 << 21)
    #expect(launch.flags == LaunchFlags.suspended.rawValue)
    #expect(launch.port == 0x9 && launch.key == 606)
    // The kernel's copy of the entries names both handles, in order.
    let handles = launch.entries.withUnsafeBytes { raw in
      [8, 24].map { raw.loadUnaligned(fromByteOffset: $0, as: UInt64.self) }
    }
    #expect(handles == [0x71, 0x72])

    // A process name is a UTF-8 string: malformed bytes never enter the kernel.
    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    refused {
      try malformed.withUnsafeBytes {
        try tessera.processLaunch(
          executable: Handle(raw: 0x21), name: $0, port: Handle(raw: 0x9), key: 1)
      }
    }
    #expect(seen.launches.count == 1)

    // The System channel is the Launcher's to mint: refused before entry.
    let forged = [StartupEntry(tag: .system, rights: 0, handle: Handle(raw: 0x73))]
    refused {
      try forged.withUnsafeBufferPointer {
        try tessera.processLaunch(
          executable: Handle(raw: 0x21), initialHandles: $0, port: Handle(raw: 0x9), key: 1)
      }
    }
    #expect(seen.launches.count == 1)
  }
}

@Test func channelCallStampsAFreshTransactionAndPassesBothBuffers() throws {
  try onEveryISA { tessera, seen in
    let transactions = TransactionIds()
    var request = [UInt8](repeating: 0, count: 64)
    var response = [UInt8](repeating: 0, count: 128)
    var responseHandles = [Handle](repeating: .invalid, count: 4)
    let moved = [Handle(raw: 0x91), Handle(raw: 0x92)]
    var ids: [UInt64] = []
    for _ in 0..<2 {
      let id = try request.withUnsafeMutableBytes { request in
        try response.withUnsafeMutableBytes { response in
          try responseHandles.withUnsafeMutableBufferPointer { responseHandles in
            try moved.withUnsafeBufferPointer { moved in
              var encoder = MessageEncoder(
                bytes: request, header: MessageHeader(ordinal: 0xFEED, version: 202_610))
              encoder.put(UInt64(42))
              let length = try encoder.finish()
              return try tessera.channelCall(
                Handle(raw: 0x55),
                request: UnsafeMutableRawBufferPointer(rebasing: request[..<length]),
                requestHandles: moved, response: response, responseHandles: responseHandles,
                deadline: 9_000, port: Handle(raw: 0x9), key: 31, transactions: transactions)
            }
          }
        }
      }
      ids.append(id)
    }
    #expect(ids[0] != 0 && ids[1] != 0 && ids[0] != ids[1])
    #expect(seen.channelCalls.count == 2)
    let call = seen.channelCalls[1]
    #expect(call.channel == 0x55 && call.deadline == 9_000 && call.port == 0x9 && call.key == 31)
    #expect(call.requestHandles == [0x91, 0x92])
    #expect(call.responseCapacity == 128 && call.responseHandleCapacity == 4)
    // The kernel saw the same header the caller will match the reply to.
    let header = try call.request.withUnsafeBytes { try MessageDecoder(bytes: $0).header }
    #expect(header.transactionId == ids[1])
    #expect(header.ordinal == 0xFEED)
  }
}

@Test func namespaceCallsValidatePathsBeforeEntering() throws {
  try onEveryISA { tessera, seen in
    let good = bytes("Documents/report.txt")
    try good.withUnsafeBytes {
      try tessera.nodeLookup(
        base: Handle(raw: 0x10), path: $0, rights: [.read], port: Handle(raw: 0x9), key: 70)
    }
    #expect(seen.forwarded.count == 1)
    let words = seen.forwarded[0].words
    #expect(seen.forwarded[0].number == TarwinCall.nodeLookup)
    #expect(words[0] == 0x10 && words[2] == UInt64(good.count))
    #expect(words[3] == Rights.read.rawValue && words[4] == 0x9 && words[5] == 70)
    #expect(String(decoding: load(words[1], good.count), as: UTF8.self) == "Documents/report.txt")

    let entriesBefore = tessera.gate.entries
    for bad in ["/abs", "a//b", "a/../b", "trailing/", "nul\u{0}byte", "."] {
      let path = bytes(bad)
      refused {
        try path.withUnsafeBytes {
          try tessera.nodeLookup(
            base: Handle(raw: 0x10), path: $0, rights: [.read], port: Handle(raw: 0x9), key: 71)
        }
      }
    }
    #expect(tessera.gate.entries == entriesBefore)
    #expect(seen.forwarded.count == 1)
  }
}

@Test func renameAndCreatePassEveryWordOnWideCalls() throws {
  try onEveryISA { tessera, seen in
    let from = bytes("draft.txt"), to = bytes("final.txt")
    try from.withUnsafeBytes { from in
      try to.withUnsafeBytes { to in
        try tessera.nodeRename(
          fromDirectory: Handle(raw: 0x10), fromName: from, toDirectory: Handle(raw: 0x11),
          toName: to, options: [.replace], port: Handle(raw: 0x9), key: 80)
        try tessera.nodeCreate(
          directory: Handle(raw: 0x11), name: to, kind: .directory, options: [.exclusive],
          rights: [.read, .enumerate], port: Handle(raw: 0x9), key: 81)
      }
    }
    #expect(seen.forwarded.count == 2)
    let rename = seen.forwarded[0].words
    #expect(rename[0] == 0x10 && rename[3] == 0x11)
    #expect(String(decoding: load(rename[1], Int(rename[2])), as: UTF8.self) == "draft.txt")
    #expect(String(decoding: load(rename[4], Int(rename[5])), as: UTF8.self) == "final.txt")
    #expect(rename[6] == UInt64(RenameOptions.replace.rawValue))
    #expect(rename[7] == 0x9 && rename[8] == 80)
    let create = seen.forwarded[1].words
    #expect(create[0] == 0x11 && create[3] == UInt64(CreateKind.directory.rawValue))
    #expect(create[5] == Rights([.read, .enumerate]).rawValue)
    #expect(create[6] == 0x9 && create[7] == 81)

    // Replace and exchange cannot both be asked for.
    refused {
      try from.withUnsafeBytes { from in
        try tessera.nodeRename(
          fromDirectory: Handle(raw: 0x10), fromName: from, toDirectory: Handle(raw: 0x11),
          toName: from, options: [.replace, .exchange], port: Handle(raw: 0x9), key: 82)
      }
    }
    #expect(seen.forwarded.count == 2)
  }
}

@Test func watchEventsReadBackAsTheKernelPackedThem() throws {
  try onEveryISA { tessera, seen in
    // Two packed events: {size u16, mask u16, nameLength u16, cookie u16, nodeId u64, name}.
    func event(mask: UInt16, cookie: UInt16, node: UInt64, name: String) -> [UInt8] {
      let size = (16 + name.utf8.count + 7) & ~7
      var out = [UInt8](repeating: 0, count: size)
      out.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: UInt16(size).littleEndian, toByteOffset: 0, as: UInt16.self)
        raw.storeBytes(of: mask.littleEndian, toByteOffset: 2, as: UInt16.self)
        raw.storeBytes(of: UInt16(name.utf8.count).littleEndian, toByteOffset: 4, as: UInt16.self)
        raw.storeBytes(of: cookie.littleEndian, toByteOffset: 6, as: UInt16.self)
        raw.storeBytes(of: node.littleEndian, toByteOffset: 8, as: UInt64.self)
      }
      out.replaceSubrange(16..<16 + name.utf8.count, with: name.utf8)
      return out
    }
    seen.watchEvents =
      event(mask: 1, cookie: 0, node: 500, name: "new.txt")
      + event(mask: 8, cookie: 7, node: 501, name: "moved-elsewhere.txt")
    let watch = try tessera.nodeWatch(Handle(raw: 0x10), mask: [.created, .renamed])
    var out = [UInt8](repeating: 0, count: 256)
    let names = try out.withUnsafeMutableBytes { raw -> [String] in
      let written = try tessera.watchRead(watch, out: raw)
      var iterator = WatchEventIterator(UnsafeRawBufferPointer(rebasing: raw[..<written]))
      var names: [String] = []
      while let event = iterator.next() { names.append("\(event.nodeId) \(string(event.name))") }
      return names
    }
    #expect(names == ["500 new.txt", "501 moved-elsewhere.txt"])
    // A watch for nothing is refused.
    refused { _ = try tessera.nodeWatch(Handle(raw: 0x10), mask: []) }
  }
}

@Test func fileTransfersNameTheirBuffersAndMemory() throws {
  try onEveryISA { tessera, seen in
    var a = [UInt8](repeating: 0, count: 100), b = [UInt8](repeating: 0, count: 28)
    try a.withUnsafeMutableBytes { a in
      try b.withUnsafeMutableBytes { b in
        let buffers = [Buffer(a), Buffer(b)]
        try buffers.withUnsafeBufferPointer {
          try tessera.fileReadAt(
            Handle(raw: 0x20), offset: 4096, buffers: $0, port: Handle(raw: 0x9), key: 90)
          try tessera.fileWriteAt(
            Handle(raw: 0x20), offset: fileAppendOffset, buffers: $0, port: Handle(raw: 0x9),
            key: 91)
        }
        #expect(seen.fileIo.count == 2)
        #expect(seen.fileIo[0].offset == 4096 && !seen.fileIo[0].write)
        #expect(seen.fileIo[0].buffers.map(\.1) == [100, 28])
        #expect(seen.fileIo[0].buffers[1].0 == UInt64(UInt(bitPattern: b.baseAddress)))
        #expect(seen.fileIo[1].write && seen.fileIo[1].key == 91)
      }
    }
    try tessera.fileWriteMemory(
      Handle(raw: 0x20), offset: 8, memory: Handle(raw: 0x30), memoryOffset: 16, length: 4096,
      port: Handle(raw: 0x9), key: 92)
    #expect(seen.fileMemory.count == 1)
    let move = seen.fileMemory[0]
    #expect(move.file == 0x20 && move.offset == 8 && move.memory == 0x30)
    #expect(move.memoryOffset == 16 && move.length == 4096 && move.write && move.key == 92)

    seen.fileInfo.withUnsafeMutableBytes {
      $0.storeBytes(of: UInt64(777).littleEndian, toByteOffset: 0, as: UInt64.self)
      $0.storeBytes(of: OpenMode.read.rawValue.littleEndian, toByteOffset: 28, as: UInt32.self)
    }
    let fileInfo = try tessera.fileInfo(Handle(raw: 0x20))
    #expect(fileInfo.size == 777)
    // No buffers is no transfer.
    refused {
      try tessera.fileReadAt(
        Handle(raw: 0x20), offset: 0, buffers: UnsafeBufferPointer(start: nil, count: 0),
        port: Handle(raw: 0x9), key: 93)
    }
  }
}

@Test func endpointsCarryAddressesAndFlags() throws {
  try onEveryISA { tessera, seen in
    let endpoint = try tessera.endpointCreate(family: .ipv6, protocol: .udp, options: [.dualStack])
    #expect(endpoint.isValid)
    #expect(seen.endpoints.count == 1)
    #expect(seen.endpoints[0].family == AddressFamily.ipv6.rawValue)
    #expect(seen.endpoints[0].proto == NetProtocol.udp.rawValue)
    // Dual-stack means nothing on IPv4.
    refused {
      _ = try tessera.endpointCreate(family: .ipv4, protocol: .udp, options: [.dualStack])
    }
    #expect(seen.endpoints.count == 1)

    var payload = bytes("ping")
    try payload.withUnsafeMutableBytes { payload in
      let buffers = [Buffer(payload)]
      try buffers.withUnsafeBufferPointer {
        try tessera.endpointSendTo(
          endpoint, buffers: $0, address: NetAddress(ipv4: (10, 0, 0, 7), port: 5353),
          flags: [.more], port: Handle(raw: 0x9), key: 100)
      }
    }
    #expect(seen.forwarded.count == 1)
    #expect(seen.forwarded[0].number == TarwinCall.endpointSendTo)
    let words = seen.forwarded[0].words
    #expect(words[0] == endpoint.raw && words[2] == 1)
    #expect(words[4] == UInt64(SendFlags.more.rawValue) && words[5] == 0x9 && words[6] == 100)
  }
}

@Test func addressesRoundTripThroughTheirWireForm() {
  var address = NetAddress(ipv4: (192, 168, 1, 20), port: 443)
  #expect(address.family == .ipv4 && address.port == 443 && address.scope == nil)
  let raw = withUnsafeBytes(of: &address) { Array($0) }
  #expect(raw.count == NetAddress.byteCount)
  // Read back the way the kernel does: family u32, port u16, then the bytes.
  #expect(raw[0] == UInt8(AddressFamily.ipv4.rawValue))
  #expect(UInt16(raw[4]) | UInt16(raw[5]) << 8 == 443)
  #expect(Array(raw[8..<12]) == [192, 168, 1, 20])
  let v6 = (0..<16).map { UInt8($0) }
  let scoped = v6.withUnsafeBytes { NetAddress(ipv6: $0, port: 80, scope: 3) }
  #expect(scoped.family == .ipv6 && scoped.scope == 3 && scoped.port == 80)
}

@Test func streamsOpenWithTheirDescriptor() throws {
  try onEveryISA { tessera, seen in
    var descriptor = StreamDescriptor(
      deviceClass: .audioOutput, deviceId: 12, bufferCount: 8, bufferSize: 4096)
    descriptor.format = StreamFormat(audio: AudioStreamFormat(sampleRate: 48_000, channels: 2, sampleFormat: .f32, framesPerBuffer: 480, channelMask: 0x3))
    try tessera.streamOpen(descriptor, port: Handle(raw: 0x9), key: 110)
    #expect(seen.forwarded.count == 1)
    let record = seen.descriptors[0]
    record.withUnsafeBytes { raw in
      #expect(raw.loadUnaligned(as: UInt32.self) == DeviceClass.audioOutput.rawValue)
      #expect(raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 12)
      #expect(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self) == 8)
      #expect(raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self) == 4096)
      #expect(raw.loadUnaligned(fromByteOffset: 32, as: UInt32.self) == 48_000)
      #expect(raw.loadUnaligned(fromByteOffset: 36, as: UInt32.self) == 2)
      #expect(raw.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == AudioSampleFormat.f32.rawValue)
      #expect(raw.loadUnaligned(fromByteOffset: 44, as: UInt32.self) == 480)
      #expect(raw.loadUnaligned(fromByteOffset: 48, as: UInt64.self) == 0x3)
    }
    let slot = try tessera.streamBuffer(Handle(raw: 0x60), index: 3)
    #expect(slot.raw == 0xB003)
    try tessera.streamEnqueue(
      Handle(raw: 0x60), index: 3, packet: StreamPacket(timestamp: 1_000, length: 512),
      port: Handle(raw: 0x9), key: 111)
    var out = [UInt8](repeating: 0, count: 16)
    try out.withUnsafeMutableBytes {
      try tessera.streamControl(
        Handle(raw: 0x60), request: 5, in: UnsafeRawBufferPointer(start: nil, count: 0), out: $0,
        port: Handle(raw: 0x9), key: 112)
    }
    #expect(seen.forwarded.count == 3)
    #expect(seen.forwarded[2].words[1] == 5 && seen.forwarded[2].words[7] == 112)
    // Ring geometry outside 2...32 slots is impossible and never enters.
    let entriesBeforeRefusals = tessera.gate.entries
    for count: UInt32 in [0, 1, 33] {
      refused {
        try tessera.streamOpen(
          StreamDescriptor(deviceClass: .camera, deviceId: 1, bufferCount: count, bufferSize: 4096),
          port: Handle(raw: 0x9), key: 113)
      }
      refused {
        try tessera.streamReconfigure(
          Handle(raw: 0x60),
          descriptor: StreamDescriptor(
            deviceClass: .camera, deviceId: 1, bufferCount: count, bufferSize: 4096),
          port: Handle(raw: 0x9), key: 114)
      }
    }
    var unknown = StreamDescriptor(
      deviceClass: .camera, deviceId: 1, bufferCount: 2, bufferSize: 4096)
    unknown.flags = StreamFlags(rawValue: 1 << 3)
    refused { try tessera.streamOpen(unknown, port: Handle(raw: 0x9), key: 115) }
    #expect(tessera.gate.entries == entriesBeforeRefusals)

    // Zero is not an impossible requested size in an open: it asks the
    // device to compute the size from the format. The kernel sees the same
    // zero in the descriptor record.
    var computed = StreamDescriptor(
      deviceClass: .audioInput, deviceId: 2, bufferCount: 2, bufferSize: 0)
    computed.format = StreamFormat(
      audio: AudioStreamFormat(sampleRate: 44_100, channels: 1, sampleFormat: .i16,
        framesPerBuffer: 256))
    try tessera.streamOpen(computed, port: Handle(raw: 0x9), key: 116)
    let computedRecord = seen.descriptors[1]
    #expect(computedRecord.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self) } == 0)

    // The fixed 64 MiB stream ceiling is a range refusal with its own
    // error, not malformed input, and it is answered before either entry.
    let beforeOversize = tessera.gate.entries
    let oversize = StreamDescriptor(
      deviceClass: .camera, deviceId: 1, bufferCount: 2,
      bufferSize: StreamDescriptor.maximumBufferSize + 1)
    #expect(
      refusal { try tessera.streamOpen(oversize, port: Handle(raw: 0x9), key: 117) }
        == .outOfRange)
    #expect(
      refusal {
        try tessera.streamReconfigure(
          Handle(raw: 0x60), descriptor: oversize, port: Handle(raw: 0x9), key: 118)
      } == .outOfRange)
    #expect(tessera.gate.entries == beforeOversize)
  }
}


@Test func streamFormatsExposeEveryClassLayoutAndRejectNoncanonicalBytes() {
  func bytes(_ format: StreamFormat) -> [UInt8] {
    var encoded = [UInt8](repeating: 0, count: 64)
    encoded.withUnsafeMutableBytes { raw in
      Wire.put(format.rawWords.0, raw, 0)
      Wire.put(format.rawWords.1, raw, 8)
      Wire.put(format.rawWords.2, raw, 16)
      Wire.put(format.rawWords.3, raw, 24)
      Wire.put(format.rawWords.4, raw, 32)
      Wire.put(format.rawWords.5, raw, 40)
      Wire.put(format.rawWords.6, raw, 48)
      Wire.put(format.rawWords.7, raw, 56)
    }
    return encoded
  }
  func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    bytes.withUnsafeBytes { Wire.u32($0, offset) }
  }
  func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    bytes.withUnsafeBytes { Wire.u16($0, offset) }
  }
  func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    bytes.withUnsafeBytes { Wire.u64($0, offset) }
  }

  let audio = AudioStreamFormat(
    sampleRate: 48_000, channels: 2, sampleFormat: .i24, framesPerBuffer: 240,
    channelMask: 0x1_0000_0003)
  let audioWire = StreamFormat(audio: audio)
  #expect(audioWire.decodeAudio() == audio)
  let audioBytes = bytes(audioWire)
  #expect(u32(audioBytes, 0) == 48_000)
  #expect(u32(audioBytes, 4) == 2)
  #expect(u32(audioBytes, 8) == AudioSampleFormat.i24.rawValue)
  #expect(u32(audioBytes, 12) == 240)
  #expect(u64(audioBytes, 16) == 0x1_0000_0003)
  #expect(audioBytes[24...].allSatisfy { $0 == 0 })

  let camera = CameraStreamFormat(
    pixelFormat: 7, width: 1_920, height: 1_080, framesPerSecondQ16: 60 << 16,
    colorSpace: 2, hdrMode: 1)
  let cameraWire = StreamFormat(camera: camera)
  #expect(cameraWire.decodeCamera() == camera)
  let cameraBytes = bytes(cameraWire)
  #expect(cameraBytes[..<24].allSatisfy { $0 == 0 })
  #expect(u32(cameraBytes, 24) == 7)
  #expect(u32(cameraBytes, 28) == 1_920)
  #expect(u32(cameraBytes, 32) == 1_080)
  #expect(u32(cameraBytes, 36) == 60 << 16)
  #expect(u32(cameraBytes, 40) == 2)
  #expect(u32(cameraBytes, 44) == 1)

  let sensor = SensorStreamFormat(
    rateHz: 200, maxReportLatency: 40_000_000, sampleFormat: .quaternionF32)
  let sensorWire = StreamFormat(sensor: sensor)
  #expect(sensorWire.decodeSensor() == sensor)
  let sensorBytes = bytes(sensorWire)
  #expect(u32(sensorBytes, 48) == 200)
  #expect(u16(sensorBytes, 52) == UInt16(SensorSampleFormat.quaternionF32.rawValue))
  #expect(u64(sensorBytes, 56) == 40_000_000)

  let haptic = HapticStreamFormat(patternFormat: .amplitudeF32AtHz, rateHz: 1_000)
  let hapticWire = StreamFormat(haptic: haptic)
  #expect(hapticWire.decodeHaptic() == haptic)
  let hapticBytes = bytes(hapticWire)
  #expect(u32(hapticBytes, 48) == 1_000)
  #expect(u16(hapticBytes, 54) == UInt16(HapticPatternFormat.amplitudeF32AtHz.rawValue))

  // The class areas are concatenated, not a union: camera payload bytes do
  // not reserve or corrupt the audio projection, and both projections decode
  // from one fixed record.
  var combined = audioWire
  combined.rawWords.3 = cameraWire.rawWords.3
  combined.rawWords.4 = cameraWire.rawWords.4
  combined.rawWords.5 = cameraWire.rawWords.5
  #expect(combined.decodeAudio() == audio)
  #expect(combined.decodeCamera() == camera)

  // Unknown sample or pattern enumerants are not silently rounded into a
  // format the caller did not ask for. Because every enumerant exists in the
  // fixed record, the same canonical validation applies to every projection.
  var corrupt = audioWire
  corrupt.rawWords.1 = (corrupt.rawWords.1 & 0xffff_ffff_0000_0000) | 99
  #expect(corrupt.decodeAudio() == nil)
  corrupt = sensorWire
  corrupt.rawWords.6 = (corrupt.rawWords.6 & ~(UInt64(0xffff) << 32)) | (UInt64(7) << 32)
  #expect(corrupt.decodeSensor() == nil)
  corrupt = hapticWire
  corrupt.rawWords.6 = (corrupt.rawWords.6 & ~(UInt64(0xffff) << 48)) | (UInt64(7) << 48)
  #expect(corrupt.decodeHaptic() == nil)
}

@Test func systemInfoDecodesEachTopic() throws {
  try onEveryISA { tessera, seen in
    var machine = [UInt8](repeating: 0, count: 64)
    machine.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: UInt32(16_384).littleEndian, toByteOffset: 4, as: UInt32.self)
      raw.storeBytes(of: UInt32(10).littleEndian, toByteOffset: 8, as: UInt32.self)
      raw.storeBytes(of: UInt64(1 << 34).littleEndian, toByteOffset: 16, as: UInt64.self)
    }
    var backend = [UInt8](repeating: 0, count: 32)
    backend[0] = UInt8(BackendInfo.Kind.native.rawValue)
    backend[16] = 1
    var session = [UInt8](repeating: 0, count: 32)
    session[8] = 42
    session[24] = 1
    seen.info = [
      InfoTopic.machine.rawValue: machine, InfoTopic.backend.rawValue: backend,
      InfoTopic.session.rawValue: session,
    ]
    let info = try tessera.machineInfo()
    #expect(info.pageSize == 16_384 && info.cpuCount == 10 && info.memoryTotal == 1 << 34)
    let kind = try tessera.backendInfo()
    #expect(kind.kind == BackendInfo.Kind.native.rawValue && kind.kernelRights)
    let who = try tessera.sessionInfo()
    #expect(who.processId == 42 && who.isMain)

    // A buffer too small for the topic learns the size it needs.
    var small = [UInt8](repeating: 0xEE, count: 8)
    let needed = small.withUnsafeMutableBytes { raw -> UInt64? in
      do {
        _ = try tessera.systemInfo(.machine, out: raw)
        return nil
      } catch let error as TesseraError {
        return error.code == .bufferTooSmall ? error.detail : nil
      } catch { return nil }
    }
    #expect(needed == UInt64(MachineInfo.byteCount))
    #expect(small.allSatisfy { $0 == 0xEE })
  }
}

// Tarwin.md section 21.5: a datagram's transmit time travels as the first
// buffer of its message under one send flag (decision LT-024).
@Test func aTimedDatagramNamesItsTimeAsTheFirstBuffer() throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let seen = Seen()
    var tessera = LibTessera(gate: SendGate(isa: isa, kernel: Kernel(seen: seen)))
    let endpoint = Handle(raw: 0xE1)
    let destination = NetAddress(ipv4: (10, 0, 0, 7), port: 4433)
    let port = Handle(raw: 0x9)
    var time = TransmitTime(monotonicNanoseconds: 0x0102_0304_0506_0708)
    var payload = bytes("quic")
    try withUnsafePointer(to: &time) { time in
      try payload.withUnsafeMutableBytes { payload in
        let timed = [TransmitTime.buffer(time), Buffer(payload)]
        try timed.withUnsafeBufferPointer { list in
          try tessera.endpointSendTo(
            endpoint, buffers: list, address: destination, flags: [.transmitTime], port: port,
            key: 1)
          let words = seen.raw[0].words
          #expect(seen.raw[0].number == TarwinCall.endpointSendTo)
          #expect(words[2] == 2)
          #expect(SendFlags(rawValue: UInt32(words[4])) == [.transmitTime])
          // What the kernel finds behind the first entry is the time, least
          // significant byte first.
          let first = UnsafePointer<Buffer>(bitPattern: UInt(words[1]))!.pointee
          let stored = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(bitPattern: UInt(first.address)), count: Int(first.length))
          #expect(Array(stored) == [8, 7, 6, 5, 4, 3, 2, 1])
          #expect(time.pointee.monotonicNanoseconds == 0x0102_0304_0506_0708)

          // A timed message is one packet: it cannot also be corked.
          refused {
            try tessera.endpointSendTo(
              endpoint, buffers: list, address: destination, flags: [.transmitTime, .more],
              port: port, key: 2)
          }
          refused {
            try tessera.endpointSend(
              endpoint, buffers: list, flags: [.transmitTime, .more], port: port, key: 3)
          }
          var batch = [
            Datagram(buffers: list, address: destination),
            Datagram(buffers: list, address: destination),
          ]
          try batch.withUnsafeMutableBufferPointer {
            try tessera.endpointSendMany(
              endpoint, messages: $0, flags: [.transmitTime], port: port, key: 9)
          }
          #expect(seen.raw.count == 2)
          #expect(seen.raw[1].number == TarwinCall.endpointSendMany)
          #expect(SendFlags(rawValue: UInt32(seen.raw[1].words[3])) == [.transmitTime])
        }
        // Without a time in front, the flag has nothing to read: refused
        // before the kernel is entered, for one message and for any of a
        // batch.
        let untimed = [Buffer(payload)]
        try untimed.withUnsafeBufferPointer { plain in
          refused {
            try tessera.endpointSendTo(
              endpoint, buffers: plain, address: destination, flags: [.transmitTime], port: port,
              key: 4)
          }
          let timed = [TransmitTime.buffer(time), Buffer(payload)]
          timed.withUnsafeBufferPointer { list in
            var batch = [
              Datagram(buffers: list, address: destination),
              Datagram(buffers: plain, address: destination),
            ]
            batch.withUnsafeMutableBufferPointer { batch in
              refused {
                try tessera.endpointSendMany(
                  endpoint, messages: batch, flags: [.transmitTime], port: port, key: 10)
              }
            }
          }
          // The same list without the flag is an ordinary message.
          try tessera.endpointSendTo(
            endpoint, buffers: plain, address: destination, port: port, key: 5)
        }
      }
    }
    #expect(seen.raw.count == 3)
  }
}
