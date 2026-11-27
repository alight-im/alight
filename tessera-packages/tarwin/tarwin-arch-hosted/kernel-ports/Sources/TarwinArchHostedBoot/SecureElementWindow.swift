import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md section 5.2's other root of trust: tarwin-boot's secure-element
// mailbox drives the hosted DICE part through its real register window and
// timing, so measured boot, counters and sealed storage test the same driver
// they use on a SoC.
extension HostedSecureElementMailbox: @retroactive SecureElementRegisters {}
