import Testing
import Foundation
import ArgumentParser
@testable import mlxctl

@Suite("CLI Argument Parsing Tests")
struct ArgumentParsingTests {

    @Test("MLXControlCommand default subcommand is ListCommand")
    func testRootCommandDefaultSubcommand() throws {
        let command = try MLXControlCommand.parseAsRoot([])
        #expect(command is ListCommand)
    }

    @Test("Subcommands parse host flag")
    func testSubcommandsHostFlag() throws {
        let listCmd = try ListCommand.parse(["--host", "http://192.168.1.100:11434"])
        #expect(listCmd.host == "http://192.168.1.100:11434")

        let runCmd = try RunCommand.parse(["qwen2.5-coder-32b", "--host", "http://192.168.1.100:11434"])
        #expect(runCmd.host == "http://192.168.1.100:11434")
    }

    @Test("RunCommand parses model and prompt with options")
    func testRunCommandParsing() throws {
        let command = try MLXControlCommand.parseAsRoot([
            "run", "qwen2.5-coder-32b",
            "Napisz funkcję w Swift",
            "--temperature", "0.7",
            "--max-tokens", "2048",
            "--system", "Jesteś ekspertem Swift"
        ])

        let runCmd = try #require(command as? RunCommand)
        #expect(runCmd.model == "qwen2.5-coder-32b")
        #expect(runCmd.prompt == "Napisz funkcję w Swift")
        #expect(runCmd.temperature == 0.7)
        #expect(runCmd.maxTokens == 2048)
        #expect(runCmd.system == "Jesteś ekspertem Swift")
    }

    @Test("RunCommand parses without prompt for REPL mode")
    func testRunCommandREPLMode() throws {
        let command = try MLXControlCommand.parseAsRoot(["run", "deepseek-coder"])
        let runCmd = try #require(command as? RunCommand)
        #expect(runCmd.model == "deepseek-coder")
        #expect(runCmd.prompt == nil)
    }

    @Test("PullCommand parses repository and optional flags")
    func testPullCommandParsing() throws {
        let command = try MLXControlCommand.parseAsRoot([
            "pull", "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            "--storage", "nvme-fast",
            "--engine", "swift"
        ])

        let pullCmd = try #require(command as? PullCommand)
        #expect(pullCmd.model == "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit")
        #expect(pullCmd.storage == "nvme-fast")
        #expect(pullCmd.engine == "swift")
    }

    @Test("ListCommand works via 'ls' and 'list' aliases")
    func testListCommandAliases() throws {
        let cmd1 = try MLXControlCommand.parseAsRoot(["ls"])
        #expect(cmd1 is ListCommand)

        let cmd2 = try MLXControlCommand.parseAsRoot(["list"])
        #expect(cmd2 is ListCommand)
    }

    @Test("ProcessCommand parses --stop flag")
    func testProcessCommandStopFlag() throws {
        let cmd1 = try MLXControlCommand.parseAsRoot(["ps"])
        let ps1 = try #require(cmd1 as? ProcessCommand)
        #expect(ps1.stop == false)

        let cmd2 = try MLXControlCommand.parseAsRoot(["ps", "--stop"])
        let ps2 = try #require(cmd2 as? ProcessCommand)
        #expect(ps2.stop == true)
    }

    @Test("RemoveCommand parses model and confirmation flags")
    func testRemoveCommandParsing() throws {
        let cmd1 = try MLXControlCommand.parseAsRoot(["rm", "qwen2.5"])
        let rm1 = try #require(cmd1 as? RemoveCommand)
        #expect(rm1.model == "qwen2.5")
        #expect(rm1.yes == false)

        let cmd2 = try MLXControlCommand.parseAsRoot(["rm", "qwen2.5", "-y"])
        let rm2 = try #require(cmd2 as? RemoveCommand)
        #expect(rm2.yes == true)

        let cmd3 = try MLXControlCommand.parseAsRoot(["rm", "qwen2.5", "--yes"])
        let rm3 = try #require(cmd3 as? RemoveCommand)
        #expect(rm3.yes == true)
    }

    @Test("StatsCommand parses time filters")
    func testStatsCommandParsing() throws {
        let command = try MLXControlCommand.parseAsRoot([
            "stats",
            "--days", "7"
        ])

        let statsCmd = try #require(command as? StatsCommand)
        #expect(statsCmd.days == 7)
        #expect(statsCmd.today == false)

        let todayCmd = try MLXControlCommand.parseAsRoot(["stats", "--today"])
        let statsToday = try #require(todayCmd as? StatsCommand)
        #expect(statsToday.today == true)
    }

    @Test("StorageCommand subcommands parse correctly")
    func testStorageCommandParsing() throws {
        let listCmd = try MLXControlCommand.parseAsRoot(["storage", "list"])
        #expect(listCmd is StorageListCommand)

        let addCmd = try MLXControlCommand.parseAsRoot([
            "storage", "add", "/Volumes/SSD/models",
            "--alias", "external-ssd",
            "--default"
        ])
        let storageAdd = try #require(addCmd as? StorageAddCommand)
        #expect(storageAdd.path == "/Volumes/SSD/models")
        #expect(storageAdd.alias == "external-ssd")
        #expect(storageAdd.default == true)

        let defCmd = try MLXControlCommand.parseAsRoot(["storage", "set-default", "external-ssd"])
        let storageDef = try #require(defCmd as? StorageSetDefaultCommand)
        #expect(storageDef.alias == "external-ssd")
    }

    @Test("BenchmarkCommand parses model, suite, iterations and --list flag")
    func testBenchmarkCommandParsing() throws {
        let runCmd = try MLXControlCommand.parseAsRoot([
            "benchmark", "mlx-community/gemma-4-e2b-it-4bit",
            "--suite", "coding",
            "--iterations", "3",
            "--max-tokens", "256"
        ])
        let benchRun = try #require(runCmd as? BenchmarkCommand)
        #expect(benchRun.model == "mlx-community/gemma-4-e2b-it-4bit")
        #expect(benchRun.suite == "coding")
        #expect(benchRun.iterations == 3)
        #expect(benchRun.maxTokens == 256)
        #expect(benchRun.list == false)

        let listCmd = try MLXControlCommand.parseAsRoot(["benchmark", "--list"])
        let benchList = try #require(listCmd as? BenchmarkCommand)
        #expect(benchList.list == true)
        #expect(benchList.model == nil)
    }

    @Test("IntegrateCommand parses targets and generates valid snippets")
    func testIntegrateCommandParsingAndSnippets() throws {
        let cmd = try MLXControlCommand.parseAsRoot([
            "integrate", "claude-code",
            "--alias", "coder",
            "--host", "http://127.0.0.1:11434/"
        ])
        let integrate = try #require(cmd as? IntegrateCommand)
        #expect(integrate.target == .claudeCode)
        #expect(integrate.alias == "coder")

        let claudeSnippet = IntegrateCommand.generateSnippet(
            target: .claudeCode,
            host: "http://127.0.0.1:11434/",
            alias: "coder",
            apiKey: "mlx-local"
        )
        #expect(claudeSnippet.contains("ANTHROPIC_BASE_URL=\"http://127.0.0.1:11434\""))
        #expect(claudeSnippet.contains("ANTHROPIC_MODEL=\"coder\""))

        let cursorSnippet = IntegrateCommand.generateSnippet(
            target: .cursor,
            host: "http://127.0.0.1:11434",
            alias: "fast",
            apiKey: "mlx-local"
        )
        #expect(cursorSnippet.contains("http://127.0.0.1:11434/v1"))
        #expect(cursorSnippet.contains("\"model\": \"fast\""))

        let zedSnippet = IntegrateCommand.generateSnippet(
            target: .zed,
            host: "http://127.0.0.1:11434",
            alias: "vision",
            apiKey: "mlx-local"
        )
        #expect(zedSnippet.contains("openai_compatible"))
        #expect(zedSnippet.contains("\"name\": \"vision\""))

        let clineSnippet = IntegrateCommand.generateSnippet(
            target: .cline,
            host: "ftp://evil.example",
            alias: "default",
            apiKey: "mlx-local"
        )
        #expect(clineSnippet.contains("http://127.0.0.1:11434/v1"))
        #expect(clineSnippet.contains("\"openAiModelId\": \"default\""))
    }

    @Test("KBCommand subcommands parse create, add, list, query, and rm")
    func testKBCommandParsing() throws {
        let createCmd = try MLXControlCommand.parseAsRoot(["kb", "create", "docs", "--description", "Local notes"])
        let create = try #require(createCmd as? KBCreateCommand)
        #expect(create.name == "docs")
        #expect(create.description == "Local notes")

        let addCmd = try MLXControlCommand.parseAsRoot(["kb", "add", "docs", "notes.md"])
        let add = try #require(addCmd as? KBAddCommand)
        #expect(add.collection == "docs")
        #expect(add.filePath == "notes.md")

        let listCmd = try MLXControlCommand.parseAsRoot(["kb", "list"])
        #expect(listCmd is KBListCommand)

        let queryCmd = try MLXControlCommand.parseAsRoot(["kb", "query", "docs", "hybrid search", "--top-k", "3"])
        let query = try #require(queryCmd as? KBQueryCommand)
        #expect(query.collection == "docs")
        #expect(query.query == "hybrid search")
        #expect(query.topK == 3)

        let rmCmd = try MLXControlCommand.parseAsRoot(["kb", "rm", "docs"])
        let rm = try #require(rmCmd as? KBRemoveCommand)
        #expect(rm.collection == "docs")
    }

    @Test("ServiceCommand subcommands parse install, uninstall, and status")
    func testServiceCommandParsing() throws {
        let installCmd = try MLXControlCommand.parseAsRoot(["service", "install", "--port", "12345", "--expose"])
        let install = try #require(installCmd as? ServiceInstallCommand)
        #expect(install.port == 12345)
        #expect(install.expose == true)

        let uninstallCmd = try MLXControlCommand.parseAsRoot(["service", "uninstall"])
        #expect(uninstallCmd is ServiceUninstallCommand)

        let statusCmd = try MLXControlCommand.parseAsRoot(["service", "status"])
        #expect(statusCmd is ServiceStatusCommand)

        let plistData = try ServiceInstallCommand.buildPlistData(
            executablePath: "/usr/local/bin/MLXStation",
            port: 12345,
            expose: true
        )
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )
        #expect(plist["Label"] as? String == "com.mlxstation.daemon")
        let args = try #require(plist["ProgramArguments"] as? [String])
        #expect(args.contains("--headless"))
        #expect(args.contains("--expose"))
    }

    @Test("DaemonHostResolver and subcommands resolve --port and MLX_PORT")
    func testPortOptionAndHostResolution() throws {
        let listCmd = try ListCommand.parse(["--port", "18080"])
        #expect(listCmd.port == 18080)

        let integrateCmd = try IntegrateCommand.parse(["cursor", "--port", "19090"])
        #expect(integrateCmd.port == 19090)

        #expect(try DaemonHostResolver.resolve(host: nil, port: nil, environment: [:]) == "http://127.0.0.1:11434")
        #expect(try DaemonHostResolver.resolve(host: nil, port: 18080, environment: [:]) == "http://127.0.0.1:18080")
        #expect(try DaemonHostResolver.resolve(host: nil, port: nil, environment: ["MLX_PORT": "19090"]) == "http://127.0.0.1:19090")
        #expect(try DaemonHostResolver.resolve(host: "http://192.168.1.10:11434", port: 22222, environment: [:]) == "http://192.168.1.10:22222")
        #expect(try DaemonHostResolver.resolve(host: "http://192.168.1.10:11434", port: nil, environment: ["MLX_PORT": "19090"]) == "http://192.168.1.10:11434")

        #expect(throws: ValidationError.self) {
            _ = try DaemonHostResolver.resolve(host: nil, port: 0, environment: [:])
        }
        #expect(throws: ValidationError.self) {
            _ = try DaemonHostResolver.resolve(host: nil, port: nil, environment: ["MLX_PORT": "abc"])
        }
    }
}
