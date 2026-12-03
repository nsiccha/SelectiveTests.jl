@testitem "changelog matches package version" begin
    using TOML
    root = dirname(@__DIR__)
    version = TOML.parsefile(joinpath(root, "Project.toml"))["version"]
    heading = match(r"(?m)^## ([^\r\n]+)$", read(joinpath(root, "CHANGELOG.md"), String))
    @test heading !== nothing
    @test heading.captures[1] == version
end
