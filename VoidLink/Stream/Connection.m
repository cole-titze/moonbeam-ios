//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//
//  Modified by True砖家 since 2025.9
//  Copyright © 2025 True砖家 on Bilibili. All rights reserved.
//

#import "Connection.h"
#import "Plot.h"
#import "PerfLogger.h"
#import "Utils.h"
#import "AppDelegate.h"
#import "TemporaryHost.h"
#import "TemporaryApp.h"
#import "VoidLink-Swift.h"

#import <VideoToolbox/VideoToolbox.h>

#define SDL_MAIN_HANDLED
#import <SDL.h>

#include "Limelight.h"
#include "LibrarySlots.h"
#include "opus_multistream.h"
#include <stdatomic.h>
#include "VoidLink-Swift.h"


// Global settings, shared by every stream.
static float volume = 1.0;
static bool useSystemAudioEngine;
static atomic_int audioBufferLimitMs = 80;
// Protected by the Connection class lock; reset on foreground/background events.
static BOOL hasTriggeredPlaybackRecovery;
static CFTimeInterval lastPlaybackRecoveryTime;
static bool muteInBackground;

// Per-stream state. Each stream uses its own copy of the streaming library
// (see LibrarySlots.h), and the library's callbacks carry no context, so each
// slot gets its own set of C callbacks that forward here.
typedef struct {
    NSLock* initLock;
    OpusMSDecoder* opusDecoder;
    id<ConnectionCallbacks> callbacks;
    int lastFrameNumber;
    int activeVideoFormat;
    video_stats_t currentVideoStats;
    video_stats_t lastVideoStats;
    NSLock* videoStatsLock;
    uint64_t lastRenderedInterpolatedFrameCount;

    SDL_AudioDeviceID audioDevice;
    OPUS_MULTISTREAM_CONFIGURATION audioConfig;
    void* audioBuffer;
    int audioFrameSize;

    bool audioSessionInterrupted;
    // Protected by playbackQueueLock; preserves muting until admission resumes.
    bool audioPlaybackBackpressure;
    AVAudioEngine *audioEngine;
    AVAudioPlayerNode *audioPlayerNode;
    AVAudioFormat *audioFormat;
    NSObject *playbackQueueLock;
    uint64_t playbackGeneration;
    AVAudioFramePosition playbackQueuedFrames;
    uint64_t playbackDroppedBuffers;
    CFTimeInterval playbackBackpressureLastLogTime;
    CFTimeInterval playbackQueueLastLogTime;
    uint64_t playbackReportedDroppedBuffers;

    // This stream plays through AVAudioEngine (the setting, or SDL couldn't
    // open a second device).
    bool useEngine;
    bool fullColorRange;
    VideoDecoderRenderer* renderer;
    BandwidthTracker *bwTracker;
} MbSlot;

static MbSlot gSlots[MB_STREAM_SLOTS];
// How many owners (stream screen, running connection) hold each slot.
static int gSlotOwners[MB_STREAM_SLOTS];

static void MbSlotsInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int i = 0; i < MB_STREAM_SLOTS; i++) {
            gSlots[i].initLock = [[NSLock alloc] init];
            gSlots[i].videoStatsLock = [[NSLock alloc] init];
            gSlots[i].playbackQueueLock = [[NSObject alloc] init];
        }
    });
}

static inline int MbSlotIndex(MbSlot *S) { return (int)(S - gSlots); }

// The forwarding functions for LibrarySlots.h (MbLiFoo and, on iOS, LiFoo).
#include "LibrarySlots.inc"

static void LogSysAudioPlaybackLatency(MbSlot *S);
static BOOL SysAudioPlaybackStalled(MbSlot *S);
static BOOL TryBeginPlaybackRecovery(void);
static void ResetSysAudioPlayback(MbSlot *S, BOOL cooldownChecked);
static void AudioEngineInit(MbSlot *S, int sampleRate, int channelCount);
static void ArCleanupImpl(MbSlot *S);

@implementation Connection {
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];
#if TARGET_OS_TV
    BOOL _audioPlaybackTerminated;
#endif
    int _slot;
    BOOL _ownsSlot;
    BOOL _started;
    BOOL _terminated;
}

static int DrDecoderSetupImpl(MbSlot *S, int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    [S->renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate fullRange:S->fullColorRange];
    S->lastFrameNumber = 0;
    S->activeVideoFormat = videoFormat;
    Log(LOG_I, @"Active video format: 0x%x", S->activeVideoFormat);
    memset(&S->currentVideoStats, 0, sizeof(S->currentVideoStats));
    memset(&S->lastVideoStats, 0, sizeof(S->lastVideoStats));
    S->lastRenderedInterpolatedFrameCount = [S->renderer renderedInterpolatedFrameCount];
    S->bwTracker = [[BandwidthTracker alloc] initWithWindowSeconds:10 bucketIntervalMs:250];
    return 0;
}

static void DrCleanupImpl(MbSlot *S)
{
    [S->renderer cleanup];
    // Drop the static reference so the old renderer (and its decoder resources)
    // doesn't outlive the session; otherwise it stays alive until the next
    // Connection init overwrites it, which can interleave with a new session.
    S->renderer = nil;
}

-(BandwidthTracker *) getBwTracker
{
    MbSlot *S = &gSlots[_slot];
    return S->bwTracker;
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    MbSlot *S = &gSlots[_slot];
    // We return lastVideoStats because it is a complete 1 second window
    [S->videoStatsLock lock];
    if (S->lastVideoStats.endTime != 0) {
        memcpy(stats, &S->lastVideoStats, sizeof(*stats));
        [S->videoStatsLock unlock];

        // Pull in the separately-collected renderer stats
        [S->renderer getAllStats:stats];

        return YES;
    }
    [S->videoStatsLock unlock];
    return NO;
}

-(NSString*) getActiveCodecName
{
    MbSlot *S = &gSlots[_slot];
    VideoDecoderOutputFormat output = S->renderer.decoderOutputFormat;
    // Before renderer setup (or during cleanup), preserve the negotiated fallback.
    if (output.bitDepth == 0) {
        output.bitDepth = (S->activeVideoFormat & VIDEO_FORMAT_MASK_10BIT) ? 10 : 8;
        output.yuv444 = (S->activeVideoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;
    }

    NSString *codec;
    if (S->activeVideoFormat & VIDEO_FORMAT_MASK_H264) {
        codec = output.bitDepth == 10 ? @"H.264 10-bit" : @"H.264";
    } else if (S->activeVideoFormat & VIDEO_FORMAT_MASK_H265) {
        codec = output.bitDepth == 10 ? @"HEVC Main 10" : @"HEVC";
    } else if (S->activeVideoFormat & VIDEO_FORMAT_MASK_AV1) {
        codec = output.bitDepth == 10 ? @"AV1 10-bit" : @"AV1";
    } else {
        return @"UNKNOWN";
    }

    if (output.yuv444) {
        codec = [codec stringByAppendingString:@" YUV444"];
    }
    if (output.bitDepth == 10) {
        codec = [codec stringByAppendingString:MbLiGetCurrentHostDisplayHdrMode(_slot) ? @" HDR" : @" SDR"];
    }
    return codec;
}

static int DrSubmitDecodeUnitImpl(MbSlot *S, PDECODE_UNIT decodeUnit)
{
    int offset = 0;
    int ret;
    CFTimeInterval decodeStartTime = CACurrentMediaTime();

    unsigned char* data = (unsigned char*) malloc(decodeUnit->fullLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }
    
    CFTimeInterval now = CACurrentMediaTime();
    if (!S->lastFrameNumber) {
        S->currentVideoStats.startTime = now;
        S->lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - S->currentVideoStats.startTime >= 1.0f) {
            S->currentVideoStats.endTime = now;
            uint64_t renderedInterpolatedFrameCount = [S->renderer renderedInterpolatedFrameCount];
            S->currentVideoStats.interpolatedFrames = (int)(renderedInterpolatedFrameCount - S->lastRenderedInterpolatedFrameCount);
            S->lastRenderedInterpolatedFrameCount = renderedInterpolatedFrameCount;
            
            [S->videoStatsLock lock];
            S->lastVideoStats = S->currentVideoStats;
            [S->videoStatsLock unlock];
            
            memset(&S->currentVideoStats, 0, sizeof(S->currentVideoStats));
            S->currentVideoStats.startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        int droppedFrames = decodeUnit->frameNumber - (S->lastFrameNumber + 1);
        if (droppedFrames > 0) {
            S->currentVideoStats.networkDroppedFrames += droppedFrames;
            S->currentVideoStats.totalFrames += droppedFrames;

            Log(LOG_W, @"Network dropped %d frame(s): %d - %d", droppedFrames, S->lastFrameNumber + 1, decodeUnit->frameNumber - 1);
        }
        S->lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (S->currentVideoStats.minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < S->currentVideoStats.minHostProcessingLatency) {
            S->currentVideoStats.minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > S->currentVideoStats.maxHostProcessingLatency) {
            S->currentVideoStats.maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        S->currentVideoStats.framesWithHostProcessingLatency++;
        S->currentVideoStats.totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    S->currentVideoStats.receivedFrames++;
    S->currentVideoStats.totalFrames++;

    [S->bwTracker addBytes:decodeUnit->fullLength];

    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        // Submit parameter set NALUs directly since no copy is required by the decoder
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [S->renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                    decodeUnit:decodeUnit
                               decodeStartTime:decodeStartTime];
            if (ret != DR_OK) {
                free(data);
                return ret;
            }
        }
        else {
            memcpy(&data[offset], entry->data, entry->length);
            offset += entry->length;
        }

        entry = entry->next;
    }

    // This function will take our picture data buffer
    return [S->renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit
                        decodeStartTime:decodeStartTime];
}

static int ArInitImpl(MbSlot *S, int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    SDL_AudioSpec want, have;
    
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }
        
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = AUDIO_F32;
    want.channels = opusConfig->channelCount;
    want.samples = opusConfig->samplesPerFrame;

    S->useEngine = useSystemAudioEngine;
    // Another stream already playing: if SDL can't open a second device, this
    // one falls back to AVAudioEngine instead of failing.
    bool otherStreamAudio = false;
    for (int i = 0; i < MB_STREAM_SLOTS; i++) {
        if (&gSlots[i] != S && (gSlots[i].audioDevice != 0 || gSlots[i].audioEngine != nil)) otherStreamAudio = true;
    }
    // A dormant SDL device still owns playback I/O and changes the shared
    // session; closing the last one deactivates it, which stopped the other
    // stream's audio and picture in picture. Only open it when it is the
    // selected playback backend.
    bool openSDLDevice = !S->useEngine;
    if (openSDLDevice) {
        S->audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
        if (S->audioDevice == 0) {
            Log(LOG_E, @"Failed to open audio device (slot %d): %s\n", MbSlotIndex(S), SDL_GetError());
            if (!otherStreamAudio) {
                ArCleanupImpl(S);
                return -1;
            }
            // Second stream: play through AVAudioEngine instead of failing.
            S->useEngine = true;
        }
    }
    
    S->audioConfig = *opusConfig;
    S->audioFrameSize = opusConfig->samplesPerFrame * sizeof(float) * opusConfig->channelCount;
    S->audioBuffer = SDL_malloc(S->audioFrameSize);
    if (S->audioBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        ArCleanupImpl(S);
        return -1;
    }
    
    S->opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (S->opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        ArCleanupImpl(S);
        return -1;
    }
    
    // Start playback
    if (S->audioDevice != 0)
        SDL_PauseAudioDevice(S->audioDevice, 0);
    
    // [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];

    // return 0;
    
    // System audio engine initialization
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* tempSettings = [dataMan getSettings];
    [Connection setAudioBufferLimitMs:tempSettings.audioBufferLimitMs.intValue];
#if TARGET_OS_TV
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *sessionError = nil;
    [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&sessionError];
    if (sessionError != nil) Log(LOG_W, @"[TVAudio] playback category failed: %@", sessionError);
    sessionError = nil;
    [session setActive:YES error:&sessionError];
    if (sessionError != nil) Log(LOG_W, @"[TVAudio] audio session activation failed: %@", sessionError);
#else
    AVAudioSessionCategoryOptions volumeMixOption = tempSettings.duckOtherApps ? AVAudioSessionCategoryOptionDuckOthers : AVAudioSessionCategoryOptionMixWithOthers;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
                    mode:AVAudioSessionModeDefault
                 options:volumeMixOption
                   error:nil];
    [session setActive:YES error:nil];
#endif
    S->audioSessionInterrupted = false;

    AudioEngineInit(S, S->audioConfig.sampleRate, S->audioConfig.channelCount);

    return 0;
}

static void ArCleanupImpl(MbSlot *S)
{
    @synchronized (S->playbackQueueLock) {
        S->playbackGeneration++;
        S->audioPlaybackBackpressure = false;
    }
    if (S->opusDecoder != NULL) {
        opus_multistream_decoder_destroy(S->opusDecoder);
        S->opusDecoder = NULL;
    }
    
    if (S->audioDevice != 0) {
        SDL_CloseAudioDevice(S->audioDevice);
        S->audioDevice = 0;
        // SDL deactivates the shared audio session when its last device closes;
        // keep it active for the other stream if that one is still playing.
        for (int i = 0; i < MB_STREAM_SLOTS; i++) {
            if (&gSlots[i] != S && (gSlots[i].audioDevice != 0 || gSlots[i].audioEngine != nil)) {
                [[AVAudioSession sharedInstance] setActive:YES error:nil];
                break;
            }
        }
    }
    
    if (S->audioBuffer != NULL) {
        SDL_free(S->audioBuffer);
        S->audioBuffer = NULL;
    }

    // Free the engine too, so the other stream knows this one stopped playing.
    [S->audioPlayerNode stop];
    [S->audioEngine stop];
    S->audioPlayerNode = nil;
    S->audioEngine = nil;
    
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
}

+ (void)setVolume:(float)linearVolume{
    if (linearVolume <= 0.0f) linearVolume = 0.0f;
    if (linearVolume >= 1.0f) linearVolume = 1.0f;
    CGFloat exponent = 2.5;
    volume = powf(linearVolume, exponent);
}

+ (void)setAudioBufferLimitMs:(int)milliseconds {
    atomic_store_explicit(&audioBufferLimitMs, MIN(300, MAX(35, milliseconds)), memory_order_relaxed);
}

+ (void)setMuteInBackground:(bool)mute {
    muteInBackground = mute;
}

+ (void)setUseSystemAudioEngine:(bool)useSysAudioEngine{
    useSystemAudioEngine = useSysAudioEngine;
}

static void ResetPlaybackQueue(MbSlot *S) {
    MbSlotsInit();
    @synchronized (S->playbackQueueLock) {
        S->playbackGeneration++;
        S->audioPlaybackBackpressure = false;
        S->playbackQueuedFrames = 0;
        S->playbackDroppedBuffers = 0;
        S->playbackBackpressureLastLogTime = 0;
        S->playbackQueueLastLogTime = 0;
        S->playbackReportedDroppedBuffers = 0;
    }
}

static void AudioEngineInit(MbSlot *S, int sampleRate, int channelCount) {
    ResetPlaybackQueue(S);
    
    S->audioEngine = [[AVAudioEngine alloc] init];
    S->audioPlayerNode = [[AVAudioPlayerNode alloc] init];
    
    [S->audioEngine attachNode:S->audioPlayerNode];
        
    AVAudioChannelLayout *layout;
    
    switch (channelCount) {
        case 2:
        default:
            S->audioFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                           sampleRate:sampleRate
                                                             channels:channelCount
                                                          interleaved:NO];
            break;
        case 6:
            layout =
                [[AVAudioChannelLayout alloc] initWithLayoutTag:kAudioChannelLayoutTag_MPEG_5_1_A];
            S->audioFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                           sampleRate:sampleRate
                                                          interleaved:NO
                                                        channelLayout:layout];
            break;
        case 8:
            layout =
                [[AVAudioChannelLayout alloc] initWithLayoutTag:kAudioChannelLayoutTag_MPEG_7_1_A];
            S->audioFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                           sampleRate:sampleRate
                                                          interleaved:NO
                                                        channelLayout:layout];
            break;
    }
    
    if(!S->audioFormat) return;
    
    AVAudioFormat *mixerFormat = [S->audioEngine.mainMixerNode outputFormatForBus:0];
    AVAudioFormat *outputFormat = [S->audioEngine.outputNode inputFormatForBus:0];
    NSLog(@"Mixer: %dch, Output: %dch",
          (int)mixerFormat.channelCount,
          (int)outputFormat.channelCount);
    
    [S->audioEngine connect:S->audioPlayerNode to:S->audioEngine.mainMixerNode format:S->audioFormat];
    
    NSError *err = nil;
    if (![S->audioEngine startAndReturnError:&err]) {
        NSLog(@"AudioEngine start error: %@", err);
    }
    
    [S->audioPlayerNode play];
}

+ (void)logSysAudioPlaybackLatency {
    for (int i = 0; i < MB_STREAM_SLOTS; i++) {
        if (gSlots[i].audioEngine) LogSysAudioPlaybackLatency(&gSlots[i]);
    }
}

static void LogSysAudioPlaybackLatency(MbSlot *S) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    double queuedMs;
    uint64_t dropped;
    @synchronized (S->playbackQueueLock) {
        queuedMs = S->audioConfig.sampleRate > 0 ? 1000.0 * S->playbackQueuedFrames / S->audioConfig.sampleRate : 0;
        dropped = S->playbackDroppedBuffers;
    }
    /* NSLog(@"[AudioPlayback] latency: actualIO=%.4f, sessionOutput=%.4f, player=%.4f, outputNode=%.4f, outputRate=%.0f, queuedMs=%.1f, dropped=%llu",
          session.IOBufferDuration, session.outputLatency, S->audioPlayerNode.outputPresentationLatency,
          S->audioEngine.outputNode.presentationLatency, [S->audioEngine.outputNode inputFormatForBus:0].sampleRate,
          queuedMs, (unsigned long long)dropped); */
// #if TARGET_OS_TV
    // NSLog(@"[TVAudio] playback state: category=%@, mode=%@, options=%lu, outputVolume=%.3f, softwareVolume=%.3f, playerVolume=%.3f, mixerVolume=%.3f, running=%d, playing=%d, inputs=%@, outputs=%@",
          // session.category, session.mode, (unsigned long)session.categoryOptions, session.outputVolume,
          // volume, audioPlayerNode.volume, audioEngine.mainMixerNode.outputVolume, audioEngine.isRunning,
          // audioPlayerNode.isPlaying, session.currentRoute.inputs, session.currentRoute.outputs);
// #endif
}

+ (void)resetSysAudioPlaybackCooldown {
    @synchronized ([Connection class]) {
        hasTriggeredPlaybackRecovery = NO;
        lastPlaybackRecoveryTime = 0;
    }
}

// After coming back to the foreground (e.g. from picture-in-picture), the
// engine may have been stopped or its player node stalled while backgrounded.
// Queued frames then never drain, every new buffer is rejected as backpressure,
// and audio stays silent. Rebuild playback in that case.
+ (void)recoverSysAudioPlaybackIfStalled {
    // One cooldown check covers every stalled stream.
    BOOL checked = NO, allowed = NO;
    for (int i = 0; i < MB_STREAM_SLOTS; i++) {
        if (!SysAudioPlaybackStalled(&gSlots[i])) continue;
        if (!checked) { allowed = TryBeginPlaybackRecovery(); checked = YES; }
        if (!allowed) return;
        [[AVAudioSession sharedInstance] setActive:YES error:nil];
        ResetSysAudioPlayback(&gSlots[i], YES);
    }
}

static BOOL SysAudioPlaybackStalled(MbSlot *S) {
    if (!S->useEngine || !S->audioEngine || !S->audioPlayerNode) return NO;
    AVAudioFramePosition queued;
    @synchronized (S->playbackQueueLock) {
        queued = S->playbackQueuedFrames;
    }
    double limitSeconds = atomic_load_explicit(&audioBufferLimitMs, memory_order_relaxed) / 1000.0;
    BOOL backlogged = queued > S->audioConfig.sampleRate * MAX(limitSeconds, 0.025);
    BOOL stopped = !S->audioEngine.isRunning || !S->audioPlayerNode.isPlaying;
    if (!stopped && !backlogged && !S->audioSessionInterrupted) return NO;
    NSLog(@"[AudioPlayback] foreground recovery (slot %d): running=%d, playing=%d, interrupted=%d, queuedMs=%.0f",
          MbSlotIndex(S), S->audioEngine.isRunning, S->audioPlayerNode.isPlaying, S->audioSessionInterrupted,
          1000.0 * queued / MAX(S->audioConfig.sampleRate, 1));
    return YES;
}

// Shared by explicit engine resets and the start of a backpressure episode.
// Do not reset this timestamp when the engine or playback queue is rebuilt.
static BOOL TryBeginPlaybackRecovery(void) {
    @synchronized ([Connection class]) {
        CFTimeInterval now = CACurrentMediaTime();
        if (hasTriggeredPlaybackRecovery && now - lastPlaybackRecoveryTime <= 20.0) return NO;
        hasTriggeredPlaybackRecovery = YES;
        lastPlaybackRecoveryTime = now;
        return YES;
    }
}

+ (void)resetSysAudioPlayback {
    if (!TryBeginPlaybackRecovery()) return;
    for (int i = 0; i < MB_STREAM_SLOTS; i++) {
        if (gSlots[i].audioEngine) ResetSysAudioPlayback(&gSlots[i], YES);
    }
}

static void ResetSysAudioPlayback(MbSlot *S, BOOL cooldownChecked) {
    if (!cooldownChecked && !TryBeginPlaybackRecovery()) return;
    S->audioSessionInterrupted = true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0),
                   dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"VoidLinkAudioPlaybackWillReset" object:nil];
        @try {
            if (S->audioPlayerNode) {
                [S->audioPlayerNode stop];
            }

            if (S->audioEngine) {
                [S->audioEngine stop];
                [S->audioEngine reset];

                if (S->audioPlayerNode) {
                    [S->audioEngine disconnectNodeInput:S->audioPlayerNode];
                    [S->audioEngine disconnectNodeOutput:S->audioPlayerNode];
                    [S->audioEngine detachNode:S->audioPlayerNode];
                }
            }

            S->audioEngine = nil;
            S->audioPlayerNode = nil;

            AudioEngineInit(S, S->audioConfig.sampleRate, S->audioConfig.channelCount);
        }
        @catch (NSException *exception) {
            NSLog(@"resetSysAudioPlayback failed: %@, reason: %@",
                  exception.name,
                  exception.reason);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            S->audioSessionInterrupted = false;
            [[NSNotificationCenter defaultCenter] postNotificationName:@"VoidLinkAudioPlaybackDidReset" object:nil];
        });
    });
}


static void ArDecodeAndPlaySampleImpl(MbSlot *S, char* sampleData, int sampleLength)
{
    if(appDidEnterBackgroundWithoutPip && muteInBackground) return;
    
    int decodeLen;
    
    // Don't queue if there's already more than 30 ms of audio data waiting
    // in Moonlight's audio queue.
    if (MbLiGetPendingAudioDuration((int)(S - gSlots)) > 30) {
        return;
    }

    decodeLen = opus_multistream_decode_float(S->opusDecoder,
                                              (unsigned char*)sampleData,
                                              sampleLength,
                                              (float*)S->audioBuffer,
                                              S->audioConfig.samplesPerFrame,
                                              0);
    
    if (decodeLen > 0) {
        // Provide backpressure on the queue to ensure too many frames don't build up
        // in SDL's audio queue.
        
        float* fbuf = (float*)S->audioBuffer;
        
        if(S->useEngine){
            // One buffer per decoded packet
            AVAudioFrameCount frameCount = decodeLen;
            AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:S->audioFormat frameCapacity:frameCount];
            buffer.frameLength = frameCount;
            
            // Split interleaved samples into per-channel buffers, applying volume (muted under backpressure)
            for (int ch = 0; ch < S->audioConfig.channelCount; ch++) {
                float *dst = buffer.floatChannelData[ch];
                for (int i = 0; i < decodeLen; i++) {
                    dst[i] = fbuf[i * S->audioConfig.channelCount + ch] * (S->audioPlaybackBackpressure ? 0 : volume);
                }
            }
            // Play
            if(!S->audioSessionInterrupted) {
                // Network backpressure does not cover buffers already submitted to
                // AVAudioPlayerNode. Bound them during stalls and route changes.
                AVAudioPlayerNode *player = S->audioPlayerNode;
                uint64_t generation;
                double queuedMsToLog = -1;
                @synchronized (S->playbackQueueLock) {
                    double foregroundLimitSeconds = atomic_load_explicit(&audioBufferLimitMs, memory_order_relaxed) / 1000.0;
                    AVAudioFramePosition triggerLimit = MAX(frameCount, S->audioConfig.sampleRate * (PublicUtils.appDidEnterBackground ? 100.0 : foregroundLimitSeconds));
                    // Drain an active episode to 25 ms including the next buffer.
                    // Permit one oversized buffer so playback cannot remain blocked.
                    AVAudioFramePosition resumeLimit = MIN(triggerLimit, MAX(frameCount, S->audioConfig.sampleRate * 0.025));
                    AVAudioFramePosition limit = S->audioPlaybackBackpressure ? resumeLimit : triggerLimit;
                    // Only the start of a new episode consumes the cooldown interval.
                    if (S->playbackQueuedFrames + frameCount > limit &&
                        (S->audioPlaybackBackpressure || TryBeginPlaybackRecovery())) {
                        S->audioPlaybackBackpressure = true;
                        S->playbackDroppedBuffers++;
                        CFTimeInterval now = CACurrentMediaTime();
                        // Log the first rejection immediately, then at most once per second.
                        if (S->playbackReportedDroppedBuffers == 0 || now - S->playbackBackpressureLastLogTime >= 1.0) {
                            // double msPerFrame = 1000.0 / audioConfig.sampleRate;
                            /* NSLog(@"[AudioPlayback] backpressure: queuedMs=%.1f, incomingMs=%.1f, limitMs=%.1f, droppedSinceLastLog=%llu, droppedTotal=%llu",
                                  S->playbackQueuedFrames * msPerFrame, frameCount * msPerFrame, limit * msPerFrame,
                                  (unsigned long long)(S->playbackDroppedBuffers - S->playbackReportedDroppedBuffers),
                                  (unsigned long long)S->playbackDroppedBuffers); */
                            S->playbackBackpressureLastLogTime = now;
                            S->playbackReportedDroppedBuffers = S->playbackDroppedBuffers;
                        }
                        return;
                    }
                    S->audioPlaybackBackpressure = false;
                    generation = S->playbackGeneration;
                    S->playbackQueuedFrames += frameCount;
                    /* CFTimeInterval now = CACurrentMediaTime();
                    if (now - S->playbackQueueLastLogTime >= 1.0) {
                        // Snapshot includes the buffer being submitted below.
                        queuedMsToLog = 1000.0 * S->playbackQueuedFrames / S->audioConfig.sampleRate;
                        S->playbackQueueLastLogTime = now;
                    } */
                }
                [player scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataRendered completionHandler:^(AVAudioPlayerNodeCompletionCallbackType callbackType) {
                    @synchronized (S->playbackQueueLock) {
                        if (generation == S->playbackGeneration) {
                            S->playbackQueuedFrames = MAX(0, S->playbackQueuedFrames - frameCount);
                        }
                    }
                }];
                if (queuedMsToLog >= 0) {
                    // NSLog(@"[AudioPlayback] queue: queuedMs=%.1f", queuedMsToLog);
                }
            }
        }
        
        else{
            if(volume != 1.0){
                int totalSamples = decodeLen * S->audioConfig.channelCount;
                for (int i = 0; i < totalSamples; i++) {
                    fbuf[i] *= volume;
                }
            }
            
            while (SDL_GetQueuedAudioSize(S->audioDevice) / S->audioFrameSize > 10) {
                [NSThread sleepForTimeInterval:0.001f];
            }
            
            if (SDL_QueueAudio(S->audioDevice,
                               S->audioBuffer,
                               sizeof(float) * decodeLen * S->audioConfig.channelCount) < 0) {
                Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
            }
        }
        
    }
}

static void ClStageStartingImpl(MbSlot *S, int stage)
{
    [S->callbacks stageStarting:MbLiGetStageName((int)(S - gSlots), stage)];
}

static void ClStageCompleteImpl(MbSlot *S, int stage)
{
    [S->callbacks stageComplete:MbLiGetStageName((int)(S - gSlots), stage)];
}

static void ClStageFailedImpl(MbSlot *S, int stage, int errorCode)
{
    [S->callbacks stageFailed:MbLiGetStageName((int)(S - gSlots), stage) withError:errorCode portTestFlags:MbLiGetPortFlagsFromStage((int)(S - gSlots), stage)];
}

static void ClConnectionStartedImpl(MbSlot *S)
{
    [S->callbacks connectionStarted];
}

static void ClConnectionTerminatedImpl(MbSlot *S, int errorCode)
{
    [PerfLogger noteEvent:[NSString stringWithFormat:@"connection terminated (error %d)", errorCode]];
    [S->callbacks connectionTerminated: errorCode];
}

static void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    if ([PerfLogger isRecording]) {
        // The streaming library's own messages (packet loss, FEC, IDR requests).
        va_list copy;
        va_copy(copy, va);
        char line[512];
        vsnprintf(line, sizeof(line), format, copy);
        va_end(copy);
        [PerfLogger appendLogLine:[@"common-c: " stringByAppendingString:[NSString stringWithUTF8String:line] ?: @"?"]];
    }
#ifdef DEBUG
    vfprintf(stderr, format, va);
#endif
    va_end(va);
}

static void ClRumbleImpl(MbSlot *S, unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    [S->callbacks rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

static void ClConnectionStatusUpdateImpl(MbSlot *S, int status)
{
    [S->callbacks connectionStatusUpdate:status];
}

static void ClSetHdrModeImpl(MbSlot *S, bool enabled)
{
    [S->renderer setHdrMode:enabled];
    [S->callbacks setHdrMode:enabled];
}

static void ClRumbleTriggersImpl(MbSlot *S, uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    [S->callbacks rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
}

static void ClSetMotionEventStateImpl(MbSlot *S, uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    [S->callbacks setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

static void ClSetControllerLEDImpl(MbSlot *S, uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    [S->callbacks setControllerLed:controllerNumber r:r g:g b:b];
}

static void ClSetAdaptiveTriggersImpl(MbSlot *S, uint16_t controllerNumber, uint8_t eventFlags,
                           uint8_t typeLeft, uint8_t typeRight,
                           uint8_t* left, uint8_t* right)
{
    [S->callbacks setAdaptiveTriggers:controllerNumber
                         eventFlags:eventFlags
                           typeLeft:typeLeft
                          typeRight:typeRight
                               left:left
                              right:right];
}


// One set of library callbacks per slot. Each tags its thread with the slot while
// it runs (restoring the old tag after, since GCD reuses threads) so unprefixed
// LiFoo() calls made from it reach the same library copy.
#define MB_SLOT_CALLBACKS(N) \
static int DrDecoderSetup##N(int f, int w, int h, int r, void* c, int fl) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); int mbRet = DrDecoderSetupImpl(&gSlots[N], f, w, h, r, c, fl); MbSetThreadSlot(mbPrev); return mbRet; } \
static void DrCleanup##N(void) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); DrCleanupImpl(&gSlots[N]); MbSetThreadSlot(mbPrev); } \
static int DrSubmitDecodeUnit##N(PDECODE_UNIT du) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); int mbRet = DrSubmitDecodeUnitImpl(&gSlots[N], du); MbSetThreadSlot(mbPrev); return mbRet; } \
static int ArInit##N(int ac, POPUS_MULTISTREAM_CONFIGURATION oc, void* c, int fl) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); int mbRet = ArInitImpl(&gSlots[N], ac, oc, c, fl); MbSetThreadSlot(mbPrev); return mbRet; } \
static void ArCleanup##N(void) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ArCleanupImpl(&gSlots[N]); MbSetThreadSlot(mbPrev); } \
static void ArDecodeAndPlaySample##N(char* d, int l) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ArDecodeAndPlaySampleImpl(&gSlots[N], d, l); MbSetThreadSlot(mbPrev); } \
static void ClStageStarting##N(int st) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClStageStartingImpl(&gSlots[N], st); MbSetThreadSlot(mbPrev); } \
static void ClStageComplete##N(int st) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClStageCompleteImpl(&gSlots[N], st); MbSetThreadSlot(mbPrev); } \
static void ClStageFailed##N(int st, int e) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClStageFailedImpl(&gSlots[N], st, e); MbSetThreadSlot(mbPrev); } \
static void ClConnectionStarted##N(void) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClConnectionStartedImpl(&gSlots[N]); MbSetThreadSlot(mbPrev); } \
static void ClConnectionTerminated##N(int e) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClConnectionTerminatedImpl(&gSlots[N], e); MbSetThreadSlot(mbPrev); } \
static void ClRumble##N(unsigned short c, unsigned short lo, unsigned short hi) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClRumbleImpl(&gSlots[N], c, lo, hi); MbSetThreadSlot(mbPrev); } \
static void ClConnectionStatusUpdate##N(int st) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClConnectionStatusUpdateImpl(&gSlots[N], st); MbSetThreadSlot(mbPrev); } \
static void ClSetHdrMode##N(bool en) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClSetHdrModeImpl(&gSlots[N], en); MbSetThreadSlot(mbPrev); } \
static void ClRumbleTriggers##N(uint16_t c, uint16_t l, uint16_t r) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClRumbleTriggersImpl(&gSlots[N], c, l, r); MbSetThreadSlot(mbPrev); } \
static void ClSetMotionEventState##N(uint16_t c, uint8_t t, uint16_t hz) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClSetMotionEventStateImpl(&gSlots[N], c, t, hz); MbSetThreadSlot(mbPrev); } \
static void ClSetControllerLED##N(uint16_t c, uint8_t r, uint8_t g, uint8_t b) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClSetControllerLEDImpl(&gSlots[N], c, r, g, b); MbSetThreadSlot(mbPrev); } \
static void ClSetAdaptiveTriggers##N(uint16_t c, uint8_t f, uint8_t tl, uint8_t tr, uint8_t* l, uint8_t* r) { int mbPrev = MbThreadSlot(); MbSetThreadSlot(N); ClSetAdaptiveTriggersImpl(&gSlots[N], c, f, tl, tr, l, r); MbSetThreadSlot(mbPrev); } \
static const MbSlotCallbacks kSlotCallbacks##N = { \
    DrDecoderSetup##N, DrCleanup##N, DrSubmitDecodeUnit##N, \
    ArInit##N, ArCleanup##N, ArDecodeAndPlaySample##N, \
    ClStageStarting##N, ClStageComplete##N, ClStageFailed##N, ClConnectionStarted##N, \
    ClConnectionTerminated##N, ClRumble##N, ClConnectionStatusUpdate##N, ClSetHdrMode##N, \
    ClRumbleTriggers##N, ClSetMotionEventState##N, ClSetControllerLED##N, ClSetAdaptiveTriggers##N, \
};

typedef struct {
    int (*drSetup)(int, int, int, int, void*, int);
    void (*drCleanup)(void);
    int (*drSubmitDecodeUnit)(PDECODE_UNIT);
    int (*arInit)(int, POPUS_MULTISTREAM_CONFIGURATION, void*, int);
    void (*arCleanup)(void);
    void (*arDecodeAndPlaySample)(char*, int);
    void (*stageStarting)(int);
    void (*stageComplete)(int);
    void (*stageFailed)(int, int);
    void (*connectionStarted)(void);
    void (*connectionTerminated)(int);
    void (*rumble)(unsigned short, unsigned short, unsigned short);
    void (*connectionStatusUpdate)(int);
    void (*setHdrMode)(bool);
    void (*rumbleTriggers)(uint16_t, uint16_t, uint16_t);
    void (*setMotionEventState)(uint16_t, uint8_t, uint16_t);
    void (*setControllerLED)(uint16_t, uint8_t, uint8_t, uint8_t);
    void (*setAdaptiveTriggers)(uint16_t, uint8_t, uint8_t, uint8_t, uint8_t*, uint8_t*);
} MbSlotCallbacks;

MB_SLOT_CALLBACKS(0)
#if MB_STREAM_SLOTS > 1
MB_SLOT_CALLBACKS(1)
#endif

static const MbSlotCallbacks* SlotCallbacks(int slot) {
#if MB_STREAM_SLOTS > 1
    if (slot == 1) return &kSlotCallbacks1;
#endif
    return &kSlotCallbacks0;
}

// Pull renderer (legacy/off frame pacing) submits frames itself.
int MbDrSubmitDecodeUnit(int slot, PDECODE_UNIT decodeUnit) {
    return DrSubmitDecodeUnitImpl(&gSlots[slot], decodeUnit);
}

+ (int)claimStreamSlot {
    @synchronized ([Connection class]) {
        for (int i = 0; i < MB_STREAM_SLOTS; i++) {
            if (gSlotOwners[i] == 0) {
                gSlotOwners[i] = 1;
                return i;
            }
        }
        return -1;
    }
}

+ (void)retainStreamSlot:(int)slot {
    if (slot < 0 || slot >= MB_STREAM_SLOTS) return;
    @synchronized ([Connection class]) { gSlotOwners[slot]++; }
}

+ (void)releaseStreamSlot:(int)slot {
    if (slot < 0 || slot >= MB_STREAM_SLOTS) return;
    @synchronized ([Connection class]) {
        if (gSlotOwners[slot] > 0) gSlotOwners[slot]--;
    }
}

+ (int)activeStreamCount {
    int n = 0;
    @synchronized ([Connection class]) {
        for (int i = 0; i < MB_STREAM_SLOTS; i++) if (gSlotOwners[i] > 0) n++;
    }
    return n;
}

-(int) slot
{
    return _slot;
}

-(void) terminate
{
    _terminated = YES;
    MbSlot *S = &gSlots[_slot];
    int slot = _slot;
    BOOL ownsSlot = _ownsSlot;
    _ownsSlot = NO;
#if TARGET_OS_TV
    _audioPlaybackTerminated = YES;
#endif
    // Interrupt any action blocking LiStartConnection(). This is
    // thread-safe and done outside initLock on purpose, since we
    // won't be able to acquire it if LiStartConnection is in
    // progress.
    MbLiInterruptConnection(slot);
    @synchronized (S->playbackQueueLock) {
        // Invalidate completions belonging to the terminated connection.
        S->playbackGeneration++;
    }
    [S->audioPlayerNode stop];
    [S->audioEngine stop];
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    // We dispatch this async to get out because this can be invoked
    // on a thread inside common and we don't want to deadlock. It also avoids
    // blocking on the caller's thread waiting to acquire initLock.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        [S->initLock lock];
        MbLiStopConnection(slot);
        [S->initLock unlock];
        // The library copy is idle again; another stream may use it.
        if (ownsSlot) [Connection releaseStreamSlot:slot];
    });
}

#if TARGET_OS_TV
- (void)handlePlaybackConfigurationChange:(NSNotification *)notification {
    MbSlot *S = &gSlots[_slot];
    AVAudioEngine *changedEngine = S->audioEngine;
    if ([notification.name isEqualToString:AVAudioEngineConfigurationChangeNotification]
        && notification.object != changedEngine) return;
    __weak Connection *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        Connection *self = weakSelf;
        if (!self || self->_audioPlaybackTerminated || !S->useEngine || S->audioSessionInterrupted
            || !changedEngine || changedEngine != S->audioEngine) return;
        if (S->audioEngine.isRunning && S->audioPlayerNode.isPlaying) return;
        // A device/rate change stops the engine and invalidates scheduled buffers.
        // Restart this graph without resetting the independently running microphone.
        S->audioSessionInterrupted = true;
        [S->audioPlayerNode stop];
        ResetPlaybackQueue(S);
        NSError *error = nil;
        BOOL started = S->audioEngine.isRunning || [S->audioEngine startAndReturnError:&error];
        if (started) [S->audioPlayerNode play];
        S->audioSessionInterrupted = false;
        // NSLog(@"[AudioPlayback] route recovery: started=%d, error=%@, outputs=%@", started, error,
              // [AVAudioSession sharedInstance].currentRoute.outputs);
        if (!started) {
            NSLog(@"[AudioPlayback] route recovery failed: error=%@, outputs=%@", error,
                  [AVAudioSession sharedInstance].currentRoute.outputs);
        }
    });
}
#endif

- (void)handleAudioSessionInterruption:(NSNotification *)notification {
    MbSlot *S = &gSlots[_slot];
    NSDictionary *info = notification.userInfo;
    AVAudioSessionInterruptionType type =
        [info[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    
    switch (type) {
        case AVAudioSessionInterruptionTypeBegan:
            S->audioSessionInterrupted = true;
            [S->audioPlayerNode stop];
            [S->audioEngine stop];
            break;
        case AVAudioSessionInterruptionTypeEnded:
            AudioEngineInit(S, S->audioConfig.sampleRate, S->audioConfig.channelCount);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.5*NSEC_PER_SEC), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                S->audioSessionInterrupted = false;
            });
        default:
            break;
    }
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];

    // Each stream slot has its own library copy, init lock and state. The
    // stream screen claimed the slot; the connection holds it until
    // LiStopConnection() has finished.
    MbSlotsInit();
    _slot = (config.librarySlot >= 0 && config.librarySlot < MB_STREAM_SLOTS) ? config.librarySlot : 0;
    [Connection retainStreamSlot:_slot];
    _ownsSlot = YES;
    MbSlot *S = &gSlots[_slot];
    const MbSlotCallbacks *cb = SlotCallbacks(_slot);
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    strncpy(_hostString,
            [rawAddress cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_hostString) - 1);
    strncpy(_appVersionString,
            [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding],
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        strncpy(_gfeVersionString,
                [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        strncpy(_rtspSessionUrl,
                [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding],
                sizeof(_rtspSessionUrl) - 1);
    }

    MbLiInitializeServerInformation(_slot, &_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    S->renderer = myRenderer;
    S->callbacks = callbacks;

    MbLiInitializeStreamConfiguration(_slot, &_streamConfig);
    _streamConfig.colorSpace = COLORSPACE_REC_709;
    _streamConfig.colorRange = config.fullColorRange ? 1 : 0;
    S->fullColorRange = config.fullColorRange;
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    [Connection setVolume:config.localVolume];
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    if ([Utils isActiveNetworkVPN]) {
        // Force remote streaming mode when a VPN is connected
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    MbLiInitializeVideoCallbacks(_slot, &_drCallbacks);
    _drCallbacks.setup = cb->drSetup;
    _drCallbacks.cleanup = cb->drCleanup;
    // Use pull renderer for legacy and off frame pacing, direct submit for queue-based frame pacing
    DataManager* dataMan = [[DataManager alloc] init];
    FramePacingMode framePacingMode = [[dataMan getSettings].framePacingMode integerValue];
    if (framePacingMode == FramePacingModeLegacy || framePacingMode == FramePacingModeOff) {
        _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;
        _drCallbacks.submitDecodeUnit = NULL;
    } else {
        _drCallbacks.capabilities = CAPABILITY_DIRECT_SUBMIT |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                    CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;
        _drCallbacks.submitDecodeUnit = cb->drSubmitDecodeUnit;
    }

    MbLiInitializeAudioCallbacks(_slot, &_arCallbacks);
    _arCallbacks.init = cb->arInit;
    _arCallbacks.cleanup = cb->arCleanup;
    _arCallbacks.decodeAndPlaySample = cb->arDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    MbLiInitializeConnectionCallbacks(_slot, &_clCallbacks);
    _clCallbacks.stageStarting = cb->stageStarting;
    _clCallbacks.stageComplete = cb->stageComplete;
    _clCallbacks.stageFailed = cb->stageFailed;
    _clCallbacks.connectionStarted = cb->connectionStarted;
    _clCallbacks.connectionTerminated = cb->connectionTerminated;
    // Always set: the library prints to stdout when no callback is set. ClLogMessage
    // writes to stderr only in Debug, and to the performance log (any build) while
    // one is recording, so TestFlight logs include the library's messages.
    MbLiSetLoggingCallback(_slot, ClLogMessage);
    _clCallbacks.rumble = cb->rumble;
    _clCallbacks.connectionStatusUpdate = cb->connectionStatusUpdate;
    _clCallbacks.setHdrMode = cb->setHdrMode;
    _clCallbacks.rumbleTriggers = cb->rumbleTriggers;
    _clCallbacks.setMotionEventState = cb->setMotionEventState;
    _clCallbacks.setControllerLED = cb->setControllerLED;
    _clCallbacks.setAdaptiveTriggers = cb->setAdaptiveTriggers;

    [[NSNotificationCenter defaultCenter] addObserver:self
           selector:@selector(handleAudioSessionInterruption:)
               name:AVAudioSessionInterruptionNotification
             object:nil];
#if TARGET_OS_TV
    for (NSNotificationName name in @[AVAudioEngineConfigurationChangeNotification, AVAudioSessionRouteChangeNotification]) {
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handlePlaybackConfigurationChange:) name:name object:nil];
    }
#endif
    
    return self;
}

- (void)dealloc
{
    if (_started && !_terminated) {
        // Still connected (e.g. its window was closed): stop this library copy
        // before the slot can go to another stream. terminate releases the slot
        // once LiStopConnection() returns.
        [self terminate];
    } else if (_ownsSlot) {
        // Never started: give the slot back.
        [Connection releaseStreamSlot:_slot];
    }
}

-(void) main
{
    MbSlot *S = &gSlots[_slot];
    _started = YES;
    [S->initLock lock];
    MbLiStartConnection(_slot, &_serverInfo,
                      &_streamConfig,
                      &_clCallbacks,
                      &_drCallbacks,
                      &_arCallbacks,
                      NULL, 0,
                      NULL, 0);
    [S->initLock unlock];
}

@end
