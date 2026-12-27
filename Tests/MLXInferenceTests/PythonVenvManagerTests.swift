import Foundation
import Testing
@testable import MLXInference

@Suite("PythonVenvManager Tests")
struct PythonVenvManagerTests {

    @Test func buildCreateCommandsPrefersUVAndSupportsIncludeVLM() throws {
        let venvDir = URL(fileURLWithPath: "/tmp/mlx_test_venv")
        let uvURL = URL(fileURLWithPath: "/opt/homebrew/bin/uv")
        let pyURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3")

        let steps = try PythonVenvManager.buildCreateCommands(
            venvDirectory: venvDir,
            uvURL: uvURL,
            basePythonURL: pyURL,
            includeVLM: true
        )
        #expect(steps.count == 2)
        #expect(steps[0].executableURL == uvURL)
        #expect(steps[0].arguments.contains("venv"))
        #expect(steps[1].arguments.contains("mlx"))
        #expect(steps[1].arguments.contains("mlx-lm"))
        #expect(steps[1].arguments.contains("mlx-vlm"))
    }

    @Test func buildCreateCommandsFallsBackToStdlibVenv() throws {
        let venvDir = URL(fileURLWithPath: "/tmp/mlx_test_venv_stdlib")
        let pyURL = URL(fileURLWithPath: "/usr/bin/python3")

        let steps = try PythonVenvManager.buildCreateCommands(
            venvDirectory: venvDir,
            uvURL: nil,
            basePythonURL: pyURL,
            includeVLM: false
        )
        #expect(steps.count == 2)
        #expect(steps[0].executableURL == pyURL)
        #expect(steps[0].arguments == ["-m", "venv", "--clear", venvDir.path])
        #expect(steps[1].arguments.contains("mlx-lm"))
        #expect(!steps[1].arguments.contains("mlx-vlm"))
    }
}
