import TarwinArchHostedDebug
import TarwinArchHostedMachine
import TarwinDebugImage

// Supplemental hosted debug-image evidence. Section 28.4's polled storage
// writer and section 28.5's serial line are panic-time mechanisms, so their
// composition cannot use the running system's drivers or interrupts. The
// case binds tarwin-trace's production polled implementations to the hosted
// UART and NVMe controller: the device models own register state, queue
// timing, DMA and the medium, while the production drivers own initialization
// orders and bounded polling.

private struct HostedDebugImageObservation {
  var serialRoundTrip = false
  var nvmeWriteFlush = false
  var partitionIsolation = false
  var teardown = false
}

private func hostedDebugSerialSequence(_ machine: HostedMachine) -> Bool {
  guard let port = HostedSerialPort(machine: machine, divisor: 3),
    let serial = PolledSerial16550(registers: port, divisor: 1)
  else { return false }
  var transmitted = true
  for byte in Array("db".utf8) {
    transmitted = transmitted && serial.send(byte, wait: { true })
  }
  let wireExact = port.takeTransmitted() == Array("db".utf8)
  let accepted = port.receive([0x6b, 0x0a]) == 2
  let receivedExact = serial.receive() == 0x6b && serial.receive() == 0x0a
    && serial.receive() == nil
  return transmitted && wireExact && accepted && receivedExact
    && port.baudDivisor == 1 && port.refusedAccessCount == 0
}

private func hostedDebugNVMeSequence(_ machine: HostedMachine) -> (
  writeFlush: Bool, isolation: Bool, teardown: Bool
)? {
  guard let namespace = HostedNVMeNamespaceDescription(blocks: 64),
    let composition = HostedDebugNVMeComposition(
      machine: machine, namespaces: [namespace], nvmePageCount: 20,
      executionTicks: 100, readyTicks: 50),
    var writer = composition.makeWriter(
      partition: DumpPartition(firstBlock: 4, blockCount: 4))
  else { return nil }
  let blockBytes = Int(writer.blockBytes)
  guard blockBytes == HostedNVMeController.blockBytes else { return nil }
  for index in 0..<blockBytes {
    writer.transfer[index] = UInt8(truncatingIfNeeded: 19 + index * 31)
  }
  let wrote = writer.write(block: 0, blocks: 1)
  let flushed = writer.flush()
  let writeFlush = wrote && flushed
  let controller = composition.nvme.controller
  let bytesExact = controller.mediumByte(nsid: 1, block: 4, byte: 0) == 19
    && controller.mediumByte(nsid: 1, block: 4, byte: 1) == 50
    && controller.mediumByte(nsid: 1, block: 4, byte: 4095)
      == UInt8(truncatingIfNeeded: 19 + 4095 * 31)
  let outOfPartitionRefused = !writer.write(block: 4, blocks: 1)
  let isolation = controller.mediumByte(nsid: 1, block: 3, byte: 0) == 0
    && controller.mediumByte(nsid: 1, block: 6, byte: 4095) == 0
    && outOfPartitionRefused
  return (writeFlush && bytesExact, isolation, composition.teardown())
}

private func hostedDebugImageSequence(
  _ machine: HostedMachine
) -> HostedDebugImageObservation? {
  let serial = hostedDebugSerialSequence(machine)
  guard let nvme = hostedDebugNVMeSequence(machine) else { return nil }
  return HostedDebugImageObservation(
    serialRoundTrip: serial, nvmeWriteFlush: nvme.writeFlush,
    partitionIsolation: nvme.isolation, teardown: nvme.teardown)
}

func makeHostedDebugImageCase() -> HostedCase {
  HostedCase(
    key: "hosted.trace.debug-image", suite: HostedSuiteName.trace,
    title: "production polled serial and NVMe debug-image writers over hosted devices"
  ) { context in
    guard let observed = hostedDebugImageSequence(context.machine) else {
      return .notVerified("the hosted debug-image composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "debug-image\tpolled-serial-hosted-uart\t" + verdict(observed.serialRoundTrip),
      "debug-image\tpolled-nvme-write-flush-medium\t" + verdict(observed.nvmeWriteFlush),
      "debug-image\tdump-partition-isolation\t" + verdict(observed.partitionIsolation),
      "debug-image\tdevice-teardown-quarantine\t" + verdict(observed.teardown),
    ]
    let holds = observed.serialRoundTrip && observed.nvmeWriteFlush
      && observed.partitionIsolation && observed.teardown
    let row = "trace-behavior\tdebug-image-production-chain\t" + verdict(holds)
    return holds
      ? .passed(
        "the production debug-image writers drove the hosted UART and NVMe controller",
        rows: rows + [row])
      : .failed(
        "the hosted debug-image boundary violated serial storage or teardown behavior",
        rows: rows + [row])
  }
}
