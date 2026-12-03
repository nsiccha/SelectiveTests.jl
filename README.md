# SelectiveTests.jl

Affected-only test selection for Julia packages: given a git range, run
exactly the tests that could observe the change — instead of the whole suite.

Includes reference and coverage-map selection, TestItemRunner file and exact
item filters, and CLI-subprocess test/web runners.

## Exact item selection

From version 0.1.1, a package's `test/runtests.jl` can use:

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
modify `ARGS`.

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

The same entry point accepts `--test-item` for focused checks. The exact-item
contract tests include real child processes to verify nonzero failures and
captured test/catalog output.

## Quick sketch

```julia
using SelectiveTests
detect_suite(".")                     # TestItemSuite | TestSetSuite | ...
ch = changed_files(".")               # HEAD~1..HEAD + uncommitted
sel = select_reference(".", ch)        # Selection(:subset, files, "", notes)
sel.kind == :full && run_everything() # narrowing failed; reason says why
sel.kind == :none && skip()           # provably unaffected
```

Selection is conservative throughout: unresolvable changes select everything,
and only provably-unaffected changes select nothing.
