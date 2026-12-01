import TarbootPreflight
import Testing

private func putLE(_ bytes: inout [UInt8], _ at: Int, _ size: Int, _ value: Int) {
  for i in 0..<size { bytes[at + i] = UInt8(truncatingIfNeeded: UInt64(value) >> (i * 8)) }
}

private struct InventoryFixture {
  var bytes: [UInt8]
  var payloadAt: [String: Int]
  var codecAt: [String: Int]
}

private func inventoryDigest(_ name: String) -> [UInt8] {
  switch name {
  case "LibTessera": return hex("7b97ab9f4caded92ea611929635d0b484871c44e3173bdc0b3c7a46ad0699af5")
  case "boot.json": return hex("d49bc08b9363c0dd94c2e0004790cb70de831a4ab902e942957328de88db9c31")
  case "devicekit.manager": return hex("124afb108c8d69cac35b28a851d6f68f5b010a2833c7325b607579c88c9e35c1")
  case "driver.nvme": return hex("3ae6e8c0c9caf4f0948ff09510582b3a32415abfafd1723bab235579c3c48872")
  case "driver.ufs": return hex("f5152b21f30bfcb82ee82912e8f0990216c4502bb4bd3f01a3f29771b3cd6371")
  case "kernel": return hex("7b28c281c83b5ff162d9b2a6e697daca7b3b261a4577a619dd0b8689d871830a")
  case "system.trfs.root": return hex("f0d184663caeb47e78a42f7235250fa0d61962a149624d05729b1e9537c6454f")
  case "tessera.init": return hex("b690dd4b190c86e4b4a62928d4094a94af756e9f2998dcc31d9a2ea819274613")
  default: preconditionFailure("unexpected fixture member")
  }
}

private func inventoryFixture(drop dropped: String? = nil, zeroRoot: Bool = false) -> InventoryFixture {
  var members: [(String, [UInt8])] = [
    ("LibTessera", Array("lib".utf8)),
    ("boot.json", Array(#"{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}"#.utf8)),
    ("devicekit.manager", Array("manager".utf8)),
    ("driver.nvme", Array("nvme-driver".utf8)),
    ("driver.ufs", Array("ufs-driver".utf8)),
    ("kernel", Array("kernel".utf8)),
    ("system.trfs.root", zeroRoot ? Array(repeating: 0, count: 32) : (1...32).map { UInt8($0) }),
    ("tessera.init", Array("init".utf8)),
  ]
  if let dropped { members.removeAll { $0.0 == dropped } }

  var bytes = [UInt8](repeating: 0, count: 24)
  bytes[0..<4] = Array("TIRA".utf8)[...]
  putLE(&bytes, 4, 4, 1)
  putLE(&bytes, 8, 4, members.count)
  var payloads: [UInt8] = []
  var offsets: [Int] = []
  var cursor = 24
  for (_, body) in members {
    offsets.append(cursor)
    payloads += body
    cursor += body.count
  }
  putLE(&bytes, 16, 8, cursor)
  bytes += payloads

  var payloadAt: [String: Int] = [:]
  var codecAt: [String: Int] = [:]
  for i in members.indices {
    let (name, body) = members[i]
    payloadAt[name] = offsets[i]
    bytes.append(UInt8(name.utf8.count))
    bytes += name.utf8
    let record = bytes.count
    bytes += Array(repeating: 0, count: 25)
    putLE(&bytes, record, 8, offsets[i])
    putLE(&bytes, record + 8, 8, body.count)
    putLE(&bytes, record + 16, 8, body.count)
    codecAt[name] = record + 24
    bytes += inventoryDigest(name)
    if zeroRoot && name == "system.trfs.root" {
      bytes.replaceSubrange(
        (bytes.count - 32)..<bytes.count,
        with: hex("2ada83c1819a5372dae1238fc1ded123c8104fdaa15862aaee69428a1820fcda"))
    }
  }
  return InventoryFixture(bytes: bytes, payloadAt: payloadAt, codecAt: codecAt)
}

private func refusal(of result: BootSetInventory) -> BootSetInventoryRefusal? {
  if case .refused(let why) = result { return why }
  return nil
}

private func inspectInventory(
  _ bytes: [UInt8], scratch: inout DigestScratch,
  duplicateFirstDriver: Bool = false, omitDrivers: Bool = false,
  malformedDriver: Bool = false, accept: Bool = true,
  accepted: inout [(UInt32, Range<Int>)]
) -> BootSetInventory {
  let nvme = Array("driver.nvme".utf8)
  let ufs = Array("driver.ufs".utf8)
  let malformed = Array("driver/../x".utf8)
  return bytes.withUnsafeBytes { archive in
    nvme.withUnsafeBytes { first in
      ufs.withUnsafeBytes { second in
        malformed.withUnsafeBytes { bad in
          inspectBootSetInventory(
            archive, scratch: &scratch,
            bootDriverPath: { index in
              if omitDrivers { return nil }
              if malformedDriver { return index == 0 ? bad : nil }
              if index == 0 { return first }
              if index == 1 { return duplicateFirstDriver ? first : second }
              return nil
            },
            acceptBootDriver: { index, range in
              accepted.append((index, range))
              return accept
            })
        }
      }
    }
  }
}

@Test func completeBootSetInventory() {
  var scratch = DigestScratch()
  let fixture = inventoryFixture()
  var accepted: [(UInt32, Range<Int>)] = []
  let result = inspectInventory(fixture.bytes, scratch: &scratch, accepted: &accepted)
  guard case .complete(
    let kernel, let configuration, let initialProcess, let deviceKitManager, let library,
    let systemRoot) = result
  else {
    Issue.record("complete inventory refused: \(String(describing: refusal(of: result)))")
    return
  }
  fixture.bytes.withUnsafeBytes { archive in
    #expect(Array(archive[kernel]) == Array("kernel".utf8))
    #expect(Array(archive[initialProcess]) == Array("init".utf8))
    #expect(Array(archive[deviceKitManager]) == Array("manager".utf8))
    #expect(Array(archive[library]) == Array("lib".utf8))
    #expect(Array(archive[systemRoot]) == (1...32).map { UInt8($0) })
    #expect(archive[configuration].count == 62)
  }
  #expect(accepted.count == 2)
  #expect(accepted[0].0 == 0)
  #expect(accepted[1].0 == 1)
  #expect(accepted[0].1 != accepted[1].1)
}

@Test func bootSetInventoryRefusals() {
  var scratch = DigestScratch()
  var accepted: [(UInt32, Range<Int>)] = []

  let missing = inventoryFixture(drop: "devicekit.manager")
  #expect(
    refusal(of: inspectInventory(missing.bytes, scratch: &scratch, accepted: &accepted))
      == .missing(.deviceKitManager))

  var corrupt = inventoryFixture().bytes
  let initAt = inventoryFixture().payloadAt["tessera.init"]!
  corrupt[initAt] ^= 1
  #expect(
    refusal(of: inspectInventory(corrupt, scratch: &scratch, accepted: &accepted))
      == .digestMismatch(.initialProcess))

  var compressed = inventoryFixture()
  compressed.bytes[compressed.codecAt["kernel"]!] = 1
  #expect(
    refusal(of: inspectInventory(compressed.bytes, scratch: &scratch, accepted: &accepted))
      == .compressed(.kernel))

  let zeroRoot = inventoryFixture(zeroRoot: true)
  #expect(
    refusal(of: inspectInventory(zeroRoot.bytes, scratch: &scratch, accepted: &accepted))
      == .invalidSystemRootHash)

  let valid = inventoryFixture()
  #expect(
    refusal(
      of: inspectInventory(
        valid.bytes, scratch: &scratch, duplicateFirstDriver: true, accepted: &accepted))
      == .duplicateBootDriver)
  #expect(
    refusal(
      of: inspectInventory(valid.bytes, scratch: &scratch, omitDrivers: true, accepted: &accepted))
      == .missing(.bootDriver))
  #expect(
    refusal(
      of: inspectInventory(valid.bytes, scratch: &scratch, malformedDriver: true, accepted: &accepted))
      == .malformedBootDriverPath)
  #expect(
    refusal(
      of: inspectInventory(valid.bytes, scratch: &scratch, accept: false, accepted: &accepted))
      == .bootDriverNotAccepted)
}
