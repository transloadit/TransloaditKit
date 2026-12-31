//
//  TransloaditAPI.swift
//  
//
//  Created by Tjeerd in ‘t Veen on 13/10/2021.
//

import Foundation
import CommonCrypto
import TUSKit

enum TransloaditAPIError: Error {
    case cantSerialize
    case couldNotFetchStatus
    case couldNotCreateAssembly(Error)
    case assemblyError(String)
    case incompleteServerResponse
    case apiIsNil
    case unexpectedRedirect
}

/// The `TransloaditAPI` class makes API calls, such as creating assemblies or checking an assembly's status.
final class TransloaditAPI: NSObject {
    
    /// Only changed in unit tests.
    var basePath = URL(string: "https://api2.transloadit.com")!

    // Keep this version in sync with Transloadit.podspec when releasing; header tests enforce it.
    static let clientHeader = "transloaditkit:3.8.0"
    
    enum Endpoint: String {
        case assemblies = "/assemblies"
    }
    
    let configuration: URLSessionConfiguration
    private let delegateQueue: OperationQueue?
    private(set) lazy var session: URLSession = {
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()
    
    private static let firstUse = Date()
    private static let bodyFileExtension = "uploadData"
    
    /// Holds the bodies of requests that are being sent.
    var bodyDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        .appendingPathComponent("uploads")
    
    static let expiryFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy/MM/dd HH:mm:s+00:00"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(abbreviation: "UTC")
        return dateFormatter
    }()
    
    private let credentials: Transloadit.Credentials
    private let signatureGenerator: SignatureGenerator
    
    let callbacks = TransloaditCallbacks()
    
    init(credentials: Transloadit.Credentials, session: URLSession, signatureGenerator: @escaping SignatureGenerator) {
        self.credentials = credentials
        self.configuration = session.configuration.copy(withIdentifier: "com.transloadit.bg")
        self.delegateQueue = session.delegateQueue
        self.signatureGenerator = signatureGenerator
        _ = Self.firstUse
        super.init()
    }
    
    init(credentials: Transloadit.Credentials, sessionConfiguration: URLSessionConfiguration, signatureGenerator: @escaping SignatureGenerator) {
        self.credentials = credentials
        self.configuration = sessionConfiguration
        self.delegateQueue = nil
        self.signatureGenerator = signatureGenerator
        _ = Self.firstUse
        super.init()
    }
    
    func createAssembly(
      templateId: String,
      expectedNumberOfFiles: Int,
      customFields: [String: String],
      completion: @escaping (Result<Assembly, TransloaditAPIError>) -> Void
    ) {
        let params: [String: Any] = [
            "template_id": templateId,
            "fields": customFields
        ]
        
        createAssembly(
            params: params,
            expectedNumberOfFiles: expectedNumberOfFiles,
            customFields: customFields,
            completion: completion
        )
    }
    
    func createAssembly(
      steps: [Step],
      expectedNumberOfFiles: Int,
      customFields: [String: String],
      completion: @escaping (Result<Assembly, TransloaditAPIError>) -> Void
    ) {
        var params: [String: Any] = ["steps": steps.toDictionary]
        // Left out if empty, because a server that signs the params may accept only what it expects.
        if !customFields.isEmpty {
            params["fields"] = customFields
        }
        
        createAssembly(
            params: params,
            expectedNumberOfFiles: expectedNumberOfFiles,
            customFields: customFields,
            completion: completion
        )
    }
    
    private func createAssembly(
        params: [String: Any],
        expectedNumberOfFiles: Int,
        customFields: [String: String],
        completion: @escaping (Result<Assembly, TransloaditAPIError>) -> Void
    ) {
        makeAssemblyRequest(
            params: params,
            expectedNumberOfFiles: expectedNumberOfFiles,
            customFields: customFields
        ) { result in
            switch result {
            case .failure:
                DispatchQueue.main.async {
                    completion(.failure(TransloaditAPIError.cantSerialize))
                }
            case .success((let request, let httpBody)):
                let task = self.session.uploadTask(with: request, fromFile: httpBody)
                self.callbacks.register(URLSessionCompletionHandler(callback: { result in
                    switch result {
                    case .failure(let error):
                        completion(.failure(.couldNotCreateAssembly(error)))
                    case .success((let data, _)):
                        do {
                            let decoder = JSONDecoder()
                            decoder.keyDecodingStrategy = .convertFromSnakeCase
                            let assembly = try decoder.decode(Assembly.self, from: data)
                            
                            if let error = assembly.error {
                                completion(.failure(.assemblyError(error)))
                            } else {
                                completion(.success(assembly))
                            }
                        } catch {
                            completion(.failure(.couldNotCreateAssembly(error)))
                        }
                    }
                }), for: task)
                task.taskDescription = httpBody.lastPathComponent
                task.resume()
                self.removeOldBodyFiles()
            }
        }

    }
    
    private func makeAssemblyRequest(
        params: [String: Any],
        expectedNumberOfFiles: Int,
        customFields: [String: String],
        assemblyRequestCreated: @escaping (Result<(request: URLRequest, httpBody: URL), Error>) -> Void
    ) {
        let boundary = UUID.init().uuidString
        
        do {
            let request = try assemblyURLRequest(boundary: boundary)
            
            makeBodyDataForAssemblyRequest(
                using: params,
                expectedNumberOfFiles: expectedNumberOfFiles,
                boundary: boundary
            ) { [weak self] result in
                guard let self else {
                    assemblyRequestCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: TransloaditAPIError.apiIsNil)))
                    return
                }
                do {
                    let bodyData = try result.get()
                    let bodyURL = try self.writeBodyData(bodyData)
                    assemblyRequestCreated(.success((request, bodyURL)))
                } catch {
                    assemblyRequestCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
                }
            }
        } catch {
            assemblyRequestCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
        }
    }
    
    private func assemblyURLRequest(boundary: String) throws -> URLRequest {
        let path = basePath.appendingPathComponent(Endpoint.assemblies.rawValue)
        // Otherwise the API answers with a redirect if the Template contains a redirect_url.
        var components = URLComponents(url: path, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "redirect", value: "false")]
        guard let url = components?.url else { throw URLError(.badURL) }
        var request: URLRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        
        let headers = [
            "Content-Type": String(format: "multipart/form-data; boundary=%@", boundary),
            "Transloadit-Client": Self.clientHeader
        ]
        
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        return request
    }
    
    private func makeBodyDataForAssemblyRequest(
        using params: [String: Any],
        expectedNumberOfFiles: Int,
        boundary: String,
        bodyDataCreated: @escaping (Result<Data, Error>) -> Void
    ) {
        makeBodyForAssemblyRequest(
            using: params,
            expectedNumberOfFiles: expectedNumberOfFiles
        ) { result in
            do {
                let formFields = try result.get()
                var body: Data = Data()
                for field in formFields {
                    [String(format: "--%@\r\n", boundary),
                     String(format: "Content-Disposition: form-data; name=\"%@\"\r\n\r\n", field.key),
                     String(format: "%@\r\n", field.value)]
                        .forEach { string in
                            body.append(Data(string.utf8))
                        }
                }
                let string = String(format: "--%@--\r\n", boundary)
                body.append(Data(string.utf8))
                
                bodyDataCreated(.success(body))
            } catch {
                bodyDataCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
            }
        }
    }
    
    private func makeBodyForAssemblyRequest(
        using params: [String: Any],
        expectedNumberOfFiles: Int,
        bodyCreated: @escaping (Result<[String: String], Error>) -> Void
    ) {
        var params = params
        
        // Time to allow uploads after signing.
        let secondsInDay: Double = 86400
        let dateTime: String = type(of: self).expiryFormatter.string(from: Date().addingTimeInterval(secondsInDay))
       
        let authObject = ["key": credentials.key, "expires": dateTime]
        params["auth"] = authObject
        
        do {
            let paramsData: Data
            if #available(macOS 10.15, iOS 13.0, *) {
                paramsData = try JSONSerialization.data(withJSONObject: params, options: .withoutEscapingSlashes)
            } else {
                paramsData = try JSONSerialization.data(withJSONObject: params, options: [])
            }
            
            
            guard let paramsJSONString = String(data: paramsData, encoding: .utf8) else {
                throw TransloaditAPIError.cantSerialize
            }
            
            var body: [String: String] = ["params": paramsJSONString, "tus_num_expected_upload_files": String(expectedNumberOfFiles)]
            signatureGenerator(paramsJSONString) { signatureResult in
                do {
                    let signature = try signatureResult.get()
                    body["signature"] = signature
                    bodyCreated(.success(body))
                } catch {
                    bodyCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
                }
            }
        } catch {
            bodyCreated(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
            
        }
    }
        
    
    private func writeBodyData(_ data: Data) throws -> URL {
        let dataFile = bodyDirectory.appendingPathComponent("\(UUID().uuidString).\(Self.bodyFileExtension)")
        
        if !FileManager.default.fileExists(atPath: bodyDirectory.path) {
            try FileManager.default.createDirectory(at: bodyDirectory, withIntermediateDirectories: true, attributes: nil)
        }
        
        try data.write(to: dataFile)
        
        return dataFile
    }
    
    /// Removes the body of a finished request. This also works for a background request that an earlier run of the app
    /// started, because the system keeps `taskDescription`.
    func removeBodyFile(of task: URLSessionTask) {
        guard task is URLSessionUploadTask, let name = task.taskDescription, Self.isBodyFile(name) else { return }
        try? FileManager.default.removeItem(at: bodyDirectory.appendingPathComponent(name))
    }
    
    private static func isBodyFile(_ name: String) -> Bool {
        let name = name as NSString
        return name.pathExtension == bodyFileExtension && UUID(uuidString: name.deletingPathExtension) != nil
    }
    
    /// Removes request bodies that were left behind, for example because the app was closed during a request.
    /// Requests expire after a day, so older files have no use, unless a background request still waits.
    /// Files made since the app started are left alone, because another client may still use them.
    /// A request in another background session that has waited more than a day can fail after a restart; the app can
    /// create the Assembly again.
    func removeOldBodyFiles(completion: @escaping () -> Void = {}) {
        let limit = min(Self.firstUse, Date().addingTimeInterval(-86400))
        session.getAllTasks { [bodyDirectory] tasks in
            let uploads = tasks.filter { $0 is URLSessionUploadTask }
            let namesInUse = Set(uploads.compactMap(\.taskDescription))
            // Tasks from earlier versions don't tell which file they use.
            guard uploads.allSatisfy({ $0.taskDescription != nil }) else { return completion() }

            DispatchQueue.global(qos: .utility).async {
                defer { completion() }
                let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey]
                let files = try? FileManager.default.contentsOfDirectory(
                    at: bodyDirectory,
                    includingPropertiesForKeys: Array(keys)
                )
                for file in files ?? [] where !namesInUse.contains(file.lastPathComponent) {
                    guard Self.isBodyFile(file.lastPathComponent),
                          let values = try? file.resourceValues(forKeys: keys),
                          values.isRegularFile == true,
                          let created = values.creationDate,
                          created < limit else { continue }
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
    
    func fetchStatus(assemblyURL: URL, completion: @escaping (Result<AssemblyStatus, TransloaditAPIError>) -> Void) {
        
        func makeRequest() -> URLRequest {
            var request = URLRequest(url: assemblyURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.httpMethod = "GET"
            request.setValue(Self.clientHeader, forHTTPHeaderField: "Transloadit-Client")
            return request
        }
        
        let task = session.dataTask(with: makeRequest())
        callbacks.register(URLSessionCompletionHandler(callback: { result in
            switch result {
            case .failure:
                completion(.failure(.couldNotFetchStatus))
            case .success((let data, _)):
                do {
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let status = try decoder.decode(AssemblyStatus.self, from: data)
                    completion(.success(status))
                } catch {
                    completion(.failure(.couldNotFetchStatus))
                }
            }
        }), for: task)
        task.resume()
    }
    
    func cancelAssembly(_ assembly: Assembly, completion: @escaping (Result<AssemblyStatus, TransloaditAPIError>) -> Void) {
        func makeRequest() -> URLRequest {
            var request = URLRequest(url: assembly.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.httpMethod = "DELETE"
            request.setValue(Self.clientHeader, forHTTPHeaderField: "Transloadit-Client")
            return request
        }
        
        let task = session.dataTask(with: makeRequest())
        callbacks.register(URLSessionCompletionHandler(callback: { result in
            switch result {
            case .failure:
                completion(.failure(.couldNotFetchStatus))
            case .success((let data, _)):
                do {
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let status = try decoder.decode(AssemblyStatus.self, from: data)
                    completion(.success(status))
                } catch {
                    completion(.failure(.couldNotFetchStatus))
                }
            }
        }), for: task)
        task.resume()
    }
}

class TransloaditCallbacks {
    private var callbacks = [URLSessionTask: URLSessionCompletionHandler]()
    private let syncQueue = DispatchQueue(label: "com.transloadit.callbacks")

    func register(_ callback: URLSessionCompletionHandler, for task: URLSessionTask) {
        syncQueue.sync {
            callbacks[task] = callback
        }
    }

    func remove(for task: URLSessionTask) {
        syncQueue.sync {
            callbacks[task] = nil
        }
    }

    func get(for task: URLSessionTask) -> URLSessionCompletionHandler? {
        return syncQueue.sync {
            return callbacks[task]
        }
    }
}

extension String {

    func hmac(key: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
        // The lengths are in bytes, not in characters.
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA384), key, key.utf8.count, self, utf8.count, &digest)
        let data = Data(digest)
        return data.map { String(format: "%02hhx", $0) }.joined()
    }

}

extension Array where Element == Step {
    /// Generate API friendly dictionary to create an Assembly, based on steps.
    var toDictionary: [String: Any] {
        var values = [String: Any]()
        
        for step in self {
            var combinedOptions = step.options
            combinedOptions["robot"] = step.robot
            values[step.name] = combinedOptions
        }
        
        return values
    }
}

// From Alamofire
extension CharacterSet {
    /// Creates a CharacterSet from RFC 3986 allowed characters.
    ///
    /// RFC 3986 states that the following characters are "reserved" characters.
    ///
    /// - General Delimiters: ":", "#", "[", "]", "@", "?", "/"
    /// - Sub-Delimiters: "!", "$", "&", "'", "(", ")", "*", "+", ",", ";", "="
    ///
    /// In RFC 3986 - Section 3.4, it states that the "?" and "/" characters should not be escaped to allow
    /// query strings to include a URL. Therefore, all "reserved" characters with the exception of "?" and "/"
    /// should be percent-escaped in the query string.
    public static let realURLQueryAllowed: CharacterSet = {
        let generalDelimitersToEncode = "#[]@/?+:" // does not include "?" or "/" due to RFC 3986 - Section 3.4
        let subDelimitersToEncode = "!$&'()*;="
        let encodableDelimiters = CharacterSet(charactersIn: "\(generalDelimitersToEncode)\(subDelimitersToEncode)")
        
        return CharacterSet.urlHostAllowed.subtracting(encodableDelimiters)
    }()
}
