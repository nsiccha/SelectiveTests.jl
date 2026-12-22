# CLI-subprocess server runner: spawn a server command, wait for readiness,
# run the body, then terminate the server. The shape a test uses when the
# server must NOT share the test process (event loop, JIT, precompile).

"""
    with_server_subprocess(f, cmd; ready, timeout=120, poll=0.25, dir=pwd(), env, out=stderr, err=stderr)

Spawn `cmd` as a subprocess, poll `ready()` until it returns `true`, run `f()`,
then terminate the server (SIGTERM, SIGKILL after 5 s grace) and return `f()`'s
value. `ready` exceptions count as not-ready. Errors — after killing the
server — when `ready` never holds within `timeout` seconds, or when the server
exits early (its exit code is in the message; 128 + n for signal n). `env`
(pairs) augments the child environment; `JULIA_LOAD_PATH` defaults to the
Pkg.test-safe `@:@stdlib` pin unless overridden there. Stdio is inherited by
default so a failed boot stays diagnosable.
"""
function with_server_subprocess(f::Function, cmd::Cmd;
        ready::Function,
        timeout::Real=120, poll::Real=0.25,
        dir::AbstractString=pwd(),
        env::Vector{Pair{String,String}}=Pair{String,String}[],
        out::IO=stderr, err::IO=stderr)
    proc = _start(cmd; dir=dir, env=env, out=out, err=err)
    try
        deadline = time() + timeout
        while !_is_ready(ready)
            process_running(proc) ||
                error("SelectiveTests: server exited before becoming ready (exit $(_exit_code(proc))): $cmd")
            time() < deadline ||
                error("SelectiveTests: server never became ready within $(timeout)s: $cmd")
            sleep(poll)
        end
        return f()
    finally
        _terminate(proc)
    end
end

function _is_ready(ready::Function)::Bool
    try
        return ready() === true
    catch err
        err isa InterruptException && rethrow()
        return false
    end
end
