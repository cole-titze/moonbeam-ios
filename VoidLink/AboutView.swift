//
//  AboutView.swift
//  Moonbeam
//
//  Created by True砖家 on 5/18/25.
//  Copyright © 2025 True砖家 @ Bilibili. All rights reserved.
//


import SwiftUI

@available(iOS 13.0, *)
private extension View {
    @ViewBuilder
    func paddingWhenNotTVOS() -> some View {
        if !PublicUtils.isTVOS {
            self.padding()
        } else {
            self
        }
    }
}

@available(iOS 13.0, *)

public struct AboutView: View {
    @Environment(\.presentationMode) var presentationMode
    
    public var iconSize: CGFloat = PublicUtils.isTVOS ? 150 : 90

    public var aboutVC:UIViewController

    /// The home-screen icon in use: the DEV icon in the Dev app, otherwise
    /// the theme's icon when the icon follows the theme.
    static var currentIcon: UIImage {
        var name = "About-Moonbeam"
        if (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev") {
            name = "About-Moonbeam-Dev"
        } else if ColorThemeManager.matchAppIcon,
                  let suffix = ColorThemeManager.activeTheme.appIconSuffix {
            name = "About-Moonbeam-" + suffix
        }
        return UIImage(named: name) ?? UIImage(named: "AppIconMedium") ?? UIImage()
    }
    
    public var body: some View {
        VStack(spacing: PublicUtils.isTVOS ? 15 : 7) {
            // App icon
            Image(uiImage: AboutView.currentIcon)
                // .resizable()
                .resizable(capInsets:EdgeInsets(top: 3.5, leading: 3.5, bottom: 3.5, trailing: 3.5))
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: 28))

            // App name
            #if os(tvOS)
            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "App Name")
                .font(.title3)
                .bold()
            #else
            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "App Name")
                .font(.title)
                .bold()
            #endif
            

            // Version
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                Text("Version \(version)")
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
            
            // Credits
            Text("Based on VoidLink and Moonlight\nBuilt for base Sunshine")
                .multilineTextAlignment(.center)
                .font(Font.caption.italic())
                .lineLimit(nil)
                .frame(maxWidth:PublicUtils.isTVOS ? 760 : 570) // keep the text narrow enough to wrap
                .paddingWhenNotTVOS()

            Button(LocalizationHelper.localizedString(forKey: "Licenses"), action: showLicenses)
                .font(.footnote)

            if !PublicUtils.isTVOS {
                if #available(iOS 14.0, *) {
                    dismissButton
                } else {
                    legacyDismissButton
                        .padding(.top, 10)
                }
            }
        }
        .padding()
    }

    private func showLicenses() {
        let licensesVC = UIHostingController(rootView: LicensesView(onDone: { [weak aboutVC] in
            aboutVC?.dismiss(animated: true)
        }))
        #if os(tvOS)
        licensesVC.modalPresentationStyle = .fullScreen
        #else
        licensesVC.modalPresentationStyle = .formSheet
        #endif
        aboutVC.present(licensesVC, animated: true)
    }

    @available(iOS 14.0, *)
    private var dismissButton: some View {
        Button(LocalizationHelper.localizedString(forKey: "OK")) {
            aboutVC.dismiss(animated:true)
        }
        .padding()
        .background(Color(ThemeManager.appPrimaryColor))
        .foregroundColor(.white)
        .frame(height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 10)
    }

    private var legacyDismissButton: some View {
        Button(LocalizationHelper.localizedString(forKey: "OK")) {
            aboutVC.dismiss(animated:true)
        }
        .padding()
        .background(Color(ThemeManager.appPrimaryColor))
        .foregroundColor(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(height: 33)
    }
}
