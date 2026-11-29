#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
import Testing
@testable import Tarboot

@Test func firmwareCounterUsesConfirmedSlotAndPinnedReadback() {
  let send: TPMSubmit = { instance, size, command, capacity, output in
    let state = UnsafeMutableRawPointer(mutating: instance)
    state.storeBytes(of: state.load(fromByteOffset: 40, as: UInt64.self) + 1,
      toByteOffset: 40, as: UInt64.self)
    let code = UInt32(bigEndian: command.loadUnaligned(fromByteOffset: 6, as: UInt32.self))
    let reply: [UInt8]
    switch code {
    case 0x169:
      reply = [128,1,0,0,0,62,0,0,0,0,0,14,1,128,240,1,0,11,98,4,0,17,0,0,0,8,0,34,0,11]
        + (0..<32).map(UInt8.init)
    case 0x14e:
      let value = UInt8(state.load(fromByteOffset: 32, as: UInt64.self))
      reply = [128,2,0,0,0,29,0,0,0,0,0,0,0,10,0,8,0,0,0,0,0,0,0,value,0,0,1,0,0]
    case 0x134:
      guard size == 95, command.load(fromByteOffset: 30, as: UInt8.self) == 64 else { return 1 }
      for i in 0..<64 where command.load(fromByteOffset: 31 + i, as: UInt8.self) != UInt8(i) {
        return 1
      }
      state.storeBytes(of: state.load(fromByteOffset: 32, as: UInt64.self) + 1,
        toByteOffset: 32, as: UInt64.self)
      reply = [128,2,0,0,0,19,0,0,0,0,0,0,0,0,0,0,0,0,0]
    default: return 1
    }
    guard reply.count <= capacity else { return 1 }
    for i in reply.indices { output.storeBytes(of: reply[i], toByteOffset: i, as: UInt8.self) }
    return 0
  }
  let extend: HashLogExtend = { _, _, _, _, _ in 0 }
  let name = (0..<32).map(UInt8.init)
  let authorization = (0..<64).map(UInt8.init)
  var state = [UInt64](repeating: 0, count: 6)
  state[4] = 3
  state.withUnsafeMutableBytes { bytes in
    guard let base = bytes.baseAddress else {
      Issue.record("missing mock firmware table")
      return
    }
    bytes.storeBytes(of: send, toByteOffset: 24, as: TPMSubmit.self)
    let tcg = FirmwareTCG(instance: UnsafeRawPointer(base), extend: extend)
    name.withUnsafeBytes { n in
      authorization.withUnsafeBytes { auth in
        #expect(!tcg.advanceConfirmedFloor(
          slot: .init(tries: 1, confirmed: false), authenticated: true, version: 4,
          index: 0x0180_f001, name: n, authorization: auth, budget: 1))
        #expect(bytes.load(fromByteOffset: 40, as: UInt64.self) == 0)
        #expect(tcg.advanceConfirmedFloor(
          slot: .init(tries: 0, confirmed: true), authenticated: true, version: 4,
          index: 0x0180_f001, name: n, authorization: auth, budget: 1))
        #expect(bytes.load(fromByteOffset: 32, as: UInt64.self) == 4)
        #expect(bytes.load(fromByteOffset: 40, as: UInt64.self) == 5)
      }
    }
  }
}
#endif
