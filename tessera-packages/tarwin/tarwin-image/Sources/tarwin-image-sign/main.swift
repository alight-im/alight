import Foundation
import TarwinImage
import TarwinImageLink

// tarwin-image-sign message <aarch64|x64|rv64> <role> <unsigned> <chain> <message-out>
// tarwin-image-sign attach  <aarch64|x64|rv64> <role> <unsigned> <chain>
//                           <ed25519-signature> <mldsa65-signature> <signed-out>
//
// Signs an image made by `tarwin-image-link` (Tarwin §7.1 note 2) without
// ever holding a private key. `message` writes the exact bytes both
// algorithms sign for the image with `chain` as its certificate chain; the
// key holder signs them; `attach` verifies both values as the consumer's
// hybrid proof against the chain leaf keys, then writes the image with the
// note and the two signature values. Both steps derive the same image, so
// the message signed is the message of the image written.
//
// `role` is the one the image was linked with; `chain` is the certificate
// chain document verifiers read from the note.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-sign: \(message)\n".utf8))
  exit(1)
}

func read(_ path: String) -> [UInt8] {
  guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
  return [UInt8](data)
}

func write(_ bytes: [UInt8], _ path: String) {
  do { try Data(bytes).write(to: URL(fileURLWithPath: path), options: .atomic) } catch {
    fail("cannot write \(path)")
  }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first, (mode == "message" && arguments.count == 6)
    || (mode == "attach" && arguments.count == 8)
else {
  fail(
    "usage: tarwin-image-sign message <arch> <role> <unsigned> <chain> <message-out> | "
      + "attach <arch> <role> <unsigned> <chain> <ed25519-sig> <mldsa65-sig> <signed-out>")
}
let architecture: KernelImageArchitecture
switch arguments[1] {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: fail("unknown architecture \(arguments[1])")
}
guard let role = ImageRole(arguments[2]) else {
  fail("role is one of: kernel, app-executable, app-framework, app-plugin, system-executable, system-framework, system-plugin, driver")
}
let prepared: PreparedImageSignature
do {
  prepared = try prepareImageSignature(
    read(arguments[3]), architecture: architecture, role: role, chain: read(arguments[4]))
} catch {
  fail("\(arguments[3]): \(error)")
}
if mode == "message" {
  write(prepared.message, arguments[5])
} else {
  do {
    write(
      try completeImageSignature(
        prepared, ed25519: read(arguments[5]), mldsa65: read(arguments[6])), arguments[7])
  } catch {
    fail("\(error)")
  }
}
