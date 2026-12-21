//
//  VideoDecoderRenderer.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2026.2
//  Copyright © 2026 True砖家 @ Bilibili. All rights reserved.
//


@import AVFoundation;
@import VideoToolbox;

#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"
#import "VideoDecoderRenderer.h"
#import "LibrarySlots.h"
#import "FrameQueue.h"
#import "StreamView.h"
#import "Plot.h"
#import "PlatformThreads.h"
#import "MetalViewController.h"
#import "ImGuiPlots.h"
#import "VoidLink-Swift.h"

#include "AV1Config.h"
#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>

// Define for extra logging related to frame pacing
//#define DISPLAYLINK_VERBOSE

static BOOL kEnableFrameInterpolation = false;
static __weak VideoDecoderRenderer *sActiveRenderer = nil;

@interface VideoDecoderRenderer ()
@property (atomic, readwrite) VideoDecoderOutputFormat decoderOutputFormat;
- (void)startOrRestartFrameInterpolation;
- (void)stopFrameInterpolation;
- (NSInteger)displayLinkFrameRateForInterpolationEnabled:(BOOL)enabled;
- (void)restartDisplayLinkForInterpolationEnabled:(BOOL)enabled;
// - (void)logColorMetadataForFrameIfNeeded:(Frame *)frame;
@end

bool appDidEnterBackgroundWithoutPip = false;

@implementation VideoDecoderRenderer {
    dispatch_queue_t _sq, _vtq;
    StreamView* _view;
    __weak id<ConnectionCallbacks> _callbacks;
    float _streamAspectRatio; // Main-thread layout state; never read by VideoRecv.
    float _decodedAspectRatio; // VideoRecv-owned last announced stream ratio.

    AVSampleBufferDisplayLayer* _displayLayer;
    int _videoFormat;
    int _frameRate;
    BOOL _fullRange;
    BOOL _configuredFullRange;
    BOOL _request10BitCodec;
    BOOL _requestYUV444;

    NSMutableArray *_parameterSetBuffers;
    NSData *_masteringDisplayColorVolume;
    NSData *_contentLightLevelInfo;
    // Stall watchdog: when the host stops sending video (Sunshine always sends
    // at least half the frame rate, even for a still screen), ask for a
    // keyframe every few seconds and, if nothing comes, tell the stream view.
    _Atomic uint64_t _lastVideoArrival; // mach_absolute_time of the last decode unit; 0 = none yet
    dispatch_source_t _stallTimer;      // main queue
    CFTimeInterval _lastStallIdrRequest;
    BOOL _stallReported;
    CMVideoFormatDescriptionRef _formatDesc; // Owned exclusively by VideoRecv until dealloc.
    CMVideoFormatDescriptionRef _formatDescImageBuffer; // Confined to _vtq until dealloc.
    VTDecompressionSessionRef _decompressionSession;
    FrameInterpolator *_frameInterpolator;
    BOOL _frameInterpolationPaused;
    BOOL _loggedSourceFrameColorMetadata;
    BOOL _loggedInterpolatedFrameColorMetadata;
    atomic_uint_fast64_t _renderedInterpolatedFrameCount;

    // Queue-pacing vsync counters for the performance log (read and reset by
    // takeVsyncCounters: on another thread).
    atomic_int _vsyncCallbacks;
    atomic_int _vsyncMissed;
    atomic_int _vsyncEmpty;
    atomic_int_fast64_t _vsyncBusyUs;
    CFTimeInterval _lastVsyncTimestamp;
    // Set from any thread; the display link callback clears _lastVsyncTimestamp.
    atomic_bool _vsyncResetRequested;

    CADisplayLink *_displayLink;
    // Queue pacing runs its display link on its own thread, so a busy main
    // thread can't make it miss vsyncs. Nil for other pacing modes (main).
    NSThread *_displayLinkThread;
    CFRunLoopRef _displayLinkRunLoop;
    // Decided from settings at init, so the perf log header (written before
    // the video stream starts) can report it.
    BOOL _usesDisplayLinkThread;
    NSInteger _maxRefreshRate;
    RenderingBackend _renderingBackend;

    FramePacingMode _framePacingMode;
    bool _enableTimebase;
    bool _asyncFrameDequeue;

    // Cached UIApplication background state. UIKit's applicationState must only be
    // read on the main thread, but the decode path needs it on the VTDecoder queue.
    // Updated on the main thread via notifications; a stale read here is harmless
    // (it only gates metrics collection).
    volatile BOOL _appInBackground;

    // Legacy/Off pacing: set while frames were dropped (backgrounded without PiP, or a
    // failed display layer). Only touched on the submit path, so it needs no locking.
    BOOL _awaitingKeyframeAfterDroppedFrames;

    // CMTime playTime;
    // NSTimeInterval previousLinkTime;
}

+ (void)setFrameInterpolationEnabled:(bool)enabled {
    kEnableFrameInterpolation = enabled;
}

+ (void)startOrRestartFrameInterpolation {
    kEnableFrameInterpolation = true;

    VideoDecoderRenderer *renderer;
    @synchronized(self) {
        renderer = sActiveRenderer;
    }
    [renderer startOrRestartFrameInterpolation];
}

+ (void)stopFrameInterpolation {
    kEnableFrameInterpolation = false;

    VideoDecoderRenderer *renderer;
    @synchronized(self) {
        renderer = sActiveRenderer;
    }
    [renderer stopFrameInterpolation];
}

- (void)updateDisplayLayerLayout
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateDisplayLayerLayout]; });
        return;
    }
    if (_displayLayer == nil) {
        _displayLayer = [[AVSampleBufferDisplayLayer alloc] init];
        _displayLayer.backgroundColor = [UIColor blackColor].CGColor;
        _displayLayer.videoGravity = AVLayerVideoGravityResize;
        // Only the initial layer waits for its first IDR. Resizing a live stream
        // must not hide the picture or reset decoder resources.
        _displayLayer.hidden = YES;
        [_view.layer addSublayer:_displayLayer];
    }

    float aspectRatioToUse = _streamAspectRatio;

    // Ensure the AVSampleBufferDisplayLayer is sized to preserve the aspect ratio
    // of the video stream. We used to use AVLayerVideoGravityResizeAspect, but that
    // respects the PAR encoded in the SPS which causes our computed video-relative
    // touch location to be wrong in StreamView if the aspect ratio of the host
    // desktop doesn't match the aspect ratio of the stream.
    CGSize videoSize;
    if (_view.bounds.size.width > _view.bounds.size.height * aspectRatioToUse) {
        videoSize = CGSizeMake(_view.bounds.size.height * aspectRatioToUse, _view.bounds.size.height);
    } else {
        videoSize = CGSizeMake(_view.bounds.size.width, _view.bounds.size.width / aspectRatioToUse);
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _displayLayer.position = CGPointMake(CGRectGetMidX(_view.bounds), CGRectGetMidY(_view.bounds));
    _displayLayer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
    [CATransaction commit];
}

- (id)initWithView:(UIView* )view callbacks:(id<ConnectionCallbacks>)callbacks streamAspectRatio:(float)aspectRatio librarySlot:(int)librarySlot
{
    NSLog(@"initializing video decoder %f", CACurrentMediaTime());
    self = [super init];
    _librarySlot = librarySlot;
    
    appDidEnterBackgroundWithoutPip = false;
    PublicUtils.appDidEnterBackground = false;
    
    _sq = dispatch_queue_create("com.moonlight.VideoDecoderRenderer",
                                dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));

    // Video decoder needs to run at the highest priority since DisplayLink waits on it
    _vtq = dispatch_queue_create("com.moonlight.VideoDecoderRenderer.VTDecoder",
                                 dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));

    _view = (StreamView*) view;
    _callbacks = callbacks;
    _streamAspectRatio = aspectRatio;
    _decodedAspectRatio = aspectRatio;
    _maxRefreshRate = [[PublicUtils screenForView:view] maximumFramesPerSecond];
    _parameterSetBuffers = [[NSMutableArray alloc] init];
    atomic_init(&_renderedInterpolatedFrameCount, 0);

    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* tempSettings = [dataMan getSettings];

    _framePacingMode = tempSettings.framePacingMode.integerValue;
    _asyncFrameDequeue = tempSettings.asyncFrameDequeue;
    _usesDisplayLinkThread = tempSettings.renderingBackend.integerValue == RENDER_AVSB &&
        _framePacingMode != FramePacingModeLegacy && _framePacingMode != FramePacingModeOff;
    NSLog(@"_asyncFrameDequeue %d", _asyncFrameDequeue);
    _enableTimebase = false;
    _queueSize = kEnableFrameInterpolation ? 8 : tempSettings.frameQueueSize.intValue;
    _needRequeuing = _queueSize>0;

    _frameQueue = [FrameQueue queueForSlot:_librarySlot];
    [_frameQueue startForOwner:self];
    [_frameQueue setHighWaterMark:MAX(1, _queueSize)];

    [self updateDisplayLayerLayout];
    // NSTimeInterval interval = 1.0/tempSettings.framerate.intValue;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(updateDisplayLayerLayout)
                                                 name:@"ScreenChanged"
                                               object:nil];

    @synchronized([VideoDecoderRenderer class]) {
        sActiveRenderer = self;
    }

    // Renderer init runs on the main thread, so reading applicationState here is legal.
    // The decode queue reads the cached flag instead (UIKit forbids off-main reads).
    _appInBackground = ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground);
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appDidEnterBackground)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appWillEnterForeground)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];

    return self;
}

- (NSInteger)displayLinkFrameRateForInterpolationEnabled:(BOOL)enabled {
    NSInteger multiplier = enabled ? 2 : 1;
    return [PublicUtils displayRateForStreamRate:self->_frameRate * multiplier maximumRate:self->_maxRefreshRate];
}

- (void)restartDisplayLinkForInterpolationEnabled:(BOOL)enabled {
    dispatch_block_t restartBlock = ^{
        if (self->_renderingBackend != RENDER_AVSB || self->_displayLink == nil) {
            return;
        }

        NSInteger targetFrameRate = [self displayLinkFrameRateForInterpolationEnabled:enabled];
        BOOL shouldRemainPaused = appDidEnterBackgroundWithoutPip;
        self->_displayLink.paused = YES;
        // Don't count the paused time as missed vsyncs.
        atomic_store(&self->_vsyncResetRequested, true);
        if (@available(iOS 15.0, tvOS 15.0, *)) {
            self->_displayLink.preferredFrameRateRange = CAFrameRateRangeMake(targetFrameRate, targetFrameRate, targetFrameRate);
        }
        else {
            self->_displayLink.preferredFramesPerSecond = targetFrameRate;
        }
        self->_displayLink.paused = shouldRemainPaused;
        Log(LOG_I, @"Display link restarted at %ld FPS (interpolation %@)",
            (long)targetFrameRate, enabled ? @"enabled" : @"disabled");
    };

    [self performOnDisplayLinkThread:restartBlock];
}

- (void)invalidateDecompressionSession {
    @synchronized(self) {
        if (self->_decompressionSession != NULL) {
            VTDecompressionSessionInvalidate(self->_decompressionSession);
            CFRelease(self->_decompressionSession);
            self->_decompressionSession = nil;
        }
    }
}

- (void)startOrRestartFrameInterpolation {
    if (self->_displayLink == nil || self->_renderingBackend != RENDER_AVSB) {
        return;
    }

    DataManager *dataMan = [[DataManager alloc] init];
    TemporarySettings *settings = [dataMan getSettings];
    NSInteger maximumDimension = settings.interpolationMaximumDimension.integerValue;
    NSInteger maximumPixelCount = settings.interpolationMaximumPixelCount.integerValue;

    dispatch_async(self->_vtq, ^{
        FrameInterpolator *oldInterpolator = self->_frameInterpolator;
        self->_frameInterpolator = [[FrameInterpolator alloc]
            initWithMaximumDimension:maximumDimension
            maximumPixelCount:maximumPixelCount];
        self->_frameInterpolator.isEnabled = YES;
        self->_frameInterpolationPaused = NO;
        [oldInterpolator reset];

        self->_queueSize = 8;
        self->_needRequeuing = YES;
        [self->_frameQueue setHighWaterMark:self->_queueSize];
        [self->_frameQueue clear];
        [self invalidateDecompressionSession];
        [self restartDisplayLinkForInterpolationEnabled:YES];
        MbLiRequestIdrFrame(self->_librarySlot);

        Log(LOG_I, @"Frame interpolation started or restarted with limits %ld / %ld pixels",
            (long)maximumDimension, (long)maximumPixelCount);
    });
}

- (void)stopFrameInterpolation {
    if (self->_displayLink == nil || self->_renderingBackend != RENDER_AVSB) {
        return;
    }

    DataManager *dataMan = [[DataManager alloc] init];
    TemporarySettings *settings = [dataMan getSettings];
    NSInteger normalQueueSize = settings.frameQueueSize.integerValue;

    dispatch_async(self->_vtq, ^{
        // Closing Settings calls this whenever interpolation is off. If it
        // isn't running and the queue is already its normal size, there's
        // nothing to stop: don't clear the queue, reset the decoder and
        // restart the display link (that drops frames).
        if (self->_frameInterpolator == nil && self->_queueSize == (int32_t)normalQueueSize) {
            return;
        }
        FrameInterpolator *oldInterpolator = self->_frameInterpolator;
        self->_frameInterpolator = nil;
        self->_frameInterpolationPaused = NO;
        [oldInterpolator reset];

        self->_queueSize = (int32_t)normalQueueSize;
        self->_needRequeuing = self->_queueSize > 0;
        [self->_frameQueue setHighWaterMark:MAX(1, self->_queueSize)];
        [self->_frameQueue clear];
        [self invalidateDecompressionSession];
        [self restartDisplayLinkForInterpolationEnabled:NO];
        MbLiRequestIdrFrame(self->_librarySlot);

        Log(LOG_I, @"Frame interpolation stopped");
    });
}

- (void)appDidEnterBackground {
    _appInBackground = YES;
}

- (void)appWillEnterForeground {
    _appInBackground = NO;
    // Don't count the time in the background as missed vsyncs.
    atomic_store(&_vsyncResetRequested, true);
}

#pragma mark Display link thread

// Runs the block on the thread the display link is scheduled on: its own
// thread for Queue pacing, otherwise the main thread.
- (void)performOnDisplayLinkThread:(dispatch_block_t)block {
    NSThread *thread = _displayLinkThread;
    CFRunLoopRef runLoop = _displayLinkRunLoop;
    if (thread == nil || runLoop == NULL) {
        if ([NSThread isMainThread]) {
            block();
        } else {
            dispatch_async(dispatch_get_main_queue(), block);
        }
        return;
    }
    if ([NSThread currentThread] == thread) {
        block();
        return;
    }
    CFRunLoopPerformBlock(runLoop, kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(runLoop);
}

// Invalidates the display link on its own thread and waits (briefly) for
// that, so no callback is still running when the caller tears down.
- (void)invalidateDisplayLink {
    CADisplayLink *link;
    @synchronized (self) {
        // Take it, so a second call (stop and cleanup both do) is a no-op
        // instead of waiting on a thread that has already exited.
        link = _displayLink;
        _displayLink = nil;
    }
    if (link == nil) {
        return;
    }
    NSThread *thread = _displayLinkThread;
    if (thread == nil || [NSThread currentThread] == thread || thread.isFinished) {
        [link invalidate];
        return;
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [self performOnDisplayLinkThread:^{
        [link invalidate];
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC)) != 0) {
        Log(LOG_W, @"Display link thread didn't answer; invalidating from this thread");
        [link invalidate];
    }
}

- (void)startDisplayLinkThread {
    CADisplayLink *link = _displayLink;
    __block CFRunLoopRef runLoop = NULL;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        runLoop = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
        [link addToRunLoop:[NSRunLoop currentRunLoop] forMode:NSRunLoopCommonModes];
        dispatch_semaphore_signal(ready);
        // Returns once the display link is invalidated (no sources left).
        CFRunLoopRun();
    }];
    thread.name = @"Moonbeam display link";
    thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [thread start];
    dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
    if (_displayLinkRunLoop != NULL) {
        CFRelease(_displayLinkRunLoop);
    }
    _displayLinkRunLoop = runLoop;
    _displayLinkThread = thread;
}

- (BOOL)displayLinkOnOwnThread {
    return _usesDisplayLinkThread;
}

# pragma mark DisplayLink vsync callback

static double MachSeconds(uint64_t ticks) {
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)ticks * tb.numer / tb.denom / 1e9;
}

- (void)startStallWatchdog {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_stallTimer) return;
        __weak typeof(self) weakSelf = self;
        self->_stallTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(self->_stallTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(self->_stallTimer, ^{ [weakSelf checkVideoStall]; });
        dispatch_resume(self->_stallTimer);
    });
}

- (void)stopStallWatchdog {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_stallTimer) {
            dispatch_source_cancel(self->_stallTimer);
            self->_stallTimer = nil;
        }
    });
}

// Main queue, once a second.
- (void)checkVideoStall {
    uint64_t last = atomic_load(&_lastVideoArrival);
    if (last == 0 || _stallReported) return;  // the library handles a stream that never starts
    uint64_t now = mach_absolute_time();
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        // Suspended apps get no frames; start counting again when back.
        atomic_store(&_lastVideoArrival, now);
        return;
    }
    double gap = MachSeconds(now - last);
    if (gap < 3) return;
    CFTimeInterval t = CACurrentMediaTime();
    if (gap >= 12) {
        _stallReported = YES;
        Log(LOG_W, @"No video for %.0f s after keyframe requests; reporting a stalled stream", gap);
        id<ConnectionCallbacks> callbacks = _callbacks;
        if ([callbacks respondsToSelector:@selector(videoStalled)]) [callbacks videoStalled];
        return;
    }
    if (t - _lastStallIdrRequest >= 3) {
        _lastStallIdrRequest = t;
        Log(LOG_W, @"No video for %.1f s; requesting a keyframe", gap);
        MbLiRequestIdrFrame(self->_librarySlot);
    }
}

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate fullRange:(BOOL)fullRange
{
    [self startStallWatchdog];
    self->_videoFormat = videoFormat;
    self->_frameRate = frameRate;
    self->_fullRange = fullRange;
    self->_configuredFullRange = fullRange;
    self->_request10BitCodec = (videoFormat & VIDEO_FORMAT_MASK_10BIT) != 0;
    self->_requestYUV444 = (videoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;
    self.decoderOutputFormat = (VideoDecoderOutputFormat){
        .bitDepth = _request10BitCodec ? 10 : 8,
        .yuv444 = _requestYUV444,
        .fullRange = _fullRange,
    };

    // reset plot data in case we've already used it for a previous renderer
    [[ImGuiPlots sharedInstance] clearData];

    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* settings = [dataMan getSettings];
    if ([settings.renderingBackend integerValue] == RENDER_AVSB) {
        _renderingBackend = RENDER_AVSB;
        
        if (kEnableFrameInterpolation) {
            _frameInterpolator = [[FrameInterpolator alloc]
                initWithMaximumDimension:settings.interpolationMaximumDimension.integerValue
                maximumPixelCount:settings.interpolationMaximumPixelCount.integerValue];
            _frameInterpolator.isEnabled = YES;
        }
        
        // Choose the appropriate selector based on frame pacing mode
        SEL displayLinkSelector;
        if (_framePacingMode == FramePacingModeLegacy || _framePacingMode == FramePacingModeOff) {
            // Legacy frame pacing or Off mode: use simple displayLinkCallback
            displayLinkSelector = @selector(displayLinkCallback:);
        } else {
            // PACING_MODE_VSYNC:
            // Deliver 1 frame at each vsync interval. Ignores server pts timestamps.
            // Drop frames intelligently to maintain chosen queue size.
            // Queue-based frame pacing: use renderModeAVSB
            displayLinkSelector = @selector(renderModeAVSB:);
        }
        
        [self invalidateDisplayLink];
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:displayLinkSelector];

        NSInteger targetFrameRate = [self displayLinkFrameRateForInterpolationEnabled:self->_frameInterpolator != nil];

        if (@available(iOS 15.0, tvOS 15.0, *)) {
            _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(targetFrameRate, targetFrameRate, targetFrameRate);
        }
        else {
            _displayLink.preferredFramesPerSecond = targetFrameRate;
        }
        if (_usesDisplayLinkThread) {
            // Its own thread, so main-thread work can't delay vsync callbacks.
            [self startDisplayLinkThread];
        } else {
            // Common modes, so it keeps firing while something on screen is scrolled or dragged.
            [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    } else {
        _renderingBackend = RENDER_METAL;
        // RENDER_METAL begins in StreamFrameViewController.
    }
}


- (OSStatus)setupDecompressionSessionWithAttributes:(NSDictionary *)destinationPixelBufferAttributes
                                formatDescription:(CMVideoFormatDescriptionRef)formatDescription {
    // This method is called from within synchronized block, so no additional sync needed here
    if (_decompressionSession != NULL) {
        VTDecompressionSessionInvalidate(_decompressionSession);
        CFRelease(_decompressionSession);
        _decompressionSession = nil;
    }

    OSStatus status = VTDecompressionSessionCreate(kCFAllocatorDefault,
                                                   formatDescription,
                                                   nil,
                                                   (__bridge CFDictionaryRef)destinationPixelBufferAttributes,
                                                   nil,
                                                   &_decompressionSession);
    if (status != noErr) {
        Log(LOG_E, @"Failed to create VTDecompressionSession, status %d", status);
    }
    return status;
}

- (void)setupDecompressionSessionForFormatDescription:(CMVideoFormatDescriptionRef)formatDescription {
    // Negotiation is only a fallback
    VideoBitstreamFormat *streamFormat = [VideoBitstreamFormatProbe probeFormatDescription:formatDescription];
    _request10BitCodec = (_videoFormat & VIDEO_FORMAT_MASK_10BIT) != 0;
    _requestYUV444 = (_videoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;
    _fullRange = _configuredFullRange;
    if (streamFormat != nil) {
        BOOL actual10Bit = streamFormat.bitDepth == 10;
        BOOL actualYUV444 = streamFormat.chromaFormat == 3;
        if (actual10Bit != _request10BitCodec || actualYUV444 != _requestYUV444) {
            Log(LOG_W, @"Bitstream layout differs from negotiation: negotiated %d-bit %@, actual %ld-bit %@; using actual layout for VT output",
                _request10BitCodec ? 10 : 8, _requestYUV444 ? @"4:4:4" : @"4:2:0",
                (long)streamFormat.bitDepth, actualYUV444 ? @"4:4:4" : @"4:2:0");
        }
        _request10BitCodec = actual10Bit;
        _requestYUV444 = actualYUV444;
        if (streamFormat.fullRange != nil) {
            _fullRange = streamFormat.fullRange.boolValue;
            if (_fullRange != _configuredFullRange) {
                Log(LOG_W, @"Bitstream color range differs from configuration: configured %@, actual %@; using actual range for VT output",
                    _configuredFullRange ? @"Full" : @"Limited", _fullRange ? @"Full" : @"Limited");
            }
        }
    } else {
        Log(LOG_W, @"Could not probe a supported bitstream layout; using negotiated %d-bit %@ for VT output",
            _request10BitCodec ? 10 : 8, _requestYUV444 ? @"4:4:4" : @"4:2:0");
    }
    // Publish both values together, after probe/fallback selection. Do not
    // overwrite _videoFormat: it still describes the connection negotiation.
    self.decoderOutputFormat = (VideoDecoderOutputFormat){
        .bitDepth = _request10BitCodec ? 10 : 8,
        .yuv444 = _requestYUV444,
        .fullRange = _fullRange,
    };
#if TARGET_OS_SIMULATOR
    NSNumber *pixelFormat = @(kCVPixelFormatType_32BGRA);
    NSMutableDictionary *destinationPixelBufferAttributes = [@{
        (id)kCVPixelBufferPixelFormatTypeKey : pixelFormat,
        (id)kCVPixelBufferIOSurfacePropertiesKey : @{
            (id)kIOSurfaceIsGlobal : @YES
        },
    } mutableCopy];
#else
    NSNumber *nativePixelFormat = nil;
    if (_requestYUV444) {
        NSNumber *frFormat = _request10BitCodec ? @(kCVPixelFormatType_444YpCbCr10BiPlanarFullRange) : @(kCVPixelFormatType_444YpCbCr8BiPlanarFullRange);
        NSNumber *vrFormat = _request10BitCodec ? @(kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange) : @(kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange);
        nativePixelFormat = self->_fullRange ? frFormat : vrFormat;
    } else {
        NSNumber *frFormat = _request10BitCodec ? @(kCVPixelFormatType_420YpCbCr10BiPlanarFullRange) : @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
        NSNumber *vrFormat = _request10BitCodec ? @(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
        nativePixelFormat = self->_fullRange ? frFormat : vrFormat;
    }
    BOOL interpolationRequested = self->_frameInterpolator != nil;
    OSType interpolationPixelFormat = 0;
    if (interpolationRequested) {
        interpolationPixelFormat = [FrameInterpolator supportedPixelFormatClosestTo:nativePixelFormat.unsignedIntValue];
        if (interpolationPixelFormat == 0) {
            LogOnce(LOG_W, @"Frame interpolation disabled because the device reports no supported pixel format");
            [self->_frameInterpolator reset];
            self->_frameInterpolator = nil;
            interpolationRequested = NO;
            [self restartDisplayLinkForInterpolationEnabled:NO];
        }
    }
    NSNumber *pixelFormat = interpolationRequested ? @(interpolationPixelFormat) : nativePixelFormat;
    if (interpolationRequested) {
        LogOnce(LOG_I, @"Frame interpolation enabled; requesting pixel format %@ from VTDecompressionSession", pixelFormat);
    }
    NSMutableDictionary *destinationPixelBufferAttributes = [@{
        (id)kCVPixelBufferPixelFormatTypeKey : pixelFormat
    } mutableCopy];
    if (interpolationRequested) {
        destinationPixelBufferAttributes[(id)kCVPixelBufferIOSurfacePropertiesKey] = @{};
    }
#endif

    if (@available(iOS 17.0, tvOS 17.0, *)) {
        destinationPixelBufferAttributes[(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder] = @YES;
        destinationPixelBufferAttributes[(id)kVTDecompressionPropertyKey_GeneratePerFrameHDRDisplayMetadata] = @YES;
    }

#if !TARGET_OS_SIMULATOR
    if (!interpolationRequested) {
        [self setupDecompressionSessionWithAttributes:destinationPixelBufferAttributes formatDescription:formatDescription];
        return;
    }

    OSStatus status = [self setupDecompressionSessionWithAttributes:destinationPixelBufferAttributes formatDescription:formatDescription];
    if (status != noErr) {
        Log(LOG_W, @"Falling back from frame-interpolation decode output %@ to native pixel format %@", pixelFormat, nativePixelFormat);
        [self->_frameInterpolator reset];
        self->_frameInterpolator = nil;
        destinationPixelBufferAttributes = [@{
            (id)kCVPixelBufferPixelFormatTypeKey : nativePixelFormat
        } mutableCopy];
        if (@available(iOS 17.0, tvOS 17.0, *)) {
            destinationPixelBufferAttributes[(id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder] = @YES;
            destinationPixelBufferAttributes[(id)kVTDecompressionPropertyKey_GeneratePerFrameHDRDisplayMetadata] = @YES;
        }
        [self setupDecompressionSessionWithAttributes:destinationPixelBufferAttributes formatDescription:formatDescription];

        [self restartDisplayLinkForInterpolationEnabled:NO];
    }
#else
    [self setupDecompressionSessionWithAttributes:destinationPixelBufferAttributes formatDescription:formatDescription];
#endif
    return;
}

- (void) checkDisplayLayer {
    // Check for issues with the SampleBuffer, this should be much less likely since
    // AVSB is not actually decoding the frames anymore
    if (self->_displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
        // Log(LOG_E, @"Display layer rendering failed: %@", _displayLayer.error);

        // Recover the display layer on the main thread without touching the
        // compressed format or the active decompression session.
        [self->_displayLayer flushAndRemoveImage];
        [self updateDisplayLayerLayout];

        // Request an IDR frame to initialize the new decoder
        MbLiRequestIdrFrame(self->_librarySlot);
    }
}

int MbDrSubmitDecodeUnit(int slot, PDECODE_UNIT decodeUnit);

#pragma mark DisplayLink - Frame Pacing - Vsync with FrameQueue

/*
// This frame pacing method was inspired by the behavior of moonlight-qt's Pacer class, although it has evolved
// a few additional features. Incoming frames from Sunshine are asynchronously processed into a queue by the VideoRecv thread.
// DisplayLink calls us every vsync we we try to present the most recent frame. We try to maintain a user-configurable buffer
// of 1-5 frames. If the buffer is full, every other frame is dropped which just appears to the user as a lower framerate stream. */
- (void)renderModeAVSB:(CADisplayLink *)link {
    // NSTimeInterval current = link.targetTimestamp;
    // NSLog(@"link %f", link.duration);
    // previousLinkTime = current;
    
    CFTimeInterval start = link.timestamp;
    CFTimeInterval targetTime = link.targetTimestamp;
    static CFTimeInterval lastTargetLocal = 0.0f;
    CFTimeInterval dl0 = CACurrentMediaTime();

    // Count callbacks, and vsyncs that went by without one (display link thread busy).
    atomic_fetch_add_explicit(&_vsyncCallbacks, 1, memory_order_relaxed);
    if (atomic_exchange(&_vsyncResetRequested, false)) {
        _lastVsyncTimestamp = 0;
    }
    CFTimeInterval vsyncPeriod = targetTime - start;
    if (_lastVsyncTimestamp != 0 && vsyncPeriod > 0) {
        long skipped = lround((start - _lastVsyncTimestamp) / vsyncPeriod) - 1;
        if (skipped > 0 && skipped < 1000) {
            atomic_fetch_add_explicit(&_vsyncMissed, (int)skipped, memory_order_relaxed);
        }
    }
    _lastVsyncTimestamp = start;
     
    /*
    static int lateCallbacks = 0;
    if (dl0 > nextFrameTime) {
        // we already missed it, count how often this happens
        lateCallbacks++;
        return;
    }*/
    
    [self checkDisplayLayer];
    
    CFTimeInterval waitFor = targetTime - dl0;
    
    /*
    if (waitFor < 0.001f) {
        NSLog(@"waitFor %f", waitFor);
        // waitFor = isIPhone ? waitFor : 0.0f;
        waitFor = 0.0f;
    }
    */
        
    if(_needRequeuing ? _frameQueue.count>MAX(_queueSize-1,0) : true){
    // if(true){
        _needRequeuing = false;
        // Async dequeue only keeps a main-thread display link from blocking; on
        // its own thread, waiting here is fine and avoids a hop to main.
        if(_asyncFrameDequeue && _displayLinkThread == nil){
            [_frameQueue dequeueWithTimeout:waitFor completion:^(Frame *frame) {
                if (!frame) {
                    atomic_fetch_add_explicit(&self->_vsyncEmpty, 1, memory_order_relaxed);
                }
                if (frame) {
                    // LogOnce(LOG_I, @"Frame pacing: using AVSampleBufferDisplayLayer target %f Hz with %d FPS stream", 1.0f / (deadline - start), self->_frameRate);
                    [self renderFrame:frame atTime:CMTimeMakeWithSeconds(targetTime, NSEC_PER_SEC)];
                }
            }];
        }
        else{
            Frame *frame = [_frameQueue dequeueWithTimeoutSync:waitFor];
            if (!frame) {
                atomic_fetch_add_explicit(&_vsyncEmpty, 1, memory_order_relaxed);
            }
            if (frame) {
                // CFTimeInterval dl1 = CACurrentMediaTime();
                
                // LogOnce(LOG_I, @"Frame pacing: using AVSampleBufferDisplayLayer target %f Hz with %d FPS stream", 1.0f / (deadline - start), self->_frameRate);
                
                // The system works best with properly timed video frames, which we time to the end of the next vsync period,
                // the earliest they can be displayed due to double-buffering.
                CFTimeInterval targetLocal = targetTime;
                
                [self renderFrame:frame atTime:CMTimeMakeWithSeconds(targetLocal, NSEC_PER_SEC)];
                
#ifdef DISPLAYLINK_VERBOSE
                Log(LOG_I, @"[%.3f] rendering frame %d, waitFor %.3f ms, overhead %.3f ms, lateCallbacks %d, queue size %d",
                    deadline, frame.frameNumber, waitFor * 1000.0, avgOverhead * 1000.0, lateCallbacks, [_frameQueue count]);
#endif
                
                // Update metrics
                if (lastTargetLocal != 0) {
                    CFTimeInterval frametime = targetLocal - lastTargetLocal;
                    if (frametime > targetTime - start + 0.0005f) {
                        // we missed a callback
                        // Log(LOG_W, @"*** slow frametime %.3f ms", frametime * 1000.0);
                    }
                    if (!self->_appInBackground) {
                        [[ImGuiPlots sharedInstance] observeFloat:PLOT_FRAMETIME value:frametime * 1000.0];
                    }
                }
                lastTargetLocal = targetLocal;
            }
        }
    }
    atomic_fetch_add_explicit(&_vsyncBusyUs, (int_fast64_t)((CACurrentMediaTime() - dl0) * 1e6), memory_order_relaxed);
}

- (void)takeVsyncCounters:(int *)callbacks missed:(int *)missed empty:(int *)empty busyMs:(double *)busyMs {
    *callbacks = atomic_exchange_explicit(&_vsyncCallbacks, 0, memory_order_relaxed);
    *missed = atomic_exchange_explicit(&_vsyncMissed, 0, memory_order_relaxed);
    *empty = atomic_exchange_explicit(&_vsyncEmpty, 0, memory_order_relaxed);
    *busyMs = atomic_exchange_explicit(&_vsyncBusyUs, 0, memory_order_relaxed) / 1000.0;
}

- (NSInteger)maxRefreshRate {
    return _maxRefreshRate;
}

- (BOOL)usesAsyncFrameDequeue {
    return _asyncFrameDequeue && !_usesDisplayLinkThread;
}

#pragma mark DisplayLink - Legacy Frame Pacing

// Legacy frame pacing callback - matches upstream/Integration behavior exactly
- (void)displayLinkCallback:(CADisplayLink *)sender
{
    VIDEO_FRAME_HANDLE handle;
    PDECODE_UNIT du;
    
    while (MbLiPollNextVideoFrame(_librarySlot, &handle, &du)) {
        MbLiCompleteVideoFrame(_librarySlot, handle, MbDrSubmitDecodeUnit(_librarySlot, du));
        
        // Skip frame pacing logic if frame pacing is off
        if (_framePacingMode != FramePacingModeOff) {
            // Calculate the actual display refresh rate
            double displayRefreshRate = 1 / (_displayLink.targetTimestamp - _displayLink.timestamp);
            
            // Only pace frames if the display refresh rate is >= 90% of our stream frame rate.
            // Battery saver, accessibility settings, or device thermals can cause the actual
            // refresh rate of the display to drop below the physical maximum.
            if (displayRefreshRate >= _frameRate * 0.9f) {
                // Keep one pending frame to smooth out gaps due to
                // network jitter at the cost of 1 frame of latency
                if (MbLiGetPendingVideoFrames(_librarySlot) == 1) {
                    break;
                }
            }
        }
    }
}

// Render frame at a specific targetTime
- (void)renderFrame:(Frame *)frame atTime:(CMTime)targetTime {
    // if (kEnableFrameInterpolation && self->_frameInterpolator != nil) {
        // [self logColorMetadataForFrameIfNeeded:frame];
    // }
    
    CMSampleBufferSetOutputPresentationTimeStamp(frame.sampleBuffer, targetTime);

    if (_enableTimebase && [self->_displayLayer controlTimebase] == NULL) {
        // On first frame, set timebase to the initial presentation time.
        // This will let us present frames using the local clock (vsync pacing) or
        // the pts timestamps from the host.
        CMTimebaseRef timebase = NULL;
        CMTimebaseCreateWithSourceClock(CFAllocatorGetDefault(), CMClockGetHostTimeClock(), &timebase);

        // Set the timebase to the initial pts here
        CMTime pts = CMSampleBufferGetOutputPresentationTimeStamp(frame.sampleBuffer);
        CMTimebaseSetTime(timebase, pts);
        CMTimebaseSetRate(timebase, 1.0);

        [self->_displayLayer setControlTimebase:timebase];
        if (timebase) {
            CFRelease(timebase);
        }
        Log(LOG_I, @"Setting timebase for stream to %d / %d", pts.value, pts.timescale);
    }

    if(appDidEnterBackgroundWithoutPip) {
        [self->_displayLayer flush];
    }
    else {
        [self->_displayLayer enqueueSampleBuffer:frame.sampleBuffer];
        if (kEnableFrameInterpolation && frame.isInterpolated) {
            atomic_fetch_add_explicit(&_renderedInterpolatedFrameCount, 1, memory_order_relaxed);
        }
    }

#ifdef DISPLAYLINK_VERBOSE
    // Some OS-level metrics I'm not sure what to do with
    if (@available(iOS 17.4, tvOS 17.4, *)) {
        if (frame.frameNumber % 600 == 0) {
            [self->_displayLayer.sampleBufferRenderer loadVideoPerformanceMetricsWithCompletionHandler:^(AVVideoPerformanceMetrics * videoMetrics) {
                Log(LOG_I, @"AVVideoPerformanceMetrics: frames %d, dropped %d (%.1f%%), optimized %d (%.1f%%), accumulatedDelay %f",
                    videoMetrics.totalNumberOfFrames, // The total number of frames that display if no frames drop.
                    videoMetrics.numberOfDroppedFrames, // The total number of frames the system drops prior to decoding or from missing the display deadline
                    ((double)videoMetrics.numberOfDroppedFrames / videoMetrics.totalNumberOfFrames) * 100.0,
                    videoMetrics.numberOfFramesDisplayedUsingOptimizedCompositing, // The total number of full screen frames rendered in a special power-efficient mode that didn’t require compositing with other UI elements.
                    ((double)videoMetrics.numberOfFramesDisplayedUsingOptimizedCompositing / videoMetrics.totalNumberOfFrames) * 100.0,
                    videoMetrics.totalAccumulatedFrameDelay); // The accumulated amount of time between the prescribed presentation times of displayed video frames and their actual time of display.
            }];
        }
    }
#endif

    if (frame.frameType == FRAME_TYPE_IDR) {
        // Ensure the layer is visible now
        self->_displayLayer.hidden = NO;

        // Tell our parent VC to hide the progress indicator
        [self->_callbacks videoContentShown];
    }
}

/*
- (void)logColorMetadataForFrameIfNeeded:(Frame *)frame {
    BOOL *logged = frame.isInterpolated ?
        &_loggedInterpolatedFrameColorMetadata :
        &_loggedSourceFrameColorMetadata;
    if (*logged || frame.sampleBuffer == nil) {
        return;
    }
    *logged = YES;

    CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(frame.sampleBuffer);
    CMFormatDescriptionRef formatDescription = CMSampleBufferGetFormatDescription(frame.sampleBuffer);
    if (imageBuffer == nil) {
        Log(LOG_W, @"[FrameColor] %@ frame has no image buffer",
            frame.isInterpolated ? @"interpolated" : @"source");
        return;
    }

    OSType pixelFormat = CVPixelBufferGetPixelFormatType(imageBuffer);
    char fourCC[5] = {
        (char)((pixelFormat >> 24) & 0xff),
        (char)((pixelFormat >> 16) & 0xff),
        (char)((pixelFormat >> 8) & 0xff),
        (char)(pixelFormat & 0xff),
        '\0'
    };

    CFTypeRef bufferTransfer = CVBufferGetAttachment(
        imageBuffer, kCVImageBufferTransferFunctionKey, NULL);
    CFTypeRef bufferPrimaries = CVBufferGetAttachment(
        imageBuffer, kCVImageBufferColorPrimariesKey, NULL);
    CFTypeRef bufferMatrix = CVBufferGetAttachment(
        imageBuffer, kCVImageBufferYCbCrMatrixKey, NULL);
    CFTypeRef bufferMastering = CVBufferGetAttachment(
        imageBuffer, kCVImageBufferMasteringDisplayColorVolumeKey, NULL);
    CFTypeRef bufferContentLight = CVBufferGetAttachment(
        imageBuffer, kCVImageBufferContentLightLevelInfoKey, NULL);

    CFDictionaryRef extensions = formatDescription != nil ?
        CMFormatDescriptionGetExtensions(formatDescription) : NULL;
    CFTypeRef formatTransfer = extensions != NULL ?
        CFDictionaryGetValue(extensions, kCMFormatDescriptionExtension_TransferFunction) : NULL;
    CFTypeRef formatPrimaries = extensions != NULL ?
        CFDictionaryGetValue(extensions, kCMFormatDescriptionExtension_ColorPrimaries) : NULL;
    CFTypeRef formatMatrix = extensions != NULL ?
        CFDictionaryGetValue(extensions, kCMFormatDescriptionExtension_YCbCrMatrix) : NULL;
    CFTypeRef formatMastering = extensions != NULL ?
        CFDictionaryGetValue(extensions, kCMFormatDescriptionExtension_MasteringDisplayColorVolume) : NULL;
    CFTypeRef formatContentLight = extensions != NULL ?
        CFDictionaryGetValue(extensions, kCMFormatDescriptionExtension_ContentLightLevelInfo) : NULL;

    Log(LOG_I,
        @"[FrameColor] %@ frame: %dx%d pixelFormat=%s (%u); "
         "buffer transfer=%@ primaries=%@ matrix=%@ mastering=%@ contentLight=%@; "
         "format transfer=%@ primaries=%@ matrix=%@ mastering=%@ contentLight=%@",
        frame.isInterpolated ? @"interpolated" : @"source",
        (int)CVPixelBufferGetWidth(imageBuffer),
        (int)CVPixelBufferGetHeight(imageBuffer),
        fourCC,
        (unsigned int)pixelFormat,
        (__bridge id)bufferTransfer,
        (__bridge id)bufferPrimaries,
        (__bridge id)bufferMatrix,
        bufferMastering != NULL ? @"present" : @"nil",
        bufferContentLight != NULL ? @"present" : @"nil",
        (__bridge id)formatTransfer,
        (__bridge id)formatPrimaries,
        (__bridge id)formatMatrix,
        formatMastering != NULL ? @"present" : @"nil",
        formatContentLight != NULL ? @"present" : @"nil");
} */
 
- (void)stop{
    [self stopStallWatchdog];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self invalidateDisplayLink];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_displayLinkRunLoop != NULL) {
        CFRelease(_displayLinkRunLoop);
    }
    if (_formatDesc != NULL) {
        CFRelease(_formatDesc);
    }
    if (_formatDescImageBuffer != NULL) {
        CFRelease(_formatDescImageBuffer);
    }
}

- (void)cleanup{
    [self stopStallWatchdog];
    @synchronized([VideoDecoderRenderer class]) {
        if (sActiveRenderer == self) {
            sActiveRenderer = nil;
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_frameQueue stopForOwner:self];
        
        if (self->_renderingBackend == RENDER_AVSB) {
            [self invalidateDisplayLink];
        }
        @synchronized(self) {
            if (self->_decompressionSession != NULL) {
                VTDecompressionSessionInvalidate(self->_decompressionSession);
                CFRelease(self->_decompressionSession);
                self->_decompressionSession = nil;
            }
        }
        if (self->_frameInterpolator != nil) {
            [self->_frameInterpolator reset];
        }
    });
}

#define NALU_START_PREFIX_SIZE 3
#define NAL_LENGTH_PREFIX_SIZE 4

- (void)updateAnnexBBufferForRange:(CMBlockBufferRef)frameBuffer dataBlock:(CMBlockBufferRef)dataBuffer offset:(int)offset length:(int)nalLength
{
    OSStatus status;
    size_t oldOffset = CMBlockBufferGetDataLength(frameBuffer);

    // Append a 4 byte buffer to the frame block for the length prefix
    status = CMBlockBufferAppendMemoryBlock(frameBuffer, NULL,
                                            NAL_LENGTH_PREFIX_SIZE,
                                            kCFAllocatorDefault, NULL, 0,
                                            NAL_LENGTH_PREFIX_SIZE, 0);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferAppendMemoryBlock failed: %d", (int)status);
        return;
    }

    // Write the length prefix to the new buffer
    const int dataLength = nalLength - NALU_START_PREFIX_SIZE;
    const uint8_t lengthBytes[] = {(uint8_t)(dataLength >> 24), (uint8_t)(dataLength >> 16),
                                   (uint8_t)(dataLength >> 8), (uint8_t)dataLength};
    status = CMBlockBufferReplaceDataBytes(lengthBytes, frameBuffer,
                                           oldOffset, NAL_LENGTH_PREFIX_SIZE);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferReplaceDataBytes failed: %d", (int)status);
        return;
    }

    // Attach the data buffer to the frame buffer by reference
    status = CMBlockBufferAppendBufferReference(frameBuffer, dataBuffer, offset + NALU_START_PREFIX_SIZE, dataLength, 0);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferAppendBufferReference failed: %d", (int)status);
        return;
    }
}

// Much of this logic comes from Chrome
- (CMVideoFormatDescriptionRef)createAV1FormatDescriptionForIDRFrame:(NSData*)frameData {
    NSMutableDictionary* extensions = [[NSMutableDictionary alloc] init];

    // Read the sequence header OBU and build the av1C box from it
    AV1SequenceInfo seq;
    NSMutableData* av1c = [NSMutableData dataWithLength:frameData.length + 4];
    size_t av1cLength = 0;
    if (AV1ParseSequence(frameData.bytes, frameData.length, &seq, av1c.mutableBytes, &av1cLength) < 0) {
        Log(LOG_E, @"No valid AV1 sequence header in IDR frame!");
        return nil;
    }
    av1c.length = av1cLength;
    Log(LOG_I, @"av1C block is %zu bytes", av1cLength);

#define SET_CFSTR_EXTENSION(key, value) extensions[(__bridge NSString*)key] = (__bridge NSString*)(value)
#define SET_EXTENSION(key, value) extensions[(__bridge NSString*)key] = (value)

    SET_EXTENSION(kCMFormatDescriptionExtension_FormatName, @"av01");

    // We use the value for YUV without alpha, same as Chrome
    // https://developer.apple.com/library/archive/qa/qa1183/_index.html
    SET_EXTENSION(kCMFormatDescriptionExtension_Depth, @24);

    switch (seq.colorPrimaries) {
        case 1: // CP_BT_709
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_ITU_R_709_2);
            break;

        case 6: // CP_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_SMPTE_C);
            break;

        case 9: // CP_BT_2020
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_ITU_R_2020);
            break;

        default:
            Log(LOG_W, @"Unsupported color_primaries value: %d", seq.colorPrimaries);
            break;
    }

    switch (seq.transferCharacteristics) {
        case 1: // TC_BT_709
        case 6: // TC_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_709_2);
            break;

        case 7: // TC_SMPTE_240
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_SMPTE_240M_1995);
            break;

        case 8: // TC_LINEAR
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_Linear);
            break;

        case 14: // TC_BT_2020_10_BIT
        case 15: // TC_BT_2020_12_BIT
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_2020);
            break;

        case 16: // TC_SMPTE_2084
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ);
            break;

        case 17: // TC_HLG
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG);
            break;

        default:
            Log(LOG_W, @"Unsupported transfer_characteristics value: %d", seq.transferCharacteristics);
            break;
    }

    switch (seq.matrixCoefficients) {
        case 1: // MC_BT_709
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2);
            break;

        case 6: // MC_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4);
            break;

        case 7: // MC_SMPTE_240
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995);
            break;

        case 9: // MC_BT_2020_NCL
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_2020);
            break;

        default:
            Log(LOG_W, @"Unsupported matrix_coefficients value: %d", seq.matrixCoefficients);
            break;
    }

    Log(LOG_I, @"AV1 video range: %@", seq.colorRange == 1 ? @"full" : @"limited");
    SET_EXTENSION(kCMFormatDescriptionExtension_FullRangeVideo, @(seq.colorRange == 1));

    // Progressive content
    SET_EXTENSION(kCMFormatDescriptionExtension_FieldCount, @(1));

    switch (seq.chromaSamplePosition) {
        case 1: // CSP_VERTICAL
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ChromaLocationTopField,
                                kCMFormatDescriptionChromaLocation_Left);
            break;

        case 2: // CSP_COLOCATED
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ChromaLocationTopField,
                                kCMFormatDescriptionChromaLocation_TopLeft);
            break;

        default:
            Log(LOG_W, @"Unsupported chroma_sample_position value: %d", seq.chromaSamplePosition);
            break;
    }

    if (_contentLightLevelInfo) {
        SET_EXTENSION(kCMFormatDescriptionExtension_ContentLightLevelInfo, _contentLightLevelInfo);
    }

    if (_masteringDisplayColorVolume) {
        SET_EXTENSION(kCMFormatDescriptionExtension_MasteringDisplayColorVolume, _masteringDisplayColorVolume);
    }

    // Referenced the VP9 code in Chrome that performs a similar function
    // https://source.chromium.org/chromium/chromium/src/+/main:media/gpu/mac/vt_config_util.mm;drc=977dc02c431b4979e34c7792bc3d646f649dacb4;l=155
    extensions[(__bridge NSString*)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] =
        @{
            @"av1C" : av1c,
        };
    extensions[@"BitsPerComponent"] = @(seq.bitDepth);

#undef SET_EXTENSION
#undef SET_CFSTR_EXTENSION

    // AV1 doesn't have a special format description function like H.264 and HEVC have, so we just use the generic one
    CMVideoFormatDescriptionRef formatDesc = NULL;
    OSStatus status = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_AV1,
                                                     seq.maxFrameWidth, seq.maxFrameHeight,
                                                     (__bridge CFDictionaryRef)extensions,
                                                     &formatDesc);
    if (status != noErr) {
        Log(LOG_E, @"Failed to create AV1 format description: %d", (int)status);
        formatDesc = NULL;
    }

    LogOnce(LOG_I, @"AV1 extensions: %@", extensions);
    LogOnce(LOG_I, @"AV1 format description: %@", formatDesc);

    return formatDesc;
}

#pragma mark VideoRecv thread - Decoder

// This function must free data for bufferType == BUFFER_TYPE_PICDATA
- (int)submitDecodeBuffer:(unsigned char *)data
                   length:(int)length
               bufferType:(int)bufferType
               decodeUnit:(PDECODE_UNIT)du
          decodeStartTime:(CFTimeInterval)decodeStartTime
{
    OSStatus status;
    atomic_store(&_lastVideoArrival, mach_absolute_time());

    // Construct a new format description object each time we receive an IDR frame
    if (du->frameType == FRAME_TYPE_IDR) {
        if (bufferType != BUFFER_TYPE_PICDATA) {
            if (bufferType == BUFFER_TYPE_VPS || bufferType == BUFFER_TYPE_SPS || bufferType == BUFFER_TYPE_PPS) {
                // Add new parameter set into the parameter set array
                int startLen = data[2] == 0x01 ? 3 : 4;
                [_parameterSetBuffers addObject:[NSData dataWithBytes:&data[startLen] length:length - startLen]];
            }

            // Data is NOT to be freed here. It's a direct usage of the caller's buffer.

            // No frame data to submit for these NALUs
            return DR_OK;
        }

        // Create the new format description when we get the first picture data buffer of an IDR frame.
        // This is the only way we know that there is no more CSD for this frame.
        //
        // NB: This logic depends on the fact that we submit all picture data in one buffer!

        // Free the old format description
        if (_formatDesc != NULL) {
            CFRelease(_formatDesc);
            _formatDesc = NULL;
        }

        if (_videoFormat & VIDEO_FORMAT_MASK_H264) {
            // Construct parameter set arrays for the format description
            size_t parameterSetCount = [_parameterSetBuffers count];
            const uint8_t* parameterSetPointers[parameterSetCount];
            size_t parameterSetSizes[parameterSetCount];
            for (int i = 0; i < parameterSetCount; i++) {
                NSData* parameterSet = _parameterSetBuffers[i];
                parameterSetPointers[i] = parameterSet.bytes;
                parameterSetSizes[i] = parameterSet.length;
            }

            Log(LOG_I, @"Constructing new H264 format description");
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,
                                                                         parameterSetCount,
                                                                         parameterSetPointers,
                                                                         parameterSetSizes,
                                                                         NAL_LENGTH_PREFIX_SIZE,
                                                                         &_formatDesc);
            if (status != noErr) {
                Log(LOG_E, @"Failed to create H264 format description: %d", (int)status);
                _formatDesc = NULL;
            }

            LogOnce(LOG_I, @"H264 format description: %@", _formatDesc);

            // Free parameter set buffers after submission
            [_parameterSetBuffers removeAllObjects];
        }
        else if (_videoFormat & VIDEO_FORMAT_MASK_H265) {
            // Construct parameter set arrays for the format description
            size_t parameterSetCount = [_parameterSetBuffers count];
            const uint8_t* parameterSetPointers[parameterSetCount];
            size_t parameterSetSizes[parameterSetCount];
            for (int i = 0; i < parameterSetCount; i++) {
                NSData* parameterSet = _parameterSetBuffers[i];
                parameterSetPointers[i] = parameterSet.bytes;
                parameterSetSizes[i] = parameterSet.length;
            }

            Log(LOG_I, @"Constructing new HEVC format description");

            NSMutableDictionary* videoFormatParams = [[NSMutableDictionary alloc] init];

            if (_contentLightLevelInfo) {
                [videoFormatParams setObject:_contentLightLevelInfo forKey:(__bridge NSString*)kCMFormatDescriptionExtension_ContentLightLevelInfo];
            }

            if (_masteringDisplayColorVolume) {
                [videoFormatParams setObject:_masteringDisplayColorVolume forKey:(__bridge NSString*)kCMFormatDescriptionExtension_MasteringDisplayColorVolume];
            }

            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(kCFAllocatorDefault,
                                                                         parameterSetCount,
                                                                         parameterSetPointers,
                                                                         parameterSetSizes,
                                                                         NAL_LENGTH_PREFIX_SIZE,
                                                                         (__bridge CFDictionaryRef)videoFormatParams,
                                                                         &_formatDesc);

            if (status != noErr) {
                Log(LOG_E, @"Failed to create HEVC format description: %d", (int)status);
                _formatDesc = NULL;
            }

            LogOnce(LOG_I, @"HEVC format description: %@", _formatDesc);

            // Free parameter set buffers after submission
            [_parameterSetBuffers removeAllObjects];
        }
        else if (_videoFormat & VIDEO_FORMAT_MASK_AV1) {
            NSData* fullFrameData = [NSData dataWithBytesNoCopy:data length:length freeWhenDone:NO];

            Log(LOG_I, @"Constructing new AV1 format description");
            _formatDesc = [self createAV1FormatDescriptionForIDRFrame:fullFrameData];
        }
        else {
            // Unsupported codec!
            abort();
        }

        // Only VideoRecv reads the compressed format. Send scalar layout state
        // to the main thread instead of letting layout retain/release this object.
        if (_formatDesc != NULL) {
            CMVideoDimensions dimensions = CMVideoFormatDescriptionGetDimensions(_formatDesc);
            if (dimensions.width > 0 && dimensions.height > 0) {
                float newAspectRatio = (float)dimensions.width / (float)dimensions.height;
                if (fabsf(newAspectRatio - _decodedAspectRatio) > 0.001f) {
                    Log(LOG_I, @"Resolution change detected in IDR frame: %dx%d (aspect ratio %.4f -> %.4f)",
                        dimensions.width, dimensions.height, _decodedAspectRatio, newAspectRatio);
                    _decodedAspectRatio = newAspectRatio;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        self->_streamAspectRatio = newAspectRatio;
                        if ([self->_view respondsToSelector:@selector(setStreamAspectRatio:)]) {
                            self->_view.streamAspectRatio = newAspectRatio;
                        }
                        [self updateDisplayLayerLayout];
                        [[NSNotificationCenter defaultCenter] postNotificationName:@"StreamAspectRatioChanged"
                                                                            object:self
                                                                          userInfo:@{@"aspectRatio": @(newAspectRatio)}];
                    });
                }
            }
        }
    }

    if (_formatDesc == NULL) {
        // Can't decode if we haven't gotten our parameter sets yet
        free(data);
        return DR_NEED_IDR;
    }

    // Now we're decoding actual frame data here
    CMBlockBufferRef frameBlockBuffer;
    CMBlockBufferRef dataBlockBuffer;

    status = CMBlockBufferCreateWithMemoryBlock(NULL, data, length, kCFAllocatorDefault, NULL, 0, length, 0, &dataBlockBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferCreateWithMemoryBlock failed: %d", (int)status);
        free(data);
        return DR_NEED_IDR;
    }

    // From now on, CMBlockBuffer owns the data pointer and will free it when it's dereferenced

    status = CMBlockBufferCreateEmpty(NULL, 0, 0, &frameBlockBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferCreateEmpty failed: %d", (int)status);
        CFRelease(dataBlockBuffer);
        return DR_NEED_IDR;
    }

    // H.264 and HEVC formats require NAL prefix fixups from Annex B to length-delimited
    if (_videoFormat & (VIDEO_FORMAT_MASK_H264 | VIDEO_FORMAT_MASK_H265)) {
        int lastOffset = -1;
        for (int i = 0; i < length - NALU_START_PREFIX_SIZE; i++) {
            // Search for a NALU
            if (data[i] == 0 && data[i+1] == 0 && data[i+2] == 1) {
                // It's the start of a new NALU
                if (lastOffset != -1) {
                    // We've seen a start before this so enqueue that NALU
                    [self updateAnnexBBufferForRange:frameBlockBuffer dataBlock:dataBlockBuffer offset:lastOffset length:i - lastOffset];
                }

                lastOffset = i;
            }
        }

        if (lastOffset != -1) {
            // Enqueue the remaining data
            [self updateAnnexBBufferForRange:frameBlockBuffer dataBlock:dataBlockBuffer offset:lastOffset length:length - lastOffset];
        }
    }
    else {
        // For formats that require no length-changing fixups, just append a reference to the raw data block
        status = CMBlockBufferAppendBufferReference(frameBlockBuffer, dataBlockBuffer, 0, length, 0);
        if (status != noErr) {
            Log(LOG_E, @"CMBlockBufferAppendBufferReference failed: %d", (int)status);
            return DR_NEED_IDR;
        }
    }

    CMSampleBufferRef sampleBuffer;
    CMTime presentationTimeStamp;
    if (_framePacingMode == FramePacingModeLegacy || _framePacingMode == FramePacingModeOff) {
        presentationTimeStamp = CMTimeMake(du->presentationTimeUs / 1000, 1000);
    } else {
        presentationTimeStamp = CMTimeMake((int64_t)du->rtpTimestamp, 90000);
    }
    // Set the current frame's pts, in RTP 90khz units. We will set the duration
    // later in FrameQueue because it requires the next frame's timestamp.
    CMSampleTimingInfo sampleTiming = {
        .duration = kCMTimeInvalid,
        .presentationTimeStamp = presentationTimeStamp,
        .decodeTimeStamp = kCMTimeInvalid,
    };

    status = CMSampleBufferCreateReady(kCFAllocatorDefault,
                                       frameBlockBuffer,
                                       _formatDesc, 1, 1,
                                       &sampleTiming, 0, NULL,
                                       &sampleBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMSampleBufferCreate failed: %d", (int)status);
        CFRelease(dataBlockBuffer);
        CFRelease(frameBlockBuffer);
        return DR_NEED_IDR;
    }

    if (_framePacingMode == FramePacingModeLegacy || _framePacingMode == FramePacingModeOff) {
        // Enqueue the next frame
        if (appDidEnterBackgroundWithoutPip) {
            [self->_displayLayer flush];
            // Frames are being dropped, so the next frame we show must be a keyframe.
            self->_awaitingKeyframeAfterDroppedFrames = YES;
        }
        else {
            // Upstream #185: after the app comes back from the background, the stream used to
            // freeze in Legacy/Off pacing. Frames dropped while backgrounded leave the display
            // layer with only P-frames that reference missing pictures, and iOS may also have
            // failed the layer. Queue pacing recovers via checkDisplayLayer on its display link;
            // these modes never did. Recover here: reset a failed layer, and skip frames until a
            // keyframe arrives (returning DR_NEED_IDR asks the host for one).
            if (self->_displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
                Log(LOG_W, @"Display layer failed, flushing and waiting for a keyframe");
                [self->_displayLayer flush];
                self->_awaitingKeyframeAfterDroppedFrames = YES;
            }

            if (self->_awaitingKeyframeAfterDroppedFrames && du->frameType != FRAME_TYPE_IDR) {
                CFRelease(dataBlockBuffer);
                CFRelease(frameBlockBuffer);
                CFRelease(sampleBuffer);
                return DR_NEED_IDR;
            }

            self->_awaitingKeyframeAfterDroppedFrames = NO;
            [self->_displayLayer enqueueSampleBuffer:sampleBuffer];
        }

        if (du->frameType == FRAME_TYPE_IDR) {
            // Ensure the layer is visible now
            self->_displayLayer.hidden = NO;

            // Tell our parent VC to hide the progress indicator
            [self->_callbacks videoContentShown];
        }
    } else {
        OSStatus decodeStatus = [self decodeFrameWithSampleBuffer:sampleBuffer
                                                      frameNumber:du->frameNumber
                                                        frameType:du->frameType
                                                  decodeStartTime:decodeStartTime];
    }

    // Dereference the buffers
    CFRelease(dataBlockBuffer);
    CFRelease(frameBlockBuffer);
    CFRelease(sampleBuffer);

    return DR_OK;
}

- (OSStatus)decodeFrameWithSampleBuffer:(CMSampleBufferRef)sampleBuffer
                            frameNumber:(int)frameNumber
                              frameType:(int)frameType
                        decodeStartTime:(CFTimeInterval)decodeStartTime {
    CMVideoFormatDescriptionRef frameFormat = CMSampleBufferGetFormatDescription(sampleBuffer);
    // ARC captures a strong owner in the output handler and its queued work.
    // A later IDR may replace _formatDesc before this frame reaches _vtq.
    id frameFormatOwner = (__bridge id)frameFormat;
    // Synchronize access to decompression session to prevent race conditions during background/foreground transitions
    @synchronized(self) {
        // Check if we need to create/recreate the decompression session
        BOOL needsNewSession = (frameType == FRAME_TYPE_IDR || _decompressionSession == nil);

        // Also check if the session might have been invalidated by iOS during background
        if (!needsNewSession && _decompressionSession != nil) {
            Boolean isValid = VTDecompressionSessionCanAcceptFormatDescription(_decompressionSession, frameFormat);
            if (!isValid) {
                Log(LOG_W, @"Decompression session is invalid, needs recreation");
                needsNewSession = YES;
            }
        }

        if (needsNewSession) {
            [self setupDecompressionSessionForFormatDescription:frameFormat];
        }

        if (_decompressionSession == nil) {
            Log(LOG_E, @"Failed to create decompression session");
            return kVTInvalidSessionErr;
        }

        OSStatus status = VTDecompressionSessionDecodeFrameWithOutputHandler(
            _decompressionSession,
            sampleBuffer,
            0,
            NULL,
            ^(OSStatus status, VTDecodeInfoFlags infoFlags, CVImageBufferRef _Nullable imageBuffer, CMTime presentationTimestamp, CMTime presentationDuration) {
                if (status != noErr || !imageBuffer) {
                    NSError *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
                    Log(LOG_E, @"Decompression session error: %@", error);
                    if (status == kVTInvalidSessionErr) {
                        // The session was invalidated by the OS. Destroy our reference
                        // so it gets recreated on the next IDR frame.
                        @synchronized(self) {
                            if (self->_decompressionSession) {
                                VTDecompressionSessionInvalidate(self->_decompressionSession);
                                CFRelease(self->_decompressionSession);
                                self->_decompressionSession = nil;
                            }
                        }
                    }
                    MbLiRequestIdrFrame(self->_librarySlot); // Request an IDR to restart the stream
                    return;
                }

                // Retain the output buffer, without copying pixels. The existing
                // serial processing queue also owns the AVSB format cache now.
                CVPixelBufferRef pixelBuffer = CVPixelBufferRetain((CVPixelBufferRef)imageBuffer);
                dispatch_async(self->_vtq, ^{
                    Frame *frame = nil;
                    if (self->_renderingBackend == RENDER_AVSB) {
                        if (self->_formatDescImageBuffer == NULL || !CMVideoFormatDescriptionMatchesImageBuffer(self->_formatDescImageBuffer, pixelBuffer)) {
                            CMVideoFormatDescriptionRef imageFormat = NULL;
                            OSStatus res = CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixelBuffer, &imageFormat);
                            if (res != noErr) {
                                Log(LOG_E, @"Failed to create video format description from imageBuffer: %d", (int)res);
                                CVPixelBufferRelease(pixelBuffer);
                                return;
                            }
                            if (self->_formatDescImageBuffer != NULL) {
                                CFRelease(self->_formatDescImageBuffer);
                            }
                            self->_formatDescImageBuffer = imageFormat;
                        }

                        CMSampleBufferRef sampleBufferOut = NULL;
                        CMSampleTimingInfo timing = {kCMTimeInvalid, presentationTimestamp, presentationDuration};
                        OSStatus err = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixelBuffer, self->_formatDescImageBuffer, &timing, &sampleBufferOut);
                        CVPixelBufferRelease(pixelBuffer); // The sample buffer retains its image.
                        if (err != noErr) {
                            Log(LOG_E, @"Error creating sample buffer for decompressed image buffer %d", (int)err);
                            return;
                        }
                        // Frame adopts the create reference to sampleBufferOut.
                        frame = [[Frame alloc] initWithSampleBuffer:sampleBufferOut frameNumber:frameNumber frameType:frameType];
                    } else {
                        // Frame adopts the retained pixelBuffer.
                        frame = [[Frame alloc] initWithPixelBufffer:pixelBuffer frameNumber:frameNumber frameType:frameType pts:presentationTimestamp];
                        [frame setFormatDesc:(__bridge CMVideoFormatDescriptionRef)frameFormatOwner];
                    }

                    FrameInterpolator *interpolator = self->_frameInterpolator;
                    if (interpolator != nil && appDidEnterBackgroundWithoutPip) {
                        if (!self->_frameInterpolationPaused) {
                            self->_frameInterpolationPaused = YES;
                            [interpolator setPaused:YES];
                        }
                    }
                    else if (interpolator != nil) {
                        if (self->_frameInterpolationPaused) {
                            self->_frameInterpolationPaused = NO;
                            [interpolator setPaused:NO];
                        }
                        [interpolator processFrame:frame completion:^(NSArray *frames) {
                            dispatch_async(self->_vtq, ^{
                                if (self->_frameInterpolator != interpolator) {
                                    return;
                                }

                                int framesDropped = 0;
                                for (Frame *outputFrame in (NSArray<Frame *> *)frames) {
                                    framesDropped += [self->_frameQueue enqueue:outputFrame withSlackSize:3];
                                }

                                if (!self->_appInBackground) {
                                    static PlotMetrics frameQueueMetrics = {};
                                    [[ImGuiPlots sharedInstance] observeFloatReturnMetrics:PLOT_QUEUED_FRAMES value:[self->_frameQueue count] plotMetrics:&frameQueueMetrics];
                                    [self safeCopyMetricsTo:&self->_frameQueueMetrics from:&frameQueueMetrics];

                                    [[ImGuiPlots sharedInstance] observeFloat:PLOT_DROPPED value:framesDropped];

                                    static CFTimeInterval lastHostFrame = 0.0f;
                                    if (lastHostFrame != 0) {
                                        [[ImGuiPlots sharedInstance] observeFloat:PLOT_HOST_FRAMETIME value:(frame.pts - lastHostFrame) * 1000.0];
                                    }
                                    lastHostFrame = frame.pts;

                                    static PlotMetrics decodeMetrics = {};
                                    [[ImGuiPlots sharedInstance] observeFloatReturnMetrics:PLOT_DECODE value:(CACurrentMediaTime() - decodeStartTime) * 1000.0 plotMetrics:&decodeMetrics];
                                    [self safeCopyMetricsTo:&self->_decodeMetrics from:&decodeMetrics];
                                }
                            });
                        }];
                        return;
                    }

                    int framesDropped = [self->_frameQueue enqueue:frame withSlackSize:3];

                    if (!self->_appInBackground) {
                        static PlotMetrics frameQueueMetrics = {};
                        [[ImGuiPlots sharedInstance] observeFloatReturnMetrics:PLOT_QUEUED_FRAMES value:[self->_frameQueue count] plotMetrics:&frameQueueMetrics];
                        [self safeCopyMetricsTo:&self->_frameQueueMetrics from:&frameQueueMetrics];

                        [[ImGuiPlots sharedInstance] observeFloat:PLOT_DROPPED value:framesDropped];

                        // It's important we capture host metrics on the incoming thread, as this frame object
                        // may have been dropped by the above enqueue
                        static CFTimeInterval lastHostFrame = 0.0f;
                        if (lastHostFrame != 0) {
                            [[ImGuiPlots sharedInstance] observeFloat:PLOT_HOST_FRAMETIME value:(frame.pts - lastHostFrame) * 1000.0];
                        }
                        lastHostFrame = frame.pts;

                        // Decode time is not graphed because it is marked as hidden, but we can use the same mechanism for the value used by stats
                        static PlotMetrics decodeMetrics = {};
                        [[ImGuiPlots sharedInstance] observeFloatReturnMetrics:PLOT_DECODE value:(CACurrentMediaTime() - decodeStartTime) * 1000.0 plotMetrics:&decodeMetrics];
                        [self safeCopyMetricsTo:&self->_decodeMetrics from:&decodeMetrics];
                    }
                });
            });

        return status;
    }
}

- (void)setHdrMode:(BOOL)enabled {
    SS_HDR_METADATA hdrMetadata;

    BOOL hasMetadata = enabled && MbLiGetHdrMetadata(_librarySlot, &hdrMetadata);
    BOOL metadataChanged = NO;

    if (hasMetadata && hdrMetadata.displayPrimaries[0].x != 0 && hdrMetadata.maxDisplayLuminance != 0) {
        // This data is all in big-endian
        struct {
            vector_ushort2 primaries[3];
            vector_ushort2 white_point;
            uint32_t luminance_max;
            uint32_t luminance_min;
        } __attribute__((packed, aligned(4))) mdcv;

        // mdcv is in GBR order while SS_HDR_METADATA is in RGB order
        mdcv.primaries[0].x = __builtin_bswap16(hdrMetadata.displayPrimaries[1].x);
        mdcv.primaries[0].y = __builtin_bswap16(hdrMetadata.displayPrimaries[1].y);
        mdcv.primaries[1].x = __builtin_bswap16(hdrMetadata.displayPrimaries[2].x);
        mdcv.primaries[1].y = __builtin_bswap16(hdrMetadata.displayPrimaries[2].y);
        mdcv.primaries[2].x = __builtin_bswap16(hdrMetadata.displayPrimaries[0].x);
        mdcv.primaries[2].y = __builtin_bswap16(hdrMetadata.displayPrimaries[0].y);

        mdcv.white_point.x = __builtin_bswap16(hdrMetadata.whitePoint.x);
        mdcv.white_point.y = __builtin_bswap16(hdrMetadata.whitePoint.y);

        // These luminance values are in 10000ths of a nit
        mdcv.luminance_max = __builtin_bswap32((uint32_t)hdrMetadata.maxDisplayLuminance * 10000);
        mdcv.luminance_min = __builtin_bswap32(hdrMetadata.minDisplayLuminance);

        NSData* newMdcv = [NSData dataWithBytes:&mdcv length:sizeof(mdcv)];
        if (_masteringDisplayColorVolume == nil || ![newMdcv isEqualToData:_masteringDisplayColorVolume]) {
            _masteringDisplayColorVolume = newMdcv;
            metadataChanged = YES;

            Log(LOG_I, @"HDR Mastering Display Color Volume: G(%d,%d) B(%d,%d) R(%d,%d) white point(%d,%d) luminance (%d,%d)",
                mdcv.primaries[0].x, mdcv.primaries[0].y,
                mdcv.primaries[1].x, mdcv.primaries[1].y,
                mdcv.primaries[2].x, mdcv.primaries[2].y,
                mdcv.white_point.x, mdcv.white_point.y,
                mdcv.luminance_max, mdcv.luminance_min);
        }
    }
    else if (_masteringDisplayColorVolume != nil) {
        _masteringDisplayColorVolume = nil;
        metadataChanged = YES;
    }

    if (hasMetadata && hdrMetadata.maxContentLightLevel != 0 && hdrMetadata.maxFrameAverageLightLevel != 0) {
        // This data is all in big-endian
        struct {
            uint16_t max_content_light_level;
            uint16_t max_frame_average_light_level;
        } __attribute__((packed, aligned(2))) cll;

        cll.max_content_light_level = __builtin_bswap16(hdrMetadata.maxContentLightLevel);
        cll.max_frame_average_light_level = __builtin_bswap16(hdrMetadata.maxFrameAverageLightLevel);

        NSData* newCll = [NSData dataWithBytes:&cll length:sizeof(cll)];
        if (_contentLightLevelInfo == nil || ![newCll isEqualToData:_contentLightLevelInfo]) {
            _contentLightLevelInfo = newCll;
            metadataChanged = YES;

            Log(LOG_I, @"HDR maxCLL: %d maxFALL: %d",
                cll.max_content_light_level, cll.max_frame_average_light_level);
        }
    }
    else if (_contentLightLevelInfo != nil) {
        _contentLightLevelInfo = nil;
        metadataChanged = YES;
    }

    // If the metadata changed, request an IDR frame to re-create the CMVideoFormatDescription
    if (metadataChanged) {
        MbLiRequestIdrFrame(self->_librarySlot);
    }
}

- (void)safeCopyMetricsTo:(PlotMetrics *)dst from:(PlotMetrics *)src {
    if (dst != nil && src != nil) {
        dispatch_sync(_sq, ^{
            memcpy(dst, src, sizeof(PlotMetrics));
        });
    }
}

- (void)getAllStats:(video_stats_t *)stats {
    stats->fullColorRange = self.decoderOutputFormat.fullRange;
    if (_renderingBackend == RENDER_METAL) {
        stats->renderingBackendString = [NSString stringWithFormat:@"Metal, colorspace: %@", [MetalVideoRenderer currentColorSpace]];
    } else {
        stats->renderingBackendString = @"AVSampleBuffer";
    }

    dispatch_sync(_sq, ^{
        memcpy(&stats->decodeMetrics, &_decodeMetrics, sizeof(PlotMetrics));
        memcpy(&stats->frameQueueMetrics, &_frameQueueMetrics, sizeof(PlotMetrics));
        [_frameQueue.frameDropMetrics copyMetrics:&stats->frameDropMetrics];
    });
}

- (uint64_t)renderedInterpolatedFrameCount {
    return atomic_load_explicit(&_renderedInterpolatedFrameCount, memory_order_relaxed);
}

// When streaming lower framerate content on a ProMotion display, the screen refresh rate can be
// reduced, optimizing battery life. Not currently used, it doesn't seem as reliable as I'd like.
- (void)optimizeRefreshRate {
    static NSArray<NSNumber *> *supportedRates;
    static dispatch_once_t onceToken;
    static int lastTargetRate = 0;
    int targetRate = (int)_maxRefreshRate;

    if (_maxRefreshRate <= 60 || _maxRefreshRate == 90) {
        return;
    }

    dispatch_once(&onceToken, ^{
        // https://developer.apple.com/documentation/quartzcore/optimizing-promotion-refresh-rates-for-iphone-13-pro-and-ipad-pro?language=objc
        UIDevice *device = [UIDevice currentDevice];
        if (device.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
            supportedRates = @[@24, @30, @40, @60, @120];
        }
        else if (device.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
            supportedRates = @[@10, @12, @15, @16, @20, @24, @30, @40, @48, @60, @80, @120];
        }
        else {
            supportedRates = @[@30, @60];
        }
    });

    CFTimeInterval streamFps = [_frameQueue estimatedFramerate];
    if (streamFps > _maxRefreshRate) {
        streamFps = _maxRefreshRate;
    }

    for (NSNumber *r in supportedRates) {
        NSInteger rate = r.integerValue;
        if (rate >= (int)streamFps) {
            targetRate = (int)rate;
            break;
        }
    }

    if (targetRate == lastTargetRate) {
        return;
    }
    lastTargetRate = targetRate;

    Log(LOG_I, @"optimizeRefreshRate: new rate %d Hz based on streamFps of %.2f fps", targetRate, streamFps);

    if (@available(iOS 15.0, tvOS 15.0, *)) {
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(targetRate, _maxRefreshRate, targetRate);
    }
    else {
        _displayLink.preferredFramesPerSecond = targetRate;
    }
}

- (void)resetFramePacing {
    // Ensure this only runs for the AVSampleBuffer rendering backend and that the display link exists.
    if (_renderingBackend == RENDER_AVSB && _displayLink) {
        [self restartDisplayLinkForInterpolationEnabled:self->_frameInterpolator.isEnabled];
    } else if (_renderingBackend == RENDER_METAL) {
        @synchronized(self) {
            if (_decompressionSession != nil) {
                VTDecompressionSessionInvalidate(_decompressionSession);
                CFRelease(_decompressionSession);
                _decompressionSession = nil;
            }
        }
        MbLiRequestIdrFrame(self->_librarySlot);
    }
}

@end
