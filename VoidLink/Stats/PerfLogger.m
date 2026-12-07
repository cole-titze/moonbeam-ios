//
//  PerfLogger.m
//  Moonbeam
//

#import "PerfLogger.h"
#import <QuartzCore/QuartzCore.h>
#import <stdatomic.h>

NSString * const PerfLogEnabledDefaultsKey = @"MBPerfLogEnabled";

// Sessions kept on the device (each is a .csv and a .log).
static const NSUInteger PerfLogMaxSessions = 10;
// A runaway log (say, a warning every packet) stops growing past this.
static const unsigned long long PerfLogMaxTextBytes = 8ull * 1024 * 1024;
static const double PerfLogSampleInterval = 0.5;

static dispatch_queue_t perfLogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("moonbeam.perflog", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

// Only touched on perfLogQueue.
static NSFileHandle *csvHandle;
static NSFileHandle *textHandle;
static unsigned long long textBytes;
static BOOL textTruncated;
static dispatch_source_t sampleTimer;
static CFTimeInterval sessionStart;
// Read from any thread, so callers can skip formatting log lines.
static atomic_bool recording;

bool PerfLogIsRecording(void) {
    return atomic_load_explicit(&recording, memory_order_relaxed);
}

@implementation PerfLogger

+ (BOOL)isEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:PerfLogEnabledDefaultsKey];
}

+ (BOOL)isRecording {
    return atomic_load_explicit(&recording, memory_order_relaxed);
}

+ (NSURL *)logDirectory {
    NSURL *support = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"PerfLogs" isDirectory:YES];
}

+ (NSArray<NSURL *> *)logFiles {
    NSArray<NSURL *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:[self logDirectory]
                                                            includingPropertiesForKeys:nil
                                                                               options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                                 error:nil] ?: @[];
    // Names start with the session's date and time, so this is newest first.
    return [files sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        return [b.lastPathComponent compare:a.lastPathComponent];
    }];
}

+ (void)deleteAllLogs {
    dispatch_sync(perfLogQueue(), ^{
        BOOL writing = csvHandle != nil;
        NSArray<NSURL *> *files = [self logFiles];
        // Keep the session being written (the newest .csv and .log).
        NSUInteger skip = writing ? 2 : 0;
        for (NSUInteger i = skip; i < files.count; i++) {
            [[NSFileManager defaultManager] removeItemAtURL:files[i] error:nil];
        }
    });
}

// Called on perfLogQueue.
+ (void)trimOldSessions {
    NSArray<NSURL *> *files = [self logFiles];
    NSMutableOrderedSet<NSString *> *sessions = [NSMutableOrderedSet orderedSet];
    for (NSURL *file in files) {
        [sessions addObject:file.lastPathComponent.stringByDeletingPathExtension];
    }
    if (sessions.count <= PerfLogMaxSessions) return;
    NSSet<NSString *> *keep = [NSSet setWithArray:[sessions.array subarrayWithRange:NSMakeRange(0, PerfLogMaxSessions)]];
    for (NSURL *file in files) {
        if (![keep containsObject:file.lastPathComponent.stringByDeletingPathExtension]) {
            [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
        }
    }
}

static void writeLine(NSFileHandle *handle, NSString *line) {
    NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    @try {
        [handle writeData:data];
    } @catch (NSException *exception) {
        // Out of space or the file went away: drop the line.
    }
}

// Called on perfLogQueue.
+ (void)closeFiles {
    if (sampleTimer) {
        dispatch_source_cancel(sampleTimer);
        sampleTimer = nil;
    }
    atomic_store(&recording, false);
    [csvHandle closeFile];
    [textHandle closeFile];
    csvHandle = nil;
    textHandle = nil;
}

+ (void)startSessionWithHeader:(NSArray<NSString *> *)header
                     csvColumns:(NSString *)csvColumns
                        sampler:(NSString * _Nullable (^)(void))sampler {
    if (![self isEnabled]) return;

    dispatch_async(perfLogQueue(), ^{
        [self closeFiles];

        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *dir = [self logDirectory];
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];

        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *base = [NSString stringWithFormat:@"moonbeam-perf-%@", [formatter stringFromDate:[NSDate date]]];
        NSURL *csvURL = [dir URLByAppendingPathComponent:[base stringByAppendingPathExtension:@"csv"]];
        NSURL *textURL = [dir URLByAppendingPathComponent:[base stringByAppendingPathExtension:@"log"]];
        [fm createFileAtPath:csvURL.path contents:nil attributes:nil];
        [fm createFileAtPath:textURL.path contents:nil attributes:nil];

        csvHandle = [NSFileHandle fileHandleForWritingToURL:csvURL error:nil];
        textHandle = [NSFileHandle fileHandleForWritingToURL:textURL error:nil];
        if (!csvHandle || !textHandle) {
            [self closeFiles];
            return;
        }
        textBytes = 0;
        textTruncated = NO;
        sessionStart = CACurrentMediaTime();
        atomic_store(&recording, true);

        for (NSString *line in header) {
            writeLine(csvHandle, [@"# " stringByAppendingString:line]);
            writeLine(textHandle, line);
        }
        writeLine(csvHandle, [@"t_s," stringByAppendingString:csvColumns]);
        writeLine(textHandle, @"");

        [self trimOldSessions];

        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, perfLogQueue());
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PerfLogSampleInterval * NSEC_PER_SEC)),
                                  (uint64_t)(PerfLogSampleInterval * NSEC_PER_SEC),
                                  (uint64_t)(0.05 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(timer, ^{
            if (sampleTimer != timer || !csvHandle) return;
            NSString *row = sampler();
            if (row) {
                writeLine(csvHandle, [NSString stringWithFormat:@"%.1f,%@", CACurrentMediaTime() - sessionStart, row]);
            }
        });
        sampleTimer = timer;
        dispatch_resume(timer);
    });
}

+ (void)stopSession {
    dispatch_async(perfLogQueue(), ^{
        if (!csvHandle) return;
        writeLine(textHandle, [NSString stringWithFormat:@"[%.1f] Log ended", CACurrentMediaTime() - sessionStart]);
        [self closeFiles];
    });
}

+ (void)appendLogLine:(NSString *)line {
    CFTimeInterval now = CACurrentMediaTime();
    dispatch_async(perfLogQueue(), ^{
        if (!textHandle || textTruncated) return;
        NSString *stamped = [NSString stringWithFormat:@"[%.1f] %@", now - sessionStart,
                             [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]]];
        textBytes += stamped.length + 1;
        if (textBytes > PerfLogMaxTextBytes) {
            textTruncated = YES;
            writeLine(textHandle, @"(log too long, later lines dropped)");
            return;
        }
        writeLine(textHandle, stamped);
    });
}

+ (void)noteEvent:(NSString *)event {
    CFTimeInterval now = CACurrentMediaTime();
    [self appendLogLine:[@"EVENT " stringByAppendingString:event]];
    dispatch_async(perfLogQueue(), ^{
        if (!csvHandle) return;
        writeLine(csvHandle, [NSString stringWithFormat:@"# %.1f EVENT %@", now - sessionStart, event]);
    });
}

@end
