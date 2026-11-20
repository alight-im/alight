import lldb

FILE_ENTRY = 0x191771f68
ROWSTEP = 0x191772720  # ldrb w12, [x19, w9] — per-row start in scalar loop

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    thread = process.GetSelectedThread()
    slide = thread.GetFrameAtIndex(0).GetPC() - FILE_ENTRY
    bp.SetEnabled(False)
    bp2 = target.BreakpointCreateByAddress(ROWSTEP + slide)
    process.Continue()
    out = []
    hits = 0
    while process.GetState() == lldb.eStateStopped and hits < 10:
        frame = process.GetSelectedThread().GetFrameAtIndex(0)
        def rv(r): return frame.FindRegister(r).GetValueAsUnsigned()
        w9, x25, w27, x10 = rv("w9"), rv("x25"), rv("w27"), rv("x10")
        err = lldb.SBError()
        maskbyte = process.ReadMemory(rv("x24") + w9, 1, err)
        out.append(f"row w9={w9} outpos w27={w27} poolcur x25={x25:x} mask={maskbyte.hex() if maskbyte else '?'} distcur x10={x10:x}")
        hits += 1
        process.Continue()
    text = "\n".join(out)
    print(text)
    with open("/tmp/lzbtrace/traceA_out.txt", "w") as f:
        f.write(text + "\n")
    debugger.HandleCommand("quit")
