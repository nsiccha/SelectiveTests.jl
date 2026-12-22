# Run exactly the given test files through TestItemRunner. SelectiveTests
# includes this file for in-process runs and starts it as a script for child
# runs, because the environment under test need not contain SelectiveTests:
#
#     julia --project=test run_files.jl <testdir> <file>...
using TestItemRunner

function _run_files(testdir::AbstractString, files; verbose::Bool=false)
    wanted = Set{String}(abspath.(files))
    isempty(wanted) && error("SelectiveTests: no test files to run")
    found = Set{String}()
    function chosen(item)
        file = abspath(string(item.filename))
        file in wanted || return false
        push!(found, file)
        return true
    end
    # Up to Julia 1.12 a fresh task makes this run its own root testset, which
    # throws. From 1.13 on a task inherits the caller's testset, and a nested
    # run only returns its results.
    results = fetch(@async TestItemRunner.run_tests(abspath(testdir);
                                                    filter=chosen, verbose=verbose))
    _failed(results) && error("SelectiveTests: selection had failing tests")
    missed = setdiff(wanted, found)
    isempty(missed) || error("SelectiveTests: no test item found in ",
                             join(sort!(collect(missed)), ", "))
    return nothing
end

_failed(result) = result isa Union{TestItemRunner.Test.Fail,TestItemRunner.Test.Error}
_failed(set::TestItemRunner.Test.AbstractTestSet) = any(_failed, set.results)

if abspath(PROGRAM_FILE) == @__FILE__
    _run_files(ARGS[1], ARGS[2:end])
end
