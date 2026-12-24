# Child processes: one environment, one way to stop, one exit code.

# The child gets the caller's environment (depot, PATH, service variables).
# Under Pkg.test an inherited JULIA_LOAD_PATH can hide even the stdlibs, so pin
# the active project plus the stdlibs. `env` wins over both.
function _start(cmd::Cmd; dir::AbstractString,
                env::Vector{Pair{String,String}}=Pair{String,String}[],
                out::IO=devnull, err::IO=devnull)::Base.Process
    load_path = join(("@", "@stdlib"), Sys.iswindows() ? ';' : ':')
    child = addenv(cmd, "JULIA_LOAD_PATH" => load_path, env...)
    return run(Cmd(child; dir=String(dir)), devnull, out, err; wait=false)
end

# A child killed by a signal has `exitcode == 0`. Report it as a shell does.
_exit_code(proc::Base.Process)::Int =
    proc.termsignal == 0 ? proc.exitcode : 128 + proc.termsignal

# SIGTERM, then SIGKILL after `grace` seconds. Does nothing to a dead process.
function _terminate(proc::Base.Process; grace::Real=5)
    kill(proc)
    timedwait(() -> !process_running(proc), grace; pollint=0.05) === :ok ||
        kill(proc, Base.SIGKILL)
    wait(proc)
    return nothing
end
