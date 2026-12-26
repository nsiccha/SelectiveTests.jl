# SelectiveTests.jl

A command line for TestItemRunner suites, exact selection of single test items,
and a runner for tests that need a server in its own process.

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

Repeated selectors add alternatives, and different selectors narrow each other.
Repeating `--skip-tag` excludes items with **any** of those tags. Every tag
named by `--tag` or `--skip-tag` must appear on at least one item in the suite.
For example, `--file=test/example.jl --skip-tag=slow` is valid even if only
another file has slow tests.

A misspelled argument, file, name, tag or key fails before any item runs,
including with `--list`. A selection that leaves no items also fails.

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

Julia 1.6 remains supported.

## Development

Resolve the package's test environment, then run its TestItemRunner entry point:

```sh
julia --project=test -e 'using Pkg; Pkg.develop(path=pwd()); Pkg.instantiate()'
julia --project=test test/runtests.jl
```

The same entry point accepts the arguments above for focused checks. The exact-item
contract tests include real child processes to verify nonzero failures and
captured test/catalog output.
