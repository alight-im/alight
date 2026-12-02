import lldb

FILE_ENTRY = 0x191771f68
LOOPSTEP = 0x1917721fc  # ldrh w11, [x26, x11] — the 10-bit loop read

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    thread = process.GetSelectedThread()
    slide = thread.GetFrameAtIndex(0).GetPC() - FILE_ENTRY
    bp.SetEnabled(False)
    bp2 = target.BreakpointCreateByAddress(LOOPSTEP + slide)
    process.Continue()
    out = []
    hits = 0
    first = True
    while process.GetState() == lldb.eStateStopped and hits < 12:
        frame = process.GetSelectedThread().GetFrameAtIndex(0)
        def rv(r): return frame.FindRegister(r).GetValueAsUnsigned()
        x26, x11, w9, w10 = rv("x26"), rv("x11"), rv("w9"), rv("w10")
        if first:
            err = lldb.SBError()
            mem = process.ReadMemory(x26, 24, err)
            # also what x26 points into — compare with stream
            out.append(f"x26={x26:x} mem@x26={mem.hex() if mem else '?'}")
            first = False
        out.append(f"hit{hits}: x11(byteoff)={x11} w9={w9} w10(bitpos)={w10}")
        hits += 1
        process.Continue()
    text = "\n".join(out)
    print(text)
    with open("/tmp/lzbtrace/traceB_out.txt", "w") as f:
        f.write(text + "\n")
    debugger.HandleCommand("quit")
