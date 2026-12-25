import Foundation

/// The real network. One session for all requests, which keeps nothing: no
/// cookies, no cache, no passwords. A redirect is an answer like any other and
/// is not followed.
final class UrlSessionTransport: HttpTransport {
  private let session: URLSession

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
    session = URLSession(configuration: configuration)
  }

  deinit {
    // A session stays until it is told to end.
    session.finishTasksAndInvalidate()
  }

  /// Everything that the system would do by itself after an answer.
  private final class OneAnswer: NSObject, URLSessionTaskDelegate {
    private let answer: Answer<Result<HttpResponse, TransportException>>

    init(_ answer: Answer<Result<HttpResponse, TransportException>>) {
      self.answer = answer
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
        answer.give(.success(HttpResponse(refusal, body: Data())))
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

    let answer = Answer<Result<HttpResponse, TransportException>>()
    let task = session.dataTask(with: urlRequest) { body, response, error in
      if let response = response as? HTTPURLResponse, error == nil {
        answer.give(.success(HttpResponse(response, body: body ?? Data())))
      } else {
        answer.give(
          .failure(error.map(TransportException.init) ?? TransportException(kind: .connection, text: "no answer")))
      }
    }

    task.delegate = OneAnswer(answer)

    if Task.isCancelled {
      task.cancel()
      throw .cancelled
    }
    // Nothing may come between these two lines.
    guard permit?.begin() ?? true else {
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
