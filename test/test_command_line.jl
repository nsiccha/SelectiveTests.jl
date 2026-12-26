@testsnippet CommandLine begin
    # A package whose items note that they ran. `run` returns the items that ran,
    # `listed` the printed keys, `refused` the error of a run that ran nothing.
    root = mktempdir()
    log = joinpath(root, "log")
    mkpath(joinpath(root, "test"))
    for (file, name, tags) in (("a.jl", "same", ":fast"), ("a.jl", "Other item", ":slow, :net"),
                               ("b.jl", "same", ":slow"))
        open(joinpath(root, "test", file), "a") do io
            println(io, """
            @testitem $(repr(name)) tags=[$tags] default_imports=false begin
                open(io -> println(io, $(repr("$file/$name"))), $(repr(log)), "a")
            end
            """)
        end
    end
    function run(args...; kwargs...)
        rm(log; force=true)
        run_test_items(args; root=root, kwargs...)
        return isfile(log) ? sort!(readlines(log)) : String[]
    end
    function listed(args...; kwargs...)
        path = joinpath(root, "listed")
        open(path, "w") do io
            redirect_stdout(() -> @assert(isempty(run("--list", args...; kwargs...))), io)
        end
        return filter(contains("::"), readlines(path))
    end
    function refused(args...; kwargs...)
        err = try run(args...; kwargs...); nothing catch err; err end
        @assert !isfile(log) "an item ran before the refusal"
        return err isa ArgumentError ? err.msg : err
    end
end

@testitem "command line selects test items" setup=[CommandLine] begin
    a, other, b = "a.jl/same", "a.jl/Other item", "b.jl/same"
    @test run() == [other, a, b]
    @test run("--name=same") == [a, b]
    @test run("--name", "same", "--name=Other item") == [other, a, b]
    @test run("--file=test/b.jl") == run("--file", "test\\b.jl") == [b]
    @test run("--tag=fast") == run("--tag=:fast") == [a]
    @test run("--tag=slow", "--file=test/a.jl") == [other]
    @test run("--skip-tag=slow") == [a]
    @test run("--test-item=test/a.jl::same", "--test-item", "test/b.jl::same") == [a, b]
    @test run("--test-item=test/a.jl::same", "--test-item=test/b.jl::same", "--tag=slow") == [b]
end

@testitem "packages choose how the command line matches" setup=[CommandLine] begin
    a, other, b = "a.jl/same", "a.jl/Other item", "b.jl/same"
    # Alternatives by default, or every tag.
    @test run("--tag=net", "--tag=fast") == [other, a]
    @test run("--tag=net", "--tag=slow"; tags=all) == [other]
    @test occursin("zero tests", refused("--tag=net", "--tag=fast"; tags=all))
    @test run("--name=Other", "--file=a.jl"; matches=contains) == [other]
    @test occursin("--name=Other", refused("--name=Other"))
    @test run("--htmxo-test=test/b.jl::same"; item_flag="--htmxo-test") == [b]
    @test occursin("--test-item", refused("--test-item=test/b.jl::same"; item_flag="--htmxo-test"))
    offline(item) = :net in item.tags ? "needs NET=true" : nothing
    @test run(; skip=offline) == [a, b]
    @test occursin("needs NET=true", refused("--tag=net"; skip=offline))
    @test occursin("needs NET=true", refused("--test-item=test/a.jl::Other item"; skip=offline))
    # A reason for one item does not explain another empty selection.
    @test occursin("zero tests", refused("--test-item=test/b.jl::same", "--tag=fast"; skip=offline))
    seen = String[]
    testset(name; kwargs...) = (push!(seen, name); Test.DefaultTestSet(name; kwargs...))
    @test run("--name=Other item"; testset=testset) == [other]
    @test any(contains("Other item"), seen)
end

@testitem "command line lists the selected keys" setup=[CommandLine] begin
    a, other, b = "test/a.jl::same", "test/a.jl::Other item", "test/b.jl::same"
    @test listed() == [other, a, b]
    @test listed("--tag=slow") == [other, b]
    @test listed("--test-item=$b") == [b]
end

@testitem "skip tags are checked across the whole suite" setup=[CommandLine] begin
    # The only :net item also has :slow. Both exclusions must be recognized.
    both = ("--skip-tag=:slow", "--skip-tag", "net")
    @test run(both...) == ["a.jl/same"]
    @test listed(both...) == ["test/a.jl::same"]

    # :net occurs only in a.jl, outside both of these selections.
    for selector in ("--file=test/b.jl", "--test-item=test/b.jl::same")
        @test run(selector, "--skip-tag=net") == ["b.jl/same"]
        @test listed(selector, "--skip-tag=net") == ["test/b.jl::same"]
    end
end

@testitem "command line refuses before any item runs" setup=[CommandLine] begin
    known = "--test-item=test/a.jl::same"
    for list in ((), ("--list",))
        # One value matching an item does not excuse another that matches none.
        @test occursin("--name=typo", refused("--name=same", "--name=typo", list...))
        @test occursin("--file=test/c.jl", refused("--file=test/c.jl", list...))
        @test occursin("--tag=typo", refused("--tag=typo", list...))
        # An unknown exclusion could run the tests the caller meant to skip (1tnvv4i).
        @test occursin("--skip-tag=slwo", refused("--skip-tag=slwo", list...))
        @test occursin("--skip-tag=slwo", refused("--skip-tag=slow", "--skip-tag=slwo", list...))
        @test occursin("--skip-tag=:nett", refused("--file=test/b.jl", "--skip-tag=:nett", list...))
        @test occursin("test/c.jl::same", refused(known, "--test-item=test/c.jl::same", list...))
        @test occursin("zero tests", refused(known, "--tag=slow", list...))
        @test occursin("zero tests", refused("--skip-tag=slow", "--skip-tag=fast", list...))
        @test occursin("--nmae=same", refused("--nmae=same", list...))
        @test occursin("empty value for --name", refused("--name=", list...))
        @test occursin("file::name", refused("--test-item=malformed", list...))
        @test occursin("missing value for --name", refused(list..., "--name"))
        @test occursin("missing value for --name", refused("--name", "--tag=slow", list...))
    end
end

@testitem "command line sets the exit code" setup=[CommandLine] begin
    write(joinpath(root, "test", "failure.jl"),
          "@testitem \"failure\" begin\n@test 1 == 2\nend\n")
    write(joinpath(root, "test", "runtests.jl"),
          "using SelectiveTests\nrun_test_items(; root=dirname(@__DIR__))\n")
    project = dirname(Base.active_project())
    function child(args...)
        runner = joinpath(root, "test", "runtests.jl")
        cmd = `$(Base.julia_cmd()) --startup-file=no --project=$project $runner $args`
        return Base.run(pipeline(ignorestatus(cmd); stdout=devnull, stderr=devnull)).exitcode
    end
    @test child("--file=test/a.jl") == 0
    @test child("--name=typo") == 1
    @test child() == 1
end
