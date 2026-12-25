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
        // Store the handler before creating the session so a fast completion
        // can never miss it.
        BackgroundDirectDownloadTransport.shared.handleBackgroundEvents(
            completionHandler: completionHandler
        )
    }
}
