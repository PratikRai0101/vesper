import SwiftUI
import UIKit

extension View {
    /// Hides the system navigation bar for a page with its own back button and
    /// keeps swiping back, which UIKit otherwise turns off together with the
    /// bar.
    func hidesNavigationBarKeepingSwipeBack() -> some View {
        toolbar(.hidden, for: .navigationBar)
            .background(SwipeBackEnabler().allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SwipeBackController { SwipeBackController() }
    func updateUIViewController(_ controller: SwipeBackController, context: Context) {}
}

private final class SwipeBackController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let navigation = navigationController else { return }
        SwipeBackDelegate.allow(navigation.interactivePopGestureRecognizer, in: navigation)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // The swipe that starts anywhere on the page, new in iPadOS 26.
            SwipeBackDelegate.allow(navigation.interactiveContentPopGestureRecognizer, in: navigation)
        }
        #endif
    }
}

/// Answers only "may the swipe begin" and leaves everything else, such as
/// giving way to a shelf that scrolls sideways, to UIKit's own delegate.
private final class SwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    @MainActor private static var key: UInt8 = 0
    private weak var navigation: UINavigationController?
    private weak var original: (any UIGestureRecognizerDelegate)?

    private init(navigation: UINavigationController, original: (any UIGestureRecognizerDelegate)?) {
        self.navigation = navigation
        self.original = original
    }

    @MainActor
    static func allow(_ recognizer: UIGestureRecognizer?, in navigation: UINavigationController) {
        guard let recognizer else { return }
        recognizer.isEnabled = true
        guard !(recognizer.delegate is SwipeBackDelegate) else { return }
        let delegate = SwipeBackDelegate(navigation: navigation, original: recognizer.delegate)
        // The recognizer holds its delegate weakly and outlives the page.
        objc_setAssociatedObject(recognizer, &key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        recognizer.delegate = delegate
    }

    /// Never on the root page: UIKit freezes when a swipe begins there.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let navigation else { return false }
        return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
    }

    override func responds(to selector: Selector!) -> Bool {
        // UIKit's delegate uses this one to turn away every touch while the
        // navigation bar is hidden.
        if NSStringFromSelector(selector) == "_gestureRecognizer:shouldReceiveEvent:" { return false }
        return super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }
}
