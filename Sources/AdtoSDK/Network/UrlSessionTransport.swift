import Foundation

/// The real network. One session for all requests, which keeps nothing: no
/// cookies, no cache, no passwords. A redirect is an answer like any other and
/// is not followed.
final class UrlSessionTransport: HttpTransport {
  /// No answer of the server comes near this. More would fill the app's memory.
  static let maxAnswerBytes = 8 * 1024 * 1024

  private let session: URLSession
  private let exchanges = Exchanges()

  init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCredentialStorage = nil
    configuration.waitsForConnectivity = false
    // The system would add the list of the user's languages.
    configuration.httpAdditionalHeaders = ["Accept-Language": "*"]
    session = URLSession(configuration: configuration, delegate: exchanges, delegateQueue: nil)
  }

  deinit {
    // A session stays until it is told to end.
    session.finishTasksAndInvalidate()
  }

  /// The requests that are on their way, and what has come back of each. The
  /// system tells the session's delegate, on one thread.
  private final class Exchanges: NSObject, URLSessionDataDelegate {
    /// Nil: it was stopped before it left the phone.
    typealias Reply = Answer<Result<HttpResponse?, TransportException>>

    private struct Exchange {
      let answer: Reply
      var response: HTTPURLResponse?
      var body = Data()
    }

    private let running = Locked([Int: Exchange]())

    func add(_ task: URLSessionTask, _ answer: Reply) {
      running.withLock { $0[task.taskIdentifier] = Exchange(answer: answer) }
    }

    @discardableResult
    func remove(_ task: URLSessionTask) -> (answer: Reply, HttpResponse?)? {
      running.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        .map { exchange in (exchange.answer, exchange.response.map { HttpResponse($0, body: exchange.body) }) }
    }

    /// Stops a request that is still waiting for its connection. One whose body is
    /// on its way, or whose answer has begun, is left alone: the server can have
    /// counted it. A request without a body has nothing to go by but its answer.
    ///
    /// The system counts the sent bytes a moment late. So in rare cases, 1 of 300
    /// in a measurement, "not sent" is said of a request that the server has.
    /// Whoever sends it again must use the same attempt id, or it counts twice.
    func withdraw(_ task: URLSessionTask) {
      let answer: Reply? = running.withLock { running in
        guard let exchange = running[task.taskIdentifier], exchange.response == nil, task.countOfBytesSent == 0
        else { return nil }
        running[task.taskIdentifier] = nil
        return exchange.answer
      }
      guard let answer else { return }
      answer.give(.success(nil))
      task.cancel()
    }

    private func refuseLargeAnswer(_ task: URLSessionTask) {
      remove(task)?.answer.give(.failure(TransportException(kind: .connection, text: "the answer is too large")))
    }

    func urlSession(
      _ session: URLSession, dataTask task: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      // -1 when the server does not say it.
      if response.expectedContentLength > maxAnswerBytes {
        refuseLargeAnswer(task)
        return completionHandler(.cancel)
      }
      running.withLock { $0[task.taskIdentifier]?.response = response as? HTTPURLResponse }
      completionHandler(.allow)
    }

    /// Unpacked already, so a small answer that unpacks to a large one counts as
    /// large.
    func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
      let size = running.withLock { running in
        running[task.taskIdentifier]?.body.append(data)
        return running[task.taskIdentifier]?.body.count ?? 0
      }
      if size > maxAnswerBytes {
        refuseLargeAnswer(task)
        task.cancel()
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
      guard let (answer, response) = remove(task) else { return }
      if let error {
        answer.give(.failure(TransportException(error)))
      } else {
        answer.give(
          response.map { .success($0) } ?? .failure(TransportException(kind: .connection, text: "no answer")))
      }
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }

    /// When a 401 asks for a password, the system sends the request a second
    /// time, whatever is answered here except "cancel". So the refusal becomes
    /// the answer, without its body, and the rest is cancelled. AdTo's server
    /// never asks for a password; something in between can.
    ///
    /// The check of the server's certificate comes here too, and stays the
    /// system's, like the password of a proxy.
    func urlSession(
      _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
      completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
      let space = challenge.protectionSpace
      let passwords = [
        NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
        NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate,
      ]
      guard passwords.contains(space.authenticationMethod), !space.isProxy() else {
        return completionHandler(.performDefaultHandling, nil)
      }
      if let refusal = challenge.failureResponse as? HTTPURLResponse {
        remove(task)?.answer.give(.success(HttpResponse(refusal, body: Data())))
      }
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  func send(_ request: HttpRequest, permit: SendPermit?) async throws(TransportException) -> HttpResponse? {
    guard let url = URL(string: request.url), url.host != nil else {
      throw TransportException(kind: .connection, text: "the address of the server is not valid")
    }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = request.method
    urlRequest.httpBody = request.body
    for header in request.headers { urlRequest.setValue(header.value, forHTTPHeaderField: header.name) }
    // This limit starts again with every byte. The timer below is for all of it.
    urlRequest.timeoutInterval = TimeInterval(max(request.timeoutMs, 1)) / 1000

    let answer = Exchanges.Reply()
    let task = session.dataTask(with: urlRequest)
    exchanges.add(task, answer)

    if Task.isCancelled {
      exchanges.remove(task)
      task.cancel()
      throw .cancelled
    }
    // Nothing may come between these two steps. A task that was stopped between
    // them does not start.
    guard permit?.begin(withdraw: { [exchanges] in exchanges.withdraw(task) }) ?? true else {
      exchanges.remove(task)
      task.cancel()
      return nil
    }
    task.resume()

    let limit = SystemScheduler().after(request.timeoutMs) {
      answer.give(.failure(.timedOut))
      task.cancel()
    }
    let result = await withTaskCancellationHandler {
      await answer.value()
    } onCancel: {
      answer.give(.failure(.cancelled))
      task.cancel()
    }
    limit.cancel()
    switch result {
    case .success(let response): return response
    case .failure(let error): throw error
    case nil: throw .cancelled
    }
  }
}

extension HttpResponse {
  init(_ response: HTTPURLResponse, body: Data) {
    var headers: [String: String] = [:]
    for (name, value) in response.allHeaderFields {
      if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
    }
    self.init(status: response.statusCode, headers: headers, body: body)
  }
}
