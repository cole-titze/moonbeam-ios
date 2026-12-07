//
//  PerfLogger.h
//  Moonbeam
//
//  Experimental "Record Performance Log": while a Sunshine stream runs,
//  writes one CSV row per stats window (about once a second) and copies
//  the app and streaming-library log lines to a text file, so a session
//  can be shared and looked at afterwards.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// UserDefaults key of the Experimental toggle.
extern NSString * const PerfLogEnabledDefaultsKey;

@interface PerfLogger : NSObject

/// Whether the setting is on.
+ (BOOL)isEnabled;

/// Whether a session is being written (cheap; safe from any thread).
+ (BOOL)isRecording;

/// Starts a new log session if the setting is on. `header` lines are
/// written at the top of both files (as `#` comments in the CSV).
/// `sampler` is called every half second off the main thread; it returns
/// the CSV row for a new stats window, or nil when there's nothing new.
+ (void)startSessionWithHeader:(NSArray<NSString *> *)header
                     csvColumns:(NSString *)csvColumns
                        sampler:(NSString * _Nullable (^)(void))sampler;

/// Ends the current session, if any, and closes the files.
+ (void)stopSession;

/// Adds a line to the current session's text log (no-op without one).
+ (void)appendLogLine:(NSString *)line;

/// Adds a line to the text log and a marker row to the CSV, for things
/// like the stream ending or the app going to the background.
+ (void)noteEvent:(NSString *)event;

/// The log folder's files, newest first.
+ (NSArray<NSURL *> *)logFiles;

/// Deletes every saved log (not the one being written).
+ (void)deleteAllLogs;

@end

NS_ASSUME_NONNULL_END
