//
//  ControllerUtil.swift
//  Moonbeam
//
//  Created by True砖家 on 2025/11/19.
//  Copyright © 2025 True砖家 on Bilibili. All rights reserved.
//


import GameController
import Combine
import CoreGraphics
import Foundation
#if os(iOS) && !VOIDLINK_PREVIEW
import SwiftUI
import UIKit
#endif

@objc enum ControllerElementType: Int {
    case button
    case stick
    case stickAxis
    case touchpad
    case cluster
    case undefined
}

@objc enum ControllerElementPosition: Int {
    case left
    case right
    case middle
    case undefined
}

@objc enum ControllerElement: Int32 {
    // Face buttons
    case a = 0x1000
    case b = 0x2000
    case x = 0x4000
    case y = 0x8000
    
    // DPad
    case dpadUp    = 0x0001
    case dpadDown  = 0x0002
    case dpadLeft  = 0x0004
    case dpadRight = 0x0008
    
    // Shoulder
    case leftShoulder  = 0x0100
    case rightShoulder = 0x0200
    
    // Stick click
    case leftStickButton  = 0x0040
    case rightStickButton = 0x0080
    
    // Menu/Back/Special
    case start    = 0x0010 // PLAY_FLAG
    case select    = 0x0020 // BACK_FLAG
    case special = 0x0400
    
    // Extended buttons (Sunshine only)
    case paddle1  = 0x010000
    case paddle2  = 0x020000
    case paddle3  = 0x040000
    case paddle4  = 0x080000
    case touchpadButton = 0x100000
    case misc     = 0x200000
    
    case leftTrigger  = 0x400000
    case rightTrigger = 0x800000
    
    case leftStick = 0x800010
    case leftStickX = 0x80011
    case leftStickY = 0x800012
    case rightStick = 0x800020
    case rightStickX = 0x800021
    case rightStickY = 0x800022
    
    case dpad = 0x800013
    case abxy = 0x800023

    case null = 0xFFFFFF

    var displayName: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .x: return "X"
        case .y: return "Y"

        case .dpadUp: return "DPadU".localized
        case .dpadDown: return "DPadD".localized
        case .dpadLeft: return "DPadL".localized
        case .dpadRight: return "DPadR".localized

        case .leftShoulder: return "LB"
        case .rightShoulder: return "RB"

        case .leftStickButton: return "LS"
        case .rightStickButton: return "RS"

        case .start: return "Start"
        case .select: return "Select"
        case .special: return "Home"

        case .paddle1: return "Paddle1".localized
        case .paddle2: return "Paddle2".localized
        case .paddle3: return "Paddle3".localized
        case .paddle4: return "Paddle4".localized
        case .touchpadButton: return "TouchBtn".localized
        case .misc: return "Misc"

        case .leftTrigger: return "LT"
        case .rightTrigger: return "RT"

        case .leftStick: return "LStick".localized
        case .leftStickX: return "LStickX".localized
        case .leftStickY: return "LStickY".localized
        case .rightStick: return "RStick".localized
        case .rightStickX: return "RStickX".localized
        case .rightStickY: return "RStickY".localized
            
        case .dpad: return "DPad".localized
        case .abxy: return "ABXY".localized

        case .null: return "Null".localized
        }
    }
    
    var symbol: String {
        switch self {
        case .dpadUp:
            if #available(iOS 15.0, *) {return "dpad.up.filled"}
            else {return ""}
        case .dpadDown:
            if #available(iOS 15.0, *) {return "dpad.down.filled"}
            else {return ""}
        case .dpadLeft:
            if #available(iOS 15.0, *) {return "dpad.left.filled"}
            else {return ""}
        case .dpadRight:
            if #available(iOS 15.0, *) {return "dpad.right.filled"}
            else {return ""}
        case .dpad:
            if #available(iOS 14.0, *) {return "dpad"}
            else {return ""}
        case .a:
            if #available(iOS 15.0, *) {return "circle.grid.cross.down.filled"}
            else {return ""}
        case .b:
            if #available(iOS 15.0, *) {return "circle.grid.cross.right.filled"}
            else {return ""}
        case .x:
            if #available(iOS 15.0, *) {return "circle.grid.cross.left.filled"}
            else {return ""}
        case .y:
            if #available(iOS 15.0, *) {return "circle.grid.cross.up.filled"}
            else {return ""}
        case .abxy:
            if #available(iOS 14.0, *) {return "circle.grid.cross"}
            else {return ""}

        default: return ""
        }
    }
    
    var type: ControllerElementType {
        switch self {
        case .a: return .button
        case .b: return .button
        case .x: return .button
        case .y: return .button

        case .dpadUp: return .button
        case .dpadDown: return .button
        case .dpadLeft: return .button
        case .dpadRight: return .button

        case .leftShoulder: return .button
        case .rightShoulder: return .button

        case .leftStickButton: return .button
        case .rightStickButton: return .button

        case .start: return .button
        case .select: return .button
        case .special: return .button

        case .paddle1: return .button
        case .paddle2: return .button
        case .paddle3: return .button
        case .paddle4: return .button
        case .touchpadButton: return .button
        case .misc: return .button

        case .leftTrigger: return .button
        case .rightTrigger: return .button

        case .leftStick: return .stick
        case .leftStickX: return .stickAxis
        case .leftStickY: return .stickAxis
        case .rightStick: return .stick
        case .rightStickX: return .stickAxis
        case .rightStickY: return .stickAxis
        
        case .dpad: return .cluster
        case .abxy: return .cluster

        case .null: return .undefined
        }
    }
    
    var position: ControllerElementPosition {
        switch self {
        case .a: return .right
        case .b: return .right
        case .x: return .right
        case .y: return .right

        case .dpadUp: return .left
        case .dpadDown: return .left
        case .dpadLeft: return .left
        case .dpadRight: return .left

        case .leftShoulder: return .left
        case .rightShoulder: return .right

        case .leftStickButton: return .left
        case .rightStickButton: return .right

        case .start: return .right
        case .select: return .left
        case .special: return .undefined

        case .paddle1: return .right
        case .paddle2: return .right
        case .paddle3: return .left
        case .paddle4: return .left
        case .touchpadButton: return .middle
        case .misc: return .undefined

        case .leftTrigger: return .left
        case .rightTrigger: return .right

        case .leftStick: return .left
        case .leftStickX: return .left
        case .leftStickY: return .left
        case .rightStick: return .right
        case .rightStickX: return .right
        case .rightStickY: return .right
            
        case .abxy: return .right
        case .dpad: return .left

        case .null: return .undefined
        }
    }
}

@objc enum ControllerEmulation: UInt8 {
    case xbox = 0x01 // LI_CTYPE_XBOX
    case ps = 0x02 // LI_CTYPE_PS
    case xboxAndPs = 0x00 // LI_CTYPE_UNKNOWN
}

@objc enum ControllerHardware: UInt8 {
    case generic
    case g8PlusMFi
    case razerKishi
}

@objc protocol ControllerUtilDelegate: AnyObject {
    func isStreaming() -> Bool
    func isInAppView() -> Bool
}

@objc class ControllerUtil: NSObject {
    @objc static weak var delegate: ControllerUtilDelegate?

#if !VOIDLINK_PREVIEW
    @objc static func hasControllerAccelerometer(_ controller: GCController) -> Bool {
        guard let motion = controller.motion else { return false }

        if #available(iOS 14.0, tvOS 14.0, *) {
            if motion.hasGravityAndUserAcceleration {
                return true
            }
            
            if controller.extendedGamepad is GCDualShockGamepad {
                return true
            }
            
            if #available(iOS 14.5, tvOS 14.5, *) {
                if controller.extendedGamepad is GCDualSenseGamepad {
                    return true
                }
            }
        }

        return false
    }
    
#endif
    
    static private let stickMaxOffset:CGFloat = 0x7FFE
    @objc static var navigationActionTriggered:Bool = false
    @objc static private(set) var navigationActionTriggeredPrivate:Bool = false
    
    @objc static func listen(
        controller: GCController,
        swapABXY: Bool,
        handler: @escaping (_ elementDict: NSDictionary,
                            _ gamepad: GCExtendedGamepad,
                            _ element: GCControllerElement) -> Void
    ) {
        guard let gamepad = controller.extendedGamepad else { return }
        
        // Element map for the handler
        var tempMap: [NSNumber: GCControllerElement] = [:]
        let swiftMap = buildMapping(for: controller, swapABXY: swapABXY)
        for (button, input) in swiftMap {
            tempMap[NSNumber(value: button.rawValue)] = input
        }
        let elementDict = tempMap as NSDictionary
        
        // One valueChangedHandler for the whole gamepad
                
        gamepad.valueChangedHandler = { gamepad, element in
            handler(elementDict, gamepad, element)
#if !os(tvOS)
            if #available(iOS 13.0, *) {
                // print("controller.playerIndex \(controller.playerIndex)")
                if controller.playerIndex == .index1 {
                    GamepadOverlayStateCenter.shared.publish(snapshot: GamepadOverlaySnapshot(gamepad: gamepad))
                }
            }
#endif
        }
    }
    
    // MARK: - Button mapping
    static func buildMapping(for controller: GCController, swapABXY:Bool)
    -> [ControllerElement : GCControllerElement]
    {
        var result: [ControllerElement : GCControllerElement] = [:]
        ControllerUtil.swapABXY = swapABXY
        
        if let pad = controller.extendedGamepad {
            // Face buttons
            if swapABXY {
                result[.a] = pad.buttonB
                result[.b] = pad.buttonA
                result[.x] = pad.buttonY
                result[.y] = pad.buttonX
            }
            else{
                result[.a] = pad.buttonA
                result[.b] = pad.buttonB
                result[.x] = pad.buttonX
                result[.y] = pad.buttonY
            }
            
            // Shoulders & triggers
            result[.leftShoulder]  = pad.leftShoulder
            result[.rightShoulder] = pad.rightShoulder
            result[.leftTrigger]   = pad.leftTrigger
            result[.rightTrigger]  = pad.rightTrigger

            // Stick buttons
            if #available(iOS 12.1, *) {
                result[.leftStickButton]  = pad.leftThumbstickButton
                result[.rightStickButton] = pad.rightThumbstickButton
            }
            
            // DPad
            result[.dpadUp]    = pad.dpad.up
            result[.dpadDown]  = pad.dpad.down
            result[.dpadLeft]  = pad.dpad.left
            result[.dpadRight] = pad.dpad.right
            
            // Sticks
            result[.leftStick] = pad.leftThumbstick
            result[.leftStickX] = pad.leftThumbstick.xAxis
            result[.leftStickY] = pad.leftThumbstick.yAxis
            result[.rightStick] = pad.rightThumbstick
            result[.rightStickX] = pad.rightThumbstick.xAxis
            result[.rightStickY] = pad.rightThumbstick.yAxis
            

            // Menu / Options / Share
            if #available(iOS 13.0, *) {
                result[.start] = pad.buttonMenu
                if let options = pad.buttonOptions { result[.select] = options }
            }
            
            if #available(iOS 14.0, tvOS 14.0, *) {
                if let home = pad.buttonHome {
                    result[.special] = home
                }
                
                if let controller = pad.controller {
                    let profile = controller.physicalInputProfile
                    if let paddle1 = profile.buttons[GCInputXboxPaddleOne] {
                        result[.paddle1] = paddle1
                    }
                    if let paddle2 = profile.buttons[GCInputXboxPaddleTwo] {
                        result[.paddle2] = paddle2
                    }
                    if let paddle3 = profile.buttons[GCInputXboxPaddleThree] {
                        result[.paddle3] = paddle3
                    }
                    if let paddle4 = profile.buttons[GCInputXboxPaddleFour] {
                        result[.paddle4] = paddle4
                    }
                    if let touchpadBtn = profile.buttons[GCInputDualShockTouchpadButton] {
                        result[.touchpadButton] = touchpadBtn
                    }
                    if #available(iOS 15.0, tvOS 15.0, *) {
                        if let share = profile.buttons[GCInputButtonShare] {
                            result[.misc] = share
                        }
                    }
                }
            }
        }
        
        if controller === primaryGCController {ControllerUtil.primaryControllerElementMap = result}
        
        return result
    }
    
    @objc static var activeStreamingGCControllers:NSMutableSet = NSMutableSet()
    
    @objc static var swapABXY:Bool = false
    
    @objc static var gamepadArrivalReported: Bool = false
    
    @objc static func string(for element: ControllerElement) -> String {
        return element.displayName
    }
    
    @objc static func position(for element: ControllerElement) -> ControllerElementPosition {
        return element.position
    }


    // MARK: - primary controller section
    
    private static var connectObserver: NSObjectProtocol?
    private static var disconnectObserver: NSObjectProtocol?
    
    @objc static weak var primaryGCController: GCController?
    static var primaryControllerElementMap: [ControllerElement : GCControllerElement]?
    private static var primaryControllerAxisStates: [ControllerElement : ComparisonResult] = [:]

    @objc static func installControllerObserversIfNeeded() {
        guard connectObserver == nil, disconnectObserver == nil else { return }
        
        if GCController.controllers().first(where: { $0.extendedGamepad != nil }) != nil {
            preparePrimaryController()
        }
        
        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { notification in
            guard let controller = notification.object as? GCController else {return}
            
            if controller.extendedGamepad != nil {
                preparePrimaryController()
            }
            
            if PublicUtils.isTVOS {
                prepareSideController()
            }
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { notification in
            preparePrimaryController()
        }
    }

    @objc static func removeControllerObservers() {
        if let connectObserver {
            NotificationCenter.default.removeObserver(connectObserver)
            self.connectObserver = nil
        }

        if let disconnectObserver {
            NotificationCenter.default.removeObserver(disconnectObserver)
            self.disconnectObserver = nil
        }
    }
    
    @objc static func disableSysGestures(_ controller: GCController?){
        if let controller = controller {
            if #available(iOS 14.0, *) {
                for element in controller.physicalInputProfile.allElements {
                    element.preferredSystemGestureState = .disabled
                }
            }
        }
    }

    private static func preparePrimaryController() {
        guard let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil }) else {
            stopListeningPrimaryController()
            ControllerUtil.primaryGCController = nil
            if #available(iOS 13.0, *) {
                ControllerNavigator.stop()
            }
            
            if PublicUtils.isTVOS {
                handleGameControllerRequiredTip(in: ControllerUtil.delegate as? UIViewController)
            }
            
            return
        }
        
        /*
        if PublicUtils.isTVOS {
            guard GCController.controllers().count == 1
                    || GCController.controllers().count == 2 else { return }
        }
        else {
            guard GCController.controllers().count == 1 else { return }
        } */
        
        guard GCController.controllers().filter({$0.extendedGamepad != nil}).count == 1 else {return}
        
        if let mainFrameVC = delegate as? MainFrameViewController {
            let vc = mainFrameVC.isStreaming() ? StreamFrameViewController.sharedInstance() : mainFrameVC
            GenericUtils.handleFirstGamepadConnection(in: vc, with: controller) {
                setGCControllerToPrimary(controller)
                return
            }
        }
        
        setGCControllerToPrimary(controller)
    }
    
    private static func prepareSideController() {
#if os(tvOS)
        
        for controller in GCController.controllers() {
            if let gamepad = controller.microGamepad, controller.extendedGamepad == nil {
                disableSysGestures(controller)
                
                gamepad.buttonMenu.pressedChangedHandler = { [weak controller] _, _, pressed in
                    guard !pressed, let controller else { return }
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(
                            name: .VoidLinkTvOSRemoteMenuTapped,
                            object: controller
                        )
                    }
                }

                gamepad.buttonX.pressedChangedHandler = { [weak controller] _, _, pressed in
                    guard !pressed, let controller else { return }
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(
                            name: .VoidLinkTvOSRemotePlayPauseTapped,
                            object: controller
                        )
                    }
                }
                
                return
            }
        }
        

#endif
    }
    
    static func setGCControllerToPrimary(_ controller: GCController) {
        primaryGCController = controller
        _ = buildMapping(for: controller, swapABXY: false)
        disableSysGestures(controller)
        
        if #available(iOS 13.0, *) {
            if ControllerNavigator.enabled {
                ControllerNavigator.start()
                GamepadNavigationIllustrationHud.updateNavigationElements(ControllerNavigator.uiNavigationDelegate?.getNavigationElements() ?? [])
                ControllerNavigator.restoreUINavigationHighlight()
            }
        }
    }

    @objc static func stopListeningPrimaryController(stopListenToRadialMenuButton: Bool = false) {
        guard let primaryControllerButtonMap = primaryControllerElementMap else { return }
        for gcElement in primaryControllerButtonMap.values {
            if let gcButton = gcElement as? GCControllerButtonInput {
                if #available(iOS 13.0, *) {
                    if !stopListenToRadialMenuButton, gcButton === primaryControllerButtonMap[ControllerNavigator.radialMenuButton] as? GCControllerButtonInput {continue}
                }
                gcButton.pressedChangedHandler = nil
            }
            if let gcStick = gcElement as? GCControllerDirectionPad {
                gcStick.valueChangedHandler = nil
            }
            if let gcAxis = gcElement as? GCControllerAxisInput {
                gcAxis.valueChangedHandler = nil
            }
        }
        primaryControllerAxisStates.removeAll()
        primaryGCController?.extendedGamepad?.valueChangedHandler = nil
    }
    
    @objc static func listenPrimaryControllerButton(_ button: ControllerElement, ignoreSwapABXY: Bool = true, handler: @escaping (_ pressed: Bool) -> Void){
        if var elementMap = ControllerUtil.primaryControllerElementMap {
            if ignoreSwapABXY {
                elementMap[.a] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonA
                elementMap[.b] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonB
                elementMap[.x] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonX
                elementMap[.y] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonY
            }
            if let gcButton = elementMap[button] as? GCControllerButtonInput {
                gcButton.pressedChangedHandler = { _, _, pressed in
                    handler(pressed)
                }
            }
        }
    }
    
    @objc static func clearPrimaryControllerButtonHandler(_ button: ControllerElement, ignoreSwapABXY: Bool = true){
        if var elementMap = ControllerUtil.primaryControllerElementMap {
            if ignoreSwapABXY {
                elementMap[.a] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonA
                elementMap[.b] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonB
                elementMap[.x] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonX
                elementMap[.y] = ControllerUtil.primaryGCController?.extendedGamepad?.buttonY
            }
            if let gcButton = elementMap[button] as? GCControllerButtonInput {
                gcButton.pressedChangedHandler = nil
            }
        }
    }
    
    @objc static func listenPrimaryControllerStick(_ stick: ControllerElement, handler: @escaping (_ offsetVector: CGVector) -> Void){
        if let elementMap = ControllerUtil.primaryControllerElementMap {
            if let gcStick = elementMap[stick] as? GCControllerDirectionPad {
                gcStick.valueChangedHandler = { _, xValue, yValue in
                    handler(CGVector(dx: CGFloat(xValue), dy: CGFloat(yValue)))
                }
            }
        }
    }
    
    @objc static func clearPrimaryControllerStickHandler(_ stick: ControllerElement){
        if let elementMap = ControllerUtil.primaryControllerElementMap {
            if let gcStick = elementMap[stick] as? GCControllerDirectionPad {
                gcStick.valueChangedHandler = nil
            }
        }
    }

    @objc static func listenPrimaryControllerStickAxis(_ stickAxis: ControllerElement, threshold: CGFloat, handler: @escaping (_ state: ComparisonResult) -> Void) {
        guard threshold > 0 else { return }
        guard let elementMap = ControllerUtil.primaryControllerElementMap,
              let gcAxis = elementMap[stickAxis] as? GCControllerAxisInput else { return }

        primaryControllerAxisStates[stickAxis] = stickAxisState(for: CGFloat(gcAxis.value), threshold: threshold)
        gcAxis.valueChangedHandler = { _, value in
            let newState = stickAxisState(for: CGFloat(value), threshold: threshold)
            let previousState = primaryControllerAxisStates[stickAxis] ?? .orderedSame
            guard newState != previousState else { return }

            primaryControllerAxisStates[stickAxis] = newState
            handler(newState)
        }
    }

    private static func stickAxisState(for value: CGFloat, threshold: CGFloat) -> ComparisonResult {
        if value > threshold {
            return .orderedDescending
        }

        if value < -threshold {
            return .orderedAscending
        }

        return .orderedSame
    }

    
    

    // MARK: - adaptive triggers

    // Adaptive trigger fixes
    // Originally contributed by sirius128@github (2026/9/14)
    // Copyright © 2026 sirius128@github
    // Licensed under GPL-3.0

    private enum AdaptiveTriggerMode {
        case unsupported, off, feedback, positionalFeedback, weapon, slopeFeedback, vibration, positionalVibration
    }

    private struct AdaptiveTriggerEffect {
        var mode: AdaptiveTriggerMode = .unsupported
        var startPosition: Float = 0
        var endPosition: Float = 0
        var startStrength: Float = 0
        var endStrength: Float = 0
        var frequency: Float = 0
        var positionalStrength = Array(repeating: Float(0), count: 10)
    }

    private static func clamp01(_ value: Float) -> Float { max(0, min(1, value)) }
    private static func stepPosition(_ step: Int, count: Int) -> Float {
        clamp01(Float(step) / Float(count - 1))
    }
    private static func byteScale(_ value: UInt8) -> Float { stepPosition(Int(value), count: 256) }
    private static func zonePosition(_ zone: Int) -> Float { stepPosition(zone, count: 10) }

    private static func zoneMask(_ bytes: [UInt8]) -> UInt16 {
        (UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)) & 0x03ff
    }
    private static func firstZone(_ mask: UInt16) -> Int? {
        mask == 0 ? nil : mask.trailingZeroBitCount
    }
    private static func lastZone(_ mask: UInt16) -> Int? {
        mask == 0 ? nil : 15 - mask.leadingZeroBitCount
    }
    private static func setSpan(_ effect: inout AdaptiveTriggerEffect, first: Int?, last: Int?, count: Int) {
        let start = max(0, min(first ?? 0, count - 2))
        let end = max(start + 1, min(last ?? (start + 1), count - 1))
        effect.startPosition = stepPosition(start, count: count)
        effect.endPosition = stepPosition(end, count: count)
    }

    private static func decodeZoned(_ bytes: [UInt8], mode: AdaptiveTriggerMode) -> AdaptiveTriggerEffect {
        var effect = AdaptiveTriggerEffect(mode: mode)
        let mask = zoneMask(bytes)
        let packed = UInt32(bytes[2]) | (UInt32(bytes[3]) << 8) |
            (UInt32(bytes[4]) << 16) | (UInt32(bytes[5]) << 24)
        for zone in 0..<10 where mask & (1 << zone) != 0 {
            let strength = clamp01(Float(((packed >> (3 * zone)) & 7) + 1) / 8)
            effect.positionalStrength[zone] = strength
            effect.startStrength = max(effect.startStrength, strength)
        }
        effect.startPosition = zonePosition(firstZone(mask) ?? 0)
        return effect
    }

    private static func decode(type: UInt8, bytes: [UInt8]) -> AdaptiveTriggerEffect {
        var effect = AdaptiveTriggerEffect()
        switch type {
        case 0x00, 0x05:
            effect.mode = .off
        case 0x01, 0x11:
            effect.mode = .feedback
            effect.startPosition = byteScale(bytes[0])
            effect.startStrength = type == 0x01 ? byteScale(bytes[1]) : clamp01(Float(bytes[1]) / 10)
        case 0x02, 0x12:
            effect.mode = .weapon
            setSpan(&effect, first: Int(bytes[0]), last: Int(bytes[1]), count: 256)
            effect.startStrength = type == 0x02 ? byteScale(bytes[2]) : clamp01(Float(bytes[2]) / 10)
        case 0x06:
            effect.mode = .vibration
            effect.frequency = clamp01(Float(bytes[0]) / 255)
            effect.startStrength = byteScale(bytes[1])
            effect.startPosition = byteScale(bytes[2])
        case 0x21:
            effect = decodeZoned(bytes, mode: .positionalFeedback)
        case 0x26:
            effect = decodeZoned(bytes, mode: .positionalVibration)
            effect.frequency = clamp01(Float(bytes[8]) / 255)
        case 0x25:
            effect.mode = .weapon
            setSpan(&effect, first: firstZone(zoneMask(bytes)), last: lastZone(zoneMask(bytes)), count: 10)
            effect.startStrength = Float((bytes[2] & 7) + 1) / 8
        case 0x22:
            effect.mode = .slopeFeedback
            setSpan(&effect, first: firstZone(zoneMask(bytes)), last: lastZone(zoneMask(bytes)), count: 10)
            effect.startStrength = Float((bytes[2] & 7) + 1) / 8
            effect.endStrength = Float(((bytes[2] >> 3) & 7) + 1) / 8
        case 0x23, 0x27:
            effect.mode = .vibration
            effect.startPosition = zonePosition(firstZone(zoneMask(bytes)) ?? 0)
            effect.startStrength = type == 0x23 ? 0.5 :
                clamp01(Float(max(bytes[2] & 7, (bytes[2] >> 3) & 7)) / 7)
            effect.frequency = clamp01(Float(bytes[3]) / 255)
        default:
            effect.mode = .off
        }

        switch effect.mode {
        case .vibration, .positionalVibration:
            if effect.frequency <= 0 || max(effect.startStrength, effect.endStrength) <= 0 { effect.mode = .off }
        case .feedback, .positionalFeedback, .weapon, .slopeFeedback:
            if max(effect.startStrength, effect.endStrength) <= 0 { effect.mode = .off }
        default:
            break
        }
        return effect
    }

    @available(iOS 14.5, tvOS 14.5, *)
    @objc static func applyAdaptiveTrigger(_ trigger: GCDualSenseAdaptiveTrigger, type: UInt8, payload: Data) {
        let bytes = Array(payload)
        guard bytes.count >= 10 else { trigger.setModeOff(); return }

        var effect = decode(type: type, bytes: bytes)
        if #available(iOS 15.4, tvOS 15.4, *) {
        } else {
            switch effect.mode {
            case .positionalFeedback: effect.mode = .feedback
            case .positionalVibration: effect.mode = .vibration
            case .slopeFeedback:
                effect.startStrength = max(effect.startStrength, effect.endStrength)
                effect.mode = .weapon
            default: break
            }
        }

        switch effect.mode {
        case .off, .unsupported:
            trigger.setModeOff()
        case .feedback:
            trigger.setModeFeedbackWithStartPosition(effect.startPosition, resistiveStrength: effect.startStrength)
        case .weapon:
            trigger.setModeWeaponWithStartPosition(effect.startPosition, endPosition: effect.endPosition,
                                                   resistiveStrength: effect.startStrength)
        case .vibration:
            trigger.setModeVibrationWithStartPosition(effect.startPosition, amplitude: effect.startStrength,
                                                      frequency: effect.frequency)
        case .positionalFeedback:
            if #available(iOS 15.4, tvOS 15.4, *) {
                let values = GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths(values: (
                    effect.positionalStrength[0], effect.positionalStrength[1], effect.positionalStrength[2],
                    effect.positionalStrength[3], effect.positionalStrength[4], effect.positionalStrength[5],
                    effect.positionalStrength[6], effect.positionalStrength[7], effect.positionalStrength[8],
                    effect.positionalStrength[9]
                ))
                trigger.setModeFeedback(resistiveStrengths: values)
            }
        case .positionalVibration:
            if #available(iOS 15.4, tvOS 15.4, *) {
                let values = GCDualSenseAdaptiveTrigger.PositionalAmplitudes(values: (
                    effect.positionalStrength[0], effect.positionalStrength[1], effect.positionalStrength[2],
                    effect.positionalStrength[3], effect.positionalStrength[4], effect.positionalStrength[5],
                    effect.positionalStrength[6], effect.positionalStrength[7], effect.positionalStrength[8],
                    effect.positionalStrength[9]
                ))
                trigger.setModeVibration(amplitudes: values, frequency: effect.frequency)
            }
        case .slopeFeedback:
            if #available(iOS 15.4, tvOS 15.4, *) {
                trigger.setModeSlopeFeedback(startPosition: effect.startPosition, endPosition: effect.endPosition,
                                             startStrength: effect.startStrength, endStrength: effect.endStrength)
            }
        }
    }

    // MARK: - input processing

    @objc static func compensated(offsetVector: CGVector, minOffset: CGFloat, circulate:Bool=false) -> CGVector{
        let vectorHypot = hypot(offsetVector.dx, offsetVector.dy)
        guard vectorHypot > 0 else {return CGVector(dx: 0, dy: 0)}
        let targetHypot = minOffset + (stickMaxOffset-minOffset)*(vectorHypot/stickMaxOffset)
        var compensatedX = targetHypot * (offsetVector.dx/vectorHypot)
        var compensatedY = targetHypot * (offsetVector.dy/vectorHypot)
        
        if circulate {
            return circulated(offsetVector: CGVector(dx: compensatedX, dy: compensatedY))
        }
        else {
            compensatedX = max(min(compensatedX, stickMaxOffset),-stickMaxOffset)
            compensatedY = max(min(compensatedY, stickMaxOffset),-stickMaxOffset)
            return CGVector(dx: compensatedX, dy: compensatedY)
        }
    }
    
    @objc static func circulated(offsetVector: CGVector) -> CGVector{
        let vectorHypot = hypot(offsetVector.dx, offsetVector.dy)
        guard vectorHypot > 0 else {return CGVector(dx: 0, dy: 0)}
        let targetHypot = min(vectorHypot, stickMaxOffset)
        let circulatedX = targetHypot*(offsetVector.dx/vectorHypot)
        let circulatedY = targetHypot*(offsetVector.dy/vectorHypot)
        return CGVector(dx: circulatedX, dy: circulatedY)
    }
    
    // MARK: - tvOS controller tip
    @objc public static func handleGameControllerRequiredTip(in vc: UIViewController?, delay:TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let controllers = GCController.controllers().filter({ $0.extendedGamepad != nil })
            let sideControllers = GCController.controllers().filter({ $0.microGamepad != nil })
            if controllers.count == 0 {
                AlertControllerUtil.showAlert(
                    in: vc,
                    title: "Waiting for Game Controller ...".localized,
                    message: "gameControllerRequiredTip".localized,
                    withCancel: false,
                    buttonTitle: sideControllers.count == 0 ? "Press  🖥️  to quit app".localized : "Press ‹ to quit app".localized,
                    countdown: 0,
                    action: {
                        for controller in GCController.controllers() {
                            if let gamepad = controller.microGamepad, controller.extendedGamepad == nil {
                                disableSysGestures(controller)
                                gamepad.buttonMenu.pressedChangedHandler = { _, _, pressed in // will be replace by prepareSideController
                                    guard !pressed else { return }
                                    exit(0)
                                }
                            }
                        }
                    }
                )
            }
        }
    }
}




#if !os(tvOS)
// MARK: - realtime overlay

@available(iOS 13.0, *)
struct GamepadOverlaySnapshot: Equatable {
    var pressedButtons: Set<ControllerElement> = []
    var dpadHighlight: Int = 0
    var leftStick: CGPoint = .zero
    var rightStick: CGPoint = .zero
    var leftTrigger: CGFloat = 0
    var rightTrigger: CGFloat = 0

    static let idle = GamepadOverlaySnapshot()

    init() {}

    init(gamepad: GCExtendedGamepad) {
        var pressedButtons = Set<ControllerElement>()

        if gamepad.buttonA.isPressed { pressedButtons.insert(.a) }
        if gamepad.buttonB.isPressed { pressedButtons.insert(.b) }
        if gamepad.buttonX.isPressed { pressedButtons.insert(.x) }
        if gamepad.buttonY.isPressed { pressedButtons.insert(.y) }
        if gamepad.leftShoulder.isPressed { pressedButtons.insert(.leftShoulder) }
        if gamepad.rightShoulder.isPressed { pressedButtons.insert(.rightShoulder) }
        if gamepad.buttonMenu.isPressed { pressedButtons.insert(.start) }
        if gamepad.buttonOptions?.isPressed == true { pressedButtons.insert(.select) }
        if #available(iOS 14.0, *), gamepad.buttonHome?.isPressed == true { pressedButtons.insert(.special) }
        if gamepad.leftThumbstickButton?.isPressed == true { pressedButtons.insert(.leftStickButton) }
        if gamepad.rightThumbstickButton?.isPressed == true { pressedButtons.insert(.rightStickButton) }

        var dpadHighlight = 0
        if gamepad.dpad.up.isPressed { dpadHighlight |= DPadHighlight.up.rawValue }
        if gamepad.dpad.down.isPressed { dpadHighlight |= DPadHighlight.down.rawValue }
        if gamepad.dpad.left.isPressed { dpadHighlight |= DPadHighlight.left.rawValue }
        if gamepad.dpad.right.isPressed { dpadHighlight |= DPadHighlight.right.rawValue }

        self.pressedButtons = pressedButtons
        self.dpadHighlight = dpadHighlight
        self.leftStick = CGPoint(
            x: CGFloat(max(-1, min(1, gamepad.leftThumbstick.xAxis.value))),
            y: CGFloat(max(-1, min(1, gamepad.leftThumbstick.yAxis.value)))
        )
        self.rightStick = CGPoint(
            x: CGFloat(max(-1, min(1, gamepad.rightThumbstick.xAxis.value))),
            y: CGFloat(max(-1, min(1, gamepad.rightThumbstick.yAxis.value)))
        )
        self.leftTrigger = CGFloat(max(0, min(1, gamepad.leftTrigger.value)))
        self.rightTrigger = CGFloat(max(0, min(1, gamepad.rightTrigger.value)))
    }
}

@available(iOS 13.0, *)
@objc(GamepadOverlayStateCenter)
final class GamepadOverlayStateCenter: NSObject, ObservableObject {
    static let shared = GamepadOverlayStateCenter()

    @Published private(set) var snapshot: GamepadOverlaySnapshot = .idle

    func publish(snapshot: GamepadOverlaySnapshot) {
        DispatchQueue.main.async {
            self.snapshot = snapshot
        }
    }

    @objc static func clearSharedState() {
        shared.publish(snapshot: .idle)
    }
}
#endif
