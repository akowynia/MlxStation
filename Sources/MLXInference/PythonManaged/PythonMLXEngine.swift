import Foundation
import MLXCore

public actor PythonMLXEngine: InferenceEngine {
    public nonisolated let engineType: EngineType = .pythonMLX

    private var _status: EngineStatus = .idle
    private var currentModelId: String?
    private let subprocessManager: SubprocessManager
    private let socketClient: UnixSocketClient
    private let watchdog: ProcessWatchdog

    public init(
        customPythonURL: URL? = nil,
        runnerScriptURL: URL? = nil,
        watchdogInterval: TimeInterval = 5.0
    ) {
        self.subprocessManager = SubprocessManager(
            customPythonURL: customPythonURL,
            runnerScriptURL: runnerScriptURL
        )
        self.socketClient = UnixSocketClient()
        self.watchdog = ProcessWatchdog(checkIntervalSeconds: watchdogInterval)

        Task { [weak self] in
            await self?.setupWatchdogAndTermination()
        }
    }

    private func setupWatchdogAndTermination() async {
        await subprocessManager.setTerminationHandler { [weak self] exitCode in
            guard let self = self else { return }
            Task {
                await self.handleProcessTermination(exitCode: exitCode)
            }
        }

        await watchdog.setFailureHandler { [weak self] reason in
            guard let self = self else { return }
            Task {
                await self.handleWatchdogFailure(reason: reason)
            }
        }
    }

    private func handleProcessTermination(exitCode: Int32) async {
        self._status = .error(message: "Python process terminated unexpectedly with code \(exitCode)")
        await self.socketClient.disconnect()
        await self.watchdog.stopMonitoring()
    }

    private func handleWatchdogFailure(reason: String) async {
        self._status = .error(message: reason)
        await self.subprocessManager.stop()
        await self.socketClient.disconnect()
    }

    public var status: EngineStatus {
        _status
    }

    public func setClusterConfig(_ config: ClusterConfig?) async {
        await subprocessManager.setClusterConfig(config)
    }

    private func setStatus(_ newStatus: EngineStatus) {
        _status = newStatus
    }

    public func loadModel(from localURL: URL, configuration: ModelConfiguration) async throws {
        setStatus(.loading(progress: 0.1))

        do {
            let socketPath = try await subprocessManager.start()
            try await socketClient.connect(toSocketPath: socketPath)
            await watchdog.startMonitoring(client: socketClient, subprocessManager: subprocessManager)

            setStatus(.loading(progress: 0.5))
            try await socketClient.sendRequest(
                .load(
                    modelPath: localURL.path,
                    draftModelPath: configuration.draftModelURL?.path,
                    adapterPath: configuration.adapterPath,
                    warmup: configuration.warmupOnLoad,
                    wiredMemoryLimit: configuration.wiredMemoryLimitEnabled
                )
            )

            guard let response = try await socketClient.readResponse() else {
                throw MLXStationError.subprocessFailed("Failed to receive load response from Python process")
            }

            if response.event == "error" {
                let msg = response.message ?? "Unknown error loading model"
                setStatus(.error(message: msg))
                throw MLXStationError.engineError(msg)
            }

            self.currentModelId = configuration.modelId
            self._status = .ready(modelId: configuration.modelId)
        } catch {
            setStatus(.error(message: error.localizedDescription))
            throw error
        }
    }

    public nonisolated func generate(
        prompt: String,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        generate(prompt: prompt, messages: messages, tools: nil, parameters: parameters)
    }

    public nonisolated func generate(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.executeGeneration(
                    prompt: prompt,
                    messages: messages,
                    tools: tools,
                    parameters: parameters,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func executeGeneration(
        prompt: String,
        messages: [IPCMessage]?,
        tools: [CanonicalToolDefinition]?,
        parameters: GenerationParameters,
        continuation: AsyncThrowingStream<GenerationToken, Error>.Continuation
    ) async {
        guard case .ready(let modelId) = self._status else {
            if let modelId = self.currentModelId, await self.subprocessManager.isRunning {
                self._status = .ready(modelId: modelId)
                await self.executeGeneration(
                    prompt: prompt,
                    messages: messages,
                    tools: tools,
                    parameters: parameters,
                    continuation: continuation
                )
                return
            }
            let current = self._status
            continuation.finish(throwing: MLXStationError.invalidState("Cannot generate when status is \(current)"))
            return
        }
        self._status = .generating(tokensPerSecond: 0.0)

        let streamer = SwiftTokenStreamer()

        do {
            try await self.socketClient.sendRequest(
                .generate(prompt: prompt, messages: messages, tools: tools, params: parameters.sanitized())
            )

            let responseStream = await self.socketClient.streamResponses()
            for try await resp in responseStream {
                if Task.isCancelled {
                    await self.abortGeneration()
                    continuation.finish(throwing: MLXStationError.generationAborted)
                    self._status = .ready(modelId: self.currentModelId ?? modelId)
                    return
                }

                if resp.event == "token", let chunk = resp.chunk {
                    let baseToken = streamer.processChunk(chunk, isFinished: false)
                    let effectiveTps = resp.generationTps ?? baseToken.tps
                    if let tps = effectiveTps {
                        self._status = .generating(tokensPerSecond: tps)
                    }
                    let token = GenerationToken(
                        text: baseToken.text,
                        tokenIndex: resp.index ?? baseToken.tokenIndex,
                        isFirstToken: resp.isFirst ?? baseToken.isFirstToken,
                        ttftMs: baseToken.ttftMs,
                        tps: effectiveTps,
                        isFinished: false,
                        promptTokens: resp.promptTokens,
                        completionTokens: resp.completionTokens,
                        promptEvalTps: resp.promptEvalTps,
                        generationTps: resp.generationTps,
                        peakMemoryBytes: resp.peakMemoryBytes,
                        cachedPromptTokens: resp.cachedPromptTokens,
                        cacheCreationInputTokens: resp.cacheCreationInputTokens,
                        cacheReadInputTokens: resp.cacheReadInputTokens,
                        fromDraft: resp.fromDraft
                    )
                    continuation.yield(token)
                } else if resp.event == "done" {
                    let baseFinal = streamer.processChunk("", isFinished: true)
                    let finalToken = GenerationToken(
                        text: "",
                        tokenIndex: baseFinal.tokenIndex,
                        isFirstToken: false,
                        ttftMs: baseFinal.ttftMs,
                        tps: resp.generationTps ?? baseFinal.tps,
                        isFinished: true,
                        promptTokens: resp.promptTokens,
                        completionTokens: resp.completionTokens,
                        promptEvalTps: resp.promptEvalTps,
                        generationTps: resp.generationTps,
                        peakMemoryBytes: resp.peakMemoryBytes,
                        cachedPromptTokens: resp.cachedPromptTokens,
                        cacheCreationInputTokens: resp.cacheCreationInputTokens,
                        cacheReadInputTokens: resp.cacheReadInputTokens,
                        fromDraft: nil,
                        acceptedDraftTokens: resp.acceptedDraftTokens,
                        totalDraftTokens: resp.totalDraftTokens
                    )
                    continuation.yield(finalToken)
                    break
                } else if resp.event == "aborted" {
                    continuation.finish(throwing: MLXStationError.generationAborted)
                    self._status = .ready(modelId: self.currentModelId ?? modelId)
                    return
                } else if resp.event == "error" {
                    let errMsg = resp.message ?? "Generation error"
                    let isAlive = await self.subprocessManager.isRunning
                    if isAlive {
                        self._status = .ready(modelId: self.currentModelId ?? modelId)
                    } else {
                        self._status = .error(message: errMsg)
                    }
                    continuation.finish(throwing: MLXStationError.engineError(errMsg))
                    return
                }
            }

            self._status = .ready(modelId: self.currentModelId ?? modelId)
            continuation.finish()
        } catch {
            let isAlive = await self.subprocessManager.isRunning
            if isAlive {
                self._status = .ready(modelId: self.currentModelId ?? modelId)
            } else {
                self._status = .error(message: error.localizedDescription)
            }
            continuation.finish(throwing: error)
        }
    }

    public func unloadModel() async throws {
        await abortGeneration()

        do {
            if await socketClient.isConnected {
                try await socketClient.sendRequest(.unload())
                _ = try? await socketClient.readResponse()
            }
        } catch {
            // Ignore error during unload
        }

        await watchdog.stopMonitoring()
        await socketClient.disconnect()
        await subprocessManager.stop()

        currentModelId = nil
        _status = .idle
    }

    public func clearCache() async {
        guard await socketClient.isConnected else { return }
        try? await socketClient.sendRequest(.clearCache())
        _ = try? await socketClient.readResponse()
    }

    public func abortGeneration() async {
        guard await socketClient.isConnected else {
            if let modelId = currentModelId {
                _status = .ready(modelId: modelId)
            } else {
                _status = .idle
            }
            return
        }
        try? await socketClient.sendRequest(.abort())
        _ = try? await socketClient.readResponse()

        if let modelId = currentModelId {
            _status = .ready(modelId: modelId)
        } else {
            _status = .idle
        }
    }
}
