// Parity corpus for the AML interpreter. Every method named T### takes no
// arguments; regenerate.py compiles this file with iasl, evaluates each one
// with ACPICA's acpiexec and records what it returned.
DefinitionBlock ("", "DSDT", 2, "TESSRA", "PARITY", 1)
{
  Name (INT0, 0x1122334455667788)
  Name (STR0, "hello")
  Name (BUF0, Buffer (4) {1, 2, 3, 4})
  Name (PKG0, Package (4) {1, "two", Buffer (2) {3, 4}, Package () {5, 6}})
  Name (CNT0, 0)
  Name (ZER0, 0)
  Method (PK2, 2) { Local0 = Package (2) {} Local0 [0] = Arg0 Local0 [1] = Arg1 Return (Local0) }
  Method (PK3, 3) { Local0 = Package (3) {} Local0 [0] = Arg0 Local0 [1] = Arg1 Local0 [2] = Arg2 Return (Local0) }

  // Integer arithmetic
  Method (T000) { Return (Add (1, 2)) }
  Method (T001) { Return (Subtract (1, 2)) }
  Method (T002) { Return (Multiply (0xFFFFFFFFFFFFFFFF, 3)) }
  Method (T003) { Divide (100, 7, Local0, Local1) Return (PK2 (Local0, Local1)) }
  Method (T004) { Return (Mod (100, 7)) }
  Method (T005) { Return (ShiftLeft (1, 63)) }
  Method (T006) { Return (ShiftLeft (1, 64)) }
  Method (T007) { Return (ShiftRight (0x8000000000000000, 63)) }
  Method (T008) { Return (ShiftRight (0x8000000000000000, 200)) }
  Method (T009) { Return (And (0xF0F0, 0xFF00)) }
  Method (T010) { Return (Nand (0xF0F0, 0xFF00)) }
  Method (T011) { Return (Or (0xF0F0, 0xFF00)) }
  Method (T012) { Return (Nor (0xF0F0, 0xFF00)) }
  Method (T013) { Return (Xor (0xF0F0, 0xFF00)) }
  Method (T014) { Return (Not (0)) }
  Method (T015) { Return (FindSetLeftBit (0x8000000000000000)) }
  Method (T016) { Return (FindSetRightBit (0x8000000000000000)) }
  Method (T017) { Return (FindSetLeftBit (0)) }
  Method (T018) { Local0 = 5 Local0++ Local0++ Local0-- Return (Local0) }
  Method (T019) { Local0 = 0 Local0-- Return (Local0) }
  Method (T020) { Return (FromBCD (0x1234)) }
  Method (T021) { Return (ToBCD (1234)) }
  Method (T022) { Local2 = 0 Divide (1, Local2, Local0, Local1) Return (Local1) }
  Method (T023) { Local0 = 0 Return (Mod (1, Local0)) }
  Method (T024) { Add (5, 6, Local0) Return (Local0) }
  Method (T025) { Return (Add ("12", 1)) }
  Method (T026) { Return (Add (Buffer () {1, 2, 3}, 1)) }
  Method (T027) { Return (Add ("0x1F", 1)) }
  Method (T028) { Return (Add ("zz", 1)) }
  Method (T029) { Return (Add (" 20", 1)) }

  // Logic
  Method (T030) { Return (LAnd (1, 2)) }
  Method (T031) { Return (LAnd (1, 0)) }
  Method (T032) { Return (LOr (0, 0)) }
  Method (T033) { Return (LOr (0, 7)) }
  Method (T034) { Return (LNot (0)) }
  Method (T035) { Return (LNot (9)) }
  Method (T036) { Return (LEqual (5, 5)) }
  Method (T037) { Return (LGreater (5, 6)) }
  Method (T038) { Return (LLess (5, 6)) }
  Method (T039) { Return (LNotEqual (5, 6)) }
  Method (T040) { Return (LGreaterEqual (6, 6)) }
  Method (T041) { Return (LLessEqual (7, 6)) }
  Method (T042) { Return (LEqual ("abc", "abc")) }
  Method (T043) { Return (LLess ("abc", "abd")) }
  Method (T044) { Return (LLess ("abc", "abcd")) }
  Method (T045) { Return (LGreater ("b", "abcd")) }
  Method (T046) { Return (LEqual (Buffer () {1, 2}, Buffer () {1, 2})) }
  Method (T047) { Return (LGreater (Buffer () {1, 3}, Buffer () {1, 2, 3})) }
  Method (T048) { Return (LEqual (0x12, "12")) }
  Method (T049) { Return (LEqual ("12", 0x12)) }
  Method (T050) { Return (LEqual (Buffer () {0x12, 0, 0, 0, 0, 0, 0, 0}, 0x12)) }
  Method (T051) { Return (LEqual (0x0201, Buffer () {1, 2})) }
  Method (T052) { Return (LEqual ("AB", Buffer () {0x41, 0x42})) }

  Method (T053) { Return (LEqual ("0x41 0x42", Buffer () {0x41, 0x42})) }
  Method (T054) { Return (LEqual ("41 42", Buffer () {0x41, 0x42})) }
  Method (T055) { Return (LEqual (Buffer () {0x61, 0x62, 0}, "ab")) }
  Method (T056) { Return (LEqual (Buffer () {0x61, 0x62}, "ab")) }

  // Conversions
  Method (T060) { Return (ToInteger ("123")) }
  Method (T061) { Return (ToInteger ("0x123")) }
  Method (T062) { Return (ToInteger (Buffer () {1, 2, 3, 4, 5, 6, 7, 8, 9})) }
  Method (T063) { Return (ToBuffer (0x0102030405060708)) }
  Method (T064) { Return (ToBuffer ("abc")) }
  Method (T065) { Return (ToBuffer ("")) }
  Method (T066) { Return (ToHexString (0x1234)) }
  Method (T067) { Return (ToHexString (Buffer () {1, 0xAB, 3})) }
  Method (T068) { Return (ToDecimalString (1234)) }
  Method (T069) { Return (ToDecimalString (Buffer () {1, 200, 30})) }
  Method (T070) { Return (ToString (Buffer () {0x41, 0x42, 0x43, 0, 0x44})) }
  Method (T071) { Return (ToString (Buffer () {0x41, 0x42, 0x43, 0x44}, 2)) }
  Method (T072) { Return (ToHexString ("already")) }
  Method (T073) { Return (ToDecimalString (0)) }
  Method (T074) { Return (ToInteger (77)) }
  Method (T075) { Return (ToHexString (0)) }
  Method (T076) { Return (ToInteger ("  42")) }
  Method (T077) { Return (ToInteger ("12ab")) }

  // Concatenate and Mid
  Method (T080) { Return (Concatenate ("ab", "cd")) }
  Method (T081) { Return (Concatenate ("ab", 0x1A)) }
  Method (T082) { Return (Concatenate (0x1A, "12")) }
  Method (T083) { Return (Concatenate (1, 2)) }
  Method (T084) { Return (Concatenate (Buffer () {1, 2}, Buffer () {3})) }
  Method (T085) { Return (Concatenate (Buffer () {1, 2}, "ab")) }
  Method (T086) { Return (Concatenate (Buffer () {1, 2}, 0x0A0B)) }
  Method (T087) { Return (Concatenate ("ab", Buffer () {1, 0xFE})) }
  Method (T088) { Return (Mid ("abcdef", 2, 3)) }
  Method (T089) { Return (Mid ("abcdef", 4, 10)) }
  Method (T090) { Return (Mid ("abcdef", 9, 1)) }
  Method (T091) { Return (Mid (Buffer () {1, 2, 3, 4, 5}, 1, 2)) }
  Method (T092) { Return (Concatenate (1, Buffer () {9})) }

  // Buffers, packages, Index, SizeOf
  Method (T100) { Return (Buffer (8) {1, 2}) }
  Method (T101) { Return (Buffer (2) {1, 2, 3, 4}) }
  Method (T102) { Return (Buffer () {"abc"}) }
  Method (T103) { Local0 = 3 Return (Buffer (Local0) {}) }
  Method (T104) { Return (SizeOf (STR0)) }
  Method (T105) { Return (SizeOf (BUF0)) }
  Method (T106) { Return (SizeOf (PKG0)) }
  Method (T107) { Local0 = "four" Return (SizeOf (Local0)) }
  Method (T108) { Return (DerefOf (Index (PKG0, 1))) }
  Method (T109) { Return (DerefOf (Index (BUF0, 2))) }
  Method (T110) { Return (DerefOf (Index (STR0, 1))) }
  Method (T111) { Return (DerefOf (Index (DerefOf (Index (PKG0, 3)), 1))) }
  Method (T112) { Local0 = Buffer () {1, 2, 3} Local0 [1] = 0xAA Return (Local0) }
  Method (T113) { Local0 = Package () {1, 2, 3} Local0 [1] = "x" Return (Local0) }
  Method (T114) { Local0 = "abc" Local0 [0] = 0x7A Return (Local0) }
  Method (T115) { Return (DerefOf (Index (BUF0, 4))) }
  Method (T116) { Return (DerefOf (Index (PKG0, 4))) }
  Method (T117) { Local0 = 2 Return (Package (Local0) {7}) }
  Method (T118) { Return (Package (3) {1}) }
  Method (T119) { Local0 = Package (2) {} Return (ObjectType (Local0 [0])) }
  Method (T120) { Local0 = Index (PKG0, 0) Return (DerefOf (Local0)) }
  Method (T121) { Local0 = Package () {INT0, STR0} Return (DerefOf (Local0 [0])) }
  Method (T122) { Local0 = Package () {INT0, STR0} Return (ObjectType (Local0 [1])) }
  Method (T123) { Index (PKG0, 2, Local0) Return (DerefOf (Local0)) }
  Method (T124) { Return (Package () {INT0, STR0, BUF0}) }

  Method (T126) { Local0 = Index (PKG0, 0) Return (Add (Local0, 1)) }
  Method (T127) { Local0 = Index (PKG0, 1) Return (SizeOf (Local0)) }
  Method (T128) { Local0 = Index (PKG0, 3) Return (ObjectType (Local0)) }

  // Store semantics
  Name (NI00, 0)
  Name (NS00, "initial")
  Name (NB00, Buffer (4) {})
  Name (NP00, Package () {1})
  Method (T130) { NI00 = "1F" Return (NI00) }
  Method (T131) { NI00 = Buffer () {1, 2, 3} Return (NI00) }
  Method (T132) { NS00 = 0x1234 Return (NS00) }
  Method (T133) { NS00 = Buffer () {1, 2} Return (NS00) }
  Method (T134) { NB00 = 0x0102030405060708 Return (NB00) }
  Method (T135) { NB00 = "ab" Return (NB00) }
  Method (T136) { NB00 = Buffer () {9} Return (NB00) }
  Method (T137) { NB00 = "abcdefgh" Return (NB00) }
  Method (T138) { CopyObject ("replaced", NI00) Return (NI00) }
  Method (T139) { NP00 = Package () {7, 8} Return (NP00) }
  Method (T140) { Local0 = BUF0 Local0 [0] = 0x55 Return (BUF0) }
  Method (T141) { Local0 = PKG0 Local0 [0] = 0x55 Return (DerefOf (PKG0 [0])) }
  Method (T142) { Local0 = "s" Local1 = Local0 Local1 [0] = 0x74 Return (Local0) }
  Method (T143) { Local0 = RefOf (NI00) Local0 = 5 Return (ObjectType (Local0)) }
  Method (T144) { NI00 = 3 Local0 = RefOf (NI00) Return (DerefOf (Local0)) }
  Method (T145) { If (ZER0) { Local3 = 1 } Return (Local3) }
  Method (T146) { If (ZER0) { Local3 = 1 } Local0 = Local3 Return (1) }
  Method (T147) { Store (Add (1, 1), Local0) Return (Store (Local0, Local1)) }
  Method (T148) { NS00 = "x" Return (SizeOf (NS00)) }

  Method (T149) { NI00 = 1 Local0 = RefOf (NI00) Local0 = 5 Return (NI00) }

  // References and arguments
  Method (SET5, 1) { Arg0 = 5 }
  Method (T150) { Local0 = 1 SET5 (Local0) Return (Local0) }
  Method (T151) { Local0 = 1 SET5 (RefOf (Local0)) Return (Local0) }
  Method (T152) { NI00 = 1 SET5 (RefOf (NI00)) Return (NI00) }
  Method (SETE, 1) { Arg0 [0] = 0x77 }
  Method (T153) { Local0 = Buffer () {1, 2} SETE (Local0) Return (Local0) }
  Method (T154) { Local0 = Package () {1, 2} SETE (Local0) Return (Local0) }
  Method (DREF, 1) { Return (DerefOf (Arg0)) }
  Method (T155) { Local0 = "via ref" Return (DREF (RefOf (Local0))) }
  Method (T156) { Return (CondRefOf (NI00, Local0)) }
  Method (T157) { Return (CondRefOf (\NOPE, Local0)) }
  Method (T158) { If (CondRefOf (STR0, Local0)) { Return (DerefOf (Local0)) } Return (0) }
  Method (ADD3, 3) { Return (Arg0 + Arg1 + Arg2) }
  Method (T159) { Return (ADD3 (1, ADD3 (2, 3, 4), 5)) }
  Method (INCR, 1) { Arg0++ }
  Method (T160) { Local0 = 9 INCR (RefOf (Local0)) Return (Local0) }
  Method (T161) { Local0 = RefOf (STR0) Return (SizeOf (Local0)) }
  Method (T162) { Local0 = Package () {1, 2} Local1 = RefOf (Local0) Return (DerefOf (DerefOf (Local1) [1])) }
  Method (ARGS, 7) { Return (PK3 (PK3 (Arg0, Arg1, Arg2), PK3 (Arg3, Arg4, Arg5), Arg6)) }
  Method (T163) { Return (ARGS (1, "2", 3, Buffer () {4}, 5, 6, 7)) }

  // ObjectType
  Device (DEV0) { Name (_HID, "TEST0001") }
  Mutex (MTX0, 0)
  Event (EVT0)
  OperationRegion (REG0, SystemMemory, 0x1000, 0x100)
  Field (REG0, ByteAcc, NoLock, Preserve) { FLD0, 8, FLD1, 16, , 4, FLD2, 3, FLD3, 70 }
  CreateWordField (BUF0, 1, BFW0)
  PowerResource (PWR0, 0, 0) {}
  ThermalZone (THM0) {}
  Processor (CPU0, 0, 0, 0) {}
  Method (T170) { Return (ObjectType (INT0)) }
  Method (T171) { Return (ObjectType (STR0)) }
  Method (T172) { Return (ObjectType (BUF0)) }
  Method (T173) { Return (ObjectType (PKG0)) }
  Method (T174) { Return (ObjectType (DEV0)) }
  Method (T175) { Return (ObjectType (MTX0)) }
  Method (T176) { Return (ObjectType (EVT0)) }
  Method (T177) { Return (ObjectType (REG0)) }
  Method (T178) { Return (ObjectType (FLD0)) }
  Method (T179) { Return (ObjectType (BFW0)) }
  Method (T180) { Return (ObjectType (T170)) }
  Method (T181) { Return (ObjectType (PWR0)) }
  Method (T182) { Return (ObjectType (THM0)) }
  Method (T183) { Return (ObjectType (CPU0)) }
  Method (T184) { Return (ObjectType (Local0)) }
  Method (T185) { Local0 = 1 Return (ObjectType (Local0)) }
  Method (T186) { Local0 = RefOf (DEV0) Return (ObjectType (Local0)) }
  Method (T187) { Return (ObjectType (PKG0 [2])) }
  Method (T188) { Return (ObjectType (BUF0 [0])) }
  Method (T189) { Return (ObjectType (\_SB)) }

  // Control flow
  Method (T200) { Local0 = 0 Local1 = 0 While (Local0 < 10) { Local0++ If (Local0 == 3) { Continue } If (Local0 == 8) { Break } Local1 += Local0 } Return (Local1) }
  Method (T201) { If (0) { Return (1) } ElseIf (0) { Return (2) } Else { Return (3) } }
  Method (T202) { If (1) { If (0) { Return (1) } Else { Return (4) } } Return (5) }
  Method (FACT, 1) { If (Arg0 <= 1) { Return (1) } Return (Arg0 * FACT (Arg0 - 1)) }
  Method (T203) { Return (FACT (10)) }
  Method (T204) { Local0 = 0 Local1 = 0 While (Local0 < 4) { Local2 = 0 While (Local2 < 4) { Local2++ If (Local2 == 2) { Break } Local1++ } Local0++ } Return (Local1) }
  Method (T205) { Switch (3) { Case (1) { Return ("one") } Case (Package () {2, 3}) { Return ("two or three") } Default { Return ("other") } } Return ("none") }
  Method (T206) { Switch ("b") { Case ("a") { Return (1) } Case ("b") { Return (2) } } Return (0) }
  Method (T207) { Noop Return (Zero) }
  Method (T208) { Return (Ones) }
  Method (T209) { Return (One) }
  Method (NORT) { Local0 = 1 }
  Method (T210) { Local0 = 7 NORT () Return (Local0) }
  Method (T211) { While (1) { Return (6) } }
  Method (T212) { Local0 = 0 While (Local0 < 1000) { Local0++ } Return (Local0) }

  // Match
  Name (MPKG, Package () {10, 20, 30, 40, "50", Buffer () {60}})
  Method (T220) { Return (Match (MPKG, MEQ, 30, MTR, 0, 0)) }
  Method (T221) { Return (Match (MPKG, MGT, 15, MLT, 35, 0)) }
  Method (T222) { Return (Match (MPKG, MEQ, 99, MTR, 0, 0)) }
  Method (T223) { Return (Match (MPKG, MGE, 30, MTR, 0, 3)) }
  Method (T224) { Return (Match (MPKG, MLE, 10, MTR, 0, 0)) }
  Method (T225) { Return (Match (MPKG, MEQ, 0x50, MTR, 0, 0)) }
  Method (T226) { Return (Match (MPKG, MEQ, 60, MTR, 0, 0)) }
  Method (T227) { Return (Match (MPKG, MLT, 30, MGT, 10, 0)) }

  // Named objects created by methods, scopes, aliases
  Method (T230) { Name (TMP0, 5) TMP0 += 1 Return (TMP0) }
  Method (T231) { Name (TMP0, 9) Return (T230 () + TMP0) }
  Scope (\_SB) { Name (SBN0, "in _SB") Device (DEV1) { Name (_ADR, 0x20000) Method (GETP) { Return (^^SBN0) } Method (UPW0) { Return (INT0) } } }
  Method (T232) { Return (\_SB.SBN0) }
  Method (T233) { Return (\_SB.DEV1.GETP ()) }
  Method (T234) { Return (\_SB.DEV1.UPW0 ()) }
  Alias (INT0, ALI0)
  Alias (\_SB.DEV1.GETP, ALI1)
  Method (T235) { Return (ALI0) }
  Method (T236) { Return (ALI1 ()) }
  Method (T237) { ALI0 = 0x42 Return (INT0) }
  Method (T238) { Return (\_SB.DEV1._ADR) }
  Method (T239) { Name (TMP1, Buffer (4) {}) CreateDWordField (TMP1, 0, DW00) DW00 = 0xDEADBEEF Return (TMP1) }
  Method (T241) { Name (INT0, 3) Return (INT0) }
  Method (MKNM) { Name (\GLB0, 1) }
  Method (T242) { MKNM () Return (CondRefOf (\GLB0)) }

  // Buffer fields
  Method (T250) { Local0 = Buffer (16) {} CreateByteField (Local0, 0, BY00) CreateWordField (Local0, 1, WD00) CreateDWordField (Local0, 3, DW00) CreateQWordField (Local0, 7, QW00) CreateBitField (Local0, 121, BT00) BY00 = 0x11 WD00 = 0x2233 DW00 = 0x44556677 QW00 = 0x8899AABBCCDDEEFF BT00 = 1 Return (Local0) }
  Method (T251) { Local0 = Buffer (4) {0xFF, 0xFF, 0xFF, 0xFF} CreateField (Local0, 5, 11, FL00) FL00 = 0 Return (Local0) }
  Method (T252) { Local0 = Buffer (4) {0x12, 0x34, 0x56, 0x78} CreateField (Local0, 4, 12, FL00) Return (FL00) }
  Method (T253) { Local0 = Buffer (16) {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16} CreateField (Local0, 8, 72, FL00) Return (FL00) }
  Method (T254) { Local0 = Buffer (16) {} CreateField (Local0, 8, 72, FL00) FL00 = Buffer () {1, 2, 3} Return (Local0) }
  Method (T255) { Local0 = Buffer (2) {} CreateWordField (Local0, 1, WD00) Return (1) }
  Method (T256) { Local0 = Buffer (4) {} CreateField (Local0, 0, 20, FL00) FL00 = 0xFFFFFFFFFF Return (Local0) }
  Method (T257) { Return (BFW0) }
  Method (T258) { Local0 = Buffer (4) {} CreateDWordField (Local0, 0, DW00) DW00 = "12" Return (Local0) }
  Method (T259) { Local0 = Buffer (9) {} CreateField (Local0, 0, 72, FL00) FL00 = 0x1122334455667788 Return (Local0) }

  // Operation regions and fields over zero-initialized SystemMemory
  OperationRegion (REG1, SystemMemory, 0x2000, 0x40)
  Field (REG1, ByteAcc, NoLock, Preserve) { F1A0, 8, F1A1, 4, F1A2, 4, F1A3, 16, F1A4, 32, F1A5, 64, F1A6, 72 }
  Field (REG1, DWordAcc, NoLock, WriteAsOnes) { Offset (0x20), F1B0, 5, F1B1, 3 }
  Field (REG1, WordAcc, NoLock, WriteAsZeros) { Offset (0x24), F1C0, 5, F1C1, 3 }
  Field (REG1, DWordAcc, NoLock, Preserve) { Offset (0x20), F1D0, 32, F1D1, 32 }
  Field (REG1, AnyAcc, NoLock, Preserve) { Offset (0x28), F1E0, 3, F1E1, 13, F1E2, 33 }
  Method (T270) { F1A0 = 0x1FF Return (F1A0) }
  Method (T271) { F1A1 = 0xA F1A2 = 0x5 Return (PK2 (F1A1, F1A2)) }
  Method (T272) { F1A3 = 0xBEEF F1A4 = 0x12345678 F1A5 = 0x1122334455667788 Return (PK3 (F1A3, F1A4, F1A5)) }
  Method (T273) { F1A6 = Buffer () {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11} Return (F1A6) }
  Method (T274) { F1D0 = 0 F1B1 = 2 Return (F1D0) }
  Method (T275) { F1D1 = 0xFFFFFFFF F1C1 = 2 Return (F1D1) }
  Method (T276) { F1D0 = 0xFFFFFFFF F1B0 = 0 Return (F1D0) }
  Method (T277) { F1E0 = 7 F1E1 = 0 F1E2 = 0x1FFFFFFFF Return (PK3 (F1E0, F1E1, F1E2)) }
  Method (T278) { F1E1 = 0x1ABC Return (PK3 (F1E0, F1E1, F1E2)) }
  Method (T279) { F1A4 = "12345678" Return (F1A4) }
  Method (T280) { F1A4 = Buffer () {0xAA} Return (F1A4) }
  Method (T281) { F1A3 = 0x10 F1A3 += 5 Return (F1A3) }
  Method (T282) { Return (ObjectType (F1A6)) }
  Method (T283) { Return (ObjectType (F1A5)) }

  // IndexField and BankField over the same region
  OperationRegion (REG2, SystemMemory, 0x3000, 0x10)
  Field (REG2, ByteAcc, NoLock, Preserve) { IDX0, 8, DAT0, 8, BNK0, 8 }
  IndexField (IDX0, DAT0, ByteAcc, NoLock, Preserve) { IF00, 8, IF01, 16, Offset (0x10), IF02, 4, IF03, 4 }
  Method (T290) { IF00 = 0x5A Return (PK2 (IDX0, DAT0)) }
  Method (T291) { IF01 = 0x1234 Return (PK2 (IDX0, DAT0)) }
  Method (T292) { IF03 = 0xF Return (PK2 (IDX0, DAT0)) }
  Method (T293) { DAT0 = 0x77 Return (PK2 (IF00, IDX0)) }
  OperationRegion (REG3, SystemMemory, 0x3100, 0x10)
  BankField (REG3, BNK0, 3, ByteAcc, NoLock, Preserve) { BF00, 8, BF01, 8 }
  Method (T294) { BNK0 = 0 BF01 = 0x99 Return (PK2 (BNK0, BF01)) }

  // Mutexes, events, miscellany
  Method (T300) { Local0 = Acquire (MTX0, 0xFFFF) Release (MTX0) Return (Local0) }
  Method (T301) { Signal (EVT0) Return (Wait (EVT0, 0xFFFF)) }
  Method (T302) { Return (Wait (EVT0, 1)) }
  Method (T303) { Signal (EVT0) Signal (EVT0) Reset (EVT0) Return (Wait (EVT0, 0)) }
  Method (T304) { Release (MTX0) Return (1) }
  Method (SERL, 0, Serialized) { Return (11) }
  Method (T305) { Return (SERL ()) }
  Method (T306) { Stall (10) Sleep (1) Return (1) }
  Method (T307) { Return (ObjectType (Debug)) }
  Method (T308) { Debug = "to the debug object" Return (1) }
  Method (T309) { Return (_OSI ("Windows 2015")) }
  Method (T310) { Return (_OSI ("No Such Interface")) }
  Method (T311) { Fatal (1, 2, 3) Return (1) }
  Method (T312) { Notify (DEV0, 0x80) Return (1) }

  // Resource templates
  Name (RES0, ResourceTemplate () { Memory32Fixed (ReadWrite, 0xFED00000, 0x1000) })
  Name (RES1, ResourceTemplate () { IRQNoFlags () {4} IO (Decode16, 0x3F8, 0x3F8, 1, 8) })
  Method (T320) { Return (ConcatenateResTemplate (RES0, RES1)) }
  Method (T321) { Return (ConcatenateResTemplate (RES0, Buffer () {0x79, 0})) }
  Method (T322) { CreateDWordField (RES0, 4, BASE) BASE = 0xFED10000 Return (RES0) }

  // Type errors
  Method (ADD1, 1) { Return (Arg0 + 1) }
  Method (T330) { Return (ADD1 (PKG0)) }
  Method (T331) { Local0 = 5 Return (DerefOf (Local0)) }
  Method (T332) { Return (SizeOf (INT0)) }
  Method (T333) { Return (Index (INT0, 0)) }
  Method (T334) { Return (Mid (5, 0, 1)) }
  Method (T335) { Return (ToString (5)) }
  Method (T336) { If (ZER0) { Local0 = 1 } Return (Add (Local0, 1)) }
  Method (T337) { Return (ToInteger ("")) }
  Method (T338) { Return (Add ("", 1)) }
  Method (T339) { Return (Add (Buffer (0) {}, 1)) }
  Method (T340) { Return (Concatenate (PKG0, 1)) }
}
