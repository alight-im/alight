import lldb

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode_rle_unsafe")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    out = []
    hits = 0
    while process.GetState() == lldb.eStateStopped and hits < 6:
        thread = process.GetSelectedThread()
        frame = thread.GetFrameAtIndex(0)
        x0 = frame.FindRegister("x0").GetValueAsUnsigned()
        x1 = frame.FindRegister("x1").GetValueAsUnsigned()
        x2 = frame.FindRegister("x2").GetValueAsUnsigned()
        err = lldb.SBError()
        src = process.ReadMemory(x2, 28, err)
        thread.StepOut()
        dstmem = process.ReadMemory(x0, min(x1, 72), err)
        out.append(f"call{hits}: cap={x1} src={src.hex()}")
        out.append(f"  out: {dstmem.hex()}")
        hits += 1
        process.Continue()
    with open("/tmp/lzbtrace/trace_cur.txt", "w") as f:
        f.write("\n".join(out) + "\n")
    debugger.HandleCommand("quit")
