import Foundation
import TarwinRecoveryInspect

// tarwin-recovery-inspect: validate and render the small canonical artifacts
// a recovery export carries. Panic records and kernel dumps have their own
// format-owner inspection tools; this tool covers the recovery operation log,
// slot-state evidence and the TCG measurement log. Exit 0 means the artifact
// validated whole and was rendered; exit 1 means it is not exact evidence.

let usage = """
  usage: tarwin-recovery-inspect <artifact> <file>

  artifacts:
    recovery-log      the recovery kernel's bounded operation audit
    slot-state        protected slot and boot-set state evidence
    measurement-log   the TCG crypto-agile measurement log
  """

func fail(_ text: String, _ status: Int32) -> Never {
  FileHandle.standardError.write(Data(("tarwin-recovery-inspect: " + text + "\n").utf8))
  exit(status)
}

guard CommandLine.arguments.count == 3 else {
  FileHandle.standardError.write(Data((usage + "\n").utf8))
  exit(2)
}
let artifact = CommandLine.arguments[1]
guard ["recovery-log", "slot-state", "measurement-log"].contains(artifact) else {
  FileHandle.standardError.write(Data((usage + "\n").utf8))
  exit(2)
}
let path = CommandLine.arguments[2]
let data: Data
do {
  data = try Data(contentsOf: URL(fileURLWithPath: path))
} catch {
  fail("cannot read \(path): \(error.localizedDescription)", 2)
}
guard !data.isEmpty else { fail("the input is empty", 2) }

let rendered = data.withUnsafeBytes { bytes -> String? in
  switch artifact {
  case "recovery-log": return renderRecoveryLogArtifact(bytes)
  case "slot-state": return renderSlotStateArtifact(bytes)
  default: return renderMeasurementLogArtifact(bytes)
  }
}
guard let rendered else { fail("not exact \(artifact) evidence", 1) }
print(rendered, terminator: "")
