import TarwinBoot
import Tarboot
import Testing

private struct SlotTPMPort: TpmPort {
  var data = [UInt8](repeating: 0xaa, count: 128)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    let reply = replies.isEmpty ? [] : replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

private let slotIndex: UInt32 = 0x0180_f002
private let slotName = (0..<32).map(UInt8.init)
private let slotPassword: [UInt8] = [0x11, 0x22]

private func slotPublic() -> [UInt8] {
  [128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 14, 1, 128, 240, 2, 0, 11, 98, 4, 16, 4, 0, 0, 0, 16, 0, 34, 0, 11]
    + slotName
}

private func slotReadReply(_ payload: [UInt8]) -> [UInt8] {
  [128, 2, 0, 0, 0, 37, 0, 0, 0, 0, 0, 0, 0, 18, 0, 16] + payload + [0, 0, 0, 0, 0]
}

private let slotWriteOK: [UInt8] = [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

private func slotBytes() -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  let state = ProtectedSlotConfiguration(
    active: 1, a: SlotState(tries: 2, confirmed: true), b: SlotState(tries: 3, confirmed: false))
  #expect(bytes.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(state, into: $0) })
  return bytes
}

@Test func tpmProtectedSlotReadUsesPinnedPublicAreaAndExactPasswordCommand() {
  let payload = slotBytes()
  var port = SlotTPMPort(replies: [slotPublic(), slotReadReply(payload)])
  var output = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  let ok = slotName.withUnsafeBytes { name in
    slotPassword.withUnsafeBytes { auth in
      output.withUnsafeMutableBytes { readTPMProtectedSlotBytes(
        &port, index: slotIndex, name: name, authorization: auth, into: $0) }
    }
  }
  #expect(ok)
  #expect(output == payload)
  #expect(port.commands == [
    [128, 1, 0, 0, 0, 14, 0, 0, 1, 105, 1, 128, 240, 2],
    [128, 2, 0, 0, 0, 37, 0, 0, 1, 78, 1, 128, 240, 2, 1, 128, 240, 2,
     0, 0, 0, 11, 64, 0, 0, 9, 0, 0, 0, 0, 2, 0x11, 0x22, 0, 16, 0, 0],
  ])
  #expect(port.data.allSatisfy { $0 == 0 })
}

@Test func tpmProtectedSlotRejectsWrongPublicOrMalformedReadReply() {
  let payload = slotBytes()
  func run(_ publicReply: [UInt8], _ readReply: [UInt8]) -> (Bool, SlotTPMPort) {
    var port = SlotTPMPort(replies: [publicReply, readReply])
    var output = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
    let ok = slotName.withUnsafeBytes { name in
      slotPassword.withUnsafeBytes { auth in
        output.withUnsafeMutableBytes { readTPMProtectedSlotBytes(
          &port, index: slotIndex, name: name, authorization: auth, into: $0) }
      }
    }
    return (ok, port)
  }
  let good = slotPublic()
  for i in good.indices {
    var bad = good
    bad[i] ^= 1
    let (ok, port) = run(bad, slotReadReply(payload))
    #expect(!ok && port.commands.count == 1)
  }
  let goodReply = slotReadReply(payload)
  for i in goodReply.indices where !(16...31).contains(i) {
    var bad = goodReply
    bad[i] ^= 2
    let (ok, _) = run(good, bad)
    #expect(!ok)
  }
  let (truncated, _) = run(good, Array(goodReply.dropLast()))
  #expect(!truncated)
}

@Test func tpmProtectedSlotWriteUsesCompleteObjectAndExactOffset() {
  let payload = slotBytes()
  var port = SlotTPMPort(replies: [slotPublic(), slotWriteOK])
  let ok = slotName.withUnsafeBytes { name in
    slotPassword.withUnsafeBytes { auth in
      payload.withUnsafeBytes { writeTPMProtectedSlotBytes(
        &port, index: slotIndex, name: name, authorization: auth, bytes: $0) }
    }
  }
  #expect(ok)
  #expect(port.commands.count == 2)
  #expect(port.commands[1] == [
    128, 2, 0, 0, 0, 53, 0, 0, 1, 55, 1, 128, 240, 2, 1, 128, 240, 2,
    0, 0, 0, 11, 64, 0, 0, 9, 0, 0, 0, 0, 2, 0x11, 0x22, 0, 16,
  ] + payload + [0, 0])
  #expect(port.data.allSatisfy { $0 == 0 })
}

@Test func tpmProtectedSlotWriteRejectsMalformedAcknowledgementWithoutRetry() {
  for mutation in slotWriteOK.indices {
    var bad = slotWriteOK
    bad[mutation] ^= 2
    var port = SlotTPMPort(replies: [slotPublic(), bad])
    let ok = slotName.withUnsafeBytes { name in
      slotPassword.withUnsafeBytes { auth in
        slotBytes().withUnsafeBytes { writeTPMProtectedSlotBytes(
          &port, index: slotIndex, name: name, authorization: auth, bytes: $0) }
      }
    }
    #expect(!ok)
    #expect(port.commands.count == 2)
  }
}

@Test func tpmProtectedSlotRejectsBadPolicyOrCapacityBeforeAnyCommand() {
  var port = SlotTPMPort(replies: [])
  var output = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  let longPassword = [UInt8](repeating: 1, count: 65)
  let read = slotName.withUnsafeBytes { name in
    longPassword.withUnsafeBytes { auth in
      output.withUnsafeMutableBytes { readTPMProtectedSlotBytes(
        &port, index: slotIndex, name: name, authorization: auth, into: $0) }
    }
  }
  #expect(!read && port.commands.isEmpty)

  let badIndex = slotName.withUnsafeBytes { name in
    slotPassword.withUnsafeBytes { auth in
      output.withUnsafeMutableBytes { readTPMProtectedSlotBytes(
        &port, index: 0, name: name, authorization: auth, into: $0) }
    }
  }
  #expect(!badIndex && port.commands.isEmpty)

  let badWrite = slotName.withUnsafeBytes { name in
    slotPassword.withUnsafeBytes { auth in
      output.withUnsafeBytes { bytes in
        writeTPMProtectedSlotBytes(
          &port, index: slotIndex, name: name, authorization: auth,
          bytes: UnsafeRawBufferPointer(rebasing: bytes[..<15]))
      }
    }
  }
  #expect(!badWrite && port.commands.isEmpty)
}
