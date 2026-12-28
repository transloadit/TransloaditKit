//
//  URLSessionConfiguration+Copying.swift
//  TransloaditKit
//
//  Created by Donny Wals on 27/11/2024.
//

import Foundation

extension URLSessionConfiguration {
    func copy(withIdentifier newIdentifier: String) -> URLSessionConfiguration {
        if self.identifier != nil {
            let copy = URLSessionConfiguration.background(withIdentifier: newIdentifier)
            copy.requestCachePolicy = requestCachePolicy
            copy.timeoutIntervalForRequest = timeoutIntervalForRequest
            copy.timeoutIntervalForResource = timeoutIntervalForResource
            copy.networkServiceType = networkServiceType
            copy.allowsCellularAccess = allowsCellularAccess
            copy.isDiscretionary = isDiscretionary
            copy.connectionProxyDictionary = connectionProxyDictionary
            copy.httpShouldUsePipelining = httpShouldUsePipelining
            copy.httpShouldSetCookies = httpShouldSetCookies
            copy.httpCookieAcceptPolicy = httpCookieAcceptPolicy
            copy.httpAdditionalHeaders = httpAdditionalHeaders
            copy.httpMaximumConnectionsPerHost = httpMaximumConnectionsPerHost
            copy.httpCookieStorage = httpCookieStorage
            copy.urlCredentialStorage = urlCredentialStorage
            copy.urlCache = urlCache
            copy.shouldUseExtendedBackgroundIdleMode = shouldUseExtendedBackgroundIdleMode
            copy.protocolClasses = protocolClasses
            return copy
        } else {
            return self.copy() as! URLSessionConfiguration
        }
    }

    /// A copy for TUS uploads. The client header is set here and not per upload, because TUSKit stores the headers of
    /// an upload. A resumed upload would otherwise send the SDK version that started it.
    func copyForUploads() -> URLSessionConfiguration {
        let configuration = copy(withIdentifier: "com.transloadit.tus.bg")
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["Transloadit-Client"] = TransloaditAPI.clientHeader
        configuration.httpAdditionalHeaders = headers
        return configuration
    }
}
