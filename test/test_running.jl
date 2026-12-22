@testitem "run_selected runs only the selection" setup=[MiniPackages] begin
    dir = _mktirpkg!("a.jl" => "@test true", "b.jl" => "@test 1 == 2")
    write(joinpath(dir, "test", "helper.jl"), "x = 1\n")
    @test run_selected(dir, ["test/a.jl"]) === true
    # A run that tested nothing is not a pass.
    @test_throws ErrorException run_selected(dir, String[])
    @test_throws ErrorException run_selected(dir, ["test/missing.jl"])
    @test_throws ErrorException run_selected(dir, ["test/a.jl", "test/helper.jl"])
end

@testitem "run_selected throws inside another testset" setup=[MiniPackages] begin
    # In a child: from Julia 1.13 on the failure also reaches the outer testset.
    dir = _mktirpkg!("a.jl" => "@test true", "b.jl" => "@test 1 == 2")
    code = """
    using SelectiveTests, Test
    @testset "outer" begin
        for file in ("a.jl", "b.jl")
            verdict = try run_selected(ARGS[1], ["test/\$file"]); "passed" catch; "threw" end
            println(file, " ", verdict)
        end
    end
    """
    project = dirname(Base.active_project())
    out = read(ignorestatus(`$(SelectiveTests._julia()) --project=$project -e $code $dir`), String)
    @test occursin("a.jl passed", out)
    @test occursin("b.jl threw", out)
end

@testitem "subprocess selection" setup=[MiniPackages] begin
    dir = _instantiate!(_mktirpkg!(
        "a.jl" => "@test ENV[\"SELECTIVETESTS_ENV_PROBE\"] == \"set\"",
        "b.jl" => "@test 1 == 2",
        "killed.jl" => "ccall(:raise, Cint, (Cint,), 9)"))
    run_child(files; kwargs...) = withenv("SELECTIVETESTS_ENV_PROBE" => "set") do
        run_selection_subprocess(dir, files; kwargs...)
    end
    # A relative package directory resolves here, not in the child.
    cd(dirname(dir)) do
        code, out = withenv(() -> run_selection_subprocess(basename(dir), ["test/a.jl"]),
                            "SELECTIVETESTS_ENV_PROBE" => "set")
        @test code == 0
        @test occursin("Test Summary", out)
    end
    code, out = run_child(["test/b.jl"])
    @test code == 1
    @test occursin("b.jl", out)
    code, _ = run_child(["test/killed.jl"])
    @test code == 128 + 9
    code, out = run_child(["test/a.jl", "test/missing.jl"])
    @test code == 1
    @test occursin("no test item found", out) && occursin("missing.jl", out)
    code, out = run_child(["test/a.jl"]; timeout=0.2)
    @test code == 124
    @test occursin("stopped after 0.2s", out)
end

@testitem "a child past its timeout is stopped" begin
    using SelectiveTests: _run_child
    @test _run_child(`true`; dir=pwd(), timeout=60) == 0
    @test _run_child(`false`; dir=pwd(), timeout=60) == 1
    # What the child leaves behind keeps the output open, but not the run.
    mktemp() do path, io
        elapsed = @elapsed code = _run_child(`sh -c "echo started; sleep 20 & sleep 20"`;
                                             dir=pwd(), out=io, err=io, timeout=1)
        @test code == 124
        @test elapsed < 15
        @test read(path, String) == "started\n"
    end
end
