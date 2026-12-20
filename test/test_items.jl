@testitem "exact item identities and arguments" begin
    root = mktempdir()
    name = "same::name\\literal α"
    expected = "test/nested/a.jl::" * name
    @test item_key(joinpath(root, "test", "nested", "a.jl"), name; root=root) == expected
    @test item_key("test\\nested\\a.jl", name; root=root) == expected
    @test item_key("test/nested/../nested/a.jl", name; root=root) == expected
    @test item_key((filename="test/nested/a.jl", name=name); root=root) == expected
    @test item_key("test/b.jl", name; root=root) != expected

    args = ["--name=something", "--htmxo-test=" * expected,
            "--htmxo-test", expected, "--htmxo-test=test/b.jl::other"]
    before = copy(args)
    @test parse_item_keys(args; flag="--htmxo-test") == [expected, expected, "test/b.jl::other"]
    @test args == before
    @test isempty(parse_item_keys(args))
    @test parse_item_keys(["--test-item=" * expected]) == [expected]
    @test parse_item_keys(["--項目=" * expected]; flag="--項目") == [expected]
    for bad in (["--test-item"], ["--test-item", "--list"], ["--test-item="],
                ["--test-item=test/a.jl"], ["--test-item=::x"], ["--test-item=test/a.jl::"])
        @test_throws ArgumentError parse_item_keys(bad)
    end
    @test_throws ArgumentError ExactSelection([""]; root=root)
    @test_throws ArgumentError parse_item_keys(String[]; flag="")
end

@testitem "exact item selection composes and validates" begin
    root = mktempdir()
    a = (filename=joinpath(root, "test", "a.jl"), name="same", tags=[:fast])
    b = (filename=joinpath(root, "test", "b.jl"), name="same", tags=[:slow])
    c = (filename=a.filename, name="other", tags=[:fast])
    keys = ["test\\a.jl::same", "test/a.jl::same", "test/b.jl::same"]
    before = copy(keys)
    # Construct and use the selector in one function, without a top-level world change.
    function select_fast(keys, root, items)
        calls = String[]
        selection = ExactSelection(keys; root=root, filter=item -> begin
            push!(calls, item.name)
            :fast in item.tags
        end)
        return selection, calls, filter(selection, items)
    end
    selection, calls, chosen = select_fast(keys, root, [a, b, c])
    @test chosen == [a]
    @test calls == ["same", "same", "other"]
    @test keys == before
    empty!(keys)
    @test selection.requested == Set(["test/a.jl::same", "test/b.jl::same"])
    @test selection.discovered == Set(["test/a.jl::same", "test/b.jl::same", "test/a.jl::other"])
    @test selection.selected == Set(["test/a.jl::same"])
    @test validate_selection(selection) === nothing

    full = ExactSelection(; root=root)
    @test all(full, [a, b, c])
    @test length(full.selected) == 3
    @test validate_selection(full) === nothing
    @test validate_selection(ExactSelection(; root=root)) === nothing
    @test_throws ArgumentError validate_selection(ExactSelection(; root=root); require_selected=true)

    empty_selection = ExactSelection(["test/a.jl::same"]; root=root, filter=item -> false)
    @test !empty_selection(a)
    @test_throws ArgumentError validate_selection(empty_selection)
    @test validate_selection(empty_selection; require_selected=false) === nothing

    mixed = ExactSelection(["test/a.jl::same", "test/missing.jl::same"]; root=root)
    @test mixed(a)
    @test_throws ArgumentError validate_selection(mixed)
    @test_throws ArgumentError validate_selection(mixed; require_selected=false)
    @test_throws ArgumentError validate_selection(ExactSelection(["test/a.jl::same"]; root=root))

    failing_filter = ExactSelection(; root=root, filter=item -> error("local filter failed"))
    @test_throws ErrorException failing_filter(a)
end

@testitem "exact selection runner and child exit contract" begin
    using TestItemRunner
    root = mktempdir()
    mkpath(joinpath(root, "test"))
    write(joinpath(root, "test", "a.jl"), """
    @testitem "same" tags=[:fast] default_imports=false begin
        using Test
        println("BODY:a/same")
        @test true
    end
    @testitem "other" tags=[:slow] default_imports=false begin
        using Test
        println("BODY:a/other")
        @test true
    end
    """)
    write(joinpath(root, "test", "b.jl"), """
    @testitem "same" tags=[:slow] default_imports=false begin
        using Test
        println("BODY:b/same")
        @test true
    end
    """)
    runner = joinpath(root, "test", "runtests.jl")
    write(runner, """
    using TestItemRunner, SelectiveTests
    root = dirname(@__DIR__)
    selection = ExactSelection(parse_item_keys(ARGS; flag="--htmxo-test");
        root=root, filter=item -> !("--tag=slow" in ARGS) || :slow in item.tags)
    listing = "--list" in ARGS
    TestItemRunner.run_tests(joinpath(root, "test");
        filter=item -> selection(item) && !listing)
    validate_selection(selection; require_selected=
        !isempty(selection.requested) || "--tag=slow" in ARGS)
    listing && foreach(println, sort!(collect(selection.selected)))
    """)
    # The current resolved environment supplies the package and the real runner.
    # Child processes test exit codes/output, not another implementation of filtering.
    function child(args...)
        output = IOBuffer()
        cmd = `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(Base.active_project())) $runner $args`
        process = run(pipeline(ignorestatus(cmd); stdout=output, stderr=output))
        return process.exitcode, String(take!(output))
    end
    function bodies(output)
        Set(m.match for m in eachmatch(r"BODY:[^\r\n]+", output))
    end
    code, output = child()
    @test code == 0
    @test bodies(output) == Set(["BODY:a/same", "BODY:a/other", "BODY:b/same"])
    code, output = child("--htmxo-test=test/a.jl::same")
    @test code == 0
    @test bodies(output) == Set(["BODY:a/same"])
    code, output = child("--htmxo-test=test/a.jl::same", "--htmxo-test", "test/b.jl::same",
                         "--htmxo-test=test/a.jl::same")
    @test code == 0
    @test bodies(output) == Set(["BODY:a/same", "BODY:b/same"])
    @test count(==("BODY:a/same"), split(output, '\n')) == 1

    for args in (("--htmxo-test=test/missing.jl::same",),
                 ("--htmxo-test=test/a.jl::same", "--htmxo-test=test/missing.jl::same"))
        bad_code, bad_output = child(args...)
        @test bad_code != 0
        @test occursin("unknown item key(s): test/missing.jl::same", bad_output)
    end
    code, output = child("--htmxo-test=")
    @test code != 0
    @test isempty(bodies(output))
    @test occursin("expected a nonempty file::name", output)
    code, output = child("--htmxo-test=test/a.jl::same", "--tag=slow")
    @test code != 0
    @test occursin("matched zero tests", output)
    code, output = child("--htmxo-test=test/b.jl::same", "--list")
    @test code == 0
    @test isempty(bodies(output))
    @test "test/b.jl::same" in split(output, '\n')

    write(joinpath(root, "test", "failure.jl"), """
    @testitem "failure" default_imports=false begin
        using Test
        println("BODY:failure")
        @test 1 == 2
    end
    """)
    code, output = child("--htmxo-test=test/failure.jl::failure")
    @test code != 0
    @test occursin("BODY:failure", output)
    @test occursin("Test Failed", output)

    # The pre-existing filename driver still selects every item in that file.
    @test run_selected(root, ["test/a.jl"]) === true
end
