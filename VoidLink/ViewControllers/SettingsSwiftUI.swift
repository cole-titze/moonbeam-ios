//
//  SettingsSwiftUI.swift
//  Moonbeam
//
//  Created by True砖家 on 2026/9/5.
//  Copyright © 2026 True砖家 on Bilibili. All rights reserved.
//

import Combine
#if !os(tvOS)
import CoreMotion
#endif
import GameController
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VideoToolbox

private var settingsSwiftUIStoreAssociationKey: UInt8 = 0
private var settingsSwiftUIHostAssociationKey: UInt8 = 0
private let settingsSectionFoldIdentifiers = SettingsSectionID.allCases.map(\.rawValue)
/// Favorites starts open; every other section starts closed.
private func settingsSectionDefaultExpanded(_ identifier: String) -> Bool {
    identifier == SettingsSectionID.favorites.rawValue
        || identifier == SettingsSectionID.hostMode.rawValue
        || identifier == SettingsSectionID.vnc.rawValue
        || identifier == SettingsSectionID.rdp.rawValue
}

// The sidebar follows the Hosts screen's Sunshine | VNC | RDP mode (iOS):
// in VNC/RDP it shows only those settings. MainFrameViewController owns the
// mode; these match its key and RemoteDesktopSettings' keys.
private let hostModeDefaultsKey = "MBHostMode"
private let hostModeRequestedNotification = Notification.Name("MBHostModeRequested")
private let hostModeDidChangeNotification = Notification.Name("MBHostModeDidChange")
private func remoteDesktopDefaultsKey(_ name: String, _ hostProtocol: HostProtocol) -> String {
    "MBRemoteDesktop.\(hostProtocol == .RDP ? "RDP" : "VNC").\(name)"
}
/// Mac Encryption is shown in both the VNC and Sunshine settings; keep both rows in step.
private func saveMacEncryption(_ session: SettingsSession, _ value: Bool) {
    session.itemRegistry.vncMacEncryption.value = value
    session.itemRegistry.sunshineMacEncryption.value = value
    UserDefaults.standard.set(value, forKey: remoteDesktopDefaultsKey("macEncryption", .VNC))
}
/// A VNC/RDP on/off setting with its default when never set.
private func remoteDesktopFlag(_ name: String, _ hostProtocol: HostProtocol, default defaultValue: Bool) -> Bool {
    let key = remoteDesktopDefaultsKey(name, hostProtocol)
    return UserDefaults.standard.object(forKey: key) == nil ? defaultValue : UserDefaults.standard.bool(forKey: key)
}
// Pointer Speed, matching RemoteDesktopSettings (which tvOS doesn't build).
private let pointerSpeedDidChangeNotification = Notification.Name("MBRemoteDesktopPointerSpeedDidChange")
private let pointerSpeedRange: ClosedRange<Double> = 0.5...4
private func savedPointerSpeed(_ hostProtocol: HostProtocol) -> Double {
    let key = remoteDesktopDefaultsKey("pointerSpeed", hostProtocol)
    guard UserDefaults.standard.object(forKey: key) != nil else { return 1.5 }
    let saved = UserDefaults.standard.double(forKey: key)
    return min(max(saved, pointerSpeedRange.lowerBound), pointerSpeedRange.upperBound)
}
/// Applies the Favorites-open / rest-closed defaults once over any saved
/// fold states from before Favorites became a section.
private let settingsSectionFoldDefaultsResetKey = "SettingsSectionFoldDefaultsFavoritesSection"
/// Favorite rows repeat a setting that also has a row in its own section, so
/// they get their own navigation/highlight identifiers.
private let settingsFavoriteRowNavigationPrefix = "favoriteSettings-"
private let settingsNavigationSelectionKey = "SettingsControllerNavigationHighlightedIdentifier"
private let settingsFavoriteIdentifiersKey = "FavoriteSettingStackIdentifiers"
private let settingsSectionFoldAnimationDuration = PublicUtils.iOS26Available ? 0.2 : 0
private let settingsEmergingHighlightPhaseDuration = 0.2

/// Purchase results can arrive after SettingsViewController has been dismissed.
/// Keep this observer independent from a settings session so an interrupted
/// purchase cannot leave Pencil Pro-only values persisted while the menu is
/// closed.
private enum PencilProInterruptedPurchaseReset {
    private static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: AddOnProduct.PencilProPack.purchaseAbortedNotification(),
        object: nil,
        queue: .main
    ) { _ in
        let dataManager = DataManager()
        if let settings = dataManager.retrieveSettings() {
            settings.pencilTickMode = NSNumber(value: PencilTickMode.disabled.rawValue)
            settings.pencilTipOffsetX = 0
            settings.pencilTipOffsetY = 0
            dataManager.saveData()
        }

        let profileManager = OSCProfilesManager.sharedManager(CGRect.zero)
        let profile = profileManager.getSelectedProfile()
        profile.pressureCurveEnabled = false
        profile.doubleTapShorcutEnabled = false
        profile.squeezeShorcutEnabled = false
        profile.pencilPausesNativeTouch = false
        profile.disablePencilSlideGestures = false
        profileManager.replaceSelectedProfile(with: profile, overwriteDefault: true)
    }

    static func install() {
        _ = observer
    }
}

private let settingsBitrateTable: [Double] = [
    500, 1_000, 1_500, 2_000, 2_500, 3_000, 4_000, 5_000, 6_000, 7_000,
    8_000, 9_000, 10_000, 11_000, 12_000, 13_000, 14_000, 15_000, 16_000, 17_000,
    18_000, 19_000, 20_000, 21_000, 22_000, 23_000, 24_000, 25_000, 26_000, 27_000,
    28_000, 29_000, 30_000, 31_000, 32_000, 33_000, 34_000, 35_000, 36_000, 37_000,
    38_000, 39_000, 40_000, 41_000, 42_000, 43_000, 44_000, 45_000, 46_000, 47_000,
    48_000, 49_000, 50_000, 51_000, 52_000, 53_000, 54_000, 55_000, 56_000, 57_000,
    58_000, 59_000, 60_000, 61_000, 62_000, 63_000, 64_000, 65_000, 66_000, 67_000,
    68_000, 69_000, 70_000, 80_000, 90_000, 100_000, 110_000, 120_000, 130_000, 140_000,
    150_000, 160_000, 170_000, 180_000, 200_000, 220_000, 240_000, 260_000, 280_000, 300_000,
    320_000, 340_000, 360_000, 380_000, 400_000, 420_000, 440_000, 460_000, 480_000, 500_000,
    520_000, 540_000, 560_000, 580_000, 600_000, 620_000, 640_000, 660_000, 680_000, 700_000,
    720_000, 740_000, 760_000, 780_000, 800_000
]

private func settingsBitrateIndex(for bitrate: Double) -> Int {
    settingsBitrateTable.firstIndex(where: { bitrate <= $0 }) ?? (settingsBitrateTable.count - 1)
}

@MainActor
private var settingsTitleWidthCache: [String: CGFloat] = [:]

@MainActor
private func settingsTitleWidth(_ title: String) -> CGFloat {
    if let cached = settingsTitleWidthCache[title] { return cached }
    let width = (title as NSString).size(
        withAttributes: [.font: UIFont.systemFont(ofSize: 17)]
    ).width
    settingsTitleWidthCache[title] = width
    return width
}

/// Mirrors SettingsViewController's velocity-factor slider mapping. The item
/// model stores the UI slider position while Settings/OSCProfile store the
/// resulting business multiplier.
///

private var usesSwiftUIScroll: Bool = {
    return PublicUtils.iOS18Available && PublicUtils.isIPhone
}()

private let enablesSectionHitTestCulling = true
private let settingsSectionHitTestScrollTickInterval = PublicUtils.refreshRate >= 110 ? 36 : 22
private let settingsSectionHitTestViewportPadding: CGFloat = 80
private let settingsContinuousInteractionScrollSuppressionDuration: TimeInterval = 0.75

private let settingsNavigationGeometryRestoreDelay: TimeInterval = 0.2
private let settingsInitialSectionHitTestWarmUpDelay: TimeInterval = settingsNavigationGeometryRestoreDelay + 0.02

private func settingsVelocitySliderPosition(for factor: CGFloat) -> Double {
    let value = Double(factor)
    return value < 2 ? value * 100 : (value - 2) * 100 / 5 + 200
}

private func settingsVelocityDisplayPercent(for sliderPosition: Double) -> Double {
    guard sliderPosition > 200 else { return sliderPosition }
    return 200 + Double(Int(sliderPosition) % 200) * 5
}

private func settingsVelocityFactor(for sliderPosition: Double) -> CGFloat {
    CGFloat(settingsVelocityDisplayPercent(for: sliderPosition) / 100)
}

private enum SettingsRenderingBackend: Int {
    case standard = 0
    case metal = 1
}

@available(iOS 13.0, tvOS 13.0, *)
private var settingsSectionFoldAnimation: Animation {
    .timingCurve(
        0.32, 0,
        0.2, 1,
        duration: settingsSectionFoldAnimationDuration
    )
}

private struct SettingsLegacyHelpContent {
    let messageKey: String
    let learnMoreURLKey: String?
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsInfoButtonControl: UIViewRepresentable {
    let isGameProfileSetting: Bool
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void
        var isGameProfileSetting: Bool?
        var tintColor: UIColor?

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func tapped() {
            action()
        }
    }

    private var configuredImage: UIImage? {
        if isGameProfileSetting {
            if PublicUtils.isTVOS {
                return UIImage(
                    systemName: "gamecontroller.circle",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 18.3, weight: .regular)
                )
            }
            if PublicUtils.iOS18Available {
                return UIImage(
                    systemName: "gamecontroller.circle",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.5, weight: .medium)
                )
            }
            return UIImage(named: "gamecontroller.circle.17")?.withRenderingMode(.alwaysTemplate)
        }
        if PublicUtils.isTVOS {
            return UIImage(
                systemName: "info.circle",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18.3, weight: .regular)
            )
        }
        if PublicUtils.iOS18Available {
            return UIImage(
                systemName: "info.circle",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.4, weight: .medium)
            )
        }
        return UIImage(
            systemName: "info.circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.5, weight: .regular)
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.adjustsImageWhenHighlighted = false
        button.tintColor = ThemeManager.appPrimaryColor
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        button.accessibilityIdentifier = "infoButton"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        let tintColor = ThemeManager.appPrimaryColor
        if context.coordinator.tintColor != tintColor {
            button.tintColor = tintColor
            context.coordinator.tintColor = tintColor
        }
        if context.coordinator.isGameProfileSetting != isGameProfileSetting {
            button.setImage(configuredImage, for: .normal)
            context.coordinator.isGameProfileSetting = isGameProfileSetting
        }
        if !button.isUserInteractionEnabled {
            button.isUserInteractionEnabled = true
        }
    }
}

/// The persistence domain of a settings stack.  UIKit exposed this as
/// `UIStackView.isGameProfileSetting`; keeping it in the row descriptor makes
/// the visual/help/navigation behavior a property of the template rather than
/// a per-section special case.
enum SettingsPersistenceScope {
    case xcdata
    case gameProfile
}

/// Data equivalent of the static branches in
/// -[SettingsViewController infoButtonTapped:]. Game Profile augmentation is
/// applied by the shared row descriptor, after this ordinary help lookup.
private let settingsLegacyHelpByStackIdentifier: [String: SettingsLegacyHelpContent] = [
    // Video
    "hostModeStack": .init(messageKey: "Which hosts the Hosts screen shows, and which settings are here. You can also switch with the tabs at the bottom of the Hosts screen.", learnMoreURLKey: nil),
    "vncTouchModeStack": .init(messageKey: "Direct: tap where you touch to click, two-finger tap to right-click, drag to drag.\n\nTrackpad: drag to move the pointer, tap to click, two-finger tap to right-click. Touch and hold, then drag, to drag.", learnMoreURLKey: nil),
    "rdpTouchModeStack": .init(messageKey: "Direct: tap where you touch to click, two-finger tap to right-click, drag to drag.\n\nTrackpad: drag to move the pointer, tap to click, two-finger tap to right-click. Touch and hold, then drag, to drag.", learnMoreURLKey: nil),
    "vncReverseScrollingStack": .init(messageKey: "Off: the content follows your fingers, as on iPhone and iPad.", learnMoreURLKey: nil),
    "rdpReverseScrollingStack": .init(messageKey: "Off: the content follows your fingers, as on iPhone and iPad.", learnMoreURLKey: nil),
    "vncPointerSpeedStack": .init(messageKey: "Trackpad mode only: how far the pointer moves for your finger's movement. You can also change it while connected with the speedometer button.", learnMoreURLKey: nil),
    "rdpPointerSpeedStack": .init(messageKey: "Trackpad mode only: how far the pointer moves for your finger's movement. You can also change it while connected with the speedometer button.", learnMoreURLKey: nil),
    "vncPictureQualityStack": .init(messageKey: "Fewer Colors uses 16-bit color: about a third less data, for slow networks. Used the next time you connect.", learnMoreURLKey: nil),
    "vncClipboardStack": .init(messageKey: "Text the computer copies is copied on this device too. To send this device's clipboard, press ⌘V on a hardware keyboard. Text only; characters outside Western European languages become \"?\".", learnMoreURLKey: nil),
    "vncViewOnlyStack": .init(messageKey: "See the screen without sending taps, typing or scrolling. Unlock Mac still types your password.", learnMoreURLKey: nil),
    "vncMacEncryptionStack": .init(messageKey: "Encrypts the screen, typing and clipboard with a Mac's own Screen Sharing encryption, and shows a lock in the controls. Also used by Unlock Mac. If a Mac won't connect, turn this off. Other VNC servers use TLS when they offer it, whatever this setting.", learnMoreURLKey: nil),
    "sunshineMacEncryptionStack": .init(messageKey: "Unlock Mac logs in to the Mac over Screen Sharing before the stream starts. This encrypts that connection with the Mac's own Screen Sharing encryption. If Unlock Mac won't connect, turn this off. Same setting as Mac Encryption in the VNC settings.", learnMoreURLKey: nil),
    "quitAppOnDisconnectStack": .init(messageKey: "When you disconnect, also quit the app on the host, as Quit App does: Sunshine runs its end-of-stream commands at once (on a Mac, the screen sized to this device goes away). Losing the connection or leaving Moonbeam doesn't quit, so you can still resume.", learnMoreURLKey: nil),
    "vncKeepScreenOnStack": .init(messageKey: "This device doesn't dim or lock while connected.", learnMoreURLKey: nil),
    "rdpKeepScreenOnStack": .init(messageKey: "This device doesn't dim or lock while connected.", learnMoreURLKey: nil),
    "vncReconnectStack": .init(messageKey: "If the connection drops, for example after this device sleeps, connect again with the same login (up to 3 tries).", learnMoreURLKey: nil),
    "rdpReconnectStack": .init(messageKey: "If the connection drops, for example after this device sleeps, connect again with the same login (up to 3 tries). Not after signing out or disconnecting on the PC.", learnMoreURLKey: nil),
    "rdpDisplayScaleStack": .init(messageKey: "How large Windows draws text and apps. Auto matches this device's screen at Fit Screen, like the Windows App, and leaves it to Windows at other sizes. Used the next time you connect.", learnMoreURLKey: nil),
    "rdpNetworkStack": .init(messageKey: "Low Bandwidth turns off the wallpaper, font smoothing and animations and uses fewer colors, for slow connections. Used the next time you connect.", learnMoreURLKey: nil),
    "rdpSoundStack": .init(messageKey: "Where the PC's sound plays: not at all, on the PC's own speakers, or on this device. Used the next time you connect.", learnMoreURLKey: nil),
    "rdpClipboardStack": .init(messageKey: "Text the PC copies is copied on this device too. To send this device's clipboard, press ⌘V on a hardware keyboard: it pastes on the PC. Used the next time you connect.", learnMoreURLKey: nil),
    "rdpDesktopSizeStack": .init(messageKey: "The Windows desktop size. Used the next time you connect.", learnMoreURLKey: nil),
    "bitrateStack": .init(messageKey: "bitrateStackTip", learnMoreURLKey: nil),
    "hdrStack": .init(messageKey: "hdrStackTip", learnMoreURLKey: nil),
    "yuv444Stack": .init(messageKey: "yuv444StackTip", learnMoreURLKey: nil),
    "framePacingStack": .init(messageKey: "framePacingStackTip", learnMoreURLKey: nil),
    "interpolationLevelStack": .init(messageKey: "frameInterpolationResolutionTip", learnMoreURLKey: nil),
    "streamDimensionScaleStack": .init(messageKey: "streamDimensionScaleStackTip", learnMoreURLKey: nil),
    "asyncFrameDequeueStack": .init(messageKey: "asyncFrameDequeueStackTip", learnMoreURLKey: nil),
    "pipStack": .init(messageKey: "pipStackTip", learnMoreURLKey: nil),

    // Touch Control
    "touchModeStack": .init(messageKey: "touchModeStackTip", learnMoreURLKey: nil),
    "pointerVelocityDividerStack": .init(messageKey: "pointerVelocityDividerStackTip", learnMoreURLKey: "pointerVelocityDividerStackDoc"),
    "pointerVelocityFactorStack": .init(messageKey: "pointerVelocityFactorStackTip", learnMoreURLKey: "pointerVelocityFactorStackDoc"),
    "delayLeftClickStack": .init(messageKey: "delayLeftClickStackTip", learnMoreURLKey: nil),
    "relativeTouchSlideThresholdStack": .init(messageKey: "relativeTouchSlideThresholdStackTip", learnMoreURLKey: "relativeTouchSlideThresholdStackLink"),
    "ctrlDownForPinchStack": .init(messageKey: "ctrlDownForPinchStackTip", learnMoreURLKey: nil),
    "onScreenWidgetStack": .init(messageKey: "onScreenWidgetStackTip", learnMoreURLKey: "onScreenWidgetStackDoc"),

    // Controller
    "controllerNavigationStack": .init(messageKey: "controllerNavigationStackTip", learnMoreURLKey: nil),
    "controllerMouseExpoStack": .init(messageKey: "controllerMouseExpoStackTip", learnMoreURLKey: nil),
    "emulatedControllerTypeStack": .init(messageKey: "emulatedControllerTypeStackTip", learnMoreURLKey: "emulatedControllerTypeStackDoc"),

    // Motion Control
    "gyroModeStack": .init(messageKey: "gyroModeStackTip", learnMoreURLKey: "yourMotionControlSoution"),
    "leftStickMinOffsetStack": .init(messageKey: "physicaStickMinOffsetTip", learnMoreURLKey: nil),
    "rightStickMinOffsetStack": .init(messageKey: "physicaStickMinOffsetTip", learnMoreURLKey: nil),
    "reverseHoldButtonStack": .init(messageKey: "reverseHoldButtonStackTip", learnMoreURLKey: nil),
    "swapYawAndRollStack": .init(messageKey: "swapYawAndRollStackTip", learnMoreURLKey: nil),
    "mapGyroToStack": .init(messageKey: "mapGyroToStackTip", learnMoreURLKey: "yourMotionControlSoution"),

    // Drawing Toolkit
    "pencilTickStack": .init(messageKey: "pencilTickStackTip", learnMoreURLKey: "PencilProPackURL"),
    "pencilModeStack": .init(messageKey: "pencilModeStackTip", learnMoreURLKey: nil),
    "doubleTapShortcutStack": .init(messageKey: "doubleTapShortcutStackTip", learnMoreURLKey: nil),
    "squeezeShortcutStack": .init(messageKey: "squeezeShortcutStackTip", learnMoreURLKey: nil),

    // Gestures
    "softKeyboardGestureStack": .init(messageKey: "softKeyboardGestureStackTip", learnMoreURLKey: "softKeyboardGestureStackDoc"),
    "slideToSettingsDistanceStack": .init(messageKey: "slideToSettingsDistanceStackTip", learnMoreURLKey: nil),
    "edgeSlidingSensitivityStack": .init(messageKey: "edgeSlidingSensitivityStackTip", learnMoreURLKey: nil),

    // Peripherals
    "localMousePointerModeStack": .init(messageKey: "localMousePointerModeStackTip", learnMoreURLKey: "localMousePointerModeStackDoc"),
    "externalDisplayModeStack": .init(messageKey: "externalDisplayModeStackTip", learnMoreURLKey: "externalDisplayModeStackDoc"),
    "globeAsEscapeStack": .init(messageKey: "globeAsEscapeStackTip", learnMoreURLKey: nil),
    "colorThemeStack": .init(messageKey: "colorThemeStackTip", learnMoreURLKey: nil),
    "matchAppIconStack": .init(messageKey: "matchAppIconStackTip", learnMoreURLKey: nil),
    "swapCommandControlStack": .init(messageKey: "swapCommandControlStackTip", learnMoreURLKey: nil),
    "streamProfileStack": .init(messageKey: "streamProfileStackTip", learnMoreURLKey: nil),
    "trackpadPinchZoomsStreamStack": .init(messageKey: "trackpadPinchZoomsStreamStackTip", learnMoreURLKey: nil),

    // Audio
    "audioConfigStack": .init(messageKey: "audioConfigStackTip", learnMoreURLKey: nil),

    // Others
    "unlockDisplayOrientationStack": .init(messageKey: "unlockDisplayOrientationStackTip", learnMoreURLKey: nil),
    "optimizeGamesStack": .init(messageKey: "optimizeGamesStackTip", learnMoreURLKey: nil),
    "softKeyboardHeightStack": .init(messageKey: "softKeyboardHeightStackTip", learnMoreURLKey: nil),

    // Experimental
    "renderingBackendStack": .init(messageKey: "renderingBackendStackTip", learnMoreURLKey: nil),
    "performanceGraphStack": .init(messageKey: "performanceGraphStackTip", learnMoreURLKey: nil),
    "sdrPerformanceWorkaroundStack": .init(messageKey: "sdrPerformanceWorkaroundStackTip", learnMoreURLKey: nil),
    "perfLogStack": .init(messageKey: "While streaming from Sunshine, saves frame rate, dropped frames, latency, bitrate and decode time once a second, plus the stream's log, on this device. Share them with Performance Logs below. The last 10 streams are kept.", learnMoreURLKey: nil),
]

// MARK: - Settings identity

/// Stable identity shared by every settings section. The raw value is the
/// existing storyboard/accessibility identifier, so persisted Favorites and
/// Controller Navigation selections remain compatible with UIKit.
enum SettingsItemID: String, Hashable, Identifiable {
    // MARK: Video

    case streamProfile = "streamProfileStack"
    case streamProfileActions = "streamProfileActionsStack"
    case resolution = "resolutionSelectorStack"
    case customResolution = "customResolutionStack"
    case frameRate = "fpsStack"
    case frameRateSlider = "fpsSliderStack"
    case bitrate = "bitrateStack"
    case codec = "codecStack"
    case hdr = "hdrStack"
    case yuv444 = "yuv444Stack"
    case framePacing = "framePacingStack"
    case interpolationLevel = "interpolationLevelStack"
    case streamDimensionScale = "streamDimensionScaleStack"
    case frameQueueSize = "frameQueueSizeStack"
    case asyncFrameDequeue = "asyncFrameDequeueStack"
    case pictureInPicture = "pipStack"

    // MARK: Touch Control

    case touchMode = "touchModeStack"
    case mousePointerVelocity = "mousePointerVelocityStack"
    case zoomViewportPointerVelocity = "zoomViewportPointerVelocityStack"
    case cursorInertia = "cursorInertiaStack"
    case cursorInertiaDeceleration = "cursorInertiaDecelerationStack"
    case pointerVelocityDivider = "pointerVelocityDividerStack"
    case pointerVelocityFactor = "pointerVelocityFactorStack"
    case delayLeftClick = "delayLeftClickStack"
    case passthroughGestures = "passthroughGesturesStack"
    case trackpadGestures = "pinchGestureStack"
    case ctrlDownForPinch = "ctrlDownForPinchStack"
    case scrollSensitivity = "scrollSensitivityStack"
    case pinchSensitivity = "pinchSensitivityStack"
    case onScreenWidget = "onScreenWidgetStack"
    case buttonVisualFeedback = "buttonVisualFeedbackStack"
    case trackTouchPoint = "trackTouchPointStack"
    case floatingKeyboardButton = "floatingKeyboardButtonStack"

    // MARK: Controller

    case controllerNavigation = "controllerNavigationStack"
    case streamingRadialMenuDelay = "streamingRadialMenuDelayStack"
    case controllerMouseVelocity = "controllerMouseVelocityStack"
    case controllerMouseExpo = "controllerMouseExpoStack"
    case swapABXY = "swapAbaxyStack"
    case hapticEngine = "hapticEngineStack"
    case emulatedControllerType = "emulatedControllerTypeStack"
    case gyroMode = "gyroModeStack"
    case gyroSensitivity = "gyroSensitivityStack"
    case leftStickMinOffset = "leftStickMinOffsetStack"
    case rightStickMinOffset = "rightStickMinOffsetStack"

    // MARK: Motion Control

    case controllerGyroSwitchButton = "controllerGyroSwitchButtonStack"
    case reverseHoldButton = "reverseHoldButtonStack"
    case gyroSource = "gyroSourceStack"
    case swapYawAndRoll = "swapYawAndRollStack"
    case mapGyroTo = "mapGyroToStack"
    case yawPitchToRightStick = "yawPitchToRightStickStack"
    case rollToLeftStick = "rollToLeftStickStack"
    case yawSensitivity = "yawSensitivityStack"
    case pitchSensitivity = "pitchSensitivityStack"
    case rollSensitivity = "rollSensitivityStack"
    case gyroToStickMinOffset = "gyroToStickMinOffsetStack"
    case synthPhysicalInput = "synthPhysicalInputStack"

    // MARK: Drawing Toolkit

    case pencilTick = "pencilTickStack"
    case pencilTickInterval = "pencilTickIntervalStack"
    case pencilTipOffset = "pencilTipOffsetStack"
    case pressureCurve = "pressureCurveStack"
    case doubleTapShortcut = "doubleTapShortcutStack"
    case squeezeShortcut = "squeezeShortcutStack"
    case pencilPausesNativeTouch = "pencilPausesNativeTouchStack"
    case disablePencilSlideGesture = "disablePencilSlideGestureStack"
    case pencilMode = "pencilModeStack"

    // MARK: Gestures

    case softKeyboardGesture = "softKeyboardGestureStack"
    case slideToSettingsScreenEdge = "slideToSettingsScreenEdgeStack"
    case slideToToolboxScreenEdge = "slideToToolboxScreenEdgeStack"
    case slideToSettingsDistance = "slideToSettingsDistanceStack"
    case edgeSlidingSensitivity = "edgeSlidingSensitivityStack"

    // MARK: Peripherals

    case externalDisplayMode = "externalDisplayModeStack"
    case localMousePointerMode = "localMousePointerModeStack"
    case reverseMouseWheelDirection = "reverseMouseWheelDirectionStack"
    case citrixX1Mouse = "citrixX1MouseStack"
    case globeAsEscape = "globeAsEscapeStack"
    case swapCommandControl = "swapCommandControlStack"
    case trackpadPinchZoomsStream = "trackpadPinchZoomsStreamStack"

    // MARK: Audio

    case audioOnPC = "audioOnPcStack"
    case localVolume = "localVolumeStack"
    case duckOtherApps = "duckOtherAppStack"
    case muteInBackground = "muteInBackgroundStack"
    case audioConfig = "audioConfigStack"
    case audioBufferLimit = "audioBufferLimitStack"

    // MARK: Others

    case statsOverlay = "statsOverlayStack"
    case statsOverlayPosition = "statsOverlayPositionStack"
    case unlockDisplayOrientation = "unlockDisplayOrientationStack"
    case portraitStreamOffset = "portraitStreamOffsetStack"
    case backgroundSessionTimer = "backgroundSessionTimerStack"
    case quitAppOnDisconnect = "quitAppOnDisconnectStack"
    case appTheme = "appThemeStack"
    case colorTheme = "colorThemeStack"
    case colorThemeAnimations = "colorThemeAnimationsStack"
    case matchAppIcon = "matchAppIconStack"
    case optimizeGames = "optimizeGamesStack"
    case multiController = "multiControllerStack"

    // MARK: Others - manual additions

    case softKeyboardToolbar = "softKeyboardToolbarStack"
    case softKeyboardHeight = "softKeyboardHeightStack"
    case rememberFoldState = "rememberFoldStateStack"

    // MARK: Experimental

    case touchModeExperimental = "touchModeStack2"
    case relativeTouchSlideThreshold = "relativeTouchSlideThresholdStack"
    case singleTapSensitivity = "singleTapSensitivityStack"
    case leftClickDelay = "leftClickDelayStack"
    case renderingBackend = "renderingBackendStack"
    case fullColorRange = "fullColorRangeStack"
    case performanceGraph = "performanceGraphStack"
    case sendDummyEvent = "sendDummyEventStack"
    case perfLog = "perfLogStack"
    case perfLogActions = "perfLogActionsStack"

    // MARK: Mode, VNC and RDP (iOS)

    case hostMode = "hostModeStack"
    case vncTouchMode = "vncTouchModeStack"
    case vncReverseScrolling = "vncReverseScrollingStack"
    case rdpTouchMode = "rdpTouchModeStack"
    case rdpReverseScrolling = "rdpReverseScrollingStack"
    case rdpDesktopSize = "rdpDesktopSizeStack"
    case vncPointerSpeed = "vncPointerSpeedStack"
    case rdpPointerSpeed = "rdpPointerSpeedStack"
    case vncPictureQuality = "vncPictureQualityStack"
    case vncClipboard = "vncClipboardStack"
    case vncViewOnly = "vncViewOnlyStack"
    case vncMacEncryption = "vncMacEncryptionStack"
    case sunshineMacEncryption = "sunshineMacEncryptionStack"
    case vncKeepScreenOn = "vncKeepScreenOnStack"
    case rdpKeepScreenOn = "rdpKeepScreenOnStack"
    case vncReconnect = "vncReconnectStack"
    case rdpReconnect = "rdpReconnectStack"
    case rdpDisplayScale = "rdpDisplayScaleStack"
    case rdpNetwork = "rdpNetworkStack"
    case rdpSound = "rdpSoundStack"
    case rdpClipboard = "rdpClipboardStack"

    /// Mode/VNC/RDP rows aren't Sunshine stream settings: no favorites.
    var isHostModeSetting: Bool {
        switch self {
        case .hostMode, .vncTouchMode, .vncReverseScrolling, .rdpTouchMode, .rdpReverseScrolling, .rdpDesktopSize,
             .vncPointerSpeed, .rdpPointerSpeed, .vncPictureQuality, .vncClipboard, .vncViewOnly,
             .vncMacEncryption, .sunshineMacEncryption, .vncKeepScreenOn, .rdpKeepScreenOn, .vncReconnect, .rdpReconnect, .rdpDisplayScale,
             .rdpNetwork, .rdpSound, .rdpClipboard: return true
        default: return false
        }
    }

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .streamProfile: return "Stream Profile"
        case .streamProfileActions: return "Profiles"
        case .resolution: return "Resolution"
        case .customResolution: return "Custom Resolution"
        case .frameRate: return "Frame Rate"
        case .frameRateSlider: return "Fine-Tune Frame Rate"
        case .bitrate: return "Bitrate"
        case .codec: return "Preferred Codec"
        case .hdr: return "HDR"
        case .yuv444: return "YUV 4:4:4"
        case .framePacing: return "Frame Pacing"
        case .interpolationLevel: return "Interpolation Resolution"
        case .streamDimensionScale: return "Scaled Stream Resolution"
        case .frameQueueSize: return "Frames to Buffer"
        case .asyncFrameDequeue: return "Async Frame Dequeue"
        case .pictureInPicture: return "Enable PiP"
        case .touchMode: return "Touch Mode"
        case .mousePointerVelocity: return "Cursor Velocity"
        case .zoomViewportPointerVelocity: return "Cursor Velocity (View Zoom)"
        case .cursorInertia: return "Cursor Inertia"
        case .cursorInertiaDeceleration: return "Deceleration"
        case .pointerVelocityDivider: return "Divider Position"
        case .pointerVelocityFactor: return "Touch Pointer Velocity"
        case .delayLeftClick: return "Delay Left Click"
        case .passthroughGestures: return "Passthrough Gestures"
        case .trackpadGestures: return "Touchpad Gestures"
        case .ctrlDownForPinch: return "Ctrl Down for Pinch"
        case .scrollSensitivity: return "Scroll Sensitivity"
        case .pinchSensitivity: return "Pinch Sensitivity"
        case .floatingKeyboardButton: return "Floating Keyboard Button"
        case .onScreenWidget: return "On-Screen Widgets"
        case .buttonVisualFeedback: return "Button Visual Feedback"
        case .trackTouchPoint: return "Touch Point Tracking"
        case .controllerNavigation: return "Controller Navigation"
        case .streamingRadialMenuDelay: return "Streaming Radial Menu Delay"
        case .controllerMouseVelocity: return "Controller Mouse Velocity"
        case .controllerMouseExpo: return "Curve Exponent"
        case .swapABXY: return "Swap A/B X/Y Buttons"
        case .hapticEngine: return "Haptic Engine"
        case .emulatedControllerType: return "Emulated Controller Type"
        case .gyroMode: return "Gyro Mode"
        case .gyroSensitivity: return "Gyro Sensitivity"
        case .leftStickMinOffset: return "Left Stick Minimum Offset"
        case .rightStickMinOffset: return "Right Stick Minimum Offset"
        case .controllerGyroSwitchButton: return "Switch Gyro by Controller"
        case .reverseHoldButton: return "Reverse Hold Button"
        case .gyroSource: return "Gyro Source"
        case .swapYawAndRoll: return "Swap Yaw & Roll"
        case .mapGyroTo: return "Map Gyro to"
        case .yawPitchToRightStick: return "Yaw&Pitch → Right Stick"
        case .rollToLeftStick: return "Roll → Left Stick"
        case .yawSensitivity: return "Yaw Sensitivity"
        case .pitchSensitivity: return "Pitch Sensitivity"
        case .rollSensitivity: return "Roll Sensitivity"
        case .gyroToStickMinOffset: return "Minimum Offset (Gyro→Stick)"
        case .synthPhysicalInput: return "Blend Physical Stick Input"
        case .pencilTick: return "Stroke Type"
        case .pencilTickInterval: return "Tick Interval"
        case .pencilTipOffset: return "Pencil Tip Offset"
        case .pressureCurve: return "Pressure Curve"
        case .doubleTapShortcut: return "Custom Double Tap Keyboard Shortcut"
        case .squeezeShortcut: return "Custom Squeeze Keyboard Shortcut"
        case .pencilPausesNativeTouch: return "Drawing Pauses Native Touch"
        case .disablePencilSlideGesture: return "Disable Slide Gesture for Pencil"
        case .pencilMode: return "Pencil Mode"
        case .softKeyboardGesture: return "Toggle Local Soft Keyboard"
        case .slideToSettingsScreenEdge: return "Open Settings in Streaming"
        case .slideToToolboxScreenEdge: return "Open Toolbox in Streaming"
        case .slideToSettingsDistance: return "Gesture Sliding Distance"
        case .edgeSlidingSensitivity: return "Edge Trigger Sensitivity"
        case .externalDisplayMode: return "External Display Mode"
        case .localMousePointerMode: return "Local Mouse Cursor"
        case .reverseMouseWheelDirection: return "Physical Mouse Wheel Scroll"
        case .citrixX1Mouse: return "Citrix X1 Mouse"
        case .globeAsEscape: return "Globe Key as Escape"
        case .swapCommandControl: return "Swap Cmd and Ctrl"
        case .trackpadPinchZoomsStream: return "Trackpad Pinch Zooms Stream"
        case .audioOnPC: return "Play Audio on PC"
        case .localVolume: return "Local Volume"
        case .duckOtherApps: return "Duck Other Apps"
        case .muteInBackground: return "Mute in Background"
        case .audioConfig: return "Audio Configuration"
        case .audioBufferLimit: return "Audio Buffer Limit"
        case .statsOverlay: return "Statistics Overlay"
        case .statsOverlayPosition: return "Overlay Position"
        case .unlockDisplayOrientation: return "90° Display Rotation"
        case .portraitStreamOffset: return "Portrait Stream Position"
        case .backgroundSessionTimer: return "Background Session"
        case .quitAppOnDisconnect: return "Quit App on Disconnect"
        case .appTheme: return "Theme"
        case .colorTheme: return "Color Theme"
        case .colorThemeAnimations: return "Theme Animations"
        case .matchAppIcon: return "Match App Icon to Theme"
        case .optimizeGames: return "Optimize Game Settings"
        case .multiController: return "Multi-Controller Mode"
        case .softKeyboardToolbar: return "Soft Keyboard Toolbar"
        case .softKeyboardHeight: return "Designate Soft Keyboard Height"
        case .rememberFoldState: return "Remember Menu Fold/Expand"
        case .touchModeExperimental: return "Touch Mode"
        case .relativeTouchSlideThreshold: return "Slide Distance Threshold"
        case .singleTapSensitivity: return "Single Tap Sensitivity"
        case .leftClickDelay: return "Left Click Delay"
        case .renderingBackend: return "Rendering Mode"
        case .fullColorRange: return "Full Color Range"
        case .performanceGraph: return "Performance Graph  "
        case .sendDummyEvent: return "Send Dummy Event"
        case .perfLog: return "Record Performance Log"
        case .perfLogActions: return "Performance Logs"
        case .hostMode: return "Mode"
        case .vncTouchMode, .rdpTouchMode: return "Touch Mode"
        case .vncReverseScrolling, .rdpReverseScrolling: return "Reverse Scrolling"
        case .rdpDesktopSize: return "Desktop Size"
        case .vncPointerSpeed, .rdpPointerSpeed: return "Pointer Speed"
        case .vncPictureQuality: return "Picture Quality"
        case .vncClipboard, .rdpClipboard: return "Clipboard"
        case .vncViewOnly: return "View Only"
        case .vncMacEncryption, .sunshineMacEncryption: return "Mac Encryption"
        case .vncKeepScreenOn, .rdpKeepScreenOn: return "Keep Screen On"
        case .vncReconnect, .rdpReconnect: return "Reconnect Automatically"
        case .rdpDisplayScale: return "Display Scale"
        case .rdpNetwork: return "Network"
        case .rdpSound: return "Sound"
        }
    }
}

enum SettingsSectionID: String, CaseIterable, Identifiable {
    // MARK: Primary sections

    /// Rendered above the catalog from the saved favorites list; never part of
    /// `settingsCatalog`.
    case favorites = "SettingsSectionFavorites"
    /// Sunshine | VNC | RDP (iOS, not while streaming).
    case hostMode = "SettingsSectionHostMode"
    case vnc = "SettingsSectionVNC"
    case rdp = "SettingsSectionRDP"
    case video = "SettingsSectionVideo"
    case touchController = "SettingsSectionTouch&Controller"
    case controller = "SettingsSectionController"
    case motionControl = "SettingsSectionMotionControl"
    case pencil = "SettingsSectionPencil"
    case gestures = "SettingsSectionGestures"
    case peripherals = "SettingsSectionPeripherals"
    case audio = "SettingsSectionAudio"
    case themes = "SettingsSectionThemes"

    // MARK: Remaining sections

    case others = "SettingsSectionOthers"
    case experimental = "SettingsSectionExperimental"

    var id: String { rawValue }
}

enum SettingsControlDescriptor {
    case picker(
        value: (SettingsSession) -> Int,
        setValue: (SettingsSession, Int) -> Void,
        options: (SettingsSession) -> [SettingsPickerOption<Int>],
        distribution: SettingsPickerWidthDistribution
    )
    case toggle(
        value: (SettingsSession) -> Bool,
        setValue: (SettingsSession, Bool) -> Void
    )
    case slider(
        value: (SettingsSession) -> Double,
        setValue: (SettingsSession, Double) -> Void,
        range: ClosedRange<Double>,
        valueText: (SettingsSession) -> String
    )
}

enum SettingsContinuousInteractionSource {
    case touch
    case controller
}

struct SettingsContinuousInteractionDescriptor {
    let controllerIdleInterval: TimeInterval
    let onBegan: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)?
    let onChanged: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)?
    let onEnded: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)?
    let onCancelled: ((SettingsSession) -> Void)?
    let cancelsOnScroll: Bool

    init(
        controllerIdleInterval: TimeInterval = 0.5,
        onBegan: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)? = nil,
        onChanged: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)? = nil,
        onEnded: ((SettingsSession, SettingsContinuousInteractionSource) -> Void)? = nil,
        onCancelled: ((SettingsSession) -> Void)? = nil,
        cancelsOnScroll: Bool? = nil
    ) {
        self.controllerIdleInterval = controllerIdleInterval
        self.onBegan = onBegan
        self.onChanged = onChanged
        self.onEnded = onEnded
        self.onCancelled = onCancelled
        self.cancelsOnScroll = cancelsOnScroll ?? (onCancelled != nil)
    }
}

/// Observable state owned by one setting item. The session only coordinates
/// cross-item context; item-local value and UI state live here.
@available(iOS 13.0, tvOS 13.0, *)
final class SettingsItemModel<Value>: ObservableObject, Identifiable {
    let id: SettingsItemID
    var titleKey: String { id.titleKey }
    let control: SettingsControlDescriptor?
    @Published var value: Value
    /// UIKit-equivalent rollback state for picker-backed items.  This belongs
    /// to the item model rather than a view-local `@State`, so an item action
    /// can read the selection that preceded its current value.
    @Published var previousSelectedIndex: Int
    @Published var isHidden: Bool
    @Published var isEnabled: Bool

    init(
        id: SettingsItemID,
        value: Value,
        previousSelectedIndex: Int = UISegmentedControl.noSegment,
        control: SettingsControlDescriptor? = nil,
        isHidden: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.value = value
        self.previousSelectedIndex = previousSelectedIndex
        self.control = control
        self.isHidden = isHidden
        self.isEnabled = isEnabled
    }

}

/// Declarative description consumed by the renderer and runtime navigation.
/// Visibility/enabled values are evaluated from the current session so this
/// object never becomes a second, stale copy of the UI state.
@available(iOS 13.0, tvOS 13.0, *)
struct SettingsItemDescriptor: Identifiable {
    let id: SettingsItemID
    let control: SettingsControlDescriptor
    /// Optional item-owned UIKit picker rollback state.  The renderer passes
    /// this straight into `SettingsPicker`; item actions can read the same
    /// model property without reaching into a rendered UIView.
    let previousSelectedIndex: ((SettingsSession) -> Binding<Int>?)?
    let isAvailable: Bool
    let isVisible: (SettingsSession) -> Bool
    let isEnabled: (SettingsSession) -> Bool
    let dynamicText: ((SettingsSession) -> String)?
    let hasInfo: Bool
    let isGameProfileSetting: Bool
    let onDisabledOptionTapped: ((SettingsSession, Int) -> Void)?
    let continuousInteraction: SettingsContinuousInteractionDescriptor?
    let onValueChanged: ((SettingsSession) -> Void)?
    let onNavigate: ((SettingsSession, Bool) -> Void)?
    /// When set, a picker item renders as a pop-up menu with these sections
    /// instead of a segmented control (controller navigation still cycles).
    let menuSections: ((SettingsSession) -> [SettingsMenuSection])?

    init(
        id: SettingsItemID,
        control: SettingsControlDescriptor,
        previousSelectedIndex: ((SettingsSession) -> Binding<Int>?)? = nil,
        isAvailable: Bool = true,
        isVisible: @escaping (SettingsSession) -> Bool = { _ in true },
        isEnabled: @escaping (SettingsSession) -> Bool = { _ in true },
        dynamicText: ((SettingsSession) -> String)? = nil,
        hasInfo: Bool = false,
        isGameProfileSetting: Bool = false,
        onDisabledOptionTapped: ((SettingsSession, Int) -> Void)? = nil,
        continuousInteraction: SettingsContinuousInteractionDescriptor? = nil,
        onValueChanged: ((SettingsSession) -> Void)? = nil,
        onNavigate: ((SettingsSession, Bool) -> Void)? = nil,
        menuSections: ((SettingsSession) -> [SettingsMenuSection])? = nil
    ) {
        self.id = id
        self.control = control
        self.previousSelectedIndex = previousSelectedIndex
        self.isAvailable = isAvailable
        self.isVisible = isVisible
        self.isEnabled = isEnabled
        self.dynamicText = dynamicText
        self.hasInfo = hasInfo
        self.isGameProfileSetting = isGameProfileSetting
        self.onDisabledOptionTapped = onDisabledOptionTapped
        self.continuousInteraction = continuousInteraction
        self.onValueChanged = onValueChanged
        self.onNavigate = onNavigate
        self.menuSections = menuSections
    }
}

/// A group of options in a menu-style picker (title nil = no header).
struct SettingsMenuSection {
    let title: String?
    let options: [SettingsPickerOption<Int>]
}

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsItemDescriptor {
    func pickerSelectionModel(in session: SettingsSession) -> SettingsPickerSelectionModel<Int>? {
        guard case let .picker(value, setValue, options, _) = control else { return nil }
        return SettingsPickerSelectionModel(
            selection: Binding(
                get: { value(session) },
                set: { newValue in setValue(session, newValue) }
            ),
            previousSelectedIndexBinding: previousSelectedIndex?(session),
            options: options(session)
        )
    }
}

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsSession {
    func pickerSelectionModel(for id: SettingsItemID) -> SettingsPickerSelectionModel<Int>? {
        settingsItem(for: id)?.pickerSelectionModel(in: self)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
struct SettingsSectionDescriptor: Identifiable {
    let id: SettingsSectionID
    let titleKey: String
    let icon: UIImage?
    let iconPointSize: CGFloat
    let iconWeight: UIImage.SymbolWeight
    let iconSizeConstraint: CGFloat
    let itemsParticipateInControllerNavigation: Bool
    let items: [SettingsItemDescriptor]

    init(
        id: SettingsSectionID,
        titleKey: String,
        icon: UIImage?,
        iconPointSize: CGFloat,
        iconWeight: UIImage.SymbolWeight,
        iconSizeConstraint: CGFloat,
        itemsParticipateInControllerNavigation: Bool = true,
        items: [SettingsItemDescriptor] = []
    ) {
        self.id = id
        self.titleKey = titleKey
        self.icon = icon
        self.iconPointSize = iconPointSize
        self.iconWeight = iconWeight
        self.iconSizeConstraint = iconSizeConstraint
        self.itemsParticipateInControllerNavigation = itemsParticipateInControllerNavigation
        self.items = items
    }
}

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsSession {
    private func pickerItem(
        _ itemKeyPath: KeyPath<SettingsItemRegistry, SettingsItemModel<Int>>,
        idOverride: SettingsItemID? = nil,
        setValue: ((SettingsSession, SettingsItemModel<Int>, Int) -> Void)? = nil,
        options: @escaping (SettingsSession) -> [SettingsPickerOption<Int>],
        distribution: SettingsPickerWidthDistribution,
        previousSelectedIndex: ((SettingsSession) -> Binding<Int>?)? = nil,
        isAvailable: Bool = true,
        isVisible: @escaping (SettingsSession) -> Bool = { _ in true },
        isEnabled: @escaping (SettingsSession) -> Bool = { _ in true },
        dynamicText: ((SettingsSession) -> String)? = nil,
        hasInfo: Bool = false,
        isGameProfileSetting: Bool = false,
        onDisabledOptionTapped: ((SettingsSession, Int) -> Void)? = nil,
        continuousInteraction: SettingsContinuousInteractionDescriptor? = nil,
        onValueChanged: ((SettingsSession) -> Void)? = nil,
        onNavigate: ((SettingsSession, Bool) -> Void)? = nil,
        menuSections: ((SettingsSession) -> [SettingsMenuSection])? = nil
    ) -> SettingsItemDescriptor {
        let item = itemRegistry[keyPath: itemKeyPath]
        let itemPreviousSelectedIndex: (SettingsSession) -> Binding<Int>? = { session in
            Binding(
                get: { session.itemRegistry[keyPath: itemKeyPath].previousSelectedIndex },
                set: { newIndex in
                    session.itemRegistry[keyPath: itemKeyPath].previousSelectedIndex = newIndex
                }
            )
        }
        return SettingsItemDescriptor(
            id: idOverride ?? item.id,
            control: .picker(
                value: { $0.itemRegistry[keyPath: itemKeyPath].value },
                setValue: { session, newValue in
                    let model = session.itemRegistry[keyPath: itemKeyPath]
                    if let setValue {
                        setValue(session, model, newValue)
                    } else {
                        model.value = newValue
                    }
                },
                options: options,
                distribution: distribution
            ),
            previousSelectedIndex: previousSelectedIndex ?? itemPreviousSelectedIndex,
            isAvailable: isAvailable,
            isVisible: isVisible,
            isEnabled: isEnabled,
            dynamicText: dynamicText,
            hasInfo: hasInfo,
            isGameProfileSetting: isGameProfileSetting,
            onDisabledOptionTapped: onDisabledOptionTapped,
            continuousInteraction: continuousInteraction,
            onValueChanged: onValueChanged,
            onNavigate: onNavigate,
            menuSections: menuSections
        )
    }

    private func toggleItem(
        _ itemKeyPath: KeyPath<SettingsItemRegistry, SettingsItemModel<Bool>>,
        idOverride: SettingsItemID? = nil,
        setValue: ((SettingsSession, SettingsItemModel<Bool>, Bool) -> Void)? = nil,
        isAvailable: Bool = true,
        isVisible: @escaping (SettingsSession) -> Bool = { _ in true },
        isEnabled: @escaping (SettingsSession) -> Bool = { _ in true },
        dynamicText: ((SettingsSession) -> String)? = nil,
        hasInfo: Bool = false,
        isGameProfileSetting: Bool = false,
        continuousInteraction: SettingsContinuousInteractionDescriptor? = nil,
        onValueChanged: ((SettingsSession) -> Void)? = nil,
        onNavigate: ((SettingsSession, Bool) -> Void)? = nil
    ) -> SettingsItemDescriptor {
        let item = itemRegistry[keyPath: itemKeyPath]
        return SettingsItemDescriptor(
            id: idOverride ?? item.id,
            control: .toggle(
                value: { $0.itemRegistry[keyPath: itemKeyPath].value },
                setValue: { session, newValue in
                    let model = session.itemRegistry[keyPath: itemKeyPath]
                    if let setValue {
                        setValue(session, model, newValue)
                    } else {
                        model.value = newValue
                    }
                }
            ),
            isAvailable: isAvailable,
            isVisible: isVisible,
            isEnabled: isEnabled,
            dynamicText: dynamicText,
            hasInfo: hasInfo,
            isGameProfileSetting: isGameProfileSetting,
            continuousInteraction: continuousInteraction,
            onValueChanged: onValueChanged,
            onNavigate: onNavigate
        )
    }

    private func sliderItem(
        _ itemKeyPath: KeyPath<SettingsItemRegistry, SettingsItemModel<Double>>,
        idOverride: SettingsItemID? = nil,
        setValue: ((SettingsSession, SettingsItemModel<Double>, Double) -> Void)? = nil,
        range: ClosedRange<Double>,
        clampedTo clampRange: ClosedRange<Double>? = nil,
        valueText: @escaping (SettingsSession, SettingsItemModel<Double>) -> String,
        isAvailable: Bool = true,
        isVisible: @escaping (SettingsSession) -> Bool = { _ in true },
        isEnabled: @escaping (SettingsSession) -> Bool = { _ in true },
        dynamicText: ((SettingsSession) -> String)? = nil,
        hasInfo: Bool = false,
        isGameProfileSetting: Bool = false,
        continuousInteraction: SettingsContinuousInteractionDescriptor? = nil,
        onValueChanged: ((SettingsSession) -> Void)? = nil,
        onNavigate: ((SettingsSession, Bool) -> Void)? = nil
    ) -> SettingsItemDescriptor {
        let item = itemRegistry[keyPath: itemKeyPath]
        return SettingsItemDescriptor(
            id: idOverride ?? item.id,
            control: .slider(
                value: { $0.itemRegistry[keyPath: itemKeyPath].value },
                setValue: { session, newValue in
                    let model = session.itemRegistry[keyPath: itemKeyPath]
                    if let setValue {
                        setValue(session, model, newValue)
                    } else if let clampRange {
                        model.value = min(clampRange.upperBound, max(clampRange.lowerBound, newValue))
                    } else {
                        model.value = newValue
                    }
                },
                range: range,
                valueText: { session in valueText(session, session.itemRegistry[keyPath: itemKeyPath]) }
            ),
            isAvailable: isAvailable,
            isVisible: isVisible,
            isEnabled: isEnabled,
            dynamicText: dynamicText,
            hasInfo: hasInfo,
            isGameProfileSetting: isGameProfileSetting,
            continuousInteraction: continuousInteraction,
            onValueChanged: onValueChanged,
            onNavigate: onNavigate
        )
    }

    private func doubleBackedToggleItem(
        _ itemKeyPath: KeyPath<SettingsItemRegistry, SettingsItemModel<Double>>,
        idOverride: SettingsItemID? = nil,
        isOn: @escaping (Double) -> Bool = { $0 != 0 },
        setValue: @escaping (SettingsSession, SettingsItemModel<Double>, Bool) -> Void,
        isAvailable: Bool = true,
        isVisible: @escaping (SettingsSession) -> Bool = { _ in true },
        isEnabled: @escaping (SettingsSession) -> Bool = { _ in true },
        dynamicText: ((SettingsSession) -> String)? = nil,
        hasInfo: Bool = false,
        isGameProfileSetting: Bool = false,
        continuousInteraction: SettingsContinuousInteractionDescriptor? = nil,
        onValueChanged: ((SettingsSession) -> Void)? = nil,
        onNavigate: ((SettingsSession, Bool) -> Void)? = nil
    ) -> SettingsItemDescriptor {
        let item = itemRegistry[keyPath: itemKeyPath]
        return SettingsItemDescriptor(
            id: idOverride ?? item.id,
            control: .toggle(
                value: { session in
                    isOn(session.itemRegistry[keyPath: itemKeyPath].value)
                },
                setValue: { session, newValue in
                    setValue(session, session.itemRegistry[keyPath: itemKeyPath], newValue)
                }
            ),
            isAvailable: isAvailable,
            isVisible: isVisible,
            isEnabled: isEnabled,
            dynamicText: dynamicText,
            hasInfo: hasInfo,
            isGameProfileSetting: isGameProfileSetting,
            continuousInteraction: continuousInteraction,
            onValueChanged: onValueChanged,
            onNavigate: onNavigate
        )
    }
}

extension SettingsItemID {
    static func settingItem(rawValue: String) -> SettingsItemID? {
        SettingsItemID(rawValue: rawValue)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
fileprivate final class SettingsNavigationState: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    let highlightedIDDidChange = PassthroughSubject<String?, Never>()
    private(set) var highlightedID: String?

    init(highlightedID: String? = nil) {
        self.highlightedID = highlightedID
    }

    func setHighlightedID(_ id: String?) {
        guard highlightedID != id else { return }
        // This state is intentionally published after mutation. @Published
        // emits from willSet; the isolated highlight views would therefore
        // render the previous selection and stay exactly one command behind.
        highlightedID = id
        objectWillChange.send()
        highlightedIDDidChange.send(id)
    }
}

private struct SettingsNavigationRowsHiddenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct SettingsNavigationAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private let settingsNavigationCoordinateSpaceName = "SettingsNavigationContent"

private func settingsRectApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 0.5) -> Bool {
    abs(lhs.origin.x - rhs.origin.x) <= tolerance &&
        abs(lhs.origin.y - rhs.origin.y) <= tolerance &&
        abs(lhs.size.width - rhs.size.width) <= tolerance &&
        abs(lhs.size.height - rhs.size.height) <= tolerance
}

private func settingsRectMapApproximatelyEqual<Key: Hashable>(
    _ lhs: [Key: CGRect],
    _ rhs: [Key: CGRect],
    tolerance: CGFloat = 0.5
) -> Bool {
    guard lhs.count == rhs.count,
          Set(lhs.keys) == Set(rhs.keys) else { return false }
    return lhs.allSatisfy { key, lhsRect in
        guard let rhsRect = rhs[key] else { return false }
        return settingsRectApproximatelyEqual(lhsRect, rhsRect, tolerance: tolerance)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private extension EnvironmentValues {
    var settingsNavigationRowsHidden: Bool {
        get { self[SettingsNavigationRowsHiddenKey.self] }
        set { self[SettingsNavigationRowsHiddenKey.self] = newValue }
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private struct SettingsNavigationRegistration: ViewModifier {
    let id: String
    let isHidden: Bool
    let registersAnchor: Bool
    @Environment(\.settingsNavigationRowsHidden) private var sectionRowsHidden

    @ViewBuilder
    func body(content: Content) -> some View {
        if registersAnchor && !usesSwiftUIScroll {
            content
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: SettingsNavigationAnchorPreferenceKey.self,
                            value: (isHidden || sectionRowsHidden)
                                ? [:]
                                : [id: geometry.frame(in: .named(settingsNavigationCoordinateSpaceName))]
                        )
                    }
                )
        } else {
            content
        }
    }
}

private let defaultFavoriteSettingIdentifiers = [
    // Video
    "streamProfileStack",
    "streamProfileActionsStack",
    "resolutionStack",
    "fpsStack",
    "fpsSliderStack",
    "bitrateStack",
    "codecStack",
    "hdrStack",
    "yuv444Stack",
    "pipStack",

    // Touch Control
    "touchModeStack",

    // Peripherals
    "localMousePointerModeStack",

    // Others
    "statsOverlayStack",
    "backgroundSessionTimerStack",
    "quitAppOnDisconnectStack",
    "unlockDisplayOrientationStack",
    "floatingKeyboardButtonStack",

    // Peripherals (Mac hosts)
    "swapCommandControlStack",
    "reverseMouseWheelDirectionStack"
]

private func migratedFavoriteSettingIdentifiers(_ identifiers: [String]) -> [String] {
    let legacyResolutionID = "resolutionStack"
    let resolutionIDs = [SettingsItemID.resolution.rawValue, SettingsItemID.customResolution.rawValue]
    let hasLegacyResolution = identifiers.contains(legacyResolutionID)
    let hasNewResolution = identifiers.contains { resolutionIDs.contains($0) }
    var source = identifiers

    if hasLegacyResolution && !hasNewResolution,
       let legacyIndex = source.firstIndex(of: legacyResolutionID) {
        source.insert(contentsOf: resolutionIDs, at: legacyIndex + 1)
    } else if hasNewResolution && !hasLegacyResolution,
              let firstNewIndex = source.firstIndex(where: { resolutionIDs.contains($0) }) {
        source.insert(legacyResolutionID, at: firstNewIndex)
    }

    let splitLegacyItems: [(legacy: String, replacements: [String])] = [
        // Motion Control: old UIKit combined stack became two independent rows.
        ("gyroToStickStack", [
            SettingsItemID.yawPitchToRightStick.rawValue,
            SettingsItemID.rollToLeftStick.rawValue
        ]),

        // Motion Control: old UIKit combined stack became two independent rows.
        ("yawPitchSensitivityStack", [
            SettingsItemID.yawSensitivity.rawValue,
            SettingsItemID.pitchSensitivity.rawValue
        ])
    ]
    for split in splitLegacyItems {
        let hasLegacy = source.contains(split.legacy)
        let hasReplacement = source.contains { split.replacements.contains($0) }
        if hasLegacy && !hasReplacement,
           let legacyIndex = source.firstIndex(of: split.legacy) {
            source.insert(contentsOf: split.replacements, at: legacyIndex + 1)
        } else if hasReplacement && !hasLegacy,
                  let replacementIndex = source.firstIndex(where: { split.replacements.contains($0) }) {
            source.insert(split.legacy, at: replacementIndex)
        }
    }

    var result: [String] = []
    for identifier in source where !result.contains(identifier) {
        result.append(identifier)
    }
    return result
}

private let settingsFavoritesDefaultsAppliedKey = "FavoriteSettingsIPadDefaultsApplied"

/// Swaps a saved favorites list for the current defaults once (the defaults
/// were rebuilt around iPad use when Favorites became a section). Later edits
/// stick.
private func favoriteIdentifiersApplyingDefaultsOnce(_ identifiers: [String]) -> [String] {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: settingsFavoritesDefaultsAppliedKey) else { return identifiers }
    defaults.set(true, forKey: settingsFavoritesDefaultsAppliedKey)
    defaults.set(defaultFavoriteSettingIdentifiers, forKey: settingsFavoriteIdentifiersKey)
    return defaultFavoriteSettingIdentifiers
}

/// Read by StreamFrameViewController's disconnectRemoteSession. On when never set.
private let quitAppOnDisconnectKey = "MBQuitAppOnDisconnect"
private func quitAppOnDisconnectEnabled() -> Bool {
    UserDefaults.standard.object(forKey: quitAppOnDisconnectKey) == nil || UserDefaults.standard.bool(forKey: quitAppOnDisconnectKey)
}

/// Adds a setting that became a default favorite to a list saved before
/// that, once (flagKey records it); removing it later sticks. Goes right below
/// `previous` if that is a favorite, otherwise last.
private func favoriteIdentifiersAddingOnce(_ identifiers: [String], _ id: SettingsItemID, after previous: SettingsItemID? = nil,
                                           flagKey: String) -> [String] {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: flagKey) else { return identifiers }
    defaults.set(true, forKey: flagKey)
    guard !identifiers.contains(id.rawValue) else { return identifiers }
    var updated = identifiers
    let previousIndex = previous.flatMap { updated.firstIndex(of: $0.rawValue) }
    updated.insert(id.rawValue, at: previousIndex.map { $0 + 1 } ?? updated.endIndex)
    defaults.set(updated, forKey: settingsFavoriteIdentifiersKey)
    return updated
}

/// Defaults added to Favorites after people had saved their lists.
private func favoriteIdentifiersAddingNewDefaults(_ identifiers: [String]) -> [String] {
    var ids = favoriteIdentifiersAddingOnce(identifiers, .quitAppOnDisconnect, flagKey: "FavoriteSettingsQuitAppOnDisconnectAdded")
    ids = favoriteIdentifiersAddingOnce(ids, .unlockDisplayOrientation, flagKey: "FavoriteSettingsDisplayRotationAdded")
    ids = favoriteIdentifiersAddingOnce(ids, .floatingKeyboardButton, flagKey: "FavoriteSettingsFloatingKeyboardButtonAdded")
    ids = favoriteIdentifiersAddingOnce(ids, .swapCommandControl, flagKey: "FavoriteSettingsSwapCommandControlAdded")
    ids = favoriteIdentifiersAddingOnce(ids, .reverseMouseWheelDirection, flagKey: "FavoriteSettingsReverseMouseWheelDirectionAdded")
    ids = favoriteIdentifiersAddingOnce(ids, .frameRateSlider, after: .frameRate, flagKey: "FavoriteSettingsFrameRateSliderAdded")
    return ids
}

// MARK: - Settings enum values

// MARK: Video

private enum VideoCodec: Int {
    case h264 = 1
    case hevc = 2
    case av1 = 3
}

// MARK: Motion Control

/// The storyboard stores gyro source as segment indices, while the profile
/// stores the inverse `useBuiltinGyro` Boolean. Keep that mapping named so the
/// catalog never depends on unexplained 0/1 values.
private enum SettingsGyroSource: Int {
    case builtIn
    case controller
}

// MARK: Gestures

/// Stored keyboard-toggle gesture values are finger counts, with 20 standing
/// for Disabled.  Keeping the persisted values here avoids segment indices in
/// the catalog and keeps the iOS picker independent of its visual order.
private enum SettingsSoftKeyboardGesture: Int {
    case threeFingerTap = 3
    case fourFingerTap = 4
    case fiveFingerTap = 5
    case disabled = 20
}

/// UIKit persists the streaming-settings edge as a UIRectEdge bitmask.  The
/// picker only offers the two single-edge cases used by the original UI.
private enum GestureScreenEdge {
    case left
    case right

    var rawValue: Int {
        switch self {
        case .left: return Int(UIRectEdge.left.rawValue)
        case .right: return Int(UIRectEdge.right.rawValue)
        }
    }

    static func from(rawValue: Int) -> GestureScreenEdge {
        rawValue == Int(UIRectEdge.right.rawValue) ? .right : .left
    }

    var opposite: GestureScreenEdge {
        switch self {
        case .left: return .right
        case .right: return .left
        }
    }
}

// MARK: Controller
/*
private func settingsSanitizedControllerEmulationRawValue(_ rawValue: Int) -> Int {
    guard let exactRawValue = UInt8(exactly: rawValue),
          ControllerEmulation(rawValue: exactRawValue) != nil else {
        return Int(ControllerEmulation.xboxAndPs.rawValue)
    }
    return Int(exactRawValue)
}
*/
// MARK: Audio

private func settingsAudioConfigValuesForCurrentOS() -> [Int] {
    var values = [
        AudioConfig.stereo.rawValue,
        AudioConfig.stereoSDL.rawValue
    ]
    if #available(iOS 18.0, tvOS 18.0, *) {
        values.append(contentsOf: [
            AudioConfig.SDL51.rawValue,
            AudioConfig.SDL71.rawValue
        ])
    }
    return values
}

private func settingsSanitizedAudioConfig(_ value: Int) -> Int {
    let values = settingsAudioConfigValuesForCurrentOS()
    return values.contains(value) ? value : AudioConfig.stereo.rawValue
}

/// The single source of truth for item-local values.  Keeping these values on
/// the item models means adding a row does not require another parallel set of
/// `SettingsSession` properties.
@available(iOS 13.0, tvOS 13.0, *)
final class SettingsItemRegistry: ObservableObject {
    // MARK: Mode, VNC and RDP (iOS; stored in their own defaults, not the Sunshine settings)

    let hostMode = SettingsItemModel<Int>(id: .hostMode, value: UserDefaults.standard.integer(forKey: hostModeDefaultsKey))
    let vncTouchMode = SettingsItemModel<Int>(id: .vncTouchMode, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("touchMode", .VNC)))
    let vncReverseScrolling = SettingsItemModel<Bool>(id: .vncReverseScrolling, value: UserDefaults.standard.bool(forKey: remoteDesktopDefaultsKey("reverseScrolling", .VNC)))
    let rdpTouchMode = SettingsItemModel<Int>(id: .rdpTouchMode, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("touchMode", .RDP)))
    let rdpReverseScrolling = SettingsItemModel<Bool>(id: .rdpReverseScrolling, value: UserDefaults.standard.bool(forKey: remoteDesktopDefaultsKey("reverseScrolling", .RDP)))
    let rdpDesktopSize = SettingsItemModel<Int>(id: .rdpDesktopSize, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("desktopSize", .RDP)))
    let vncPointerSpeed = SettingsItemModel<Double>(id: .vncPointerSpeed, value: savedPointerSpeed(.VNC))
    let rdpPointerSpeed = SettingsItemModel<Double>(id: .rdpPointerSpeed, value: savedPointerSpeed(.RDP))
    let vncPictureQuality = SettingsItemModel<Int>(id: .vncPictureQuality, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("pictureQuality", .VNC)))
    let vncClipboard = SettingsItemModel<Bool>(id: .vncClipboard, value: remoteDesktopFlag("clipboard", .VNC, default: true))
    let vncViewOnly = SettingsItemModel<Bool>(id: .vncViewOnly, value: remoteDesktopFlag("viewOnly", .VNC, default: false))
    let vncMacEncryption = SettingsItemModel<Bool>(id: .vncMacEncryption, value: remoteDesktopFlag("macEncryption", .VNC, default: true))
    let sunshineMacEncryption = SettingsItemModel<Bool>(id: .sunshineMacEncryption, value: remoteDesktopFlag("macEncryption", .VNC, default: true))
    let vncKeepScreenOn = SettingsItemModel<Bool>(id: .vncKeepScreenOn, value: remoteDesktopFlag("keepScreenOn", .VNC, default: true))
    let rdpKeepScreenOn = SettingsItemModel<Bool>(id: .rdpKeepScreenOn, value: remoteDesktopFlag("keepScreenOn", .RDP, default: true))
    let vncReconnect = SettingsItemModel<Bool>(id: .vncReconnect, value: remoteDesktopFlag("reconnect", .VNC, default: true))
    let rdpReconnect = SettingsItemModel<Bool>(id: .rdpReconnect, value: remoteDesktopFlag("reconnect", .RDP, default: true))
    let rdpDisplayScale = SettingsItemModel<Int>(id: .rdpDisplayScale, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("displayScale", .RDP)))
    let rdpNetwork = SettingsItemModel<Int>(id: .rdpNetwork, value: UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("network", .RDP)))
    // On Device (2) when never set.
    let rdpSound = SettingsItemModel<Int>(id: .rdpSound, value: UserDefaults.standard.object(forKey: remoteDesktopDefaultsKey("sound", .RDP)) == nil
        ? 2 : UserDefaults.standard.integer(forKey: remoteDesktopDefaultsKey("sound", .RDP)))
    let rdpClipboard = SettingsItemModel<Bool>(id: .rdpClipboard, value: remoteDesktopFlag("clipboard", .RDP, default: true))

    // MARK: Video

    let streamProfile = SettingsItemModel<Int>(id: .streamProfile, value: 0)
    // Momentary: tapping a segment runs an action; nothing stays selected.
    let streamProfileActions = SettingsItemModel<Int>(id: .streamProfileActions, value: -1)
    let resolution = SettingsItemModel<Int>(id: .resolution, value: 0)
    let usesCustomResolution = SettingsItemModel<Bool>(id: .customResolution, value: false)
    let frameRate = SettingsItemModel<Int>(id: .frameRate, value: 60)
    let bitrate = SettingsItemModel<Double>(id: .bitrate, value: 0)
    let bitrateSliderPosition = SettingsItemModel<Double>(id: .bitrate, value: 0)
    let codec = SettingsItemModel<Int>(id: .codec, value: VideoCodec.h264.rawValue)
    let hdr = SettingsItemModel<Bool>(id: .hdr, value: false)
    let yuv444 = SettingsItemModel<Bool>(id: .yuv444, value: false)
    let framePacing = SettingsItemModel<Int>(id: .framePacing, value: 0)
    let interpolationLevel = SettingsItemModel<Double>(id: .interpolationLevel, value: 1)
    let streamDimensionScale = SettingsItemModel<Double>(id: .streamDimensionScale, value: 1)
    let frameQueueSize = SettingsItemModel<Double>(id: .frameQueueSize, value: 0)
    let asyncFrameDequeue = SettingsItemModel<Bool>(id: .asyncFrameDequeue, value: false)
    let pictureInPicture = SettingsItemModel<Bool>(id: .pictureInPicture, value: false)
    
    // MARK: Touch Control

    let touchMode = SettingsItemModel<Int>(id: .touchMode, value: 1)
    let mousePointerVelocity = SettingsItemModel<Double>(id: .mousePointerVelocity, value: 100)
    let zoomViewportPointerVelocity = SettingsItemModel<Double>(id: .zoomViewportPointerVelocity, value: 100)
    let pointerVelocityDivider = SettingsItemModel<Double>(id: .pointerVelocityDivider, value: 100)
    let pointerVelocityFactor = SettingsItemModel<Double>(id: .pointerVelocityFactor, value: 100)
    let delayLeftClick = SettingsItemModel<Bool>(id: .delayLeftClick, value: true)
    let passthroughGestures = SettingsItemModel<Bool>(id: .passthroughGestures, value: true)
    let cursorInertia = SettingsItemModel<Bool>(id: .cursorInertia, value: false)
    let cursorInertiaDeceleration = SettingsItemModel<Double>(id: .cursorInertiaDeceleration, value: Double(CursorInertiaDecelerationDefault))
    let trackpadGestures = SettingsItemModel<Int>(id: .trackpadGestures, value: TrackpadGestureMode.ctrlAndScroll.rawValue)
    let ctrlDownForPinch = SettingsItemModel<Bool>(id: .ctrlDownForPinch, value: true)
    let scrollSensitivity = SettingsItemModel<Double>(id: .scrollSensitivity, value: 1)
    let pinchSensitivity = SettingsItemModel<Double>(id: .pinchSensitivity, value: 1)
    let floatingKeyboardButton = SettingsItemModel<Bool>(id: .floatingKeyboardButton, value: true)
    let onScreenWidget = SettingsItemModel<Int>(id: .onScreenWidget, value: 0)
    let buttonVisualFeedback = SettingsItemModel<Bool>(id: .buttonVisualFeedback, value: true)
    let trackTouchPoint = SettingsItemModel<Bool>(id: .trackTouchPoint, value: false)

    // MARK: Controller
    
    let controllerNavigation = SettingsItemModel<Bool>(id: .controllerNavigation, value: false)
    let streamingRadialMenuDelay = SettingsItemModel<Double>(id: .streamingRadialMenuDelay, value: 0)
    let controllerMouseVelocity = SettingsItemModel<Double>(id: .controllerMouseVelocity, value: 0)
    let controllerMouseExpo = SettingsItemModel<Double>(id: .controllerMouseExpo, value: 1)
    let swapABXY = SettingsItemModel<Bool>(id: .swapABXY, value: false)
    let hapticEngine = SettingsItemModel<Int>(id: .hapticEngine, value: 0)
    let emulatedControllerType = SettingsItemModel<Int>(
        id: .emulatedControllerType,
        value: Int(ControllerEmulation.xbox.rawValue)
    )
    let gyroMode = SettingsItemModel<Int>(id: .gyroMode, value: 0)
    let gyroSensitivity = SettingsItemModel<Double>(id: .gyroSensitivity, value: 100)
    let leftStickMinOffset = SettingsItemModel<Double>(id: .leftStickMinOffset, value: 0)
    let rightStickMinOffset = SettingsItemModel<Double>(id: .rightStickMinOffset, value: 0)
    
    // MARK: Motion Control

    let controllerGyroSwitchButton = SettingsItemModel<Int>(id: .controllerGyroSwitchButton, value: ControllerGyroSwitchMode.disabled.rawValue)
    let reverseHoldButton = SettingsItemModel<Bool>(id: .reverseHoldButton, value: false)
    let gyroSource = SettingsItemModel<Int>(id: .gyroSource, value: SettingsGyroSource.builtIn.rawValue)
    let swapYawAndRoll = SettingsItemModel<Bool>(id: .swapYawAndRoll, value: false)
    let mapGyroTo = SettingsItemModel<Int>(id: .mapGyroTo, value: MapGyroTo.mapGyroToMouse.rawValue)
    let yawPitchToRightStick = SettingsItemModel<Bool>(id: .yawPitchToRightStick, value: false)
    let rollToLeftStick = SettingsItemModel<Bool>(id: .rollToLeftStick, value: false)
    let yawSensitivity = SettingsItemModel<Double>(id: .yawSensitivity, value: 100)
    let pitchSensitivity = SettingsItemModel<Double>(id: .pitchSensitivity, value: 100)
    let rollSensitivity = SettingsItemModel<Double>(id: .rollSensitivity, value: 100)
    let gyroToStickMinOffset = SettingsItemModel<Double>(id: .gyroToStickMinOffset, value: 0)
    let synthPhysicalInput = SettingsItemModel<Bool>(id: .synthPhysicalInput, value: false)
    
    // MARK: Drawing Toolkit

    let pencilTick = SettingsItemModel<Int>(id: .pencilTick, value: PencilTickMode.disabled.rawValue)
    let pencilTickInterval = SettingsItemModel<Double>(id: .pencilTickInterval, value: 1500)
    let pencilTipOffset = SettingsItemModel<Bool>(id: .pencilTipOffset, value: false)
    let pressureCurve = SettingsItemModel<Bool>(id: .pressureCurve, value: false)
    let doubleTapShortcut = SettingsItemModel<Bool>(id: .doubleTapShortcut, value: false)
    let squeezeShortcut = SettingsItemModel<Bool>(id: .squeezeShortcut, value: false)
    let pencilPausesNativeTouch = SettingsItemModel<Bool>(id: .pencilPausesNativeTouch, value: false)
    let disablePencilSlideGesture = SettingsItemModel<Bool>(id: .disablePencilSlideGesture, value: false)
    let pencilMode = SettingsItemModel<Int>(id: .pencilMode, value: PencilAndHoverMode.pencilOnly.rawValue)
    
    // MARK: Gestures

    let softKeyboardGesture = SettingsItemModel<Int>(id: .softKeyboardGesture, value: SettingsSoftKeyboardGesture.disabled.rawValue)
    let slideToSettingsScreenEdge = SettingsItemModel<Int>(id: .slideToSettingsScreenEdge, value: GestureScreenEdge.right.rawValue)
    let slideToToolboxScreenEdge = SettingsItemModel<Int>(id: .slideToToolboxScreenEdge, value: GestureScreenEdge.left.rawValue)
    let slideToSettingsDistance = SettingsItemModel<Double>(id: .slideToSettingsDistance, value: 0.2)
    let edgeSlidingSensitivity = SettingsItemModel<Double>(id: .edgeSlidingSensitivity, value: 15)

    // MARK: Peripherals

    let externalDisplayMode = SettingsItemModel<Int>(id: .externalDisplayMode, value: 0)
    let localMousePointerMode = SettingsItemModel<Int>(id: .localMousePointerMode, value: 0)
    let reverseMouseWheelDirection = SettingsItemModel<Int>(id: .reverseMouseWheelDirection, value: 0)
    let citrixX1Mouse = SettingsItemModel<Bool>(id: .citrixX1Mouse, value: false)
    let globeAsEscape = SettingsItemModel<Bool>(id: .globeAsEscape, value: false)
    let swapCommandControl = SettingsItemModel<Bool>(id: .swapCommandControl, value: false)
    let trackpadPinchZoomsStream = SettingsItemModel<Bool>(id: .trackpadPinchZoomsStream, value: false)
    
    // MARK: Audio

    let audioOnPC = SettingsItemModel<Bool>(id: .audioOnPC, value: false)
    let localVolume = SettingsItemModel<Double>(id: .localVolume, value: 100)
    let duckOtherApps = SettingsItemModel<Bool>(id: .duckOtherApps, value: false)
    let muteInBackground = SettingsItemModel<Bool>(id: .muteInBackground, value: false)
    let audioConfig = SettingsItemModel<Int>(id: .audioConfig, value: AudioConfig.stereo.rawValue)
    let audioBufferLimit = SettingsItemModel<Double>(id: .audioBufferLimit, value: 80)

    // MARK: Others

    let statsOverlay = SettingsItemModel<Int>(id: .statsOverlay, value: StatsOverlayLevel.off.rawValue)
    let statsOverlayPosition = SettingsItemModel<Int>(id: .statsOverlayPosition, value: 0)
    let unlockDisplayOrientation = SettingsItemModel<Int>(id: .unlockDisplayOrientation, value: 1)
    let portraitStreamOffset = SettingsItemModel<Double>(id: .portraitStreamOffset, value: 0)
    let backgroundSessionTimer = SettingsItemModel<Double>(id: .backgroundSessionTimer, value: 0)
    let quitAppOnDisconnect = SettingsItemModel<Bool>(id: .quitAppOnDisconnect, value: quitAppOnDisconnectEnabled())
    let appTheme = SettingsItemModel<Int>(id: .appTheme, value: UIUserInterfaceStyle.light.rawValue)
    let colorTheme = SettingsItemModel<Int>(id: .colorTheme, value: 0)
    let colorThemeAnimations = SettingsItemModel<Bool>(id: .colorThemeAnimations, value: true)
    let matchAppIcon = SettingsItemModel<Bool>(id: .matchAppIcon, value: true)
    let optimizeGames = SettingsItemModel<Bool>(id: .optimizeGames, value:true)
    let multiController = SettingsItemModel<Bool>(id: .multiController, value: true)
    let softKeyboardToolbar = SettingsItemModel<Bool>(id: .softKeyboardToolbar, value: true)
    let softKeyboardHeight = SettingsItemModel<Double>(id: .softKeyboardHeight, value: 0)
    let rememberFoldState = SettingsItemModel<Bool>(id: .rememberFoldState, value: true)

    // MARK: Experimental

    let relativeTouchSlideThreshold = SettingsItemModel<Double>(id: .relativeTouchSlideThreshold, value: 0)
    let singleTapSensitivity = SettingsItemModel<Double>(id: .singleTapSensitivity, value: 0)
    let leftClickDelay = SettingsItemModel<Double>(id: .leftClickDelay, value: 0)
    let renderingBackend = SettingsItemModel<Int>(id: .renderingBackend, value: 0)
    let fullColorRange = SettingsItemModel<Bool>(id: .fullColorRange, value: false)
    let enableGraphs = SettingsItemModel<Bool>(id: .performanceGraph, value: false)
    let sendDummyEvent = SettingsItemModel<Bool>(id: .sendDummyEvent, value: false)
    let perfLog = SettingsItemModel<Bool>(id: .perfLog, value: UserDefaults.standard.bool(forKey: PerfLogEnabledDefaultsKey))
    let perfLogActions = SettingsItemModel<Int>(id: .perfLogActions, value: -1)

    @Published private(set) var revision = 0
    private var cancellables = Set<AnyCancellable>()

    init() {
        [
            // Video
            streamProfile.objectWillChange,
            resolution.objectWillChange,
            usesCustomResolution.objectWillChange,
            frameRate.objectWillChange,
            bitrate.objectWillChange,
            bitrateSliderPosition.objectWillChange,
            codec.objectWillChange,
            hdr.objectWillChange,
            yuv444.objectWillChange,
            framePacing.objectWillChange,
            interpolationLevel.objectWillChange,
            streamDimensionScale.objectWillChange,
            frameQueueSize.objectWillChange,
            asyncFrameDequeue.objectWillChange,
            pictureInPicture.objectWillChange,

            // Touch Control
            touchMode.objectWillChange,
            mousePointerVelocity.objectWillChange,
            zoomViewportPointerVelocity.objectWillChange,
            pointerVelocityDivider.objectWillChange,
            pointerVelocityFactor.objectWillChange,
            delayLeftClick.objectWillChange,
            passthroughGestures.objectWillChange,
            cursorInertia.objectWillChange,
            cursorInertiaDeceleration.objectWillChange,
            trackpadGestures.objectWillChange,
            ctrlDownForPinch.objectWillChange,
            scrollSensitivity.objectWillChange,
            pinchSensitivity.objectWillChange,
            floatingKeyboardButton.objectWillChange,
            onScreenWidget.objectWillChange,
            buttonVisualFeedback.objectWillChange,
            trackTouchPoint.objectWillChange,

            // Controller
            controllerNavigation.objectWillChange,
            streamingRadialMenuDelay.objectWillChange,
            controllerMouseVelocity.objectWillChange,
            controllerMouseExpo.objectWillChange,
            swapABXY.objectWillChange,
            hapticEngine.objectWillChange,
            emulatedControllerType.objectWillChange,
            gyroMode.objectWillChange,
            gyroSensitivity.objectWillChange,
            leftStickMinOffset.objectWillChange,
            rightStickMinOffset.objectWillChange,

            // Motion Control
            controllerGyroSwitchButton.objectWillChange,
            reverseHoldButton.objectWillChange,
            gyroSource.objectWillChange,
            swapYawAndRoll.objectWillChange,
            mapGyroTo.objectWillChange,
            yawPitchToRightStick.objectWillChange,
            rollToLeftStick.objectWillChange,
            yawSensitivity.objectWillChange,
            pitchSensitivity.objectWillChange,
            rollSensitivity.objectWillChange,
            gyroToStickMinOffset.objectWillChange,
            synthPhysicalInput.objectWillChange,

            // Drawing Toolkit
            pencilTick.objectWillChange,
            pencilTickInterval.objectWillChange,
            pencilTipOffset.objectWillChange,
            pressureCurve.objectWillChange,
            doubleTapShortcut.objectWillChange,
            squeezeShortcut.objectWillChange,
            pencilPausesNativeTouch.objectWillChange,
            disablePencilSlideGesture.objectWillChange,
            pencilMode.objectWillChange,

            // Gestures
            softKeyboardGesture.objectWillChange,
            slideToSettingsScreenEdge.objectWillChange,
            slideToToolboxScreenEdge.objectWillChange,
            slideToSettingsDistance.objectWillChange,
            edgeSlidingSensitivity.objectWillChange,

            // Peripherals
            externalDisplayMode.objectWillChange,
            localMousePointerMode.objectWillChange,
            reverseMouseWheelDirection.objectWillChange,
            citrixX1Mouse.objectWillChange,
            globeAsEscape.objectWillChange,
            swapCommandControl.objectWillChange,
            trackpadPinchZoomsStream.objectWillChange,

            // Audio
            audioOnPC.objectWillChange,
            localVolume.objectWillChange,
            duckOtherApps.objectWillChange,
            muteInBackground.objectWillChange,
            audioConfig.objectWillChange,
            audioBufferLimit.objectWillChange,

            // Others
            statsOverlay.objectWillChange,
            statsOverlayPosition.objectWillChange,
            unlockDisplayOrientation.objectWillChange,
            portraitStreamOffset.objectWillChange,
            backgroundSessionTimer.objectWillChange,
            appTheme.objectWillChange,
            colorTheme.objectWillChange,
            colorThemeAnimations.objectWillChange,
            matchAppIcon.objectWillChange,
            optimizeGames.objectWillChange,
            multiController.objectWillChange,
            softKeyboardToolbar.objectWillChange,
            softKeyboardHeight.objectWillChange,
            rememberFoldState.objectWillChange,

            // Experimental
            relativeTouchSlideThreshold.objectWillChange,
            singleTapSensitivity.objectWillChange,
            leftClickDelay.objectWillChange,
            renderingBackend.objectWillChange,
            fullColorRange.objectWillChange,
            enableGraphs.objectWillChange,
            sendDummyEvent.objectWillChange
        ].forEach { publisher in
            publisher
                .receive(on: RunLoop.main)
                .sink { [weak self] in self?.revision &+= 1 }
                .store(in: &cancellables)
        }
    }
}

/// Swift counterpart of `controllerNavigationSwitchFlipped:`. The row action
/// owns only the decision to begin setup; this coordinator owns the multi-step
/// controller capture workflow so the catalog and renderer stay generic.
@available(iOS 13.0, tvOS 13.0, *)
private final class ControllerNavigationSetupCoordinator {
    private enum Phase {
        case localRadialButton
        case localRadialButtonSide
        case streamingRadialButton
        case streamingRadialButtonSide
        case mouseStick
        case mouseLeftButton
        case mouseRightButton
        case finished
    }

    private weak var presenter: UIViewController?
    private weak var controller: GCController?
    private let completion: (Bool) -> Void
    private let dataManager = DataManager()
    private var phase: Phase = .localRadialButton
    private var capturedButtons = Set<Int32>()
    private var previouslyPressedButtons = Set<Int32>()
    private var alertController: UIAlertController?
    private var completionDelivered = false

    init(presenter: UIViewController?, completion: @escaping (Bool) -> Void) {
        self.presenter = presenter
        self.completion = completion
    }

    func start() {
        guard let presenter else {
            finish(completed: false)
            return
        }
        guard let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil }) else {
            presentWaitingForController(in: presenter)
            return
        }
        self.controller = controller
        phase = .localRadialButton
        capturedButtons.removeAll()
        previouslyPressedButtons.removeAll()

        let alert = UIAlertController(
            title: "Controller Navigation".localized,
            message: "radialMenuButtonTip".localized,
            preferredStyle: .alert
        )
        alertController = alert
        presenter.present(alert, animated: true) { [weak self] in
            self?.beginListening(to: controller)
        }
    }

    func cancel() {
        cleanupControllerListener()
        alertController?.dismiss(animated: false)
        finish(completed: false)
    }

    private func presentWaitingForController(in presenter: UIViewController) {
        let alert = UIAlertController(
            title: nil,
            message: "Waiting for controller...".localized,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel) { [weak self] _ in
            self?.finish(completed: false)
        })
        alert.addAction(UIAlertAction(title: "Continue".localized, style: .default) { [weak self] _ in
            self?.start()
        })
        alertController = alert
        presenter.present(alert, animated: true)
    }

    private func beginListening(to controller: GCController) {
        if #available(iOS 14.0, *) {
            controller.physicalInputProfile.allElements.forEach {
                $0.preferredSystemGestureState = .disabled
            }
        }
        ControllerUtil.stopListeningPrimaryController(stopListenToRadialMenuButton: true)
        ControllerUtil.listen(controller: controller, swapABXY: false) { [weak self] elementDict, gamepad, _ in
            DispatchQueue.main.async {
                self?.consume(elementDict: elementDict, gamepad: gamepad)
            }
        }
    }

    private func consume(elementDict: NSDictionary, gamepad: GCExtendedGamepad) {
        guard phase != .finished,
              let settings = dataManager.retrieveSettings() else { return }

        var pressedButtons = Set<Int32>()
        for case let key as NSNumber in elementDict.allKeys {
            guard let button = elementDict[key] as? GCControllerButtonInput else { continue }
            let rawValue = key.int32Value
            if button.isPressed { pressedButtons.insert(rawValue) }
        }
        let newlyPressed = pressedButtons.subtracting(previouslyPressedButtons)
        previouslyPressedButtons = pressedButtons

        switch phase {
        case .localRadialButton:
            guard let rawValue = newlyPressed.first(where: isRadialMenuButton) else { return }
            settings.localRadialMenuButton = NSNumber(value: rawValue)
            capturedButtons.insert(rawValue)
            let position = controllerElementPosition(rawValue)
            if position == .undefined || position == .middle {
                phase = .localRadialButtonSide
                updateMessage("Which side of the controller is this button on?".localized)
                ControllerNavigator.updateHudForCustomRadialMenuButtonPosition()
            } else {
                phase = .streamingRadialButton
                updateMessage("streamingRadialMenuButtonTip".localized)
            }

        case .localRadialButtonSide:
            guard let position = selectedPosition(from: newlyPressed) else { return }
            settings.customLocalRadialMenuButtonPosition = NSNumber(value: position.rawValue)
            phase = .streamingRadialButton
            GamepadNavigationIllustrationHud.clearHud()
            updateMessage("streamingRadialMenuButtonTip".localized)

        case .streamingRadialButton:
            guard let rawValue = newlyPressed.first(where: isRadialMenuButton) else { return }
            settings.streamingRadialMenuButton = NSNumber(value: rawValue)
            capturedButtons.insert(rawValue)
            let localRawValue = settings.localRadialMenuButton?.int32Value ?? ControllerElement.null.rawValue
            if rawValue == localRawValue {
                settings.customStreamingRadialMenuButtonPosition = settings.customLocalRadialMenuButtonPosition
                phase = .mouseStick
                updateMessage(mouseStickMessage)
            } else {
                let position = controllerElementPosition(rawValue)
                if position == .undefined || position == .middle {
                    phase = .streamingRadialButtonSide
                    updateMessage("Which side of the controller is this button on?".localized)
                    ControllerNavigator.updateHudForCustomRadialMenuButtonPosition()
                } else {
                    phase = .mouseStick
                    updateMessage(mouseStickMessage)
                }
            }

        case .streamingRadialButtonSide:
            guard let position = selectedPosition(from: newlyPressed) else { return }
            settings.customStreamingRadialMenuButtonPosition = NSNumber(value: position.rawValue)
            phase = .mouseStick
            GamepadNavigationIllustrationHud.clearHud()
            updateMessage(mouseStickMessage)

        case .mouseStick:
            let leftOffset = hypotf(gamepad.leftThumbstick.xAxis.value, gamepad.leftThumbstick.yAxis.value)
            let rightOffset = hypotf(gamepad.rightThumbstick.xAxis.value, gamepad.rightThumbstick.yAxis.value)
            guard leftOffset > 0.1 || rightOffset > 0.1 else { return }
            let stick: ControllerElement = leftOffset > rightOffset ? .leftStick : .rightStick
            settings.controllerMouseStick = NSNumber(value: stick.rawValue)
            phase = .mouseLeftButton
            updateMessage("Press the button for mouse left button".localized)

        case .mouseLeftButton:
            guard let rawValue = newlyPressed.first(where: { !capturedButtons.contains($0) }) else { return }
            settings.controllerMouseLeftButton = NSNumber(value: rawValue)
            capturedButtons.insert(rawValue)
            phase = .mouseRightButton
            updateMessage("Press the button for mouse right button".localized)

        case .mouseRightButton:
            guard let rawValue = newlyPressed.first(where: { !capturedButtons.contains($0) }) else { return }
            settings.controllerMouseRightButton = NSNumber(value: rawValue)
            capturedButtons.insert(rawValue)
            complete(using: settings)

        case .finished:
            break
        }

    }

    private var mouseStickMessage: String {
        "Move the stick you want to use for mouse control. The other stick will be used for vertical and horizontal scrolling".localized
    }

    private func isRadialMenuButton(_ rawValue: Int32) -> Bool {
        ControllerNavigator.radialMenuButtonPool.contains(NSNumber(value: rawValue))
    }

    private func controllerElementPosition(_ rawValue: Int32) -> ControllerElementPosition {
        guard let element = ControllerElement(rawValue: rawValue) else { return .undefined }
        return ControllerUtil.position(for: element)
    }

    private func selectedPosition(from newlyPressed: Set<Int32>) -> ControllerElementPosition? {
        if newlyPressed.contains(ControllerElement.dpadLeft.rawValue) { return .left }
        if newlyPressed.contains(ControllerElement.dpadRight.rawValue) { return .right }
        if newlyPressed.contains(ControllerElement.dpadUp.rawValue) { return .middle }
        return nil
    }

    private func complete(using settings: Settings) {
        phase = .finished
        guard let localButton = ControllerElement(rawValue: settings.localRadialMenuButton?.int32Value ?? ControllerElement.null.rawValue),
              let streamingButton = ControllerElement(rawValue: settings.streamingRadialMenuButton?.int32Value ?? ControllerElement.null.rawValue) else {
            cancel()
            return
        }
        let localPosition = ControllerElementPosition(
            rawValue: settings.customLocalRadialMenuButtonPosition?.intValue ?? ControllerElementPosition.undefined.rawValue
        ) ?? .undefined
        let streamingPosition = ControllerElementPosition(
            rawValue: settings.customStreamingRadialMenuButtonPosition?.intValue ?? ControllerElementPosition.undefined.rawValue
        ) ?? .undefined
        ControllerNavigator.localRadialMenuButton = localButton
        ControllerNavigator.customPositionForLocalRadialMenuButton = localPosition
        ControllerNavigator.streamingRadialMenuButton = streamingButton
        ControllerNavigator.customPositionForStreamingRadialMenuButton = streamingPosition
        ControllerNavigator.streamingRadialMenuDelay = settings.streamingRadialMenuDelay?.doubleValue ?? 0
        ControllerNavigator.enabled = true
        if let settingsController = presenter as? SettingsViewController {
            ControllerNavigator.setUINavigationDelegate(settingsController)
        }
        dataManager.saveData()
        updateMessage("Finished".localized)
        cleanupControllerListener()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            ControllerNavigator.restartListening()
            self?.alertController?.dismiss(animated: false)
            self?.finish(completed: true)
        }
    }

    private func updateMessage(_ message: String) {
        alertController?.message = message
    }

    private func cleanupControllerListener() {
        controller?.extendedGamepad?.valueChangedHandler = nil
    }

    private func finish(completed: Bool) {
        guard !completionDelivered else { return }
        completionDelivered = true
        completion(completed)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
/// Shared settings-session coordinator. Section-specific state is being
/// migrated behind this object; new section code must not add navigation or
/// persistence responsibilities here.
private final class SettingsWeakSegmentedControl {
    weak var value: UISegmentedControl?

    init(_ value: UISegmentedControl) {
        self.value = value
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private final class SettingsWeakControl {
    weak var value: UIControl?

    init(_ value: UIControl) {
        self.value = value
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private final class SettingsWeakFavoriteLongPressTarget {
    weak var view: UIView?
    var isEnabled: Bool

    init(view: UIView, isEnabled: Bool) {
        self.view = view
        self.isEnabled = isEnabled
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private final class SettingsWeakSectionHitTestTarget {
    weak var view: UIView?

    init(_ view: UIView) {
        self.view = view
    }
}

@available(iOS 13.0, tvOS 13.0, *)
fileprivate final class SettingsBlockInteractionState: ObservableObject {
    @Published fileprivate var allowsHitTesting = true
}

@available(iOS 13.0, tvOS 13.0, *)
private struct SettingsVideoResolution {
    let presetDimensions: CMVideoDimensions
    let interpolation: InterpolationResolutionConfiguration
    let streamDimensions: CMVideoDimensions
    let selection: Int
    let framePacingMode: Int
    let streamDimensionScale: Double
}

@available(iOS 13.0, tvOS 13.0, *)
final class SettingsSession: NSObject, ObservableObject {
    private static let customResolutionBasisKey = "SettingsCustomResolutionBasis.v1"
    @Published var isStreaming = false {
        didSet { if isStreaming != oldValue { hostModeVisibilityChanged() } }
    }
    @Published private(set) var isGameProfileModified = false
    @Published private(set) var isTouchMouseZoomViewportEnabled = false
    fileprivate let itemRegistry = SettingsItemRegistry()
    private var itemRegistryCancellable: AnyCancellable?
    private var touchMouseZoomViewportCancellable: AnyCancellable?

    fileprivate let navigationState = SettingsNavigationState()
    var highlightedID: String? {
        get { navigationState.highlightedID }
        set { navigationState.setHighlightedID(newValue) }
    }
    @Published private(set) var menuMode: SettingsMenuMode
    @Published private(set) var favoriteSettingIdentifiers: [String]
    @Published var draggedFavoriteID: SettingsItemID?
    private var favoriteDragOrderNeedsSaving = false
    private var favoriteAutoscrollDisplayLink: CADisplayLink?
    private var favoriteAutoscrollLastTick: TimeInterval = 0
    private var favoriteAutoscrollShouldScrollUp = false
    @Published private(set) var favoritePromptHighlightedID: SettingsItemID?
    @Published private(set) var emergingHighlightIDs: Set<String> = []
    @Published var themeRevision = 0
    @Published private(set) var resolutionGeometryRevision = 0
    @Published private(set) var contentLeadingInset: CGFloat = 10
    @Published private(set) var contentTrailingInset: CGFloat = 10
    @Published private(set) var contentWidth: CGFloat = 0
    @Published private(set) var sectionFoldStates: [String: Bool]
    @Published private(set) var favoriteLongPressInteractionLockedID: SettingsItemID?
    @Published fileprivate private(set) var showsNavigationHighlight = false
    @Published fileprivate private(set) var registersNavigationAnchors = false
    private weak var navigationScrollView: UIScrollView?
    /// Rendered iOS picker controls, held weakly. These are not business
    /// state: they exist solely to replay UIKit's controller-action path.
    private var pickerControls: [SettingsItemID: SettingsWeakSegmentedControl] = [:]
    private var itemControls: [SettingsItemID: SettingsWeakControl] = [:]
    private var favoriteItemControls: [SettingsItemID: SettingsWeakControl] = [:]
    private var favoriteLongPressTargets: [SettingsItemID: SettingsWeakFavoriteLongPressTarget] = [:]
    /// Rows in the Favorites section, kept apart from `favoriteLongPressTargets`
    /// (rows in their own sections) since both can be on screen at once.
    private var favoriteRowTargets: [SettingsItemID: SettingsWeakFavoriteLongPressTarget] = [:]
    private var favoritePickerControls: [SettingsItemID: SettingsWeakSegmentedControl] = [:]
    private var sectionHitTestTargets: [String: SettingsWeakSectionHitTestTarget] = [:]
    private var sectionInteractionStates: [String: SettingsBlockInteractionState] = [:]
    private var blockInteractionStates: [String: SettingsBlockInteractionState] = [:]
    private var favoriteItemInteractionStates: [SettingsItemID: SettingsBlockInteractionState] = [:]
    private var sectionControlInteractionDisabledIDs = Set<String>()
    private var navigationAnchorRects: [String: CGRect] = [:]

    private(set) var customWidth: Int
    private(set) var customHeight: Int
    private var lastPresetResolution: Int
    private var loadedRenderingBackend: Int
    private var loadedUnlockDisplayOrientation = false
    private var resolvedThemeStyle: Int
    private var knownVisibleSettingIDs: Set<String> = []
    private var emergingHighlightGenerations: [String: UInt] = [:]
    private var shouldScrollToHighlightedID = true
    private var nextHighlightScrollUsesSwiftUI = false
    private var pendingNavigationAnchorScrollID: String?
    private var scheduledInitialSectionHitTestWarmUp = false
    private var pendingInitialSettingsMenuOffsetY: CGFloat?
    private var pendingInitialSettingsMenuOffsetRetryCount = 0
    private var pendingInitialSettingsMenuOffsetRetryScheduled = false
    fileprivate weak var presentingController: UIViewController?
    private var cachedDisplaySizes: [Int: CGSize] = [:]
    private var cachedSafeAreaSizes: [Int: CGSize] = [:]
    private weak var lastResolutionWindow: UIWindow?
    private var isPersistingSettings = false
    private var portraitStreamOffsetChangedInMenu = false
    private var screenConnectionNotificationTokens: [NSObjectProtocol] = []
    private var controllerNavigationSetupCoordinator: ControllerNavigationSetupCoordinator?
    private weak var capturedGyroSwitchController: GCController?
    private var activeContinuousInteractionSources: [SettingsItemID: SettingsContinuousInteractionSource] = [:]
    private var controllerContinuousInteractionEndTasks: [SettingsItemID: DispatchWorkItem] = [:]
    private var continuousInteractionPreviewSuppressedUntil: CFTimeInterval = 0
    private lazy var scrollCancellableInteractionDescriptors: [SettingsItemDescriptor] = {
        allItemDescriptors.filter { $0.continuousInteraction?.cancelsOnScroll == true }
    }()
    private var pencilPurchaseNotificationTokens: [NSObjectProtocol] = []
    private let pendingHighlightMoveLock = NSLock()
    private var pendingHighlightMoveOffset: Int?
    private var pendingHighlightMoveUsesSectionHeadersOnly: Bool?
    private var pendingHighlightMoveScheduled = false
    private var highlightMoveCancellationGeneration: UInt64 = 0

    init(presentingController: UIViewController) {
#if !os(tvOS)
        PublicUtils.changeDefaultSettings(for: nil)
        PublicUtils.updatePartialSettings()
#endif

#if os(tvOS)
        let initialSnapshot = (presentingController as? SettingsViewController)?
            .initialSettingsSnapshotForSwiftUI()
#else
        let initialSnapshot: TemporarySettings? = nil
#endif
        guard let snapshot = initialSnapshot ?? DataManager().getSettings() else {
            preconditionFailure("SettingsSession requires an initialized TemporarySettings snapshot")
        }
        let persistedResolution = snapshot.resolutionSelected.intValue
        let supportsHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let requestedCodec = (snapshot.value(forKey: "preferredCodec") as? NSNumber)?.intValue ?? 0

        if !UserDefaults.standard.bool(forKey: settingsSectionFoldDefaultsResetKey) {
            settingsSectionFoldIdentifiers.forEach { UserDefaults.standard.removeObject(forKey: $0) }
            UserDefaults.standard.set(true, forKey: settingsSectionFoldDefaultsResetKey)
        }
        let initialSectionFoldStates = Dictionary(uniqueKeysWithValues: settingsSectionFoldIdentifiers.map { identifier in
            let expanded = snapshot.rememberFoldState
                ? (UserDefaults.standard.object(forKey: identifier) == nil
                    ? settingsSectionDefaultExpanded(identifier)
                    : UserDefaults.standard.bool(forKey: identifier))
                : settingsSectionDefaultExpanded(identifier)
            return (identifier, expanded)
        })
        sectionFoldStates = initialSectionFoldStates

        // MARK: Video

        itemRegistry.resolution.value = persistedResolution == 5 ? 1 : min(max(persistedResolution, 0), 4)
        itemRegistry.usesCustomResolution.value = persistedResolution == 5
        lastPresetResolution = persistedResolution == 5 ? 1 : min(max(persistedResolution, 0), 4)
        customWidth = snapshot.width.intValue
        customHeight = snapshot.height.intValue
        if persistedResolution == 5,
           let basis = UserDefaults.standard.dictionary(forKey: Self.customResolutionBasisKey),
           basis["submittedWidth"] as? Int == snapshot.width.intValue,
           basis["submittedHeight"] as? Int == snapshot.height.intValue,
           let width = basis["width"] as? Int, width >= 256,
           let height = basis["height"] as? Int, height >= 256 {
            customWidth = width
            customHeight = height
        }
        itemRegistry.frameRate.value = snapshot.framerate.intValue > 0 ? snapshot.framerate.intValue : 60
        let bitrateIndex = settingsBitrateIndex(for: Double(snapshot.bitrate.intValue))
        itemRegistry.bitrate.value = settingsBitrateTable[bitrateIndex]
        itemRegistry.bitrateSliderPosition.value = Double(bitrateIndex)
        itemRegistry.codec.value = requestedCodec == 0 ? (supportsHEVC ? VideoCodec.hevc.rawValue : VideoCodec.h264.rawValue) : requestedCodec
        itemRegistry.hdr.value = snapshot.enableHdr
        // One stream profile is always selected, and the video rows show and edit
        // it. With no valid selection (first launch, or Manual/Auto from an older
        // build) a "Default" profile is made from these saved settings.
        let streamProfileManager = StreamProfileManager.shared
        let createdDefaultStreamProfile = streamProfileManager.ensureSelectedProfile {
            streamProfileManager.makeProfile(
                name: "Default".localized,
                width: snapshot.width.intValue,
                height: snapshot.height.intValue,
                framerate: snapshot.framerate.intValue,
                bitrateKbps: snapshot.bitrate.intValue,
                preferredCodec: Int32(requestedCodec),
                enableHdr: snapshot.enableHdr,
                resolutionSelection: min(max(persistedResolution, 0), 5)
            )
        }
        itemRegistry.streamProfile.value = streamProfileManager.selectedIndex
        itemRegistry.yuv444.value = snapshot.enableYUV444
        itemRegistry.framePacing.value = snapshot.framePacingMode.intValue
        itemRegistry.streamDimensionScale.value = min(1, max(0, snapshot.streamDimensionScale.doubleValue))
        itemRegistry.frameQueueSize.value = Double(min(5, max(0, snapshot.frameQueueSize.intValue)))
        itemRegistry.asyncFrameDequeue.value = snapshot.asyncFrameDequeue
#if !os(tvOS)
        itemRegistry.pictureInPicture.value = snapshot.enablePIP

        // MARK: Touch Control

        itemRegistry.touchMode.value = snapshot.touchMode.intValue
        itemRegistry.mousePointerVelocity.value = settingsVelocitySliderPosition(
            for: CGFloat(snapshot.mousePointerVelocityFactor.doubleValue)
        )
        itemRegistry.zoomViewportPointerVelocity.value = settingsVelocitySliderPosition(
            for: CGFloat(snapshot.zoomViewportPointerVelocityFactor.doubleValue)
        )
        itemRegistry.pointerVelocityDivider.value = snapshot.pointerVelocityModeDivider.doubleValue * 100
        itemRegistry.pointerVelocityFactor.value = settingsVelocitySliderPosition(
            for: CGFloat(snapshot.touchPointerVelocityFactor.doubleValue)
        )
        itemRegistry.passthroughGestures.value = snapshot.passthroughGestures
        let trackpadGestureMode = snapshot.trackpadGestureMode.intValue
        itemRegistry.trackpadGestures.value = trackpadGestureMode == TrackpadGestureMode.nativeTrackpad.rawValue
            ? TrackpadGestureMode.ctrlAndScroll.rawValue : trackpadGestureMode
        itemRegistry.ctrlDownForPinch.value = snapshot.ctrlDownForPinch
        itemRegistry.scrollSensitivity.value = snapshot.scrollSensitivity.doubleValue
        itemRegistry.pinchSensitivity.value = snapshot.pinchSensitivity.doubleValue
        itemRegistry.floatingKeyboardButton.value = snapshot.floatingKeyboardButton
        itemRegistry.onScreenWidget.value = snapshot.onscreenControls.intValue
        itemRegistry.buttonVisualFeedback.value = snapshot.buttonVisualFeedback
        itemRegistry.trackTouchPoint.value = snapshot.touchPointTracking
#endif

        // MARK: Controller

        itemRegistry.controllerNavigation.value = snapshot.enableControllerNavigation
        itemRegistry.streamingRadialMenuDelay.value = snapshot.streamingRadialMenuDelay.doubleValue
        itemRegistry.controllerMouseVelocity.value = snapshot.controllerMousePointerVelocity.doubleValue
        itemRegistry.controllerMouseExpo.value = snapshot.controllerMouseExpo.doubleValue
        itemRegistry.swapABXY.value = snapshot.swapABXYButtons
        itemRegistry.hapticEngine.value = snapshot.hapticEngine.intValue
        itemRegistry.emulatedControllerType.value = snapshot.emulatedControllerType.intValue
        itemRegistry.gyroMode.value = snapshot.gyroMode.intValue
        itemRegistry.gyroSensitivity.value = snapshot.gyroSensitivity.doubleValue * 100

        // MARK: Drawing Toolkit

#if !os(tvOS)
        itemRegistry.pencilTick.value = snapshot.pencilTickMode.intValue
        itemRegistry.pencilTickInterval.value = min(4000, max(1500, snapshot.pencilTickIntervalUs.doubleValue))
        itemRegistry.pencilTipOffset.value = abs(snapshot.pencilTipOffsetX.doubleValue) > 0.01
            || abs(snapshot.pencilTipOffsetY.doubleValue) > 0.01

        // MARK: Gestures

        itemRegistry.softKeyboardGesture.value = SettingsSoftKeyboardGesture(rawValue: snapshot.keyboardToggleFingers.intValue)?.rawValue
            ?? SettingsSoftKeyboardGesture.disabled.rawValue
        let slideToSettingsEdge = GestureScreenEdge.from(rawValue: snapshot.slideToSettingsScreenEdge.intValue)
        itemRegistry.slideToSettingsScreenEdge.value = slideToSettingsEdge.rawValue
        // UIKit's Toolbox selector is presentation-only. Its selection is
        // always the opposite edge and never writes a separate setting.
        itemRegistry.slideToToolboxScreenEdge.value = slideToSettingsEdge.opposite.rawValue
        itemRegistry.slideToSettingsDistance.value = min(1, max(0.02, snapshot.slideToSettingsDistance.doubleValue))
        itemRegistry.edgeSlidingSensitivity.value = min(50, max(5, snapshot.edgeSlidingSensitivity.doubleValue))

        // MARK: Peripherals

        itemRegistry.externalDisplayMode.value = snapshot.externalDisplayMode.intValue
        itemRegistry.localMousePointerMode.value = snapshot.localMousePointerMode.intValue
        itemRegistry.reverseMouseWheelDirection.value = snapshot.reverseMouseWheelDirection ? 1 : 0
        itemRegistry.citrixX1Mouse.value = snapshot.btMouseSupport
        itemRegistry.globeAsEscape.value = snapshot.globeAsEscape
        itemRegistry.swapCommandControl.value = snapshot.swapCommandControl
        itemRegistry.trackpadPinchZoomsStream.value = snapshot.trackpadPinchZoomsStream
#endif

        // MARK: Audio

        itemRegistry.audioOnPC.value = snapshot.playAudioOnPC
        itemRegistry.localVolume.value = min(100, max(0, snapshot.localVolume.doubleValue * 100))
        itemRegistry.duckOtherApps.value = snapshot.duckOtherApps
        itemRegistry.muteInBackground.value = snapshot.muteInBackground
        itemRegistry.audioConfig.value = settingsSanitizedAudioConfig(snapshot.audioConfig.intValue)
        itemRegistry.audioBufferLimit.value = min(300, max(20, snapshot.audioBufferLimitMs.doubleValue))

        // MARK: Others

        itemRegistry.statsOverlay.value = snapshot.statsOverlayLevel.intValue
        itemRegistry.statsOverlayPosition.value = UserDefaults.standard.integer(forKey: "statsOverlayPosition")
#if !os(tvOS)
        itemRegistry.unlockDisplayOrientation.value = snapshot.unlockDisplayOrientation ? 1 : 0
        itemRegistry.portraitStreamOffset.value = min(100, max(-100, snapshot.portraitStreamOffset.doubleValue))
#endif
        itemRegistry.backgroundSessionTimer.value = Double(snapshot.backgroundSessionTimer.intValue)
        itemRegistry.appTheme.value = snapshot.appTheme.intValue
        itemRegistry.colorTheme.value = SettingsSession.colorThemePickerValue
        itemRegistry.colorThemeAnimations.value = ColorThemeManager.animationsEnabled
        itemRegistry.matchAppIcon.value = ColorThemeManager.matchAppIcon
        itemRegistry.optimizeGames.value = snapshot.optimizeGames
        itemRegistry.multiController.value = snapshot.multiController
#if !os(tvOS)
        itemRegistry.softKeyboardToolbar.value = snapshot.showKeyboardToolbar
        itemRegistry.softKeyboardHeight.value = snapshot.softKeyboardHeight
#endif
        itemRegistry.rememberFoldState.value = snapshot.rememberFoldState
        pendingInitialSettingsMenuOffsetY = snapshot.settingsMenuOffset.map { CGFloat(truncating: $0) } ?? 0

        // MARK: Experimental

#if !os(tvOS)
        itemRegistry.cursorInertia.value = snapshot.cursorInertia
        itemRegistry.cursorInertiaDeceleration.value = min(10, max(1, snapshot.cursorInertiaDeceleration.doubleValue))
        itemRegistry.relativeTouchSlideThreshold.value = snapshot.relativeTouchSlideThreshold.doubleValue
        itemRegistry.singleTapSensitivity.value = snapshot.singleTapSensitivity.doubleValue
        itemRegistry.delayLeftClick.value = snapshot.delayLeftClick
        itemRegistry.leftClickDelay.value = snapshot.leftClickDelayMs.doubleValue
#endif
        itemRegistry.renderingBackend.value = snapshot.renderingBackend.intValue
        itemRegistry.fullColorRange.value = snapshot.fullColorRange
        itemRegistry.enableGraphs.value = snapshot.enableGraphs
        itemRegistry.sendDummyEvent.value = snapshot.sendDummyEvent

        // Favorites is a section of the settings list now, not a separate mode.
        menuMode = .all
        let savedFavoriteIdentifiers = (UserDefaults.standard.array(forKey: settingsFavoriteIdentifiersKey) as? [String])
            ?? defaultFavoriteSettingIdentifiers
        favoriteSettingIdentifiers = migratedFavoriteSettingIdentifiers(
            favoriteIdentifiersAddingNewDefaults(favoriteIdentifiersApplyingDefaultsOnce(savedFavoriteIdentifiers))
        )
        draggedFavoriteID = nil
        loadedRenderingBackend = snapshot.renderingBackend.intValue
#if !os(tvOS)
        loadedUnlockDisplayOrientation = snapshot.unlockDisplayOrientation
#endif
        let savedInterpolationMaximumDimension = snapshot.interpolationMaximumDimension.intValue
        itemRegistry.interpolationLevel.value = 1
        resolvedThemeStyle = ThemeManager.userInterfaceStyle().rawValue
        self.presentingController = presentingController
        super.init()
        itemRegistryCancellable = itemRegistry.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                // Item values publish before SwiftUI re-renders. Re-evaluate
                // descriptor visibility here so direct declarative bindings
                // (toggle, picker, and slider alike) share emerging highlight
                // handling without per-control setters.
                self.refreshConditionalVisibility()
                self.objectWillChange.send()
        }
        // An older build only applied a selected profile at stream start, so its
        // values can differ from the saved rows: the profile wins.
        if !createdDefaultStreamProfile, let profile = streamProfileManager.selectedProfile {
            applyStreamProfileToRows(profile)
        }
        
#if !os(tvOS)
        PencilProInterruptedPurchaseReset.install()
        
        screenConnectionNotificationTokens = [
            NotificationCenter.default.addObserver(
                forName: UIScreen.didConnectNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshResolutionGeometry()
            },
            NotificationCenter.default.addObserver(
                forName: UIScreen.didDisconnectNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshResolutionGeometry()
            },
            NotificationCenter.default.addObserver(
                forName: Notification.Name("ScreenChanged"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshResolutionGeometry()
            },
            NotificationCenter.default.addObserver(
                forName: PublicUtils.hingeStatusDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.refreshResolutionGeometryAfterWindowChange(notification)
            },
            NotificationCenter.default.addObserver(
                forName: PublicUtils.windowGeometryDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.refreshResolutionGeometryAfterWindowChange(notification)
            },
            NotificationCenter.default.addObserver(
                forName: hostModeDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                self.itemRegistry.hostMode.value = (notification.userInfo?["protocol"] as? Int)
                    ?? UserDefaults.standard.integer(forKey: hostModeDefaultsKey)
                self.hostModeVisibilityChanged()
            },
            NotificationCenter.default.addObserver(
                forName: pointerSpeedDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self, let speed = notification.userInfo?["speed"] as? Double else { return }
                let model = (notification.userInfo?["protocol"] as? Int) == Int(HostProtocol.RDP.rawValue)
                    ? self.itemRegistry.rdpPointerSpeed : self.itemRegistry.vncPointerSpeed
                if model.value != speed { model.value = speed }
            }
        ]
        
        pencilPurchaseNotificationTokens = [
            NotificationCenter.default.addObserver(
                forName: AddOnProduct.PencilProPack.purchaseAbortedNotification(),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.resetPencilProItemsAfterInterruptedPurchase()
            },
            NotificationCenter.default.addObserver(
                forName: AddOnProduct.PencilProPack.purchaseSucceededNotification(),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.itemRegistry.onScreenWidget.value = OnScreenControlsLevel.custom.rawValue
                self.itemRegistry.pencilTick.value = PencilTickMode.manualTick.rawValue
            }
        ]
        
#endif
        
        if favoriteSettingIdentifiers != savedFavoriteIdentifiers {
            UserDefaults.standard.set(favoriteSettingIdentifiers, forKey: settingsFavoriteIdentifiersKey)
        }
        itemRegistry.interpolationLevel.value = Double(FrameInterpolator.interpolationLevel(
            for: chosenDimensions,
            savedMaximumDimension: savedInterpolationMaximumDimension
        ))
        sanitizeState()
        localVolumeChanged()
        // Match UIKit's settingsViewJustLoaded behavior: establish the initial
        // hidden-state baseline without flashing rows restored from persistence.
        knownVisibleSettingIDs = conditionallyVisibleSettingIDs

        isTouchMouseZoomViewportEnabled = itemRegistry.touchMode.value == TouchMode.relative.rawValue
            && itemRegistry.trackpadGestures.value == TrackpadGestureMode.zoomViewport.rawValue
        touchMouseZoomViewportCancellable = Publishers.CombineLatest(
            itemRegistry.touchMode.$value,
            itemRegistry.trackpadGestures.$value
        )
        .map { touchMode, pinchMode -> Bool in
            return touchMode == TouchMode.relative.rawValue
                && pinchMode == TrackpadGestureMode.zoomViewport.rawValue
        }
        .removeDuplicates()
        .dropFirst() // Establish the initial state without resetting the stream viewport.
        .sink { [weak self] enabled in
            guard let self else { return }
            self.isTouchMouseZoomViewportEnabled = enabled
            if !enabled {
                if let streamFrameVC = StreamFrameViewController.sharedInstance(),
                   RelativeTouchGestureHandler.hasUsedZoomViewport(in: streamFrameVC.streamView) {
                    streamFrameVC.resetMagnifierStreamViewWith(animated: true)
                    streamFrameVC.streamView.saveStreamingGameProfileChanges()
                }
            }
        }
    }

    deinit {
        favoriteAutoscrollDisplayLink?.invalidate()
        screenConnectionNotificationTokens.forEach(NotificationCenter.default.removeObserver)
        pencilPurchaseNotificationTokens.forEach(NotificationCenter.default.removeObserver)
    }

    var isActive: Bool { presentingController != nil }
    var usesMetal: Bool { itemRegistry.renderingBackend.value == SettingsRenderingBackend.metal.rawValue }
    var isAllSettings: Bool { menuMode == .all }
    var isRemovingFavorites: Bool { menuMode == .removeSettingItem }

    func favoriteRowNavigationID(_ id: SettingsItemID) -> String {
        settingsFavoriteRowNavigationPrefix + id.rawValue
    }

    /// The setting a navigation/highlight identifier points at, whether it's the
    /// row in its own section or its copy in Favorites.
    func settingItemID(forNavigationID identifier: String) -> SettingsItemID? {
        if identifier.hasPrefix(settingsFavoriteRowNavigationPrefix) {
            return SettingsItemID.settingItem(rawValue: String(identifier.dropFirst(settingsFavoriteRowNavigationPrefix.count)))
        }
        return SettingsItemID.settingItem(rawValue: identifier)
    }

    var isHighlightingFavoriteRow: Bool {
        highlightedID?.hasPrefix(settingsFavoriteRowNavigationPrefix) == true
    }

    var hasVisibleFavorites: Bool {
        favoriteSettingIDs.contains { isVisible($0) }
    }

    fileprivate var favoritesSectionDescriptor: SettingsSectionDescriptor {
        SettingsSectionDescriptor(
            id: .favorites,
            titleKey: "Favorites",
            icon: UIImage(systemName: "star"),
            iconPointSize: 19.5,
            iconWeight: .regular,
            iconSizeConstraint: -17
        )
    }

    /// Settings may remain mounted beneath ProfileSelector or an alert. Those
    /// controllers own ControllerNavigator at that time, so a SwiftUI rerender
    /// must not replace their HUD with Settings' action hints.
    private var ownsControllerNavigationHUD: Bool {
        guard let settingsController = presentingController as? SettingsViewController else {
            return false
        }
        return ControllerNavigator.uiNavigationDelegate === settingsController
    }

    private func updateControllerNavigationHUDIfOwned() {
        guard ownsControllerNavigationHUD else { return }
        GamepadNavigationIllustrationHud.updateNavigationElements(navigationElements())
    }

    fileprivate func registerNavigationScrollView(_ scrollView: UIScrollView?) {
        navigationScrollView = scrollView
        restoreInitialSettingsMenuOffsetIfNeeded()
        scheduleInitialSectionHitTestWarmUpIfNeeded()
    }

    func stopSettingsScrollViewImmediately() {
        guard let scrollView = navigationScrollView else { return }
        let currentOffset = scrollView.contentOffset
        scrollView.layer.removeAllAnimations()
        scrollView.setContentOffset(currentOffset, animated: false)
    }

    fileprivate func cancelContinuousInteractionsForScrolling(force: Bool = false) {
        guard force ||
              !activeContinuousInteractionSources.isEmpty ||
              !controllerContinuousInteractionEndTasks.isEmpty else { return }
        suppressContinuousInteractionPreviewsForScrolling()
        controllerContinuousInteractionEndTasks.values.forEach { $0.cancel() }
        controllerContinuousInteractionEndTasks.removeAll()
        activeContinuousInteractionSources.removeAll()

        // Run only cached cancellation hooks so scrolling does not rebuild and
        // scan the full catalog at pan start.
        scrollCancellableInteractionDescriptors.forEach { descriptor in
            descriptor.continuousInteraction?.onCancelled?(self)
        }
    }

    fileprivate var hasContinuousInteractionsToCancelForScrolling: Bool {
        !activeContinuousInteractionSources.isEmpty ||
            !controllerContinuousInteractionEndTasks.isEmpty
    }

    fileprivate func suppressContinuousInteractionPreviewsForScrolling() {
        continuousInteractionPreviewSuppressedUntil = CACurrentMediaTime()
            + settingsContinuousInteractionScrollSuppressionDuration
    }

    private func isContinuousInteractionPreviewSuppressedForScrolling(_ item: SettingsItemDescriptor) -> Bool {
        item.continuousInteraction?.cancelsOnScroll == true &&
            CACurrentMediaTime() < continuousInteractionPreviewSuppressedUntil
    }

    fileprivate func userTouchScrollWillBegin() {
        if showsNavigationHighlight {
            // showsNavigationHighlight = false
        }
        cancelContinuousInteractionsForScrolling()
    }

    private func showNavigationHighlightForControllerNavigation() {
        showsNavigationHighlight = true
        guard !usesSwiftUIScroll,
              !registersNavigationAnchors else { return }
        registersNavigationAnchors = true
    }

    private func prepareNavigationAnchorsForMenuOpeningIfNeeded() {
        guard !usesSwiftUIScroll,
              ControllerUtil.primaryGCController != nil,
              !registersNavigationAnchors else { return }
        registersNavigationAnchors = true
    }

    private func scheduleInitialSectionHitTestWarmUpIfNeeded() {
        guard enablesSectionHitTestCulling,
              !scheduledInitialSectionHitTestWarmUp else { return }
        scheduledInitialSectionHitTestWarmUp = true
        DispatchQueue.main.asyncAfter(deadline: .now() + settingsInitialSectionHitTestWarmUpDelay) { [weak self] in
            self?.warmUpSectionHitTestStateForCurrentScrollPosition()
        }
    }

    fileprivate func warmUpSectionHitTestStateForCurrentScrollPosition() {
        guard let scrollView = navigationScrollView else { return }
        // updateSectionHitTesting(for: scrollView)
        DispatchQueue.main.async { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            self.updateSectionHitTesting(for: scrollView)
        }
    }
    
    fileprivate func warmUpFavoriteHitTestStateForCurrentScrollPosition() {
        guard let scrollView = navigationScrollView else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            updateSectionHitTesting(for: scrollView)
        }
    }

    fileprivate func updateNavigationAnchorRects(_ anchors: [String: CGRect]) {
        guard !usesSwiftUIScroll,
              !settingsRectMapApproximatelyEqual(navigationAnchorRects, anchors) else { return }
        navigationAnchorRects = anchors
        restoreInitialSettingsMenuOffsetIfNeeded()
        if let id = pendingNavigationAnchorScrollID,
           navigationAnchorRects[id] != nil {
            pendingNavigationAnchorScrollID = nil
            scrollNavigationTargetIntoView(id)
        }
    }

    private func restoreInitialSettingsMenuOffsetIfNeeded() {
        guard let desiredY = pendingInitialSettingsMenuOffsetY,
              let scrollView = navigationScrollView else { return }

        if desiredY > 1 {
            scrollView.isHidden = true
        }

        let minimumY = -scrollView.adjustedContentInset.top
        let maximumY = max(
            minimumY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let hasScrollableLayout = scrollView.bounds.height > 0 && scrollView.contentSize.height > scrollView.bounds.height
        let layoutCanReachDesiredOffset = maximumY + 2 >= desiredY
        if desiredY > 1,
           (!hasScrollableLayout || !layoutCanReachDesiredOffset),
           pendingInitialSettingsMenuOffsetRetryCount < 8 {
            scheduleInitialSettingsMenuOffsetRestoreRetry()
            return
        }

        let targetY = min(max(desiredY, minimumY), maximumY)
        scrollView.layer.removeAllAnimations()
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: false)
        scrollView.isHidden = false
        pendingInitialSettingsMenuOffsetY = nil
        pendingInitialSettingsMenuOffsetRetryScheduled = false
        pendingInitialSettingsMenuOffsetRetryCount = 0
    }

    private func scheduleInitialSettingsMenuOffsetRestoreRetry() {
        guard !pendingInitialSettingsMenuOffsetRetryScheduled else { return }
        pendingInitialSettingsMenuOffsetRetryScheduled = true
        pendingInitialSettingsMenuOffsetRetryCount += 1
        DispatchQueue.main.async { [weak self] in
            self?.pendingInitialSettingsMenuOffsetRetryScheduled = false
            self?.restoreInitialSettingsMenuOffsetIfNeeded()
        }
    }

    fileprivate func scrollNavigationTargetIntoView(_ id: String, animated: Bool = true) {
        guard !usesSwiftUIScroll,
              let scrollView = navigationScrollView,
              let targetRect = navigationAnchorRects[id] else { return }

        let minimumY = -scrollView.adjustedContentInset.top
        let maximumY = max(
            minimumY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let targetY = min(max(targetRect.midY - scrollView.bounds.height / 2, minimumY), maximumY)
        guard abs(scrollView.contentOffset.y - targetY) > 0.5 else {
            updateSectionHitTesting(for: scrollView)
            return
        }
        cancelContinuousInteractionsForScrolling()
        scrollView.layer.removeAllAnimations()
        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: targetY)
        guard animated else {
            scrollView.setContentOffset(targetOffset, animated: false)
            updateSectionHitTesting(for: scrollView)
            return
        }

        UIView.animate(
            withDuration: 0.1,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
            animations: {
                scrollView.contentOffset = targetOffset
            },
            completion: { _ in
                self.updateSectionHitTesting(for: scrollView)
            }
        )
    }

    fileprivate func updateSectionHitTestingForCurrentScrollView() {
        guard let scrollView = navigationScrollView else { return }
        updateSectionHitTesting(for: scrollView, refresh: false)
    }

    var favoriteSettingIDs: [SettingsItemID] {
        var seen = Set<SettingsItemID>()
        return favoriteSettingIdentifiers.compactMap { identifier in
            guard let id = SettingsItemID.settingItem(rawValue: identifier), seen.insert(id).inserted else { return nil }
            return id
        }
    }

    // MARK: - Video

    var resolutionOptions: [SettingsPickerOption<Int>] {
        var options: [SettingsPickerOption<Int>] = [
            .init(value: 0, title: "720p".localized),
            .init(value: 1, title: "1080p".localized),
            .init(value: 2, title: "4K".localized, isEnabled: supportsHEVC),
            // .init(value: 3, title: "Safe Area".localized),
            .init(value: 4, title: PublicUtils.isTVOS ? "Full-Screen".localized : "FullScr/Window".localized)
        ]
        if !PublicUtils.isTVOS {
            options.insert(.init(value: 3, title: "Safe Area".localized), at: 3)
        }
        return options
    }

    private static let minimumFrameRate = 30
    private static let frameRateStep = 5

    /// The fastest rate the current screen can show.
    private static var screenFrameRate: Int {
        max(60, PublicUtils.currentScreen.maximumFramesPerSecond)
    }

    /// ×2 interpolation needs a screen that can show twice the stream's rate.
    private var maximumFrameRate: Int {
        let interpolating = itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue
        return max(Self.minimumFrameRate, interpolating ? Self.screenFrameRate / 2 : Self.screenFrameRate)
    }

    /// Quick choices; the slider below them sets anything in between.
    private var frameRateOptions: [SettingsPickerOption<Int>] {
        [30, 60, 120]
            .filter { $0 <= Self.screenFrameRate }
            .map { SettingsPickerOption(value: $0, title: "\($0)", isEnabled: $0 <= maximumFrameRate) }
    }

    private func setFrameRate(_ value: Int) {
        let rate = min(maximumFrameRate, max(Self.minimumFrameRate, value))
        guard rate != itemRegistry.frameRate.value else { return }
        itemRegistry.frameRate.value = rate
        updateBitrateForCurrentResolutionAndFrameRate()
    }

    var codecOptions: [SettingsPickerOption<Int>] {
        var options = [SettingsPickerOption(value: VideoCodec.h264.rawValue, title: "H.264".localized)]
        if supportsHEVC { options.append(.init(value: VideoCodec.hevc.rawValue, title: "HEVC".localized)) }
        if supportsAV1 { options.append(.init(value: VideoCodec.av1.rawValue, title: "AV1".localized)) }
        return options
    }

    var framePacingOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: FramePacingMode.off.rawValue, title: "Off".localized, isEnabled: !isStreaming),
            .init(value: FramePacingMode.legacy.rawValue, title: "Legacy".localized, isEnabled: !isStreaming),
            .init(value: FramePacingMode.queue.rawValue, title: "Queue Buffering".localized),
            .init(
                value: FramePacingMode.interpolation.rawValue,
                title: "×2 Interpolation".localized,
                isEnabled: FrameInterpolator.deviceSupportsInterpolation && !(isStreaming && itemRegistry.frameRate.value > 60)
            )
        ]
    }

    var resolutionText: String {
        _ = resolutionGeometryRevision
        let dimensions = resolveVideoResolution().presetDimensions
        return "\(dimensions.width) × \(dimensions.height)"
    }

    var bitrateText: String {
        String(format: "%.1f Mbps", itemRegistry.bitrate.value / 1000)
    }

    var interpolationText: String {
        let dimensions = resolveVideoResolution().interpolation.dimensions
        return "   \(dimensions.width) × \(dimensions.height)"
    }

    var streamDimensionText: String {
        let dimensions = resolveVideoResolution().streamDimensions
        return "   \(dimensions.width) × \(dimensions.height)"
    }

    var queueSizeText: String {
        Int(itemRegistry.frameQueueSize.value) == 0 ? "lowest latency".localized : "\(Int(itemRegistry.frameQueueSize.value))"
    }

    var pipEnabled: Bool {
        if #available(iOS 15.0, *) { return !usesMetal }
        return false
    }

    var framePacingEnabled: Bool { !usesMetal }

    /// Single declarative source for Video row identity and state rules. The
    /// renderer, navigation registry and Favorite migration can consume this
    /// catalog without maintaining another order or visibility list.

    var videoSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.streamProfile,
                setValue: { session, model, newValue in
                    session.selectStreamProfile(at: newValue, model: model)
                },
                options: { $0.streamProfileOptions },
                distribution: .proportionalToContent,
                isVisible: { !$0.isStreaming },
                hasInfo: true
            ),
            pickerItem(
                \.streamProfileActions,
                setValue: { session, _, newValue in
                    session.runStreamProfileAction(newValue)
                },
                options: { $0.streamProfileActionOptions },
                distribution: .equal,
                isVisible: { !$0.isStreaming }
            ),
            pickerItem(
                \.resolution,
                setValue: { session, model, newValue in
                        guard session.resolutionOptions.first(where: { $0.value == newValue })?.isEnabled == true else { return }
                        model.value = newValue
                        session.lastPresetResolution = newValue
                        session.itemRegistry.usesCustomResolution.value = false
                        session.updateBitrateForCurrentResolutionAndFrameRate()
                },
                options: { $0.resolutionOptions },
                distribution: .proportionalToContent,
                isVisible: { !$0.isStreaming },
                dynamicText: { $0.resolutionText }
            ),
            toggleItem(
                \.usesCustomResolution,
                setValue: { session, _, newValue in
                    session.setCustomResolution(newValue)
                },
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { !$0.isStreaming }
            ),
            pickerItem(
                \.frameRate,
                setValue: { session, _, newValue in session.setFrameRate(newValue) },
                options: { $0.frameRateOptions },
                distribution: .equal,
                isVisible: { !$0.isStreaming }
            ),
            // Edits the same value as the buttons above.
            SettingsItemDescriptor(
                id: .frameRateSlider,
                control: .slider(
                    value: { Double($0.itemRegistry.frameRate.value) },
                    setValue: { session, newValue in
                        let step = Double(Self.frameRateStep)
                        session.setFrameRate(Int((newValue / step).rounded() * step))
                    },
                    range: Double(Self.minimumFrameRate)...Double(Self.screenFrameRate),
                    valueText: { "\($0.itemRegistry.frameRate.value) FPS" }
                ),
                isVisible: { !$0.isStreaming },
                onNavigate: { session, forward in
                    let step = forward ? Self.frameRateStep : -Self.frameRateStep
                    session.setFrameRate(session.itemRegistry.frameRate.value + step)
                }
            ),
            sliderItem(
                \.bitrateSliderPosition,
                setValue: { session, _, newValue in
                    session.setBitrateSliderPosition(newValue)
                },
                range: 0...Double(settingsBitrateTable.count - 1),
                valueText: { session, _ in session.bitrateText },
                // Takes effect on the next stream; stock Sunshine can't change it mid-stream.
                isEnabled: { !$0.isStreaming },
                hasInfo: true,
                onNavigate: { $0.stepBitrate(forward: $1) }
            ),
            pickerItem(
                \.codec,
                setValue: { session, model, newValue in
                        guard session.codecOptions.contains(where: { $0.value == newValue }) else { return }
                        model.value = newValue
                        if model.value != VideoCodec.av1.rawValue {
                        self.itemRegistry.fullColorRange.value = true
                    }
                },
                options: { $0.codecOptions },
                distribution: .equal,
                isEnabled: { !$0.isStreaming },
                onValueChanged: { session in session.sanitizeState() }
            ),
            toggleItem(
                \.hdr,
                isEnabled: {
                    !$0.isStreaming &&
                    Utils.hdrSupported() &&
                    $0.itemRegistry.codec.value != VideoCodec.h264.rawValue
                },
                hasInfo: !Utils.hdrSupported()
            ),
            toggleItem(
                \.yuv444,
                isEnabled: {
                    !$0.isStreaming &&
                    $0.itemRegistry.codec.value != VideoCodec.av1.rawValue
                },
                hasInfo: true
            ),
            pickerItem(
                \.framePacing,
                setValue: { session, _, newValue in
                    session.setFramePacing(newValue)
                    if newValue != FramePacingMode.queue.rawValue {
                        session.itemRegistry.enableGraphs.value = false
                    }
                },
                options: { $0.framePacingOptions },
                distribution: .proportionalToContent,
                isEnabled: { $0.framePacingEnabled },
                hasInfo: true,
                onDisabledOptionTapped: {
                    $0.handleFramePacingDisabledOptionTap($1)
                }
            ),
            sliderItem(
                \.interpolationLevel,
                range: 0...1,
                valueText: { session, _ in session.interpolationText },
                isVisible: {
                    !$0.usesMetal &&
                    $0.itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue
                },
                hasInfo: true,
                continuousInteraction: SettingsContinuousInteractionDescriptor(
                    onBegan: { session, _ in
                        session.handleInterpolationLevelEditingChanged(true)
                    },
                    onEnded: { session, _ in
                        session.handleInterpolationLevelEditingChanged(false)
                    }
                )
            ),
            sliderItem(
                \.streamDimensionScale,
                range: 0...1,
                valueText: { session, _ in session.streamDimensionText },
                isVisible: {
                    !$0.usesMetal && !$0.isStreaming &&
                    $0.itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue
                },
                hasInfo: true
            ),
            sliderItem(
                \.frameQueueSize,
                // Whole frames only.
                setValue: { _, model, newValue in
                    model.value = min(5, max(0, newValue.rounded()))
                },
                range: 0...5,
                valueText: { session, _ in session.queueSizeText },
                isVisible: {
                    !$0.usesMetal && !$0.isStreaming &&
                    $0.itemRegistry.framePacing.value == FramePacingMode.queue.rawValue
                },
                onNavigate: { session, forward in
                    let model = session.itemRegistry.frameQueueSize
                    model.value = min(5, max(0, model.value.rounded() + (forward ? 1 : -1)))
                }
            ),
            toggleItem(
                \.asyncFrameDequeue,
                isVisible: {
                    !$0.usesMetal &&
                    ($0.itemRegistry.framePacing.value == FramePacingMode.queue.rawValue ||
                     $0.itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue)
                },
                isEnabled: { !$0.isStreaming },
                hasInfo: true
            ),
            toggleItem(
                \.pictureInPicture,
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { !$0.isStreaming },
                isEnabled: { $0.pipEnabled },
                hasInfo: true
            )
        ]
    }

    // MARK: - Touch Control

    var touchModeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: TouchMode.relative.rawValue, title: "Touchpad".localized),
            .init(value: TouchMode.native.rawValue, title: "Native Touch".localized),
            .init(value: TouchMode.absolute.rawValue, title: "Single Point".localized),
            .init(value: TouchMode.disabled.rawValue, title: "Disabled".localized)
        ]
    }

    var trackpadGestureOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: TrackpadGestureMode.pinchDisabled.rawValue, title: "No Pinch".localized),
            .init(value: TrackpadGestureMode.zoomViewport.rawValue, title: "View Zoom".localized),
            .init(value: TrackpadGestureMode.ctrlAndScroll.rawValue, title: "Ctrl+Scroll".localized)
        ]
    }

    var onScreenWidgetOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: 0, title: "Off".localized),
            .init(value: 1, title: "Custom".localized)
        ]
    }

    fileprivate var touchSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.touchMode,
                options: { $0.touchModeOptions },
                distribution: .proportionalToContent,
                // Switching mid-stream doesn't fully apply until reconnecting (#15).
                isEnabled: { !$0.isStreaming },
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { session in
                    GenericUtils.handleTouchModeChangingTip(in: session.presentingController)
                }
            ),
            pickerItem(
                \.trackpadGestures,
                options: { $0.trackpadGestureOptions },
                distribution: .proportionalToContent,
                isVisible: {$0.itemRegistry.touchMode.value == TouchMode.relative.rawValue},
            ),
            sliderItem(
                \.mousePointerVelocity,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in
                    let display = settingsVelocityDisplayPercent(for: model.value)
                    return "\(Int(display))%"
                },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                    && $0.itemRegistry.trackpadGestures.value != TrackpadGestureMode.zoomViewport.rawValue }
            ),
            sliderItem(
                \.zoomViewportPointerVelocity,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in
                    let display = settingsVelocityDisplayPercent(for: model.value)
                    return "\(Int(display))%"
                },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                    && $0.itemRegistry.trackpadGestures.value == TrackpadGestureMode.zoomViewport.rawValue }
            ),
            toggleItem(
                \.passthroughGestures,
                isVisible: {$0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue}
            ),
            sliderItem(
                \.scrollSensitivity,
                range: 0...3,
                clampedTo: 0...3,
                valueText: { _, model in "\(Int((model.value * 100).rounded()))%" },
                 isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                    || ($0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue && $0.itemRegistry.passthroughGestures.value)}
            ),
            sliderItem(
                \.pointerVelocityDivider,
                range: 0...100,
                clampedTo: 0...100,
                valueText: { _, model in
                    let divider = Int(model.value.rounded())
                    return "| \(divider)% | \(100 - divider)% |"
                },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.native.rawValue },
                hasInfo: true,
                isGameProfileSetting: true,
                continuousInteraction: SettingsContinuousInteractionDescriptor(
                    onBegan: { session, _ in session.beginTouchPointerVelocityPreview() },
                    onChanged: { session, _ in session.showTouchPointerVelocityPreview() },
                    onEnded: { session, source in session.endTouchPointerVelocityPreview(source: source) },
                    onCancelled: { session in
                        (session.presentingController as? SettingsViewController)?.dismissTouchVelocityPreview()
                    }
                )
            ),
            sliderItem(
                \.pointerVelocityFactor,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in
                    let display = settingsVelocityDisplayPercent(for: model.value)
                    return "\(Int(display))%"
                },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.native.rawValue },
                hasInfo: true,
                isGameProfileSetting: true,
                continuousInteraction: SettingsContinuousInteractionDescriptor(
                    onBegan: { session, _ in session.beginTouchPointerVelocityPreview() },
                    onChanged: { session, _ in session.showTouchPointerVelocityPreview() },
                    onEnded: { session, source in session.endTouchPointerVelocityPreview(source: source) },
                    onCancelled: { session in
                        (session.presentingController as? SettingsViewController)?.dismissTouchVelocityPreview()
                    }
                )
            ),
            toggleItem(
                \.ctrlDownForPinch,
                isVisible: {($0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                             && $0.itemRegistry.trackpadGestures.value == TrackpadGestureMode.ctrlAndScroll.rawValue)
                            || ($0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue
                            && $0.itemRegistry.passthroughGestures.value)},
                hasInfo: true
            ),
            sliderItem(
                \.pinchSensitivity,
                range: 0...3,
                clampedTo: 0...3,
                valueText: { _, model in "\(Int((model.value * 100).rounded()))%" },
                isVisible: {($0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                             && ($0.itemRegistry.trackpadGestures.value == TrackpadGestureMode.zoomViewport.rawValue
                                || $0.itemRegistry.trackpadGestures.value == TrackpadGestureMode.ctrlAndScroll.rawValue))
                            || ($0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue
                            && $0.itemRegistry.passthroughGestures.value)},
            ),
            pickerItem(
                \.onScreenWidget,
                options: { $0.onScreenWidgetOptions },
                distribution: .equal,
                hasInfo: true,
                onValueChanged: { session in
                    guard session.itemRegistry.onScreenWidget.value == OnScreenControlsLevel.custom.rawValue, !self.isStreaming else { return }
                    session.openCustomOnScreenWidgetEditor()
                }
            ),
            toggleItem(
                \.buttonVisualFeedback,
                isVisible: { _ in true }
            ),
            toggleItem(\.trackTouchPoint)
        ]
    }

    fileprivate func openCustomOnScreenWidgetEditor() {
        guard let presenter = presentingController else { return }
        let edgeSide = GestureScreenEdge.from(rawValue: itemRegistry.slideToSettingsScreenEdge.value) == .left
            ? "left".localized
            : "right".localized
        let distance = Int((itemRegistry.slideToSettingsDistance.value * 100).rounded())
        let message = LocalizationHelper.localizedString(
            forKey: "customOscTip",
            edgeSide,
            "\(distance)%"
        )
        let openedFromStreamingMenu = (presenter.value(forKey: "mainFrameViewController") as? MainFrameViewController)?.settingsExpandedInStreamView == true

        let alert = UIAlertController(
            title: "Edit layout during streaming".localized,
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "OK".localized, style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            alert?.dismiss(animated: true) {
                // Keep the original UIKit behavior: the editor opens only
                // after the instructional alert is confirmed.
                if !openedFromStreamingMenu {
                    self.presentingController?.perform(Selector(("invokeOscLayout")))
                }
            }
        })
        presenter.present(alert, animated: true)
    }

    fileprivate func showTouchPointerVelocityPreview() {
        guard let settingsController = presentingController as? SettingsViewController,
              settingsController.presentedViewController == nil,
              settingsController.view.window != nil else { return }
        settingsController.showTouchVelocityPreview(
            dividerPercent: CGFloat(itemRegistry.pointerVelocityDivider.value),
            velocityPercent: CGFloat(settingsVelocityDisplayPercent(
                for: itemRegistry.pointerVelocityFactor.value
            ))
        )
    }

    fileprivate func beginTouchPointerVelocityPreview() {
        (presentingController as? SettingsViewController)?.cancelTouchVelocityPreviewDismiss()
    }

    fileprivate func endTouchPointerVelocityPreview(source: SettingsContinuousInteractionSource) {
        guard let settingsController = presentingController as? SettingsViewController else { return }
        switch source {
        case .touch:
            settingsController.scheduleTouchVelocityPreviewDismiss()
        case .controller:
            settingsController.dismissTouchVelocityPreview()
        }
    }

    // MARK: - Controller

    private var hapticEngineOptions: [SettingsPickerOption<Int>] {
        var options: [SettingsPickerOption<Int>] = [
            .init(value: HapticEnginePreference.auto.rawValue, title: "Auto".localized),
            .init(value: HapticEnginePreference.leftRightSwapped.rawValue, title: "L/R Swapped".localized),
            .init(value: HapticEnginePreference.rumbleOff.rawValue, title: "Disabled".localized)
        ]
        if PublicUtils.isIPhone {
            options.insert(.init(value: HapticEnginePreference.rumbleDevice.rawValue, title: "Built-in".localized), at: 1)
        }
        return options
    }

    private var emulatedControllerTypeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: Int(ControllerEmulation.xbox.rawValue), title: "Xbox 360".localized),
            .init(value: Int(ControllerEmulation.ps.rawValue), title: "PS".localized),
            .init(value: Int(ControllerEmulation.xboxAndPs.rawValue), title: "Xbox + PS".localized)
        ]
    }

    private var gyroModeOptions: [SettingsPickerOption<Int>] {
        let supportsControllerGyro: Bool
        if #available(iOS 14.0, *) {
            supportsControllerGyro = true
        } else {
            supportsControllerGyro = false
        }
        var options:[SettingsPickerOption<Int>] = [
            .init(value: GyroMode.off.rawValue, title: "Off".localized),
            .init(value: GyroMode.auto.rawValue, title: "Auto".localized, isEnabled: supportsControllerGyro),
            .init(value: GyroMode.alwaysController.rawValue, title: "Controller".localized, isEnabled: supportsControllerGyro)
        ]
        
#if !os(tvOS)
        if !PublicUtils.isTVOS && !PublicUtils.isRunningOnMacAsiPadApp {
            options.insert(.init(value: GyroMode.alwaysDevice.rawValue, title: "Built-in".localized, isEnabled: CMMotionManager().isGyroAvailable), at: 2)
        }
#endif
        
        return options
    }

    fileprivate var controllerSettingsCatalog: [SettingsItemDescriptor] {
        [
            toggleItem(
                \.controllerNavigation,
                setValue: { session, model, newValue in
                    if !PublicUtils.isTVOS {model.value = newValue}
                    else {model.value = true}
                },
                hasInfo: true,
                onValueChanged: { session in
                    session.controllerNavigationValueChanged()
                }
            ),
            sliderItem(
                \.streamingRadialMenuDelay,
                range: 0...3,
                clampedTo: 0...3,
                valueText: { _, model in String(format: "%.1f s", model.value) },
                isVisible: { $0.itemRegistry.controllerNavigation.value }
            ),
            sliderItem(
                \.controllerMouseVelocity,
                range: 0...60,
                clampedTo: 0...60,
                valueText: { _, model in String(format: "%.1f", model.value) },
                isVisible: { $0.itemRegistry.controllerNavigation.value }
            ),
            sliderItem(
                \.controllerMouseExpo,
                range: 1...5,
                clampedTo: 1...5,
                valueText: { _, model in String(format: "%.1f", model.value) },
                isVisible: { $0.itemRegistry.controllerNavigation.value },
                hasInfo: true,
                continuousInteraction: SettingsContinuousInteractionDescriptor(
                    onBegan: { session, _ in
                        (session.presentingController as? SettingsViewController)?
                            .cancelControllerMouseCurvePreviewDismiss()
                    },
                    onChanged: { session, _ in
                        (session.presentingController as? SettingsViewController)?.showControllerMouseCurvePreview(
                            expo: CGFloat(session.itemRegistry.controllerMouseExpo.value)
                        )
                    },
                    onEnded: { session, source in
                        guard let settingsController = session.presentingController as? SettingsViewController else { return }
                        switch source {
                        case .touch:
                            settingsController.scheduleControllerMouseCurvePreviewDismiss()
                        case .controller:
                            settingsController.dismissControllerMouseCurvePreview()
                        }
                    },
                    onCancelled: { session in
                        (session.presentingController as? SettingsViewController)?
                            .dismissControllerMouseCurvePreview()
                    }
                )
            ),
            toggleItem(
                \.swapABXY
            ),
            pickerItem(
                \.hapticEngine,
                options: { $0.hapticEngineOptions },
                distribution: .proportionalToContent
            ),
            pickerItem(
                \.emulatedControllerType,
                options: { $0.emulatedControllerTypeOptions },
                distribution: .proportionalToContent,
                hasInfo: true,
                onValueChanged: { session in
                    GenericUtils.handleControllerEmulationTip(in: session.presentingController)
                }
            ),
            pickerItem(
                \.gyroMode,
                options: { $0.gyroModeOptions },
                distribution: .proportionalToContent,
                isVisible: {
                    $0.itemRegistry.emulatedControllerType.value != Int(ControllerEmulation.xbox.rawValue)
                },
                hasInfo: true,
                onValueChanged: { session in
                    guard session.itemRegistry.gyroMode.value != 0 else { return }
                    GenericUtils.handleEmulatedGyroModeTip(in: session.presentingController)
                }
            ),
            sliderItem(
                \.gyroSensitivity,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in "\(Int(model.value.rounded()))%" },
                isVisible: { $0.itemRegistry.emulatedControllerType.value != Int(ControllerEmulation.xbox.rawValue)
                    && $0.itemRegistry.gyroMode.value != GyroMode.off.rawValue }
            ),
            sliderItem(
                \.leftStickMinOffset,
                range: 0...16383,
                clampedTo: 0...16383,
                valueText: { _, model in "\(Int(model.value.rounded()))" },
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { session in session.previewPhysicalStickMinimumOffset(left: true) }
            ),
            sliderItem(
                \.rightStickMinOffset,
                range: 0...16383,
                clampedTo: 0...16383,
                valueText: { _, model in "\(Int(model.value.rounded()))" },
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { session in session.previewPhysicalStickMinimumOffset(left: false) }
            )
        ]
    }

    // MARK: - Motion Control

    private var controllerGyroSwitchOptions: [SettingsPickerOption<Int>] {
        [
            .init(
                value: ControllerGyroSwitchMode.disabled.rawValue,
                title: "Disabled".localized
            ),
            .init(
                value: ControllerGyroSwitchMode.pressToToggle.rawValue,
                title: "Press-toggle".localized
            ),
            .init(
                value: ControllerGyroSwitchMode.holdDown.rawValue,
                title: "Hold down".localized
            )
        ]
    }

    private var gyroSourceOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: SettingsGyroSource.builtIn.rawValue, title: "Built-in".localized),
            .init(value: SettingsGyroSource.controller.rawValue, title: "Controller".localized)
        ]
    }

    private var mapGyroToOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: MapGyroTo.mapGyroToMouse.rawValue, title: "Mouse".localized),
            .init(value: MapGyroTo.mapGyroToControllerStick.rawValue, title: "Controller Stick".localized),
            .init(value: MapGyroTo.driftCorrection.rawValue, title: "Drift Correction".localized)
        ]
    }

    fileprivate var motionSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.controllerGyroSwitchButton,
                options: { $0.controllerGyroSwitchOptions },
                distribution: .equal,
                dynamicText: { $0.controllerGyroSwitchStatusText },
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { $0.controllerGyroSwitchModeChanged() }
            ),
            toggleItem(
                \.reverseHoldButton,
                isVisible: {
                    $0.itemRegistry.controllerGyroSwitchButton.value != ControllerGyroSwitchMode.disabled.rawValue
                },
                hasInfo: true,
                isGameProfileSetting: true
            ),
            pickerItem(
                \.gyroSource,
                options: { $0.gyroSourceOptions },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS && !PublicUtils.isRunningOnMacAsiPadApp,
                isGameProfileSetting: true
            ),
            toggleItem(
                \.swapYawAndRoll,
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { $0.itemRegistry.gyroSource.value == SettingsGyroSource.controller.rawValue },
                hasInfo: true,
                isGameProfileSetting: true
            ),
            pickerItem(
                \.mapGyroTo,
                options: { $0.mapGyroToOptions },
                distribution: .equal,
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { $0.mapGyroToChanged() }
            ),
            toggleItem(
                \.yawPitchToRightStick,
                isVisible: { $0.itemRegistry.mapGyroTo.value == MapGyroTo.mapGyroToControllerStick.rawValue },
                isGameProfileSetting: true
            ),
            toggleItem(
                \.rollToLeftStick,
                isVisible: { $0.itemRegistry.mapGyroTo.value == MapGyroTo.mapGyroToControllerStick.rawValue },
                isGameProfileSetting: true
            ),
            sliderItem(
                \.yawSensitivity,
                setValue: { session, model, newValue in
                    let value = min(300, max(0, newValue))
                    model.value = value
                    session.itemRegistry.pitchSensitivity.value = value
                },
                range: 0...300,
                valueText: { _, model in
                    "\(Int(settingsVelocityDisplayPercent(for: model.value).rounded()))%"
                },
                isVisible: {
                    let mapping = $0.itemRegistry.mapGyroTo.value
                    return mapping == MapGyroTo.mapGyroToMouse.rawValue ||
                        (mapping == MapGyroTo.mapGyroToControllerStick.rawValue && $0.itemRegistry.yawPitchToRightStick.value)
                },
                isGameProfileSetting: true
            ),
            sliderItem(
                \.pitchSensitivity,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in
                    "\(Int(settingsVelocityDisplayPercent(for: model.value).rounded()))%"
                },
                isVisible: {
                    let mapping = $0.itemRegistry.mapGyroTo.value
                    return mapping == MapGyroTo.mapGyroToMouse.rawValue ||
                        (mapping == MapGyroTo.mapGyroToControllerStick.rawValue && $0.itemRegistry.yawPitchToRightStick.value)
                },
                isGameProfileSetting: true
            ),
            sliderItem(
                \.rollSensitivity,
                range: 0...300,
                clampedTo: 0...300,
                valueText: { _, model in
                    "\(Int(settingsVelocityDisplayPercent(for: model.value).rounded()))%"
                },
                isVisible: {
                    $0.itemRegistry.mapGyroTo.value == MapGyroTo.mapGyroToControllerStick.rawValue &&
                        $0.itemRegistry.rollToLeftStick.value
                },
                isGameProfileSetting: true
            ),
            sliderItem(
                \.gyroToStickMinOffset,
                range: 0...16383,
                clampedTo: 0...16383,
                valueText: { _, model in "\(Int(model.value.rounded()))" },
                isVisible: { $0.itemRegistry.mapGyroTo.value == MapGyroTo.mapGyroToControllerStick.rawValue },
                isGameProfileSetting: true,
                onValueChanged: { $0.previewGyroToStickMinimumOffset() }
            ),
            toggleItem(
                \.synthPhysicalInput,
                isVisible: { $0.itemRegistry.mapGyroTo.value == MapGyroTo.mapGyroToControllerStick.rawValue },
                isGameProfileSetting: true
            )
        ]
    }

    // MARK: - Drawing Toolkit

    private var pencilTickOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: PencilTickMode.disabled.rawValue, title: "Regular".localized),
            .init(value: PencilTickMode.manualTick.rawValue, title: "HD".localized)
        ]
    }

    private var pencilModeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: PencilAndHoverMode.hoverDisabled.rawValue, title: "Hovering Disabled".localized),
            .init(value: PencilAndHoverMode.pencilOnly.rawValue, title: "Stylus".localized),
            .init(value: PencilAndHoverMode.pencilToMouse.rawValue, title: "Mouse".localized),
            .init(value: PencilAndHoverMode.pencilToTouch.rawValue, title: "Touch".localized)
        ]
    }

    fileprivate var pencilSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.pencilTick,
                 options: { $0.pencilTickOptions },
                 distribution: .equal,
                 hasInfo: true,
                 onValueChanged: { $0.pencilTickChanged() }
            ),
            sliderItem(
                \.pencilTickInterval,
                 range: 1500...4000,
                 clampedTo: 1500...4000,
                 valueText: { _, model in "\(Int(model.value.rounded())) μs" },
                 isVisible: { $0.itemRegistry.pencilTick.value == PencilTickMode.manualTick.rawValue }
            ),
            toggleItem(
                \.pencilTipOffset,
                 onValueChanged: { $0.pencilTipOffsetChanged() }
            ),
            toggleItem(
                \.pressureCurve,
                 isGameProfileSetting: true,
                 onValueChanged: { $0.pressureCurveChanged() }
            ),
            toggleItem(
                \.doubleTapShortcut,
                 hasInfo: true,
                 isGameProfileSetting: true,
                 onValueChanged: { $0.doubleTapShortcutChanged() }
            ),
            toggleItem(
                \.squeezeShortcut,
                 isEnabled: { _ in
                     PublicUtils.iOS17_5Available
                 },
                 hasInfo: true,
                 isGameProfileSetting: true,
                 onValueChanged: { $0.squeezeShortcutChanged() }
            ),
            pickerItem(
                \.pencilMode,
                options: { $0.pencilModeOptions },
                distribution: .proportionalToContent,
                hasInfo: true,
                isGameProfileSetting: true
            ),
            toggleItem(
                \.pencilPausesNativeTouch,
                isGameProfileSetting: true,
                onValueChanged: { $0.pencilProToggleChanged(.pencilPausesNativeTouch) }
            ),
            toggleItem(
                \.disablePencilSlideGesture,
                isGameProfileSetting: true,
                onValueChanged: { $0.pencilProToggleChanged(.disablePencilSlideGesture) }
            )
        ]
    }

    // MARK: - Gestures

    private var softKeyboardGestureOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: SettingsSoftKeyboardGesture.threeFingerTap.rawValue, title: "3 Finger Tap".localized),
            .init(value: SettingsSoftKeyboardGesture.fourFingerTap.rawValue, title: "4 Finger Tap".localized),
            .init(value: SettingsSoftKeyboardGesture.fiveFingerTap.rawValue, title: "5 Finger Tap".localized),
            .init(value: SettingsSoftKeyboardGesture.disabled.rawValue, title: "Disabled".localized)
        ]
    }

    private var streamingEdgeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: GestureScreenEdge.left.rawValue, title: "Slide From Left Edge".localized),
            .init(value: GestureScreenEdge.right.rawValue, title: "Slide From Right Edge".localized)
        ]
    }

    private func gestureSlideDistanceText(_ value: Double) -> String {
        LocalizationHelper.localizedString(forKey: "    %d%% screen width", Int((value * 100).rounded()))
    }

    private func edgeSlidingSensitivityText(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }

    var gesturesSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.softKeyboardGesture,
                setValue: { _, model, newValue in
                    guard SettingsSoftKeyboardGesture(rawValue: newValue) != nil else { return }
                    model.value = newValue
                },
                options: { $0.softKeyboardGestureOptions },
                distribution: .equal,
                hasInfo: true
            ),
            pickerItem(
                \.slideToSettingsScreenEdge,
                setValue: { session, model, newValue in
                    let edge = GestureScreenEdge.from(rawValue: newValue)
                    model.value = edge.rawValue
                    session.itemRegistry.slideToToolboxScreenEdge.value = edge.opposite.rawValue
                },
                options: { $0.streamingEdgeOptions },
                distribution: .proportionalToContent
            ),
            pickerItem(
                \.slideToToolboxScreenEdge,
                setValue: { _, _, _ in },
                options: { $0.streamingEdgeOptions },
                distribution: .proportionalToContent,
                // This selector is disabled in UIKit as well: it displays the
                // opposite of Open Settings in Streaming and is not editable.
                isEnabled: { _ in false }
            ),
            sliderItem(
                \.slideToSettingsDistance,
                range: 0.02...1,
                clampedTo: 0.02...1,
                valueText: { session, model in session.gestureSlideDistanceText(model.value) },
                hasInfo: true
            ),
            sliderItem(
                \.edgeSlidingSensitivity,
                range: 5...50,
                clampedTo: 5...50,
                valueText: { session, model in session.edgeSlidingSensitivityText(model.value) },
                hasInfo: true
            )
        ]
    }

    // MARK: - Peripherals

    var externalDisplayModeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: ExternalDisplayMode.duplicated.rawValue, title: "Duplicate".localized),
            .init(value: ExternalDisplayMode.extended.rawValue, title: "External Display Only".localized)
        ]
    }

    var localMousePointerModeOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: MousePointerMode.captured.rawValue, title: "Captured".localized),
            .init(value: MousePointerMode.hidden.rawValue, title: "Hidden".localized),
            .init(value: MousePointerMode.visible.rawValue, title: "Visible".localized)
        ]
    }

    var reverseMouseWheelDirectionOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: 0, title: "Align with System".localized),
            .init(value: 1, title: "Reversed".localized)
        ]
    }

    var peripheralSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.externalDisplayMode,
                options: { $0.externalDisplayModeOptions },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { !$0.isStreaming },
                hasInfo: true
            ),
            pickerItem(
                \.localMousePointerMode,
                options: { $0.localMousePointerModeOptions },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS,
                hasInfo: true
            ),
            pickerItem(
                \.reverseMouseWheelDirection,
                options: { $0.reverseMouseWheelDirectionOptions },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS,
            ),
            toggleItem(
                \.citrixX1Mouse,
                isAvailable: !PublicUtils.isTVOS,
            ),
            toggleItem(
                \.globeAsEscape,
                isAvailable: PublicUtils.isIPad || PublicUtils.isRunningOnMacAsiPadApp,
                hasInfo: true
            ),
            toggleItem(
                \.swapCommandControl,
                isAvailable: !PublicUtils.isTVOS,
                hasInfo: true
            ),
            toggleItem(
                \.trackpadPinchZoomsStream,
                isAvailable: PublicUtils.isIPad || PublicUtils.isRunningOnMacAsiPadApp,
                hasInfo: true
            )
        ]
    }

    // MARK: - Audio

    private func volumePercentText(_ value: Double) -> String {
        LocalizationHelper.localizedString(forKey: "  %d%%  ", Int(value.rounded()))
    }

    var audioConfigOptions: [SettingsPickerOption<Int>] {
        var options = [
            SettingsPickerOption(
                value: AudioConfig.stereo.rawValue,
                title: "Stereo".localized
            ),
            SettingsPickerOption(
                value: AudioConfig.stereoSDL.rawValue,
                title: "Stereo(SDL)".localized
            )
        ]
        if #available(iOS 18.0, tvOS 18.0, *) {
            options.append(contentsOf: [
                SettingsPickerOption(
                    value: AudioConfig.SDL51.rawValue,
                    title: "5.1-channel".localized,
                    isEnabled: !isStreaming
                ),
                SettingsPickerOption(
                    value: AudioConfig.SDL71.rawValue,
                    title: "7.1-channel".localized,
                    isEnabled: !isStreaming
                )
            ])
        }
        return options
    }

    var audioSettingsCatalog: [SettingsItemDescriptor] {
        [
            toggleItem(
                \.audioOnPC,
                isVisible: { _ in !self.isStreaming }
            ),
            sliderItem(
                \.localVolume,
                range: 0...100,
                clampedTo: 0...100,
                valueText: { session, model in
                    session.volumePercentText(model.value)
                },
                onValueChanged: { session in
                    session.localVolumeChanged()
                }
            ),
            toggleItem(
                \.duckOtherApps,
                isVisible: { _ in !self.isStreaming },
            ),
            toggleItem(
                \.muteInBackground,
                onValueChanged: { session in
                    session.muteInBackgroundChanged()
                }
            ),
            pickerItem(
                \.audioConfig,
                setValue: { _, model, newValue in
                    model.value = settingsSanitizedAudioConfig(newValue)
                },
                options: { $0.audioConfigOptions },
                distribution: .proportionalToContent,
                hasInfo: true
            ),
            sliderItem(
                \.audioBufferLimit,
                setValue: { session, model, newValue in
                    let value = min(300, max(50, newValue))
                    model.value = value
                    guard session.settingsExpandedInStreamView else { return }
                    Connection.setAudioBufferLimitMs(Int32(value))
                },
                range: 50...300,
                clampedTo: 50...300,
                valueText: { _, model in "\(Int(model.value)) ms" },
                isVisible: { session in
                    session.itemRegistry.audioConfig.value == AudioConfig.stereo.rawValue
                }
            )
        ]
    }
    
    // MARK: - Others
    
    var statsOverlayOptions: [SettingsPickerOption<Int>] {
        let options = [
            SettingsPickerOption(
                value: StatsOverlayLevel.off.rawValue,
                title: "Off".localized
            ),
            SettingsPickerOption(
                value: StatsOverlayLevel.simplified.rawValue,
                title: "Simplified".localized
            ),
            SettingsPickerOption(
                value: StatsOverlayLevel.detailed.rawValue,
                title: "Detailed".localized
            ),
        ]
        return options
    }

    var unlockDisplayOrientationOptions: [SettingsPickerOption<Int>] {
        let options = [
            SettingsPickerOption(
                value: 0,
                title: "Disabled".localized
            ),
            SettingsPickerOption(
                value: 1,
                title: "Allowed".localized
            ),
        ]
        return options
    }
    
    var appThemeOptions: [SettingsPickerOption<Int>] {
        let options = [
            SettingsPickerOption(
                value: UIUserInterfaceStyle.unspecified.rawValue,
                title: "System".localized
            ),
            SettingsPickerOption(
                value: UIUserInterfaceStyle.light.rawValue,
                title: "Light".localized
            ),
            SettingsPickerOption(
                value: UIUserInterfaceStyle.dark.rawValue,
                title: "Dark".localized
            ),
        ]
        return options
    }

    var themeSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.appTheme,
                options: { $0.appThemeOptions },
                distribution: .equal,
                onValueChanged: { session in
                    session.appThemeChanged()
                }
            ),
            pickerItem(
                \.colorTheme,
                setValue: { session, _, newValue in
                    session.colorThemePickerChanged(newValue)
                },
                options: { $0.colorThemeOptions },
                distribution: .proportionalToContent,
                hasInfo: true,
                menuSections: { $0.colorThemeMenuSections }
            ),
            toggleItem(
                \.colorThemeAnimations,
                setValue: { _, model, newValue in
                    model.value = newValue
                    ColorThemeManager.animationsEnabled = newValue
                },
                isVisible: { $0.itemRegistry.colorTheme.value != 0 }
            ),
            toggleItem(
                \.matchAppIcon,
                setValue: { _, model, newValue in
                    model.value = newValue
                    ColorThemeManager.matchAppIcon = newValue
                },
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { $0.itemRegistry.colorTheme.value != 0 },
                hasInfo: true
            ),
        ]
    }

    var OthersSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.statsOverlay,
                options: { $0.statsOverlayOptions },
                distribution: .equal
            ),
            pickerItem(
                \.statsOverlayPosition,
                setValue: { _, model, newValue in
                    model.value = newValue
                    // Read by StreamFrameViewController each time the overlay updates.
                    UserDefaults.standard.set(newValue, forKey: "statsOverlayPosition")
                },
                options: { _ in [
                    .init(value: 0, title: "Top".localized),
                    .init(value: 1, title: "Top Left".localized),
                    .init(value: 2, title: "Top Right".localized),
                    .init(value: 3, title: "Bottom".localized)
                ] },
                distribution: .equal,
                isVisible: { $0.itemRegistry.statsOverlay.value != StatsOverlayLevel.off.rawValue }
            ),
            // Same value as the VNC settings' Mac Encryption, for people who
            // only use Unlock Mac before a Sunshine stream.
            toggleItem(\.sunshineMacEncryption, setValue: { session, _, newValue in saveMacEncryption(session, newValue) },
                       isAvailable: !PublicUtils.isTVOS, hasInfo: true),
            pickerItem(
                \.unlockDisplayOrientation,
                options: { $0.unlockDisplayOrientationOptions },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS && PublicUtils.isIPhone,
                isEnabled: { $0.unlockDisplayOrientationSelectorEnabled }
            ),
            sliderItem(
                \.portraitStreamOffset,
                // % of the room between the stream's edge and the camera island (+) / home indicator (-)
                range: -100...100,
                clampedTo: -100...100,
                valueText: { _, model in
                    let percent = Int(model.value.rounded())
                    if percent == 0 { return "Centered".localized }
                    return percent > 0 ? "+\(percent)%" : "\(percent)%"
                },
                isAvailable: !PublicUtils.isTVOS && !PublicUtils.isRunningOnMacAsiPadApp,
                isVisible: {
                    $0.itemRegistry.unlockDisplayOrientation.value == 1 || PublicUtils.isIPad
                },
                onValueChanged: { session in
                    guard session.isStreaming else { return }
                    session.portraitStreamOffsetChangedInMenu = true
                    StreamFrameViewController.sharedInstance()?.updatePortraitStreamOffset(
                        percent: CGFloat(session.itemRegistry.portraitStreamOffset.value.rounded())
                    )
                }
            ),
            sliderItem(
                \.backgroundSessionTimer,
                range: 0...61,
                valueText: { _, model in
                    let value = Int(model.value)
                    var labelString = LocalizationHelper.localizedString(forKey: "  keep %d min  ", value)
                    if value == 0 { labelString = "  disconnect  ".localized }
                    if value >= 61 { labelString = "  keep alive  ".localized }
                    return labelString
                }
            ),
            toggleItem(\.quitAppOnDisconnect, setValue: { session, model, newValue in
                model.value = newValue
                UserDefaults.standard.set(newValue, forKey: quitAppOnDisconnectKey)
            }, hasInfo: true),
            toggleItem(
                \.optimizeGames,
                 isVisible: { _ in
                     !self.isStreaming
                 },
                hasInfo: true
            ),
            toggleItem(
                \.multiController,
                 isVisible: { _ in
                     !self.isStreaming
                 },
            ),
            toggleItem(
                \.floatingKeyboardButton,
                isAvailable: !PublicUtils.isTVOS
            ),
            toggleItem(
                \.softKeyboardToolbar,
                isAvailable: !PublicUtils.isTVOS
            ),
            doubleBackedToggleItem(
                \.softKeyboardHeight,
                setValue: { session, model, newValue in
                    session.softKeyboardHeightToggleChanged(isOn: newValue, model: model)
                },
                isAvailable: !PublicUtils.isTVOS,
                hasInfo: true
            ),
            toggleItem(
                \.rememberFoldState,
                 isVisible: { _ in
                     !self.isStreaming
                 },
                onValueChanged: { session in
                    session.rememberFoldStateChanged()
                }
            )
        ]
    }

    fileprivate var unlockDisplayOrientationSelectorEnabled: Bool {
        let infoDictionary = Bundle.main.infoDictionary
        let requiresFullScreen = (infoDictionary?["UIRequiresFullScreen"] as? NSNumber)?.boolValue ?? true
        return requiresFullScreen || PublicUtils.isIPhone
    }

    fileprivate func softKeyboardHeightToggleChanged(isOn: Bool, model: SettingsItemModel<Double>) {
        guard isOn else {
            model.value = 0
            return
        }
        guard let presenter = presentingController else { return }
        GenericUtils.autoPopSoftKeyboard = false
        GenericUtils.setVerticalScale(view: presenter.view, show: true)

        let alertController = UIAlertController(
            title: "".localized,
            message: "Enter the relative height of the soft keyboard according to the scale (make sure app is in landscape fullscreen mode):".localized,
            preferredStyle: .alert
        )
        alertController.addTextField { textField in
            textField.placeholder = "e.g. 0.45".localized
            textField.keyboardType = .asciiCapable
            textField.autocorrectionType = .no
            textField.spellCheckingType = .no
            textField.text = model.value == 0 ? nil : String(format: "%.2f", model.value)
        }
        alertController.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel) { _ in
            GenericUtils.setVerticalScale(view: presenter.view, show: false)
        })
        alertController.addAction(UIAlertAction(title: "OK".localized, style: .default) { _ in
            model.value = PublicUtils.toCGFloat(alertController.textFields?.first?.text ?? "")
            GenericUtils.setVerticalScale(view: presenter.view, show: false)
        })
        presenter.present(alertController, animated: true)
    }

    // MARK: - Experimental

    private var renderingBackendOptions: [SettingsPickerOption<Int>] {
        [
            SettingsPickerOption(
                value: SettingsRenderingBackend.standard.rawValue,
                title: "Standard".localized
            ),
            SettingsPickerOption(
                value: SettingsRenderingBackend.metal.rawValue,
                title: "Metal (Experimental)".localized
            )
        ]
    }

    fileprivate var experimentalSettingsCatalog: [SettingsItemDescriptor] {
        [
            pickerItem(
                \.touchMode,
                idOverride: .touchModeExperimental,
                options: { $0.touchModeOptions },
                distribution: .proportionalToContent,
                isAvailable: !PublicUtils.isTVOS,
                isEnabled: { !$0.isStreaming },
                hasInfo: true,
                isGameProfileSetting: true,
                onValueChanged: { session in
                    GenericUtils.handleTouchModeChangingTip(in: session.presentingController)
                }
            ),
            toggleItem(
                \.cursorInertia,
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue }
            ),
            sliderItem(
                \.cursorInertiaDeceleration,
                range: 1...10,
                clampedTo: 1...10,
                valueText: { _, model in "\(Int(model.value.rounded()))" },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue
                             && $0.itemRegistry.cursorInertia.value }
            ),
            sliderItem(
                \.relativeTouchSlideThreshold,
                range: 0...20,
                clampedTo: 0...20,
                valueText: { _, model in String(format: " %.1f ", model.value) },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue },
                hasInfo: true
            ),
            sliderItem(
                \.singleTapSensitivity,
                range: 0...5,
                clampedTo: 0...5,
                valueText: { _, model in String(format: "  %.1f  ", model.value) },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.relative.rawValue }
            ),
            toggleItem(
                \.delayLeftClick,
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue },
                hasInfo: true
            ),
            sliderItem(
                \.leftClickDelay,
                range: 0...1000,
                clampedTo: 0...1000,
                valueText: { _, model in "  \(Int(model.value.rounded())) ms  " },
                isVisible: { $0.itemRegistry.touchMode.value == TouchMode.absolute.rawValue }
            ),
            pickerItem(
                \.renderingBackend,
                options: { $0.renderingBackendOptions },
                distribution: .equal,
                 isEnabled: { _ in !self.isStreaming },
                hasInfo: true,
                onValueChanged: { session in
                    session.renderingBackendChanged()
                },
            ),
            toggleItem(
                \.fullColorRange,
                 isVisible: { _ in
                     !self.isStreaming
                 },
                isEnabled: { $0.itemRegistry.codec.value != VideoCodec.av1.rawValue }
            ),
            toggleItem(
                \.enableGraphs,
                isVisible: {
                    $0.itemRegistry.framePacing.value == FramePacingMode.queue.rawValue
                    || $0.itemRegistry.renderingBackend.value == SettingsRenderingBackend.metal.rawValue
                },
                isEnabled: { $0.itemRegistry.framePacing.value == FramePacingMode.queue.rawValue },
                hasInfo: true,
                onValueChanged: { session in
                    session.performanceGraphChanged()
                }
            ),
            toggleItem(
                \.sendDummyEvent,
                 isVisible: { _ in
                     !self.isStreaming
                 },
            ),
            toggleItem(
                \.perfLog,
                setValue: { _, model, newValue in
                    model.value = newValue
                    UserDefaults.standard.set(newValue, forKey: PerfLogEnabledDefaultsKey)
                },
                isAvailable: !PublicUtils.isTVOS,
                hasInfo: true
            ),
            pickerItem(
                \.perfLogActions,
                setValue: { session, _, newValue in
                    session.runPerfLogAction(newValue)
                },
                options: { _ in
                    [
                        .init(value: 0, title: "Share…".localized),
                        .init(value: 1, title: "Delete All".localized)
                    ]
                },
                distribution: .equal,
                isAvailable: !PublicUtils.isTVOS,
                isVisible: { !$0.isStreaming }
            )
        ]
    }

    /// Performance Logs row: share the saved logs, or delete them.
    fileprivate func runPerfLogAction(_ action: Int) {
        itemRegistry.perfLogActions.value = -1
        guard let presenter = presentingController else { return }
        let files = PerfLogger.logFiles()
        guard !files.isEmpty else {
            let alert = UIAlertController(
                title: "No Performance Logs".localized,
                message: "Turn on Record Performance Log, then stream from a Sunshine host.".localized,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK".localized, style: .default))
            presenter.present(alert, animated: true)
            return
        }
        switch action {
        case 0:
#if !os(tvOS)
            let share = UIActivityViewController(activityItems: files, applicationActivities: nil)
            if let popover = share.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
            presenter.present(share, animated: true)
#endif
        case 1:
            let alert = UIAlertController(
                title: "Delete All Performance Logs?".localized,
                message: LocalizationHelper.localizedString(forKey: "%d files", files.count),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Delete".localized, style: .destructive) { _ in
                PerfLogger.deleteAllLogs()
            })
            alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
            presenter.present(alert, animated: true)
        default:
            break
        }
    }

    fileprivate func renderingBackendChanged() {
        sanitizeState()
        let selectedBackend = itemRegistry.renderingBackend.value
        guard selectedBackend != loadedRenderingBackend else { return }

        let applyChange = { [weak self] in
            guard let self else { return }
            let dataManager = DataManager()
            let currentSettings = dataManager.retrieveSettings()
            currentSettings?.renderingBackend = NSNumber(value: selectedBackend)
            dataManager.saveData()
            self.loadedRenderingBackend = selectedBackend
            self.persistSettings()
        }

        let revertChange = { [weak self] in
            guard let self else { return }
            self.itemRegistry.renderingBackend.value = self.loadedRenderingBackend
            self.sanitizeState()
        }

        guard selectedBackend == SettingsRenderingBackend.metal.rawValue else {
            applyChange()
            return
        }

        guard let presenter = presentingController else {
            revertChange()
            return
        }

        let alertController = UIAlertController(
            title: "Enable Metal Renderer?".localized,
            message: "metalRenderTip".localized,
            preferredStyle: .alert
        )
        alertController.addAction(UIAlertAction(title: "Apply".localized, style: .default) { _ in
            applyChange()
        })
        alertController.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel) { _ in
            revertChange()
        })
        presenter.present(alertController, animated: true)
    }

    fileprivate func performanceGraphChanged() {
        guard itemRegistry.enableGraphs.value,
              let presenter = presentingController else { return }
        let alertController = UIAlertController(
            title: "Tips".localized,
            message: "This is an experimental feature that may cause stuttering or freezing in the stream view.".localized,
            preferredStyle: .alert
        )
        alertController.addAction(UIAlertAction(title: "OK".localized, style: .default))
        presenter.present(alertController, animated: true)
    }



    // MARK: - Shared item interaction runtime

    fileprivate func sliderTouchEditingChanged(_ item: SettingsItemDescriptor, editing: Bool) {
        guard let interaction = item.continuousInteraction else { return }
        controllerContinuousInteractionEndTasks[item.id]?.cancel()
        controllerContinuousInteractionEndTasks[item.id] = nil

        if editing {
            guard activeContinuousInteractionSources[item.id] != .touch else { return }
            activeContinuousInteractionSources[item.id] = .touch
            interaction.onBegan?(self, .touch)
        } else {
            guard activeContinuousInteractionSources[item.id] == .touch else { return }
            activeContinuousInteractionSources[item.id] = nil
            interaction.onEnded?(self, .touch)
        }
    }

    fileprivate func sliderTouchValueChanged(_ item: SettingsItemDescriptor) {
        guard !isContinuousInteractionPreviewSuppressedForScrolling(item) else { return }
        item.continuousInteraction?.onChanged?(self, .touch)
    }

    fileprivate func sliderControllerValueChanged(_ item: SettingsItemDescriptor) {
        guard let interaction = item.continuousInteraction else { return }
        if activeContinuousInteractionSources[item.id] != .controller {
            activeContinuousInteractionSources[item.id] = .controller
            interaction.onBegan?(self, .controller)
        }
        interaction.onChanged?(self, .controller)

        controllerContinuousInteractionEndTasks[item.id]?.cancel()
        let itemID = item.id
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.activeContinuousInteractionSources[itemID] == .controller else { return }
            self.activeContinuousInteractionSources[itemID] = nil
            self.controllerContinuousInteractionEndTasks[itemID] = nil
            interaction.onEnded?(self, .controller)
        }
        controllerContinuousInteractionEndTasks[itemID] = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + interaction.controllerIdleInterval,
            execute: workItem
        )
    }

    // MARK: - Settings catalog root

    /// Unified item catalog consumed by navigation and other cross-section
    /// services. Sections add their items here; consumers must not know which
    /// section an accessibility identifier belongs to.
    lazy var settingsCatalog: [SettingsSectionDescriptor] = makeSettingsCatalog()

    private func makeSettingsCatalog() -> [SettingsSectionDescriptor] {
        var sections: [SettingsSectionDescriptor] = hostModeSettingsSections + [
            // Video
            SettingsSectionDescriptor(
                id: .video,
                titleKey: "Video",
                icon: UIImage(systemName: "waveform"),
                iconPointSize: 13,
                iconWeight: .bold,
                iconSizeConstraint: -15,
                items: videoSettingsCatalog
            ),

            // Controller
            SettingsSectionDescriptor(
                id: .controller,
                titleKey: "Controller",
                icon: UIImage(systemName: "gamecontroller"),
                iconPointSize: 30,
                iconWeight: .bold,
                iconSizeConstraint: -10,
                items: controllerSettingsCatalog
            ),

            // Motion Control
            SettingsSectionDescriptor(
                id: .motionControl,
                titleKey: "Motion Control",
                icon: UIImage(named: "gyroscope"),
                iconPointSize: 23,
                iconWeight: .regular,
                iconSizeConstraint: -18,
                items: motionSettingsCatalog
            ),

            // Drawing Toolkit is inserted here on iPad.

            // Peripherals
            SettingsSectionDescriptor(
                id: .peripherals,
                titleKey: "Peripherals",
                icon: UIImage(named: "cable.connector.video"),
                iconPointSize: 20,
                iconWeight: .regular,
                iconSizeConstraint: -16.9,
                items: peripheralSettingsCatalog
            ),

            // Audio
            SettingsSectionDescriptor(
                id: .audio,
                titleKey: "Audio",
                icon: UIImage(named: "speaker.wave.2"),
                iconPointSize: 20,
                iconWeight: .regular,
                iconSizeConstraint: -15.7,
                items: audioSettingsCatalog
            ),

            // Themes
            SettingsSectionDescriptor(
                id: .themes,
                titleKey: "Themes",
                icon: UIImage(systemName: "paintpalette"),
                iconPointSize: 19.5,
                iconWeight: .regular,
                iconSizeConstraint: -17,
                items: themeSettingsCatalog
            ),

            // Others
            SettingsSectionDescriptor(
                id: .others,
                titleKey: "Others",
                icon: UIImage(systemName: "cube"),
                iconPointSize: 19.5,
                iconWeight: .bold,
                iconSizeConstraint: -17,
                items: OthersSettingsCatalog
            ),

            // Experimental
            SettingsSectionDescriptor(
                id: .experimental,
                titleKey: "Experimental",
                icon: UIImage(named: "flask"),
                iconPointSize: 19,
                iconWeight: .regular,
                iconSizeConstraint: -19,
                items: experimentalSettingsCatalog
            )
        ]

        if !PublicUtils.isTVOS {
            sections.insert(
                SettingsSectionDescriptor(
                    id: .touchController,
                    titleKey: "Touch Control",
                    icon: UIImage(named: "arcade.stick.console"),
                    iconPointSize: 22,
                    iconWeight: .regular,
                    iconSizeConstraint: -13,
                    itemsParticipateInControllerNavigation: false,
                    items: touchSettingsCatalog
                ),
                at: 1
            )

            sections.insert(
                SettingsSectionDescriptor(
                    id: .gestures,
                    titleKey: "Gestures",
                    icon: UIImage(systemName: "hand.draw"),
                    iconPointSize: 23,
                    iconWeight: .bold,
                    iconSizeConstraint: -11.3,
                    items: gesturesSettingsCatalog
                ),
                at: 4
            )
        }

        if PublicUtils.pencilSectionAvailable {
            sections.insert(
                SettingsSectionDescriptor(
                    id: .pencil,
                    titleKey: "=drawingToolkit",
                    icon: UIImage(systemName: "pencil.and.outline"),
                    iconPointSize: 19,
                    iconWeight: .heavy,
                    iconSizeConstraint: -16.5,
                    itemsParticipateInControllerNavigation: false,
                    items: pencilSettingsCatalog
                ),
                at: 4
            )
        }
        return sections
    }

    private var hostModeSettingsSections: [SettingsSectionDescriptor] {
        guard !PublicUtils.isTVOS else { return [] }
        let touchModeOptions: (SettingsSession) -> [SettingsPickerOption<Int>] = { _ in
            [.init(value: 0, title: "Direct".localized), .init(value: 1, title: "Trackpad".localized)]
        }
        func saving<Value>(_ key: String) -> (SettingsSession, SettingsItemModel<Value>, Value) -> Void {
            { _, model, newValue in
                model.value = newValue
                UserDefaults.standard.set(newValue, forKey: key)
            }
        }
        func pointerSpeedItem(_ keyPath: KeyPath<SettingsItemRegistry, SettingsItemModel<Double>>,
                              _ hostProtocol: HostProtocol) -> SettingsItemDescriptor {
            sliderItem(keyPath,
                       setValue: { _, model, newValue in
                           // Steps of 0.1, as in the viewer's slider.
                           let speed = (min(max(newValue, pointerSpeedRange.lowerBound), pointerSpeedRange.upperBound) * 10).rounded() / 10
                           model.value = speed
                           UserDefaults.standard.set(speed, forKey: remoteDesktopDefaultsKey("pointerSpeed", hostProtocol))
                       },
                       range: pointerSpeedRange,
                       valueText: { _, model in String(format: "%.1f×", model.value) },
                       hasInfo: true)
        }
        return [
            SettingsSectionDescriptor(
                id: .hostMode,
                titleKey: "Mode",
                icon: UIImage(systemName: "switch.2"),
                iconPointSize: 22,
                iconWeight: .bold,
                iconSizeConstraint: -12,
                items: [
                    pickerItem(
                        \.hostMode,
                        // The Hosts screen switches modes and tells every
                        // session (hostModeDidChangeNotification).
                        setValue: { _, _, newValue in
                            NotificationCenter.default.post(name: hostModeRequestedNotification, object: nil,
                                                            userInfo: ["protocol": newValue])
                        },
                        options: { _ in
                            [.init(value: Int(HostProtocol.sunshine.rawValue), title: "Sunshine"),
                             .init(value: Int(HostProtocol.VNC.rawValue), title: "VNC"),
                             .init(value: Int(HostProtocol.RDP.rawValue), title: "RDP")]
                        },
                        distribution: .equal,
                        hasInfo: true
                    )
                ]
            ),
            SettingsSectionDescriptor(
                id: .vnc,
                titleKey: "VNC",
                icon: UIImage(systemName: "display"),
                iconPointSize: 22,
                iconWeight: .bold,
                iconSizeConstraint: -12,
                items: [
                    pickerItem(\.vncTouchMode, setValue: saving(remoteDesktopDefaultsKey("touchMode", .VNC)),
                               options: touchModeOptions, distribution: .equal, hasInfo: true),
                    toggleItem(\.vncReverseScrolling, setValue: saving(remoteDesktopDefaultsKey("reverseScrolling", .VNC)),
                               hasInfo: true),
                    pointerSpeedItem(\.vncPointerSpeed, .VNC),
                    pickerItem(\.vncPictureQuality, setValue: saving(remoteDesktopDefaultsKey("pictureQuality", .VNC)),
                               options: { _ in
                                   [.init(value: 0, title: "Full Color".localized),
                                    .init(value: 1, title: "Fewer Colors".localized)]
                               },
                               distribution: .equal, hasInfo: true),
                    toggleItem(\.vncClipboard, setValue: saving(remoteDesktopDefaultsKey("clipboard", .VNC)), hasInfo: true),
                    toggleItem(\.vncViewOnly, setValue: saving(remoteDesktopDefaultsKey("viewOnly", .VNC)), hasInfo: true),
                    toggleItem(\.vncMacEncryption, setValue: { session, _, newValue in saveMacEncryption(session, newValue) }, hasInfo: true),
                    toggleItem(\.vncKeepScreenOn, setValue: saving(remoteDesktopDefaultsKey("keepScreenOn", .VNC)), hasInfo: true),
                    toggleItem(\.vncReconnect, setValue: saving(remoteDesktopDefaultsKey("reconnect", .VNC)), hasInfo: true)
                ]
            ),
            SettingsSectionDescriptor(
                id: .rdp,
                titleKey: "RDP",
                icon: UIImage(systemName: "pc"),
                iconPointSize: 22,
                iconWeight: .bold,
                iconSizeConstraint: -12,
                items: [
                    pickerItem(\.rdpTouchMode, setValue: saving(remoteDesktopDefaultsKey("touchMode", .RDP)),
                               options: touchModeOptions, distribution: .equal, hasInfo: true),
                    toggleItem(\.rdpReverseScrolling, setValue: saving(remoteDesktopDefaultsKey("reverseScrolling", .RDP)),
                               hasInfo: true),
                    pointerSpeedItem(\.rdpPointerSpeed, .RDP),
                    pickerItem(\.rdpDesktopSize, setValue: saving(remoteDesktopDefaultsKey("desktopSize", .RDP)),
                               options: { _ in
                                   [.init(value: 0, title: "Fit Screen".localized),
                                    .init(value: 1, title: "1920 × 1080"),
                                    .init(value: 2, title: "2560 × 1440")]
                               },
                               distribution: .proportionalToContent, hasInfo: true),
                    pickerItem(\.rdpDisplayScale, setValue: saving(remoteDesktopDefaultsKey("displayScale", .RDP)),
                               options: { _ in
                                   [.init(value: 0, title: "Auto".localized),
                                    .init(value: 1, title: "100%"),
                                    .init(value: 2, title: "150%"),
                                    .init(value: 3, title: "200%")]
                               },
                               distribution: .equal, hasInfo: true),
                    pickerItem(\.rdpNetwork, setValue: saving(remoteDesktopDefaultsKey("network", .RDP)),
                               options: { _ in
                                   [.init(value: 0, title: "Best Quality".localized),
                                    .init(value: 1, title: "Low Bandwidth".localized)]
                               },
                               distribution: .equal, hasInfo: true),
                    pickerItem(\.rdpSound, setValue: saving(remoteDesktopDefaultsKey("sound", .RDP)),
                               options: { _ in
                                   [.init(value: 0, title: "Off".localized),
                                    .init(value: 1, title: "On PC".localized),
                                    .init(value: 2, title: "On Device".localized)]
                               },
                               distribution: .equal, hasInfo: true),
                    toggleItem(\.rdpClipboard, setValue: saving(remoteDesktopDefaultsKey("clipboard", .RDP)), hasInfo: true),
                    toggleItem(\.rdpKeepScreenOn, setValue: saving(remoteDesktopDefaultsKey("keepScreenOn", .RDP)), hasInfo: true),
                    toggleItem(\.rdpReconnect, setValue: saving(remoteDesktopDefaultsKey("reconnect", .RDP)), hasInfo: true)
                ]
            )
        ]
    }

    var allItemDescriptors: [SettingsItemDescriptor] {
        settingsCatalog.flatMap(\.items)
    }

    func itemDescriptor(for accessibilityIdentifier: String) -> SettingsItemDescriptor? {
        guard let id = settingItemID(forNavigationID: accessibilityIdentifier) else { return nil }
        return allItemDescriptors.first { $0.id == id }
    }

    /// Cross-section lookup used by favorites and navigation. Keeping this
    /// on the catalog owner prevents any section renderer from knowing where
    /// an item is declared.
    func settingsItem(for id: SettingsItemID) -> SettingsItemDescriptor? {
        allItemDescriptors.first { $0.id == id }
    }

    private var supportsHEVC: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) }
    private var supportsAV1: Bool {
        if #available(iOS 16.0, *) { return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) }
        return false
    }

    private var chosenWidth: Int {
        if itemRegistry.usesCustomResolution.value { return max(customWidth, 256) }
        let portrait = availableDisplaySize.width < availableDisplaySize.height
        switch itemRegistry.resolution.value {
        case 0: return portrait ? 720 : 1280
        case 1: return portrait ? 1080 : 1920
        case 2: return portrait ? 2160 : 3840
        case 3: return Int(availableSafeAreaSize.width.rounded())
        case 4: return Int(availableDisplaySize.width.rounded())
        default: return max(customWidth, 256)
        }
    }

    private var chosenHeight: Int {
        if itemRegistry.usesCustomResolution.value { return max(customHeight, 256) }
        let portrait = availableDisplaySize.width < availableDisplaySize.height
        switch itemRegistry.resolution.value {
        case 0: return portrait ? 1280 : 720
        case 1: return portrait ? 1920 : 1080
        case 2: return portrait ? 3840 : 2160
        case 3: return Int(availableSafeAreaSize.height.rounded())
        case 4: return Int(availableDisplaySize.height.rounded())
        default: return max(customHeight, 256)
        }
    }

    private var externalDisplayScreen: UIScreen? {
        PublicUtils.externalScreen
    }

    private var resolutionWindow: UIWindow? {
        presentingController?.viewIfLoaded?.window ?? lastResolutionWindow
    }

    private var targetScreen: UIScreen {
        if itemRegistry.externalDisplayMode.value == ExternalDisplayMode.extended.rawValue,
           let externalDisplayScreen {
            return externalDisplayScreen
        }
        return resolutionWindow?.screen ?? PublicUtils.currentScreen
    }

    private func nativeResolution(for pointSize: CGSize, on screen: UIScreen) -> CGSize {
        if pointSize == screen.bounds.size {
            let nativeSize = screen.nativeBounds.size
            if (pointSize.width > pointSize.height) != (nativeSize.width > nativeSize.height) {
                return CGSize(width: nativeSize.height, height: nativeSize.width)
            }
            return nativeSize
        }
        return CGSize(
            width: pointSize.width * screen.nativeScale,
            height: pointSize.height * screen.nativeScale
        )
    }

    private func nativeSafeAreaResolution(for window: UIWindow) -> CGSize {
        let size = nativeResolution(for: window.bounds.size, on: window.screen)
        let insets = window.safeAreaInsets
        let scale = window.screen.nativeScale
        if PublicUtils.isIPhone && size.width < size.height {
            // Portrait iPhone: the camera island is a top inset. Leave the same
            // room at both ends so the centered video clears it.
            return CGSize(
                width: size.width,
                height: size.height - 2 * max(insets.top, insets.bottom) * scale
            )
        }
        return CGSize(
            width: size.width - (insets.left + insets.right) * scale,
            height: size.height
        )
    }

    /// Mirrors UIKit's resolution-table inputs while Settings is attached to
    /// a window. Persistence happens after dismissal, when that window may no
    /// longer exist, so retain the last measured pixel sizes per display mode.
    private func refreshDynamicResolutionSizeCache(for sourceWindow: UIWindow? = nil) {
        guard !isPersistingSettings else { return }
        guard let window = sourceWindow ?? resolutionWindow else { return }
        lastResolutionWindow = window

        let displayMode = itemRegistry.externalDisplayMode.value
        let externalScreen = externalDisplayScreen
        let usesExternalDisplay = displayMode == ExternalDisplayMode.extended.rawValue && externalScreen != nil
        let displayScreen = usesExternalDisplay
            ? (externalScreen ?? PublicUtils.currentScreen)
            : window.screen
        let displayBounds = usesExternalDisplay ? displayScreen.bounds : window.bounds
        cachedDisplaySizes[displayMode] = nativeResolution(for: displayBounds.size, on: displayScreen)

        cachedSafeAreaSizes[displayMode] = nativeSafeAreaResolution(for: window)
    }

    private var availableDisplaySize: CGSize {
        refreshDynamicResolutionSizeCache()
        let displayMode = itemRegistry.externalDisplayMode.value
        if let cachedSize = cachedDisplaySizes[displayMode] {
            return cachedSize
        }
        let screen = targetScreen
        let bounds = displayMode == ExternalDisplayMode.extended.rawValue
            ? screen.bounds
            : (resolutionWindow?.bounds ?? screen.bounds)
        return nativeResolution(for: bounds.size, on: screen)
    }

    private var availableSafeAreaSize: CGSize {
        refreshDynamicResolutionSizeCache()
        let displayMode = itemRegistry.externalDisplayMode.value
        if let cachedSize = cachedSafeAreaSizes[displayMode] {
            return cachedSize
        }
        guard let window = resolutionWindow else {
            return availableDisplaySize
        }
        return nativeSafeAreaResolution(for: window)
    }

    private var chosenDimensions: CMVideoDimensions {
        CMVideoDimensions(width: Int32(chosenWidth), height: Int32(chosenHeight))
    }

    /// The single source for display, bitrate estimation and persisted launch dimensions.
    /// Measure once and derive interpolation/scaling from that same preset snapshot.
    private func resolveVideoResolution(for window: UIWindow? = nil) -> SettingsVideoResolution {
        refreshDynamicResolutionSizeCache(for: window)
        let wasPersisting = isPersistingSettings
        isPersistingSettings = true
        defer { isPersistingSettings = wasPersisting }

        let preset = chosenDimensions
        let interpolation = FrameInterpolator.resolutionConfiguration(
            for: preset, level: Float(itemRegistry.interpolationLevel.value)
        )
        let pacing = itemRegistry.framePacing.value
        let scale = itemRegistry.streamDimensionScale.value
        let submitted = pacing == FramePacingMode.interpolation.rawValue
            ? FrameInterpolator.scaledStreamDimensions(
                presetDimensions: preset,
                interpolationDimensions: interpolation.dimensions,
                scale: Float(scale)
            )
            : preset
        return SettingsVideoResolution(
            presetDimensions: preset, interpolation: interpolation,
            streamDimensions: submitted,
            selection: itemRegistry.usesCustomResolution.value ? 5 : itemRegistry.resolution.value,
            framePacingMode: pacing, streamDimensionScale: scale
        )
    }

    func setCustomResolution(_ enabled: Bool) {
        guard enabled else {
            itemRegistry.usesCustomResolution.value = false
            itemRegistry.resolution.value = lastPresetResolution
            updateBitrateForCurrentResolutionAndFrameRate()
            return
        }

        let suggestedDimensions = resolveVideoResolution().presetDimensions
        let alert = UIAlertController(
            title: "Enter Custom Resolution".localized,
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.placeholder = "Video Width".localized
            $0.keyboardType = .numberPad
            $0.text = suggestedDimensions.width > 0 ? "\(suggestedDimensions.width)" : nil
        }
        alert.addTextField {
            $0.placeholder = "Video Height".localized
            $0.keyboardType = .numberPad
            $0.text = suggestedDimensions.height > 0 ? "\(suggestedDimensions.height)" : nil
        }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel) { _ in
            self.itemRegistry.usesCustomResolution.value = false
        })
        alert.addAction(UIAlertAction(title: "OK".localized, style: .default) { _ in
            guard let width = Int(alert.textFields?[0].text ?? ""),
                  let height = Int(alert.textFields?[1].text ?? ""),
                  width > 0, height > 0 else {
                self.itemRegistry.usesCustomResolution.value = false
                return
            }
            let maximum = self.supportsHEVC ? 8192 : 4096
            self.customWidth = min(maximum, max(256, width))
            self.customHeight = min(maximum, max(256, height))
            self.itemRegistry.usesCustomResolution.value = true
            self.updateBitrateForCurrentResolutionAndFrameRate()
            self.showCustomResolutionWarning()
        })
        presentingController?.present(alert, animated: true)
    }

    private func showCustomResolutionWarning() {
        let warning = UIAlertController(
            title: "Custom Resolution Selected".localized,
            message: "Custom resolutions are not officially supported by GeForce Experience, so it will not set your host display resolution. You will need to set it manually while in game.\n\nResolutions that are not supported by your client or host PC may cause streaming errors.".localized,
            preferredStyle: .alert
        )
        warning.addAction(UIAlertAction(title: "OK".localized, style: .default))
        presentingController?.present(warning, animated: true)
    }

    func setFramePacing(_ value: Int) {
        guard framePacingEnabled,
              framePacingOptions.first(where: { $0.value == value })?.isEnabled == true else { return }
        let previousValue = itemRegistry.framePacing.value
        if (value == FramePacingMode.off.rawValue || value == FramePacingMode.legacy.rawValue),
           previousValue == FramePacingMode.queue.rawValue || previousValue == FramePacingMode.interpolation.rawValue {
            let alert = UIAlertController(
                title: "Tips".localized,
                message: "\n\("legacyFramePacingTip".localized)",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
            alert.addAction(UIAlertAction(title: "Confirm".localized, style: .default) { _ in
                self.applyFramePacing(value)
            })
            presentingController?.present(alert, animated: true)
            return
        }
        applyFramePacing(value)
    }

    private func applyFramePacing(_ value: Int) {
        itemRegistry.framePacing.value = value
        if value == FramePacingMode.interpolation.rawValue {
            lowerFrameRateToMaximumIfNeeded()
            GenericUtils.handleFrameInterpolationPixelFormatTip(in: presentingController)
        }
    }

    private func lowerFrameRateToMaximumIfNeeded() {
        guard itemRegistry.frameRate.value > maximumFrameRate else { return }
        setFrameRate(maximumFrameRate)
    }

    func handleFramePacingDisabledOptionTap(_ value: Int) {
        guard value == FramePacingMode.interpolation.rawValue else { return }
        _ = GenericUtils.handleFrameInterpolationAvailabilityTip(in: presentingController)
    }

    func handleInterpolationLevelEditingChanged(_ editing: Bool) {
        guard !editing else { return }
        GenericUtils.handleFrameInterpolationResolutionTip(in: presentingController)
    }

    func setBitrateSliderPosition(_ value: Double) {
        let upperBound = Double(settingsBitrateTable.count - 1)
        let clampedPosition = min(upperBound, max(0, value))
        itemRegistry.bitrateSliderPosition.value = clampedPosition
        itemRegistry.bitrate.value = settingsBitrateTable[Int(clampedPosition)]
    }

    func updateBitrateForCurrentResolutionAndFrameRate() {
        let dimensions = resolveVideoResolution().streamDimensions
        let fps = Double(itemRegistry.frameRate.value)
        let frameRateFactor = (fps <= 60 ? fps : sqrt(fps / 60) * 60) / 30
        let resolutionFactor = defaultBitrateResolutionFactor(
            pixels: Int(dimensions.width) * Int(dimensions.height)
        )
        let defaultBitrate = (resolutionFactor * frameRateFactor).rounded() * 1000
        let bitrate = min(defaultBitrate, 100_000)
        setBitrateSliderPosition(Double(settingsBitrateIndex(for: bitrate)))
    }

    private func defaultBitrateResolutionFactor(pixels: Int) -> Double {
        let table: [(pixels: Int, factor: Double)] = [
            (640 * 360, 1),
            (854 * 480, 2),
            (1280 * 720, 5),
            (1920 * 1080, 10),
            (2560 * 1440, 20),
            (3840 * 2160, 40)
        ]

        for index in table.indices {
            let entry = table[index]
            if pixels == entry.pixels {
                return entry.factor
            }
            if pixels < entry.pixels {
                guard index > table.startIndex else { return entry.factor }
                let lower = table[table.index(before: index)]
                let pixelRatio = Double(pixels - lower.pixels) / Double(entry.pixels - lower.pixels)
                return pixelRatio * (entry.factor - lower.factor) + lower.factor
            }
        }
        return table.last?.factor ?? 1
    }

    private func stepBitrate(forward: Bool) {
        let upperBound = Double(settingsBitrateTable.count - 1)
        setBitrateSliderPosition(
            stepped(itemRegistry.bitrateSliderPosition.value, in: 0...upperBound, forward: forward, ratio: 0.02)
        )
    }

    func toggleSection(identifier: String) {
        let nextValue = !(sectionFoldStates[identifier] ?? settingsSectionDefaultExpanded(identifier))
        sectionFoldStates[identifier] = nextValue
        sectionControlInteractionDisabledIDs.remove(identifier)
        setSectionHitTestingEnabled(true, for: identifier)
        UserDefaults.standard.set(nextValue, forKey: identifier)
        normalizeHighlight()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.refreshSectionHitTesting()
        }
    }

    func isSectionExpanded(_ identifier: String) -> Bool {
        sectionFoldStates[identifier] ?? settingsSectionDefaultExpanded(identifier)
    }

    fileprivate func sectionInteractionState(for identifier: String) -> SettingsBlockInteractionState {
        if let state = sectionInteractionStates[identifier] {
            return state
        }
        let state = SettingsBlockInteractionState()
        sectionInteractionStates[identifier] = state
        return state
    }

    fileprivate func blockInteractionState(for identifier: String) -> SettingsBlockInteractionState {
        if let state = blockInteractionStates[identifier] { return state }
        let state = SettingsBlockInteractionState()
        blockInteractionStates[identifier] = state
        return state
    }

    fileprivate func registerSectionHitTestTarget(_ view: UIView, for identifier: String) {
        guard enablesSectionHitTestCulling else { return }
        if let target = sectionHitTestTargets[identifier] {
            target.view = view
        } else {
            sectionHitTestTargets[identifier] = SettingsWeakSectionHitTestTarget(view)
        }
    }

    fileprivate func unregisterSectionHitTestTarget(_ view: UIView, for identifier: String) {
        guard sectionHitTestTargets[identifier]?.view === view else { return }
        sectionHitTestTargets[identifier] = nil
        sectionControlInteractionDisabledIDs.remove(identifier)
    }

    fileprivate func reEnableHitTestingForAllSections() {
        for descriptor in settingsCatalog {
            setSectionInteractionEnabled(true, for: descriptor)
        }
    }
    
    fileprivate func updateSectionHitTesting(for scrollView: UIScrollView, refresh: Bool = false) {
        // The Favorites section's rows, then the catalog sections below.
        if enablesSectionHitTestCulling, scrollView.window != nil {
            let viewport = scrollView.convert(scrollView.bounds, to: nil)
            for id in favoriteSettingIDs {
                guard let row = favoriteRowTargets[id]?.view,
                      row.window === scrollView.window else { continue }
                let isInViewport = isVisible(id) && row.convert(row.bounds, to: nil).intersects(viewport)
                let state = favoriteItemInteractionState(for: id)
                if state.allowsHitTesting != isInViewport {
                    state.allowsHitTesting = isInViewport
                }
                if let control = favoriteItemControls[id]?.value {
                    let shouldEnable = isInViewport && isItemUserInteractionEnabled(id)
                    if control.isUserInteractionEnabled != shouldEnable {
                        control.isUserInteractionEnabled = shouldEnable
                    }
                }
            }
        }
        
        guard enablesSectionHitTestCulling,
              isAllSettings,
              scrollView.window != nil else { return }

        sectionHitTestTargets = sectionHitTestTargets.filter { _, target in
            target.view?.window != nil
        }

        let viewport = scrollView
            .convert(scrollView.bounds, to: nil)
            .insetBy(
                dx: 0,
                dy: -settingsSectionHitTestViewportPadding
            )
        var nextDisabledIDs = Set<String>()
        for descriptor in settingsCatalog {
            let identifier = descriptor.id.rawValue
            guard let targetView = sectionHitTestTargets[identifier]?.view,
                  targetView.window != nil else { continue }
            let sectionRect = targetView.convert(targetView.bounds, to: nil)
            if !sectionRect.intersects(viewport) {
                nextDisabledIDs.insert(identifier)
            }
        }
        
        applySectionControlInteractionDisabledIDs(nextDisabledIDs, refresh: refresh)
    }

    private func applySectionControlInteractionDisabledIDs(_ disabledIDs: Set<String>, refresh: Bool = false) {
        // Do not prune the registry from a viewport pass.  A representable can
        // temporarily have no window while SwiftUI moves it between the
        // all-settings and favorites trees (or while a section is rebuilt).

        let newlyDisabled = refresh ? disabledIDs : disabledIDs.subtracting(sectionControlInteractionDisabledIDs)

        for descriptor in settingsCatalog where newlyDisabled.contains(descriptor.id.rawValue) {
            setSectionInteractionEnabled(false, for: descriptor)
        }
        // Rows enter/leave the viewport even while their section stays enabled.
        for descriptor in settingsCatalog where !disabledIDs.contains(descriptor.id.rawValue) {
            setSectionInteractionEnabled(true, for: descriptor)
        }
        sectionControlInteractionDisabledIDs = disabledIDs
    }

    private func setSectionHitTestingEnabled(_ enabled: Bool, for identifier: String) {
        let state = sectionInteractionState(for: identifier)
        guard state.allowsHitTesting != enabled else { return }
        DispatchQueue.main.async {
            state.allowsHitTesting = enabled
        }
    }

    private func setSectionInteractionEnabled(_ enabled: Bool, for descriptor: SettingsSectionDescriptor) {
        setSectionHitTestingEnabled(enabled, for: descriptor.id.rawValue)
        guard enabled else {
            for item in descriptor.items {
                if let control = itemControls[item.id]?.value, control.isUserInteractionEnabled {
                    control.isUserInteractionEnabled = false
                }
            }
            return
        }

        let scrollView = navigationScrollView
        let viewport = scrollView.map { $0.convert($0.bounds, to: nil) }
        let checksViewport = enablesSectionHitTestCulling && scrollView?.window != nil
        func isInViewport(_ view: UIView?) -> Bool {
            guard checksViewport else { return true }
            guard let view, let viewport, view.window === scrollView?.window else { return false }
            return view.convert(view.bounds, to: nil).intersects(viewport)
        }
        func updateState(_ identifier: String, _ value: Bool) {
            let state = blockInteractionState(for: identifier)
            DispatchQueue.main.async {
                if state.allowsHitTesting != value { state.allowsHitTesting = value }
            }
        }

        let headerID = "sectionHeader-\(descriptor.id.rawValue)"
        updateState(headerID, isInViewport(sectionHitTestTargets[headerID]?.view))
        for item in descriptor.items {
            let isVisibleInViewport = isSectionExpanded(descriptor.id.rawValue) &&
                isVisible(item) && isInViewport(favoriteLongPressTargets[item.id]?.view)
            updateState(item.id.rawValue, isVisibleInViewport)
            let control = itemControls[item.id]?.value
            guard let control = control else { continue }
            // if isVisibleInViewport {print ("checking control \(item.id.id) isInViewport \(CACurrentMediaTime())")}
            let shouldEnable = isVisibleInViewport && isItemUserInteractionEnabled(item.id)
            if control.isUserInteractionEnabled != shouldEnable {
                control.isUserInteractionEnabled = shouldEnable
            }
        }
    }
    
    fileprivate func favoriteItemInteractionState(for id: SettingsItemID) -> SettingsBlockInteractionState {
        if let state = favoriteItemInteractionStates[id] { return state }
        let state = SettingsBlockInteractionState()
        favoriteItemInteractionStates[id] = state
        return state
    }

    /* func setFavoriteItemsInteractionEnabled() {
        for id in favoriteSettingIDs {
            let state = favoriteItemInteractionState(for: id)
            if !state.allowsHitTesting { state.allowsHitTesting = true }
            guard let item = settingsItem(for: id),
                  let control = favoriteItemControls[item.id]?.value else { continue }
            print("control \(id.id) \(CACurrentMediaTime())")
            if !control.isUserInteractionEnabled {
                control.isUserInteractionEnabled = true
            }
        }
    } */

    func isItemUserInteractionEnabled(_ id: SettingsItemID) -> Bool {
        favoriteLongPressInteractionLockedID != id
    }

    func lockFavoriteLongPressInteraction(for id: SettingsItemID) {
        favoriteLongPressInteractionLockedID = id
    }

    func unlockFavoriteLongPressInteraction(for id: SettingsItemID) {
        guard favoriteLongPressInteractionLockedID == id else { return }
        favoriteLongPressInteractionLockedID = nil
    }

    fileprivate func registerFavoriteLongPressTarget(
        _ view: UIView,
        for id: SettingsItemID,
        isEnabled: Bool,
        isFavoriteRow: Bool
    ) {
        if isFavoriteRow {
            if let target = favoriteRowTargets[id] {
                target.view = view
                target.isEnabled = isEnabled
            } else {
                favoriteRowTargets[id] = SettingsWeakFavoriteLongPressTarget(view: view, isEnabled: isEnabled)
            }
            return
        }
        if let target = favoriteLongPressTargets[id] {
            target.view = view
            target.isEnabled = isEnabled
        } else {
            favoriteLongPressTargets[id] = SettingsWeakFavoriteLongPressTarget(
                view: view,
                isEnabled: isEnabled
            )
        }
    }

    fileprivate func unregisterFavoriteLongPressTarget(_ view: UIView, for id: SettingsItemID, isFavoriteRow: Bool) {
        if isFavoriteRow {
            guard favoriteRowTargets[id]?.view === view else { return }
            favoriteRowTargets[id] = nil
            return
        }
        guard favoriteLongPressTargets[id]?.view === view else { return }
        favoriteLongPressTargets[id] = nil
    }

    fileprivate func favoriteLongPressTarget(
        at point: CGPoint,
        in coordinateView: UIView
    ) -> (id: SettingsItemID, view: UIView)? {
        guard isAllSettings else { return nil }
        pruneFavoriteLongPressTargets()
        for (id, target) in favoriteLongPressTargets {
            guard target.isEnabled,
                  let view = target.view,
                  view.window != nil else { continue }
            let localPoint = coordinateView.convert(point, to: view)
            guard view.bounds.contains(localPoint) else { continue }
            return (id, view)
        }
        return nil
    }

    /// Only the slider thumb owns the touch; the rest of its row can still
    /// offer favorite actions. Use UISlider's geometry rather than UIKit subviews.
    fileprivate func isFavoriteSliderThumb(at point: CGPoint, in coordinateView: UIView) -> Bool {
#if !os(tvOS)
        var current = coordinateView.hitTest(point, with: nil)
        while let candidate = current {
            if let slider = candidate as? UISlider {
                let track = slider.trackRect(forBounds: slider.bounds)
                let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value)
                return thumb.contains(coordinateView.convert(point, to: slider))
            }
            current = candidate.superview
        }
#endif
        return false
    }

    fileprivate func isExcludedFavoriteControlTouch(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
#if os(tvOS)
            if candidate is UIButton {
                return true
            }
#else
            if candidate is UIButton || candidate is UISwitch {
                return true
            }
#endif
            current = candidate.superview
        }
        return false
    }

    private func pruneFavoriteLongPressTargets() {
        favoriteLongPressTargets = favoriteLongPressTargets.filter { _, target in
            target.view != nil
        }
        favoriteRowTargets = favoriteRowTargets.filter { _, target in
            target.view != nil
        }
    }

    func updateStreamingState(_ streaming: Bool, menuIsOpening: Bool) {
        if menuIsOpening {
            // A new menu presentation starts a fresh game-profile edit
            // session. The previous session was already persisted when the
            // menu was dismissed.
            isGameProfileModified = false
            portraitStreamOffsetChangedInMenu = false
        }
        updateConditionalVisibility(suppressEmerging: menuIsOpening) {
            isStreaming = streaming
#if os(tvOS)
            let remembersFoldState = itemRegistry.rememberFoldState.value
#else
            let remembersFoldState = DataManager().getSettings()?.rememberFoldState ?? false
#endif
            if menuIsOpening, !remembersFoldState {
                settingsSectionFoldIdentifiers.forEach { sectionFoldStates[$0] = settingsSectionDefaultExpanded($0) }
            }
            sanitizeState()
        }
        normalizeHighlight()
        if menuIsOpening {
            prepareNavigationAnchorsForMenuOpeningIfNeeded()
        }
    }

    func refreshTheme() {
        let style = ThemeManager.userInterfaceStyle().rawValue
        guard style != resolvedThemeStyle else { return }
        resolvedThemeStyle = style
        themeRevision &+= 1
    }

    func forceRefreshTheme() {
        resolvedThemeStyle = ThemeManager.userInterfaceStyle().rawValue
        themeRevision &+= 1
    }

    private func refreshResolutionGeometryAfterWindowChange(_ notification: Notification) {
        // All hinge poses and ordinary window geometry changes use the reporting
        // window, including when the settings menu has no attached view.
        guard let window = notification.object as? UIWindow else { return }
        refreshResolutionGeometry(for: window)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let window else { return }
            self?.refreshResolutionGeometry(for: window)
        }
    }

    func refreshResolutionGeometry(for window: UIWindow? = nil) {
        guard !isPersistingSettings else { return }
        refreshDynamicResolutionSizeCache(for: window)
        resolutionGeometryRevision &+= 1

        let streaming = (presentingController as? SettingsViewController)?
            .mainFrameViewController?.isStreaming() ?? isStreaming
        guard !streaming, let window = window ?? resolutionWindow else { return }

        let dataManager = DataManager()
        guard let settings = dataManager.retrieveSettings() else { return }
        if writeFullscreenResolution(to: settings, window: window) {
            dataManager.saveData()
        }
    }

    /// Geometry changes may updates fullscreen dimensions
    private func writeFullscreenResolution(to settings: Settings, window: UIWindow) -> Bool {
        guard settings.resolutionSelected?.intValue == 4 else { return false }
        let externalScreen = settings.externalDisplayMode?.intValue == ExternalDisplayMode.extended.rawValue
            ? PublicUtils.externalScreen : nil
        let screen = externalScreen ?? window.screen
        let bounds = externalScreen?.bounds ?? window.bounds
        let size = nativeResolution(for: bounds.size, on: screen)
        let width = size.width.rounded()
        let height = size.height.rounded()
        guard width > 0, height > 0,
              width <= Double(Int32.max), height <= Double(Int32.max) else { return false }
        let preset = CMVideoDimensions(width: Int32(width), height: Int32(height))
        var submitted = preset
        if settings.framePacingMode?.intValue == FramePacingMode.interpolation.rawValue {
            let interpolation = FrameInterpolator.interpolatableDimensionsBy(
                preset,
                maximumDimension: settings.interpolationMaximumDimension?.intValue ?? 0,
                maximumPixelCount: settings.interpolationMaximumPixelCount?.intValue ?? 0
            )
            submitted = FrameInterpolator.scaledStreamDimensions(
                presetDimensions: preset,
                interpolationDimensions: interpolation,
                scale: settings.streamDimensionScale?.floatValue ?? 1
            )
        }
        guard submitted.width > 0, submitted.height > 0,
              settings.width?.intValue != Int(submitted.width)
                || settings.height?.intValue != Int(submitted.height) else { return false }
        settings.width = NSNumber(value: submitted.width)
        settings.height = NSNumber(value: submitted.height)
        return true
    }

    /// Menu persistence commits the user's selection and its associated video settings.
    @discardableResult
    private func writeVideoResolution(
        to settings: Settings,
        resolution: SettingsVideoResolution
    ) -> Bool {
        let preset = resolution.presetDimensions
        guard preset.width > 0, preset.height > 0 else { return false }
        let submitted = resolution.streamDimensions
        guard submitted.width > 0, submitted.height > 0 else { return false }
        let selected = resolution.selection
        let scale = resolution.streamDimensionScale
        let interpolation = resolution.interpolation
        let changed = settings.width?.intValue != Int(submitted.width)
            || settings.height?.intValue != Int(submitted.height)
            || settings.resolutionSelected?.intValue != selected
            || settings.interpolationMaximumDimension?.intValue != interpolation.maximumDimension
            || settings.interpolationMaximumPixelCount?.intValue != interpolation.maximumPixelCount
            || settings.streamDimensionScale?.doubleValue != scale
            || settings.framePacingMode?.intValue != resolution.framePacingMode
        settings.width = NSNumber(value: submitted.width)
        settings.height = NSNumber(value: submitted.height)
        settings.resolutionSelected = NSNumber(value: selected)
        settings.interpolationMaximumDimension = NSNumber(value: interpolation.maximumDimension)
        settings.interpolationMaximumPixelCount = NSNumber(value: interpolation.maximumPixelCount)
        settings.streamDimensionScale = NSNumber(value: scale)
        settings.framePacingMode = NSNumber(value: resolution.framePacingMode)
        if selected == 5 {
            UserDefaults.standard.set([
                "width": Int(preset.width), "height": Int(preset.height),
                "submittedWidth": Int(submitted.width), "submittedHeight": Int(submitted.height)
            ], forKey: Self.customResolutionBasisKey)
        }
        return changed
    }
    
    func refreshSectionHitTesting() {
        guard enablesSectionHitTestCulling,
              let scrollView = navigationScrollView else { return }
        DispatchQueue.main.async { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            self.updateSectionHitTesting(for: scrollView, refresh: true)
        }
    }

    func refreshSectionHitTestingAfterGeometryChange() {
        guard enablesSectionHitTestCulling,
              let scrollView = navigationScrollView else { return }
        refreshSectionHitTesting()
        /*
        DispatchQueue.main.async { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            self.updateSectionHitTesting(for: scrollView, refresh: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self, weak scrollView] in
            guard let self, let scrollView else { return }
            self.updateSectionHitTesting(for: scrollView, refresh: true)
        } */
    }

#if os(tvOS)
    func updateContentInsets(
        safeAreaInsets: UIEdgeInsets,
        viewBounds: CGRect,
        safeAreaLayoutFrame: CGRect
    ) {
        let leading: CGFloat = 10
        let trailing: CGFloat = 0
        let width: CGFloat = max(0, viewBounds.width - 20)

        guard abs(contentLeadingInset - leading) > 0.5 ||
                abs(contentTrailingInset - trailing) > 0.5 ||
                abs(contentWidth - width) > 0.5 else { return }
        contentLeadingInset = leading
        contentTrailingInset = trailing
        contentWidth = width
        restoreInitialSettingsMenuOffsetIfNeeded()
    }
#else
    func updateContentInsets(
        safeAreaInsets: UIEdgeInsets,
        interfaceOrientation: UIInterfaceOrientation,
        viewBounds: CGRect,
        safeAreaLayoutFrame: CGRect
    ) {
        let leading: CGFloat
        let trailing: CGFloat
        let width: CGFloat
        if UIDevice.current.userInterfaceIdiom == .phone, interfaceOrientation == .landscapeRight {
            // Match SettingsViewController.updateParentStackHorizontalConstraints:
            // parentStack.leading = view.safeAreaLayoutGuide.leading
            // parentStack.width = view.safeAreaLayoutGuide.width - 10
            leading = safeAreaLayoutFrame.minX
            trailing = 0
            width = max(0, safeAreaLayoutFrame.width - 10)
        } else {
            leading = 10
            trailing = 0
            width = max(0, viewBounds.width - 20)
        }

        guard abs(contentLeadingInset - leading) > 0.5 ||
                abs(contentTrailingInset - trailing) > 0.5 ||
                abs(contentWidth - width) > 0.5 else { return }
        contentLeadingInset = leading
        contentTrailingInset = trailing
        contentWidth = width
        restoreInitialSettingsMenuOffsetIfNeeded()
    }
#endif

    func reloadFromPersistence() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.reloadFromPersistence() }
            return
        }
        refreshTheme()
        reloadGameProfileSettings()
    }

    /// SwiftUI counterpart of `reloadGameProfileConfigs`. Only items already
    /// present in the SwiftUI catalog are synchronized here. Assigning the
    /// item models directly refreshes declarative visibility without going
    /// through user actions or marking the profile dirty.
    private func reloadGameProfileSettings() {
        let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
        let storedTouchMode = Int(profile.touchMode)
        let displayedTouchMode = storedTouchMode == TouchMode.nativeOnly.rawValue
            ? TouchMode.native.rawValue
            : storedTouchMode

        // MARK: Touch Control

        itemRegistry.touchMode.value = displayedTouchMode
        itemRegistry.pointerVelocityDivider.value = min(
            100,
            max(0, Double(profile.pointerVelocityModeDivider) * 100)
        )
        itemRegistry.pointerVelocityFactor.value = min(
            300,
            max(0, settingsVelocitySliderPosition(for: profile.touchPointerVelocityFactor))
        )

        // MARK: Controller

        itemRegistry.leftStickMinOffset.value = min(16383, max(0, Double(profile.physicalLeftStickMinOffset)))
        itemRegistry.rightStickMinOffset.value = min(16383, max(0, Double(profile.physicalRightStickMinOffset)))

        // MARK: Motion Control

        itemRegistry.controllerGyroSwitchButton.value = Int(profile.controllerGyroSwitchMode)
        itemRegistry.reverseHoldButton.value = profile.reverseGyroHoldButton
        itemRegistry.gyroSource.value = profile.useBuiltinGyro
            ? SettingsGyroSource.builtIn.rawValue
            : SettingsGyroSource.controller.rawValue
        itemRegistry.swapYawAndRoll.value = profile.swapYawAndRoll
        itemRegistry.mapGyroTo.value = profile.mapGyroTo.rawValue
        itemRegistry.yawPitchToRightStick.value = profile.yawPitchToRightStick
        itemRegistry.rollToLeftStick.value = profile.rollToLeftStick
        itemRegistry.yawSensitivity.value = min(300, max(0, settingsVelocitySliderPosition(for: profile.gyroSensitivityYaw)))
        itemRegistry.pitchSensitivity.value = min(300, max(0, settingsVelocitySliderPosition(for: profile.gyroSensitivityPitch)))
        itemRegistry.rollSensitivity.value = min(300, max(0, settingsVelocitySliderPosition(for: profile.gyroSensitivityRoll)))
        itemRegistry.gyroToStickMinOffset.value = min(16383, max(0, profile.gyroToStickMinOffset))
        itemRegistry.synthPhysicalInput.value = profile.synthesizePhysicalStick

        // MARK: Drawing Toolkit

        itemRegistry.pressureCurve.value = profile.pressureCurveEnabled
        itemRegistry.doubleTapShortcut.value = profile.doubleTapShorcutEnabled
        itemRegistry.squeezeShortcut.value = profile.squeezeShorcutEnabled
        itemRegistry.pencilMode.value = profile.pencilAndHoverMode.rawValue
        itemRegistry.pencilPausesNativeTouch.value = profile.pencilPausesNativeTouch
        itemRegistry.disablePencilSlideGesture.value = profile.disablePencilSlideGestures
        isGameProfileModified = false
        refreshConditionalVisibility()
    }

    /// Persists the complete settings session. The legacy ObjC selector below
    /// remains only as an integration bridge; persistence itself is not
    /// section-specific.
    func persistSettings() {
        let resolution = resolveVideoResolution()
        isPersistingSettings = true
        defer { isPersistingSettings = false }

        let dataManager = DataManager()

        persistGameProfileSettingsIfNeeded()
        if isStreaming && portraitStreamOffsetChangedInMenu {
            let profileManager = OSCProfilesManager.sharedManager(CGRect.zero)
            let profile = profileManager.getSelectedProfile()
            if profile.normalizedStreamViewOffset != .zero || profile.streamViewScale != 1 {
                profile.normalizedStreamViewOffset = .zero
                profile.streamViewScale = 1
                profileManager.replaceSelectedProfile(with: profile, overwriteDefault: true)
            }
            portraitStreamOffsetChangedInMenu = false
        }
        guard let settings = dataManager.retrieveSettings() else { return }
        let interpolationConfiguration = resolution.interpolation
        let backgroundSessionTimerValue = itemRegistry.backgroundSessionTimer.value >= 61
            ? Int(INT16_MAX)
            : Int(itemRegistry.backgroundSessionTimer.value)
        let settingsMenuOffset = itemRegistry.rememberFoldState.value
            ? (navigationScrollView?.contentOffset.y ?? 0)
            : 0

        // MARK: Video

        if !isStreaming {
            writeVideoResolution(to: settings, resolution: resolution)
        }
        
        settings.framerate = NSNumber(value: itemRegistry.frameRate.value)
        settings.bitrate = NSNumber(value: Int(itemRegistry.bitrate.value.rounded()))
        settings.preferredCodec = Int32(itemRegistry.codec.value)
        settings.enableHdr = itemRegistry.hdr.value
        commitRowsToSelectedStreamProfile(resolution: resolution)
        settings.enableYUV444 = itemRegistry.yuv444.value
        settings.framePacingMode = NSNumber(value: resolution.framePacingMode)
        settings.interpolationMaximumDimension = NSNumber(value: interpolationConfiguration.maximumDimension)
        settings.interpolationMaximumPixelCount = NSNumber(value: interpolationConfiguration.maximumPixelCount)
        settings.streamDimensionScale = NSNumber(value: resolution.streamDimensionScale)
        settings.frameQueueSize = NSNumber(value: Int(itemRegistry.frameQueueSize.value))
        settings.asyncFrameDequeue = itemRegistry.asyncFrameDequeue.value
        settings.enablePIP = itemRegistry.pictureInPicture.value

        // MARK: Touch Control

        settings.touchMode = NSNumber(value: itemRegistry.touchMode.value)
        settings.mousePointerVelocityFactor = NSNumber(value: settingsVelocityFactor(for: itemRegistry.mousePointerVelocity.value))
        settings.zoomViewportPointerVelocityFactor = NSNumber(value: settingsVelocityFactor(for: itemRegistry.zoomViewportPointerVelocity.value))
        settings.pointerVelocityModeDivider = NSNumber(value: itemRegistry.pointerVelocityDivider.value / 100)
        settings.touchPointerVelocityFactor = NSNumber(value: settingsVelocityFactor(for: itemRegistry.pointerVelocityFactor.value))
        settings.delayLeftClick = itemRegistry.delayLeftClick.value
        settings.passthroughGestures = itemRegistry.passthroughGestures.value
        settings.trackpadGestureMode = NSNumber(value: itemRegistry.trackpadGestures.value)
        settings.ctrlDownForPinch = itemRegistry.ctrlDownForPinch.value
        settings.scrollSensitivity = NSNumber(value: itemRegistry.scrollSensitivity.value)
        settings.pinchSensitivity = NSNumber(value: itemRegistry.pinchSensitivity.value)
        settings.onscreenControls = NSNumber(value: itemRegistry.onScreenWidget.value)
        settings.buttonVisualFeedback = itemRegistry.buttonVisualFeedback.value
        settings.touchPointTracking = itemRegistry.trackTouchPoint.value
        UserDefaults.standard.set(itemRegistry.cursorInertia.value, forKey: CursorInertiaDefaultsKey)
        UserDefaults.standard.set(itemRegistry.cursorInertiaDeceleration.value.rounded(), forKey: CursorInertiaDecelerationDefaultsKey)
        settings.floatingKeyboardButton = itemRegistry.floatingKeyboardButton.value
        UserDefaults.standard.set(itemRegistry.portraitStreamOffset.value.rounded(), forKey: PortraitStreamOffsetDefaultsKey)

        // MARK: Controller

        settings.enableControllerNavigation = itemRegistry.controllerNavigation.value
        settings.streamingRadialMenuDelay = NSNumber(value: itemRegistry.streamingRadialMenuDelay.value)
        settings.controllerMousePointerVelocity = NSNumber(value: itemRegistry.controllerMouseVelocity.value)
        settings.controllerMouseExpo = NSNumber(value: itemRegistry.controllerMouseExpo.value)
        settings.swapABXYButtons = itemRegistry.swapABXY.value
        settings.hapticEngine = NSNumber(value: itemRegistry.hapticEngine.value)
        settings.emulatedControllerType = NSNumber(value: itemRegistry.emulatedControllerType.value)
        settings.gyroMode = NSNumber(value: itemRegistry.gyroMode.value)
        settings.gyroSensitivity = NSNumber(value: itemRegistry.gyroSensitivity.value / 100)

        // MARK: Motion Control

        // Motion Control currently stores its game-profile-owned values in
        // persistGameProfileSettingsIfNeeded().

        // MARK: Drawing Toolkit

        settings.pencilTickMode = NSNumber(value: itemRegistry.pencilTick.value)
        settings.pencilTickIntervalUs = NSNumber(value: itemRegistry.pencilTickInterval.value)

        // MARK: Gestures

        settings.keyboardToggleFingers = NSNumber(value: itemRegistry.softKeyboardGesture.value)
        settings.slideToSettingsScreenEdge = NSNumber(value: itemRegistry.slideToSettingsScreenEdge.value)
        settings.slideToSettingsDistance = NSNumber(value: itemRegistry.slideToSettingsDistance.value)
        settings.edgeSlidingSensitivity = NSNumber(value: itemRegistry.edgeSlidingSensitivity.value)

        // MARK: Peripherals

        settings.externalDisplayMode = NSNumber(value: itemRegistry.externalDisplayMode.value)
        settings.localMousePointerMode = NSNumber(value: itemRegistry.localMousePointerMode.value)
        settings.reverseMouseWheelDirection = itemRegistry.reverseMouseWheelDirection.value == 1
        settings.btMouseSupport = itemRegistry.citrixX1Mouse.value
        settings.globeAsEscape = itemRegistry.globeAsEscape.value
        UserDefaults.standard.set(itemRegistry.swapCommandControl.value, forKey: SwapCommandControlDefaultsKey)
        UserDefaults.standard.set(itemRegistry.trackpadPinchZoomsStream.value, forKey: TrackpadPinchZoomsStreamDefaultsKey)

        // MARK: Audio

        settings.playAudioOnPC = itemRegistry.audioOnPC.value
        settings.localVolume = NSNumber(value: itemRegistry.localVolume.value / 100)
        settings.duckOtherApps = itemRegistry.duckOtherApps.value
        settings.muteInBackground = itemRegistry.muteInBackground.value
        settings.audioConfig = NSNumber(value: settingsSanitizedAudioConfig(itemRegistry.audioConfig.value))
        settings.audioBufferLimitMs = NSNumber(value: Int(min(200, max(20, itemRegistry.audioBufferLimit.value.rounded()))))

        // MARK: Others

        settings.statsOverlayLevel = NSNumber(value: itemRegistry.statsOverlay.value)
        settings.statsOverlayEnabled = itemRegistry.statsOverlay.value != StatsOverlayLevel.off.rawValue
        settings.unlockDisplayOrientation = itemRegistry.unlockDisplayOrientation.value == 1
        settings.backgroundSessionTimer = NSNumber(value: backgroundSessionTimerValue)
        settings.appTheme = NSNumber(value: itemRegistry.appTheme.value)
        settings.optimizeGames = itemRegistry.optimizeGames.value
        settings.multiController = itemRegistry.multiController.value
        settings.showKeyboardToolbar = itemRegistry.softKeyboardToolbar.value
        settings.softKeyboardHeight = Float(itemRegistry.softKeyboardHeight.value)
        settings.rememberFoldState = itemRegistry.rememberFoldState.value
        settings.settingsMenuOffset = NSNumber(value: Double(settingsMenuOffset))

        // MARK: Experimental

        settings.relativeTouchSlideThreshold = NSNumber(value: itemRegistry.relativeTouchSlideThreshold.value)
        settings.singleTapSensitivity = NSNumber(value: itemRegistry.singleTapSensitivity.value)
        settings.leftClickDelayMs = NSNumber(value: itemRegistry.leftClickDelay.value)
        settings.renderingBackend = NSNumber(value: itemRegistry.renderingBackend.value)
        settings.fullColorRange = itemRegistry.fullColorRange.value
        settings.enableGraphs = itemRegistry.enableGraphs.value
        settings.sendDummyEvent = itemRegistry.sendDummyEvent.value

        dataManager.saveData()

        if itemRegistry.bitrate.value >= 50_000 {
            GenericUtils.handleFirstSettingHighBitrate(in: presentingController) {
            }
        }
    }

    fileprivate func markGameProfileItemChanged(_ item: SettingsItemDescriptor) {
        if item.isGameProfileSetting { isGameProfileModified = true }
    }

    private var settingsExpandedInStreamView: Bool {
        guard let settingsController = presentingController as? SettingsViewController else {
            return false
        }
        return settingsController.mainFrameViewController?.settingsExpandedInStreamView == true
    }

    fileprivate func localVolumeChanged() {
        guard settingsExpandedInStreamView else { return }
        Connection.setVolume(Float(itemRegistry.localVolume.value / 100))
    }

    fileprivate func muteInBackgroundChanged() {
        Connection.muteInBackground = itemRegistry.muteInBackground.value
    }
    
    fileprivate func appThemeChanged() {
        ThemeManager.setUserInterfaceStyle(UIUserInterfaceStyle(rawValue: itemRegistry.appTheme.value) ?? .unspecified)
        let dataManager = DataManager()
        let currentSettings = dataManager.retrieveSettings()
        currentSettings?.appTheme = NSNumber(value: itemRegistry.appTheme.value);
        dataManager.saveData()
    }

    fileprivate func rememberFoldStateChanged() {
        MenuSectionView.overridePersistedFoldState = !itemRegistry.rememberFoldState.value
        let dataManager = DataManager()
        let currentSettings = dataManager.retrieveSettings()
        currentSettings?.rememberFoldState = itemRegistry.rememberFoldState.value
        dataManager.saveData()
    }

    /// Persists only the Game Profile-owned item models. This is shared by
    /// normal menu closing and the pre-Profile-Selector save path.
    func persistGameProfileSettingsIfNeeded() {
        guard isGameProfileModified else { return }
        saveModifiedGameProfileItems()
        isGameProfileModified = false
    }

    private func saveModifiedGameProfileItems() {
        let profileManager = OSCProfilesManager.sharedManager(CGRect.zero)
        let profile = profileManager.getSelectedProfile()

        // MARK: Touch Control

        profile.touchMode = Int32(itemRegistry.touchMode.value)
        profile.pointerVelocityModeDivider = CGFloat(itemRegistry.pointerVelocityDivider.value / 100)
        profile.touchPointerVelocityFactor = settingsVelocityFactor(
            for: itemRegistry.pointerVelocityFactor.value
        )

        // MARK: Controller

        profile.physicalLeftStickMinOffset = itemRegistry.leftStickMinOffset.value.rounded()
        profile.physicalRightStickMinOffset = itemRegistry.rightStickMinOffset.value.rounded()

        // MARK: Motion Control

        profile.controllerGyroSwitchMode = Int32(itemRegistry.controllerGyroSwitchButton.value)
        profile.reverseGyroHoldButton = itemRegistry.reverseHoldButton.value
        profile.useBuiltinGyro = itemRegistry.gyroSource.value == SettingsGyroSource.builtIn.rawValue
        profile.swapYawAndRoll = itemRegistry.swapYawAndRoll.value
        profile.mapGyroTo = MapGyroTo(rawValue: itemRegistry.mapGyroTo.value) ?? .mapGyroToMouse
        profile.yawPitchToRightStick = itemRegistry.yawPitchToRightStick.value
        profile.rollToLeftStick = itemRegistry.rollToLeftStick.value
        profile.gyroSensitivityYaw = settingsVelocityFactor(for: itemRegistry.yawSensitivity.value)
        profile.gyroSensitivityPitch = settingsVelocityFactor(for: itemRegistry.pitchSensitivity.value)
        profile.gyroSensitivityRoll = settingsVelocityFactor(for: itemRegistry.rollSensitivity.value)
        profile.gyroToStickMinOffset = itemRegistry.gyroToStickMinOffset.value.rounded()
        profile.synthesizePhysicalStick = itemRegistry.synthPhysicalInput.value

        // MARK: Drawing Toolkit

        profile.pressureCurveEnabled = itemRegistry.pressureCurve.value
        profile.doubleTapShorcutEnabled = itemRegistry.doubleTapShortcut.value
        profile.squeezeShorcutEnabled = itemRegistry.squeezeShortcut.value
        profile.pencilAndHoverMode = PencilAndHoverMode(rawValue: itemRegistry.pencilMode.value) ?? .pencilOnly
        profile.pencilPausesNativeTouch = itemRegistry.pencilPausesNativeTouch.value
        profile.disablePencilSlideGestures = itemRegistry.disablePencilSlideGesture.value
        profileManager.replaceSelectedProfile(with: profile, overwriteDefault: true)
    }

    fileprivate func controllerNavigationValueChanged() {
        guard itemRegistry.controllerNavigation.value else {
            controllerNavigationSetupCoordinator?.cancel()
            controllerNavigationSetupCoordinator = nil
            return
        }
        itemRegistry.swapABXY.value = false
        let coordinator = ControllerNavigationSetupCoordinator(
            presenter: presentingController,
            completion: { [weak self] completed in
                guard let self else { return }
                if !completed {
                    self.itemRegistry.controllerNavigation.value = false
                }
                self.controllerNavigationSetupCoordinator = nil
            }
        )
        controllerNavigationSetupCoordinator = coordinator
        coordinator.start()
    }

    fileprivate func previewPhysicalStickMinimumOffset(left: Bool) {
        let leftOffset = left ? Int16(itemRegistry.leftStickMinOffset.value.rounded()) : 0
        let rightOffset = left ? 0 : Int16(itemRegistry.rightStickMinOffset.value.rounded())
        LiSendControllerEvent(0, 0, 0, leftOffset, 0, rightOffset, 0)
        ControllerUtil.gamepadArrivalReported = true
    }

    fileprivate func previewGyroToStickMinimumOffset() {
        let offset = Int16(itemRegistry.gyroToStickMinOffset.value.rounded())
        LiSendControllerEvent(
            0, 0, 0,
            itemRegistry.rollToLeftStick.value ? offset : 0,
            0,
            itemRegistry.yawPitchToRightStick.value ? offset : 0,
            0
        )
        ControllerUtil.gamepadArrivalReported = true
    }

    fileprivate var controllerGyroSwitchStatusText: String {
        let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
        let nullButton = ControllerElement.null.rawValue
        let hasHold = profile.controllerGyroSwitchHold != nullButton
        let hasToggle = profile.controllerGyroSwitchToggle != nullButton
        if hasHold && hasToggle {
            return profile.controllerGyroSwitchHold == profile.controllerGyroSwitchToggle
                ? " duplicated ! ".localized
                : " both set ".localized
        }
        return ""
    }

    fileprivate func controllerGyroSwitchModeChanged() {
        let rawMode = itemRegistry.controllerGyroSwitchButton.value
        guard let mode = ControllerGyroSwitchMode(rawValue: rawMode), mode != .disabled else { return }
        presentGyroSwitchCapture(for: mode)
    }

    private func presentGyroSwitchCapture(for mode: ControllerGyroSwitchMode) {
        guard let presenter = presentingController else { return }
        guard let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil }) else {
            let persistedMode = Int(OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile().controllerGyroSwitchMode)
            AlertControllerUtil.showAlert(
                in: presenter,
                title: "",
                message: "Waiting for controller...".localized,
                withCancel: true,
                buttonTitle: "Continue".localized,
                countdown: 3,
                action: {},
                completion: { [weak self] in
                    guard let self else { return }
                    if AlertControllerUtil.actionCancelled {
                        self.itemRegistry.controllerGyroSwitchButton.value = persistedMode
                    } else {
                        AlertControllerUtil.alertController.dismiss(animated: false) {
                            self.presentGyroSwitchCapture(for: mode)
                        }
                    }
                }
            )
            return
        }

        let isToggle = mode == .pressToToggle
        let captureMessage = (isToggle
            ? "Press a button for switching gyro on & off with a press.\nYou can have 2 buttons for both press-toggle & hold-down switch."
            : "Press a button for keeping gyro active by holding down.\nYou can have 2 buttons for both press-toggle & hold-down switch.").localized
        let disableButtonTitle = (isToggle
            ? "Disable press-toggle button"
            : "Disable hold-down button").localized
        var switchButtonCaptured = false
        AlertControllerUtil.showAlert(
            in: presenter,
            title: "Gyro button on controller".localized,
            message: captureMessage,
            withCancel: false,
            buttonTitle: disableButtonTitle,
            countdown: 0,
            action: { [weak self, weak controller] in
                guard let self, let controller else { return }
                let confirmAction = AlertControllerUtil.alertController.actions.first
                self.capturedGyroSwitchController = controller
                ControllerUtil.stopListeningPrimaryController(stopListenToRadialMenuButton: true)
                ControllerUtil.listen(controller: controller, swapABXY: false) { [weak self] elementDict, gamepad, _ in
                    var capturedRawValue: Int32?
                    for case let key as NSNumber in elementDict.allKeys {
                        guard let button = elementDict[key] as? GCControllerButtonInput, button.isPressed else { continue }
                        capturedRawValue = key.int32Value
                        break
                    }
                    guard let capturedRawValue else { return }
                    DispatchQueue.main.async {
                        guard let self, !switchButtonCaptured else { return }
                        let currentNavControls = ControllerNavigator.uiNavigationDelegate?.getNavigationElements().map { $0.control }
                        let disableTapped = currentNavControls?.contains(ControllerElement(rawValue: capturedRawValue) ?? .null) == true
                        switchButtonCaptured = !disableTapped
                        self.capturedGyroSwitchController = controller
                        gamepad.valueChangedHandler = nil
                        let manager = OSCProfilesManager.sharedManager(CGRect.zero)
                        let profile = manager.getSelectedProfile()
                        if isToggle {
                            profile.controllerGyroSwitchToggle = capturedRawValue
                        } else {
                            profile.controllerGyroSwitchHold = capturedRawValue
                        }
                        manager.replaceSelectedProfile(with: profile, overwriteDefault: true)
                        AlertControllerUtil.alertController.message = "Finished".localized
                        AlertControllerUtil.alertController.actions.forEach { $0.isEnabled = false }
                        confirmAction?.setValue("OK".localized, forKey: "title")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            AlertControllerUtil.alertController.dismiss(animated: false) {
                                AlertControllerUtil.completion?()
                            }
                        }
                    }
                }
            },
            completion: { [weak self] in
                guard let self else { return }
                let manager = OSCProfilesManager.sharedManager(CGRect.zero)
                let profile = manager.getSelectedProfile()
                if !switchButtonCaptured {
                    if isToggle {
                        profile.controllerGyroSwitchToggle = ControllerElement.null.rawValue
                    } else {
                        profile.controllerGyroSwitchHold = ControllerElement.null.rawValue
                    }
                    manager.replaceSelectedProfile(with: profile, overwriteDefault: true)
                }
                self.normalizeControllerGyroSwitchMode(using: profile)
            }
        )
    }

    private func stopGyroSwitchCapture() {
        capturedGyroSwitchController?.extendedGamepad?.valueChangedHandler = nil
        capturedGyroSwitchController = nil
        ControllerNavigator.restartListening()
    }

    private func normalizeControllerGyroSwitchMode(using profile: OSCProfile) {
        stopGyroSwitchCapture()
        let nullButton = ControllerElement.null.rawValue
        let hasHold = profile.controllerGyroSwitchHold != nullButton
        let hasToggle = profile.controllerGyroSwitchToggle != nullButton
        if hasHold && hasToggle && profile.controllerGyroSwitchHold == profile.controllerGyroSwitchToggle {
            itemRegistry.controllerGyroSwitchButton.value = ControllerGyroSwitchMode.disabled.rawValue
        } else if hasToggle && !hasHold {
            itemRegistry.controllerGyroSwitchButton.value = ControllerGyroSwitchMode.pressToToggle.rawValue
        } else if hasHold && !hasToggle {
            itemRegistry.controllerGyroSwitchButton.value = ControllerGyroSwitchMode.holdDown.rawValue
        } else if !hasHold && !hasToggle {
            itemRegistry.controllerGyroSwitchButton.value = ControllerGyroSwitchMode.disabled.rawValue
        }
        objectWillChange.send()
    }

    fileprivate func mapGyroToChanged() {
        guard itemRegistry.mapGyroTo.value == MapGyroTo.driftCorrection.rawValue,
              let presenter = presentingController else { return }
        
        let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
        guard let mapGyroToPicker = pickerSelectionModel(for: .mapGyroTo) else {
            assertionFailure("Map Gyro to picker model is missing")
            return
        }
        let previousIndex = mapGyroToPicker.previousSelectedIndex
        guard let maximumSelectableIndex = mapGyroToPicker.maximumSelectableIndex,
              previousIndex >= 0,
              previousIndex <= maximumSelectableIndex else {
            // Drift Correction is entered through this picker, whose UIKit
            // bridge records the old segment before publishing the new one.
            // Do not fall back to persisted profile data as a second rollback
            // source when the item has never been presented.
            assertionFailure("Map Gyro to is missing its previous selected index")
            return
        }

        func restorePreviousMapGyroSelection() {
            guard mapGyroToPicker.setSelectedIndex(previousIndex) else {
                assertionFailure("Map Gyro to failed to restore previous selected index")
                return
            }
        }
        
        AlertControllerUtil.showAlert(
            in: presenter,
            title: "Drift Correction".localized,
            message: "Place the device flat on a surface and keep it still, then tap ‘Start’.".localized,
            withCancel: true,
            buttonTitle: "Start".localized,
            countdown: 0,
            completion: {
                if AlertControllerUtil.actionCancelled {
                    restorePreviousMapGyroSelection()
                }
                else {
                    let calibrationProfile = (profile.mutableCopy() as? OSCProfile) ?? profile
                    calibrationProfile.useBuiltinGyro = self.itemRegistry.gyroSource.value == SettingsGyroSource.builtIn.rawValue
                    let motionHandler = MotionHandler.shared(profile: calibrationProfile)
                    if motionHandler.motionReferenceView?.window == nil {
                        motionHandler.motionReferenceView = presenter.view
                    }
                    motionHandler.calibrateGyroBias(duration: 5) {
                        let dataManager = DataManager()
                        guard let settings = dataManager.retrieveSettings() else { return }
                        let useBuiltin = self.itemRegistry.gyroSource.value == SettingsGyroSource.builtIn.rawValue
                        let prefix = useBuiltin ? "gyroBias" : "controllerGyroBias"
                        settings.setValue(NSNumber(value: useBuiltin ? motionHandler.gyroBiasX : motionHandler.controllerGyroBiasX), forKey: "\(prefix)X")
                        settings.setValue(NSNumber(value: useBuiltin ? motionHandler.gyroBiasY : motionHandler.controllerGyroBiasY), forKey: "\(prefix)Y")
                        settings.setValue(NSNumber(value: useBuiltin ? motionHandler.gyroBiasZ : motionHandler.controllerGyroBiasZ), forKey: "\(prefix)Z")
                        dataManager.saveData()
                    }
                    AlertControllerUtil.alertController.dismiss(animated: true, completion: {
                        AlertControllerUtil.showAlert(in: presenter,
                                                      title: "Drift Correction".localized,
                                                      message: "Calibrating...".localized,
                                                      withCancel: false,
                                                      buttonTitle: "Finished!".localized,
                                                      countdown: 6,
                                                      completion: {
                            restorePreviousMapGyroSelection()
                        })
                    })
                }
            })
    }

    fileprivate func pencilTickChanged() {
        guard itemRegistry.pencilTick.value == PencilTickMode.manualTick.rawValue else { return }
        requirePencilPro(rollback: { [weak self] in
            self?.itemRegistry.pencilTick.value = PencilTickMode.disabled.rawValue
        })
    }

    fileprivate func pencilTipOffsetChanged() {
#if os(tvOS)
        itemRegistry.pencilTipOffset.value = false
        return
#else
        guard itemRegistry.pencilTipOffset.value,
              let presenter = presentingController else { return }
        let calibrationController = PencilTipOffsetCalibrationViewController()
        calibrationController.modalPresentationStyle = .overFullScreen
        presenter.definesPresentationContext = true
        presenter.present(calibrationController, animated: true)
#endif
    }

    fileprivate func pressureCurveChanged() {
#if os(tvOS)
        itemRegistry.pressureCurve.value = false
        return
#else
        guard itemRegistry.pressureCurve.value,
              let presenter = presentingController else { return }
        let curveController = PressureCurveViewController()
        curveController.modalPresentationStyle = .overFullScreen
        presenter.definesPresentationContext = true
        presenter.present(curveController, animated: true)
#endif
    }

    fileprivate func doubleTapShortcutChanged() {
#if os(tvOS)
        itemRegistry.doubleTapShortcut.value = false
        return
#else
        guard itemRegistry.doubleTapShortcut.value else { return }
        requirePencilPro(rollback: { [weak self] in
            self?.itemRegistry.doubleTapShortcut.value = false
        }, onValid: { [weak self] in
            guard let presenter = self?.presentingController else { return }
            PencilHandler.enterDoubleTapShortcuts(in: presenter)
        })
#endif
    }

    fileprivate func squeezeShortcutChanged() {
#if os(tvOS)
        itemRegistry.squeezeShortcut.value = false
        return
#else
        guard itemRegistry.squeezeShortcut.value else { return }
        requirePencilPro(rollback: { [weak self] in
            self?.itemRegistry.squeezeShortcut.value = false
        }, onValid: { [weak self] in
            guard let presenter = self?.presentingController else { return }
            PencilHandler.enterSqueezeShortcuts(in: presenter)
        })
#endif
    }

    fileprivate func pencilProToggleChanged(_ itemID: SettingsItemID) {
        let isOn: Bool
        let rollback: () -> Void
        switch itemID {
        case .pencilPausesNativeTouch:
            isOn = itemRegistry.pencilPausesNativeTouch.value
            rollback = { [weak self] in self?.itemRegistry.pencilPausesNativeTouch.value = false }
        case .disablePencilSlideGesture:
            isOn = itemRegistry.disablePencilSlideGesture.value
            rollback = { [weak self] in self?.itemRegistry.disablePencilSlideGesture.value = false }
        default:
            return
        }
        guard isOn else { return }
        requirePencilPro(rollback: rollback)
    }

    private func resetPencilProItemsAfterInterruptedPurchase() {
        itemRegistry.pencilTick.value = PencilTickMode.disabled.rawValue
        itemRegistry.pressureCurve.value = false
        itemRegistry.doubleTapShortcut.value = false
        itemRegistry.squeezeShortcut.value = false
        itemRegistry.pencilPausesNativeTouch.value = false
        itemRegistry.disablePencilSlideGesture.value = false
        itemRegistry.pencilTipOffset.value = false
    }

    /// Mirrors the UIKit Pencil Pro gate. StoreKit 2 does not exist before
    /// iOS 15, so that path rolls the just-changed model back immediately and
    /// presents the same low-OS explanation instead of waiting for a purchase
    /// notification that cannot succeed.
    private func requirePencilPro(
        rollback: @escaping () -> Void,
        onValid: @escaping () -> Void = {}
    ) {
        guard let presenter = presentingController else {
            rollback()
            return
        }
        guard #available(iOS 15.0, *) else {
            rollback()
            AlertControllerUtil.showAlert(
                in: presenter,
                title: "",
                message: "PencilProPackLowOSVersionTip".localized,
                withCancel: false,
                buttonTitle: "OK".localized,
                countdown: 0
            )
            return
        }
        IAPManager.checkPurchaseInfo(.PencilProPack) { info in
            if info.valid {
                onValid()
            } else {
                IAPManager.inAppPurchaseAction(viewController: presenter, product: .PencilProPack)
            }
        }
    }

    @objc func applyClosingRuntimeEffects() {
        let unlockDisplayOrientation = itemRegistry.unlockDisplayOrientation.value == 1
        if loadedUnlockDisplayOrientation != unlockDisplayOrientation,
           let settingsController = presentingController as? SettingsViewController {
            settingsController.mainFrameViewController?.setNeedsUpdateAllowedOrientation()
            loadedUnlockDisplayOrientation = unlockDisplayOrientation
        }
        
        if ControllerNavigator.radialMenuView?.superview != nil {
            ControllerNavigator.updateRadialMenu()
        }

        if itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue {
            VideoDecoderRenderer.startOrRestartFrameInterpolation()
        } else {
            VideoDecoderRenderer.stopFrameInterpolation()
        }
    }

    private func sanitizeState() {
        if itemRegistry.codec.value == VideoCodec.h264.rawValue || !Utils.hdrSupported() { itemRegistry.hdr.value = false }
        if itemRegistry.codec.value == VideoCodec.av1.rawValue {
            itemRegistry.yuv444.value = false
            itemRegistry.fullColorRange.value = false
        }
        if usesMetal {
            itemRegistry.framePacing.value = FramePacingMode.queue.rawValue
            itemRegistry.pictureInPicture.value = false
        }
        if !pipEnabled { itemRegistry.pictureInPicture.value = false }
        if itemRegistry.framePacing.value == FramePacingMode.interpolation.rawValue {
            lowerFrameRateToMaximumIfNeeded()
        }
    }

    private var conditionallyVisibleSettingIDs: Set<String> {
        Set(allItemDescriptors.compactMap { item in
            isVisible(item) ? item.id.rawValue : nil
        })
    }

    fileprivate func isVisible(_ item: SettingsItemDescriptor) -> Bool {
        item.isAvailable && item.isVisible(self) && hostModeShows(item.id)
    }

    /// The VNC/RDP protocol the sidebar shows settings for, or nil for the
    /// Sunshine settings (always while streaming, and on tvOS).
    private var remoteDesktopSettingsProtocol: HostProtocol? {
        guard !PublicUtils.isTVOS, !isStreaming else { return nil }
        switch itemRegistry.hostMode.value {
        case Int(HostProtocol.VNC.rawValue): return .VNC
        case Int(HostProtocol.RDP.rawValue): return .RDP
        default: return nil
        }
    }

    private func hostModeShows(_ id: SettingsItemID) -> Bool {
        switch id {
        case .hostMode: return !PublicUtils.isTVOS && !isStreaming
        case .vncTouchMode, .vncReverseScrolling, .vncPointerSpeed, .vncPictureQuality, .vncClipboard,
             .vncViewOnly, .vncMacEncryption, .vncKeepScreenOn, .vncReconnect:
            return remoteDesktopSettingsProtocol == .VNC
        case .rdpTouchMode, .rdpReverseScrolling, .rdpDesktopSize, .rdpPointerSpeed, .rdpDisplayScale,
             .rdpNetwork, .rdpSound, .rdpClipboard, .rdpKeepScreenOn, .rdpReconnect: return remoteDesktopSettingsProtocol == .RDP
        default: return remoteDesktopSettingsProtocol == nil
        }
    }

    /// The mode or streaming state changed: other rows show, and the
    /// controller highlight moves to the mode row if its row went away.
    fileprivate func hostModeVisibilityChanged() {
        refreshConditionalVisibility(suppressEmerging: true)
        objectWillChange.send()
        if let highlightedID, !visibleNavigationIDs.contains(highlightedID) {
            self.highlightedID = visibleNavigationIDs.contains(SettingsItemID.hostMode.rawValue)
                ? SettingsItemID.hostMode.rawValue : visibleNavigationIDs.first
        }
    }

    fileprivate func hasVisibleItems(_ descriptor: SettingsSectionDescriptor) -> Bool {
        descriptor.items.contains { isVisible($0) }
    }

    func isVisible(_ id: SettingsItemID) -> Bool {
        conditionallyVisibleSettingIDs.contains(id.rawValue)
    }

    func isEnabled(_ id: SettingsItemID) -> Bool {
        settingsItem(for: id)?.isEnabled(self) ?? false
    }

    private func favoriteIdentifier(for id: SettingsItemID) -> String? {
        id.isHostModeSetting ? nil : id.rawValue
    }

    func setMenuMode(_ newMode: SettingsMenuMode) {
        stopFavoriteAutoscroll()
        ControllerNavigator.settingsSectionNavigationHoldActive = false
        menuMode = newMode
        // Remove Items works on the Favorites section's rows; open it if folded.
        if newMode == .removeSettingItem, !isSectionExpanded(SettingsSectionID.favorites.rawValue) {
            toggleSection(identifier: SettingsSectionID.favorites.rawValue)
        }
        if newMode != .removeSettingItem {
            let dataManager = DataManager()
            if let settings = dataManager.retrieveSettings() {
                settings.settingsMenuMode = NSNumber(value: newMode.rawValue)
                dataManager.saveData()
            }
        }
        normalizeHighlight()
        updateControllerNavigationHUDIfOwned()
    }

    func requestAddFavorite(for id: SettingsItemID, anchorRect: CGRect) {
        guard menuMode == .all,
              let identifier = favoriteIdentifier(for: id),
              let presentingController,
              presentingController.presentedViewController == nil else { return }

        favoritePromptHighlightedID = id
        let actionSheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        actionSheet.addAction(UIAlertAction(title: "Add to favorite".localized, style: .default) { [weak self] _ in
            self?.addFavorite(identifier: identifier, showFeedback: true)
            self?.unlockFavoriteLongPressInteraction(for: id)
            self?.favoritePromptHighlightedID = nil
        })
        actionSheet.addAction(UIAlertAction(
            title: UIDevice.current.userInterfaceIdiom == .phone ? "Cancel".localized : "",
            style: .cancel
        ) { [weak self] _ in
            self?.unlockFavoriteLongPressInteraction(for: id)
            self?.favoritePromptHighlightedID = nil
        })
        if let popover = actionSheet.popoverPresentationController {
            popover.sourceView = presentingController.view
            let visibleAnchor = anchorRect.intersection(presentingController.view.bounds)
            popover.sourceRect = visibleAnchor.isNull || visibleAnchor.isEmpty
                ? CGRect(x: presentingController.view.bounds.midX,
                         y: presentingController.view.bounds.midY,
                         width: 1,
                         height: 1)
                : visibleAnchor
        }
        presentingController.present(actionSheet, animated: true)
    }

    func requestAddFavorite(for id: SettingsItemID, globalAnchorRect: CGRect) {
        guard let presentingView = presentingController?.view else { return }
        requestAddFavorite(
            for: id,
            anchorRect: presentingView.convert(globalAnchorRect, from: nil)
        )
    }

    func performFavoriteDoublePress() {
        guard let highlightedID,
              let id = settingItemID(forNavigationID: highlightedID),
              let identifier = favoriteIdentifier(for: id) else { return }

        if isHighlightingFavoriteRow {
            removeFavorite(identifier: identifier)
        } else if menuMode == .all {
            addFavorite(identifier: identifier, showFeedback: true)
        }
    }

    func removeFavorite(_ id: SettingsItemID) {
        guard let identifier = favoriteIdentifier(for: id) else { return }
        removeFavorite(identifier: identifier)
    }

    private func addFavorite(identifier: String, showFeedback: Bool) {
        if favoriteSettingIdentifiers.contains(identifier) {
            if showFeedback { showFavoriteFeedback(message: "Setting already in favorites".localized) }
            return
        }
        if identifier == SettingsItemID.resolution.rawValue || identifier == SettingsItemID.customResolution.rawValue,
           !favoriteSettingIdentifiers.contains("resolutionStack") {
            favoriteSettingIdentifiers.append("resolutionStack")
        }
        favoriteSettingIdentifiers.append(identifier)
        saveFavoriteIdentifiers()

        if showFeedback { showFavoriteFeedback(message: "Setting added to favorite".localized) }
    }

    private func showFavoriteFeedback(message: String) {
        guard let presentingController else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak presentingController] in
            guard let presentingController,
                  presentingController.presentedViewController == nil else { return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            presentingController.present(alert, animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak alert] in
                alert?.dismiss(animated: true)
            }
        }
    }

    private func removeFavorite(identifier: String) {
        let oldVisibleIDs = visibleNavigationIDs
        let removedTargetIndex = highlightedID.flatMap { oldVisibleIDs.firstIndex(of: $0) } ?? 0
        favoriteSettingIdentifiers.removeAll { $0 == identifier }
        if identifier == SettingsItemID.resolution.rawValue || identifier == SettingsItemID.customResolution.rawValue,
           !favoriteSettingIdentifiers.contains(SettingsItemID.resolution.rawValue),
           !favoriteSettingIdentifiers.contains(SettingsItemID.customResolution.rawValue) {
            favoriteSettingIdentifiers.removeAll { $0 == "resolutionStack" }
        }
        saveFavoriteIdentifiers()

        let ids = visibleNavigationIDs
        guard !ids.isEmpty else {
            clearHighlight()
            return
        }
        applyHighlight(ids[min(max(removedTargetIndex - 1, 0), ids.count - 1)])
    }

    func moveHighlightedFavorite(by offset: Int) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.moveHighlightedFavorite(by: offset)
            }
            return
        }
        guard isHighlightingFavoriteRow,
              let highlightedID,
              let id = settingItemID(forNavigationID: highlightedID),
              let identifier = favoriteIdentifier(for: id),
              let sourceIndex = favoriteSettingIdentifiers.firstIndex(of: identifier) else { return }

        let visibleFavoriteIdentifiers = favoriteSettingIDs
            .filter { isVisible($0) }
            .map(\.rawValue)
        guard let visibleIndex = visibleFavoriteIdentifiers.firstIndex(of: identifier) else { return }
        let destinationVisibleIndex = visibleIndex + offset
        guard visibleFavoriteIdentifiers.indices.contains(destinationVisibleIndex),
              let destinationIndex = favoriteSettingIdentifiers.firstIndex(of: visibleFavoriteIdentifiers[destinationVisibleIndex]) else { return }

        favoriteSettingIdentifiers.remove(at: sourceIndex)
        favoriteSettingIdentifiers.insert(identifier, at: destinationIndex)
        saveFavoriteIdentifiers()
        forceMoveNavigationHighlightTo(identifier: favoriteRowNavigationID(id))
    }
    
    func forceMoveNavigationHighlightTo(identifier: String) {
        applyHighlight(identifier, scrollIntoView: false)
        navigationState.highlightedIDDidChange.send(identifier)
    }

    fileprivate func stopFavoriteAutoscroll(reason: String = #function) {
        if favoriteAutoscrollDisplayLink != nil {
            // print("[FavoriteAutoscroll] STOP reason=\(reason) time=\(CACurrentMediaTime())")
        }
        favoriteAutoscrollDisplayLink?.invalidate()
        favoriteAutoscrollDisplayLink = nil
        favoriteAutoscrollLastTick = 0
        favoriteAutoscrollShouldScrollUp = false
        guard let scrollView = navigationScrollView else { return }
        updateSectionHitTesting(for: scrollView)
    }

    fileprivate func startFavoriteAutoscroll() {
        guard favoriteAutoscrollDisplayLink == nil else { return }
        let target = SettingsFavoriteAutoscrollFrameTarget { [weak self] link in
            self?.favoriteAutoscrollFrame(link)
        }
        let link = CADisplayLink(target: target, selector: #selector(SettingsFavoriteAutoscrollFrameTarget.tick(_:)))
        favoriteAutoscrollDisplayLink = link
        favoriteAutoscrollLastTick = 0
        link.add(to: .main, forMode: .common)
    }

    private func favoriteAutoscrollFrame(_ link: CADisplayLink) {
        guard draggedFavoriteID != nil,
              let scrollView = navigationScrollView else {
            stopFavoriteAutoscroll(reason: "frame: missing active drag/scrollView")
            return
        }
        let elapsed = favoriteAutoscrollLastTick == 0
            ? link.targetTimestamp - link.timestamp
            : link.timestamp - favoriteAutoscrollLastTick
        favoriteAutoscrollLastTick = link.timestamp
        guard favoriteAutoscrollShouldScrollUp else { return }
        let y = max(-scrollView.adjustedContentInset.top,
                    scrollView.contentOffset.y - CGFloat(min(max(elapsed, 0), 1.0 / 30.0)) * 330)
        if y < scrollView.contentOffset.y {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
            updateSectionHitTesting(for: scrollView)
        }
    }

    fileprivate func favoriteDragTarget(at point: CGPoint, in view: UIView) -> (SettingsItemID, UIView)? {
        guard menuMode == .all,
              isSectionExpanded(SettingsSectionID.favorites.rawValue),
              !isFavoriteSliderThumb(at: point, in: view) else { return nil }
        for id in favoriteSettingIDs where isVisible(id) {
            guard let row = favoriteRowTargets[id]?.view, row.window != nil,
                  row.bounds.contains(view.convert(point, to: row)) else { continue }
            return (id, row)
        }
        return nil
    }

    fileprivate func updateFavoriteAutoscroll(locationInScrollView location: CGPoint) {
        guard draggedFavoriteID != nil,
              let scrollView = navigationScrollView else {
            stopFavoriteAutoscroll(reason: "missing drag/scrollView")
            return
        }
        let viewportY = location.y - scrollView.bounds.minY
        let topEdge = max(scrollView.adjustedContentInset.top, GenericUtils.settingsMenuNavigationBarHeight)
        // Supply the missing upper-edge scroll only. Preserve native bottom autoscroll.
        // Keep the display link alive for the whole drag, including stationary holds.
        favoriteAutoscrollShouldScrollUp = scrollView.bounds.contains(location) && viewportY < topEdge + 80
    }

    func moveDraggedFavorite(over destination: SettingsItemID) {
        guard let source = draggedFavoriteID,
              source != destination,
              let sourceIndex = favoriteSettingIdentifiers.firstIndex(of: source.rawValue),
              let destinationIndex = favoriteSettingIdentifiers.firstIndex(of: destination.rawValue) else { return }

        favoriteSettingIdentifiers.remove(at: sourceIndex)
        favoriteSettingIdentifiers.insert(source.rawValue, at: min(destinationIndex, favoriteSettingIdentifiers.count))
        favoriteDragOrderNeedsSaving = true
    }

    fileprivate func persistDraggedFavoriteOrderIfNeeded() {
        guard favoriteDragOrderNeedsSaving else { return }
        favoriteDragOrderNeedsSaving = false
        saveFavoriteIdentifiers()
    }

    private func saveFavoriteIdentifiers() {
        let resolutionIDs = [SettingsItemID.resolution.rawValue, SettingsItemID.customResolution.rawValue]
        favoriteSettingIdentifiers.removeAll { $0 == "resolutionStack" }
        if let firstResolutionIndex = favoriteSettingIdentifiers.firstIndex(where: { resolutionIDs.contains($0) }) {
            favoriteSettingIdentifiers.insert("resolutionStack", at: firstResolutionIndex)
        }
        let splitLegacyItems: [(legacy: String, replacements: [String])] = [
            // Motion Control: old UIKit combined stack became two independent rows.
            ("gyroToStickStack", [SettingsItemID.yawPitchToRightStick.rawValue, SettingsItemID.rollToLeftStick.rawValue]),

            // Motion Control: old UIKit combined stack became two independent rows.
            ("yawPitchSensitivityStack", [SettingsItemID.yawSensitivity.rawValue, SettingsItemID.pitchSensitivity.rawValue])
        ]
        for split in splitLegacyItems {
            favoriteSettingIdentifiers.removeAll { $0 == split.legacy }
            if let firstIndex = favoriteSettingIdentifiers.firstIndex(where: { split.replacements.contains($0) }) {
                favoriteSettingIdentifiers.insert(split.legacy, at: firstIndex)
            }
        }
        UserDefaults.standard.set(favoriteSettingIdentifiers, forKey: settingsFavoriteIdentifiersKey)
    }

    private func updateConditionalVisibility(suppressEmerging: Bool = false, _ mutation: () -> Void) {
        let previouslyVisible = knownVisibleSettingIDs
        mutation()
        let currentlyVisible = conditionallyVisibleSettingIDs
        knownVisibleSettingIDs = currentlyVisible
        for id in currentlyVisible.subtracting(previouslyVisible) {
            restoreNewlyVisibleItemInteraction(id)
        }
        if suppressEmerging {
            resetEmergingHighlights(toVisibleIDs: currentlyVisible)
            return
        }

        for id in previouslyVisible.subtracting(currentlyVisible) {
            emergingHighlightGenerations[id, default: 0] &+= 1
            emergingHighlightIDs.remove(id)
        }
        for id in currentlyVisible.subtracting(previouslyVisible) {
            highlightEmergingSetting(id)
        }
    }

    private func refreshConditionalVisibility(suppressEmerging: Bool = false) {
        let previouslyVisible = knownVisibleSettingIDs
        let currentlyVisible = conditionallyVisibleSettingIDs
        guard previouslyVisible != currentlyVisible else {
            if suppressEmerging {
                resetEmergingHighlights(toVisibleIDs: currentlyVisible)
            }
            return
        }
        knownVisibleSettingIDs = currentlyVisible
        for id in currentlyVisible.subtracting(previouslyVisible) {
            restoreNewlyVisibleItemInteraction(id)
        }
        if suppressEmerging {
            resetEmergingHighlights(toVisibleIDs: currentlyVisible)
            return
        }

        for id in previouslyVisible.subtracting(currentlyVisible) {
            emergingHighlightGenerations[id, default: 0] &+= 1
            emergingHighlightIDs.remove(id)
        }
        for id in currentlyVisible.subtracting(previouslyVisible) {
            highlightEmergingSetting(id)
        }
    }

    private func restoreNewlyVisibleItemInteraction(_ identifier: String) {
        guard let id = SettingsItemID.settingItem(rawValue: identifier) else { return }
        let states = [blockInteractionState(for: identifier), favoriteItemInteractionState(for: id)]
        for state in states where !state.allowsHitTesting {
            state.allowsHitTesting = true
        }
        itemControls[id]?.value?.isUserInteractionEnabled = true
        favoriteItemControls[id]?.value?.isUserInteractionEnabled = true

        // Visibility is observed before SwiftUI mounts the new row's controls.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.knownVisibleSettingIDs.contains(identifier) else { return }
            self.itemControls[id]?.value?.isUserInteractionEnabled = true
            self.favoriteItemControls[id]?.value?.isUserInteractionEnabled = true
        }
    }

    private func resetEmergingHighlights(toVisibleIDs visibleIDs: Set<String>) {
        for id in emergingHighlightIDs.union(visibleIDs) {
            emergingHighlightGenerations[id, default: 0] &+= 1
        }
        emergingHighlightIDs.removeAll()
    }

    private func highlightEmergingSetting(_ id: String) {
        emergingHighlightGenerations[id, default: 0] &+= 1
        let generation = emergingHighlightGenerations[id] ?? 0

        // The newly inserted SwiftUI row must first render clear, matching the
        // UIKit order: unhide/layout, then animate its background color.
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.knownVisibleSettingIDs.contains(id),
                  self.emergingHighlightGenerations[id] == generation else { return }
            self.emergingHighlightIDs.insert(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + settingsEmergingHighlightPhaseDuration) { [weak self] in
                guard let self,
                      self.emergingHighlightGenerations[id] == generation else { return }
                self.emergingHighlightIDs.remove(id)
            }
        }
    }

    func showInfo(for id: SettingsItemID, isGameProfileSetting: Bool = false) {
        let content = settingsLegacyHelpByStackIdentifier[id.rawValue]
        guard content != nil || isGameProfileSetting else { return }
        var message: String
        if id == .controllerGyroSwitchButton {
            let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
            message = LocalizationHelper.localizedString(
                forKey: "controllerGyroSwitchButtonStackTip",
                (ControllerElement(rawValue: profile.controllerGyroSwitchToggle) ?? .null).displayName,
                (ControllerElement(rawValue: profile.controllerGyroSwitchHold) ?? .null).displayName,
            )
        } else if id == .doubleTapShortcut {
            let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
            message = LocalizationHelper.localizedString(
                forKey: "doubleTapShortcutStackTip",
                profile.brushShortcut.isEmpty ? "Null".localized : profile.brushShortcut,
                profile.eraserShortcut.isEmpty ? "Null".localized : profile.eraserShortcut
            )
        } else if id == .squeezeShortcut {
            let profile = OSCProfilesManager.sharedManager(CGRect.zero).getSelectedProfile()
            message = LocalizationHelper.localizedString(
                forKey: "squeezeShortcutStackTip",
                profile.squeezeStartShortcut.isEmpty ? "Null".localized : profile.squeezeStartShortcut,
                profile.squeezeEndShortcut.isEmpty ? "Null".localized : profile.squeezeEndShortcut
            )
        } else if id == .controllerNavigation, let snapshot = DataManager().getSettings() {
            message = LocalizationHelper.localizedString(
                forKey: "controllerNavigationStackTip",
                (ControllerElement(rawValue: snapshot.localRadialMenuButton.int32Value) ?? .null).displayName,
                (ControllerElement(rawValue: snapshot.streamingRadialMenuButton.int32Value) ?? .null).displayName,
                (ControllerElement(rawValue: snapshot.controllerMouseStick.int32Value) ?? .null).displayName,
                (ControllerElement(rawValue: snapshot.controllerMouseLeftButton.int32Value) ?? .null).displayName,
                (ControllerElement(rawValue: snapshot.controllerMouseRightButton.int32Value) ?? .null).displayName
            )
        } else {
            message = content?.messageKey.localized ?? ""
        }
        if isGameProfileSetting {
            // Keep the same dynamic text as `infoButtonTapped:` in the
            // UIKit controller, but use the current item models rather than a
            // stale persisted snapshot while this menu remains open.
            let edgeSide = GestureScreenEdge.from(rawValue: itemRegistry.slideToSettingsScreenEdge.value) == .left
                ? "left".localized
                : "right".localized
            let distance = Int((itemRegistry.slideToSettingsDistance.value * 100).rounded())
            let gameProfileMessage = LocalizationHelper.localizedString(
                forKey: "gameProfileStackTip",
                edgeSide,
                "\(distance)%"
            )
            message = message.isEmpty ? gameProfileMessage : "\(gameProfileMessage)\n\n\(message)"
        }
        let alert = UIAlertController(
            title: "Tips".localized,
            message: message,
            preferredStyle: .alert
        )
        // Only offer Learn More when the link points somewhere (VoidLink's wiki links were removed).
        if let urlKey = content?.learnMoreURLKey, !urlKey.localized.isEmpty, urlKey.localized.hasPrefix("http") {
            alert.addAction(UIAlertAction(title: "Learn More".localized, style: .cancel) { _ in
                PublicUtils.openUrl(urlKey.localized)
            })
        }
        alert.addAction(UIAlertAction(title: "OK".localized, style: .default))
        presentingController?.present(alert, animated: true)
    }

    private func catalogNavigationIDs(_ sections: [SettingsSectionDescriptor]) -> [String] {
        sections.flatMap { descriptor -> [String] in
            guard hasVisibleItems(descriptor) else { return [] }
            var ids = ["sectionHeader-\(descriptor.id.rawValue)"]
            guard isSectionExpanded(descriptor.id.rawValue),
                  descriptor.itemsParticipateInControllerNavigation else {
                return ids
            }
            ids.append(
                contentsOf: descriptor.items.compactMap { item in
                    guard isVisible(item), item.isEnabled(self) else { return nil }
                    return item.id.rawValue
                }
            )
            return ids
        }
    }

    private var favoritesSectionHeaderNavigationID: String {
        "sectionHeader-\(SettingsSectionID.favorites.rawValue)"
    }

    private var favoritesNavigationIDs: [String] {
        guard hasVisibleFavorites else { return [] }
        var ids = [favoritesSectionHeaderNavigationID]
        guard isSectionExpanded(SettingsSectionID.favorites.rawValue) else { return ids }
        ids.append(contentsOf: favoriteSettingIDs.compactMap { id -> String? in
            guard isVisible(id), isEnabled(id) else { return nil }
            return favoriteRowNavigationID(id)
        })
        return ids
    }

    private var visibleNavigationIDs: [String] {
        catalogNavigationIDs(settingsCatalogSections(leading: true)) + favoritesNavigationIDs
            + catalogNavigationIDs(settingsCatalogSections(leading: false))
    }

    /// Sections drawn above Favorites (Mode) or below them (the rest).
    func settingsCatalogSections(leading: Bool) -> [SettingsSectionDescriptor] {
        settingsCatalog.filter { ($0.id == .hostMode) == leading }
    }

    private var allSettingsNavigationIDs: [String] {
        catalogNavigationIDs(settingsCatalogSections(leading: true)) + catalogNavigationIDs(settingsCatalogSections(leading: false))
    }

    private var sectionHeaderNavigationIDs: [String] {
        settingsCatalogSections(leading: true).compactMap { descriptor in
            hasVisibleItems(descriptor) ? "sectionHeader-\(descriptor.id.rawValue)" : nil
        } +
        (hasVisibleFavorites ? [favoritesSectionHeaderNavigationID] : []) +
            settingsCatalogSections(leading: false).compactMap { descriptor in
                hasVisibleItems(descriptor) ? "sectionHeader-\(descriptor.id.rawValue)" : nil
            }
    }

    private var completeNavigationOrderForHighlightRestoration: [String] {
        restorationNavigationIDs(settingsCatalogSections(leading: true)) +
        [favoritesSectionHeaderNavigationID] + favoriteSettingIDs.map(favoriteRowNavigationID) +
        restorationNavigationIDs(settingsCatalogSections(leading: false))
    }

    private func restorationNavigationIDs(_ sections: [SettingsSectionDescriptor]) -> [String] {
        sections.flatMap { descriptor -> [String] in
            guard hasVisibleItems(descriptor) else { return [] }
            var ids = ["sectionHeader-\(descriptor.id.rawValue)"]
            if descriptor.itemsParticipateInControllerNavigation {
                ids.append(contentsOf: descriptor.items.compactMap { isVisible($0) ? $0.id.rawValue : nil })
            }
            return ids
        }
    }

    var currentHighlightMoveGeneration: UInt64 {
        pendingHighlightMoveLock.lock()
        defer { pendingHighlightMoveLock.unlock() }
        return highlightMoveCancellationGeneration
    }

    func moveHighlight(by offset: Int, cancellationGeneration: UInt64? = nil) {
        if let cancellationGeneration, cancellationGeneration != currentHighlightMoveGeneration { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.moveHighlight(by: offset, cancellationGeneration: cancellationGeneration)
            }
            return
        }
        showNavigationHighlightForControllerNavigation()
        schedulePendingHighlightMove(
            by: offset,
            usingSectionHeadersOnly: ControllerNavigator.settingsSectionNavigationHoldActive && menuMode == .all,
            cancellationGeneration: cancellationGeneration
        )
    }

    func setSectionNavigationHoldActive(_ isActive: Bool) {
        ControllerNavigator.settingsSectionNavigationHoldActive = isActive && menuMode == .all
    }

    func cancelPendingHighlightMoves() {
        pendingHighlightMoveLock.lock()
        highlightMoveCancellationGeneration &+= 1
        pendingHighlightMoveOffset = nil
        pendingHighlightMoveUsesSectionHeadersOnly = nil
        pendingHighlightMoveScheduled = false
        pendingHighlightMoveLock.unlock()
    }

    private func schedulePendingHighlightMove(by offset: Int, usingSectionHeadersOnly: Bool, cancellationGeneration: UInt64?) {
        pendingHighlightMoveLock.lock()
        if let cancellationGeneration, cancellationGeneration != highlightMoveCancellationGeneration {
            pendingHighlightMoveLock.unlock()
            return
        }
        pendingHighlightMoveOffset = offset
        pendingHighlightMoveUsesSectionHeadersOnly = usingSectionHeadersOnly
        guard !pendingHighlightMoveScheduled else {
            pendingHighlightMoveLock.unlock()
            return
        }
        pendingHighlightMoveScheduled = true
        let generation = highlightMoveCancellationGeneration
        pendingHighlightMoveLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.performPendingHighlightMove(generation: generation)
        }
    }

    private func performPendingHighlightMove(generation: UInt64) {
        pendingHighlightMoveLock.lock()
        // A cancelled drain must not consume a newer gesture's pending move.
        guard generation == highlightMoveCancellationGeneration else {
            pendingHighlightMoveLock.unlock()
            return
        }
        let offset = pendingHighlightMoveOffset
        let usesSectionHeadersOnly = pendingHighlightMoveUsesSectionHeadersOnly
        pendingHighlightMoveOffset = nil
        pendingHighlightMoveUsesSectionHeadersOnly = nil
        pendingHighlightMoveScheduled = false
        pendingHighlightMoveLock.unlock()

        guard let offset, let usesSectionHeadersOnly, isActive,
              generation == currentHighlightMoveGeneration else { return }
        performHighlightMove(by: offset, usingSectionHeadersOnly: usesSectionHeadersOnly)
    }

    private func performHighlightMove(by offset: Int, usingSectionHeadersOnly: Bool) {
        let ids = usingSectionHeadersOnly ? sectionHeaderNavigationIDs : visibleNavigationIDs
        guard !ids.isEmpty else { return }
        let current = highlightedID.flatMap { ids.firstIndex(of: $0) }
        let index: Int
        if let current {
            index = (current + offset + ids.count) % ids.count
        } else if usingSectionHeadersOnly,
                  let highlightedID,
                  let currentLayoutIndex = allSettingsNavigationIDs.firstIndex(of: highlightedID) {
            let headerLayoutIndices = ids.compactMap { id in
                allSettingsNavigationIDs.firstIndex(of: id)
            }
            if offset >= 0 {
                index = headerLayoutIndices.firstIndex(where: { $0 > currentLayoutIndex }) ?? 0
            } else {
                index = headerLayoutIndices.lastIndex(where: { $0 < currentLayoutIndex }) ?? (ids.count - 1)
            }
        } else {
            index = offset >= 0 ? 0 : ids.count - 1
        }
        applyHighlight(ids[index])
    }

    func applyHighlight(
        _ id: String?,
        scrollIntoView: Bool = true,
        restoreScrollUsingSwiftUI: Bool = false
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.applyHighlight(
                    id,
                    scrollIntoView: scrollIntoView,
                    restoreScrollUsingSwiftUI: restoreScrollUsingSwiftUI
                )
            }
            return
        }
        if scrollIntoView && !restoreScrollUsingSwiftUI {
            showNavigationHighlightForControllerNavigation()
        } else {
            showsNavigationHighlight = true
        }
        shouldScrollToHighlightedID = scrollIntoView
        nextHighlightScrollUsesSwiftUI = scrollIntoView && restoreScrollUsingSwiftUI
        let previousHighlightedID = highlightedID
        let splitLegacyHighlightTargets = [
            // Video: legacy favorite/highlight ID now maps to the first split row.
            "resolutionStack": SettingsItemID.resolution.rawValue,

            // Motion Control: legacy combined stacks now map to the first split row.
            "gyroToStickStack": SettingsItemID.yawPitchToRightStick.rawValue,
            "yawPitchSensitivityStack": SettingsItemID.yawSensitivity.rawValue
        ]
        let restoredID = id.flatMap { splitLegacyHighlightTargets[$0] ?? $0 }
        highlightedID = restoredID.flatMap { visibleNavigationIDs.contains($0) ? $0 : nil }
            ?? nearestVisibleNavigationIDAbove(restoredID)
            ?? nearestVisibleNavigationIDAbove(id)
            ?? visibleNavigationIDs.first
        if scrollIntoView,
           !usesSwiftUIScroll,
           !restoreScrollUsingSwiftUI,
           let highlightedID,
           navigationAnchorRects[highlightedID] == nil {
            pendingNavigationAnchorScrollID = highlightedID
        }
        if previousHighlightedID == highlightedID {
            if scrollIntoView {
                navigationState.highlightedIDDidChange.send(highlightedID)
            } else {
                shouldScrollToHighlightedID = true
                nextHighlightScrollUsesSwiftUI = false
            }
        }
        ControllerNavigator.controllerNavigationHighlightedView = nil
        updateControllerNavigationHUDIfOwned()
    }

    private func nearestVisibleNavigationIDAbove(_ persistedID: String?) -> String? {
        guard let persistedID else { return nil }
        let legacyOrder = completeNavigationOrderForHighlightRestoration
        guard let index = legacyOrder.firstIndex(of: persistedID) else { return nil }

        let visibleIDs = Set(visibleNavigationIDs)
        if index > legacyOrder.startIndex {
            for candidate in legacyOrder[..<index].reversed() where visibleIDs.contains(candidate) {
                return candidate
            }
        }

        return nil
    }

    private func normalizeHighlight() {
        guard let highlightedID, !visibleNavigationIDs.contains(highlightedID) else { return }
        applyHighlight(highlightedID)
    }

    fileprivate func registerPickerControl(_ control: UISegmentedControl?, for itemID: SettingsItemID, isFavorite: Bool = false) {
        registerItemControl(control, for: itemID, isFavorite: isFavorite)
        guard let control else {
            // SwiftUI may dismantle the outgoing representable after the new
            // one has already registered.  Never erase the active registry
            // entry from that late nil callback.
            return
        }
        if isFavorite {
            favoritePickerControls[itemID] = SettingsWeakSegmentedControl(control)
        } else {
            pickerControls[itemID] = SettingsWeakSegmentedControl(control)
        }
    }

    fileprivate func registerItemControl(_ control: UIControl?, for itemID: SettingsItemID, isFavorite: Bool = false) {
        if isFavorite {
            favoriteItemControls[itemID] = control.map { SettingsWeakControl($0) }
            // Apply this favorite row's state, never its original section's state.
            control?.isUserInteractionEnabled = favoriteItemInteractionState(for: itemID).allowsHitTesting &&
                isItemUserInteractionEnabled(itemID)
            return
        }
        guard let control else {
            // A nil callback is a representable teardown notification, not a
            // statement that this item has no control.  During mode switches
            // it can arrive after the replacement control was registered, so
            // erasing the dictionary entry here loses the only lookup path
            // used by section hit-testing.
            return
        }
        itemControls[itemID] = SettingsWeakControl(control)
        if let sectionID = sectionIdentifier(containing: itemID) {
            let shouldEnable = !sectionControlInteractionDisabledIDs.contains(sectionID) &&
                (!enablesSectionHitTestCulling || blockInteractionState(for: itemID.rawValue).allowsHitTesting) &&
                isItemUserInteractionEnabled(itemID)
            if control.isUserInteractionEnabled != shouldEnable {
                control.isUserInteractionEnabled = shouldEnable
            }
        }
    }

    private func sectionIdentifier(containing itemID: SettingsItemID) -> String? {
        settingsCatalog.first { descriptor in
            descriptor.items.contains { $0.id == itemID }
        }?.id.rawValue
    }

    func operateHighlighted(forward: Bool) {
        guard let raw = highlightedID else { return }
        if raw.hasPrefix("sectionHeader-") {
            let identifier = String(raw.dropFirst("sectionHeader-".count))
            toggleSection(identifier: identifier)
            return
        }
        guard let item = itemDescriptor(for: raw) else {
            moveHighlight(by: 1)
            return
        }
        switch item.control {
        case let .picker(value, _, options, _):
            if operatePickerUsingUIKitControl(item, forward: forward) {
                return
            }
            // A rendered UIKit picker is normally available on iOS. Keep a
            // model fallback for a temporarily unavailable view and future
            // non-iOS backends.
            cycle(through: options(self), current: value(self), forward: forward) { newValue in
                applyPickerValue(newValue, for: item)
            }
        case let .toggle(value, setValue):
            setValue(self, !value(self))
            markGameProfileItemChanged(item)
            item.onValueChanged?(self)
        case let .slider(value, setValue, range, _):
            if let onNavigate = item.onNavigate {
                onNavigate(self, forward)
            } else {
                setValue(self, stepped(value(self), in: range, forward: forward, ratio: 0.02))
            }
            markGameProfileItemChanged(item)
            item.onValueChanged?(self)
            sliderControllerValueChanged(item)
        }
    }

    /// UIKit-equivalent iOS controller operation: update the actual segment
    /// and send `.valueChanged`. The existing UISegmentedControl extension
    /// then supplies its canonical previous-selected index to the item model.
    private func operatePickerUsingUIKitControl(_ item: SettingsItemDescriptor, forward: Bool) -> Bool {
        guard case let .picker(value, _, options, _) = item.control,
              let control = (isHighlightingFavoriteRow ? favoritePickerControls : pickerControls)[item.id]?.value
        else { return false }

        let updateControl = { [weak self, weak control] in
            guard let self, let control else { return }
            let pickerOptions = options(self)
            guard !pickerOptions.isEmpty else { return }
            let currentIndex = pickerOptions.firstIndex { $0.value == value(self) } ?? 0
            for distance in 1...pickerOptions.count {
                let candidate = (currentIndex + (forward ? distance : -distance) + pickerOptions.count) % pickerOptions.count
                guard pickerOptions[candidate].isEnabled else { continue }
                control.selectedSegmentIndex = candidate
                control.sendActions(for: .valueChanged)
                return
            }
        }
        DispatchQueue.main.async(execute: updateControl)
        return true
    }

    /// Shared Picker commit path. UIKit touch/controller events supply the
    /// existing extension's index; the fallback derives it from item state.
    fileprivate func applyPickerValue(
        _ newValue: Int,
        for item: SettingsItemDescriptor,
        previousSelectedIndex: Int? = nil
    ) {
        guard case let .picker(value, setValue, _, _) = item.control else { return }

        let oldValue = value(self)
        let previousIndex = previousSelectedIndex
            ?? item.pickerSelectionModel(in: self)?.selectedIndex
        if oldValue != newValue,
           let previousIndex {
            item.previousSelectedIndex?(self)?.wrappedValue = previousIndex
        }

        setValue(self, newValue)
        markGameProfileItemChanged(item)
        item.onValueChanged?(self)
    }

    var highlightedSettingIsSlider: Bool {
        guard let highlightedID,
              let item = itemDescriptor(for: highlightedID) else { return false }
        if case .slider = item.control { return true }
        return false
    }

    private func cycle(through options: [SettingsPickerOption<Int>], current: Int, forward: Bool, apply: (Int) -> Void) {
        let enabled = options.filter(\.isEnabled)
        guard !enabled.isEmpty else { return }
        let currentIndex = enabled.firstIndex { $0.value == current } ?? 0
        let next = (currentIndex + (forward ? 1 : -1) + enabled.count) % enabled.count
        apply(enabled[next].value)
    }

    private func stepped(_ value: Double, in range: ClosedRange<Double>, forward: Bool, ratio: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value + (forward ? 1 : -1) * (range.upperBound - range.lowerBound) * ratio))
    }

    func performReadTip() {
        guard let highlightedID,
              let id = settingItemID(forNavigationID: highlightedID),
              let item = settingsItem(for: id) else { return }
        showInfo(for: id, isGameProfileSetting: item.isGameProfileSetting)
    }

    func persistHighlight() {
        guard let highlightedID else { return }
        UserDefaults.standard.set(highlightedID, forKey: settingsNavigationSelectionKey)
    }

    func restoreHighlight() {
        let persistedID = UserDefaults.standard.string(forKey: settingsNavigationSelectionKey)
        if usesSwiftUIScroll {
            applyHighlight(
                persistedID,
                scrollIntoView: true,
                restoreScrollUsingSwiftUI: true
            )
        } else {
            restoreHighlightUsingNavigationAnchors(persistedID)
        }
    }

    private func restoreHighlightUsingNavigationAnchors(_ persistedID: String?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.restoreHighlightUsingNavigationAnchors(persistedID)
            }
            return
        }

        prepareNavigationAnchorsForMenuOpeningIfNeeded()
        applyHighlight(persistedID, scrollIntoView: false)

        guard let restoredID = highlightedID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + settingsNavigationGeometryRestoreDelay) { [weak self] in
            guard let self,
                  !usesSwiftUIScroll,
                  self.highlightedID == restoredID else { return }

            if self.navigationAnchorRects[restoredID] != nil {
                self.scrollNavigationTargetIntoView(restoredID, animated: false)
            } else {
                self.pendingNavigationAnchorScrollID = restoredID
            }
        }
    }

    func clearHighlight() {
        shouldScrollToHighlightedID = true
        showsNavigationHighlight = false
        highlightedID = nil
        pendingNavigationAnchorScrollID = nil
    }

    func consumeHighlightScrollRequest() -> (shouldScroll: Bool, usesSwiftUI: Bool) {
        defer {
            shouldScrollToHighlightedID = true
            nextHighlightScrollUsesSwiftUI = false
        }
        return (shouldScrollToHighlightedID, nextHighlightScrollUsesSwiftUI)
    }

    func navigationElements() -> [ControllerNavigationElement] {
        var elements = [
            ControllerNavigationElement(control:ControllerNavigator.radialMenuButtonPosition == .left ? .dpadDown : .y, action: "readTip")
        ]
        let onFavoriteRow = isHighlightingFavoriteRow
        if onFavoriteRow {
            elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .dpadDown : .y, action: "doublePressToDelete"))
            elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .dpadUp : .a, action: "holdToReorder"))
        } else if menuMode == .all {
            elements.append(ControllerNavigationElement(control:ControllerNavigator.radialMenuButtonPosition == .left ? .dpadDown : .y, action: "doublePressToAddFavorite"))
        }
        elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButton, action: "radialMenu"))
        elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .rightStickY : .leftStickY, action: "menuNavigation"))
        elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .abxy : .dpad, action: "menuNavigation"))
        
        if menuMode == .all, !onFavoriteRow {
            elements.append(ControllerNavigationElement(control:ControllerNavigator.radialMenuButtonPosition == .left ? .dpadUp : .a, action: "holdToNavSection"))
        }
        
        elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .dpadLeft : .x, action: "widgetOperationBackward"))
        elements.append(ControllerNavigationElement(control: ControllerNavigator.radialMenuButtonPosition == .left ? .dpadRight : .b, action: "widgetOperationForward"))
        return elements
    }
}

// MARK: - Shared settings views

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSectionHeaderIcon: UIViewRepresentable {
    let icon: UIImage?
    let pointSize: CGFloat
    let symbolWeight: UIImage.SymbolWeight
    let themeRevision: Int

    final class Coordinator {
        weak var icon: UIImage?
        var pointSize: CGFloat?
        var symbolWeight: UIImage.SymbolWeight?
        var themeRevision: Int?
        var tintColor: UIColor?
    }

    final class ContainerView: UIView {
        let imageView = UIImageView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    func makeUIView(context: Context) -> ContainerView {
        ContainerView()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func updateUIView(_ container: ContainerView, context: Context) {
        let tintColor = ThemeManager.sectionLabelTextColor
        if context.coordinator.icon !== icon ||
            context.coordinator.pointSize != pointSize ||
            context.coordinator.symbolWeight != symbolWeight ||
            context.coordinator.themeRevision != themeRevision {
            container.imageView.image = MenuSectionIconPipeline.configuredImage(
                icon,
                pointSize: pointSize,
                symbolWeight: symbolWeight
            )
            context.coordinator.icon = icon
            context.coordinator.pointSize = pointSize
            context.coordinator.symbolWeight = symbolWeight
            context.coordinator.themeRevision = themeRevision
        }
        if context.coordinator.tintColor != tintColor {
            container.imageView.tintColor = tintColor
            context.coordinator.tintColor = tintColor
        }
        let shouldHide = icon == nil
        if container.imageView.isHidden != shouldHide {
            container.imageView.isHidden = shouldHide
        }
    }
}

/// SwiftUI counterpart of MenuSectionView's outer structure.  Every section
/// uses this shell: a 37pt header, then its separate 25pt header-to-content
/// gap, the bottom-anchored drawer and exactly one separator.
@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSectionShell<Content: View>: View {
    let descriptor: SettingsSectionDescriptor
    @ObservedObject var store: SettingsSession
    let isExpanded: Bool
    let navigationState: SettingsNavigationState
    let showsNavigationHighlight: Bool
    let registersNavigationAnchors: Bool
    let themeRevision: Int
    @ObservedObject var interactionState: SettingsBlockInteractionState
    let toggle: () -> Void
    let content: () -> Content
    private let layout = SettingsSectionLayout()

    init(
        descriptor: SettingsSectionDescriptor,
        store: SettingsSession,
        isExpanded: Bool,
        navigationState: SettingsNavigationState,
        showsNavigationHighlight: Bool,
        registersNavigationAnchors: Bool,
        themeRevision: Int,
        interactionState: SettingsBlockInteractionState,
        toggle: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.descriptor = descriptor
        self.store = store
        self.isExpanded = isExpanded
        self.navigationState = navigationState
        self.showsNavigationHighlight = showsNavigationHighlight
        self.registersNavigationAnchors = registersNavigationAnchors
        self.themeRevision = themeRevision
        self.interactionState = interactionState
        self.toggle = toggle
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                // Keep the verified 08af578a geometry exactly.  The shell is
                // reusable, but this visual contract must not be re-derived.
                HStack(spacing: layout.sectionHeaderTitleIconSpacing) {
                    SettingsSectionHeaderIcon(
                        icon: descriptor.icon,
                        pointSize: descriptor.iconPointSize,
                        symbolWeight: descriptor.iconWeight,
                        themeRevision: themeRevision
                    )
                    .frame(
                        width: layout.headerHeight + descriptor.iconSizeConstraint,
                        height: layout.headerHeight + descriptor.iconSizeConstraint
                    )
                    .offset(x: -0.25)
                    .frame(width: 41.5)

                    Text(descriptor.titleKey.localized)
                        .font(.system(size: layout.sectionHeaderTitleFontSize, weight: .medium))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.47, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(settingsSectionFoldAnimation, value: isExpanded)
                        .frame(width: 29.6, height: 29.6)
                        .padding(.trailing, 5)
                }
                .foregroundColor(Color(ThemeManager.sectionLabelTextColor))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: layout.headerContainerHeight, alignment: .center)
                .contentShape(Rectangle())
                .navigationHighlight(
                    identifier: "sectionHeader-\(descriptor.id.rawValue)",
                    state: navigationState,
                    isEnabled: showsNavigationHighlight
                )
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityIdentifier("sectionHeader-\(descriptor.id.rawValue)")
            .id("sectionHeader-\(descriptor.id.rawValue)")
            .settingsNavigationMetadata(
                id: "sectionHeader-\(descriptor.id.rawValue)",
                registersAnchor: registersNavigationAnchors
            )
            .modifier(SettingsBlockInteractionModifier(
                state: store.blockInteractionState(for: "sectionHeader-\(descriptor.id.rawValue)"),
                appliesViewportCulling: enablesSectionHitTestCulling
            ))
            .background(SettingsSectionHitTestRegistration(
                sectionID: "sectionHeader-\(descriptor.id.rawValue)",
                store: store
            ))

            if isExpanded {
                SettingsSectionDrawer(
                    sectionID: descriptor.id.rawValue,
                    store: store,
                    isExpanded: isExpanded
                ) {
                    content()
                }
                    .transaction { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
            }

            Rectangle()
                .fill(Color(ThemeManager.separatorColor))
                .frame(height: GenericUtils.menuSectionSeparatorWidth)
                .padding(.horizontal, 2.5)
        }
        .allowsHitTesting(interactionState.allowsHitTesting)
        .background(SettingsSectionHitTestRegistration(sectionID: descriptor.id.rawValue, store: store))
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSectionDrawer<Content: View>: View {
    let sectionID: String
    weak var store: SettingsSession?
    let isExpanded: Bool
    let content: Content

    init(
        sectionID: String,
        store: SettingsSession?,
        isExpanded: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.sectionID = sectionID
        self.store = store
        self.isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.settingsNavigationRowsHidden, !isExpanded)
            .accessibility(hidden: !isExpanded)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSectionHitTestRegistration: UIViewRepresentable {
    let sectionID: String
    weak var store: SettingsSession?

    func makeCoordinator() -> Coordinator {
        Coordinator(sectionID: sectionID, store: store)
    }

    func makeUIView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.isUserInteractionEnabled = false
        view.onDidMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            coordinator?.register(view)
        }
        return view
    }

    func updateUIView(_ view: AttachmentView, context: Context) {
        context.coordinator.sectionID = sectionID
        context.coordinator.store = store
        context.coordinator.register(view)
    }

    static func dismantleUIView(_ view: AttachmentView, coordinator: Coordinator) {
        coordinator.unregister(view)
    }

    final class AttachmentView: UIView {
        var onDidMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onDidMoveToWindow?()
        }
    }

    final class Coordinator {
        var sectionID: String
        weak var store: SettingsSession?
        private weak var registeredView: UIView?
        private var registeredSectionID: String?

        init(sectionID: String, store: SettingsSession?) {
            self.sectionID = sectionID
            self.store = store
        }

        func register(_ view: UIView?) {
            guard let view, view.window != nil else { return }
            if registeredView === view,
               registeredSectionID == sectionID {
                return
            }
            if let registeredView, let registeredSectionID {
                store?.unregisterSectionHitTestTarget(
                    registeredView,
                    for: registeredSectionID
                )
            }
            registeredView = view
            registeredSectionID = sectionID
            store?.registerSectionHitTestTarget(view, for: sectionID)
        }

        func unregister(_ view: UIView) {
            if registeredView === view {
                store?.unregisterSectionHitTestTarget(
                    view,
                    for: registeredSectionID ?? sectionID
                )
                registeredView = nil
                registeredSectionID = nil
            }
        }
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSectionLayout {
    let headerHeight: CGFloat = PublicUtils.isTVOS ? 50: 37
    let headerVerticalSpacing: CGFloat = PublicUtils.isTVOS ? 32: 24
    var sectionHeaderTitleIconSpacing: CGFloat { PublicUtils.isTVOS ? 12 : 0 }
    var sectionHeaderTitleFontSize: CGFloat { PublicUtils.isTVOS ? 25 : 19.5 }
    
    let rowSpacing: CGFloat = PublicUtils.isIPhone ? 10 : (PublicUtils.isTVOS ? 15.5: 12)
    // MenuSectionView.rootStackViewSpacing between sibling sections.
    let sectionSpacing: CGFloat = PublicUtils.isIPhone ? 10 : 12
    let controlSpacing: CGFloat = 5
    let switchSpacing: CGFloat = 20
    let switchColumnWidth: CGFloat = PublicUtils.tvOS26Aavailable ? 175 : (PublicUtils.isTVOS ? 170 : 150)
    let controlMaxWidth: CGFloat = PublicUtils.isTVOS ? 500 : .infinity
    let itemHorizontalPadding: CGFloat = 5
    
    var itemVerticalSpacing: CGFloat { PublicUtils.isTVOS ? 8 : controlSpacing }
    var itemMainLabelFontSize: CGFloat { PublicUtils.isTVOS ? 23 : 17 }
    var itemDynamicLabelFontSize: CGFloat { PublicUtils.isTVOS ? 21 : 16 }

    // This is deliberately retained as the verified shared header container
    // from 08af578a; do not replace it with padding around a 37pt HStack.
    var headerContainerHeight: CGFloat { headerHeight + headerVerticalSpacing }

    func itemContainerWidth(for contentWidth: CGFloat) -> CGFloat {
        return max(0, contentWidth - itemHorizontalPadding * 2)
    }
}

private enum SettingsItemDecorationMetrics {
    static let infoTrailing: CGFloat = 4
    static let dynamicTrailing: CGFloat = 5
    static let dynamicLeading: CGFloat = 5
    static let dynamicToInfoSpacing: CGFloat = 5
    static let dynamicWidth: CGFloat = 150
    static let dynamicMinimumWidth: CGFloat = 75
    static let infoPointSize: CGFloat = 13.5
    // UISystemButton's intrinsic width for the 13.5-point symbol is close to
    // this value. It is used only for the legacy overlap test.
    static let estimatedInfoWidth: CGFloat = 16
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsRootView: View {
    @ObservedObject var store: SettingsSession
    @SwiftUI.State private var searchText = ""

    private var isSearching: Bool {
        !PublicUtils.isTVOS && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private func catalogSection(_ descriptor: SettingsSectionDescriptor, controlContainerWidth: CGFloat) -> some View {
        if store.hasVisibleItems(descriptor) {
            SettingsSectionShell(
                descriptor: descriptor,
                store: store,
                isExpanded: store.isSectionExpanded(descriptor.id.rawValue),
                navigationState: store.navigationState,
                showsNavigationHighlight: store.showsNavigationHighlight,
                registersNavigationAnchors: store.registersNavigationAnchors,
                themeRevision: store.themeRevision,
                interactionState: store.sectionInteractionState(for: descriptor.id.rawValue),
                toggle: { store.toggleSection(identifier: descriptor.id.rawValue) }
            ) {
                SettingsCatalogSectionItemsView(
                    items: descriptor.items,
                    store: store,
                    controlContainerWidth: controlContainerWidth,
                    participatesInControllerNavigation: descriptor.itemsParticipateInControllerNavigation
                )
            }
        }
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { scrollProxy in
                let layout = SettingsSectionLayout()
                let contentWidth = store.contentWidth > 0
                    ? store.contentWidth
                    : max(0, viewport.size.width - store.contentLeadingInset - store.contentTrailingInset)
                let controlContainerWidth = layout.itemContainerWidth(for: contentWidth)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        if !PublicUtils.isTVOS {
                            SettingsSearchField(text: $searchText)
                        }
                        if isSearching {
                            SettingsSearchResultsView(
                                query: searchText,
                                store: store,
                                controlContainerWidth: controlContainerWidth
                            )
                        } else {
                        // Mode (iOS) sits above Favorites.
                        ForEach(store.settingsCatalogSections(leading: true)) { descriptor in
                            catalogSection(descriptor, controlContainerWidth: controlContainerWidth)
                        }
                        if store.hasVisibleFavorites {
                            let favorites = store.favoritesSectionDescriptor
                            SettingsSectionShell(
                                descriptor: favorites,
                                store: store,
                                isExpanded: store.isSectionExpanded(favorites.id.rawValue),
                                navigationState: store.navigationState,
                                showsNavigationHighlight: store.showsNavigationHighlight,
                                registersNavigationAnchors: store.registersNavigationAnchors,
                                themeRevision: store.themeRevision,
                                interactionState: store.sectionInteractionState(for: favorites.id.rawValue),
                                toggle: { store.toggleSection(identifier: favorites.id.rawValue) }
                            ) {
                                SettingsFavoriteItemsView(
                                    store: store,
                                    controlContainerWidth: controlContainerWidth
                                )
                            }
                        }
                        ForEach(store.settingsCatalogSections(leading: false)) { descriptor in
                            catalogSection(descriptor, controlContainerWidth: controlContainerWidth)
                        }
                        }
                    }
                    // A vertical SwiftUI ScrollView still adopts an oversized
                    // child's intrinsic width. Pin the catalog to the viewport so
                    // long localized labels/segmented controls compress inside the
                    // menu instead of creating a horizontal content range.
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(.leading, store.contentLeadingInset)
                    .padding(.trailing, store.contentTrailingInset)
                    .padding(.top, PublicUtils.isTVOS ? 0 : GenericUtils.settingsMenuNavigationBarHeight)
                    .padding(.bottom, 20)
                    .coordinateSpace(name: settingsNavigationCoordinateSpaceName)
                    .background(
                        SettingsScrollViewResolver(
                            store: store,
                            onResolve: { scrollView in
                                store.registerNavigationScrollView(scrollView)
                            },
                            onWillBeginDragging: {
                                store.userTouchScrollWillBegin()
                            }
                        )
                    )
                }
                .ignoresSafeArea(.container, edges: .horizontal)
                .settingsSearchDismissesKeyboardOnScroll()
                .onReceive(store.navigationState.highlightedIDDidChange) { id in
                    let scrollRequest = store.consumeHighlightScrollRequest()
                    guard let id, scrollRequest.shouldScroll else { return }
                    if usesSwiftUIScroll || scrollRequest.usesSwiftUI {
                        withAnimation(.easeOut(duration: 0.1)) {
                            scrollProxy.scrollTo(id, anchor: .center)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            store.updateSectionHitTestingForCurrentScrollView()
                        }
                    } else {
                        store.scrollNavigationTargetIntoView(id)
                    }
                }
                .settingsNavigationAnchorPreferenceHandler(store: store)
                .background(Color(ThemeManager.menuBackgroundColor).ignoresSafeArea())
                .environment(\.colorScheme, ThemeManager.userInterfaceStyle() == .light ? .light : .dark)
            }
        }
    }
}

// MARK: - Search (iOS)

/// Settings that match a search, grouped under their section.
@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSearchGroup: Identifiable {
    let section: SettingsSectionDescriptor
    let items: [SettingsItemDescriptor]
    /// Matched only through help text, shown after the direct matches.
    let isRelated: Bool
    var id: String { "\(section.id.rawValue)-\(isRelated)" }
}

@available(iOS 14.0, tvOS 14.0, *)
extension SettingsSession {
    /// Visible settings containing every word of the query (case and accent
    /// insensitive). Matches on the title, section or picker options come
    /// first; matches only in the help text follow as related settings.
    fileprivate func searchGroups(for query: String) -> [SettingsSearchGroup] {
        let terms = settingsSearchFolded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        var direct: [SettingsSearchGroup] = []
        var related: [SettingsSearchGroup] = []
        for section in settingsCatalog {
            let sectionTitle = section.titleKey.localized
            var directItems: [SettingsItemDescriptor] = []
            var relatedItems: [SettingsItemDescriptor] = []
            for item in section.items where isVisible(item) {
                let text = searchableText(for: item, sectionTitle: sectionTitle)
                if terms.allSatisfy({ text.main.contains($0) }) {
                    directItems.append(item)
                } else if terms.allSatisfy({ text.main.contains($0) || text.help.contains($0) }) {
                    relatedItems.append(item)
                }
            }
            if !directItems.isEmpty { direct.append(.init(section: section, items: directItems, isRelated: false)) }
            if !relatedItems.isEmpty { related.append(.init(section: section, items: relatedItems, isRelated: true)) }
        }
        return direct + related
    }

    private func searchableText(for item: SettingsItemDescriptor, sectionTitle: String) -> (main: String, help: String) {
        var parts = [item.id.titleKey.localized, sectionTitle]
        if case let .picker(_, _, options, _) = item.control {
            parts.append(contentsOf: options(self).map(\.title))
        }
        let help = settingsLegacyHelpByStackIdentifier[item.id.rawValue]?.messageKey.localized ?? ""
        return (settingsSearchFolded(parts.joined(separator: " ")), settingsSearchFolded(help))
    }
}

private func settingsSearchFolded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
}

private extension View {
    /// Liquid Glass capsule on iOS 26+, matching the glass buttons above it.
    @ViewBuilder
    func settingsSearchFieldBackground() -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08)))
        }
        #else
        background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08)))
        #endif
    }

    @ViewBuilder
    func settingsSearchSubmitLabel() -> some View {
        if #available(iOS 15.0, tvOS 15.0, *) {
            submitLabel(.search)
        } else {
            self
        }
    }

    @ViewBuilder
    func settingsSearchDismissesKeyboardOnScroll() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("Search Settings", text: $text)
                .disableAutocorrection(true)
                .autocapitalization(.none)
                .accessibilityIdentifier("settingsSearchField")
                .settingsSearchSubmitLabel()
            if !text.isEmpty {
                Button(action: { text = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel("Clear Search")
            }
        }
        .font(.system(size: 16))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .settingsSearchFieldBackground()
        .padding(.horizontal, SettingsSectionLayout().itemHorizontalPadding)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsSearchResultsView: View {
    let query: String
    @ObservedObject var store: SettingsSession
    let controlContainerWidth: CGFloat
    private let layout = SettingsSectionLayout()

    var body: some View {
        let groups = store.searchGroups(for: query)
        VStack(alignment: .leading, spacing: 0) {
            if groups.isEmpty {
                Text("No Results")
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 24)
            }
            ForEach(groups) { group in
                if group.isRelated && group.id == groups.first(where: \.isRelated)?.id {
                    Text("Related")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, layout.itemHorizontalPadding)
                        .padding(.top, groups.first?.isRelated == true ? 0 : 4)
                        .padding(.bottom, 10)
                }
                Text(group.section.titleKey.localized)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, layout.itemHorizontalPadding)
                    .padding(.bottom, 8)
                VStack(spacing: layout.rowSpacing) {
                    ForEach(group.items) { item in
                        SettingsCatalogItemView(
                            item: item,
                            store: store,
                            controlContainerWidth: controlContainerWidth,
                            participatesInControllerNavigation: false
                        )
                    }
                }
                .padding(.horizontal, layout.itemHorizontalPadding)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsCatalogSectionItemsView: View {
    let items: [SettingsItemDescriptor]
    @ObservedObject var store: SettingsSession
    let controlContainerWidth: CGFloat
    let participatesInControllerNavigation: Bool
    private let layout = SettingsSectionLayout()

    var body: some View {
        VStack(spacing: layout.rowSpacing) {
            ForEach(items) { item in
                if store.isVisible(item) {
                    SettingsCatalogItemView(
                        item: item,
                        store: store,
                        controlContainerWidth: controlContainerWidth,
                        participatesInControllerNavigation: participatesInControllerNavigation
                    )
                    .id("allSettings-\(item.id.rawValue)")
                }
            }
        }
        .padding(.horizontal, layout.itemHorizontalPadding)
        .padding(.bottom, 40)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsCatalogItemView: View {
    let item: SettingsItemDescriptor
    @ObservedObject var store: SettingsSession
    let controlContainerWidth: CGFloat
    var suppressInfo: Bool = false
    var isFavorite: Bool = false
    var participatesInControllerNavigation: Bool = true
    private let layout = SettingsSectionLayout()

    @ViewBuilder
    var body: some View {
        let isEnabled = item.isEnabled(store)
        let isUserInteractionEnabled = store.isItemUserInteractionEnabled(item.id)
        let showsInfo = (item.hasInfo || item.isGameProfileSetting) && !suppressInfo
        let controlLayoutWidth = min(max(0, controlContainerWidth), layout.controlMaxWidth)
        switch item.control {
        case let .picker(value, _, options, _) where item.menuSections != nil:
            itemTitleLine(
                dynamicText: item.dynamicText?(store),
                showsInfo: showsInfo
            ) {
                HStack(spacing: layout.switchSpacing) {
                    Text(item.id.titleKey.localized)
                        .font(.system(size: layout.itemMainLabelFontSize))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Spacer(minLength: 0)
                    let current = value(store)
                    let currentTitle = options(store).first { $0.value == current }?.title ?? ""
                    if #available(iOS 14.0, tvOS 17.0, *) {
                        SettingsMenuButton(
                            title: currentTitle,
                            selection: current,
                            sections: item.menuSections?(store) ?? [],
                            onSelect: { newValue in store.applyPickerValue(newValue, for: item) }
                        )
                        .disabled(!isEnabled || !isUserInteractionEnabled)
                    } else {
                        Text(currentTitle)
                            .font(.system(size: layout.itemMainLabelFontSize))
                            .foregroundColor(Color(ThemeManager.appPrimaryColor))
                    }
                }
                // Leave room for the info button overlaid at the trailing edge.
                .padding(.trailing, showsInfo
                    ? 24 + SettingsItemDecorationMetrics.infoTrailing + SettingsItemDecorationMetrics.dynamicToInfoSpacing
                    : 0)
            }
            .settingRow(
                id: item.id,
                store: store,
                enabled: isEnabled,
                userInteractionEnabled: isUserInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation,
                isFavorite: isFavorite
            )
        case let .picker(value, _, options, distribution):
            VStack(alignment: .leading, spacing: layout.itemVerticalSpacing) {
                itemTitleLine(
                    dynamicText: item.dynamicText?(store),
                    showsInfo: showsInfo
                ) {
                    Text(item.id.titleKey.localized)
                        .font(.system(size: layout.itemMainLabelFontSize))
                        .lineLimit(1)
                        // .minimumScaleFactor(0.5)
                }
                SettingsPicker(
                    selection: Binding(get: { value(store) }, set: { newValue in
                        store.applyPickerValue(newValue, for: item)
                    }),
                    previousSelectedIndex: item.previousSelectedIndex?(store),
                    options: options(store),
                    isEnabled: isEnabled,
                    isUserInteractionEnabled: isUserInteractionEnabled,
                    widthDistribution: distribution,
                    onDisabledOptionTapped: item.onDisabledOptionTapped.map { callback in
                        { callback(store, $0) }
                    },
                    onSelectionChanging: { previousIndex, newValue in
                        store.applyPickerValue(
                            newValue,
                            for: item,
                            previousSelectedIndex: previousIndex
                        )
                    },
                    onControlResolved: { control in
                        store.registerPickerControl(control, for: item.id, isFavorite: isFavorite)
                    },
                    containerWidth: controlContainerWidth
                )
                .centeredSettingsControl(maxWidth: controlLayoutWidth)
            }
            .settingRow(
                id: item.id,
                store: store,
                enabled: isEnabled,
                userInteractionEnabled: isUserInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation,
                isFavorite: isFavorite
            )
        case let .slider(value, setValue, range, valueText):
            VStack(alignment: .leading, spacing: layout.itemVerticalSpacing) {
                itemTitleLine(
                    dynamicText: valueText(store),
                    showsInfo: showsInfo
                ) {
                    Text(item.id.titleKey.localized)
                        .font(.system(size: layout.itemMainLabelFontSize))
                        .lineLimit(1)
                        // .minimumScaleFactor(0.5)
                }
                SettingsSlider(
                    value: Binding(get: { value(store) }, set: { newValue in
                        setValue(store, newValue)
                        store.markGameProfileItemChanged(item)
                        item.onValueChanged?(store)
                        store.sliderTouchValueChanged(item)
                    }),
                    in: range,
                    isEnabled: isEnabled,
                    isUserInteractionEnabled: isUserInteractionEnabled,
                    onEditingChanged: { editing in
                        store.sliderTouchEditingChanged(item, editing: editing)
                    },
                    onControlResolved: { control in
                        store.registerItemControl(control, for: item.id, isFavorite: isFavorite)
                    },
                    containerWidth: controlContainerWidth
                )
                // .centeredSettingsControl(maxWidth: controlLayoutWidth)
            }
            .settingRow(
                id: item.id,
                store: store,
                enabled: isEnabled,
                userInteractionEnabled: isUserInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation,
                isFavorite: isFavorite
            )
        case let .toggle(value, setValue):
            itemTitleLine(
                dynamicText: item.dynamicText?(store),
                showsInfo: showsInfo
            ) {
                HStack(spacing: layout.switchSpacing) {
                    Text(item.id.titleKey.localized)
                        .font(.system(size: layout.itemMainLabelFontSize))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Spacer(minLength: 0)
                    SettingsToggle(isOn: Binding(get: { value(store) }, set: { newValue in
                        setValue(store, newValue)
                        store.markGameProfileItemChanged(item)
                        item.onValueChanged?(store)
                    }),
                    isEnabled: isEnabled,
                    isUserInteractionEnabled: isUserInteractionEnabled,
                    onControlResolved: { control in
                        store.registerItemControl(control, for: item.id, isFavorite: isFavorite)
                    })
                        .frame(width: layout.switchColumnWidth, alignment: .leading)
                }
            }
            .settingRow(
                id: item.id,
                store: store,
                enabled: isEnabled,
                userInteractionEnabled: isUserInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation,
                isFavorite: isFavorite
            )
        }
    }

    @ViewBuilder
    private func itemTitleLine<Content: View>(
        dynamicText: String?,
        showsInfo: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let hasDynamicText = dynamicText?.isEmpty == false
        let base = content().frame(maxWidth: .infinity, alignment: .leading)

        if showsInfo || hasDynamicText {
            let dynamicWidth = hasDynamicText ? availableDynamicLabelWidth() : nil
            base
                .padding(.trailing, reservedTrailingWidth(dynamicText: dynamicText, dynamicWidth: dynamicWidth))
                .overlay(
                    HStack(alignment: .center, spacing: SettingsItemDecorationMetrics.dynamicToInfoSpacing) {
                        if let dynamicText,
                           !dynamicText.isEmpty,
                           let dynamicWidth {
                            Text(dynamicText)
                                .font(.system(size: layout.itemDynamicLabelFontSize, weight: .medium))
                                .foregroundColor(Color(ThemeManager.appPrimaryColor))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(width: dynamicWidth)
                                .clipped()
                        }
                        if showsInfo {
                            SettingsInfoButtonControl(
                                isGameProfileSetting: item.isGameProfileSetting,
                                action: { store.showInfo(for: item.id, isGameProfileSetting: item.isGameProfileSetting) }
                            )
                            .frame(width: 24, height: 24)
                        }
                    }
                    .padding(
                        .trailing,
                        showsInfo ? SettingsItemDecorationMetrics.infoTrailing
                                : SettingsItemDecorationMetrics.dynamicTrailing
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                )
        } else {
            base
        }
    }

    private func availableDynamicLabelWidth() -> CGFloat? {
        let titleWidth = settingsTitleWidth(item.id.titleKey.localized)
        let showsInfo = (item.hasInfo || item.isGameProfileSetting) && !suppressInfo
        let trailingWidth = showsInfo
            ? SettingsItemDecorationMetrics.dynamicToInfoSpacing
                + SettingsItemDecorationMetrics.estimatedInfoWidth
                + SettingsItemDecorationMetrics.infoTrailing
            : SettingsItemDecorationMetrics.dynamicTrailing
        let availableWidth = max(0, store.contentWidth - 10)
            - titleWidth
            - SettingsItemDecorationMetrics.dynamicLeading
            - trailingWidth
        guard availableWidth >= SettingsItemDecorationMetrics.dynamicMinimumWidth else { return nil }
        return min(SettingsItemDecorationMetrics.dynamicWidth, availableWidth)
    }

    private func reservedTrailingWidth(dynamicText: String?, dynamicWidth: CGFloat?) -> CGFloat {
        guard dynamicText?.isEmpty == false, let dynamicWidth else { return 0 }
        let showsInfo = (item.hasInfo || item.isGameProfileSetting) && !suppressInfo
        let trailingWidth = showsInfo
            ? SettingsItemDecorationMetrics.dynamicToInfoSpacing
                + SettingsItemDecorationMetrics.estimatedInfoWidth
                + SettingsItemDecorationMetrics.infoTrailing
            : SettingsItemDecorationMetrics.dynamicTrailing
        return SettingsItemDecorationMetrics.dynamicLeading + dynamicWidth + trailingWidth
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsFavoriteItemsView: View {
    @ObservedObject var store: SettingsSession
    let controlContainerWidth: CGFloat
    private let layout = SettingsSectionLayout()

    var body: some View {
        VStack(spacing: layout.rowSpacing) {
            ForEach(store.favoriteSettingIDs, id: \.self) { id in
                if store.isVisible(id) {
                    favoriteRow(id)
                }
            }
        }
        .padding(.horizontal, layout.itemHorizontalPadding)
        .padding(.bottom, 40)
    }

    @ViewBuilder
    private func favoriteRow(_ id: SettingsItemID) -> some View {
        ZStack(alignment: .topTrailing) {
            if let item = store.settingsItem(for: id) {
                SettingsCatalogItemView(
                    item: item,
                    store: store,
                    controlContainerWidth: controlContainerWidth,
                    suppressInfo: store.isRemovingFavorites,
                    isFavorite: true
                )
            }

            if store.isRemovingFavorites {
                Button(action: { store.removeFavorite(id) }) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.red)
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.trailing, 4)
            }
        }
        .modifier(SettingsFavoriteDragModifier(id: id, store: store, enabled: !store.isRemovingFavorites))
        .modifier(SettingsBlockInteractionModifier(
            state: store.favoriteItemInteractionState(for: id),
            appliesViewportCulling: enablesSectionHitTestCulling
        ))
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsBlockInteractionModifier: ViewModifier {
    @ObservedObject var state: SettingsBlockInteractionState
    let appliesViewportCulling: Bool

    func body(content: Content) -> some View {
        content.allowsHitTesting(!appliesViewportCulling || state.allowsHitTesting)
    }
}

/// CADisplayLink retains this target; its callback captures the session weakly.
private final class SettingsFavoriteAutoscrollFrameTarget: NSObject {
    let callback: (CADisplayLink) -> Void

    init(callback: @escaping (CADisplayLink) -> Void) {
        self.callback = callback
        super.init()
    }

    @objc func tick(_ link: CADisplayLink) { callback(link) }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsFavoriteDragModifier: ViewModifier {
    let id: SettingsItemID
    @ObservedObject var store: SettingsSession
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(tvOS)
        content
#else
        if enabled {
            content
                .background(SettingsFavoriteLongPressTarget(id: id, store: store, isEnabled: true, isFavoriteRow: true))
                .overlay(
                    Group {
                        if store.draggedFavoriteID != nil {
                            // Reordering targets the whole row, independent of its
                            // disabled controls, UIKit subviews and empty label space.
                            Color.clear
                                .contentShape(Rectangle())
                                .onDrop(
                                    of: [UTType.text.identifier],
                                    delegate: SettingsFavoriteDropDelegate(destination: id, store: store)
                                )
                        }
                    }
                )
        } else {
            content
        }
#endif
    }
}

#if !os(tvOS)
/// Own only the drag source so UIKit supplies a reliable release/cancel callback.
/// Favorite rows retain their SwiftUI drop delegates and reorder behavior.
@available(iOS 14.0, *)
private final class SettingsFavoriteDragSource: NSObject, UIDragInteractionDelegate {
    weak var store: SettingsSession?
    private weak var sourceRow: UIView?
    lazy var interaction = UIDragInteraction(delegate: self)

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let store, let view = interaction.view,
              let (id, row) = store.favoriteDragTarget(at: session.location(in: view), in: view) else { return [] }
        store.stopFavoriteAutoscroll()
        store.draggedFavoriteID = id
        sourceRow = row
        return [UIDragItem(itemProvider: NSItemProvider(object: id.rawValue as NSString))]
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
        guard let view = interaction.view, let row = sourceRow else { return nil }
        let rect = row.convert(row.bounds, to: view)
        guard rect.width > 0, rect.height > 0 else { return nil }
        // Capture rendered pixels rather than a snapshot view of the SwiftUI host.
        // Account for the scroll view's nonzero bounds origin when cropping the row.
        let format = UIGraphicsImageRendererFormat()
        format.scale = view.window?.screen.scale ?? view.contentScaleFactor
        format.opaque = false
        var rendered = false
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            ThemeManager.menuBackgroundColor.setFill()
            context.fill(CGRect(origin: .zero, size: rect.size))
            rendered = view.drawHierarchy(
                in: CGRect(
                    x: view.bounds.minX - rect.minX,
                    y: view.bounds.minY - rect.minY,
                    width: view.bounds.width,
                    height: view.bounds.height
                ),
                afterScreenUpdates: true
            )
        }
        guard rendered else { return nil }
        let snapshot = UIImageView(image: image)
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: snapshot.bounds, cornerRadius: 8)
        return UITargetedDragPreview(
            view: snapshot,
            parameters: parameters,
            target: UIDragPreviewTarget(container: view, center: CGPoint(x: rect.midX, y: rect.midY))
        )
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
        store?.startFavoriteAutoscroll()
        guard let view = interaction.view else { return }
        store?.updateFavoriteAutoscroll(locationInScrollView: session.location(in: view))
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionDidMove session: UIDragSession) {
        guard let view = interaction.view else { return }
        store?.updateFavoriteAutoscroll(locationInScrollView: session.location(in: view))
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, willEndWith operation: UIDropOperation) {
        // Fires on release/cancel, before the ending animation completes.
        store?.stopFavoriteAutoscroll(reason: "drag session willEnd")
        store?.persistDraggedFavoriteOrderIfNeeded()
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
        store?.stopFavoriteAutoscroll(reason: "drag session didEnd")
        store?.draggedFavoriteID = nil
        sourceRow = nil
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: UIDragSession) -> Bool { true }
    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsFavoriteDropDelegate: DropDelegate {
    let destination: SettingsItemID
    let store: SettingsSession

    func dropEntered(info: DropInfo) {
        withAnimation(.easeInOut(duration: 0.12)) {
            store.moveDraggedFavorite(over: destination)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        store.stopFavoriteAutoscroll()
        store.persistDraggedFavoriteOrderIfNeeded()
        store.draggedFavoriteID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        return DropProposal(operation: .move)
    }

}
#endif

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsEmergingHighlightBackground: UIViewRepresentable {
    let isHighlighted: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.cornerRadius = 6
        view.layer.masksToBounds = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let targetColor = isHighlighted ? ThemeManager.appPrimaryColorWithAlpha : UIColor.clear
        guard view.backgroundColor != targetColor else { return }

        UIView.animate(
            withDuration: settingsEmergingHighlightPhaseDuration,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction],
            animations: {
                view.backgroundColor = targetColor
            }
        )
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private struct SettingsLegacyTVOSNavigationHighlightBorder: View {
    let isHighlighted: Bool
    let expandsHorizontally: Bool
    let expandsVertically: Bool
    // Settings rows already sit 5pt inside the menu's scroll viewport. Keep a
    // small 2pt clearance so the expanded stroke and its rounded corners are
    // not clipped by that viewport.
    private let outwardInset: CGFloat = 6

    private var borderColor: Color {
        let alpha: CGFloat = ThemeManager.userInterfaceStyle() == .dark ? 0.85 : 0.93
        return Color(ThemeManager.appPrimaryColor.withAlphaComponent(alpha))
    }

    var body: some View {
        GeometryReader { geometry in
            // Rows need the legacy left-side compensation for their 5pt
            // content inset, but must not expand into the menu's right edge.
            let leftHorizontalOutset = expandsHorizontally ? outwardInset : 0
            let verticalOutset = expandsVertically ? outwardInset : 0
            Group {
                if expandsHorizontally {
                    // Item rows have their own 5pt horizontal inset. Keep
                    // the legacy outward stroke so it aligns with the row
                    // highlight geometry.
                    RoundedRectangle(cornerRadius: 8 + outwardInset)
                        .stroke(isHighlighted ? borderColor : .clear, lineWidth: 4)
                } else {
                    // Section headers have no comparable inset. A centered
                    // stroke would be clipped at the hosting scroll edge.
                    RoundedRectangle(cornerRadius: 8 + outwardInset)
                        .strokeBorder(isHighlighted ? borderColor : .clear, lineWidth: 4)
                }
            }
                .frame(
                    width: geometry.size.width + leftHorizontalOutset,
                    height: geometry.size.height + verticalOutset * 2
                )
                .position(
                    x: geometry.size.width / 2 - leftHorizontalOutset / 2,
                    y: geometry.size.height / 2
                )
        }
        .allowsHitTesting(false)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private struct SettingsNavigationHighlightBackground: View {
    @ObservedObject var state: SettingsNavigationState
    let identifier: String

    private var usesLegacyTVOSBorderHighlight: Bool {
        PublicUtils.isTVOS && !PublicUtils.tvOS26Aavailable
    }

    var body: some View {
        let isHighlighted = state.highlightedID == identifier
        Group {
            if usesLegacyTVOSBorderHighlight {
                SettingsLegacyTVOSNavigationHighlightBorder(
                    isHighlighted: isHighlighted,
                    expandsHorizontally: !identifier.hasPrefix("sectionHeader-"),
                    expandsVertically: !identifier.hasPrefix("sectionHeader-")
                )
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isHighlighted ? Color(ThemeManager.appPrimaryColorWithAlpha) : .clear)
            }
        }
        .allowsHitTesting(false)
    }
}

@available(iOS 13.0, tvOS 13.0, *)
private struct SettingsFavoritePromptHighlightBackground: View {
    let isHighlighted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(isHighlighted ? Color(ThemeManager.appPrimaryColorWithAlpha) : .clear)
            .allowsHitTesting(false)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsScrollViewResolver: UIViewRepresentable {
    weak var store: SettingsSession?
    let onResolve: (UIScrollView?) -> Void
    let onWillBeginDragging: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            store: store,
            onResolve: onResolve,
            onWillBeginDragging: onWillBeginDragging
        )
    }

    func makeUIView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.isUserInteractionEnabled = false
        view.onDidMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            coordinator?.resolve(from: view)
        }
        return view
    }

    func updateUIView(_ view: AttachmentView, context: Context) {
        context.coordinator.store = store
        context.coordinator.onResolve = onResolve
        context.coordinator.onWillBeginDragging = onWillBeginDragging
        context.coordinator.resolveIfNeeded(from: view)
        context.coordinator.updateFavoriteDragSource()
    }

    static func dismantleUIView(_ view: AttachmentView, coordinator: Coordinator) {
        coordinator.detach()
        coordinator.onResolve(nil)
    }

    final class AttachmentView: UIView {
        var onDidMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onDidMoveToWindow?()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, UIScrollViewDelegate {
        weak var store: SettingsSession?
        var onResolve: (UIScrollView?) -> Void
        var onWillBeginDragging: () -> Void
        private weak var resolvedScrollView: UIScrollView?
        private weak var resolvedWindow: UIWindow?
        private weak var originalScrollDelegate: UIScrollViewDelegate?
        private weak var favoriteLongPressInstallView: UIView?
        private weak var scrollPanRecognizer: UIPanGestureRecognizer?
        private var activeFavoriteLongPressID: SettingsItemID?
        private var scrollDidScrollTick = 0
        private var retryScheduled = false
        private var retryCount = 0
#if !os(tvOS)
        private var favoriteDragSource: SettingsFavoriteDragSource?
#endif
        private lazy var favoriteLongPressRecognizer: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(
                target: self,
                action: #selector(handleFavoriteLongPress(_:))
            )
            recognizer.minimumPressDuration = 0.5
            recognizer.allowableMovement = 10
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        init(
            store: SettingsSession?,
            onResolve: @escaping (UIScrollView?) -> Void,
            onWillBeginDragging: @escaping () -> Void
        ) {
            self.store = store
            self.onResolve = onResolve
            self.onWillBeginDragging = onWillBeginDragging
        }

        func resolveIfNeeded(from attachmentView: UIView?) {
            guard let attachmentView else { return }
            if let resolvedScrollView,
               resolvedScrollView.window === attachmentView.window,
               resolvedWindow === attachmentView.window {
                return
            }
            resolve(from: attachmentView)
        }

        func resolve(from attachmentView: UIView?) {
            guard let attachmentView else { return }
            var ancestor = attachmentView.superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    guard resolvedScrollView !== scrollView else { return }
                    detach()
                    resolvedScrollView = scrollView
#if !os(tvOS)
                    // Tapping the top of the settings menu must preserve its scroll position.
                    scrollView.scrollsToTop = false
#endif
                    scrollView.alwaysBounceHorizontal = false
                    scrollView.showsHorizontalScrollIndicator = false
                    scrollView.isDirectionalLockEnabled = true
                    scrollView.panGestureRecognizer.addTarget(
                        self,
                        action: #selector(handleScrollPan(_:))
                    )
                    originalScrollDelegate = scrollView.delegate
                    scrollView.delegate = self
                    scrollPanRecognizer = scrollView.panGestureRecognizer
                    installFavoriteLongPressRecognizer(for: scrollView)
                    resolvedWindow = attachmentView.window
                    retryCount = 0
                    onResolve(scrollView)
                    updateFavoriteDragSource()
                    return
                }
                ancestor = view.superview
            }

            guard attachmentView.window != nil, !retryScheduled, retryCount < 3 else { return }
            retryScheduled = true
            retryCount += 1
            DispatchQueue.main.async { [weak self, weak attachmentView] in
                self?.retryScheduled = false
                self?.resolve(from: attachmentView)
            }
        }

        func updateFavoriteDragSource() {
#if !os(tvOS)
            guard let scrollView = resolvedScrollView, store?.menuMode == .all else {
                if let source = favoriteDragSource {
                    source.interaction.view?.removeInteraction(source.interaction)
                    source.store?.stopFavoriteAutoscroll(reason: "drag source detached")
                }
                favoriteDragSource = nil
                return
            }
            if let source = favoriteDragSource {
                source.store = store
                return
            }
            let source = SettingsFavoriteDragSource()
            source.store = store
            source.interaction.isEnabled = true
            scrollView.addInteraction(source.interaction)
            favoriteDragSource = source
#endif
        }

        func detach() {
#if !os(tvOS)
            if let source = favoriteDragSource {
                source.interaction.view?.removeInteraction(source.interaction)
                source.store?.stopFavoriteAutoscroll(reason: "scroll view detached")
            }
            favoriteDragSource = nil
#endif
            resolvedScrollView?.panGestureRecognizer.removeTarget(
                self,
                action: #selector(handleScrollPan(_:))
            )
            if resolvedScrollView?.delegate === self {
                resolvedScrollView?.delegate = originalScrollDelegate
            }
            originalScrollDelegate = nil
            favoriteLongPressInstallView?.removeGestureRecognizer(favoriteLongPressRecognizer)
            favoriteLongPressInstallView = nil
            scrollPanRecognizer = nil
            resolvedScrollView = nil
            resolvedWindow = nil
            scrollDidScrollTick = 0
        }

        @objc private func handleScrollPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .began else { return }
            onWillBeginDragging()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            originalScrollDelegate?.scrollViewDidScroll?(scrollView)
            if store?.draggedFavoriteID != nil {
                // Native drag autoscroll changes offset through UIScrollView;
                // update the newly visible drop rows immediately.
                store?.updateSectionHitTesting(for: scrollView)
            }
            guard enablesSectionHitTestCulling else { return }
            scrollDidScrollTick += 1
            let scrollIsActive = scrollView.isDragging || scrollView.isDecelerating
            guard scrollDidScrollTick % settingsSectionHitTestScrollTickInterval == 0 else { return }
            if scrollIsActive {
                // store?.updateSectionHitTesting(for: scrollView)
                /*
                store?.suppressContinuousInteractionPreviewsForScrolling()
                store?.cancelContinuousInteractionsForScrolling(force: true)
                */
                store?.suppressContinuousInteractionPreviewsForScrolling()
                if store?.hasContinuousInteractionsToCancelForScrolling == true {
                    store?.cancelContinuousInteractionsForScrolling()
                }
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            originalScrollDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
            if !decelerate {
                scrollViewDidStop(scrollView)
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            originalScrollDelegate?.scrollViewDidEndDecelerating?(scrollView)
            scrollViewDidStop(scrollView)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            originalScrollDelegate?.scrollViewDidEndScrollingAnimation?(scrollView)
            // scrollViewDidStop(scrollView)
        }

        private func scrollViewDidStop(_ scrollView: UIScrollView) {
            store?.updateSectionHitTesting(for: scrollView)
        }

        override func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            return originalScrollDelegate?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if originalScrollDelegate?.responds(to: selector) == true {
                return originalScrollDelegate
            }
            return super.forwardingTarget(for: selector)
        }

        private func installFavoriteLongPressRecognizer(for scrollView: UIScrollView) {
            let target = scrollView.superview ?? scrollView
            guard favoriteLongPressInstallView !== target else { return }
            favoriteLongPressInstallView?.removeGestureRecognizer(favoriteLongPressRecognizer)
            target.addGestureRecognizer(favoriteLongPressRecognizer)
            favoriteLongPressInstallView = target
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === favoriteLongPressRecognizer,
               otherGestureRecognizer === scrollPanRecognizer {
                return false
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === favoriteLongPressRecognizer,
                  store?.isAllSettings == true,
                  store?.isExcludedFavoriteControlTouch(touch.view) == false,
                  let coordinateView = gestureRecognizer.view,
                  store?.isFavoriteSliderThumb(at: touch.location(in: coordinateView), in: coordinateView) == false else {
                activeFavoriteLongPressID = nil
                return false
            }
            activeFavoriteLongPressID = nil
            return true
        }

        @objc private func handleFavoriteLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard let store else { return }
            switch recognizer.state {
            case .began:
                guard let coordinateView = favoriteLongPressInstallView,
                      let target = store.favoriteLongPressTarget(
                        at: recognizer.location(in: coordinateView),
                        in: coordinateView
                      ) else { return }
                activeFavoriteLongPressID = target.id
                store.lockFavoriteLongPressInteraction(for: target.id)
                store.requestAddFavorite(
                    for: target.id,
                    globalAnchorRect: target.view.convert(target.view.bounds, to: nil)
                )
            case .ended, .cancelled, .failed:
                guard let id = activeFavoriteLongPressID else { return }
                store.unlockFavoriteLongPressInteraction(for: id)
                activeFavoriteLongPressID = nil
            default:
                break
            }
        }
    }
}


@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsFavoriteLongPressModifier: ViewModifier {
    let id: SettingsItemID
    @ObservedObject var store: SettingsSession
    @Environment(\.settingsNavigationRowsHidden) private var sectionRowsHidden

    @ViewBuilder
    func body(content: Content) -> some View {
        if store.isAllSettings {
            content
                .background(
                    SettingsFavoriteLongPressTarget(
                        id: id,
                        store: store,
                        isEnabled: !sectionRowsHidden
                    )
                )
        } else {
            content
        }
    }
}


/// The row already owns its SettingsItemID. Keep favorite long-press local to
/// that row instead of asking a global gesture to infer identity from geometry.
@available(iOS 14.0, tvOS 14.0, *)
private struct SettingsFavoriteLongPressTarget: UIViewRepresentable {
    let id: SettingsItemID
    @ObservedObject var store: SettingsSession
    let isEnabled: Bool
    /// A row in the Favorites section rather than in the setting's own section.
    var isFavoriteRow = false

    func makeCoordinator() -> Coordinator {
        Coordinator(id: id, store: store, isFavoriteRow: isFavoriteRow)
    }

    func makeUIView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.isUserInteractionEnabled = false
        view.onDidMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            coordinator?.register(view)
        }
        return view
    }

    func updateUIView(_ view: AttachmentView, context: Context) {
        context.coordinator.id = id
        context.coordinator.store = store
        context.coordinator.isEnabled = isEnabled
        context.coordinator.register(view)
    }

    static func dismantleUIView(_ view: AttachmentView, coordinator: Coordinator) {
        coordinator.unregister(view)
    }

    final class AttachmentView: UIView {
        var onDidMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onDidMoveToWindow?()
        }
    }

    final class Coordinator {
        var id: SettingsItemID
        weak var store: SettingsSession?
        var isEnabled = true
        private weak var registeredView: UIView?
        private weak var registeredWindow: UIWindow?
        private var registeredID: SettingsItemID?
        private var registeredEnabled = true
        let isFavoriteRow: Bool

        init(id: SettingsItemID, store: SettingsSession, isFavoriteRow: Bool) {
            self.id = id
            self.store = store
            self.isFavoriteRow = isFavoriteRow
        }

        func register(_ view: UIView?) {
            guard let view, view.window != nil else { return }
            if registeredView === view,
               registeredWindow === view.window,
               registeredID == id,
               registeredEnabled == isEnabled {
                return
            }
            if let registeredView, let registeredID, registeredID != id {
                store?.unregisterFavoriteLongPressTarget(registeredView, for: registeredID, isFavoriteRow: isFavoriteRow)
            }
            registeredView = view
            registeredWindow = view.window
            registeredID = id
            registeredEnabled = isEnabled
            store?.registerFavoriteLongPressTarget(view, for: id, isEnabled: isEnabled, isFavoriteRow: isFavoriteRow)
        }

        func unregister(_ view: UIView) {
            if registeredView === view {
                store?.unregisterFavoriteLongPressTarget(view, for: registeredID ?? id, isFavoriteRow: isFavoriteRow)
                registeredView = nil
                registeredWindow = nil
                registeredID = nil
            }
        }
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private extension View {
    @ViewBuilder
    func settingsNavigationAnchorPreferenceHandler(store: SettingsSession) -> some View {
        if !usesSwiftUIScroll && store.registersNavigationAnchors {
            onPreferenceChange(SettingsNavigationAnchorPreferenceKey.self) { anchors in
                store.updateNavigationAnchorRects(anchors)
            }
        } else {
            self
        }
    }

    func settingsNavigationMetadata(
        id: String,
        isHidden: Bool = false,
        isEnabled: Bool = true,
        registersAnchor: Bool = true
    ) -> some View {
        modifier(SettingsNavigationRegistration(
            id: id,
            isHidden: isHidden || !isEnabled,
            registersAnchor: registersAnchor
        ))
    }

    @ViewBuilder
    func navigationHighlight(
        identifier: String,
        state: SettingsNavigationState,
        isEnabled: Bool = true
    ) -> some View {
        if isEnabled && state.highlightedID != nil {
            // The legacy tvOS treatment is a stroke which extends beyond the
            // row bounds.  It must be composited above the section drawer and
            // later sibling rows; putting it in `background` lets those views
            // cover the right edge of the stroke.
            if PublicUtils.isTVOS && !PublicUtils.tvOS26Aavailable {
                overlay(SettingsNavigationHighlightBackground(state: state, identifier: identifier))
                    .zIndex(state.highlightedID == identifier ? 1 : 0)
            } else {
                background(SettingsNavigationHighlightBackground(state: state, identifier: identifier))
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func favoritePromptHighlight(id: SettingsItemID, store: SettingsSession) -> some View {
        if store.favoritePromptHighlightedID == id {
            background(SettingsFavoritePromptHighlightBackground(isHighlighted: true))
        } else {
            self
        }
    }

    @ViewBuilder
    func emergingHighlight(_ highlighted: Bool) -> some View {
        background(SettingsEmergingHighlightBackground(isHighlighted: highlighted))
            .cornerRadius(6)
    }

    @ViewBuilder
    func settingsInteractionState(enabled: Bool, userInteractionEnabled: Bool) -> some View {
        if enabled && userInteractionEnabled {
            self
        } else {
            opacity(enabled ? 1 : 0.46)
                .disabled(!enabled)
                .allowsHitTesting(userInteractionEnabled)
        }
    }

    func settingRow(
        identifier: String,
        store: SettingsSession,
        enabled: Bool,
        userInteractionEnabled: Bool = true,
        participatesInControllerNavigation: Bool = true
    ) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .settingsInteractionState(
                enabled: enabled,
                userInteractionEnabled: userInteractionEnabled
            )
            .emergingHighlight(store.emergingHighlightIDs.contains(identifier))
            .navigationHighlight(
                identifier: identifier,
                state: store.navigationState,
                isEnabled: store.showsNavigationHighlight
            )
            .accessibilityIdentifier(identifier)
            .id(identifier)
            .settingsNavigationMetadata(
                id: identifier,
                isEnabled: enabled && participatesInControllerNavigation,
                registersAnchor: store.registersNavigationAnchors
            )
    }

    @ViewBuilder
    func settingRow(
        id: SettingsItemID,
        store: SettingsSession,
        enabled: Bool,
        userInteractionEnabled: Bool = true,
        participatesInControllerNavigation: Bool = true,
        isFavorite: Bool = false
    ) -> some View {
        if isFavorite {
            // The Favorites section row: its own identifier, and the favorite
            // row wrapper supplies the long-press/drag and hit-test state.
            settingRow(
                identifier: store.favoriteRowNavigationID(id),
                store: store,
                enabled: enabled,
                userInteractionEnabled: userInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation
            )
        } else {
            settingRow(
                identifier: id.rawValue,
                store: store,
                enabled: enabled,
                userInteractionEnabled: userInteractionEnabled,
                participatesInControllerNavigation: participatesInControllerNavigation
            )
                .favoritePromptHighlight(id: id, store: store)
                .modifier(SettingsFavoriteLongPressModifier(id: id, store: store))
                .modifier(SettingsBlockInteractionModifier(
                    state: store.blockInteractionState(for: id.rawValue),
                    appliesViewportCulling: enablesSectionHitTestCulling && store.isAllSettings
                ))
        }
    }

    func centeredSettingsControl(maxWidth: CGFloat) -> some View {
        frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}


// MARK: - UIKit shell hosting only

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsViewController {
    var swiftUISettingsStore: SettingsSession? {
        get { objc_getAssociatedObject(self, &settingsSwiftUIStoreAssociationKey) as? SettingsSession }
        set { objc_setAssociatedObject(self, &settingsSwiftUIStoreAssociationKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    private var swiftUISettingsHost: UIViewController? {
        get { objc_getAssociatedObject(self, &settingsSwiftUIHostAssociationKey) as? UIViewController }
        set { objc_setAssociatedObject(self, &settingsSwiftUIHostAssociationKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    @available(iOS 14.0, tvOS 14.0, *)
    @objc func installSwiftUISettingsIfNeeded() {
        guard swiftUISettingsHost == nil else { return }

        view.subviews.forEach { $0.removeFromSuperview() }
        let store = SettingsSession(presentingController: self)
        let host = UIHostingController(rootView: SettingsRootView(store: store))
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = ThemeManager.menuBackgroundColor
        host.view.clipsToBounds = true
        addChild(host)
        view.addSubview(host.view)

        if let scrollView = view as? UIScrollView {
            scrollView.isScrollEnabled = false
#if !os(tvOS)
            scrollView.scrollsToTop = false
#endif
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: scrollView.frameLayoutGuide.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: scrollView.frameLayoutGuide.bottomAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        }
        host.didMove(toParent: self)
        swiftUISettingsStore = store
        swiftUISettingsHost = host
        updateSwiftUIContentInsets()
    }

    @objc func refreshSwiftUISettings() {
        swiftUISettingsStore?.refreshTheme()
        swiftUISettingsHost?.view.backgroundColor = ThemeManager.menuBackgroundColor
        updateSwiftUIContentInsets()
    }

    @objc func refreshSwiftUISettingsTheme() {
        swiftUISettingsStore?.forceRefreshTheme()
        swiftUISettingsHost?.view.backgroundColor = ThemeManager.menuBackgroundColor
        updateSwiftUIContentInsets()
    }

    @objc func reloadSwiftUISettings() {
        swiftUISettingsStore?.reloadFromPersistence()
    }

    @objc func refreshSwiftUISettingsGeometry() {
        swiftUISettingsStore?.refreshResolutionGeometry()
        updateSwiftUIContentInsets()
        swiftUISettingsStore?.refreshSectionHitTestingAfterGeometryChange()
    }
    
    @objc func refreshSectionHitTesting() {
        swiftUISettingsStore?.refreshSectionHitTesting()
    }

    @objc func stopSwiftUISettingsScrollViewImmediately() {
        swiftUISettingsStore?.stopSettingsScrollViewImmediately()
    }

    @objc func persistSwiftUISettings() {
        swiftUISettingsStore?.persistSettings()
    }

    @objc func persistSwiftUIGameProfileSettings() {
        swiftUISettingsStore?.persistGameProfileSettingsIfNeeded()
    }

    @objc func applySwiftUIClosingEffects() {
        swiftUISettingsStore?.applyClosingRuntimeEffects()
    }

    @objc func updateSwiftUISettingsStreamingState(_ expandedInStream: Bool, menuIsOpening: Bool) {
        swiftUISettingsStore?.updateStreamingState(expandedInStream, menuIsOpening: menuIsOpening)
    }

    @objc func setSwiftUISettingsMenuMode(_ rawValue: Int) {
        guard let mode = SettingsMenuMode(rawValue: rawValue) else { return }
        swiftUISettingsStore?.setMenuMode(mode)
        if mode == .all {
            swiftUISettingsStore?.refreshSectionHitTesting()
        }
        if mode == .favorite {
            self.swiftUISettingsStore?.warmUpFavoriteHitTestStateForCurrentScrollPosition()
        }
    }

    @objc func swiftUISettingsMenuModeRawValue() -> Int {
        swiftUISettingsStore?.menuMode.rawValue ?? SettingsMenuMode.all.rawValue
    }
    
    @objc func expandSection(identifier: String) {
        if swiftUISettingsStore?.isSectionExpanded(identifier) == false {
            DispatchQueue.main.async {
                self.swiftUISettingsStore?.toggleSection(identifier: identifier)
            }
        }
    }

    @objc var usesSwiftUISettings: Bool { swiftUISettingsStore != nil }

    private func updateSwiftUIContentInsets() {
        view.layoutIfNeeded()
#if os(tvOS)
        swiftUISettingsStore?.updateContentInsets(
            safeAreaInsets: view.safeAreaInsets,
            viewBounds: view.bounds,
            safeAreaLayoutFrame: view.safeAreaLayoutGuide.layoutFrame
        )
#else
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .unknown
        swiftUISettingsStore?.updateContentInsets(
            safeAreaInsets: view.safeAreaInsets,
            interfaceOrientation: orientation,
            viewBounds: view.bounds,
            safeAreaLayoutFrame: view.safeAreaLayoutGuide.layoutFrame
        )
#endif
    }
}

// MARK: - Stream profiles

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsSession {
    /// The picker value is the selected profile's position in the list.
    var streamProfileOptions: [SettingsPickerOption<Int>] {
        StreamProfileManager.shared.profiles.enumerated().map { index, profile in
            .init(value: index, title: profile.name)
        }
    }

    var streamProfileActionOptions: [SettingsPickerOption<Int>] {
        [
            .init(value: 0, title: "New…".localized),
            .init(value: 1, title: "Edit…".localized)
        ]
    }

    fileprivate func runStreamProfileAction(_ action: Int) {
        itemRegistry.streamProfileActions.value = -1
        switch action {
        case 0: promptNewStreamProfile()
        case 1: editSelectedStreamProfile()
        default: break
        }
    }

    /// Switching profiles saves the rows into the old one, then shows the new one.
    fileprivate func selectStreamProfile(at index: Int, model: SettingsItemModel<Int>) {
        let manager = StreamProfileManager.shared
        let profiles = manager.profiles
        guard profiles.indices.contains(index), index != model.value else { return }
        commitRowsToSelectedStreamProfile()
        model.value = index
        manager.select(index: index)
        applyStreamProfileToRows(profiles[index])
    }

    /// Saves the video rows into the selected profile, keeping its name and id.
    fileprivate func commitRowsToSelectedStreamProfile(resolution: SettingsVideoResolution? = nil) {
        let manager = StreamProfileManager.shared
        manager.select(index: itemRegistry.streamProfile.value)
        guard let selected = manager.selectedProfile else { return }
        var updated = currentVideoSettingsProfile(named: selected.name, resolution: resolution)
        updated.id = selected.id
        if updated != selected { manager.update(updated) }
    }

    /// Shows a profile's values in the video rows. Sets the item models directly
    /// (no user-action side effects such as the bitrate auto-adjust).
    fileprivate func applyStreamProfileToRows(_ profile: StreamProfile) {
        var selection = profile.resolutionSelection
        if selection == nil {
            // Saved before profiles stored the picker choice: match a fixed preset by size.
            let presets: [(Int, Int, Int)] = [(0, 1280, 720), (1, 1920, 1080), (2, 3840, 2160)]
            selection = presets.first { preset in
                (profile.width == preset.1 && profile.height == preset.2)
                    || (profile.width == preset.2 && profile.height == preset.1)
            }?.0 ?? 5
        }
        if let selection, (0...4).contains(selection) {
            itemRegistry.resolution.value = selection
            itemRegistry.usesCustomResolution.value = false
            lastPresetResolution = selection
        } else {
            customWidth = max(profile.width, 256)
            customHeight = max(profile.height, 256)
            itemRegistry.usesCustomResolution.value = true
        }
        itemRegistry.frameRate.value = profile.framerate > 0 ? profile.framerate : 60
        setBitrateSliderPosition(Double(settingsBitrateIndex(for: Double(profile.bitrateKbps))))
        let supportsHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        itemRegistry.codec.value = profile.preferredCodec == 0
            ? (supportsHEVC ? VideoCodec.hevc.rawValue : VideoCodec.h264.rawValue)
            : Int(profile.preferredCodec)
        itemRegistry.hdr.value = profile.enableHdr
        sanitizeState()
    }

    /// Re-reads the list after profiles change, so the picker shows it.
    private func refreshStreamProfilePicker() {
        let manager = StreamProfileManager.shared
        itemRegistry.streamProfile.value = manager.selectedIndex
        objectWillChange.send()
    }

    private func currentVideoSettingsProfile(named name: String,
                                             resolution: SettingsVideoResolution? = nil) -> StreamProfile {
        let resolution = resolution ?? resolveVideoResolution()
        return StreamProfileManager.shared.makeProfile(
            name: name,
            width: Int(resolution.presetDimensions.width),
            height: Int(resolution.presetDimensions.height),
            framerate: itemRegistry.frameRate.value,
            bitrateKbps: Int(itemRegistry.bitrate.value.rounded()),
            preferredCodec: Int32(itemRegistry.codec.value),
            enableHdr: itemRegistry.hdr.value,
            resolutionSelection: resolution.selection
        )
    }

    private func presentStreamProfileAlert(_ alert: UIAlertController) {
        guard let presenter = presentingController else { return }
        presenter.present(alert, animated: true)
    }

    /// New copies the selected profile (with the rows' current values) and selects it.
    private func promptNewStreamProfile() {
        let alert = UIAlertController(
            title: "New Profile".localized,
            message: "Starts as a copy of the selected profile. Change its video settings below.".localized,
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "Name, e.g. Home Wi-Fi".localized
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "Create".localized, style: .default) { [weak self] _ in
            guard let self else { return }
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            self.commitRowsToSelectedStreamProfile()
            let manager = StreamProfileManager.shared
            let profile = self.currentVideoSettingsProfile(named: name.isEmpty ? "Profile".localized : name)
            manager.add(profile)
            manager.select(index: manager.profiles.count - 1)
            self.refreshStreamProfilePicker()
        })
        presentStreamProfileAlert(alert)
    }

    /// Edit offers Rename and, unless it's the last profile, Delete.
    private func editSelectedStreamProfile() {
        commitRowsToSelectedStreamProfile()
        let manager = StreamProfileManager.shared
        guard let profile = manager.selectedProfile else { return }
        let alert = UIAlertController(title: profile.name, message: StreamProfileManager.summary(profile), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Rename".localized, style: .default) { [weak self] _ in
            self?.renameStreamProfile(profile)
        })
        if manager.profiles.count > 1 {
            alert.addAction(UIAlertAction(title: "Delete".localized, style: .destructive) { [weak self] _ in
                guard let self else { return }
                manager.delete(id: profile.id)
                self.refreshStreamProfilePicker()
                if let selected = manager.selectedProfile { self.applyStreamProfileToRows(selected) }
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        presentStreamProfileAlert(alert)
    }

    private func renameStreamProfile(_ profile: StreamProfile) {
        let alert = UIAlertController(title: "Rename Profile".localized, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = profile.name
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
        alert.addAction(UIAlertAction(title: "Save".localized, style: .default) { [weak self] _ in
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { return }
            let manager = StreamProfileManager.shared
            guard var updated = manager.profiles.first(where: { $0.id == profile.id }) else { return }
            updated.name = name
            manager.update(updated)
            self?.refreshStreamProfilePicker()
        })
        presentStreamProfileAlert(alert)
    }
}

// MARK: - Color themes

@available(iOS 13.0, tvOS 13.0, *)
extension SettingsSession {
    /// The picker value is the selected theme's raw value (Moonbeam is 0).
    static var colorThemePickerValue: Int {
        ColorThemeManager.selectedTheme.rawValue
    }

    var colorThemeMenuSections: [SettingsMenuSection] {
        func options(_ themes: [ColorTheme]) -> [SettingsPickerOption<Int>] {
            themes.map { .init(value: $0.rawValue, title: $0.name) }
        }
        return [
            SettingsMenuSection(title: nil, options: [
                .init(value: ColorTheme.moonbeam.rawValue, title: ColorTheme.moonbeam.name),
                .init(value: ColorTheme.autoHolidays.rawValue, title: "Auto Holidays".localized)
            ]),
            SettingsMenuSection(title: "Colors".localized, options: options(ColorTheme.colors)),
            SettingsMenuSection(title: "Holidays".localized, options: options(ColorTheme.holidays))
        ]
    }

    /// Every theme in menu order (controller navigation cycles through these).
    var colorThemeOptions: [SettingsPickerOption<Int>] {
        colorThemeMenuSections.flatMap(\.options)
    }

    fileprivate func colorThemePickerChanged(_ value: Int) {
        ColorThemeManager.selectedTheme = ColorTheme(rawValue: value) ?? .moonbeam // applies immediately
        itemRegistry.colorTheme.value = SettingsSession.colorThemePickerValue
    }
}

