//
//  LoadingFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/24/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import <UIKit/UIKit.h>

@interface LoadingFrameViewController : UIViewController

- (void)showLoadingFrame:(void (^)(void))completion;

- (void)dismissLoadingFrame:(void (^)(void))completion;

- (BOOL)isShown;

// The window to show in. With several windows (one per stream on iPad) the key
// window may be another one; defaults to the key window.
@property (weak, nonatomic) UIWindow *hostWindow;

@property (weak, nonatomic) IBOutlet UIActivityIndicatorView *loadingSpinner;
@end
