import NVMeDriver
import TarwinArchHostedMachine
import TarwinArchHostedNVMe
import TarwinBlockWire

// Supplemental hosted storage evidence. Section 20.1's NVMe driver rows are
// exercised through the production driver here, but the machine is hosted
// development evidence rather than target acceptance, so the row keeps the
// `hosted.` prefix. Completions exist only because the hosted controller's
// command engine consumed doorbells, moved memory through the IOMMU and
// reached completion time on the machine counter.

private enum HostedNVMeConformanceError: Error {
  case construction
  case completionMissing
  case completionFailed
}

private func nvmeVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

private func nvmeFill(
  _ composition: HostedNVMeDriverComposition, page: Int, byteCount: Int, firstByte: UInt8
) -> Bool {
  guard let iova = composition.window.iova(page: page),
    let memory = composition.window.hostPointer(forIOVA: iova, byteCount: byteCount)
  else { return false }
  for byte in 0..<byteCount {
    memory.storeBytes(
      of: firstByte &+ UInt8(truncatingIfNeeded: byte), toByteOffset: byte,
      as: UInt8.self)
  }
  return true
}

private func nvmeBytesEqual(
  _ composition: HostedNVMeDriverComposition, firstPage: Int, secondPage: Int,
  byteCount: Int
) -> Bool {
  guard let firstIOVA = composition.window.iova(page: firstPage),
    let secondIOVA = composition.window.iova(page: secondPage),
    let first = composition.window.hostPointer(forIOVA: firstIOVA, byteCount: byteCount),
    let second = composition.window.hostPointer(forIOVA: secondIOVA, byteCount: byteCount)
  else { return false }
  for byte in 0..<byteCount
  where first.load(fromByteOffset: byte, as: UInt8.self)
    != second.load(fromByteOffset: byte, as: UInt8.self)
  { return false }
  return true
}

private func nvmeSubmitData(
  _ driver: inout NVMeController, window: HostedNVMeDmaWindow,
  id: UInt64, lba: UInt64, op: BlockOp, vectorIOVA: UInt64, listIOVA: UInt64,
  blocks: UInt64 = 1, vectorBytes: UInt32 = UInt32(hostedNVMeControllerPageBytes)
) throws {
  guard let request = BlockRequest(
    id: id, epoch: 1, lba: lba, blocks: op == .flush ? 0 : blocks, queue: 0,
    op: op, qos: .standard,
    payload: op == .flush ? BlockPayload() : BlockPayload(list: listIOVA, vectors: 1))
  else { throw HostedNVMeConformanceError.construction }
  try driver.submit(
    request.record(),
    allows: { address, bytes, _ in
      guard let count = Int(exactly: bytes) else { return false }
      return window.hostPointer(forIOVA: address, byteCount: count) != nil
    },
    readVector: { address in
      guard address == listIOVA else { return nil }
      return BlockDmaVector(address: vectorIOVA, bytes: vectorBytes)
    })
}

private func nvmeExpectCompletion(
  _ driver: inout NVMeController, id: UInt64, queue: UInt32 = 0
) throws {
  guard let completion = try driver.poll(queue: queue) else {
    throw HostedNVMeConformanceError.completionMissing
  }
  guard completion.id == id, completion.status == .ok else {
    throw HostedNVMeConformanceError.completionFailed
  }
}

/// Start the production driver, write and read three blocks through the
/// medium, execute write-zeroes and flush, then shut down and quarantine the
/// device mapping in the required order.
private func hostedNVMeDriverSequence(_ machine: HostedMachine) throws -> (
  startup: Bool, dataRoundTrip: Bool, zeroFlushAndTeardown: Bool
) {
  guard let namespace = HostedNVMeNamespaceDescription(blocks: 256),
    let composition = HostedNVMeDriverComposition(
      machine: machine, namespaces: [namespace], nvmePageCount: 64,
      queueCapacity: 4),
    let layout = composition.makeQueueLayout(listPagesPerQueue: 1)
  else { throw HostedNVMeConformanceError.construction }

  var driver = try NVMeController.start(
    composition.access, pages: layout.pages, depth: 8, epoch: 1
  ) { $0.first }
  let startup = driver.limits.capacity == 256
    && driver.limits.blockBytes == UInt32(hostedNVMeControllerPageBytes)
    && driver.queueCount == 1 && driver.limits.flush && driver.limits.zero
    && composition.access.strayAccessCount == 0

  let listPage = layout.firstDataPage
  let writePage = listPage + 1
  let readPage = listPage + 5
  let dataBytes = hostedNVMeControllerPageBytes * 3
  guard nvmeFill(composition, page: writePage, byteCount: dataBytes, firstByte: 17),
    let listIOVA = composition.window.iova(page: listPage),
    let writeIOVA = composition.window.iova(page: writePage),
    let readIOVA = composition.window.iova(page: readPage)
  else { throw HostedNVMeConformanceError.construction }

  try nvmeSubmitData(
    &driver, window: composition.window, id: 21, lba: 7, op: .write,
    vectorIOVA: writeIOVA, listIOVA: listIOVA, blocks: 3,
    vectorBytes: UInt32(dataBytes))
  guard machine.advanceCounter(by: 1_000) else {
    throw HostedNVMeConformanceError.construction
  }
  try nvmeExpectCompletion(&driver, id: 21)

  try nvmeSubmitData(
    &driver, window: composition.window, id: 22, lba: 7, op: .read,
    vectorIOVA: readIOVA, listIOVA: listIOVA, blocks: 3,
    vectorBytes: UInt32(dataBytes))
  guard machine.advanceCounter(by: 1_000) else {
    throw HostedNVMeConformanceError.construction
  }
  try nvmeExpectCompletion(&driver, id: 22)
  let dataRoundTrip = nvmeBytesEqual(
    composition, firstPage: writePage, secondPage: readPage, byteCount: dataBytes)
    && composition.controller.mediumByte(nsid: 1, block: 7, byte: 0) == 17

  guard let zero = BlockRequest(
    id: 23, epoch: 1, lba: 7, blocks: 3, queue: 0, op: .zero,
    qos: .standard, payload: BlockPayload())
  else { throw HostedNVMeConformanceError.construction }
  try driver.submit(zero.record(), allows: { _, _, _ in true }, readVector: { _ in nil })
  guard machine.advanceCounter(by: 1_000) else {
    throw HostedNVMeConformanceError.construction
  }
  try nvmeExpectCompletion(&driver, id: 23)

  try nvmeSubmitData(
    &driver, window: composition.window, id: 24, lba: 0, op: .flush,
    vectorIOVA: writeIOVA, listIOVA: listIOVA)
  guard machine.advanceCounter(by: 1_000) else {
    throw HostedNVMeConformanceError.construction
  }
  try nvmeExpectCompletion(&driver, id: 24)

  let zeroed = composition.controller.mediumByte(nsid: 1, block: 7, byte: 0) == 0
    && composition.controller.mediumByte(nsid: 1, block: 9, byte: 4095) == 0
  try driver.shutdown(timeoutNs: 1_000_000)
  let teardown = composition.teardown()
  let zeroFlushAndTeardown = zeroed && teardown && composition.access.strayAccessCount == 0
  return (startup, dataRoundTrip, zeroFlushAndTeardown)
}

func makeHostedNVMeDriverCase() -> HostedCase {
  HostedCase(
    key: "hosted.devices.nvme-driver", suite: HostedSuiteName.devices,
    title: "production NVMe driver over hosted registers DMA and machine time"
  ) { context in
    do {
      let observed = try hostedNVMeDriverSequence(context.machine)
      let rows = [
        "nvme-driver\tproduction-startup-and-limits\t" + nvmeVerdict(observed.startup),
        "nvme-driver\twrite-read-through-iommu-medium\t" + nvmeVerdict(observed.dataRoundTrip),
        "nvme-driver\tzero-flush-shutdown-teardown\t" + nvmeVerdict(observed.zeroFlushAndTeardown),
      ]
      let holds = observed.startup && observed.dataRoundTrip && observed.zeroFlushAndTeardown
      let row = "device-behavior\tnvme-production-driver-hosted-machine\t" + nvmeVerdict(holds)
      return holds
        ? .passed(
          "the production NVMe driver completed storage operations on the hosted controller",
          rows: rows + [row])
        : .failed(
          "the hosted NVMe driver chain violated storage or teardown behavior",
          rows: rows + [row])
    } catch HostedNVMeConformanceError.completionMissing {
      return .failed("the hosted controller produced no completion for a submitted command")
    } catch HostedNVMeConformanceError.completionFailed {
      return .failed("the hosted controller completed a command with the wrong identity or status")
    } catch {
      return .notVerified("the hosted NVMe composition could not be constructed")
    }
  }
}
