//
//  MainFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2024.7.7
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import <UIKit/UIKit.h>
#import <CoreMedia/CoreMedia.h>
#import "DiscoveryManager.h"
#import "PairManager.h"
#import "StreamConfiguration.h"
#import "AppAssetManager.h"
#import "SWRevealViewController.h"

@class SettingsViewController;
@class TemporaryApp;
@class HostCollectionViewController;
@class DeeplinkCoordinator;

// NSUserActivity type for a window opened to run one stream.
extern NSString *const MoonbeamStreamWindowActivityType;

@interface MainFrameViewController : UICollectionViewController <DiscoveryCallback, PairCallback, AppAssetCallback, NSURLConnectionDelegate, SWRevealViewControllerDelegate, UITextFieldDelegate>


@property (nonatomic, strong) IBOutlet UIBarButtonItem *settingsButton;
// On iPad each stream opens in its own window (see openStreamInNewWindow). This
// window was opened for one stream, so it streams in place.
@property (nonatomic) BOOL isStreamWindow;
// The stream this window opens came through Unlock Mac; this window ends the
// unlock session when its stream ends.
@property (nonatomic) BOOL pendingMacUnlockStream;
// The stream this window was opened for; it starts as soon as the window appears.
@property (nonatomic, copy) NSString *pendingStreamHostUUID;
@property (nonatomic, copy) NSString *pendingStreamAppID;
- (void)startPendingStreamIfNeeded;
@property (nonatomic, strong) IBOutlet UIBarButtonItem *profilesButton;
@property (weak, nonatomic) SettingsViewController *settingsViewController;
@property (nonatomic, strong) HostCollectionViewController *hostCollectionVC;
@property (nonatomic, strong, readonly) NSArray<TemporaryApp *> *sortedAppList;

@property (nonatomic, assign) bool settingsExpandedInStreamView;
@property (nonatomic, readonly) bool settingsViewExpanded;

#if !TARGET_OS_TV
@property (weak, nonatomic) IBOutlet UINavigationItem *navigationItem;
#endif

@property (nonatomic, strong, readonly) DeeplinkCoordinator *deeplinkCoordinator;
- (void)prepareDeeplinkHostView;
#if !TARGET_OS_TV
// Hosts screen mode tab bar (Sunshine | VNC | RDP): a controller's shoulder
// buttons step through it.
- (void)cycleHostModeForward:(BOOL)forward;
#endif
- (BOOL)wakeDeeplinkHost:(TemporaryHost *)host;
// Query a live authenticated snapshot; discovery may overwrite cached currentGame.
- (void)queryDeeplinkHost:(TemporaryHost *)host completion:(void (^)(BOOL success, BOOL busy, NSString *appID))completion NS_SWIFT_NAME(queryDeeplinkHost(_:completion:));
- (void)openDeeplinkHost:(TemporaryHost *)host showHiddenApps:(BOOL)showHiddenApps NS_SWIFT_NAME(openDeeplinkHost(_:showHiddenApps:));

- (void)expandSettingsView;
- (void)closeSettingViewAnimated:(BOOL)anaimated;
- (void)reloadStreamConfig;
- (bool)isIPhonePortrait;
- (bool)isInAppView;
- (bool)isStreaming;
- (TemporaryApp*)findRunningApp:(TemporaryHost*)host;
- (void)quitApp:(TemporaryApp *)app completion:(void (^)(BOOL success))completion;
- (void)quitApp:(TemporaryApp* )app;
- (void)quitLaunchedApp;
/// Quits the app that was just streamed without the loading screen; an alert only if it fails.
- (void)quitLaunchedAppInBackground;
// Completion is delivered on the main queue after exit is confirmed or fails.
- (void)quitApp:(TemporaryApp *)app completion:(void (^)(BOOL success))completion NS_SWIFT_NAME(quitApp(_:completion:));
- (void)launchApp:(TemporaryApp *)app;
- (void)quitRunningAppAndStart:(TemporaryApp *)app;

- (void)fillResolutionTable:(CMVideoDimensions *)resolutionTable externalDisplayMode:(NSInteger)externalDisplayMode;
- (void)setNeedsUpdateAllowedOrientation;

@end
