// Publishes the train this tree builds (Tarwin §29.1): signs the boot sets
// of slots A and B and the train's manifests with a platform key, and writes
// the whole system image, a delta from each earlier system volume given, and
// everything else a device downloads, into a directory a server serves or
// directly into the train directory carried FAT media hold (decisions UP-052
// and UP-068).
//
//   tarwin-train-publish --output <directory or FAT volume> --system <volume image>
//       --boot-set-a <archive> --boot-set-b <archive> --key <seeds>
//       --serial <hexadecimal> --valid-from <seconds> --valid-until <seconds>
//       [--root-name <text>] [--signer-name <text>] [--release-key]
//       [--base <volume image>]... [--previous <manifest> --previous-signature <signature>]
//       [--boot-driver <member path>]... [--firmware] [--tarboot] [--fat-volume]
//       [--changes <TARWIN-CHANGES.md>] [--instant <seconds>]
//
// The train is the newest one `TARWIN-CHANGES.md` records and the
// system-call table is this tree's: a train is published from the tree that
// built it. `--key` is a file of 96 bytes: the seeds of the root, of the
// Ed25519 signer and of the ML-DSA-65 signer. `--release-key` says the root
// is enrolled as Tessera's release key rather than a user's platform key.
// `--previous` is any manifest the previous train was published with, and
// `--previous-signature` its detached signature; the pair is authenticated
// before it decides whether the new train may ever activate live.
// Times are seconds since the Unix epoch. With `--fat-volume`, `--output`
// is an existing raw FAT volume image or device rather than a directory;
// the tool writes `\EFI\TARWIN\TRAIN` in place and neither creates,
// partitions nor formats media.

import Foundation
import Tarboot
import TarwinBoot
import TarwinTrainPublish
import TarwinTrainSigning
import TarwinUpdate

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-train-publish: " + message + "\n").utf8))
  exit(status)
}

func text(_ train: TarwinBoot.TarwinTrainVersion) -> String { "\(train.year).\(train.month).\(train.week)" }

func hex(_ digest: Digest256) -> String {
  String(trainEditionDirectory(from: digest).dropFirst(5))
}

var single: [String: String] = [:]
var bases: [String] = []
var drivers: [String] = []
var flags: Set<String> = []
var arguments = Array(CommandLine.arguments.dropFirst())
let valued: Set<String> = [
  "--output", "--system", "--boot-set-a", "--boot-set-b", "--key", "--serial", "--valid-from",
  "--valid-until", "--root-name", "--signer-name", "--previous", "--previous-signature",
  "--changes", "--instant",
]
while !arguments.isEmpty {
  let name = arguments.removeFirst()
  if ["--release-key", "--firmware", "--tarboot", "--fat-volume"].contains(name) {
    flags.insert(name)
    continue
  }
  guard !arguments.isEmpty else { stop(2, "\(name) needs a value") }
  let value = arguments.removeFirst()
  if name == "--base" {
    bases.append(value)
  } else if name == "--boot-driver" {
    drivers.append(value)
  } else if valued.contains(name), single[name] == nil {
    single[name] = value
  } else {
    stop(2, "unknown or repeated option \(name)")
  }
}
@MainActor func required(_ name: String) -> String {
  guard let value = single[name] else { stop(2, "\(name) is required") }
  return value
}
func contents(_ path: String) -> [UInt8] {
  guard let data = FileManager.default.contents(atPath: path) else { stop(1, "cannot read \(path)") }
  return [UInt8](data)
}
@MainActor func seconds(_ name: String) -> Int64 {
  guard let value = Int64(required(name)) else { stop(2, "\(name) is not a number of seconds") }
  return value
}

let changesPath =
  single["--changes"]
  ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("TARWIN-CHANGES.md").path
let seeds = contents(required("--key"))
guard seeds.count == 96 else { stop(1, "the key file is not three 32-byte seeds") }
let serialText = Array(required("--serial").utf8)
var serial: [UInt8] = []
guard serialText.count % 2 == 0 else { stop(2, "--serial is not whole bytes of hexadecimal") }
for index in stride(from: 0, to: serialText.count, by: 2) {
  guard let byte = UInt8(String(decoding: serialText[index..<(index + 2)], as: UTF8.self), radix: 16)
  else { stop(2, "--serial is not hexadecimal") }
  serial.append(byte)
}
guard
  let signer = TrainSigningIdentity(
    rootSeed: Array(seeds[0..<32]), ed25519Seed: Array(seeds[32..<64]),
    mldsa65Seed: Array(seeds[64..<96]), rootName: single["--root-name"] ?? "Tarwin platform root",
    signerName: single["--signer-name"] ?? "Tarwin train signer", serial: serial,
    notBefore: seconds("--valid-from"), notAfter: seconds("--valid-until"))
else { stop(1, "the key, serial number or validity cannot make a signing identity") }

let systemPath = required("--system")
guard let system = VolumeImageFile(path: systemPath) else {
  stop(1, "\(systemPath) is not a volume image")
}
var baseImages: [VolumeImageFile] = []
for path in bases {
  guard let image = VolumeImageFile(path: path) else { stop(1, "\(path) is not a volume image") }
  baseImages.append(image)
}

let release = TrainRelease(
  train: runningTrain, changes: contents(changesPath), bootSetA: contents(required("--boot-set-a")),
  bootSetB: contents(required("--boot-set-b")), systemCallTable: runningSystemCallTable,
  previousManifest: single["--previous"].map(contents),
  previousManifestSignature: single["--previous-signature"].map(contents),
  firmwareChanged: flags.contains("--firmware"),
  tarbootChanged: flags.contains("--tarboot"),
  signerClass: flags.contains("--release-key") ? .tesseraRelease : .userPlatform,
  bootDrivers: drivers,
  instant: single["--instant"] == nil
    ? Int64(Date().timeIntervalSince1970) : seconds("--instant"))
let outputPath = required("--output")
let publication: TrainPublication
if flags.contains("--fat-volume") {
  guard let medium = MutableVolumeImageFile(path: outputPath) else {
    stop(1, "\(outputPath) is not an available writable volume image or device")
  }
  guard var sink = makeFatTrainPublishSink(media: medium) else {
    stop(1, "\(outputPath) is not a writable FAT volume whose train directory can be prepared")
  }
  publication = publishTrain(release, system: system, bases: baseImages, signer: signer, into: &sink)
} else {
  var directory = TrainDirectory(path: outputPath)
  publication = publishTrain(release, system: system, bases: baseImages, signer: signer, into: &directory)
}
switch publication {
case .published(let train):
  print("train \(text(train.train)), system image \(hex(train.systemRoot))")
  print("kernel or system-call table changed: \(train.kernelChanged ? "yes" : "no")")
  print("whole image: \(train.wholeImageBytes) bytes")
  for base in train.deltaBases { print("delta from \(hex(base))") }
case .refused(let refusal):
  switch refusal {
  case .changeLog(let finding):
    stop(1, "\(changesPath) does not record train \(text(runningTrain)): \(finding)")
  case .previousTrain:
    stop(
      1,
      "--previous and --previous-signature must be an authenticated manifest of the train before \(text(runningTrain))"
    )
  case .signerClass: stop(1, "the signer's class signs no train")
  case .systemImage: stop(1, "\(systemPath) holds no published system snapshot")
  case .base(let index):
    stop(1, "\(bases[index]) is not a volume the system image extends")
  case .deltaBaseLimit:
    stop(1, "choose at most \(TrainWindow.capacity) delta base volumes")
  case .bootSet(let slot):
    stop(1, "a device would refuse the boot set for slot \(slot == .a ? "A" : "B")")
  case .kernelImage(let slot):
    stop(
      1, "the kernel image of slot \(slot == .a ? "A" : "B")'s boot set is not signed by this signer")
  case .bootSetsDiffer:
    stop(1, "the two boot sets differ in security version or kernel image")
  case .manifest: stop(1, "the manifest could not be signed")
  case .write(let path): stop(1, "cannot write \(path)")
  case .withdraw: stop(1, "cannot withdraw the publication already in the output")
  }
}
