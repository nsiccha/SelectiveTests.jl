using TestItemRunner, SelectiveTests

selection = ExactSelection(parse_item_keys(ARGS); root=dirname(@__DIR__))
@run_package_tests filter=selection
validate_selection(selection)
