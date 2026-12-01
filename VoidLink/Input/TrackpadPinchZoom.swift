//
//  TrackpadPinchZoom.swift
//  Moonbeam
//
//  With "Trackpad Pinch Zooms Stream" on, a physical trackpad's (Magic
//  Keyboard, Magic Trackpad) pinch zooms the stream locally through the
//  magnifier instead of going to the stream's zooming scroll view.
//

import UIKit

#if os(iOS)
@objc class TrackpadPinchZoom: NSObject, UIGestureRecognizerDelegate {
    private var pinchRecognizer: UIPinchGestureRecognizer?

    /// When set, a trackpad pinch zooms the stream through the magnifier.
    @objc var pinchZoomsStream = false
    /// Zooms the stream by an additive zoom-scale step (set by StreamView).
    @objc var zoomHandler: ((CGFloat) -> Void)?
    private var lastPinchScale: CGFloat = 1

    @objc init(view: UIView) {
        super.init()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        pinchRecognizer = pinch
    }

    // Feed the change in pinch scale to the stream's magnifier.
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            lastPinchScale = gesture.scale
        case .changed:
            let step = gesture.scale - lastPinchScale
            lastPinchScale = gesture.scale
            zoomHandler?(step)
        default:
            lastPinchScale = 1
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        pinchZoomsStream && zoomHandler != nil
    }

    // A trackpad pinch can come with a two-finger scroll.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view === gestureRecognizer.view
            && other.allowedTouchTypes.contains(NSNumber(value: UITouch.TouchType.indirectPointer.rawValue))
    }

    // While zooming through the magnifier, a trackpad pinch is handled here, not
    // by the stream's zooming scroll view. When this recognizer can't begin it
    // fails at once, so the scroll view zooms as before.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === pinchRecognizer && other is UIPinchGestureRecognizer && other.view is UIScrollView
    }
}
#endif
