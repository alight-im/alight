// A small kernel that executes x64 page-attribute-table publication on one
// real CPU. The probe uses the architecture package's live CPUID evidence
// reader and production validate-write-readback operation rather than a
// private PAT model. It requires exact Tarwin memory-type publication and
// proves that a second publication observes the already exact machine image
// rather than rewriting live processor state.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_absent") func reportAbsent()
func absent() -> Never {
  reportAbsent()
  while true {}
}

/// No probe step starts a thread, requests thread work or expects an
/// exception; the linked kernel entry points must never be reached in this
/// one-CPU measurement.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) { fail(0x2e) }

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

@_cdecl("probe_main")
func main() -> UInt64 {
  guard let evidence = x64ReadPageAttributeEvidence(), evidence.present else { absent() }
  var registers = X64LocalPageAttributeRegisters()

  let publication = x64PublishPageAttributeTable(evidence: evidence, registers: &registers)
  guard publication.exact else { absent() }

  // The exact image is behavioral memory-type evidence for every Tarwin
  // object cache policy, not merely a successful MSR write.
  guard x64PageAttributeImage(x64CachePat, supplies: .writeBack),
    x64PageAttributeImage(x64CachePat, supplies: .writeCombining),
    x64PageAttributeImage(x64CachePat, supplies: .uncached),
    x64PageAttributeImage(x64CachePat, supplies: .device)
  else { return 0x01 }

  // Publication is idempotent only when the live CPU readback already supplies
  // the complete image. Repeating it must not issue a redundant machine write.
  guard x64PublishPageAttributeTable(evidence: evidence, registers: &registers) == .alreadyExact
  else { return 0x02 }
  return 0
}
