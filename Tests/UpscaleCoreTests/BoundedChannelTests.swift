import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

@Suite struct BoundedChannelTests {
    @Test func deliversInOrderThenFinishes() async throws {
        let channel = BoundedChannel<Int>(capacity: 3)
        let producer = Task {
            for i in 0..<10 { try await channel.send(i) }
            channel.finish()
        }
        var received: [Int] = []
        while let value = try await channel.receive() { received.append(value) }
        try await producer.value
        #expect(received == Array(0..<10))
    }

    @Test func closeWakesBlockedSender() async throws {
        struct Boom: Error {}
        let channel = BoundedChannel<Int>(capacity: 1)
        try await channel.send(0)
        let producer = Task { try await channel.send(1) }  // blocks: channel full
        try await Task.sleep(for: .milliseconds(20))
        channel.close(throwing: Boom())
        await #expect(throws: Boom.self) { try await producer.value }
        await #expect(throws: Boom.self) { _ = try await channel.receive() }
    }

    @Test func cancellingAWaiterClosesTheChannel() async throws {
        let channel = BoundedChannel<Int>(capacity: 1)
        let consumer = Task { try await channel.receive() }
        try await Task.sleep(for: .milliseconds(20))
        consumer.cancel()
        await #expect(throws: CancellationError.self) { _ = try await consumer.value }
    }
}

// MARK: - Time-range export
