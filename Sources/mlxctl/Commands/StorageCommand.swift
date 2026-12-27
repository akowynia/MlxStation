import Foundation
import ArgumentParser

public struct StorageCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "storage",
        abstract: "Manage multi-disk storage pools and volumes for model storage.",
        subcommands: [
            StorageListCommand.self,
            StorageAddCommand.self,
            StorageSetDefaultCommand.self
        ],
        defaultSubcommand: StorageListCommand.self
    )

    public init() {}
}

public struct StorageListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List all registered storage pools and their available capacity."
    )

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let pools = try await client.listStorage()
            guard !pools.isEmpty else {
                print("Brak zarejestrowanych pul pamięci masowej.")
                return
            }

            let headers = ["ALIAS", "DOMYŚLNY", "ŚCIEŻKA", "SYSTEM", "WOLNE / CAŁKOWITE", "STATUS"]
            let rows: [[String]] = pools.map { p in
                let defaultStr = p.isDefault ? ANSIColor.colorize("TAK", color: .green, bold: true) : "NIE"
                let spaceStr = "\(TableRenderer.formatBytes(p.freeSpaceBytes)) / \(TableRenderer.formatBytes(p.totalSpaceBytes))"
                let statusStr = p.isAvailable ? ANSIColor.colorize("Dostępny", color: .green) : ANSIColor.colorize("Niedostępny", color: .red)
                return [p.alias, defaultStr, p.path, p.fileSystem, spaceStr, statusStr]
            }

            print(TableRenderer.render(headers: headers, rows: rows))
        } catch {
            print(ANSIColor.colorize("Błąd pobierania listy pul storage: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct StorageAddCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Register a directory or external volume as a model storage pool."
    )

    @Argument(help: "Absolute path to the storage directory.")
    public var path: String

    @Option(name: .long, help: "Unique human-readable alias for this volume (e.g. nvme-fast).")
    public var alias: String

    @Flag(name: .long, help: "Mark this storage pool as the default volume for downloads.")
    public var `default`: Bool = false

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let pool = try await client.addStorage(path: path, alias: alias, isDefault: self.default)
            print(ANSIColor.colorize("Pomyślnie zarejestrowano pulę storage '\(pool.alias)' (ścieżka: \(pool.path)).", color: .green))
        } catch {
            print(ANSIColor.colorize("Błąd rejestracji puli storage: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct StorageSetDefaultCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "set-default",
        abstract: "Set an existing storage pool as default volume for new downloads."
    )

    @Argument(help: "Alias of the storage pool to set as default.")
    public var alias: String

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let success = try await client.setDefaultStorage(alias: alias)
            if success {
                print(ANSIColor.colorize("Pula '\(alias)' została ustawiona jako domyślna.", color: .green))
            } else {
                print(ANSIColor.colorize("Nie znaleziono puli o aliasie '\(alias)'.", color: .yellow))
                throw ExitCode(1)
            }
        } catch {
            print(ANSIColor.colorize("Błąd ustawiania domyślnej puli: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
