# The command line of a package's test/runtests.jl: run the chosen test items,
# or list them, and refuse a choice that would test nothing.

"""
    run_test_items(args=ARGS; root, kwargs...)

Run the test items of the package at `root` that the command line `args` selects;
without arguments, all of them. A complete `test/runtests.jl` is

```julia
using SelectiveTests
run_test_items(; root=dirname(@__DIR__))
```

| Argument | Selects items |
|---|---|
| `--file=<path>` | in this file, relative to `root` |
| `--name=<name>` | with this name |
| `--tag=<tag>` | with this tag |
| `--skip-tag=<tag>` | without this tag |
| `--test-item=<file>::<name>` | with this exact key |
| `--list` | prints the keys of the selected items and runs none |

`--name value` works like `--name=value`. A repeated argument adds alternatives,
different arguments narrow each other.

Before any item runs, an `ArgumentError` refuses unknown arguments, a file, name,
tag or key that no item has, and a selection without items, also with `--list`.
Failing tests throw as they do from `@run_package_tests`.

Keywords for what differs between packages:

- `item_flag="--test-item"`: the argument for exact keys, such as `"--htmxo-test"`.
- `matches=(==)`: `matches(text, value)` compares a file or name with an argument;
  `contains` selects by a part of it.
- `tags=any`: with `all`, an item needs every `--tag`.
- `skip=item -> nothing`: return a reason, as a string, for an item that cannot run
  here. The reason is reported when nothing else is selected.
- `verbose`, `failfast` and `testset` are passed to TestItemRunner.
"""
function run_test_items(args=ARGS; root::AbstractString,
                        item_flag::AbstractString="--test-item",
                        matches::Function=(==), tags::Function=any,
                        skip::Function=item -> nothing,
                        testset=TestItemRunner.Test.DefaultTestSet, kwargs...)
    values, others = _take_flags(args, ("--file", "--name", "--tag", "--skip-tag", item_flag))
    list = "--list" in others
    unknown = filter(!=("--list"), others)
    isempty(unknown) || throw(ArgumentError(
        "SelectiveTests: unknown argument(s): " * join(unknown, " ")))
    for (flag, given) in values
        any(isempty, given) && throw(ArgumentError("SelectiveTests: empty value for $flag"))
    end
    map!(file -> replace(file, '\\' => '/'), values["--file"], values["--file"])

    unmatched = Set("$flag=$value" for flag in ("--file", "--name", "--tag")
                                   for value in values[flag])
    skipped = Dict{String,String}()
    function allowed(item)
        key = item_key(item; root=root)
        # Test every value, not only up to the first hit: each must match some item.
        function hits(test, flag)
            map(values[flag]) do value
                hit = test(value)
                hit && delete!(unmatched, "$flag=$value")
                return hit
            end
        end
        has_tag(tag) = Symbol(lstrip(tag, ':')) in item.tags
        files = hits(file -> matches(first(_item_parts(key)), file), "--file")
        names = hits(name -> matches(item.name, name), "--name")
        tagged = hits(has_tag, "--tag")
        (isempty(files) || any(files)) && (isempty(names) || any(names)) &&
            (isempty(tagged) || tags(tagged)) && !any(has_tag, values["--skip-tag"]) ||
            return false
        reason = skip(item)
        reason === nothing || (skipped[key] = reason)
        return reason === nothing
    end
    selection = ExactSelection(values[item_flag]; root=root, filter=allowed)

    function check()
        isempty(unmatched) || throw(ArgumentError(
            "SelectiveTests: no test item matches " * join(sort!(collect(unmatched)), ", ")))
        validate_selection(selection; require_selected=false)
        reasons = unique!(sort!([reason for (key, reason) in skipped
                                 if isempty(selection.requested) || key in selection.requested]))
        isempty(selection.selected) && !isempty(reasons) && throw(ArgumentError(
            "SelectiveTests: every selected test item is skipped: " * join(reasons, "; ")))
        validate_selection(selection; require_selected=any(!isempty, Base.values(values)))
    end
    # TestItemRunner filters all items, creates its root testset, and only then
    # runs the first item. So the first testset is the last moment to refuse.
    checked = Ref(false)
    function checked_testset(name; options...)
        checked[] || check()
        checked[] = true
        return testset(name; options...)
    end
    TestItemRunner.run_tests(root; filter=item -> selection(item) && !list,
                             testset=checked_testset, kwargs...)
    list && foreach(println, sort!(collect(selection.selected)))
    return nothing
end
