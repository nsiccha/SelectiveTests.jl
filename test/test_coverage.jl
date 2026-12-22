@testitem "cov file parsing" setup=[Repos] begin
    dir = mktempdir()
    write(joinpath(dir, "hit.cov"), "        1 f() = 1\n        - # comment\n        0 g() = 2\n")
    write(joinpath(dir, "miss.cov"), "        - # comment\n        0 g() = 2\n")
    @test cov_has_hits(joinpath(dir, "hit.cov"))
    @test !cov_has_hits(joinpath(dir, "miss.cov"))
end

@testitem "collect src hits" setup=[Repos] begin
    dir = mktempdir()
    mkpath(joinpath(dir, "src"))
    write(joinpath(dir, "src", "a.jl.111.cov"), "        3 f() = 1\n")
    write(joinpath(dir, "src", "b.jl.222.cov"), "        0 g() = 2\n")
    write(joinpath(dir, "test", "x.jl") |> dirname |> d -> (mkpath(joinpath(dir, "test")); joinpath(dir, "test", "x.jl.333.cov")),
        "        9 @test true\n")
    @test collect_src_hits(dir) == Set(["src/a.jl"])
end

@testitem "map save/load roundtrip" setup=[Repos] begin
    cov = CoverageMap("abc123", "12345",
                      Dict("test/a.jl" => ["src/x.jl"], "test/b.jl" => String[]),
                      ["test/c.jl"], String[])
    path = joinpath(mktempdir(), "map.toml")
    save_map(path, cov)
    back = load_map(path)
    @test back.generated_at_commit == "abc123"
    @test back.map == cov.map
    @test back.skipped == ["test/c.jl"]
end

@testitem "select_affected unions signals" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/foo.jl" => "f() = 1\n",
                        "test/runtests.jl" => "x\n",
                        "test/a.jl" => "# uses foo.jl\n",
                        "test/b.jl" => "# unrelated\n"))
    cov = CoverageMap("c", "t", Dict("test/b.jl" => ["src/foo.jl"]), String[], String[])
    map_path = joinpath(dir, "test", "SelectiveTests-map.toml")
    save_map(map_path, cov)
    # NOTE: saving the map dirties the worktree; commit it so the range below
    # sees only the src change.
    _commit!(dir)
    _commit_change!(dir, "src/foo.jl")
    sel = select_affected(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl", "test/b.jl"]
    # "c" is no commit here, so nothing tells which tests changed since.
    @test any(n -> occursin("commit \"c\" is not in", n), sel.notes)
end

@testitem "orphan downgraded by coverage" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/orphan.jl" => "g() = 2\n",
                        "test/runtests.jl" => "x\n",
                        "test/a.jl" => "# unrelated\n"))
    cov = CoverageMap("c", "t", Dict("test/a.jl" => ["src/orphan.jl"]), String[], String[])
    map_path = joinpath(dir, "test", "SelectiveTests-map.toml")
    save_map(map_path, cov)
    _commit!(dir)
    _commit_change!(dir, "src/orphan.jl")
    sel = select_affected(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl"]
end

@testitem "missing map degrades to reference" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/foo.jl" => "f() = 1\n",
                        "test/runtests.jl" => "x\n",
                        "test/a.jl" => "# uses foo.jl\n"))
    _commit_change!(dir, "src/foo.jl")
    sel = select_affected(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl"]
    @test any(n -> occursin("no coverage map", n), sel.notes)
end

@testitem "tests the map cannot clear are selected" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/foo.jl" => "f() = 1\n", "test/runtests.jl" => "x\n",
                        ("test/$t.jl" => "# $t\n" for t in ("hit", "clear", "failed", "changed"))...))
    commit = readchomp(`git -C $dir rev-parse HEAD`)
    cov = CoverageMap(commit, "t", Dict("test/hit.jl" => ["src/foo.jl"], "test/clear.jl" => String[],
                                        "test/failed.jl" => String[], "test/changed.jl" => String[]),
                      String[], ["test/failed.jl"])
    map_path = joinpath(mktempdir(), "map.toml")
    save_map(map_path, cov)
    _modify!(dir, "test/changed.jl")
    _write!(dir, "test/new.jl", "# new\n")
    _commit!(dir)
    sel = select_affected(dir, ChangedFiles(["src/foo.jl"], String[]); map_path=map_path)
    @test sel.kind == :subset
    @test sel.files == ["test/changed.jl", "test/failed.jl", "test/hit.jl", "test/new.jl"]
    @test any(n -> occursin("test/failed.jl", n), sel.notes)
    # Only package source can reach an unmeasured test.
    only_test = select_affected(dir, ChangedFiles(["test/clear.jl"], String[]); map_path=map_path)
    @test only_test.files == ["test/clear.jl"]
end

@testitem "build_map measures a tiny suite" setup=[MiniPackages] begin
    dir = _instantiate!(_mktirpkg!(
        "a.jl" => "include(MINI)\n@test MiniP.f1(1) == 2",
        # The hits of a child process count, and a failure keeps its hits.
        "b.jl" => """
        code = "include(\$(repr(MINI))); MiniP.f2(1)"
        run(`\$(Base.julia_cmd()) --startup-file=no -e \$code`)
        @test false""",
        "c.jl" => "@test true"))
    foreign = joinpath(dir, "src", "MiniP.jl.1.cov")
    write(foreign, "        1 f1(x) = x + 1\n")
    cov = load_map(build_map(dir))
    @test cov.map == Dict("test/a.jl" => ["src/MiniP.jl"], "test/b.jl" => ["src/MiniP.jl"],
                          "test/c.jl" => String[])
    @test cov.failures == ["test/b.jl"]
    # Another process's coverage files are not ours to read or delete.
    @test [f for (_, _, fs) in walkdir(dir) for f in fs if endswith(f, ".cov")] == ["MiniP.jl.1.cov"]
end
