@testitem "detect suite kinds" setup=[Repos] begin
    tir = _mkrepo!(Dict("test/runtests.jl" => "using TestItemRunner\n@run_package_tests()\n",
                        "test/a.jl" => "@testitem \"a\" begin\n@test 1 == 1\nend\n"))
    @test detect_suite(tir) == TestItemSuite
    ts = _mkrepo!(Dict("test/runtests.jl" => "using Test\n@testset \"x\" begin\n@test true\nend\n"))
    @test detect_suite(ts) == TestSetSuite
    fx = _mkrepo!(Dict("test/fixture_x.jl" => "println(\"hi\")\n"))
    @test detect_suite(fx) == FixtureSuite
    @test detect_suite(mktempdir()) == UnknownSuite
end

@testitem "changed test selects itself" setup=[Repos] begin
    dir = _mkrepo!(Dict("test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    _commit_change!(dir, "test/a.jl")
    sel = select_reference(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl"]
end

@testitem "src change selects mentioning tests only" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/foo.jl" => "f() = 1\n",
                        "test/runtests.jl" => "include(\"a.jl\")\ninclude(\"b.jl\")\n",
                        "test/a.jl" => "# uses foo.jl\n",
                        "test/b.jl" => "# unrelated\n"))
    _commit_change!(dir, "src/foo.jl")
    sel = select_reference(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl"]
end

@testitem "orphan src change selects full" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/orphan.jl" => "g() = 2\n",
                        "test/runtests.jl" => "x\n",
                        "test/a.jl" => "# unrelated\n"))
    _commit_change!(dir, "src/orphan.jl")
    sel = select_reference(dir, changed_files(dir))
    @test sel.kind == :full
    @test occursin("orphan", sel.reason)
end

@testitem "a longer file name is not a mention" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/io.jl" => "", "src/audio.jl" => "", "test/runtests.jl" => "x\n",
                        "test/a.jl" => "# uses ../src/audio.jl\n"))
    @test _select(dir, "src/audio.jl").files == ["test/a.jl"]
    # A false match here would hide that nothing covers io.jl.
    @test _select(dir, "src/io.jl").kind == :full
end

@testitem "added src file is ignored" setup=[Repos] begin
    dir = _mkrepo!(Dict("test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    mkpath(joinpath(dir, "src"))
    write(joinpath(dir, "src", "new.jl"), "h() = 3\n")
    sel = select_reference(dir, changed_files(dir; base="HEAD", head="HEAD"))
    @test sel.kind == :none
end

@testitem "uncommitted change selects itself" setup=[Repos] begin
    dir = _mkrepo!(Dict("test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    _modify!(dir, "test/a.jl")
    sel = select_reference(dir, changed_files(dir; base="HEAD", head="HEAD"))
    @test sel.kind == :subset
    @test sel.files == ["test/a.jl"]
end

@testitem "environment change selects full" setup=[Repos] begin
    dir = _mkrepo!(Dict("Project.toml" => "name=\"P\"\n",
                        "test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    _commit_change!(dir, "Project.toml")
    sel = select_reference(dir, changed_files(dir))
    @test sel.kind == :full
end

@testitem "docs change selects none" setup=[Repos] begin
    dir = _mkrepo!(Dict("README.md" => "hi\n",
                        "test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    _commit_change!(dir, "README.md")
    sel = select_reference(dir, changed_files(dir))
    # README basename is unreferenced: the contract is ignore-with-note.
    @test sel.kind == :none
end

@testitem "skills change selects skill readers" setup=[Repos] begin
    dir = _mkrepo!(Dict("skills/widgets/SKILL.md" => "how\n",
                        "test/fixture_w.jl" => "read(joinpath(ROOT, \"skills\", \"widgets\", \"SKILL.md\"))\n",
                        "test/fixture_q.jl" => "# unrelated\n"))
    _commit_change!(dir, "skills/widgets/SKILL.md")
    sel = select_reference(dir, changed_files(dir))
    @test sel.kind == :subset
    @test sel.files == ["test/fixture_w.jl"]
end

@testitem "changed helper selects its users" setup=[Repos] begin
    item(name, setup, body="") = "@testitem \"$name\" setup=[$setup] begin\n$body\nend\n"
    dir = _mkrepo!(Dict(
        "test/runtests.jl" => "using TestItemRunner\ninclude(\"select.jl\")\n@run_package_tests\n",
        "test/select.jl" => "pick(item) = true\n",
        "test/setups.jl" => "@testsnippet Fixtures begin\ninclude(\"cases.jl\")\nend\n",
        "test/cases.jl" => "const CASES = 1:3\n",
        "test/unused.jl" => "x = 1\n",
        "test/a.jl" => item("a", "Fixtures"),
        "test/b.jl" => item("b", "", "include(joinpath(@__DIR__, \"cases.jl\"))"),
        "test/c.jl" => item("c", "", "# not a use: cases.jl, Fixtures2\n"),
        "test/own.jl" => "@testmodule Own begin end\n" * item("own", "Own"),
        "test/other.jl" => item("other", "Own")))
    @test _select(dir, "test/setups.jl").files == ["test/a.jl"]
    # Through the setup file that includes it, and directly.
    @test _select(dir, "test/cases.jl").files == ["test/a.jl", "test/b.jl"]
    # A file with items runs itself, and its setups reach other files.
    @test _select(dir, "test/own.jl").files == ["test/other.jl", "test/own.jl"]
    @test _select(dir, "test/a.jl").files == ["test/a.jl"]
    # The runner's own helper can change which tests run at all.
    @test _select(dir, "test/select.jl").kind == :full
    unused = _select(dir, "test/unused.jl")
    @test unused.kind == :none
    @test any(n -> occursin("unused.jl", n), unused.notes)
    # A deleted helper still breaks the files that include it.
    rm(joinpath(dir, "test", "cases.jl"))
    @test _select(dir, "test/cases.jl").files == ["test/a.jl", "test/b.jl"]
end

@testitem "everything the package loads counts as source" setup=[Repos] begin
    dir = _mkrepo!(Dict(
        "src/P.jl" => "const JS = read(joinpath(ASSETS, \"client.js\"), String)\n# see NOTES.md\n",
        "src/style.css" => "", "src/named.css" => "", "ext/PExt.jl" => "", "deps/build.jl" => "",
        "assets/client.js" => "", "assets/spare.js" => "", "NOTES.md" => "",
        "test/runtests.jl" => "x\n",
        "test/a.jl" => "# reads named.css\n"))
    for p in ("ext/PExt.jl", "deps/build.jl", "src/style.css", "assets/client.js")
        sel = _select(dir, p)
        @test sel.kind == :full
        @test occursin(p, sel.reason)
        @test _select(dir; added=[p]).kind == :none
    end
    @test _select(dir, "src/named.css").files == ["test/a.jl"]
    @test _select(dir, "assets/spare.js").kind == :none
    @test _select(dir, "NOTES.md").kind == :none
end

@testitem "environment files select full" setup=[Repos] begin
    dir = _mkrepo!(Dict("test/runtests.jl" => "x\n", "test/a.jl" => "x\n"))
    for p in ("JuliaProject.toml", "Manifest.toml", "Manifest-v1.11.toml", "LocalPreferences.toml",
              "Artifacts.toml", "JuliaTestItems.toml", "test/Project.toml",
              "test/nested/Project.toml", "../Manifest.toml")
        @test _select(dir, p).kind == :full
        @test _select(dir; added=[p]).kind == :full
    end
    @test _select(dir, "docs/Project.toml").kind == :none
    @test _select(dir, "test/data/settings.toml").kind == :none
end

@testitem "path dependencies count as source" setup=[Repos] begin
    dir = _mkrepo!(Dict(
        "Project.toml" => "name = \"P\"\n[sources]\nSub = {path = \"lib/Sub\"}\n",
        "test/Manifest.toml" => "manifest_format = \"2.0\"\n[[deps.Dev]]\npath = \"../lib/Dev\"\n",
        "test/runtests.jl" => "x\n", "test/a.jl" => "# uses named.jl\n"))
    @test _select(dir, "lib/Sub/src/s.jl").kind == :full
    @test _select(dir, "lib/Dev/ext/d.jl").kind == :full
    @test _select(dir, "lib/Sub/Project.toml").kind == :full
    @test _select(dir, "lib/Sub/src/named.jl").files == ["test/a.jl"]
    @test _select(dir, "lib/Other/src/o.jl").kind == :none
    @test _select(dir, "lib/Sub/README.md").kind == :none
end

@testitem "changed files of a package below the repository root" setup=[Repos] begin
    dir = _mkrepo!(Dict("src/root.jl" => "1\n", "README.md" => "hi\n",
                        "web/src/ü n.jl" => "1\n", "web/src/old.jl" => "f(x) = x + 1\n",
                        "web/test/runtests.jl" => "x\n", "web/test/a.jl" => "# uses ü n.jl\n"))
    web = joinpath(dir, "web")
    for p in ("src/root.jl", "README.md", "web/src/ü n.jl")
        _modify!(dir, p)
    end
    mv(joinpath(web, "src", "old.jl"), joinpath(web, "src", "new.jl"))
    _commit!(dir)
    _modify!(dir, "web/test/a.jl")
    _write!(dir, "web/test/ä.jl", "x\n")
    changed = changed_files(web)
    @test sort(changed.modified) ==
        ["../README.md", "../src/root.jl", "src/new.jl", "src/old.jl", "src/ü n.jl", "test/a.jl"]
    @test changed.added == ["test/ä.jl"]
    committed = changed_files(web; include_uncommitted=false)
    @test !("test/a.jl" in committed.modified) && isempty(committed.added)
    @test _select(web, "src/ü n.jl").files == ["test/a.jl"]
    # Nothing shows that the package does not load its parent's source.
    @test _select(web, "../src/root.jl").kind == :full
    @test _select(web, "../README.md").kind == :none
    @test_throws ErrorException changed_files(web; base="no-such-ref")
end
