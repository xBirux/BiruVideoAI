import Foundation

/// Single-producer, single-consumer async queue with a fixed capacity: `send`
/// suspends while the queue is full, `receive` while it is empty. Used to
/// connect the pipeline stages so memory stays bounded.
///
/// `finish()` ends the stream after the queued elements are drained;
/// `close(throwing:)` fails it at once (queued elements are dropped) and wakes
/// every waiter with the error. Cancelling a task that waits on the channel
/// closes it with `CancellationError`.
final class BoundedChannel<Element: Sendable>: @unchecked Sendable {
    private let capacity: Int
    private let lock = NSLock()
    private var buffer: [Element] = []
    private var isFinished = false
    private var failure: (any Error)?
    private var receiver: CheckedContinuation<Element?, any Error>?
    private var senders: [(element: Element, continuation: CheckedContinuation<Void, any Error>)] = []

    private enum SendAction {
        case fail(any Error), hand(CheckedContinuation<Element?, any Error>), done, wait
    }

    private enum ReceiveAction {
        case fail(any Error), value(Element?, CheckedContinuation<Void, any Error>?), wait
    }

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    func send(_ element: Element) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let action: SendAction = lock.withLock {
                    if let failure { return .fail(failure) }
                    if isFinished { return .fail(CancellationError()) }  // programmer error: send after finish
                    if let receiver {
                        self.receiver = nil
                        return .hand(receiver)
                    }
                    if buffer.count < capacity {
                        buffer.append(element)
                        return .done
                    }
                    senders.append((element, continuation))
                    return .wait
                }
                switch action {
                case let .fail(error): continuation.resume(throwing: error)
                case let .hand(receiver):
                    receiver.resume(returning: element)
                    continuation.resume()
                case .done: continuation.resume()
                case .wait: break
                }
            }
        } onCancel: {
            close(throwing: CancellationError())
        }
    }

    /// The next element, or `nil` once the channel is finished and drained.
    func receive() async throws -> Element? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Element?, any Error>) in
                let action: ReceiveAction = lock.withLock {
                    if let failure { return .fail(failure) }
                    if !buffer.isEmpty {
                        let element = buffer.removeFirst()
                        var woken: CheckedContinuation<Void, any Error>?
                        if !senders.isEmpty {
                            let sender = senders.removeFirst()
                            buffer.append(sender.element)
                            woken = sender.continuation
                        }
                        return .value(element, woken)
                    }
                    if isFinished { return .value(nil, nil) }
                    receiver = continuation
                    return .wait
                }
                switch action {
                case let .fail(error): continuation.resume(throwing: error)
                case let .value(element, woken):
                    woken?.resume()
                    continuation.resume(returning: element)
                case .wait: break
                }
            }
        } onCancel: {
            close(throwing: CancellationError())
        }
    }

    /// No more elements will be sent; the receiver gets `nil` after the queue drains.
    func finish() {
        let receiver: CheckedContinuation<Element?, any Error>? = lock.withLock {
            isFinished = true
            guard buffer.isEmpty, let receiver = self.receiver else { return nil }
            self.receiver = nil
            return receiver
        }
        receiver?.resume(returning: nil)
    }

    /// Fails the channel: queued elements are dropped and every current and
    /// future `send`/`receive` throws `error`. Only the first close counts.
    func close(throwing error: any Error) {
        let (receiver, senders): (CheckedContinuation<Element?, any Error>?, [CheckedContinuation<Void, any Error>]) =
            lock.withLock {
                guard failure == nil else { return (nil, []) }
                failure = error
                buffer.removeAll()
                let waiting = (self.receiver, self.senders.map(\.continuation))
                self.receiver = nil
                self.senders.removeAll()
                return waiting
            }
        receiver?.resume(throwing: error)
        for sender in senders { sender.resume(throwing: error) }
    }
}
