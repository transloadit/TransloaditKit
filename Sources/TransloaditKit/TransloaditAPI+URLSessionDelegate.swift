import Foundation

extension TransloaditAPI: URLSessionDataDelegate {
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        removeBodyFile(of: task)
        
        guard let completionHandler = callbacks.get(for: task) else {
            return
        }
        
        defer { callbacks.remove(for: task) }
        
        if let error {
            completionHandler.callback(.failure(error))
            return
        }
        
        // Background sessions follow every redirect without asking, so the answer can come from another host
        // or belong to a GET request that replaced the original one.
        guard Self.isSameHost(task.originalRequest?.url, task.currentRequest?.url),
              task.originalRequest?.httpMethod == task.currentRequest?.httpMethod else {
            completionHandler.callback(.failure(TransloaditAPIError.unexpectedRedirect))
            return
        }
        
        guard let response = task.response else {
            completionHandler.callback(.failure(TransloaditAPIError.incompleteServerResponse))
            return
        }
        
        completionHandler.callback(.success((completionHandler.data, response)))
    }
    
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        callbacks.get(for: dataTask)?.data.append(data)
    }
    
    /// Follows a redirect only to read from the same host. Otherwise the redirect itself is the answer.
    /// The system does not call this for background sessions.
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let isAllowed = task.originalRequest?.httpMethod == "GET" && Self.isSameHost(response.url, request.url)
        completionHandler(isAllowed ? request : nil)
    }
    
    /// Also compares scheme and port, but allows a change from HTTP to HTTPS on their default ports.
    static func isSameHost(_ from: URL?, _ to: URL?) -> Bool {
        guard let from, let to,
              let fromScheme = from.scheme?.lowercased(), let toScheme = to.scheme?.lowercased(),
              let host = from.host?.lowercased(), host == to.host?.lowercased() else { return false }
        let defaultPorts = ["http": 80, "https": 443]
        let fromPort = from.port ?? defaultPorts[fromScheme]
        let toPort = to.port ?? defaultPorts[toScheme]
        if fromScheme == toScheme { return fromPort == toPort }
        return fromScheme == "http" && fromPort == 80 && toScheme == "https" && toPort == 443
    }
}
