import Foundation
import MLXCore

public actor InferenceRequestQueue: Sendable {
    public enum QueueError: Error, LocalizedError, Sendable {
        case queueFull(limit: Int)
        case requestCancelled
        case invalidTicket

        public var errorDescription: String? {
            switch self {
            case .queueFull(let limit):
                return "Inference request queue is full (maximum \(limit) requests waiting)."
            case .requestCancelled:
                return "Inference request was cancelled while waiting in queue."
            case .invalidTicket:
                return "Specified inference queue ticket is invalid or already released."
            }
        }
    }

    public struct Ticket: Sendable, Equatable, Hashable {
        public let id: UUID
        public let createdAt: Date

        public init(id: UUID = UUID(), createdAt: Date = Date()) {
            self.id = id
            self.createdAt = createdAt
        }
    }

    private struct QueuedRequest {
        let ticket: Ticket
        let modelId: String?
        let allowBatching: Bool
        let continuation: CheckedContinuation<Void, Error>
    }

    private var queue: [QueuedRequest] = []
    private var activeTickets: [Ticket: (modelId: String?, allowBatching: Bool)] = [:]
    private var abortHandlers: [UUID: @Sendable () async -> Void] = [:]

    public let maxQueueSize: Int
    public private(set) var maxConcurrentRequests: Int

    public init(maxQueueSize: Int = 32, maxConcurrentRequests: Int = 1) {
        self.maxQueueSize = max(1, maxQueueSize)
        self.maxConcurrentRequests = max(1, min(32, maxConcurrentRequests))
    }

    public func setMaxConcurrentRequests(_ limit: Int) {
        self.maxConcurrentRequests = max(1, min(32, limit))
        processNext()
    }

    public var waitingCount: Int {
        queue.count
    }

    public var activeCount: Int {
        activeTickets.count
    }

    public var isBusy: Bool {
        !activeTickets.isEmpty
    }

    public var activeTicket: Ticket? {
        activeTickets.keys.first
    }

    private func canRunConcurrently(modelId: String?, allowBatching: Bool) -> Bool {
        if activeTickets.isEmpty {
            return true
        }
        if !allowBatching || activeTickets.values.contains(where: { !$0.allowBatching }) {
            return false
        }
        if activeTickets.count >= maxConcurrentRequests {
            return false
        }
        if let requestedModel = modelId, !requestedModel.isEmpty {
            return activeTickets.values.allSatisfy { entry in
                guard let activeModel = entry.modelId, !activeModel.isEmpty else { return true }
                return activeModel == requestedModel
            }
        }
        return true
    }

    /// Acquires a slot in the inference queue, suspending if capacity is reached or
    /// the target model cannot be batched with currently executing requests.
    public func acquire() async throws -> Ticket {
        try await acquire(modelId: nil, allowBatching: true)
    }

    public func acquire(modelId: String?, allowBatching: Bool) async throws -> Ticket {
        try Task.checkCancellation()

        let ticket = Ticket()

        if queue.isEmpty && canRunConcurrently(modelId: modelId, allowBatching: allowBatching) {
            activeTickets[ticket] = (modelId: modelId, allowBatching: allowBatching)
            return ticket
        }

        guard queue.count < maxQueueSize else {
            throw QueueError.queueFull(limit: maxQueueSize)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let item = QueuedRequest(
                    ticket: ticket,
                    modelId: modelId,
                    allowBatching: allowBatching,
                    continuation: continuation
                )
                queue.append(item)
            }
            activeTickets[ticket] = (modelId: modelId, allowBatching: allowBatching)
            return ticket
        } onCancel: {
            Task {
                await self.removeWaitingRequest(ticket: ticket)
            }
        }
    }

    /// Sets the active cancellation handler for the currently executing request.
    public func setAbortHandler(_ handler: (@Sendable () async -> Void)?) {
        if let first = activeTickets.keys.first {
            if let handler {
                abortHandlers[first.id] = handler
            } else {
                abortHandlers.removeValue(forKey: first.id)
            }
        }
    }

    public func setAbortHandler(_ handler: (@Sendable () async -> Void)?, for ticket: Ticket) {
        if let handler {
            abortHandlers[ticket.id] = handler
        } else {
            abortHandlers.removeValue(forKey: ticket.id)
        }
    }

    /// Releases the execution slot, allowing compatible queued requests to proceed.
    public func release(_ ticket: Ticket) {
        guard activeTickets.removeValue(forKey: ticket) != nil else { return }
        abortHandlers.removeValue(forKey: ticket.id)
        processNext()
    }

    /// Cancels all waiting requests and aborts all currently running requests.
    public func cancelAll() async {
        let waiting = queue
        queue.removeAll()

        for item in waiting {
            item.continuation.resume(throwing: CancellationError())
        }

        let handlers = Array(abortHandlers.values)
        abortHandlers.removeAll()
        activeTickets.removeAll()

        for abort in handlers {
            await abort()
        }
    }

    /// Cancels currently running requests.
    public func cancelCurrent() async {
        let handlers = Array(abortHandlers.values)
        for abort in handlers {
            await abort()
        }
    }

    private func removeWaitingRequest(ticket: Ticket) {
        if let index = queue.firstIndex(where: { $0.ticket == ticket }) {
            let item = queue.remove(at: index)
            item.continuation.resume(throwing: CancellationError())
        }
    }

    private func processNext() {
        var didResume = true
        while didResume && !queue.isEmpty {
            didResume = false
            if let idx = queue.firstIndex(where: { canRunConcurrently(modelId: $0.modelId, allowBatching: $0.allowBatching) }) {
                let next = queue.remove(at: idx)
                // Reserve the slot immediately before resuming continuation to prevent over-admission.
                activeTickets[next.ticket] = (modelId: next.modelId, allowBatching: next.allowBatching)
                next.continuation.resume()
                didResume = true
            }
        }
    }

    /// Executes an async throwing block wrapped within the queue lifetime.
    public func execute<T: Sendable>(
        onAbort: (@Sendable () async -> Void)? = nil,
        _ operation: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        let ticket = try await acquire()
        if let onAbort = onAbort {
            setAbortHandler(onAbort, for: ticket)
        }

        return try await withTaskCancellationHandler {
            do {
                let result = try await operation()
                release(ticket)
                return result
            } catch {
                if Task.isCancelled {
                    await onAbort?()
                }
                release(ticket)
                throw error
            }
        } onCancel: {
            Task {
                await onAbort?()
                await self.release(ticket)
            }
        }
    }

    /// Wraps an AsyncThrowingStream inside the queue, releasing the queue slot
    /// when streaming finishes, fails, or is cancelled.
    public func executeStream(
        streamProducer: @Sendable @escaping () -> AsyncThrowingStream<GenerationToken, Error>,
        onAbort: (@Sendable () async -> Void)? = nil
    ) -> AsyncThrowingStream<GenerationToken, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var acquiredTicket: Ticket?
                do {
                    let ticket = try await self.acquire()
                    acquiredTicket = ticket
                    try Task.checkCancellation()

                    if let onAbort = onAbort {
                        self.setAbortHandler(onAbort, for: ticket)
                    }

                    let stream = streamProducer()
                    for try await token in stream {
                        try Task.checkCancellation()
                        continuation.yield(token)
                    }

                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        await onAbort?()
                    }
                    continuation.finish(throwing: error)
                }

                if let ticket = acquiredTicket {
                    self.release(ticket)
                }
            }

            continuation.onTermination = { [weak self] _ in
                task.cancel()
                Task {
                    await onAbort?()
                    if let self = self {
                        if let current = await self.activeTicket {
                            await self.release(current)
                        }
                    }
                }
            }
        }
    }
}
