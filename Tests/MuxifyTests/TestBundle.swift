import Foundation
import XCTest

/// The test bundle's principal class: XCTest makes one on the main thread when it loads the bundle, before the
/// first test runs. The tests run the app's code with no app around it, so an alert would open on the user's
/// screen and wait there; here each one fails the test instead. A test that expects an alert replaces
/// `WorkspaceStore.showAlert` or `ModalAlert.present` itself.
final class TestBundle: NSObject {
    override init() {
        super.init()
        MainActor.assumeIsolated {
            ModalAlert.present = { request in
                XCTFail("A test opened the alert \"\(request.title)\": \(request.text) No window opens in a test: "
                        + "replace store.showAlert or ModalAlert.present in the test that leads to it. A Task that "
                        + "an earlier test started can also lead to it.")
                return request.buttons.count - 1
            }
        }
    }
}
