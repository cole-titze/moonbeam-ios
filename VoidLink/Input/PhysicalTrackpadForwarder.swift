//
//  PhysicalTrackpadForwarder.swift
//  Moonbeam
//
//  Sends a physical trackpad's (Magic Keyboard, Magic Trackpad) two-finger
//  scroll, pinch and rotate to the host as real touchpad frames, when the host
//  supports them. iPadOS doesn't expose individual finger positions for an
//  indirect-pointer trackpad, so the gestures become two synthetic contacts on
//  a normalized square touchpad: scrolling moves both, pinching moves them
//  apart or together, rotating turns them around their midpoint.
//

import UIKit

#if os(iOS)
@objc class PhysicalTrackpadForwarder: NSObject, UIGestureRecognizerDelegate {
    // Synthetic contact layout, in normalized touchpad coordinates.
    private static let restHalfSpacing: CGFloat = 0.1
    // Trackpad scroll translation (points) that moves the contacts across the whole pad.
    private static let padSizeInPoints: CGFloat = 1000
    private static let edgeMargin: CGFloat = 0.02
    private static let contactIDs: [UInt32] = [0, 1]
    private static let minScale: CGFloat = 0.25
    private static let maxScale: CGFloat = 4.0

    private weak var view: UIView?
    private var pinchRecognizer: UIPinchGestureRecognizer?
    private var rotationRecognizer: UIRotationGestureRecognizer?

    // Current gesture state. Contacts are down while any gesture is active.
    private var contactsDown = false
    private var scrolling = false
    private var pinching = false
    private var rotating = false
    private var midpoint = CGPoint(x: 0.5, y: 0.5)
    private var lastScrollTranslation = CGPoint.zero
    private var scale: CGFloat = 1
    private var angle: CGFloat = 0

    /// Off when the user prefers mouse-wheel scrolling; checked with the host's flags at each gesture.
    @objc var enabled = true

    /// When set, a trackpad pinch zooms the stream locally instead of going to the host.
    @objc var pinchZoomsStream = false
    /// Zooms the stream by an additive zoom-scale step (set by StreamView).
    @objc var zoomHandler: ((CGFloat) -> Void)?
    private var zoomPinching = false
    private var lastZoomPinchScale: CGFloat = 1

    @objc init(view: UIView) {
        self.view = view
        super.init()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        pinchRecognizer = pinch

        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
        rotation.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        rotation.delegate = self
        view.addGestureRecognizer(rotation)
        rotationRecognizer = rotation
    }

    /// True when trackpad gestures should go to the host as touchpad frames.
    @objc var isActive: Bool {
        enabled && LiGetHostFeatureFlags() & UInt32(LI_FF_TOUCHPAD_FRAME_EVENTS) != 0
    }

    // MARK: - Scroll (called from StreamView's continuous-scroll pan recognizer)

    /// Returns false when inactive so the caller falls back to wheel events.
    @objc func handleScroll(_ gesture: UIPanGestureRecognizer) -> Bool {
        switch gesture.state {
        case .began:
            guard isActive else { return false }
            scrolling = true
            lastScrollTranslation = gesture.translation(in: view)
            update()
            return true
        case .changed:
            guard scrolling else { return isActive ? handleScroll(began: gesture) : false }
            let translation = gesture.translation(in: view)
            let dx = (translation.x - lastScrollTranslation.x) / Self.padSizeInPoints
            let dy = (translation.y - lastScrollTranslation.y) / Self.padSizeInPoints
            lastScrollTranslation = translation
            moveMidpoint(dx: dx, dy: dy)
            update()
            return true
        default:
            guard scrolling else { return false }
            scrolling = false
            update()
            return true
        }
    }

    // A scroll that began before the host flag was known: start it now.
    private func handleScroll(began gesture: UIPanGestureRecognizer) -> Bool {
        scrolling = true
        lastScrollTranslation = gesture.translation(in: view)
        update()
        return true
    }

    // MARK: - Pinch and rotate

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        if zoomPinching || (pinchZoomsStream && !pinching) {
            handleZoomPinch(gesture)
            return
        }
        switch gesture.state {
        case .began, .changed:
            guard pinching || isActive else { return }
            pinching = true
            // Keep the two contacts apart and on the pad.
            scale = min(max(gesture.scale, Self.minScale), Self.maxScale)
        default:
            // Lift where the fingers are; update() resets scale after the release.
            pinching = false
        }
        update()
    }

    // Local zoom: feed the change in pinch scale to the stream's magnifier.
    private func handleZoomPinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            zoomPinching = true
            lastZoomPinchScale = gesture.scale
        case .changed:
            let step = gesture.scale - lastZoomPinchScale
            lastZoomPinchScale = gesture.scale
            zoomHandler?(step)
        default:
            zoomPinching = false
            lastZoomPinchScale = 1
        }
    }

    @objc private func handleRotation(_ gesture: UIRotationGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            guard rotating || isActive else { return }
            rotating = true
            angle = gesture.rotation
        default:
            rotating = false
        }
        update()
    }

    // Don't claim trackpad pinches/rotations unless they go to the host.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchRecognizer && pinchZoomsStream { return zoomHandler != nil }
        return isActive
    }

    // Pinch, rotate and two-finger scroll can happen together on a trackpad.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === pinchRecognizer || other === rotationRecognizer
            || (other is UIPanGestureRecognizer && other.view === view
                && other.allowedTouchTypes.contains(NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)))
    }

    // While forwarding (or zooming through the magnifier), a trackpad pinch is
    // handled here, not by the stream's zooming scroll view. When this
    // recognizer can't begin it fails at once, so the scroll view zooms as before.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === pinchRecognizer && other is UIPinchGestureRecognizer && other.view is UIScrollView
    }

    // MARK: - Contacts

    private func moveMidpoint(dx: CGFloat, dy: CGFloat) {
        midpoint.x += dx
        midpoint.y += dy
        let reach = Self.restHalfSpacing * max(scale, 1) + Self.edgeMargin
        let outside = midpoint.x < reach || midpoint.x > 1 - reach
            || midpoint.y < reach || midpoint.y > 1 - reach
        if outside && contactsDown {
            // Out of room: lift and put the fingers back in the middle, like
            // re-placing fingers on a real touchpad during a long scroll.
            send(type: UInt8(LI_TOUCH_EVENT_UP))
            contactsDown = false
            midpoint = CGPoint(x: 0.5, y: 0.5)
        }
    }

    private func update() {
        let active = scrolling || pinching || rotating
        if active && !contactsDown {
            contactsDown = true
            send(type: UInt8(LI_TOUCH_EVENT_DOWN))
        } else if active {
            send(type: UInt8(LI_TOUCH_EVENT_MOVE))
        } else if contactsDown {
            send(type: UInt8(LI_TOUCH_EVENT_UP))
            contactsDown = false
            midpoint = CGPoint(x: 0.5, y: 0.5)
            scale = 1
            angle = 0
        }
    }

    private func contactPositions() -> [CGPoint] {
        let half = Self.restHalfSpacing * scale
        let dx = cos(angle) * half
        let dy = sin(angle) * half
        return [CGPoint(x: midpoint.x - dx, y: midpoint.y - dy),
                CGPoint(x: midpoint.x + dx, y: midpoint.y + dy)]
    }

    private func send(type: UInt8) {
        let points = contactPositions()
        let types = [UInt8](repeating: type, count: points.count)
        let x = points.map { Float(min(max($0.x, 0), 1)) }
        let y = points.map { Float(min(max($0.y, 0), 1)) }
        let pressure = [Float](repeating: 0.5, count: points.count)
        _ = LiSendTouchpadFrameEvent(UInt8(points.count), types, Self.contactIDs, x, y, pressure,
                                     UInt16(LI_ROT_UNKNOWN), 0, 0, 0)
    }

    /// Lift any contacts still down (e.g. when the stream view goes away).
    @objc func reset() {
        scrolling = false
        pinching = false
        rotating = false
        update()
    }
}
#endif
