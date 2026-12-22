module SelectiveTests

using TOML, TestItemRunner

export SuiteKind, TestItemSuite, TestSetSuite, FixtureSuite, UnknownSuite
export ChangedFiles, Selection
export detect_suite, changed_files, select_reference
export CoverageMap, cov_has_hits, collect_src_hits
export build_map, load_map, save_map, select_coverage, select_affected
export run_selected, run_selection_subprocess
export with_server_subprocess
export item_key, parse_item_keys, ExactSelection, validate_selection

_relslash(root, path) = replace(relpath(path, root), '\\' => '/')

include("processes.jl")
include("run_files.jl")
include("servers.jl")
include("items.jl")

"""
Suite layout kinds the selector understands.
"""
@enum SuiteKind TestItemSuite TestSetSuite FixtureSuite UnknownSuite

"""
Changed files split by git status. `added` covers status `A` plus untracked
files; everything else reported by the range is `modified`. Paths are relative
to the package, with forward slashes: a file elsewhere in the repository starts
with `../`.
"""
struct ChangedFiles
    modified::Vector{String}
    added::Vector{String}
end

"""
Outcome of a selection query. `kind` is `:subset` (run exactly `files`),
`:full` (run everything; `reason` says why narrowing failed), or `:none`
(nothing could be affected). `notes` carries the skips and fallbacks.
"""
struct Selection
    kind::Symbol
    files::Vector{String}
    reason::String
    notes::Vector{String}
end

# ── Suite ────────────────────────────────────────────────────────────────

const RUNNER = "test/runtests.jl"
const TEST_ITEM = r"^\s*@testitem\b"m
const TEST_SETUP = r"^\s*@test(?:snippet|module)\s+(\w+)"m

# The suite as the selector sees it: its kind and the text of every test file.
struct Suite
    kind::SuiteKind
    texts::Dict{String,String}
end

function Suite(pkgdir::AbstractString)
    texts = Dict{String,String}(_relslash(pkgdir, f) => read(f, String)
                                for f in _jl_files(joinpath(pkgdir, "test")))
    kind = if haskey(texts, RUNNER)
        any(t -> occursin(TEST_ITEM, t), values(texts)) ? TestItemSuite : TestSetSuite
    else
        any(_is_fixture, keys(texts)) ? FixtureSuite : UnknownSuite
    end
    return Suite(kind, texts)
end

"""
    detect_suite(pkgdir) -> SuiteKind

Classify the test layout: a `test/runtests.jl` with `@testitem` files is a
`TestItemSuite`; with plain test files a `TestSetSuite`; standalone
`test/fixture_*.jl` scripts without a runner a `FixtureSuite`; anything else
`UnknownSuite`.
"""
detect_suite(pkgdir::AbstractString)::SuiteKind = Suite(pkgdir).kind

_is_fixture(path::AbstractString) = startswith(basename(path), "fixture_")

# Whether the suite can run `path` by itself. Any other test file is a helper
# that only runs through the files using it. `nothing`: the layout does not say.
function _runs_alone(suite::Suite, path::AbstractString)::Union{Bool,Nothing}
    suite.kind == TestItemSuite && return occursin(TEST_ITEM, get(suite.texts, path, ""))
    suite.kind == FixtureSuite && return _is_fixture(path)
    return nothing
end

_runnable(suite::Suite, path::AbstractString)::Bool =
    haskey(suite.texts, path) && _runs_alone(suite, path) !== false

function _jl_files(dir::AbstractString)::Vector{String}
    out = String[]
    isdir(dir) || return out
    for (root, _, files) in walkdir(dir), f in files
        # `isfile` drops dangling links, such as editor locks.
        endswith(f, ".jl") && isfile(joinpath(root, f)) && push!(out, joinpath(root, f))
    end
    return out
end

# ── Changed files ────────────────────────────────────────────────────────

"""
    changed_files(pkgdir; base="HEAD~1", head="HEAD", include_uncommitted=true)

Collect the files that differ between the commits `base` and `head` plus,
unless `include_uncommitted` is false, staged, unstaged, and untracked files.
Rename/copy pairs contribute both sides as modified. `pkgdir` may be a
subdirectory of its repository.
"""
function changed_files(pkgdir::AbstractString; base::AbstractString="HEAD~1",
                        head::AbstractString="HEAD",
                        include_uncommitted::Bool=true)::ChangedFiles
    _resolves(pkgdir, base) || error("SelectiveTests: base does not resolve: $base")
    _resolves(pkgdir, head) || error("SelectiveTests: head does not resolve: $head")
    prefix = joinpath(".", chomp(_git(pkgdir, `rev-parse --show-prefix`)))
    modified = String[]
    added = String[]
    for range in (include_uncommitted ? (`$base $head`, `HEAD`) : (`$base $head`,))
        # `-z` keeps every path verbatim: status, path, and a second path for
        # renames and copies.
        fields = Iterators.Stateful(_fields(_git(pkgdir, `diff --name-status -z $range --`)))
        for status in fields
            for _ in 1:(first(status) in ('R', 'C') ? 2 : 1)
                push!(status == "A" ? added : modified, _relslash(prefix, popfirst!(fields)))
            end
        end
    end
    include_uncommitted &&
        append!(added, _fields(_git(pkgdir, `ls-files -z --others --exclude-standard`)))
    return ChangedFiles(unique!(setdiff(modified, added)), unique!(added))
end

_git(pkgdir::AbstractString, args::Cmd)::String = read(`git -C $pkgdir $args`, String)

_resolves(pkgdir::AbstractString, ref::AbstractString)::Bool =
    success(`git -C $pkgdir rev-parse --verify -q $(ref * "^{commit}")`)

_fields(s::AbstractString)::Vector{String} = split(s, '\0'; keepempty=false)

# ── Selection by reference ───────────────────────────────────────────────

# What Julia loads or builds from a package.
const SOURCE_DIRS = ("src", "ext", "deps")

# What decides the resolved environment or TestItemRunner's discovery.
const ENVIRONMENT_FILE =
    r"^(?:Julia)?(?:Project|Manifest(?:-v\d+\.\d+)?|LocalPreferences|Artifacts|TestItems)\.toml$"i

# Directories of the packages this suite loads from source: the package itself
# and each path dependency of its own or its test environment.
function _package_roots(pkgdir::AbstractString)::Vector{String}
    roots = [abspath(pkgdir)]
    for env in (roots[1], joinpath(roots[1], "test"))
        isdir(env) || continue
        for f in readdir(env)
            occursin(ENVIRONMENT_FILE, f) && occursin(r"Project|Manifest"i, f) || continue
            append!(roots, abspath.(env, _path_entries(TOML.parsefile(joinpath(env, f)))))
        end
    end
    return unique!([String(rstrip(root, ('/', '\\'))) for root in roots])
end

# Every `path = "…"`, in `[sources]` and in either Manifest format.
_path_entries(::Any) = String[]
_path_entries(v::AbstractVector) = reduce(vcat, map(_path_entries, v); init=String[])
_path_entries(d::AbstractDict) = reduce(vcat,
    (k == "path" && v isa AbstractString ? [String(v)] : _path_entries(v) for (k, v) in d);
    init=String[])

_is_source(path::AbstractString, roots) =
    any(root -> first(split(_relslash(root, path), '/')) in SOURCE_DIRS, roots)

# Whether changed file `p` can be code this suite loads. Nothing proves that it
# does not load Julia source elsewhere in its repository, so that counts too.
_may_load(p::AbstractString, roots) =
    _is_source(normpath(joinpath(roots[1], p)), roots) ||
    (startswith(p, "../") && endswith(p, ".jl") && any(in(SOURCE_DIRS), split(p, '/')))

function _is_environment(path::AbstractString, roots)::Bool
    occursin(ENVIRONMENT_FILE, basename(path)) || return false
    dir = dirname(path)
    # Beside a loaded package, in its test tree, or above it (a workspace).
    return dir in roots || startswith(joinpath(dir, ""), joinpath(roots[1], "test", "")) ||
           startswith(roots[1], joinpath(dir, ""))
end

# The file name of `path` as a whole name: `io.jl` is not named by `audio.jl`.
_file_name(path::AbstractString; suffix="") =
    Regex("(?<![\\w.-])\\Q$(basename(path))\\E(?!\\w)$suffix")

# The source file that names `path` in a string literal, or `nothing`.
function _source_reader(path::AbstractString, roots)
    name = _file_name(path; suffix="\"")
    for root in roots, dir in SOURCE_DIRS, f in _jl_files(joinpath(root, dir))
        occursin(name, read(f, String)) && return _relslash(roots[1], f)
    end
    return nothing
end

# How a test names a file that is not package source: by its file name or by a
# directory holding it below the top level, as a path or a `joinpath` component.
# A component that is also a top-level directory (`"src"`) means that one.
function _names(path::AbstractString, pkgdir::AbstractString)
    parts = filter!(!=(".."), split(path, '/'))
    names = Union{String,Regex}[_file_name(path)]
    for depth in 2:length(parts)-1
        push!(names, join(parts[1:depth], '/'))
        isdir(joinpath(pkgdir, parts[depth])) || push!(names, "\"$(parts[depth])\"")
    end
    return names
end

_mentioning(texts, needles)::Vector{String} =
    [f for (f, text) in texts if any(n -> occursin(n, text), needles)]

# `files` plus every test file whose code uses one of them, directly or through
# other helpers: by a setup it defines or, unless it runs alone, by file name.
function _with_users(suite::Suite, files)::Set{String}
    code = Dict(f => replace(text, r"^\s*#.*$"m => "") for (f, text) in suite.texts)
    reached = Set{String}(files)
    queue = collect(reached)
    while !isempty(queue)
        file = pop!(queue)
        needles = Union{String,Regex}[Regex("\\b$(m[1])\\b")
                                      for m in eachmatch(TEST_SETUP, get(suite.texts, file, ""))]
        _runs_alone(suite, file) === true || push!(needles, _file_name(file))
        for user in _mentioning(code, needles)
            # The runner of a TestSetSuite names every test file.
            user == RUNNER && suite.kind != TestItemSuite && continue
            user in reached && continue
            push!(reached, user)
            push!(queue, user)
        end
    end
    return reached
end

"""
    select_reference(pkgdir, changed) -> Selection

Map changed files to test files by literal reference:

- a changed test file selects itself and the tests using it: those naming a
  `@testsnippet`/`@testmodule` it defines or, for a helper that holds no tests
  of its own, its file name;
- a changed file under `src/`, `ext/` or `deps/`, of this package or of a path
  dependency, selects tests mentioning its file name (so does Julia source
  elsewhere in the repository, when the package is a subdirectory of it);
- any other changed file selects tests mentioning its file name or a directory
  below the top level that holds it.

Environment files, the runner and its helpers, modified source no test
mentions, and unmentioned files that package source names select everything
(`:full`). Other files no test mentions are skipped with a note. When only
those changed, the result is `:none`.

This reads names, not behavior: a test that reaches a source file without
naming it is missed unless a coverage map records it
([`select_affected`](@ref)).
"""
function select_reference(pkgdir::AbstractString, changed::ChangedFiles;
                          notes::Union{Vector{String},Nothing}=nothing,
                          coverage::Function=((p) -> String[]))::Selection
    notes = notes === nothing ? String[] : notes
    suite = Suite(pkgdir)
    roots = _package_roots(pkgdir)
    selected = Set{String}()
    full(reason) = Selection(:full, String[], reason, notes)
    for p in unique!(vcat(changed.modified, changed.added))
        path = normpath(joinpath(roots[1], p))
        (p == RUNNER || _is_environment(path, roots)) &&
            return full("changed $p selects the whole suite")
        is_julia = endswith(p, ".jl")
        is_test = is_julia && startswith(p, "test/")
        is_source = _may_load(p, roots)
        hits = is_test ? [p] :
               _mentioning(suite.texts, is_source ? [_file_name(p)] : _names(p, pkgdir))
        is_julia && append!(hits, coverage(p))
        users = _with_users(suite, hits)
        suite.kind == TestItemSuite && RUNNER in users &&
            return full("$RUNNER uses changed $p")
        filter!(f -> _runnable(suite, f), users)
        if !isempty(users)
            union!(selected, users)
        elseif is_test
            push!(notes, "$p changed, but no test runs it — skipped")
        elseif p in changed.added
            push!(notes, "$p is new and unreferenced — no unchanged test can depend on it")
        elseif is_source
            return full("changed $p is referenced by no test — no signal to select on")
        else
            reader = _source_reader(path, roots)
            reader === nothing ||
                return full("changed $p is read by $reader and referenced by no test")
            push!(notes, "$p is referenced by no test — skipped")
        end
    end
    isempty(selected) &&
        return Selection(:none, String[], "no test references the changed files", notes)
    return Selection(:subset, sort!(collect(selected)), "", notes)
end

# ── Coverage ─────────────────────────────────────────────────────────────

"""
Executed-lines map: which `.jl` files each test file executed, plus build
provenance. Built by [`build_map`](@ref), stored as TOML.
"""
struct CoverageMap
    generated_at_commit::String
    generated_at::String
    map::Dict{String,Vector{String}}
    skipped::Vector{String}
    failures::Vector{String}
end

"""
    cov_has_hits(path) -> Bool

Whether a `.cov` file records at least one executed line (a count starting
with 1–9; `0` and `-` lines do not count).
"""
function cov_has_hits(path::AbstractString)::Bool
    for line in eachline(path)
        s = lstrip(line)
        isempty(s) && continue
        c = first(s)
        ('1' <= c <= '9') && return true
    end
    return false
end

"""
    collect_src_hits(pkgdir) -> Set{String}

Scan `src/**/*.cov` plus root-level `*.cov` for files with hits and return
the covered repo-relative `.jl` paths.
"""
function collect_src_hits(pkgdir::AbstractString)::Set{String}
    hits = Set{String}()
    cands = String[]
    srcdir = joinpath(pkgdir, "src")
    if isdir(srcdir)
        for (root, _, files) in walkdir(srcdir), f in files
            endswith(f, ".cov") && push!(cands, joinpath(root, f))
        end
    end
    for f in readdir(pkgdir)
        full = joinpath(pkgdir, f)
        endswith(f, ".cov") && isfile(full) && push!(cands, full)
    end
    for c in cands
        m = match(r"^(.+\.jl)\.[^.]+\.cov$", basename(c))
        m === nothing && continue
        cov_has_hits(c) || continue
        push!(hits, _relslash(pkgdir, joinpath(dirname(c), m.captures[1])))
    end
    return hits
end

function save_map(path::AbstractString, cov::CoverageMap)::String
    d = Dict{String,Any}(
        "meta" => Dict{String,Any}(
            "generated_at_commit" => cov.generated_at_commit,
            "generated_at" => cov.generated_at,
            "skipped" => cov.skipped,
            "failures" => cov.failures),
        "map" => Dict{String,Any}(k => v for (k, v) in cov.map))
    open(path, "w") do io
        TOML.print(io, d)
    end
    return path
end

function load_map(path::AbstractString)::CoverageMap
    d = TOML.parsefile(path)
    meta = get(d, "meta", Dict{String,Any}())
    raw = get(d, "map", Dict{String,Any}())
    m = Dict{String,Vector{String}}()
    for (k, v) in raw
        m[String(k)] = Vector{String}(v)
    end
    return CoverageMap(string(get(meta, "generated_at_commit", "")),
                       string(get(meta, "generated_at", "")),
                       m,
                       Vector{String}(get(meta, "skipped", String[])),
                       Vector{String}(get(meta, "failures", String[])))
end

function _project_name(pkgdir::AbstractString)::String
    pf = joinpath(pkgdir, "Project.toml")
    return isfile(pf) ? get(TOML.parsefile(pf), "name", "") : ""
end

_loads_package(text::AbstractString, pkgname::AbstractString)::Bool =
    !isempty(pkgname) &&
    occursin(Regex("^\\s*(?:using|import)\\b[^#\\n]*\\b$(pkgname)\\b", "m"), text)

"""
    build_map(pkgdir; out, timeout=180, verbose=false) -> path

Measure the fixture→src coverage map: run each runnable test file once under
`--code-coverage=user` and record which other `.jl` files of the package and
its path dependencies were executed, child processes started through
`Base.julia_cmd()` included. Only runnable-per-file suites qualify
(`TestItemSuite`, `FixtureSuite`); `TestSetSuite` is reference-only and errors
here. Fixture files that load the package under test are skipped (compiling it
on a serving host is the precompile hazard). Failing files keep their partial
coverage and are listed in the map trailer. From Julia 1.13 on, coverage does not
count calls of functions that only return a constant.
"""
function build_map(pkgdir::AbstractString;
                   out::AbstractString=joinpath(pkgdir, "test", "SelectiveTests-map.toml"),
                   timeout::Real=180, verbose::Bool=false)::String
    pkgdir = abspath(pkgdir)
    suite = Suite(pkgdir)
    suite.kind == TestSetSuite &&
        error("SelectiveTests: per-file coverage needs runnable-per-file suites; $pkgdir is a TestSetSuite (reference-only)")
    suite.kind == UnknownSuite &&
        error("SelectiveTests: unknown suite layout at $pkgdir")
    pkgname = suite.kind == FixtureSuite ? _project_name(pkgdir) : ""
    tests = sort!([f for f in keys(suite.texts) if _runnable(suite, f)])
    skipped = filter(f -> _loads_package(suite.texts[f], pkgname), tests)
    runnable = setdiff(tests, skipped)
    roots = _package_roots(pkgdir)
    m = Dict{String,Vector{String}}()
    failures = String[]
    for (i, f) in enumerate(runnable)
        ok, executed = _measure(pkgdir, suite.kind, f, timeout, roots)
        m[f] = sort!(collect(setdiff(executed, (f,))))
        ok || push!(failures, f)
        verbose && @info "SelectiveTests: measured" i length(runnable) f hits = length(m[f])
    end
    head = _resolves(pkgdir, "HEAD") ? chomp(_git(pkgdir, `rev-parse HEAD`)) : ""
    save_map(out, CoverageMap(head, string(Libc.time()), m, skipped, failures))
    return out
end

# Run one test file; return whether it passed and which files it executed. Each
# process writes one LCOV tracefile (`%p`) to a private directory. Plain
# `user` coverage would leave `.cov` files beside every loaded source file,
# also in the depot and in checkouts other processes are using.
function _measure(pkgdir, kind::SuiteKind, file, timeout, roots)
    mktempdir() do traces
        flags = `--code-coverage=user --code-coverage=$(joinpath(traces, "%p.info"))`
        cmd = kind == TestItemSuite ? _runner_cmd(pkgdir, [file]; flags=flags) :
              `$(_julia()) $flags --project=$pkgdir $(joinpath(pkgdir, file))`
        code = _run_child(cmd; dir=pkgdir, timeout=timeout)
        return code == 0, _executed_files(traces, roots)
    end
end

# The package files with an executed line in the LCOV tracefiles under `traces`.
function _executed_files(traces::AbstractString, roots)::Set{String}
    executed = Set{String}()
    for trace in readdir(traces; join=true)
        file = ""
        for line in eachline(trace)
            if startswith(line, "SF:")
                file = line[4:end]
            elseif startswith(line, "DA:") && split(line, ',')[2] != "0"
                push!(executed, file)
            end
        end
    end
    # Base files have relative names; dependencies lie outside `roots`.
    filter!(f -> isabspath(f) && endswith(f, ".jl"), executed)
    return Set{String}(_relslash(roots[1], f) for f in executed
                       if _is_source(f, roots) || !startswith(_relslash(roots[1], f), "../"))
end

"""
    select_coverage(cov, srcpath) -> Vector{String}

Test files whose coverage list contains `srcpath` (exact match), sorted.
"""
select_coverage(cov::CoverageMap, srcpath::AbstractString) =
    sort!([f for (f, srcs) in cov.map if srcpath in srcs])

"""
    select_affected(pkgdir, changed; map_path, notes) -> Selection

Union of the reference signal and the coverage map (default
`test/SelectiveTests-map.toml`). Without a map, degrades to
[`select_reference`](@ref) with a note.

When package source changed, a `:subset` also contains every test the map cannot
clear, with a note: tests it skipped, that failed while measured, or that are
new or changed since the map's commit. A note says when that commit is not in
the repository, so that changed tests cannot be told apart. The map does not
track source changes since its commit, so rebuild it as the code moves.
"""
function select_affected(pkgdir::AbstractString, changed::ChangedFiles;
                         map_path::AbstractString=joinpath(pkgdir, "test", "SelectiveTests-map.toml"),
                         notes::Union{Vector{String},Nothing}=nothing)::Selection
    mynotes = notes === nothing ? String[] : notes
    if !isfile(map_path)
        push!(mynotes, "no coverage map at $map_path — reference selection only")
        return select_reference(pkgdir, changed; notes=mynotes)
    end
    cov = load_map(map_path)
    sel = select_reference(pkgdir, changed; notes=mynotes,
                           coverage=(p -> select_coverage(cov, p)))
    roots = _package_roots(pkgdir)
    source_changed = any(p -> _may_load(p, roots),
                         Iterators.flatten((changed.modified, changed.added)))
    sel.kind == :subset && source_changed || return sel
    _resolves(pkgdir, cov.generated_at_commit) ||
        push!(mynotes, "the coverage map's commit \"$(cov.generated_at_commit)\" is not in " *
                       "this repository — tests changed since then are not added")
    unmeasured = setdiff(_unmeasured(pkgdir, cov), sel.files)
    isempty(unmeasured) && return sel
    push!(mynotes, "not measured by the coverage map, selected too: " * join(unmeasured, ", "))
    return Selection(:subset, sort!(vcat(sel.files, unmeasured)), sel.reason, mynotes)
end

# Runnable test files whose map entry is missing, partial or out of date.
function _unmeasured(pkgdir::AbstractString, cov::CoverageMap)::Vector{String}
    stale = copy(cov.failures)
    if _resolves(pkgdir, cov.generated_at_commit)
        since = changed_files(pkgdir; base=cov.generated_at_commit)
        append!(stale, since.modified, since.added)
    end
    suite = Suite(pkgdir)
    return sort!([f for f in keys(suite.texts)
                  if f != RUNNER && _runnable(suite, f) && (!haskey(cov.map, f) || f in stale)])
end

# ── TestItemRunner driver ────────────────────────────────────────────────

const _RUN_FILES = joinpath(@__DIR__, "run_files.jl")

# The child that runs `files` in the package's own test environment.
function _runner_cmd(pkgdir::AbstractString, files; flags::Cmd=``)::Cmd
    testenv = abspath(pkgdir, "test")
    isfile(joinpath(testenv, "Project.toml")) ||
        error("SelectiveTests: no test environment at $testenv")
    return `$(_julia()) $flags --project=$testenv $_RUN_FILES $testenv $(abspath.(pkgdir, files))`
end

"""
    run_selected(pkgdir, files; verbose=false) -> true

Run exactly `files` (repo-relative test paths) in-process through
TestItemRunner's filename filter. Needs a `TestItemSuite`; throws the
underlying test failure like `@run_package_tests` does. Also throws when
`files` is empty or one of them holds no test item, so a run that tested
nothing never counts as a pass.
"""
function run_selected(pkgdir::AbstractString, files::Vector{String}; verbose::Bool=false)::Bool
    detect_suite(pkgdir) == TestItemSuite ||
        error("SelectiveTests: run_selected needs a TestItemSuite")
    _run_files(joinpath(pkgdir, "test"), joinpath.(pkgdir, files); verbose=verbose)
    return true
end

"""
    run_selection_subprocess(pkgdir, files; timeout=600, offline=false) -> (exitcode, output)

Run exactly `files` in a fresh `julia --project=test` process (the shape a
web server uses: no in-process test state). Returns the exit code and the
captured output. The code is 0 only when every file ran and passed; it is 124
after `timeout` seconds and 128 + n when signal n ended the run. The child
inherits the caller's environment; `offline=true` also sets `JULIA_PKG_OFFLINE`.
"""
function run_selection_subprocess(pkgdir::AbstractString, files::Vector{String};
                                  timeout::Real=600, offline::Bool=false)::Tuple{Int,String}
    detect_suite(pkgdir) == TestItemSuite ||
        error("SelectiveTests: run_selection_subprocess needs a TestItemSuite")
    cmd = _runner_cmd(pkgdir, files)
    env = offline ? ["JULIA_PKG_OFFLINE" => "true"] : Pair{String,String}[]
    # A file, not a pipe: a process the tests left behind would hold a pipe
    # open and keep the run waiting past its timeout.
    return mktemp() do path, io
        code = _run_child(cmd; dir=pkgdir, env=env, out=io, err=io, timeout=timeout)
        code == _TIMEOUT_EXIT && println(io, "SelectiveTests: stopped after $(timeout)s")
        close(io)
        return code, read(path, String)
    end
end

end # module
