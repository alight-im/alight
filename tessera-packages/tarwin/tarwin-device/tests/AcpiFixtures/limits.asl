// Firmware that misbehaves: the interpreter must stop it and stay usable.
// Nothing here is evaluated by acpiexec.
DefinitionBlock ("", "DSDT", 2, "TESSRA", "LIMITS", 1)
{
  Name (KEEP, 0)
  Method (LOOP) { While (1) { KEEP++ } }
  Method (RECU) { Return (RECU ()) }
  Method (LEAK) { Name (TMPX, 1) Device (TMPD) { Name (_ADR, 0) } LOOP () }
  Method (HUGE) { Local0 = 0x40000000 Return (Buffer (Local0) {}) }
  Method (GROW) { Local0 = "0123456789abcdef" While (1) { Local0 = Concatenate (Local0, Local0) } }
  Method (FINE) { Return (KEEP) }
  Method (DEAD) { Fatal (1, 2, 3) Return (7) }
  Method (WAIF) { Event (EVT0) Return (Wait (EVT0, 0xFFFF)) }
  OperationRegion (MEM0, SystemMemory, 0x5000, 0x10)
  Field (MEM0, ByteAcc, NoLock, Preserve) { BYT0, 8 }
  Method (RDM0) { Return (BYT0) }
  Method (WRM0) { BYT0 = 1 Return (1) }
  OperationRegion (SMB0, SMBus, 0, 0x100)
  Field (SMB0, BufferAcc, NoLock, Preserve) { AccessAs (BufferAcc, AttribByte), SMBB, 8 }
  Method (RDSM) { Return (SMBB) }
}
