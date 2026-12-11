//
//  Connection.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2025.9
//  Copyright © 2025 True砖家 on Bilibili. All rights reserved.
//


#import "ConnectionCallbacks.h"
#import "VideoDecoderRenderer.h"
#import "StreamConfiguration.h"
#import "BandwidthTracker.h"
#import "Plot.h"

#define CONN_TEST_SERVER "www.baidu.com"

@interface Connection : NSOperation <NSStreamDelegate>
@property (class, nonatomic, assign) bool muteInBackground;
@property (class, nonatomic, assign) bool useSystemAudioEngine;

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
-(void) terminate;
-(void) main;
// The library copy this connection uses.
@property (nonatomic, readonly) int slot;
-(BandwidthTracker *) getBwTracker;
-(BOOL) getVideoStats:(video_stats_t*)stats;
-(NSString*) getActiveCodecName;

+ (void)setVolume:(float)newVolume;
+ (void)setAudioBufferLimitMs:(int)milliseconds;
+ (void)resetSysAudioPlayback;
+ (void)resetSysAudioPlaybackCooldown;
+ (void)recoverSysAudioPlaybackIfStalled;
+ (void)logSysAudioPlaybackLatency;

// Two streams can run at once, each on its own copy of the streaming library.
// The stream screen claims a slot before it creates its renderer and connection.
+ (int)claimStreamSlot;            // -1 when every slot is in use
+ (void)retainStreamSlot:(int)slot;
+ (void)releaseStreamSlot:(int)slot;
+ (int)activeStreamCount;



@end
