import GuestPlatform
import TarwinSecurity

// The guest half of the `tarwin-qemu-suite` v2 contract (see the adapter's
// Protocol.swift, which is the parser this must satisfy).
//
// The adapter gives the machine three firmware-configuration files: the
// collection identifier, the ordered plan (`<key>\ttarwin\t1` per line) and
// the sealed definitions. The guest answers on its first serial port with a
// header binding those exact bytes by SHA-256, one length-prefixed frame per
// plan key it actually executed, in plan order, and a terminator saying
// whether every plan key was executed. A key with no on-target case gets no
// frame — the guest never writes a verdict for work it did not do — and the
// terminator is then `incomplete`, which the adapter reports as a failed run.

private let maximumPlanBytes = 1 << 20
private let maximumDefinitionBytes = 16 << 20
private let maximumCaptureBytes = 4 << 20

private func write(_ text: StaticString) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    guestSerialWrite(text.utf8Start[index])
    index &+= 1
  }
}

private func write(_ bytes: [UInt8]) {
  for byte in bytes { guestSerialWrite(byte) }
}

// Without the heap: the trap path writes a length too.
private func write(decimal value: Int) {
  var digits = InlineArray<20, UInt8>(repeating: 0)
  var count = 0
  var rest = UInt64(value)
  repeat {
    digits[count] = UInt8(truncatingIfNeeded: rest % 10) &+ 48
    rest /= 10
    count &+= 1
  } while rest > 0
  while count > 0 {
    count &-= 1
    guestSerialWrite(digits[count])
  }
}

private func write(hex value: UInt64) {
  var shift: UInt64 = 64
  while shift > 0 {
    shift &-= 4
    let nibble = UInt8(truncatingIfNeeded: value >> shift) & 0xf
    guestSerialWrite(nibble < 10 ? nibble &+ 48 : nibble &+ 87)
  }
}

private func writeDigest(of bytes: [UInt8]) {
  var digest = InlineArray<32, UInt8>(repeating: 0)
  bytes.withUnsafeBytes { input in
    var state = SHA256()
    state.update(input)
    withUnsafeMutableBytes(of: &digest) { state.finalize(into: $0) }
  }
  for index in 0..<32 {
    let byte = digest[index]
    let high = byte >> 4
    let low = byte & 0xf
    guestSerialWrite(high < 10 ? high &+ 48 : high &+ 87)
    guestSerialWrite(low < 10 ? low &+ 48 : low &+ 87)
  }
}

private func finish(_ completion: StaticString) -> Never {
  write("end\ttarwin-qemu-suite\t")
  write(completion)
  write("\n")
  guestSerialDrain()
  guestPowerOff()
}

private func matches(_ key: ArraySlice<UInt8>, _ name: StaticString) -> Bool {
  guard key.count == name.utf8CodeUnitCount else { return false }
  var index = 0
  for byte in key {
    if byte != name.utf8Start[index] { return false }
    index &+= 1
  }
  return true
}

/// The plan's keys, or nil when a line is not `<key>\ttarwin\t1`.
private func planKeys(_ plan: [UInt8]) -> [ArraySlice<UInt8>]? {
  var keys: [ArraySlice<UInt8>] = []
  var start = 0
  while start < plan.count {
    var end = start
    while end < plan.count, plan[end] != 10 { end &+= 1 }
    guard end < plan.count else { return nil }
    var tab = start
    while tab < end, plan[tab] != 9 { tab &+= 1 }
    guard tab > start, matches(plan[(tab &+ 1)..<end], "tarwin\t1") else { return nil }
    keys.append(plan[start..<tab])
    start = end &+ 1
  }
  return keys
}

// The case a trap would interrupt. The trap path closes its frame as a
// failure carrying the trap, so a faulting mechanism is evidence rather than
// a silent timeout.
nonisolated(unsafe) private var runningKey: [UInt8]? = nil

private func frame(_ key: [UInt8], passed: Bool, _ capture: [UInt8]) {
  write("case-begin\t")
  write(key)
  write(passed ? "\tpass\t" : "\tfail\t")
  write(decimal: capture.count)
  write("\n")
  write(capture)
  write("\ncase-end\t")
  write(key)
  write("\n")
}

/// Ends the run after a trap. Called by the architecture's trap entry with
/// whatever identifies the trap on that architecture.
public func guestSuiteTrap(_ kind: UInt64, _ cause: UInt64, _ address: UInt64, _ detail: UInt64) -> Never {
  // Written without the heap: the trap may be the heap's own.
  let parts: (StaticString, StaticString, StaticString, StaticString) = (
    "FAILED unexpected trap kind 0x", " cause 0x", " at 0x", " detail 0x"
  )
  func describe() {
    write(parts.0)
    write(hex: kind)
    write(parts.1)
    write(hex: cause)
    write(parts.2)
    write(hex: address)
    write(parts.3)
    write(hex: detail)
  }
  if let key = runningKey {
    runningKey = nil
    // The frame announces its capture length before the capture: four
    // labels and four sixteen-digit values.
    let length =
      parts.0.utf8CodeUnitCount + parts.1.utf8CodeUnitCount + parts.2.utf8CodeUnitCount
      + parts.3.utf8CodeUnitCount + 4 * 16
    write("case-begin\t")
    write(key)
    write("\tfail\t")
    write(decimal: length)
    write("\n")
    describe()
    write("\ncase-end\t")
    write(key)
    write("\n")
    finish("incomplete")
  }
  // Outside a case there is no frame to carry the trap. The line below is
  // not transcript grammar, so the adapter rejects the run as malformed and
  // the serial log says why.
  write("tarwin-qemu-suite: ")
  describe()
  write("\n")
  guestSerialDrain()
  guestPowerOff()
}

/// Runs the plan against `cases` and never returns: the machine powers off
/// once the terminator has left the serial port.
public func guestSuiteRun(
  build: StaticString, machineProcessors: Int, actors: Int, cases: [GuestCase]
) -> Never {
  guard let collection = guestFirmwareFile("opt/tarwin/collection", maximum: 64),
    let plan = guestFirmwareFile("opt/tarwin/plan", maximum: maximumPlanBytes),
    let definitions = guestFirmwareFile("opt/tarwin/definitions", maximum: maximumDefinitionBytes)
  else {
    // Without the three inputs there is no collection to bind a transcript
    // to; say so in a form the adapter's parser rejects, and stop.
    write("tarwin-qemu-suite: firmware configuration is missing the collection inputs\n")
    guestSerialDrain()
    guestPowerOff()
  }

  write("tarwin-qemu-suite\tv2\t26.11.1\ncollection\t")
  write(collection)
  write("\narch\t")
  write(guestArchitecture)
  write("\nbuild\t")
  write(build)
  write("\nplan-sha256\t")
  writeDigest(of: plan)
  write("\ndefinitions-sha256\t")
  writeDigest(of: definitions)
  write("\nmachine-processors\t")
  write(decimal: machineProcessors)
  write("\nstarted-processors\t")
  write(decimal: actors)
  write("\nbegin\ttarwin-qemu-suite\n")

  guard let keys = planKeys(plan) else { finish("incomplete") }
  var executed = 0
  for key in keys {
    // A duplicate inventory entry is ambiguous authority rather than a race
    // the first registrant wins. It is a failed frame for the planned key,
    // so the transcript proves inventory corruption instead of selecting one
    // implementation and silently hiding the other.
    var found: GuestCase? = nil
    var registrations = 0
    for candidate in cases where matches(key, candidate.key) {
      registrations &+= 1
      if registrations == 1 { found = candidate }
    }
    if registrations > 1 {
      var context = CaseContext(
        collection: collection, architecture: guestArchitecture, build: build, key: Array(key),
        machineProcessors: machineProcessors, actors: actors)
      context.capture.note("FAILED duplicate guest-case registration")
      frame(context.key, passed: false, context.capture.bytes)
      executed &+= 1
      continue
    }
    guard let found else { continue }
    var context = CaseContext(
      collection: collection, architecture: guestArchitecture, build: build, key: Array(key),
      machineProcessors: machineProcessors, actors: actors)
    runningKey = context.key
    found.run(&context)
    runningKey = nil
    var capture = context.capture
    var passed = !context.failed
    if capture.bytes.isEmpty {
      // A case that observed nothing proved nothing.
      capture.note("FAILED the case recorded no observation")
      passed = false
    }
    if capture.bytes.count > maximumCaptureBytes {
      capture = Capture()
      capture.note("FAILED the capture exceeded the frame limit")
      passed = false
    }
    frame(context.key, passed: passed, capture.bytes)
    executed &+= 1
  }
  finish(executed == keys.count ? "complete" : "incomplete")
}
