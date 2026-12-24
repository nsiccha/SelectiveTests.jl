"""
    item_key(filename, name; root) -> String
    item_key(item; root) -> String

Identify a TestItemRunner item as `relative/file.jl::name`. Relative filenames
are resolved against `root`, absolute filenames are made relative to it, and
the file part uses forward slashes. The name is preserved verbatim (including
any `::` or backslashes). `item` must expose `filename` and `name` properties.
"""
function item_key(filename::AbstractString, name::AbstractString; root::AbstractString)
    file = replace(String(filename), '\\' => '/')
    base = abspath(root)
    path = isabspath(file) ? file : joinpath(base, file)
    return replace(relpath(path, base), '\\' => '/') * "::" * name
end

item_key(item; root::AbstractString) = item_key(string(item.filename), item.name; root=root)

function _item_parts(key::AbstractString)
    parts = split(key, "::"; limit=2)
    length(parts) == 2 && !isempty(parts[1]) && !isempty(parts[2]) ||
        throw(ArgumentError("SelectiveTests: expected a nonempty file::name item key, got $(repr(key))"))
    return parts
end

_item_key(key::AbstractString, root::AbstractString) = item_key(_item_parts(key)...; root=root)

"""
    parse_item_keys(args; flag="--test-item") -> Vector{String}

Collect repeated `--test-item=file::name` or `--test-item file::name` arguments.
Pass `flag="--htmxo-test"` for that adapter's protocol. Unrelated arguments
are ignored and `args` is never modified. Missing/empty/malformed values
throw `ArgumentError`; duplicates are retained and `ExactSelection` deduplicates
them. Only the file part is normalized when constructing the selection.
"""
function parse_item_keys(args; flag::AbstractString="--test-item")
    isempty(flag) && throw(ArgumentError("SelectiveTests: flag must not be empty"))
    keys = _take_flags(args, (flag,); value="file::name value")[1][flag]
    foreach(_item_parts, keys)
    return keys
end

# Take every `flag=value` and `flag value` out of `args`: return the values of
# each of `flags`, and the arguments that belong to none of them.
function _take_flags(args, flags; value::AbstractString="value")
    values = Dict{String,Vector{String}}(flag => String[] for flag in flags)
    others = String[]
    pending = nothing
    for arg in args
        parts = split(arg, '='; limit=2)
        if pending !== nothing
            startswith(arg, "--") && break
            push!(values[pending], arg)
            pending = nothing
        elseif !haskey(values, parts[1])
            push!(others, arg)
        elseif length(parts) == 1
            pending = String(arg)
        else
            push!(values[parts[1]], parts[2])
        end
    end
    pending === nothing ||
        throw(ArgumentError("SelectiveTests: missing $value for $pending"))
    return values, others
end

_all_items(item) = true

"""
    ExactSelection(keys=String[]; root, filter=item -> true)

A callable TestItemRunner `filter` for exact item keys. With no keys it allows
the full suite, subject to the supplied package-local `filter`. Otherwise it
intersects exact keys with that filter. The local filter is called for EVERY
discovered item, so it can also maintain name/tag/environment tallies.

The selection owns three sets of canonical keys: `requested`, `discovered`,
and `selected`. These are available for inspection/catalog output; callers
should not mutate them. Input keys are copied. Use a fresh selection per
discovery/run, and call [`validate_selection`](@ref) afterwards.

For catalog mode pass `item -> (selection(item); false)` to the runner: it
discovers and records the selection without executing items. The package
chooses discovery scope, setup, list output and additional filter validation.
This tally is intended for TestItemRunner's serial discovery callback.
"""
struct ExactSelection{F}
    root::String
    requested::Set{String}
    discovered::Set{String}
    selected::Set{String}
    filter::F
end

function ExactSelection(keys=String[]; root::AbstractString, filter=_all_items)
    base = abspath(root)
    requested = Set{String}(_item_key(key, base) for key in keys)
    return ExactSelection(base, requested, Set{String}(), Set{String}(), filter)
end

function (selection::ExactSelection)(item)
    key = item_key(item; root=selection.root)
    push!(selection.discovered, key)
    allowed = selection.filter(item)::Bool
    chosen = allowed && (isempty(selection.requested) || key in selection.requested)
    chosen && push!(selection.selected, key)
    return chosen
end

"""
    validate_selection(selection; require_selected=!isempty(selection.requested))

Throw `ArgumentError` for requested keys absent from the discovered catalog,
or when `require_selected` is true and no item survived the combined filters.
Returns `nothing` on success. A known key excluded by a local filter is not
unknown; a nonempty intersection may legitimately exclude some requested keys.
Set `require_selected=true` when another explicit selector (name/tag/file)
must also refuse an empty result. An unfiltered empty suite remains valid.

Call this after TestItemRunner's discovery/run, including in list mode. An
uncaught validation error makes a command-line runner exit nonzero. This does
not catch test failures or alter their output; TestItemRunner remains the engine.
"""
function validate_selection(selection::ExactSelection;
                            require_selected::Bool=!isempty(selection.requested))
    missing = setdiff(selection.requested, selection.discovered)
    isempty(missing) || throw(ArgumentError(
        "SelectiveTests: unknown item key(s): " * join(sort!(collect(missing)), ", ")))
    require_selected && isempty(selection.selected) && throw(ArgumentError(
        "SelectiveTests: the requested selection matched zero tests"))
    return nothing
end
