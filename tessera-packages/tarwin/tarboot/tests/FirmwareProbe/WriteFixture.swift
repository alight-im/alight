import Foundation


private func putProbe(_ b: inout [UInt8], _ at: Int, _ size: Int, _ value: Int) {
  for i in 0..<size { b[at + i] = UInt8(truncatingIfNeeded: UInt64(value) >> (i * 8)) }
}

// A minimal valid Tessera-profile ELF in a TIRA archive. The fixture follows
// the loader contract that note records live after the page-rounded end of
// every loaded file extent; the older tiny preflight fixture predates that
// proof and is intentionally not reused here.
private func probeKernelImage(target: Int) -> [UInt8] {
  let page = target == 183 ? 16384 : 4096
  var k = [UInt8](repeating: 0, count: page + 1024)
  putProbe(&k, 0, 4, 0x464c_457f)
  k[4...6] = [2, 1, 1]
  putProbe(&k, 16, 2, 3)
  putProbe(&k, 18, 2, target)
  putProbe(&k, 20, 4, 1)
  putProbe(&k, 24, 8, 0x4100)
  putProbe(&k, 32, 8, 64)
  putProbe(&k, 52, 2, 64)
  putProbe(&k, 54, 2, 56)
  putProbe(&k, 56, 2, 2)
  putProbe(&k, 64, 4, 1)
  putProbe(&k, 68, 4, 5)
  putProbe(&k, 80, 8, 0x4000)
  putProbe(&k, 96, 8, 0x120)
  putProbe(&k, 104, 8, 0x200)
  putProbe(&k, 112, 8, page)
  putProbe(&k, 120, 4, 4)
  putProbe(&k, 128, 8, page)
  var pos = page
  for kind in 1...7 where kind != 6 {
    let size = kind == 1 ? 32 : 1
    putProbe(&k, pos, 4, 8)
    putProbe(&k, pos + 4, 4, size)
    putProbe(&k, pos + 8, 4, kind)
    k[(pos + 12)..<(pos + 20)] = Array("Tessera\0".utf8)[...]
    k[pos + 20] = UInt8(kind)
    pos += 20 + ((size + 3) & ~3)
  }
  putProbe(&k, 152, 8, pos - page)
  return Array(k[..<pos])
}

private func probeArchive(target: Int) -> [UInt8] {
  let kernel = probeKernelImage(target: target)
  let table = 24 + kernel.count
  var b = [UInt8](repeating: 0, count: 24)
  b[0..<4] = Array("TIRA".utf8)[...]
  putProbe(&b, 4, 2, 1)
  putProbe(&b, 8, 4, 1)
  putProbe(&b, 16, 8, table)
  b += kernel
  b += [6]
  b += "kernel".utf8
  let rec = b.count
  b += Array(repeating: 0, count: 25)
  putProbe(&b, rec, 8, 24)
  putProbe(&b, rec + 8, 8, kernel.count)
  putProbe(&b, rec + 16, 8, kernel.count)
  // Independently calculated by the reference Python blake3 1.0.8 binding.
  switch target {
  case 183: b += hex("796f9d850ca5c1440a7da5a43bc828c1803cdd75af1189ee44ec3c50850a3d6e")
  case 62: b += hex("9308e78c2762d364d355f80f3080c83da7198ed29d09500e2bad6ab1f7afd448")
  case 243: b += hex("5fba0da9905d4a60bda930d61b73252f2ec9661e3de338b15d9351942a271107")
  default: preconditionFailure("unknown fixture architecture")
  }
  return b
}

@main
enum WriteFixture {
  static func main() throws {
    let args = CommandLine.arguments
    guard args.count == 4, let target = ["aarch64": 183, "x86_64": 62, "riscv64": 243][args[1]]
    else { throw CocoaError(.fileWriteInvalidFileName) }
    let external = ProcessInfo.processInfo.environment["TARBOOT_TEST_STAGE0_ARCHIVE"]
    let fixture: Data
    if let external {
      fixture = try Data(contentsOf: URL(fileURLWithPath: external))
    } else {
      fixture = Data(probeArchive(target: target))
    }
    try fixture.write(to: URL(fileURLWithPath: args[2]))
    let config = Data(
      (external == nil
        ? #"{"flags":[],"slot":"A"}"# : #"{"flags":["debug"],"securityVersion":1,"slot":"A"}"#).utf8
    )
    try config.write(
      to: URL(fileURLWithPath: args[3]).deletingLastPathComponent().appendingPathComponent(
        "expected-config.json"))
    func hex(_ bytes: Data) -> String {
      hostSHA256(bytes).map { String(format: "%02x", $0) }.joined()
    }
    var source = """
    let fixtureArchiveHash: StaticString = "\(hex(fixture))"
    let fixtureConfigHash: StaticString = "\(hex(config))"
    """
    if ProcessInfo.processInfo.environment["TARBOOT_TEST_FIFO"] == "1" {
      let digest = hostSHA256(fixture)
      let after = hostSHA256(Data(repeating: 0, count: 32) + digest)
      for (name, bytes) in [("fifoProbeDigest", digest), ("fifoProbePCR", Data(after))] {
        source += "\nlet \(name): InlineArray<32,UInt8> = [" + bytes.map(String.init).joined(separator: ",") + "]\n"
      }
    }
    if let file = ProcessInfo.processInfo.environment["TARBOOT_QEMU_ENROLLMENT"] {
      let bytes = try Data(contentsOf: URL(fileURLWithPath: file))
      guard bytes.count == 2036, bytes.prefix(4).elementsEqual("TQE1".utf8) else { throw CocoaError(.fileReadCorruptFile) }
      source += "\n#if TARBOOT_TEST_SIGNED\nnonisolated(unsafe) var qemuEnrollment: InlineArray<2036,UInt8> = ["
        + bytes.map(String.init).joined(separator: ",") + "]\n#endif\n"
    }
    try source.write(toFile: args[3], atomically: true, encoding: .utf8)
  }
}
