import TUSKit
import Foundation

/// The errors that `Transloadit` can return
public enum TransloaditError: Error {
    case couldNotFetchStatus(underlyingError: Error)
    case couldNotCreateAssembly(underlyingError: Error)
    case couldNotUploadFile(underlyingError: Error)
    case couldNotClearCache(underlyingError: Error)
}

public enum SDKConfigurationError: Error {
    case missingClientSecret
}

public protocol TransloaditFileDelegate: AnyObject {

    func didStartUpload(assembly: Assembly, client: Transloadit)

    func didFinishUpload(assembly: Assembly, client: Transloadit)

    func progressFor(assembly: Assembly, bytesUploaded: Int, totalBytes: Int, client: Transloadit)

    /// Get the progress of all ongoing uploads combined
    ///
    /// - Important: The total is based on active uploads, so it will lower once files are uploaded.
    /// This is because it's ambiguous what the total is. E.g. You can be uploading 100 bytes, after 50 bytes are uploaded, let's say you add 150 more bytes, is the total then 250 or 200?
    /// And what if the upload is done, and you add 50 more. Is the total 50 or 300? or 250?
    ///
    /// As a rule of thumb: The total will be highest on the start, a good starting point is to compare the progress against that number.
    func totalProgress(bytesUploaded: Int, totalBytes: Int, client: Transloadit)

    /// Any type of error, maybe files couldn't be cleaned up on start. For instance.
    func didError(error: Error, client: Transloadit)
}

public typealias SignatureCompletion = (Result<String, Error>) -> Void
public typealias SignatureGenerator = (String, SignatureCompletion) -> Void

/// Use the `Transloadit` class to upload files using the underlying TUS protocol.
/// You can either create an Assembly by itself, or create an Assembly and  upload files to it right away.
///
/// To create an Assembly and without uploading files, please refer to `createAssembly(steps: completion)`
/// To create an Assembly and upload files and check the assembly status, use `createAssembly(steps: andUpload files: completion)`
///
/// To get granular feedback on file uploading and bytes, implement the `fileDelegate` property on `Transloadit`
public final class Transloadit {

    public struct Credentials {
        let key: String
        let secret: String?

        public init(key: String, secret: String?) {
            self.key = key
            self.secret = secret
        }
    }

    typealias FileId = UUID
    let pollers = TransloaditPollers()

    // "private" -- only exposed for unit testing
    let api: TransloaditAPI
    private let storageDir: URL?
    let tusUploadChunkSize: Int

    public var remainingUploads: Int {
        tusClient.remainingUploads
    }

    // "private" -- only exposed for unit testing
    let tusSessionConfig: URLSessionConfiguration
    lazy var tusClient: TUSClient = {
        let tusClient = try! TUSClient(
            server: URL(string:"https://www.transloadit.com")!,
            sessionIdentifier: "TransloadIt",
            sessionConfiguration: tusSessionConfig,
            storageDirectory: storageDir,
            chunkSize: tusUploadChunkSize
        )
        tusClient.delegate = self
        return tusClient
    }()

    public weak var fileDelegate: TransloaditFileDelegate?

    public var isUsingBackgroundConfiguration: (transloadit: Bool, tus: Bool) {
        return (api.configuration.identifier != nil, tusSessionConfig.identifier != nil)
    }

    /// Initialize Transloadit
    /// - Parameters:
    ///   - credentials: The credentials with required key and secret.
    ///   - session: A URLSession to use.
    ///   - storageDir: A storagedirectory to use. Used by underlying TUSKit mechanism to store files.
    ///   If left empty, no directory will be made when performing non-file related tasks, such as creating assemblies. However, if you start uploading files,
    ///   then TUS will make a directory, whether one you specify or a default one in the documents directory.
    ///   - tusUploadChunkSize: The TUS upload chunk size in bytes. Pass `0` to let TUSKit upload each file in one request, which can be useful for iOS background uploads because the system does not need to schedule a new task for every chunk.
    @available(*, deprecated, message: "Use the new init(credentials:sessionConfig:storageDir:) instead.")
    public init(
        credentials: Transloadit.Credentials,
        session: URLSession,
        storageDir: URL? = nil,
        tusUploadChunkSize: Int = 500 * 1024
    ) {
        self.api = TransloaditAPI(
            credentials: credentials,
            session: session,
            signatureGenerator: { parameterString, generationComplete in
                guard let secret = credentials.secret, !secret.isEmpty else {
                    generationComplete(.failure(SDKConfigurationError.missingClientSecret))
                    return
                }

                generationComplete(.success("sha384:" + parameterString.hmac(key: secret)))
            }
        )
        self.storageDir = storageDir
        self.tusSessionConfig = session.configuration.copyForUploads()
        self.tusUploadChunkSize = tusUploadChunkSize
    }

    /// Initialize Transloadit
    /// - Parameters:
    ///   - credentials: The credentials with required key and secret.
    ///   - sessionConfiguration: A URLSessionConfiguration to use.
    ///   - storageDir: A storagedirectory to use. Used by underlying TUSKit mechanism to store files.
    ///   If left empty, no directory will be made when performing non-file related tasks, such as creating assemblies. However, if you start uploading files,
    ///   then TUS will make a directory, whether one you specify or a default one in the documents directory.
    ///   - tusUploadChunkSize: The TUS upload chunk size in bytes. Pass `0` to let TUSKit upload each file in one request, which can be useful for iOS background uploads because the system does not need to schedule a new task for every chunk.
    public init(
        credentials: Transloadit.Credentials,
        sessionConfiguration: URLSessionConfiguration,
        storageDir: URL? = nil,
        tusUploadChunkSize: Int = 500 * 1024
    ) {
        self.api = TransloaditAPI(
            credentials: credentials,
            sessionConfiguration: sessionConfiguration,
            signatureGenerator: { parameterString, generationComplete in
                guard let secret = credentials.secret, !secret.isEmpty else {
                    generationComplete(.failure(SDKConfigurationError.missingClientSecret))
                    return
                }

                generationComplete(.success("sha384:" + parameterString.hmac(key: secret)))
            }
        )
        self.storageDir = storageDir
        self.tusSessionConfig = sessionConfiguration.copyForUploads()
        self.tusUploadChunkSize = tusUploadChunkSize
    }

    /// Initialize Transloadit without a secret, providing a signature generator.
    /// - Parameters:
    ///   - apiKey: Transloadit API key.
    ///   - sessionConfiguration: A URLSessionConfiguration to use.
    ///   - storageDir: A storagedirectory to use. Used by underlying TUSKit mechanism to store files.
    ///   If left empty, no directory will be made when performing non-file related tasks, such as creating assemblies. However, if you start uploading files,
    ///   then TUS will make a directory, whether one you specify or a default one in the documents directory.
    ///   - tusUploadChunkSize: The TUS upload chunk size in bytes. Pass `0` to let TUSKit upload each file in one request, which can be useful for iOS background uploads because the system does not need to schedule a new task for every chunk.
    ///   - signatureGenerator: A closure that's invoked to generate the signature for the API request. Implement your own logic to generate a valid
    ///   signature. Call the provided completion handler with your signed string or an error as needed.
    ///
    ///   For example, you can make a request to your backend to generate the signature for you. The closure is passed a string that holds all request params
    ///   that need to be signed. See https://transloadit.com/docs/api/authentication/ for more information on signature authentication.
    ///   The closure is invoked by the TransloaditAPI when needed.
    ///
    ///   ** Important:** It's up to the caller to ensure that all codepaths (eventually) call the completion handler. The SDK does not implement any timeouts or fallbacks.
    public init(
        apiKey: String, sessionConfiguration: URLSessionConfiguration,
        storageDir: URL? = nil,
        tusUploadChunkSize: Int = 500 * 1024,
        signatureGenerator: @escaping SignatureGenerator
    ) {
        let credentials = Transloadit.Credentials(key: apiKey, secret: nil)
        self.api = TransloaditAPI(
            credentials: credentials,
            sessionConfiguration: sessionConfiguration,
            signatureGenerator: signatureGenerator
        )
        self.storageDir = storageDir
        self.tusSessionConfig = sessionConfiguration.copyForUploads()
        self.tusUploadChunkSize = tusUploadChunkSize
    }

    @discardableResult
    /// Continue uploads where they were left off.
    /// - Returns: The assemblies that are still queued.
    public func start() -> [Assembly] {
        let idsAndContexts = tusClient.start()
        let assemblies = idsAndContexts.compactMap { (_, context) -> Assembly? in
            guard let context = context,
                  let assemblyStr = context["assembly"],
                  let assembly = Assembly(fromString: assemblyStr) else {
                      return nil
                  }
            return assembly
        }

        return assemblies
    }

    /// Stop all running uploads. But cache is intact so you can continue later.
    /// Also refer to : `reset()` to remove the cache.
    public func stopRunningUploads() {
        tusClient.stopAndCancelAll()
    }

    /// Stop all running uploads, reset local upload cache.
    /// - Throws: TransloaditError
    public func reset() throws {
        do {
            try tusClient.reset()
        } catch {
            throw TransloaditError.couldNotClearCache(underlyingError: error)
        }
    }

    /// Create an assembly, do not upload a file.
    ///
    /// This is useful for when you want to import a file from a different source, such as a third party storage service.
    ///
    /// If you wish to upload a file and check for its processing status, please refer to ` public func createAssembly(steps: andUpload files: completion:)`
    ///
    /// - Parameter steps: The steps of an Assembly.
    /// - Parameter expectedNumberOfFiles: The number of expected files to upload to this assembly
    /// - Parameter customFields: JSON-encodable dictionary of custom parameters to pass to the assembly creation
    /// - Parameter completion: The created assembly
    public func createAssembly(
      steps: [Step],
      expectedNumberOfFiles: Int = 1,
      customFields: [String: String] = [:],
      completion: @escaping (Result<Assembly, TransloaditError>) -> Void
    ) {
        api.createAssembly(
          steps: steps,
          expectedNumberOfFiles: expectedNumberOfFiles,
          customFields: customFields) { result in
            let transloaditResult = result.mapError { error in TransloaditError.couldNotCreateAssembly(underlyingError: error) }
            completion(transloaditResult)
        }
    }


    /// Create an assembly, do not upload a file.
    ///
    /// This is useful for when you want to import a file from a different source, such as a third party storage service.
    ///
    /// If you wish to upload a file and check for its processing status, please refer to ` public func createAssembly(templateId: andUpload files: completion:)`
    ///
    /// - Parameters:
    ///   - templateId: The templateId to use for this assembly
    ///   - expectedNumberOfFiles: The number of expected files to upload to this assembly
    ///   - customFields: JSON-encodable dictionary of custom parameters to pass to the assembly creation
    ///   - completion: The created Assembly
    public func createAssembly(
      templateId: String,
      expectedNumberOfFiles: Int = 1,
      customFields: [String: String] = [:],
      completion: @escaping (Result<Assembly, TransloaditError>) -> Void
    ) {
        api.createAssembly(
          templateId: templateId,
          expectedNumberOfFiles: expectedNumberOfFiles,
          customFields: customFields
        ) { result in
            let transloaditResult = result.mapError { error in TransloaditError.couldNotCreateAssembly(underlyingError: error) }
            completion(transloaditResult)
        }
    }

    @discardableResult
    /// Create an assembly from a Template and upload one or more files to it using the TUS protocol.
    ///
    /// The completion handler is called after the Assembly is created and the TUS uploads are scheduled.
    /// Use `TransloaditFileDelegate.didFinishUpload` for upload completion and `pollAssemblyStatus` for processing completion.
    /// - Parameters:
    ///   - templateId: The templateId to use for this assembly
    ///   - files: Paths to the files to upload
    ///   - customFields: JSON-encodable dictionary of custom parameters to pass to the assembly creation
    ///   - completion: The created Assembly after TUS uploads have been scheduled
    public func createAssembly(
      templateId: String,
      andUpload files: [URL],
      customFields: [String: String] = [:],
      completion: @escaping (Result<Assembly, TransloaditError>) -> Void
    )  -> TransloaditPoller {
        let poller = TransloaditPoller(transloadit: self, didFinish: { [weak self] poller in
            guard let self = self else { return }
            self.pollers.remove(poller, for: files)
        })

        if let existingPoller = self.pollers.get(for: files), existingPoller === poller {
            assertionFailure("Transloadit: Somehow already got a poller for this url and these files")
        }

        createAssembly(
          templateId: templateId,
          expectedNumberOfFiles: files.count,
          customFields: customFields,
          completion: { [weak self] result in
            guard let self = self else { return }

            do {
                let assembly = try result.get()
                try self.tusClient.uploadFiles(
                    filePaths: files,
                    uploadURL: assembly.tusURL,
                    customHeaders: [:],
                    context: ["assembly": assembly.description, "fieldname": "file-input", "assembly_url": assembly.url.absoluteString]
                )

                poller.assemblyURL = assembly.url

                completion(.success(assembly))
            } catch let error where error is TransloaditAPIError {
                completion(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
            } catch {
                completion(.failure(TransloaditError.couldNotUploadFile(underlyingError: error)))
            }
        })

        pollers.register(poller, for: files)

        return poller
    }

    /// Create an assembly and upload one or more files to it using the TUS protocol.
    ///
    /// Returns a poller that you can use to check its processing status. You don't need to retain the poller, the `TransloadIt` instance will do that for you.
    ///
    /// TIP: You can set transloadit's `delegate` for details about the file uploading.
    /// - Parameters:
    ///   - steps: The steps of an assembly.
    ///   - files: Paths to the files to upload
    ///   - customFields: JSON-encodable dictionary of extra parameters to send along with assembly creation
    ///   - completion: completion handler, called after the Assembly is created and the TUS uploads are scheduled. This does not mean that file uploads or processing have finished. Use `TransloaditFileDelegate.didFinishUpload` for upload completion and `pollAssemblyStatus` for processing completion.
    ///
    /// Below you can see how you can create an assembly and poll for its upload status
    ///```swift
    ///
    ///       transloadit.createAssembly(steps: [resizeStep], andUpload: files, completion: { assemblyResult in
    ///           // received assembly response; uploads are scheduled, not necessarily finished
    ///           print(assemblyResult)
    ///       }).pollAssemblyStatus { pollingResult in
    ///           // received polling status
    ///           print(pollingResult)
    ///       }
    ///```
    @discardableResult
    public func createAssembly(
      steps: [Step],
      andUpload files: [URL],
      customFields: [String: String] = [:],
      completion: @escaping (Result<Assembly, TransloaditError>) -> Void
    )  -> TransloaditPoller {
        let poller = TransloaditPoller(transloadit: self, didFinish: { [weak self] poller in
            guard let self = self else { return }
            self.pollers.remove(poller, for: files)
        })

        if let existingPoller = self.pollers.get(for: files), existingPoller === poller {
            assertionFailure("Transloadit: Somehow already got a poller for this url and these files")
        }

        createAssembly(
            steps: steps,
            expectedNumberOfFiles: files.count,
            customFields: customFields,
            completion: { [weak self] result in
                guard let self = self else { return }

                do {
                    let assembly = try result.get()
                    try self.tusClient.uploadFiles(
                        filePaths: files,
                        uploadURL: assembly.tusURL,
                        customHeaders: [:],
                        context: ["assembly": assembly.description, "fieldname": "file-input", "assembly_url": assembly.url.absoluteString]
                    )

                    poller.assemblyURL = assembly.url

                    completion(.success(assembly))
                } catch let error where error is TransloaditAPIError {
                    completion(.failure(TransloaditError.couldNotCreateAssembly(underlyingError: error)))
                } catch {
                    completion(.failure(TransloaditError.couldNotUploadFile(underlyingError: error)))
                }
            })

        pollers.register(poller, for: files)
        return poller
    }

 #if compiler(>=5.5) && canImport(_Concurrency)

    @available(macOS 10.15, iOS 13, *)
    public func createAssembly(
      steps: [Step],
      expectedNumberOfFiles: Int = 1,
      customFields: [String: String] = [:]
    ) async throws -> Assembly {
        return try await withCheckedThrowingContinuation { continuation in
            createAssembly(
              steps: steps,
              expectedNumberOfFiles: expectedNumberOfFiles,
              customFields: customFields,
              completion: { result in
                switch result {
                case .success(let assembly):
                    continuation.resume(returning: assembly)
                case .failure(let transloaditError):
                    continuation.resume(throwing: transloaditError)
                }
            })
        }
    }

    @available(macOS 10.15, iOS 13, *)
    public func createAssembly(
      steps: [Step],
      andUpload files: [URL],
      customFields: [String: String] = [:]
    ) async throws -> (Assembly, TransloaditPoller) {

        return try await withCheckedThrowingContinuation({ continuation in
            var poller: TransloaditPoller!
            poller = createAssembly(
                steps: steps,
                andUpload: files,
                customFields: customFields
            ) { result in

                switch result {
                case .success(let assembly):
                    continuation.resume(returning: (assembly, poller))
                case .failure(let transloaditError):
                    continuation.resume(throwing: transloaditError)
                }
            }
        })
    }

#endif

    /// Retrieve the status of an Assembly.
    /// - Parameters:
    ///   - assemblyURL: The url to use
    ///   - completion: A handler that's called when the status fetching call is completed.
    public func fetchStatus(assemblyURL: URL, completion: @escaping (Result<AssemblyStatus, TransloaditError>) -> Void) {
        api.fetchStatus(assemblyURL: assemblyURL) { result in
            completion(result.mapError { error in TransloaditError.couldNotFetchStatus(underlyingError: error) })
        }
    }
    /// Allows cancellation of an assembly and any in progress uploads associated with it.
    /// - Parameters:
    ///   - assembly: The assembly to cancel
    ///   - completion: A handler that's called when the assembly is cancelled.
    public func cancelAssembly(_ assembly: Assembly, completion: @escaping (Result<AssemblyStatus, TransloaditError>) -> Void) {
        api.cancelAssembly(assembly) { result in
            completion(result.mapError { error in TransloaditError.couldNotFetchStatus(underlyingError: error) })
        }
    }
}

extension Transloadit.Credentials: CustomStringConvertible, CustomReflectable {
    /// Does not contain the secret, so that it can be printed.
    public var description: String {
        "Credentials(key: \"\(key)\", secret: \(secretDescription))"
    }

    /// Used by `dump`.
    public var customMirror: Mirror {
        Mirror(self, children: ["key": key, "secret": secretDescription], displayStyle: .struct)
    }

    private var secretDescription: String {
        secret == nil ? "nil" : "hidden"
    }
}

extension Transloadit: TUSClientDelegate {

    public func didStartUpload(id: UUID, context: [String : String]?, client: TUSClient) {
        guard let fileDelegate = fileDelegate,
              let assembly = context.flatMap(extractAssemblyFrom) else {
                  return
              }

        fileDelegate.didStartUpload(assembly: assembly, client: self)
    }

    public func didFinishUpload(id: UUID, url: URL, context: [String : String]?, client: TUSClient) {
        guard let fileDelegate = fileDelegate,
              let assembly = context.flatMap(extractAssemblyFrom) else {
                  return
              }

        fileDelegate.didFinishUpload(assembly: assembly, client: self)
    }

    public func fileError(error: TUSClientError, client: TUSClient) {
        fileDelegate?.didError(error: error, client: self)
    }

    public func progressFor(id: UUID, context: [String: String]?, bytesUploaded: Int, totalBytes: Int, client: TUSClient) {

        guard let fileDelegate = fileDelegate,
              let assembly = context.flatMap(extractAssemblyFrom) else {
                  return
              }

        // @Improvement: TUSKit handles multi-uploads for a file. But an Assembly also supports multiple files.
        // An improvement would be to track multiple files and pass that.
        fileDelegate.progressFor(assembly: assembly, bytesUploaded: bytesUploaded, totalBytes: totalBytes, client: self)
    }

    public func totalProgress(bytesUploaded: Int, totalBytes: Int, client: TUSClient) {
        fileDelegate?.totalProgress(bytesUploaded: bytesUploaded, totalBytes: totalBytes, client: self)
    }

    public func uploadFailed(id: UUID, error: Error, context: [String : String]?, client: TUSClient) {
        fileDelegate?.didError(error: error, client: self)
    }
}

class TransloaditPollers {
    private var pollers = [[URL]: TransloaditPoller]()
    private var syncQueue = DispatchQueue(label: "com.transloadit.pollers")

    func register(_ poller: TransloaditPoller, for files: [URL]) {
        syncQueue.sync {
            self.pollers[files] = poller
        }
    }

    /// Keeps a newer poller for the same files.
    func remove(_ poller: TransloaditPoller, for files: [URL]) {
        syncQueue.sync {
            if self.pollers[files] === poller {
                self.pollers[files] = nil
            }
        }
    }

    func get(for files: [URL]) -> TransloaditPoller? {
        return syncQueue.sync {
            return self.pollers[files]
        }
    }
}


/// Small helper function to get an `Assembly` out of a context from TUSKit.
/// - Parameter context: A dictionary that's passed when uploading a file via TUSKit
/// - Returns: An Assembly, if one is found and can be converted.
private func extractAssemblyFrom(context: [String: String]) -> Assembly? {
    guard let assemblyStr = context["assembly"],
          let assembly = Assembly(fromString: assemblyStr) else {
              return nil
    }

    return assembly
}
