import Foundation
import XCTest

@testable import AdtoSDK

/// Waits for the end of `work`, but no longer than `seconds` of real time. So a
/// broken rule fails a test and does not hang all of them. No working test comes
/// near the limit.
func limited<Value: Sendable>(
  seconds: Double = 10, _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  let answer = Answer<Result<Value, any Error>>()
  let task = Task {
    do {
      answer.give(.success(try await work()))
    } catch {
      answer.give(.failure(error))
    }
  }
  let limit = DispatchWorkItem { answer.give(nil) }
  DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: limit)
  defer { limit.cancel() }
  guard let result = await answer.value() else {
    task.cancel()
    throw XCTestError(.timeoutWhileWaiting)
  }
  return try result.get()
}
