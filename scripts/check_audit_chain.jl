#!/usr/bin/env julia

include("../adaptive-kernel/src/Persistence/Persistence.jl")
using .Persistence

ok, count = Persistence.verify_event_chain()
if ok
    println("audit_chain: OK ($count entries verified)")
    exit(0)
end

println("audit_chain: FAILED (verified=$count)")
exit(1)
