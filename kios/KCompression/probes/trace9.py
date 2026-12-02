import lldb, sys

FILE_ENTRY = 0x191771f68
CAPTURE_PT = 0x191772704  # scalar row loop entry  # first ldr x12, [x19, w9] — table consumption start

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    thread = process.GetSelectedThread()
    slide = thread.GetFrameAtIndex(0).GetPC() - FILE_ENTRY
    bp.SetEnabled(False)
    bp2 = target.BreakpointCreateByAddress(CAPTURE_PT + slide)
    process.Continue()
    out = {}
    if process.GetState() == lldb.eStateStopped:
        frame = process.GetSelectedThread().GetFrameAtIndex(0)
        def rv(r): return frame.FindRegister(r).GetValueAsUnsigned()
        x19, x24, x22, x25 = rv("x19"), rv("x24"), rv("x22"), rv("x25")
        err = lldb.SBError()
        def rd(addr, n):
            e = lldb.SBError()
            m = process.ReadMemory(addr, n, e)
            return m.hex() if m and e.Success() else None
        out = {
            "x19": hex(x19), "x24": hex(x24), "x22": hex(x22), "x25": hex(x25),
            "table_at_x19": rd(x19, 64), "table_at_x24": rd(x24, 64),
            "pool_at_x25": rd(x25, 32), "stream_at_x22": rd(x22, 32),
        }
    with open("/tmp/lzbtrace/cap_cur.txt", "w") as f:
        f.writelines(f"{key} {value}\n" for key, value in out.items())
    debugger.HandleCommand("quit")
