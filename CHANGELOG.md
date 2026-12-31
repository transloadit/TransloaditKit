# TransloaditKit Changelog

## Next

## 3.8.0

* API calls no longer follow redirects to another host. Creating and canceling an Assembly follow no redirects at all.
  With a background configuration, the system follows redirects by itself. The SDK then reports an error if the answer comes from another host.
* Starting an Assembly now works if the Template contains a `redirect_url`.
* Printing `Transloadit.Credentials` no longer shows the secret.

## 3.7.1

* Assemblies with Steps but without custom fields no longer send an empty `fields` object. 3.7.0 added it to the params that your app or your server signs, so a server that only accepts the params it expects could refuse them.
* The Podfile example for Xcode 27 in the README now changes only TUSKit.
* CocoaPods no longer accepts new versions, so this version is not in its registry. If you use CocoaPods, please add `:git` and `:tag` to the pod in your Podfile, as described in the README, or switch to Swift Package Manager.

## 3.7.0

* Raised the minimum supported versions to iOS 15.0 and macOS 12.0 in CocoaPods and Swift Package Manager, matching the targets used to validate 3.6.0 with Xcode 27. Aligned the example app's target with iOS 15.0. Apps supporting older OS versions must stay on 3.6.0 or earlier.
* CocoaPods no longer accepts new versions, so this version is not in its registry. If you use CocoaPods, please add `:git` and `:tag` to the pod in your Podfile, as described in the README, or switch to Swift Package Manager.
* Fixed the year of signature expiry dates. In the last days of December, signatures could be valid for one year too long.
* Requests to create an Assembly are no longer kept on the device after they are sent. The kept files contained the Auth Key, the signature, the Assembly instructions and your custom fields. They did not contain the Auth Secret or your users' files. Files left by earlier versions are removed the next time the app creates an Assembly, once they are a day old.
  If your app puts personal data in custom fields, please upgrade.
* Added the MIT `LICENSE` file referenced by the CocoaPods specification.
* Removed an unused session configuration binding and its compiler warning.
* File uploads now send the `Transloadit-Client` header too, so we can see the SDK version when you report a problem with an upload.
* Fixed `createAssembly(steps:)` dropping `customFields`, and `waitForProcessing()` never returning for canceled or aborted Assemblies; it now throws a `TransloaditPollerError`. Calling it more than once no longer hangs.
* Fixed Assemblies being rejected when Steps or fields contain text outside ASCII, such as `ë` or emoji.

## 3.6.0

* Added `Transloadit-Client` headers with the SDK name and version to assembly creation, status, and cancellation requests.
* Added `tusUploadChunkSize` to Transloadit initializers so apps can tune TUS chunking behavior, including single-request uploads with `0`.
* Clarified that `createAssembly(... andUpload ..., completion:)` completes after upload scheduling, not after file upload or processing completion.

## 3.5.0

* Allow clients to inject only an api key and provide a signature generator closure to calculate signatures for signing requests instead of injecting a key and secret. ([#42](https://github.com/transloadit/TransloaditKit/issues/42))

## 3.4.0

* Updated Package to depend on exact TUSKit version and removed call to removed method in TUSKit ([#41](https://github.com/transloadit/TransloaditKit/issues/41))

## 3.3.4

* Changed polling interval to 0.75s for checking assembly status

## 3.3.3

* Added data race protections, allowing for concurrent starting of assemblies

## 3.3.2
* Increased test coverage and utilities for testing in example app

## 3.3.1
* Background configuration was not set up fully correctly; this is now fixed
* TUSKit will always use a background configuration when uploading files
* Added a new initializer to TransloadIt that allows users to provide a URLSessionConfiguration instead of a URLSession

## 3.3.0

### Fixes
* Allow usage of URLSessions with background configuration to enable background uploads

## 3.2.0

### Fixes

### Added
* It's now possible to cancel a running Assembly
* Bumped TUSKit version
* Allow passing of custom fields to assembly creating by passing them to `createAssembly` methods

## 3.1.0

### Fixes
* Headers were set incorrectly when creating an assembly + uploading files immediately

### Added
* Allow running an assembly by templateID through both `Transloadit.createAssembly(templateId:...` methods
