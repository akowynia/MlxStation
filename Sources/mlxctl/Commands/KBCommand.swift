import Foundation
import ArgumentParser

public struct KBCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "kb",
        abstract: "Manage local RAG knowledge base collections and hybrid search.",
        subcommands: [
            KBCreateCommand.self,
            KBAddCommand.self,
            KBListCommand.self,
            KBQueryCommand.self,
            KBRemoveCommand.self
        ],
        defaultSubcommand: KBListCommand.self
    )

    public init() {}
}

public struct KBCreateCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create a new knowledge base collection."
    )

    @Argument(help: "Unique collection name.")
    public var name: String

    @Option(name: .long, help: "Optional collection description.")
    public var description: String = ""

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress, apiKey: apiKey)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let created = try await client.createKBCollection(name: name, description: description)
            print(ANSIColor.colorize("Created collection '\(created.name)' (id: \(created.id)).", color: .green))
        } catch {
            print(ANSIColor.colorize("Error creating collection: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct KBAddCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Index a document (PDF, Markdown, code, or text) into a collection."
    )

    @Argument(help: "Target collection name or ID.")
    public var collection: String

    @Argument(help: "Path to the file to index.")
    public var filePath: String

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress, apiKey: apiKey)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        let fileURL = URL(fileURLWithPath: filePath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            print(ANSIColor.colorize("File not found.", color: .red))
            throw ExitCode(1)
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attrs[.size] as? Int64) ?? 0
            let ext = fileURL.pathExtension.lowercased()
            let filename = fileURL.lastPathComponent

            let result: DaemonAPIClient.KBIngestResultDTO
            if size <= 10 * 1024 * 1024 {
                let data = try Data(contentsOf: fileURL)
                if ext == "pdf" {
                    result = try await client.addKBDocument(
                        collectionIdOrName: collection,
                        filename: filename,
                        contentBase64: data.base64EncodedString()
                    )
                } else if let text = String(data: data, encoding: .utf8) {
                    result = try await client.addKBDocument(
                        collectionIdOrName: collection,
                        filename: filename,
                        content: text
                    )
                } else {
                    result = try await client.addKBDocument(
                        collectionIdOrName: collection,
                        filename: filename,
                        contentBase64: data.base64EncodedString()
                    )
                }
            } else {
                result = try await client.addKBDocument(
                    collectionIdOrName: collection,
                    filename: filename,
                    path: fileURL.path
                )
            }

            print(ANSIColor.colorize("Indexed '\(result.filename)' [\(result.status)] (\(result.chunkCount) chunks).", color: .green))
        } catch {
            print(ANSIColor.colorize("Error indexing document: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct KBListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List all knowledge base collections."
    )

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress, apiKey: apiKey)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let collections = try await client.listKBCollections()
            guard !collections.isEmpty else {
                print("No knowledge base collections found.")
                return
            }

            let headers = ["NAME", "ID", "DOCS", "CHUNKS", "DESCRIPTION"]
            let rows: [[String]] = collections.map { col in
                [col.name, col.id, "\(col.documentCount)", "\(col.chunkCount)", col.description]
            }
            print(TableRenderer.render(headers: headers, rows: rows))
        } catch {
            print(ANSIColor.colorize("Error listing collections: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct KBQueryCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "query",
        abstract: "Run a hybrid search query (FTS5 + vector RRF) against a collection."
    )

    @Argument(help: "Target collection name or ID.")
    public var collection: String

    @Argument(help: "Search query text.")
    public var query: String

    @Option(name: .long, help: "Maximum number of results to return.")
    public var topK: Int = 5

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress, apiKey: apiKey)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            let hits = try await client.queryKBCollection(collectionIdOrName: collection, query: query, topK: topK)
            guard !hits.isEmpty else {
                print("No matching chunks found.")
                return
            }

            let headers = ["#", "FILE", "HEADING", "RRF", "SNIPPET"]
            let rows: [[String]] = hits.enumerated().map { (idx, hit) in
                [
                    "\(idx + 1)",
                    hit.filename,
                    hit.heading ?? "-",
                    String(format: "%.4f", hit.rrfScore),
                    String(hit.snippet.prefix(80))
                ]
            }
            print(TableRenderer.render(headers: headers, rows: rows))
        } catch {
            print(ANSIColor.colorize("Error querying collection: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}

public struct KBRemoveCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "rm",
        abstract: "Delete a knowledge base collection and its indexed chunks."
    )

    @Argument(help: "Target collection name or ID.")
    public var collection: String

    @Option(name: .long, help: "Daemon host address (default: http://127.0.0.1:11434).")
    public var host: String?

    @Option(name: .long, help: "Daemon port (default: 11434 or MLX_PORT).")
    public var port: Int?

    @Option(name: .long, help: "Bearer API key (or set MLX_STATION_API_KEY).")
    public var apiKey: String?

    public init() {}

    public func run() async throws {
        let hostAddress = try DaemonHostResolver.resolve(host: host, port: port)
        let client = DaemonAPIClient(host: hostAddress, apiKey: apiKey)

        guard await client.ping() else {
            print(DaemonConnectionError.daemonNotRunning(host: hostAddress).localizedDescription)
            throw ExitCode(2)
        }

        do {
            try await client.deleteKBCollection(idOrName: collection)
            print(ANSIColor.colorize("Deleted collection '\(collection)'.", color: .green))
        } catch {
            print(ANSIColor.colorize("Error deleting collection: \(error.localizedDescription)", color: .red))
            throw ExitCode(1)
        }
    }
}
