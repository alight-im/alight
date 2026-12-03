#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinRecoveryHost
import TarwinUpdate

// tarwin-recover: asks a device that booted its recovery boot set to do what
// Tarwin §30.3 lets it: repair or reinstall both slots, erase itself after
// its secure element confirms the user's credential, export diagnostics.
//
// Exit status: 0 the device did what was asked; 1 it did not, or not all of
// it; 2 the command line is wrong or the device could not be reached.

let usage = """
  usage: tarwin-recover <device> [--speed <bits per second>] [--wait <seconds>] <command>

  <device> is a serial port or USB serial function, or unix:<path> for a
  Unix stream socket.

  commands:
    status                         what state the device is in
    recover [--train-a <dir>] [--train-b <dir>]
                                   repair both slots, restoring a slot that
                                   cannot be repaired from its train
    erase                          erase the device; asks for its credential
    continue-erase                 finish an erase a failed step stopped
    export <dir>                   save the device's diagnostics in <dir>
    restart                        restart the device

  A train directory holds the files manifest, manifest.signature, boot-set,
  boot-set.signature and system.delta.
  """

func stop(_ message: String, status: Int32 = 2) -> Never {
  var text = "tarwin-recover: " + message + "\n"
  text.withUTF8 { _ = write(2, $0.baseAddress, $0.count) }
  exit(status)
}

func slotName(_ slot: UInt8) -> String { slot == 0 ? "A" : "B" }

func describe(_ failure: RecoveryHostFailure) -> String {
  switch failure {
  case .linkLost: return "the device does not answer"
  case .damagedFrame: return "what the device sent arrived damaged"
  case .rejected(let why): return "the device refused the request (\(why))"
  case .unexpectedFrame(let kind): return "the device sent a frame out of place (kind \(kind))"
  case .malformedAnswer: return "the device's answer is not one this tool knows"
  case .deviceFramesTooLong: return "the device's frames are longer than this tool holds"
  case .payloadTooLong: return "the credential is longer than the device accepts"
  }
}

func sessionRefusal(_ code: UInt8) -> String {
  switch code {
  case 1: return "not a system slot"
  case 2: return "its boot set's signature does not verify"
  case 3: return "its boot set is below the anti-rollback version"
  case 4: return "its boot set is for another slot"
  case 5: return "the slot is damaged"
  case 6: return "the credential was not confirmed"
  case 7: return "an erase is unfinished"
  default: return "refusal \(code)"
  }
}

func describe(_ reason: RecoveryReason) -> String {
  switch reason.class {
  case 0: return "no train was tried"
  case 1: return sessionRefusal(reason.code)
  case 2: return "protected slot state could not be written"
  case 3:
    let names = [
      1: "the kernel is not the recovery kernel", 2: "the train is not a whole image",
      3: "protected slot state could not be written", 4: "the slot could not be formatted",
      5: "the train did not arrive whole",
    ]
    return names[Int(reason.code)] ?? "reinstallation refusal \(reason.code)"
  case 4: return "the train was refused (install code \(reason.code))"
  case 5:
    let names = [
      1: "the train's manifest is malformed", 2: "the manifest's signature does not verify",
      3: "the train is not newer", 4: "the train is for the other slot",
      5: "the device has too little staging memory for the train",
      6: "an artifact of the train is truncated", 7: "an artifact of the train is corrupt",
      8: "the train stopped arriving",
      9: "the train's system image is not the one asked for",
      10: "the slot's system image is in use",
    ]
    let text = names[Int(reason.code)] ?? "download refusal \(reason.code)"
    guard (6...8).contains(reason.code), let artifact = TrainArtifact(rawValue: reason.artifact) else {
      return text
    }
    return text + " (" + trainFileName(artifact) + ")"
  default: return "reason \(reason.class).\(reason.code)"
  }
}

func describe(_ state: SlotState) -> String {
  "tries \(state.tries), " + (state.confirmed ? "confirmed" : "unconfirmed")
}

func show(_ status: RecoveryDeviceStatus) {
  print("recovery kernel: " + (status.debugImage ? "debug image" : "release image"))
  if let slots = status.slotState.slots {
    print("active slot: " + slotName(slots.active))
    print("slot A: " + describe(slots.a))
    print("slot B: " + describe(slots.b))
  } else {
    print("protected slot state: unreadable")
  }
  print("anti-rollback version: \(status.slotState.securityFloor)")
  for (name, version) in [("A", status.slotState.versionA), ("B", status.slotState.versionB)] {
    if let version {
      print("slot \(name) boot set: verifies, security version \(version)")
    } else {
      print("slot \(name) boot set: does not verify")
    }
  }
  if let step = status.pendingEraseStep { print("erase: unfinished at step \(step)") }
  if status.recoveryWaiting { print("recovery: waiting for a train to continue") }
}

func show(_ outcome: HostSlotOutcome, slot: UInt8) -> Bool {
  switch outcome {
  case .repaired:
    print("slot \(slotName(slot)): repaired")
    return true
  case .restored(let systemImage, let bootSet):
    var parts: [String] = []
    if systemImage { parts.append("system image") }
    if bootSet { parts.append("boot set") }
    print(
      "slot \(slotName(slot)): restored from its train"
        + (parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + " rewritten)"))
    return true
  case .unrecovered(let repair, let restore):
    print("slot \(slotName(slot)): not recovered")
    print("  repair: " + describe(repair))
    print("  train: " + describe(restore))
    return false
  }
}

/// Read a line from the terminal without showing it. The bytes are in
/// memory this function allocates once and the caller zeroes.
func readCredential(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
  var saved = termios()
  let terminal = isatty(0) == 1 && tcgetattr(0, &saved) == 0
  if terminal {
    var quiet = saved
    quiet.c_lflag &= ~tcflag_t(ECHO)
    tcsetattr(0, TCSAFLUSH, &quiet)
    var prompt = "Device credential: "
    prompt.withUTF8 { _ = write(2, $0.baseAddress, $0.count) }
  }
  defer {
    if terminal {
      tcsetattr(0, TCSAFLUSH, &saved)
      var newline = "\n"
      newline.withUTF8 { _ = write(2, $0.baseAddress, $0.count) }
    }
  }
  var count = 0
  while true {
    var byte: UInt8 = 0
    let got = read(0, &byte, 1)
    if got < 0, errno == EINTR { continue }
    if got <= 0 || byte == 0x0a { break }
    guard count < buffer.count else { return nil }
    buffer[count] = byte
    count += 1
    byte = 0
  }
  if count > 0, buffer[count - 1] == 0x0d { count -= 1 }
  return count
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { stop(usage) }
let device = arguments.removeFirst()
var speed: UInt32?
var waitSeconds: Int32 = 30
while let option = arguments.first, option.hasPrefix("--") {
  arguments.removeFirst()
  guard let value = arguments.first else { stop(usage) }
  arguments.removeFirst()
  switch option {
  case "--speed":
    guard let parsed = UInt32(value), parsed > 0 else { stop(usage) }
    speed = parsed
  case "--wait":
    guard let parsed = Int32(value), parsed > 0, parsed <= 3600 else { stop(usage) }
    waitSeconds = parsed
  default: stop(usage)
  }
}
guard let command = arguments.first else { stop(usage) }
arguments.removeFirst()

// A device that restarts or is unplugged closes the stream under a write.
signal(SIGPIPE, SIG_IGN)

let stream: FileDescriptorStream
do {
  stream = try openRecoveryDevice(device, speed: speed, waitMilliseconds: waitSeconds * 1000)
} catch {
  switch error {
  case .open(let code): stop("cannot open \(device): " + String(cString: strerror(code)))
  case .terminal(let code):
    stop("cannot set up \(device): " + String(cString: strerror(code)))
  case .pathTooLong: stop("socket path too long: \(device)")
  }
}
var host = RecoveryHost(stream: stream)

do {
  switch command {
  case "status":
    guard arguments.isEmpty else { stop(usage) }
    show(try host.readStatus())

  case "recover":
    var a: String?
    var b: String?
    while let option = arguments.first {
      arguments.removeFirst()
      guard let value = arguments.first else { stop(usage) }
      arguments.removeFirst()
      switch option {
      case "--train-a": a = value
      case "--train-b": b = value
      default: stop(usage)
      }
    }
    let directories = TrainDirectories(a: a, b: b)
    // One line for each mebibyte of a train that has left.
    var reported: UInt64 = 0
    directories.progress = { [unowned directories] slot, artifact, _ in
      let now = directories.bytesServed >> 20
      if now != reported {
        reported = now
        print("slot \(slotName(slot)): \(trainFileName(artifact)), \(now) MiB of trains sent")
      }
    }
    // The host borrows the source for the whole request; the progress report
    // reads the same object through its own reference.
    var trains = directories
    switch try host.recover(trains: &trains) {
    case .finished(let slotA, let slotB, let next, let rebuilt):
      let recoveredA = show(slotA, slot: 0)
      let recoveredB = show(slotB, slot: 1)
      if rebuilt { print("protected slot state was unreadable and was written anew") }
      if let next {
        print("the device boots slot \(slotName(next)) next")
      } else {
        print("the device still boots recovery")
      }
      exit(recoveredA && recoveredB ? 0 : 1)
    case .interrupted(let slot, let artifact, let offset):
      print(
        "interrupted: slot \(slotName(slot))'s train stopped at byte \(offset) of "
          + trainFileName(artifact) + "; run recover again to continue")
      exit(1)
    case .refused(let code):
      print("refused: " + sessionRefusal(code))
      exit(1)
    }

  case "erase", "continue-erase":
    guard arguments.isEmpty else { stop(usage) }
    let answer: HostErase
    if command == "erase" {
      let credential = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
      defer {
        for index in 0..<credential.count { credential[index] = 0 }
        credential.deallocate()
      }
      guard let count = readCredential(into: credential) else {
        stop("the credential is longer than this tool reads")
      }
      answer = try host.erase(
        credential: UnsafeRawBufferPointer(rebasing: credential[0..<count]))
    } else {
      answer = try host.continueErase()
    }
    switch answer {
    case .erased:
      print("erased; the device needs a slot recovered before it boots one")
    case .credentialRejected:
      print("the device did not confirm the credential; nothing was erased")
      exit(1)
    case .lockedOut:
      print("the device takes no more attempts for now; nothing was erased")
      exit(1)
    case .refused(let code):
      print("refused: " + sessionRefusal(code))
      exit(1)
    case .stopped(let step):
      print("the erase stopped at step \(step); run continue-erase to finish it")
      exit(1)
    }

  case "export":
    guard arguments.count == 1 else { stop(usage) }
    guard var store = ExportDirectory(arguments[0]) else {
      stop("\(arguments[0]) is not a directory that can be written to")
    }
    let report = try host.export(into: &store)
    var raw: UInt8 = 0
    while let artifact = DiagnosticArtifact(rawValue: raw) {
      raw += 1
      let name = diagnosticFileName(artifact)
      if report.contains(report.kept, artifact) {
        print("\(name): saved")
      } else if report.contains(report.absent, artifact) {
        print("\(name): the device holds none")
      } else if report.contains(report.withheld, artifact) {
        print("\(name): this recovery kernel does not export it")
      } else {
        print("\(name): failed")
      }
    }
    exit(report.failed == 0 ? 0 : 1)

  case "restart":
    guard arguments.isEmpty else { stop(usage) }
    if try host.restart() {
      print("the device is restarting")
    } else {
      print("refused: an erase is unfinished; run continue-erase first")
      exit(1)
    }

  default:
    stop(usage)
  }
} catch {
  stop(describe(error))
}
