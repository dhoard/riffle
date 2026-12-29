const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const mod = b.addModule("riffle", .{
        .root_source_file = b.path("src/riffle.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "riffle", .module = mod }},
    });
    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run unit and contract tests");
    test_step.dependOn(&run_tests.step);

    const lang_mod = b.createModule(.{
        .root_source_file = b.path("src/run_conformance.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "riffle", .module = mod }},
    });
    const lang_exe = b.addExecutable(.{ .name = "run-conformance", .root_module = lang_mod });
    const run_lang = b.addRunArtifact(lang_exe);
    run_lang.has_side_effects = true;
    run_lang.setCwd(b.path("."));
    const lang_step = b.step("run-conformance", "Run the language conformance suite");
    lang_step.dependOn(&run_lang.step);
    const install_lang = b.addInstallArtifact(lang_exe, .{});
    b.getInstallStep().dependOn(&install_lang.step);

    const schema_mod = b.createModule(.{
        .root_source_file = b.path("src/run_schema_conformance.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "riffle", .module = mod }},
    });
    const schema_exe = b.addExecutable(.{ .name = "run-schema-conformance", .root_module = schema_mod });
    const run_schema = b.addRunArtifact(schema_exe);
    run_schema.has_side_effects = true;
    run_schema.setCwd(b.path("."));
    const schema_step = b.step("run-schema-conformance", "Run the schema conformance suite");
    schema_step.dependOn(&run_schema.step);
    const install_schema = b.addInstallArtifact(schema_exe, .{});
    b.getInstallStep().dependOn(&install_schema.step);
}
