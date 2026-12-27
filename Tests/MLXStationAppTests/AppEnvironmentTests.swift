import Testing
import Foundation
import Darwin
@testable import MLXStationApp
import MLXCore
import MLXHub
import MLXInference
import MLXServer

@Suite("App Environment State Tests")
struct AppEnvironmentTests {

    @Test("AppEnvironment initializes with default parameters in-memory")
    func testInitialization() async throws {
        let env = try await AppEnvironment.createDefault(inMemory: true)
        #expect(env.activeModel == nil)
        #expect(env.selectedContextLength == 32768)
        #expect(env.keepAliveDuration == 300)
        #expect(env.serverState.isRunning == false)
        #expect(env.autoDownloadUpdates == false)
    }

    @Test("Sidebar exposes only core local MLX views")
    func testSidebarItems() {
        let expected: [SidebarItem] = [
            .explorer,
            .downloads,
            .models,
            .chat,
            .knowledge,
            .training,
            .benchmarks,
            .inspector,
            .logs,
            .telemetry,
            .settings
        ]
        #expect(SidebarItem.allCases == expected)
        #expect(SidebarItem.visibleItems == expected)
    }

    @Test("Storage pool detects disconnected volume and sets warning banner")
    func testDisconnectedVolumeHandling() {
        let storageState = StoragePoolState()
        let missingPath = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent_nvme_\(UUID().uuidString)")
        let volume = StorageVolume(
            id: UUID(),
            path: missingPath,
            alias: "External NVMe",
            isDefault: false,
            totalSpaceBytes: 1_000_000_000,
            freeSpaceBytes: 500_000_000,
            isAvailable: true
        )

        storageState.updateVolumes([volume])
        storageState.recheckAvailability()

        #expect(storageState.disconnectedVolumeIds.contains(volume.id))
        #expect(storageState.isVolumeAvailable(id: volume.id) == false)
        #expect(storageState.warningBannerMessage != nil)
    }

    @Test("Model availability reflects storage volume status")
    func testModelAvailability() {
        let storageState = StoragePoolState()
        let volumeId = UUID()
        let missingPath = FileManager.default.temporaryDirectory.appendingPathComponent("missing_disk_\(UUID().uuidString)")
        let volume = StorageVolume(
            id: volumeId,
            path: missingPath,
            alias: "Missing Disk",
            isDefault: false,
            totalSpaceBytes: 500_000_000,
            freeSpaceBytes: 250_000_000,
            isAvailable: false
        )
        storageState.updateVolumes([volume])

        let model = RegisteredModelRecord(
            id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit",
            storagePoolId: volumeId,
            relativePath: "models/qwen",
            sizeBytes: 18_000_000_000
        )

        #expect(storageState.isVolumeAvailable(id: model.storagePoolId) == false)
    }

    @Test("Download state updates progress, marks completed and failed")
    func testDownloadStateTransitions() {
        let downloadState = ModelDownloadState()
        let modelId = "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit"

        #expect(downloadState.isDownloading(modelId: modelId) == false)

        let progress = DownloadProgress(
            modelId: modelId,
            totalBytes: 4_000_000_000,
            downloadedBytes: 1_000_000_000,
            currentSpeedBytesPerSecond: 25_000_000,
            currentFileName: "model.safetensors",
            fractionCompleted: 0.25
        )

        downloadState.updateProgress(progress)
        #expect(downloadState.isDownloading(modelId: modelId) == true)
        #expect(downloadState.progress(for: modelId)?.fractionCompleted == 0.25)

        downloadState.markCompleted(modelId: modelId)
        #expect(downloadState.isDownloading(modelId: modelId) == false)
        #expect(downloadState.completedModelIds.contains(modelId))

        // Failure handling
        let failModel = "mlx-community/Failed-Model"
        downloadState.markFailed(modelId: failModel, error: "Network timeout")
        #expect(downloadState.failedDownloads[failModel] == "Network timeout")
    }

    @Test("Context length and keep-alive duration updates work properly")
    func testContextAndKeepAliveUpdates() async throws {
        let env = try await AppEnvironment.createDefault(inMemory: true)
        env.updateContextLength(length: 65536)
        #expect(env.selectedContextLength == 65536)

        env.updateKeepAlive(duration: 900)
        #expect(env.keepAliveDuration == 900)

        env.updateKeepAlive(duration: 0)
        #expect(env.keepAliveDuration == 0)
    }

    @Test("Lifecycle manager callbacks synchronize activeModel and unload engine")
    func testLifecycleSynchronization() async throws {
        let env = try await AppEnvironment.createDefault(inMemory: true)
        await env.daemon.lifecycleManager.setOnUnloadRequired { _ in
            try? await env.engine.unloadModel()
            await MainActor.run {
                env.activeModel = nil
            }
        }
        await env.daemon.lifecycleManager.setOnStateChanged { state, modelId in
            await MainActor.run {
                switch state {
                case .ready(let readyId, _):
                    env.activeModel = modelId ?? readyId
                case .unloaded:
                    env.activeModel = nil
                default:
                    break
                }
            }
        }

        await env.daemon.lifecycleManager.finishLoading(modelId: "mlx-community/test-sync")
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(env.activeModel == "mlx-community/test-sync")

        try await env.daemon.lifecycleManager.evictCurrentModel()
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(env.activeModel == nil)

        await env.shutdown()
    }

    @Test("AppEnvironment respects portOverride and validates persisted server ports")
    func testServerPortConfigurationAndPersistence() async throws {
        let suiteName = "com.mlxstation.tests.port.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppEnvironment.persistedServerPort(defaults: defaults) == 11434)

        defaults.set(80, forKey: "serverPort")
        #expect(AppEnvironment.persistedServerPort(defaults: defaults) == 11434)

        defaults.set(70000, forKey: "serverPort")
        #expect(AppEnvironment.persistedServerPort(defaults: defaults) == 11434)

        defaults.set(18432, forKey: "serverPort")
        #expect(AppEnvironment.persistedServerPort(defaults: defaults) == 18432)

        let env = try await AppEnvironment.createDefault(inMemory: true, portOverride: 18432)
        #expect(env.serverState.port == 18432)
        #expect(env.server?.configuration.port == 18432)

        await #expect(throws: MLXStationError.self) {
            try await env.setServerPort(80)
        }
        #expect(env.serverState.port == 18432)

        await #expect(throws: MLXStationError.self) {
            try await env.setServerPort(70000)
        }
        #expect(env.serverState.port == 18432)

        await env.shutdown()
    }

    @Test("setServerPort rejects an already occupied port without clobbering current port")
    func testSetServerPortRejectsOccupiedPort() async throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(sock >= 0)
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRes == 0)
        #expect(Darwin.listen(sock, 1) == 0)

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(sock, sockPtr, &addrLen)
            }
        }
        let occupiedPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        #expect(occupiedPort >= 1024)

        let env = try await AppEnvironment.createDefault(inMemory: true, portOverride: 18433)
        await #expect(throws: MLXStationError.self) {
            try await env.setServerPort(occupiedPort)
        }
        #expect(env.serverState.port == 18433)

        await env.shutdown()
    }
}
