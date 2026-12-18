# Moonbeam

![CI](https://github.com/cole-titze/moonbeam-ios/actions/workflows/ci.yml/badge.svg?branch=main)
![CodeQL](https://github.com/cole-titze/moonbeam-ios/actions/workflows/codeql.yml/badge.svg?branch=main)
![Library Advisories](https://github.com/cole-titze/moonbeam-ios/actions/workflows/library-advisories.yml/badge.svg?branch=main)

Moonbeam is a remote desktop and game streaming app for iPhone, iPad and Apple TV. It streams from [Sunshine](https://github.com/LizardByte/Sunshine) hosts and has built-in VNC and RDP clients, so one app covers games and desktops.

## Features

- **Sunshine streaming** with H.264, HEVC and AV1, HDR, up to 120 fps, and a 60 fps cap in Low Power Mode.
- **VNC and RDP** clients built in, picked per host with the mode switcher.
- **Touch and input**: touchpad and direct-touch modes, a floating keyboard button, customizable on-screen widgets, game controllers, Apple Pencil, and mouse and keyboard.
- **Settings** you can search, with Favorites for the ones you change most.
- **iPhone portrait** for the app, and portrait streams with 90° Display Rotation.
- **Quit App on Disconnect** quits the host app quietly when you disconnect.
- **Apple TV** app with Top Shelf shortcuts to your hosts and apps.
- **Shortcuts and deep links** (`moonbeam://`) to open a host or app directly.
- **Themes** with matching app icons.

## Building

1. Clone with submodules: `git clone --recursive https://github.com/cole-titze/moonbeam-ios.git`
2. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your Apple Developer Team ID.
3. Open `VoidLink.xcodeproj` in Xcode and build the `VoidLink` scheme (iOS and iPadOS) or `VoidLink TV` (tvOS).

The Xcode project and targets still carry their original names.

## Credits

Moonbeam is a fork of [VoidLink](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) by True Zhuanjia and its contributors, which is itself built on [Moonlight for iOS](https://github.com/moonlight-stream/moonlight-ios) and [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c). Thanks to everyone who worked on those projects. The full list of open-source licenses is in the app under About → Licenses.

## License

Moonbeam is free software under the [GNU General Public License v3](LICENSE.txt).
