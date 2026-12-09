import Foundation

// MARK: - Desktop Pet True Lazy Mount Accessors

extension AppState {
    /// True lazy mount: when Desktop Pet is disabled, `PetCompanionController` is never instantiated
    /// at app launch or during dictation.
    public var petControllerIfLoaded: PetCompanionController? {
        PetCompanionController.sharedIfInitialized
    }

    public var petController: PetCompanionController {
        let ctrl = PetCompanionController.shared
        if ctrl.onOpenPetSettingsTab == nil {
            ctrl.onOpenPetSettingsTab = { [weak self] in
                self?.selectedTab = .pet
                TypeZeroAppDelegate.openMainWindowAction?()
            }
        }
        return ctrl
    }
}
