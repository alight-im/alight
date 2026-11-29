import Tarboot
import TarwinBoot
import Testing

private struct SlotFloorPort: TpmPort {
  var data = [UInt8](repeating: 0xa5, count: 64)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    guard !replies.isEmpty else { return 0 }
    let reply = replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

@Test func onlyConfirmedAuthenticatedSlotAdvancesFloor() {
  let name = (0..<32).map(UInt8.init)
  let pub: [UInt8] = [128,1,0,0,0,62,0,0,0,0,0,14,1,128,240,1,0,11,98,4,0,17,0,0,0,8,0,34,0,11] + name
  func value(_ version: UInt8) -> [UInt8] {
    [128,2,0,0,0,29,0,0,0,0,0,0,0,10,0,8,0,0,0,0,0,0,0,version,0,0,1,0,0]
  }
  let increment: [UInt8] = [128,2,0,0,0,19,0,0,0,0,0,0,0,0,0,0,0,0,0]
  let auth: [UInt8] = []
  func run(_ slot: SlotState, authenticated: Bool, replies: [[UInt8]]) -> (Bool, SlotFloorPort) {
    var port = SlotFloorPort(replies: replies)
    let ok = name.withUnsafeBytes { n in
      auth.withUnsafeBytes { a in
        advanceConfirmedSlotSecurityFloor(
          &port, slot: slot, authenticated: authenticated, version: 4, index: 0x0180_f001,
          name: n, platformAuthorization: a, incrementBudget: 1)
      }
    }
    return (ok, port)
  }
  for (slot, authenticated) in [
    (SlotState(tries: 3, confirmed: false), true),
    (SlotState(tries: 3, confirmed: true), false),
    (SlotState(tries: 4, confirmed: true), true),
  ] {
    let (ok, port) = run(slot, authenticated: authenticated, replies: [])
    #expect(!ok && port.commands.isEmpty && port.data.allSatisfy { $0 == 0xa5 })
  }
  let (ok, port) = run(
    SlotState(tries: 0, confirmed: true), authenticated: true,
    replies: [pub, value(3), increment, pub, value(4)])
  #expect(ok && port.commands.count == 5)
  #expect(port.data.allSatisfy { $0 == 0 })
}
