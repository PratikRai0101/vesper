import UIKit

/// Receives background `URLSession` events for direct Downloads and hands the
/// system completion handler to the shared background transport.
final class VesperAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundDirectDownloadTransport.sessionIdentifier else {
            completionHandler()
            return
        }
        BackgroundDirectDownloadTransport.shared.handleBackgroundEvents(
            completionHandler: completionHandler
        )
    }
}
