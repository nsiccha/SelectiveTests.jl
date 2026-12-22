# SelectiveTests.jl

Affected-only test selection for Julia packages: given a git range, run the
tests that the change can reach, as far as names and recorded coverage show,
instead of the whole suite.

Includes reference and coverage-map selection, a command line for TestItemRunner
suites, and CLI-subprocess test/web runners.

## Choosing test items on the command line

A complete `test/runtests.jl`:

```julia
using SelectiveTests
run_test_items(; root=dirname(@__DIR__))
```

Without arguments it runs the whole suite. These arguments narrow it:

| Argument | Selects items |
|---|---|
| `--file=test/example.jl` | in this file |
| `--name="an item"` | with this name |
| `--tag=slow`, `--skip-tag=slow` | with or without this tag |
| `--test-item="test/example.jl::an item"` | with this exact key |
| `--list` | prints the keys of the selected items and runs none |

A repeated argument adds alternatives, different arguments narrow each other. A
misspelled argument, file, name, tag or key, and a selection without items, fail
before any item runs, also with `--list`.

Packages differ in a few points, which are keywords: `item_flag="--htmxo-test"` for
an HTMXObjects test catalog, `matches=contains` to select by part of a name or file,
`tags=all` to need every given tag, and `skip` to leave out items that cannot run
here, with a reason. `verbose`, `failfast` and `testset` go to TestItemRunner.

## Exact item selection in a runner of your own

A runner that needs other arguments can use the parts:

```julia
using TestItemRunner, SelectiveTests

selection = ExactSelection(parse_item_keys(ARGS); root=dirname(@__DIR__))
@run_package_tests filter=selection
validate_selection(selection)
```

Run the full suite with no selection arguments, one item with
`--test-item=test/example.jl::an item`, or a batch by repeating the flag.
Both `--test-item=value` and `--test-item value` work. Duplicate keys run the
item once. Quote arguments containing spaces in a shell.

For an HTMXObjects test catalog, use
`parse_item_keys(ARGS; flag="--htmxo-test")`. SelectiveTests has no HTMXObjects
dependency. Other flags are left to the package's adapter; parsing does not
modify `ARGS`. `run_test_items` is built on the same selection.

`item_key(filename, name; root)` (or `item_key(item; root)`) creates a key
with a file path relative to the chosen root and forward slashes. The name
is exact, including Unicode, backslashes, or `::`. Two items with the same
name in different files have different keys. Relative filenames are resolved
against `root`; absolute filenames and redundant path segments are normalized
to the same identity. Choose the root used by your catalog (which may differ
from the runner's discovery directory).

Keep package-specific name/tag/file and environment behavior in a local filter:

```julia
selection = ExactSelection(keys; root=package_root, filter=local_filter)
TestItemRunner.run_tests(test_directory; filter=selection)
validate_selection(selection; require_selected=any_explicit_selector)
```

The local filter is called for every discovered item, including items outside
the exact selection, so existing discovery tallies still work. Selection is the
intersection. `selection.requested`, `.discovered`, and `.selected` are owned
sets of canonical keys for inspection; do not mutate them. Construct a fresh
selection for each run. Its callback records serial discovery, as TestItemRunner
does; it does not provide synchronization for other concurrent callers.

For catalog mode, pass `item -> (selection(item); false)` to TestItemRunner,
then validate and print `sort!(collect(selection.selected))`. This discovers
the same items without executing their bodies. Package setup, list formatting,
other selector validation, and environment diagnostics remain with the adapter.

Validation always rejects unknown keys, including a batch mixing known and
unknown keys. An explicit exact selection that matches no item after local
filters also fails. With no keys an empty suite is allowed; pass
`require_selected=true` when another explicit selector must reject an empty
result. Known keys excluded by a local filter are not unknown, and a nonempty
intersection is valid even if it excludes some requested keys. Malformed or
empty flag values fail during parsing. Leave these errors uncaught for a nonzero
CLI exit. Validation after a run cannot undo test bodies already executed; to
validate before execution, do a discovery-only pass first. TestItemRunner keeps
its normal test failure and output behavior.

The existing `run_selected` and `run_selection_subprocess` APIs continue to
select entire files; exact selection is additive. Julia 1.6 remains supported.

## Development

Resolve the package's test environment, then run its TestItemRunner entry point:

```sh
julia --project=test -e 'using Pkg; Pkg.develop(path=pwd()); Pkg.instantiate()'
julia --project=test test/runtests.jl
```

The same entry point accepts the arguments above for focused checks. The exact-item
contract tests include real child processes to verify nonzero failures and
captured test/catalog output.

## Selecting by change

```julia
using SelectiveTests
changed = changed_files(".")           # HEAD~1..HEAD + uncommitted
sel = select_affected(".", changed)    # Selection(kind, files, reason, notes)
if sel.kind == :subset
    run_selected(".", sel.files)       # TestItemRunner suites, in-process
elseif sel.kind == :full
    @info sel.reason                   # narrowing failed: run the whole suite
end                                    # :none: nothing to run, see sel.notes
```

| Changed file | Selects |
|---|---|
| test file | itself, and the tests that use a setup it defines |
| test helper without tests of its own | the tests that use it, also through other helpers |
| `src/`, `ext/`, `deps/`, here or in a path dependency | tests that mention its file name or, with a map, execute it |
| project, manifest, preferences, artifacts and `JuliaTestItems.toml` files; the runner and its helpers | the whole suite |
| anything else | tests that mention its file name or its directory |

Modified source that no test mentions selects the whole suite, and so does any
other unmentioned file that package source reads. New files that no test
mentions, and files that neither tests nor source name, are skipped with a note
in `sel.notes`. The package may be a subdirectory of its repository.

`select_reference` reads names only. It misses a test that reaches a source file
without naming it, once another test does name that file. `build_map` closes this
gap for suites whose files run one at a time: it runs each test file under
coverage and stores the files it executed in `test/SelectiveTests-map.toml`,
which `select_affected` then adds. Tests that the map skipped, that failed while
measured, or that changed since are selected whenever package source changes.
Rebuild the map as the code moves.

A run counts as passed only when the selected tests ran. `run_selected` throws,
and `run_selection_subprocess` returns a nonzero code, for a failing test, an
empty selection, or a file without test items. The subprocess also returns 124
after its timeout and 128 + n when signal n ended it.
