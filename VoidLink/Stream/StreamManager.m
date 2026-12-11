//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2024.7.9
//  Copyright © 2024 True砖家 @ Bilibili. All rights reserved.
//

#import "StreamManager.h"
#import "LibrarySlots.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Plot.h"
#import "PerfLogger.h"
#import "Utils.h"
#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"
#import "LocalizationHelper.h"
#import "VoidLink-Swift.h"

#include <Limelight.h>
#include <sys/utsname.h>

@implementation StreamManager {
    StreamConfiguration* _config;

    UIView* _renderView;
    id<ConnectionCallbacks> _callbacks;
    Connection* _connection;
    VideoDecoderRenderer* _videoRenderer;
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
    return self;
}

- (void)main {
    [self startSession];
}

- (BOOL)startSession {
    if (self.cancelled) return NO;
    [CryptoManager generateKeyPairUsingSSL];

    HttpManager *hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort serverCert:_config.serverCert];
    ServerInfoResponse *serverInfoResp = [[ServerInfoResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                       fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
    if (self.cancelled) return NO;
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (![serverInfoResp isStatusOk]) {
        [_callbacks launchFailed:serverInfoResp.statusMessage];
        return NO;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [_callbacks launchFailed:@"Failed to connect to PC"];
        return NO;
    }
    
    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [_callbacks launchFailed:@"Device not paired to PC"];
        return NO;
    }
    
    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [_callbacks launchFailed:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
            return NO;
        }
    }
    
    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    _config.gfeVersion = gfeVersion;
    
    // resumeApp and launchApp handle calling launchFailed
    NSString* sessionUrl;
    if ([serverState hasSuffix:@"_SERVER_BUSY"]) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return NO;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return NO;
        }
    }
    
    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;
    
    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        @synchronized (self) {
            if (self.cancelled) return;
            self->_videoRenderer = [[VideoDecoderRenderer alloc] initWithView:self->_renderView callbacks:self->_callbacks streamAspectRatio:(float)self->_config.width / (float)self->_config.height librarySlot:self->_config.librarySlot];
            self->_connection = [[Connection alloc] initWithConfig:self->_config renderer:self->_videoRenderer connectionCallbacks:self->_callbacks];
            NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
            [opQueue addOperation:self->_connection];
            [self startPerfLog];
        }
    });
    return YES;
}

// Experimental "Record Performance Log". Called on the main thread.
- (void) startPerfLog {
    if (![PerfLogger isEnabled]) return;

    TemporarySettings* settings = [[[DataManager alloc] init] getSettings];
    FramePacingMode pacing = (FramePacingMode)[settings.framePacingMode integerValue];
    NSArray<NSString*>* pacingNames = @[@"Off", @"Legacy", @"Queue", @"Interpolation"];
    NSString* pacingName = pacing < pacingNames.count ? pacingNames[pacing] : [NSString stringWithFormat:@"%ld", (long)pacing];

    struct utsname systemInfo;
    uname(&systemInfo);
    NSDictionary* info = [NSBundle mainBundle].infoDictionary;
    StreamConfiguration* config = _config;
    NSArray<NSString*>* header = @[
        [NSString stringWithFormat:@"Moonbeam %@ (%@)", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"]],
        [NSString stringWithFormat:@"Device: %s, %@ %@", systemInfo.machine,
         [UIDevice currentDevice].systemName, [UIDevice currentDevice].systemVersion],
        [NSString stringWithFormat:@"Started: %@", [NSISO8601DateFormatter stringFromDate:[NSDate date] timeZone:[NSTimeZone localTimeZone]
                                                                            formatOptions:NSISO8601DateFormatWithInternetDateTime]],
        [NSString stringWithFormat:@"Host: %@ (Sunshine/GFE %@ / %@)", config.appName ?: @"?", config.appVersion ?: @"?", config.gfeVersion ?: @"-"],
        [NSString stringWithFormat:@"Requested: %dx%d @ %d fps, %d kbps, HDR %@, YUV 4:4:4 %@, full range %@",
         config.width, config.height, config.frameRate, config.bitRate,
         config.enableHdr ? @"on" : @"off", config.enableYUV444 ? @"on" : @"off", config.fullColorRange ? @"on" : @"off"],
        [NSString stringWithFormat:@"Frame pacing: %@, display link: %@, frame dequeue: %@, rendering: %@, display max %ld Hz", pacingName,
         _videoRenderer.displayLinkOnOwnThread ? @"own thread" : @"main thread",
         _videoRenderer.usesAsyncFrameDequeue ? @"async" : @"sync",
         [settings.renderingBackend intValue] == RENDER_METAL ? @"Metal" : @"Standard",
         (long)_videoRenderer.maxRefreshRate],
        @"vsync_* (Queue pacing): display link callbacks, vsyncs with no callback, callbacks with no new frame, ms spent in callbacks (includes sleeping until the next frame), per row.",
        @"Rows are 1 s stats windows. Decode and frames-buffered are over the renderer's recent window (Queue/Interpolation pacing or Metal only). thermal: 0 nominal, 1 fair, 2 serious, 3 critical.",
    ];
    NSString* columns = @"codec,fps_rendered,fps_received,fps_interpolated,net_dropped_frames,pacing_dropped_pct,"
        "host_lat_min_ms,host_lat_avg_ms,host_lat_max_ms,rtt_ms,rtt_var_ms,mbps_avg,mbps_peak,"
        "decode_min_ms,decode_avg_ms,decode_max_ms,frames_buffered_avg,thermal,low_power,background,"
        "vsync_callbacks,vsync_missed,vsync_empty,vsync_busy_ms";

    __weak StreamManager* weakSelf = self;
    __block CFTimeInterval lastWindowStart = 0;
    BOOL countsPacingDrops = pacing != FramePacingModeLegacy && pacing != FramePacingModeOff;
    [PerfLogger startSessionWithHeader:header csvColumns:columns sampler:^NSString* {
        StreamManager* strongSelf = weakSelf;
        if (!strongSelf) return nil;
        Connection* connection;
        VideoDecoderRenderer* renderer;
        @synchronized (strongSelf) {
            connection = strongSelf->_connection;
            renderer = strongSelf->_videoRenderer;
        }
        video_stats_t stats;
        if (!connection || ![connection getVideoStats:&stats] || stats.startTime == lastWindowStart) {
            return nil;
        }
        lastWindowStart = stats.startTime;

        float interval = stats.endTime - stats.startTime;
        if (interval <= 0) return nil;
        float pacingDropped = 0;
        if (countsPacingDrops && stats.frameDropMetrics.nsamples > 0) {
            pacingDropped = stats.frameDropMetrics.total / stats.frameDropMetrics.nsamples;
        }
        float fpsRendered = stats.totalFrames / interval;
        if (countsPacingDrops) {
            float scale = (stats.frameDropMetrics.nsamples > 0 && stats.totalFrames > 0)
                ? (float)stats.frameDropMetrics.nsamples / stats.totalFrames : 1.0f;
            fpsRendered = (stats.totalFrames - stats.networkDroppedFrames - stats.frameDropMetrics.total / scale) / interval;
        }

        NSString* hostLatency = @",,";
        if (stats.framesWithHostProcessingLatency > 0) {
            hostLatency = [NSString stringWithFormat:@"%.1f,%.1f,%.1f",
                           stats.minHostProcessingLatency / 10.f,
                           (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f,
                           stats.maxHostProcessingLatency / 10.f];
        }
        uint32_t rtt = 0, rttVariance = 0;
        NSString* rttText = MbLiGetEstimatedRttInfo(connection.slot, &rtt, &rttVariance)
            ? [NSString stringWithFormat:@"%u,%u", rtt, rttVariance] : @",";
        NSString* decode = stats.decodeMetrics.nsamples > 0
            ? [NSString stringWithFormat:@"%.2f,%.2f,%.2f,%.2f", stats.decodeMetrics.min, stats.decodeMetrics.avg,
               stats.decodeMetrics.max, stats.frameQueueMetrics.avg]
            : @",,,";

        BOOL lowPower = NO;
#if !TARGET_OS_TV
        lowPower = [NSProcessInfo processInfo].isLowPowerModeEnabled;
#endif
        int vsyncCallbacks = 0, vsyncMissed = 0, vsyncEmpty = 0;
        double vsyncBusyMs = 0;
        [renderer takeVsyncCounters:&vsyncCallbacks missed:&vsyncMissed empty:&vsyncEmpty busyMs:&vsyncBusyMs];
        return [NSString stringWithFormat:@"%@,%.2f,%.2f,%.2f,%d,%.2f,%@,%@,%.2f,%.2f,%@,%ld,%d,%d,%d,%d,%d,%.1f",
                [[connection getActiveCodecName] stringByReplacingOccurrencesOfString:@"," withString:@" "],
                fpsRendered, stats.receivedFrames / interval, stats.interpolatedFrames / interval,
                stats.networkDroppedFrames, pacingDropped * 100.0,
                hostLatency, rttText,
                [connection getBwTracker].averageMbps, [connection getBwTracker].peakMbps,
                decode,
                (long)[NSProcessInfo processInfo].thermalState, lowPower, appDidEnterBackgroundWithoutPip ? 1 : 0,
                vsyncCallbacks, vsyncMissed, vsyncEmpty, vsyncBusyMs];
    }];
}

- (void) setNeedRequeuing:(bool)needRequeuing{
    if (_videoRenderer.queueSize==0) return;
    [_videoRenderer.frameQueue clear];
    _videoRenderer.needRequeuing = needRequeuing;
}

- (void) stopStream
{
    [PerfLogger stopSession];
    [self cancel];
    @synchronized (self) {
        if (_connection) {
            [_connection terminate];
        }
        _callbacks = nil;
    }
}

- (NSURLRequest *)launchRequest:(NSString *)verb manager:(HttpManager *)manager {
    if (self.cancelled) return nil;
    return [manager newLaunchOrResumeRequest:verb config:_config];
}

- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    NSURLRequest *request = [self launchRequest:@"launch" manager:hMan];
    if (!request) return NO;
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:launchResp withUrlRequest:request]];
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [_callbacks launchFailed:launchResp.statusMessage];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Failed to launch app"];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }
    
    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    NSURLRequest *request = [self launchRequest:@"resume" manager:hMan];
    if (!request) return NO;
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    [hMan executeRequestSynchronously:[HttpRequest requestForResponse:resumeResp withUrlRequest:request]];
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [_callbacks launchFailed:resumeResp.statusMessage];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [_callbacks launchFailed:@"Failed to resume app"];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }
    
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (NSString*) getStatsOverlayText: (uint16_t) overlayLevel {
    video_stats_t stats;

    if (!_connection) {
        return nil;
    }
    
    if (![_connection getVideoStats:&stats]) {
        return nil;
    }
    
    uint32_t rtt, variance;
    NSString* latencyString;
    if (MbLiGetEstimatedRttInfo(_connection.slot, &rtt, &variance)) {
        latencyString = [LocalizationHelper localizedStringForKey:@"%3u ms (var: %3u ms)", rtt, variance];
    }
    else {
        latencyString = @"N/A";
    }
    
    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [LocalizationHelper localizedStringForKey:@"Host processing latency min/max/avg: %.1f/%.1f/%.1f ms\n",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        // If all frames are duplicates this can happen, but let's avoid having the whole stats area change height
        hostProcessingString = @"Host processing latency min/max/avg: -/-/- ms\n";
    }
    
    float interval = stats.endTime - stats.startTime;
    
    // Get frame pacing mode
    DataManager* dataMan = [[DataManager alloc] init];
    FramePacingMode framePacingMode = [[dataMan getSettings].framePacingMode integerValue];

    // Calculate FPS differently based on pacing mode
    float fps;
    if (framePacingMode == FramePacingModeLegacy || framePacingMode == FramePacingModeOff) {
        fps = stats.totalFrames / interval;
    } else {
        float scalePlotMetrics = stats.frameDropMetrics.nsamples > 0 ? ((float)stats.frameDropMetrics.nsamples / stats.totalFrames) : 1.0f;
        fps = (stats.totalFrames - stats.networkDroppedFrames - (stats.frameDropMetrics.total / scalePlotMetrics)) / interval;
    }
    float interpolatedFps = stats.interpolatedFrames / interval;

    NSString *renderingFpsString;
    if (framePacingMode == FramePacingModeInterpolation) {
        renderingFpsString = [NSString stringWithFormat:@"Rendering FPS: %dx%d %.2f+%.2f",
                              _config.width, _config.height, fps, interpolatedFps];
    }
    else {
        renderingFpsString = [NSString stringWithFormat:@"Rendering FPS: %dx%d %.2f",
                              _config.width, _config.height, fps];
    }

    double avgVideoMbps = [_connection getBwTracker].averageMbps;
    double peakVideoMbps = [_connection getBwTracker].peakMbps;

    NSString* colorRange = stats.fullColorRange ? @"Full" : @"Limited";

    if (overlayLevel == 1) {
        if (framePacingMode == FramePacingModeInterpolation) {
            return [LocalizationHelper localizedStringForKey:@"simplifiedOsdTextWithInterpolation",
                    fps,
                    interpolatedFps,
                    stats.networkDroppedFrames / interval,
                    avgVideoMbps,
                    latencyString];
        }
        return [LocalizationHelper localizedStringForKey:@"simplifiedOsdText",
                fps,
                stats.networkDroppedFrames / interval,
                avgVideoMbps,
                latencyString];
    }
    else {
        if (framePacingMode == FramePacingModeLegacy || framePacingMode == FramePacingModeOff) {
            NSString* rendererWithPacing = stats.renderingBackendString;
            if ([stats.renderingBackendString isEqualToString:@"AVSampleBuffer"]) {
                if (framePacingMode == FramePacingModeOff) {
                    rendererWithPacing = @"AVSampleBuffer (No Pacing)";
                } else {
                    rendererWithPacing = @"AVSampleBuffer (Legacy Pacing)";
                }
            }
            
            return [LocalizationHelper localizedStringForKey:@"%@ (Codec: %@, %@)\n"
                     "Bitrate: %.1f Mbps, Peak: %.1f\n"
                     "%@"
                     "Renderer: %@\n"
                     "Frames dropped by network: %.1f%%\n"
                     "Average network latency: %@",
                     renderingFpsString,
                     [_connection getActiveCodecName],
                     colorRange,
                     avgVideoMbps, peakVideoMbps,
                     hostProcessingString,
                     rendererWithPacing,
                     (stats.networkDroppedFrames / stats.totalFrames) * 100.0,
                     latencyString];
        } else {
            NSString* rendererWithPacing = stats.renderingBackendString;
            if ([stats.renderingBackendString isEqualToString:@"AVSampleBuffer"]) {
                rendererWithPacing = @"AVSampleBuffer (Queue Pacing)";
            }
            
            return [LocalizationHelper localizedStringForKey:@"%@ (Codec: %@, %@)\n"
                     "Bitrate: %.1f Mbps, Peak: %.1f, Frames buffered: %.1f\n"
                     "%@"
                     "Renderer: %@\n"
                     "Frames dropped by network/pacing jitter: %.1f%% / %.1f%%\n"
                     "Average network latency: %@\n"
                     "Decode time: %.2f/%.2f/%.2f ms %@",
                     renderingFpsString,
                     [_connection getActiveCodecName],
                     colorRange,
                     avgVideoMbps, peakVideoMbps, stats.frameQueueMetrics.avg,
                     hostProcessingString,
                     rendererWithPacing,
                     (stats.networkDroppedFrames / stats.totalFrames) * 100.0,
                     stats.frameDropMetrics.nsamples > 0 ? (stats.frameDropMetrics.total / stats.frameDropMetrics.nsamples) * 100.0 : 0.0f,
                     latencyString,
                     stats.decodeMetrics.min, stats.decodeMetrics.max, stats.decodeMetrics.avg, PublicUtils.onScreenRuntimeStats];
        }
    }
}

@end
