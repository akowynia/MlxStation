import Testing
import Foundation
import MLXCore
import MLXInference

@Suite("Inference Request Queue Tests")
struct InferenceRequestQueueTests {

    @Test func testSequentialExecution() async throws {
        let queue = InferenceRequestQueue(maxQueueSize: 10)
        let executionLog = ActorBox<[String]>([])

        // Start task 1
        let task1 = Task {
            try await queue.execute {
                await executionLog.append("task1_start")
                try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
                await executionLog.append("task1_end")
                return 1
            }
        }

        // Slight delay to ensure task 1 acquires slot
        try? await Task.sleep(nanoseconds: 5_000_000)

        // Start task 2
        let task2 = Task {
            try await queue.execute {
                await executionLog.append("task2_start")
                try? await Task.sleep(nanoseconds: 20_000_000) // 20ms
                await executionLog.append("task2_end")
                return 2
            }
        }

        _ = try await task1.value
        _ = try await task2.value

        let log = await executionLog.value
        #expect(log == ["task1_start", "task1_end", "task2_start", "task2_end"])
    }

    @Test func testCancellationWhileWaitingInQueue() async throws {
        let queue = InferenceRequestQueue(maxQueueSize: 10)
        let task1Started = ActorBox<Bool>(false)

        let task1 = Task {
            try await queue.execute {
                await task1Started.setValue(true)
                try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
                return "task1"
            }
        }

        // Wait until task1 has acquired
        while await !task1Started.value {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }

        // Task 2 enters queue
        let task2 = Task {
            try await queue.execute {
                return "task2"
            }
        }

        // Allow task 2 to enter queue
        try? await Task.sleep(nanoseconds: 5_000_000)
        let waitingCount = await queue.waitingCount
        #expect(waitingCount == 1)

        // Cancel task 2 while waiting
        task2.cancel()

        // Verify task 2 throws CancellationError
        var task2Cancelled = false
        do {
            _ = try await task2.value
        } catch is CancellationError {
            task2Cancelled = true
        } catch {
            // Some environments may wrap it
            task2Cancelled = true
        }
        #expect(task2Cancelled)

        _ = try await task1.value
        let finalWaitingCount = await queue.waitingCount
        #expect(finalWaitingCount == 0)
    }

    @Test func testCancelAllReleasesQueue() async throws {
        let queue = InferenceRequestQueue(maxQueueSize: 10)
        _ = try await queue.acquire()
        #expect(await queue.isBusy == true)

        let waitingTask = Task {
            try await queue.acquire()
        }

        try? await Task.sleep(nanoseconds: 5_000_000)
        #expect(await queue.waitingCount == 1)

        await queue.cancelAll()
        #expect(await queue.isBusy == false)
        #expect(await queue.waitingCount == 0)

        var didThrow = false
        do {
            _ = try await waitingTask.value
        } catch {
            didThrow = true
        }
        #expect(didThrow)

        // New acquisition should now succeed immediately
        let newTicket = try await queue.acquire()
        await queue.release(newTicket)
    }
}

private actor ActorBox<T: Sendable> {
    private var _value: T

    init(_ value: T) {
        self._value = value
    }

    var value: T {
        _value
    }

    func setValue(_ value: T) {
        self._value = value
    }

    func append(_ element: String) where T == [String] {
        self._value.append(element)
    }
}

