//
//  DarkModeManager.swift
//  Easydict
//
//  Created by Claude on 2025/1/30.
//  Copyright © 2025 izual. All rights reserved.
//

import AppKit
import Foundation

// MARK: - DarkModeManager

@objcMembers
class DarkModeManager: NSObject {
    // MARK: Lifecycle

    private override init() {
        super.init()
        // Result labels and icons read NSApp.effectiveAppearance while redrawing.
        // Notify only after AppKit applies the new appearance, including system changes.
        self.appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance) { app, _ in
            NotificationCenter.default.postDarkModeDidChangeNotification(isDark: app.isDarkMode)
        }
    }

    // MARK: Internal

    static let shared = DarkModeManager()

    func updateDarkMode(_ appearanceType: AppearanceType) {
        logInfo("Updating appearance mode: \(appearanceType)")
        AppearanceHelper.shared.updateAppAppearance(appearanceType)
    }

    // MARK: Private

    private var appearanceObservation: NSKeyValueObservation?
}
