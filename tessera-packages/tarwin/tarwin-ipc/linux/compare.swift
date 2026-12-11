// The verdict runner of the IPC round-trip gate (Tarwin sections 16.4 rule 4
// and 34.2). `run.sh` measures the Linux half of one capture directory and a
// Tarwin device run the other; this program reads both halves back and
// answers, for each of the three budgets, whether the Tarwin geometric mean
// of the ten trials is no greater than the Linux baseline's.
//
//   compare <capture directory>
//
// The directory layout is the one `run.sh` writes: `<dir>/ipc.pipe`,
// `<dir>/ipc.unix-socket` and `<dir>/ipc.futex`, each holding
// `<system>-<trial>.log` for system `tarwin` and `linux` and trials 1 to 10.
// Every capture is read back through the exact `RoundTripCaptureReading`
// parser and every series through the full-width `RoundTripSeriesGate`
// product comparison, so a truncated, edited, reordered or inconsistent
// capture is malformed evidence rather than a pass.
//
// One line per budget, in the budget order of section 34.2:
//
//   ipc.pipe	pass
//   ipc.unix-socket	fail
//   ipc.futex	no-evidence
//
// `pass` is the exact ordering answer of the gate; `fail` is a measured
// regression; `no-evidence` is any missing or malformed capture, a series
// the gate refuses, or a workload directory that does not exist. The exit
// status is 0 exactly when all three budgets pass, 2 for a usage mistake.
import Foundation

/// The bytes of one capture file, kept alive for the parse. Every byte the
/// parser reads is exactly a byte the file holds: no newline translation,
/// encoding or trimming.
private struct CaptureFile {
  var bytes: UnsafeRawBufferPointer

  init?(path: String) {
    guard let input = InputStream(fileAtPath: path) else { return nil }
    input.open()
    defer { input.close() }
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = input.read(&chunk, maxLength: chunk.count)
      if count < 0 { return nil }
      if count == 0 { break }
      data.append(contentsOf: chunk[0..<count])
    }
    guard !data.isEmpty else { return nil }
    let allocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: data.count, alignment: 1)
    let copied = data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress, raw.count == data.count else { return false }
      allocation.copyMemory(from: UnsafeRawBufferPointer(start: base, count: raw.count))
      return true
    }
    guard copied else {
      allocation.deallocate()
      return nil
    }
    bytes = UnsafeRawBufferPointer(allocation)
  }

  func release() {
    bytes.deallocate()
  }
}

/// One ten-trial series in trial order with its backing captures. Nil when
/// any capture is missing or malformed: partial evidence is no evidence.
/// Every measurement must carry the workload of the budget whose directory
/// it was found in, so a consistent series of one workload can never stand
/// for the trials of another.
private struct CaptureSeries {
  var measurements: [RoundTripCaptureMeasurement]
  var files: [CaptureFile]

  init?(directory: String, system: String, workload: RoundTripCaptureWorkload) {
    var measurements: [RoundTripCaptureMeasurement] = []
    var files: [CaptureFile] = []
    measurements.reserveCapacity(10)
    files.reserveCapacity(10)
    for trial in 1...10 {
      let path = "\(directory)/\(system)-\(trial).log"
      guard let file = CaptureFile(path: path) else {
        files.forEach { $0.release() }
        return nil
      }
      guard let measurement = RoundTripCaptureReading.read(file.bytes),
        measurement.workload == workload
      else {
        file.release()
        files.forEach { $0.release() }
        return nil
      }
      measurements.append(measurement)
      files.append(file)
    }
    self.measurements = measurements
    self.files = files
  }

  func release() {
    files.forEach { $0.release() }
  }
}

private func usage() -> Never {
  FileHandle.standardError.write(Data("usage: compare <capture directory>\n".utf8))
  exit(2)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else { usage() }
let root = arguments[1]

// The budgets and their order are section 34.2's: pipe, unix-socket, futex.
let budgets: [(key: String, workload: RoundTripCaptureWorkload)] = [
  ("ipc.pipe", .pipe),
  ("ipc.unix-socket", .unixSocket),
  ("ipc.futex", .futex),
]

var lines: [(key: String, outcome: String)] = []
for budget in budgets {
  let key = budget.key
  let directory = "\(root)/\(key)"
  let outcome: String
  let tarwin = CaptureSeries(directory: directory, system: "tarwin", workload: budget.workload)
  let linux = CaptureSeries(directory: directory, system: "linux", workload: budget.workload)
  defer {
    tarwin?.release()
    linux?.release()
  }
  if let tarwin, let linux {
    outcome = tarwin.measurements.withUnsafeBufferPointer { tarwinBuffer in
      linux.measurements.withUnsafeBufferPointer { linuxBuffer in
        switch RoundTripSeriesGate.compare(tarwin: tarwinBuffer, linux: linuxBuffer) {
        case .less, .equal: return "pass"
        case .greater: return "fail"
        case nil: return "no-evidence"
        }
      }
    }
  } else {
    outcome = "no-evidence"
  }
  lines.append((key, outcome))
}

var passed = true
for line in lines {
  print("\(line.key)\t\(line.outcome)")
  if line.outcome != "pass" { passed = false }
}
exit(passed ? 0 : 1)
