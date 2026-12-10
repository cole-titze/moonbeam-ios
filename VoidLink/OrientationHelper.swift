//
//  OrientationHelper.swift
//  Moonbeam
//
//  Created by True砖家 on 2024/7/12.
//  Copyright © 2024 True砖家 on Bilibili. All rights reserved.
//


// this is just a test code in swift, methods here not being called by anyone yet.
import Foundation

import UIKit
  
@objc class OrientationHelper: NSObject {
    @objc static func updateOrientationToLandscape() {
#if os(tvOS)
        return
#else
        if #available(iOS 16.0, *) {
            // Ask the view controllers to re-check their supported orientations.
            UIApplication.shared.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            
            if let navigationController = UIApplication.shared.keyWindow?.rootViewController as? UINavigationController {
                navigationController.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            
            // Ask the window scene to rotate to landscape.
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                let geometryPreferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: .landscape)
                scene.requestGeometryUpdate(geometryPreferences) { (receivedError: Error?) in
                    if let error = receivedError {
                        print("Error updating window scene geometry: \(error)")
                    } else {
                        print("Window scene geometry updated successfully.")
                    }
                }
            } else {
                print("No window scene to rotate.")
            }
        }
#endif
    }
}
