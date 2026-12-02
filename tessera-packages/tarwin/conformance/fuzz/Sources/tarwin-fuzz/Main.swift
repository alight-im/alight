import FuzzCore
import FuzzTargets

import Foundation

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-fuzz: \(message)\n".utf8))
  exit(2)
}

private let usage = """
  usage: tarwin-fuzz [--target NAME|all] [--seed N] [--iterations N] [--continuous]
                     [--replay HEX] [--health PATH] [--collection S] [--arch S]
                     [--build S] [--run S] [--list] [--benchmark]
  """

private func write(_ text: String, to path: String) {
  do {
    try text.write(toFile: path, atomically: true, encoding: .utf8)
  } catch {
    fail("cannot write \(path)")
  }
}

private func main() -> Int32 {
  var target = "all"
  var seed: UInt64 = 0x5441_5257_494e
  var iterations = 100_000
  var continuous = false
  var benchmark = false
  var replay: String?
  var health: String?
  var collection = "local"
  var arch = "host"
  var build = "unspecified"
  var run = "unspecified"
  var arguments = CommandLine.arguments.dropFirst().makeIterator()
  func value(_ flag: String) -> String {
    guard let next = arguments.next() else { fail("\(flag) needs a value\n\(usage)") }
    return next
  }
  while let flag = arguments.next() {
    switch flag {
    case "--target": target = value(flag)
    case "--seed":
      guard let parsed = UInt64(value(flag)) else { fail("--seed needs an unsigned integer") }
      seed = parsed
    case "--iterations":
      guard let parsed = Int(value(flag)), parsed >= 0 else {
        fail("--iterations needs a non-negative integer")
      }
      iterations = parsed
    case "--continuous": continuous = true
    case "--benchmark": benchmark = true
    case "--replay": replay = value(flag)
    case "--health": health = value(flag)
    case "--collection": collection = value(flag)
    case "--arch": arch = value(flag)
    case "--build": build = value(flag)
    case "--run": run = value(flag)
    case "--list":
      for driver in fuzzDrivers() { print("\(driver.name)\t\(driver.surface)") }
      return 0
    case "--help", "-h":
      print(usage)
      return 0
    default: fail("unknown argument \(flag)\n\(usage)")
    }
  }
  let drivers = fuzzDrivers()
  let selected = target == "all" ? drivers : drivers.filter { $0.name == target }
  guard !selected.isEmpty else { fail("unknown target \(target); see --list") }

  if let replay {
    guard selected.count == 1 else { fail("--replay needs one --target") }
    guard let bytes = fuzzBytes(hex: replay) else { fail("--replay needs hexadecimal bytes") }
    let evaluation = selected[0].replay(bytes)
    print("outcome\t\(evaluation.outcome)")
    print("failures\t\(evaluation.failures.isEmpty ? "none" : evaluation.failures.sorted().joined(separator: ","))")
    return evaluation.failures.isEmpty ? 0 : 1
  }

  if benchmark {
    // Executions per second at a short and a tenfold longer run. Equal rates
    // show that an execution costs the same however long the run has gone.
    for driver in selected {
      var rates: [Double] = []
      for scale in [1, 10] {
        let clock = ContinuousClock()
        var executions = 0
        let elapsed = clock.measure { executions = driver.run(seed, iterations * scale).executions }
        let seconds =
          Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        rates.append(Double(executions) / max(seconds, 1e-9))
      }
      print(
        "benchmark\t\(driver.name)\tshort=\(Int(rates[0]))/s\tlong=\(Int(rates[1]))/s\tratio=\(String(format: "%.2f", rates[1] / rates[0]))"
      )
    }
    return 0
  }

  var round: UInt64 = 0
  var healthy = true
  repeat {
    var captures = ""
    for driver in selected {
      // Each round reseeds, so a continuous run explores fresh mutation
      // sequences while its memory stays bounded by one session's corpus.
      let session = driver.run(seed &+ round &* 0x9e37_79b9_7f4a_7c15, iterations)
      healthy = healthy && session.healthy
      print(
        "\(driver.name)\tround=\(round)\texecutions=\(session.executions)\tedges=\(session.coverageEdges)\tcorpus=\(session.corpus.count)\tfailures=\(session.failures.isEmpty ? "none" : session.failures.joined(separator: ","))"
      )
      for input in session.counterexamples {
        print("counterexample\t\(driver.name)\t\(fuzzHex(input))")
      }
      captures += session.capture(
        collection: collection, arch: arch, build: build, run: run, active: continuous)
    }
    if let health { write(captures, to: health) }
    round &+= 1
  } while continuous && healthy
  return healthy ? 0 : 1
}

exit(main())
