import Foundation

final class FolioReleaseTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maxBytes: UInt64
    private let allowsWebRedirects: Bool
    private let update: @Sendable (Double) -> Void

    init(maxBytes: UInt64, allowsWebRedirects: Bool = false, update: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.maxBytes = maxBytes
        self.allowsWebRedirects = allowsWebRedirects
        self.update = update
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten >= 0, UInt64(totalBytesWritten) <= maxBytes else { downloadTask.cancel(); return }
        update(Double(totalBytesWritten) / Double(max(1, maxBytes)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host(), url.user() == nil,
              host.hasSuffix(".githubusercontent.com") || (allowsWebRedirects && host == "github.com") else {
            completionHandler(nil)
            return
        }
        var redirected = request
        redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(redirected)
    }
}
