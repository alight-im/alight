import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import Testing

private func startupMessageBytes(
  entries: [(tag: UInt32, handleIndex: UInt32)], flags: UInt32 = 1
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: StartupMessage.headerByteCount + entries.count * 8)
  bytes.withUnsafeMutableBytes { raw in
    Wire.put(StartupMessage.magic, raw, 0)
    Wire.put(StartupMessage.version, raw, 4)
    Wire.put(UInt32(entries.count), raw, 8)
    Wire.put(flags, raw, 12)
    Wire.put(UInt64(9), raw, 16)
    Wire.put(UInt64(10), raw, 24)
    Wire.put(UInt64(11), raw, 32)
    for (index, entry) in entries.enumerated() {
      let at = StartupMessage.headerByteCount + index * 8
      Wire.put(entry.tag, raw, at)
      Wire.put(entry.handleIndex, raw, at + 4)
    }
  }
  return bytes
}

// The borrowing views reference their byte arrays; use them only while
// those arrays are alive in the enclosing test frame.

@Test func aStartupTableIsADirectMapAndKeepsFutureTagsInTheMessage() throws {
  let system = Handle(raw: 101)
  let out = Handle(raw: 102)
  let future = Handle(raw: 103)
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [
    (StartupTag.system.rawValue, 0), (StartupTag.stdOut.rawValue, 1), (40, 2),
  ]
  let bytes = startupMessageBytes(entries: entries)
  let handles = [system, out, future]
  try bytes.withUnsafeBytes { raw in
    try handles.withUnsafeBufferPointer { handleBuffer in
      let message = try StartupMessage(bytes: raw, handles: handleBuffer)
      let table = try StartupTable(message: message)
      #expect(table.system == system)
      #expect(table.stdOut == out)
      #expect(table.stdIn == nil)
      // A versioned future tag is not silently forced into the fixed map,
      // but the process can still inspect the exact startup entries.
      #expect(table.handle(StartupTag(rawValue: 40)) == nil)
      #expect(message.handle(StartupTag(rawValue: 40)) == future)
    }
  }
}

@Test func aStartupTableRefusesDuplicateTagsInsteadOfLettingOneShadowAnother() throws {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [
    (StartupTag.system.rawValue, 0), (StartupTag.system.rawValue, 1),
  ]
  let bytes = startupMessageBytes(entries: entries)
  let handles = [Handle(raw: 101), Handle(raw: 102)]
  try bytes.withUnsafeBytes { raw in
    try handles.withUnsafeBufferPointer { handleBuffer in
      let message = try StartupMessage(bytes: raw, handles: handleBuffer)
      do {
        _ = try StartupTable(message: message)
        Issue.record("duplicate startup tags were accepted")
      } catch let error as TesseraError {
        #expect(error.code == .invalidArgument)
      }
    }
  }
}

@Test func aStartupTableRefusesAZeroHandleValue() throws {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [(StartupTag.system.rawValue, 0)]
  let bytes = startupMessageBytes(entries: entries)
  try bytes.withUnsafeBytes { raw in
    try [Handle.invalid].withUnsafeBufferPointer { handleBuffer in
      let message = try StartupMessage(bytes: raw, handles: handleBuffer)
      do {
        _ = try StartupTable(message: message)
        Issue.record("a zero startup handle was accepted")
      } catch let error as TesseraError {
        #expect(error.code == .invalidArgument)
      }
    }
  }
}

private struct StartupGate: NativeGate {
  let isa = CallISA.aarch64
  var message: [UInt8]
  var messageHandles: [UInt64]
  var entitlements: [UInt8]

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    switch number {
    case TarwinCall.channelRead:
      guard registers.a2 >= UInt64(message.count), registers.a4 >= UInt64(messageHandles.count)
      else {
        return CallResult(status: UInt64(ErrorCode.bufferTooSmall.rawValue), detail: UInt64(message.count))
      }
      _ = message.withUnsafeBytes { poke(registers.a1, from: $0) }
      for (index, handle) in messageHandles.enumerated() {
        var raw = handle.littleEndian
        withUnsafeBytes(of: &raw) { bytes in
          _ = poke(registers.a3 + UInt64(index * 8), from: bytes)
        }
      }
      return CallResult(first: UInt64(message.count), second: UInt64(messageHandles.count))

    case TarwinCall.objectInfo:
      guard registers.a0 == 202, registers.a1 == UInt64(MemoryInfo.topic), registers.a2 == 1,
        registers.a4 >= UInt64(MemoryInfo.byteCount)
      else { return CallResult(status: UInt64(ErrorCode.invalidArgument.rawValue)) }
      var record = [UInt8](repeating: 0, count: MemoryInfo.byteCount)
      record.withUnsafeMutableBytes { raw in
        Wire.put(UInt64(entitlements.count), raw, 0)
      }
      _ = record.withUnsafeBytes { poke(registers.a3, from: $0) }
      return CallResult(first: UInt64(MemoryInfo.byteCount))

    case TarwinCall.memoryRead:
      guard registers.a0 == 202, registers.a1 == 0, registers.a3 == UInt64(entitlements.count)
      else { return CallResult(status: UInt64(ErrorCode.invalidArgument.rawValue)) }
      _ = entitlements.withUnsafeBytes { poke(registers.a2, from: $0) }
      return CallResult()

    default:
      return CallResult(status: UInt64(ErrorCode.`internal`.rawValue), detail: number)
    }
  }
}

@Test func runtimeStartupCopiesAndDecodesTheWholeStartupAuthority() throws {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [
    (StartupTag.system.rawValue, 0), (StartupTag.entitlements.rawValue, 1),
  ]
  let encodedEntitlements = [UInt8](repeating: 0, count: 8)
  let gate = StartupGate(
    message: startupMessageBytes(entries: entries), messageHandles: [101, 202],
    entitlements: encodedEntitlements)
  var tessera = LibTessera(gate: gate)
  var startupBytes = [UInt8](repeating: 0, count: StartupMessage.maximumByteCount)
  var startupHandles = [Handle](repeating: .invalid, count: 64)
  var launchBytes = [UInt8](repeating: 0xAA, count: 64)
  var entitlementBytes = [UInt8](repeating: 0xAA, count: 16)
  var entitlementOffsets = [UInt32](repeating: .max, count: 4)

  try startupBytes.withUnsafeMutableBytes { startupRaw in
    try startupHandles.withUnsafeMutableBufferPointer { handles in
      try launchBytes.withUnsafeMutableBytes { launchRaw in
        try entitlementBytes.withUnsafeMutableBytes { entitlementRaw in
          try entitlementOffsets.withUnsafeMutableBufferPointer { offsets in
            let startup = try tessera.runtimeStartup(
              bootstrap: Handle(raw: 77), startupBytes: startupRaw, startupHandles: handles,
              launchBytes: launchRaw, entitlementBytes: entitlementRaw,
              entitlementOffsets: offsets)
            #expect(startup.system == Handle(raw: 101))
            #expect(startup.table.entitlements == Handle(raw: 202))
            #expect(startup.arguments.count == 0)
            #expect(startup.entitlements.count == 0)
            #expect(startup.isMainProcess)
          }
        }
      }
    }
  }
}

@Test func runtimeStartupRejectsPresenceAuthorityInAChildProcess() throws {
  let entries: [(tag: UInt32, handleIndex: UInt32)] = [
    (StartupTag.system.rawValue, 0), (StartupTag.entitlements.rawValue, 1),
    (StartupTag.presence.rawValue, 2),
  ]
  let gate = StartupGate(
    message: startupMessageBytes(entries: entries, flags: 0), messageHandles: [101, 202, 303],
    entitlements: [UInt8](repeating: 0, count: 8))
  var tessera = LibTessera(gate: gate)
  var startupBytes = [UInt8](repeating: 0, count: StartupMessage.maximumByteCount)
  var startupHandles = [Handle](repeating: .invalid, count: 64)
  var launchBytes = [UInt8](repeating: 0, count: 64)
  var entitlementBytes = [UInt8](repeating: 0, count: 16)
  var entitlementOffsets = [UInt32](repeating: 0, count: 4)

  try startupBytes.withUnsafeMutableBytes { startupRaw in
    try startupHandles.withUnsafeMutableBufferPointer { handles in
      try launchBytes.withUnsafeMutableBytes { launchRaw in
        try entitlementBytes.withUnsafeMutableBytes { entitlementRaw in
          try entitlementOffsets.withUnsafeMutableBufferPointer { offsets in
            do {
              _ = try tessera.runtimeStartup(
                bootstrap: Handle(raw: 77), startupBytes: startupRaw, startupHandles: handles,
                launchBytes: launchRaw, entitlementBytes: entitlementRaw,
                entitlementOffsets: offsets)
              Issue.record("Presence in a child process was accepted")
            } catch let error as TesseraError {
              #expect(error.code == .invalidArgument)
            }
          }
        }
      }
    }
  }
}
