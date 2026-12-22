# Throwaway repositories and packages shared by the selection tests.
@testsnippet Repos begin
    using SelectiveTests

    _git!(dir, args::Cmd) = run(`git -C $dir -c user.email=t@t -c user.name=t $args`)

    function _write!(dir, path, content)
        file = joinpath(dir, split(path, '/')...)
        mkpath(dirname(file))
        write(file, content)
    end

    # A git repo from path=>content pairs: a root commit plus one skeleton
    # commit, so HEAD~1 always resolves like a real repo.
    function _mkrepo!(files::Dict{String,String})
        dir = mktempdir()
        foreach(((path, content),) -> _write!(dir, path, content), files)
        run(`git -C $dir -c init.defaultBranch=main init -q`)
        _git!(dir, `commit -q --allow-empty -m root`)
        _commit!(dir)
        return dir
    end

    function _commit!(dir)
        _git!(dir, `add -A`)
        _git!(dir, `commit -qm change`)
    end

    _modify!(dir, path, content="# touched\n") =
        open(io -> print(io, content), joinpath(dir, split(path, '/')...), "a")

    function _commit_change!(dir, path)
        _modify!(dir, path)
        _commit!(dir)
    end

    _select(dir, modified...; added=String[]) =
        select_reference(dir, ChangedFiles(collect(String, modified), added))
end

@testsnippet MiniPackages begin
    using SelectiveTests

    # Tiny runnable TestItemRunner package: `items` maps a test file to the
    # body of its only item. Bodies can `include(MINI)`.
    function _mktirpkg!(items::Pair{String,String}...)
        dir = mktempdir()
        foreach(d -> mkpath(joinpath(dir, d)), ("src", "test"))
        write(joinpath(dir, "Project.toml"),
              "name = \"MiniP\"\nuuid = \"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\"\n")
        write(joinpath(dir, "src", "MiniP.jl"), "module MiniP\nf1(x) = x + 1\nf2(x) = x + 2\nend\n")
        write(joinpath(dir, "test", "Project.toml"), """
            [deps]
            Test = "8dfed614-e22c-5e08-85e1-65c5234f0b40"
            TestItemRunner = "f8b46487-2199-4994-9208-9a1283c18c0a"
            """)
        write(joinpath(dir, "test", "runtests.jl"), "using TestItemRunner\n@run_package_tests()\n")
        for (file, body) in items
            write(joinpath(dir, "test", file), "@testitem \"$file\" begin\n" *
                  "MINI = joinpath(@__DIR__, \"..\", \"src\", \"MiniP.jl\")\n$body\nend\n")
        end
        return dir
    end

    function _instantiate!(dir)
        code = "using Pkg; Pkg.instantiate()"
        cmd = `$(SelectiveTests._julia()) --project=$(joinpath(dir, "test")) -e $code`
        @assert SelectiveTests._run_child(cmd; dir=dir, timeout=600, out=stderr, err=stderr) == 0
        return dir
    end
end
