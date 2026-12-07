import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// Supplemental hosted early-console evidence. The serial console is a boot
// and diagnostics mechanism of sections 4, 6 and 28.5, not a section 34.1
// catalog row, so this evidence keeps the `hosted.` prefix. The case drives
// tarwin-boot's production 16550A implementation; the hosted UART supplies
// the register state, FIFOs, pacing and wire.

private struct HostedSerialObservation {
  var productionStartup = false
  var logicalWireExpansion = false
  var pacedBinaryWire = false
  var registerDiscipline = false
}

private func hostedSerialConsoleSequence(
  _ machine: HostedMachine
) -> HostedSerialObservation? {
  guard let port = HostedSerialPort(machine: machine, divisor: 3) else { return nil }
  var observed = HostedSerialObservation()
  switch UART16550.start(registers: port, pollLimit: 128) {
  case .failure:
    return observed
  case .success(var console):
    observed.productionStartup = port.transmittedCount == 0 && !port.interruptAsserted
      && port.baudDivisor == 3 && port.lineControl == 0x03
    guard case .success(let report) = console.write("hello\nend\n") else {
      return observed
    }
    let drained: Bool
    switch console.drain() {
    case .success: drained = true
    case .failure: drained = false
    }
    observed.logicalWireExpansion = report.logicalBytes == "hello\nend\n".utf8.count
      && report.wireBytes == "hello\r\nend\r\n".utf8.count && drained
      && port.takeTransmitted() == Array("hello\r\nend\r\n".utf8)
      && port.droppedTransmitCount == 0
  }

  guard let paced = HostedSerialPort(machine: machine, wireCapacity: 2),
    case .success(var binary) = UART16550.start(registers: paced, pollLimit: 128)
  else {
    return observed
  }
  var binaryWrites = true
  for byte in [UInt8(0x41), 0x0a, 0x42] {
    if case .failure = binary.writeByte(byte) { binaryWrites = false }
  }
  observed.pacedBinaryWire = binaryWrites
    && paced.takeTransmitted(max: 2) == [0x41, 0x0a]
    && paced.takeTransmitted() == [0x42]
  observed.registerDiscipline = port.refusedAccessCount == 0 && paced.refusedAccessCount == 0
  return observed
}

func makeHostedSerialConsoleCase() -> HostedCase {
  HostedCase(
    key: "hosted.boot.serial-console", suite: HostedSuiteName.bootUpdate,
    title: "production 16550A early console over the hosted UART"
  ) { context in
    guard let observed = hostedSerialConsoleSequence(context.machine) else {
      return .notVerified("the hosted serial port could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "serial-console\tproduction-startup-device-identification\t" + verdict(observed.productionStartup),
      "serial-console\tlogical-newline-wire-expansion\t" + verdict(observed.logicalWireExpansion),
      "serial-console\tpaced-binary-wire-order\t" + verdict(observed.pacedBinaryWire),
      "serial-console\texact-register-access-discipline\t" + verdict(observed.registerDiscipline),
    ]
    let holds = observed.productionStartup && observed.logicalWireExpansion
      && observed.pacedBinaryWire && observed.registerDiscipline
    let row = "boot-behavior\tserial-console-production-chain\t" + verdict(holds)
    return holds
      ? .passed(
        "the production serial console ran against the hosted UART register and wire state",
        rows: rows + [row])
      : .failed(
        "the hosted serial-console chain violated device or wire behavior",
        rows: rows + [row])
  }
}
