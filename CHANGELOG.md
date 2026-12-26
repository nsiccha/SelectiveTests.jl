# Changelog

## 0.1.4

`run_test_items` now rejects each unknown `--skip-tag` before running or listing
tests. A tag found only outside the selected files or items is still valid.

## 0.1.3

Remove the selection of test files by changed files, which no package used:
`changed_files`, `select_reference`, `select_affected`, the coverage map
(`build_map`, `load_map`, `save_map`, `select_coverage`), `detect_suite`, and
their types.

Also remove `run_selected` and `run_selection_subprocess`, which ran such a
selection. To run single files, use `run_test_items` with `--file=<path>`.

## 0.1.2

`run_test_items` is a complete `test/runtests.jl`: it selects test items by
`--file`, `--name`, `--tag`, `--skip-tag` or exact key, or lists them with `--list`,
and refuses a selection that would test nothing before any item runs. It needs
TestItemRunner 1.3.

Runs that tested nothing no longer pass:

- `run_selection_subprocess` returned exit code 0 for a run that was killed or
  timed out. It now returns 128 + the signal, or 124 after its timeout.
- `run_selected` and `run_selection_subprocess` fail for an empty file list and
  for files without test items. `run_selected` also throws inside another
  testset on Julia 1.13.
- `with_server_subprocess` kills a server that ignores SIGTERM. The escalation
  named a signal constant that does not exist, so it silently did nothing.

Selections cover changes they used to miss:

- Extensions, build scripts and non-Julia files under `src/`, files that package
  source reads, and the source of path dependencies.
- Test helpers select the tests that use them, instead of only themselves.
- A mention of `audio.jl` no longer counts for `io.jl`, which hid that no test
  mentions it.
- Nested, versioned and `Julia`-prefixed environment files select the whole suite.
- `changed_files` reports paths relative to the package when that is a
  subdirectory of its repository, and reads non-ASCII names.
- `select_affected` adds the tests its coverage map cannot clear.

Also:

- Any file below a named directory selects the tests naming that directory. This
  replaces a rule that only knew `skills/<name>/`.
- `build_map` records extensions, path dependencies and test helpers as well. It
  no longer writes `.cov` files or deletes them from the package and the depot.
- Remove `cov_has_hits` and `collect_src_hits`, which read `.cov` files. Nothing
  uses them since `build_map` stopped writing such files.
- Child processes inherit the caller's environment everywhere, including one set
  on the server command.

## 0.1.1

- Add `item_key`, `parse_item_keys`, `ExactSelection`, and `validate_selection`
  for shared exact file/name selection through TestItemRunner, including repeated
  keys, package-local filters, catalog output, and unknown/empty selection errors.
- Preserve the existing file-selection APIs and Julia 1.6 compatibility.
- Add the MIT license.
