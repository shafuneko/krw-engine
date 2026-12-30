#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted on the main queue after any log line is written or the log is cleared.
FOUNDATION_EXPORT NSNotificationName const HudLogDidChangeNotification;

/// Appends one or more lines to Documents/knives-hud.log, NSLog, and the
/// in-memory tail shown by the app. Safe to call from any thread.
FOUNDATION_EXPORT void HudLogWrite(NSString *line);
FOUNDATION_EXPORT void HudLogFormat(NSString *format, ...)
    NS_FORMAT_FUNCTION(1, 2);

/// Snapshot of the most recent in-memory log lines (oldest first).
FOUNDATION_EXPORT NSArray<NSString *> *HudLogRecentLines(void);

/// Full path of Documents/knives-hud.log.
FOUNDATION_EXPORT NSString *HudLogFilePath(void);

/// Truncates the log file and clears the in-memory tail.
FOUNDATION_EXPORT void HudLogClear(void);

/// One-line description of the running device and build.
FOUNDATION_EXPORT NSString *HudDeviceSummary(void);

NS_ASSUME_NONNULL_END
