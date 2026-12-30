import Foundation

/// Errors thrown by `TransloaditPoller.waitForProcessing()`.
public enum TransloaditPollerError: Error {
    /// The Assembly has no URL yet to fetch its status from.
    case noPollingURLAvailable
    /// The Assembly was canceled or aborted.
    case assemblyNotCompleted(AssemblyStatus.ProcessingStatus)
}

/// `TransloaditPoller` is returned by Transloadit when uploading files.
/// You can use the `pollAssemblyStatus` method to polling for a file status.
public final class TransloaditPoller {
    
    typealias Listener = (Result<AssemblyStatus, TransloaditError>) -> Void
    
    weak var transloadIt: Transloadit?
    var assemblyURL: URL? {
        get { syncQueue.sync { pollingURL } }
        set {
            syncQueue.sync { pollingURL = newValue }
            startPollingIfNeeded()
        }
    }
    
    private let didFinish: (TransloaditPoller) -> Void
    
    // Guards the properties below.
    private let syncQueue = DispatchQueue(label: "com.transloadit.poller")
    private var pollingURL: URL?
    private var isPolling = false
    private var statusListener: Listener?
    private var waiters = [Listener]()
    
    init(transloadit: Transloadit, didFinish: @escaping (TransloaditPoller) -> Void) {
        self.transloadIt = transloadit
        self.didFinish = didFinish
    }
    
    /// After making an assembly and uploading files, you can use this method to fetch the assembly's status.
    /// - Parameter completion: Will pass a result containing the current status (or an error if status can't be fetched).
    public func pollAssemblyStatus(completion: @escaping (Result<AssemblyStatus, TransloaditError>) -> Void) {
        syncQueue.sync {
            // While polling, the first listener stays.
            if !isPolling || statusListener == nil {
                statusListener = completion
            }
        }
        startPollingIfNeeded()
    }

#if compiler(>=5.5) && canImport(_Concurrency)
    @available(macOS 10.15, iOS 13, *)
    /// Async / Await alternative to wait for the processing to complete.
    /// Note that this will only return once the assembly is done processing.
    /// It throws if the assembly is canceled or aborted, or if its status can't be fetched.
    /// If you want intermediate statuses you can use `pollAssemblyStatus`.
    ///
    /// - Important: This method might run indefinitely if server doesn't respond.
    public func waitForProcessing() async throws {
        guard assemblyURL != nil else {
            throw TransloaditPollerError.noPollingURLAvailable
        }
        // TODO: Timeout?
        
        return try await withCheckedThrowingContinuation { continuation in
            let waiter: Listener = { result in
                switch result {
                case .success(let status):
                    switch status.processingStatus {
                    case .completed:
                        continuation.resume()
                    case .canceled, .aborted:
                        continuation.resume(throwing: TransloaditPollerError.assemblyNotCompleted(status.processingStatus))
                    case .executing, .replaying, .uploading:
                        break
                    }
                case .failure(let statusError):
                    continuation.resume(throwing: statusError)
                }
            }
            syncQueue.sync { waiters.append(waiter) }
            startPollingIfNeeded()
        }
    }
#endif

    private func startPollingIfNeeded() {
        let url: URL? = syncQueue.sync {
            guard !isPolling, statusListener != nil || !waiters.isEmpty, let url = pollingURL else { return nil }
            isPolling = true
            return url
        }
        
        if let url = url { pollStatus(assemblyURL: url) }
    }
    
    /// Keep fetching the status until the assembly is finished or the status can't be fetched.
    /// - Parameter assemblyURL: The url to check for the status
    private func pollStatus(assemblyURL: URL) {
        guard let transloadIt = transloadIt else {
            // Not directly, because a listener may start again right away.
            DispatchQueue.main.async {
                self.deliver(.failure(.couldNotFetchStatus(underlyingError: TransloaditAPIError.apiIsNil)), isLast: true)
            }
            return
        }

        // Keeps the poller alive until the last result.
        transloadIt.fetchStatus(assemblyURL: assemblyURL) { result in
            let status = (try? result.get())?.processingStatus
            // Polling also ends if the status can't be fetched.
            let isLast = status == nil || status == .completed || status == .canceled || status == .aborted
            self.deliver(result, isLast: isLast)
            
            if isLast {
                self.didFinish(self)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                    self.pollStatus(assemblyURL: assemblyURL)
                }
            }
        }
    }
    
    /// - Parameter isLast: Ends polling, so that a later call starts again.
    private func deliver(_ result: Result<AssemblyStatus, TransloaditError>, isLast: Bool) {
        let listeners: [Listener] = syncQueue.sync {
            defer {
                if isLast {
                    isPolling = false
                    statusListener = nil
                    waiters = []
                }
            }
            return [statusListener].compactMap { $0 } + waiters
        }
        listeners.forEach { $0(result) }
    }
    
}
