#import "hud_log.h"

#import <sys/sysctl.h>
#import <unistd.h>

NSNotificationName const HudLogDidChangeNotification =
    @"HudLogDidChangeNotification";

static const NSUInteger kHudLogMaxLines = 800;
static NSLock *HudLogLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSLock new];
    });
    return lock;
}

static NSMutableArray<NSString *> *HudLogLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lines = [NSMutableArray array];
    });
    return lines;
}

static NSFileHandle *HudLogHandle(void) {
    static NSFileHandle *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = HudLogFilePath();
        NSFileManager *manager = [NSFileManager defaultManager];
        if (![manager fileExistsAtPath:path]) {
            [manager createFileAtPath:path contents:nil attributes:nil];
        }
        handle = [NSFileHandle fileHandleForWritingAtPath:path];
        @try {
            [handle seekToEndOfFile];
        } @catch (__unused NSException *exception) {
            handle = nil;
        }
    });
    return handle;
}

static NSString *HudSysctlString(const char *name) {
    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size < 2) {
        return @"?";
    }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) {
        return @"?";
    }
    NSString *value = [NSString stringWithUTF8String:data.bytes];
    return value.length ? value : @"?";
}

NSString *HudLogFilePath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *documents = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents"];
        [[NSFileManager defaultManager]
            createDirectoryAtPath:documents
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
        path = [documents stringByAppendingPathComponent:@"knives-hud.log"];
    });
    return path;
}

NSString *HudDeviceSummary(void) {
    NSString *version =
        [NSBundle.mainBundle objectForInfoDictionaryKey:
            @"CFBundleShortVersionString"];
    if (![version isKindOfClass:NSString.class]) version = @"0.1";
    return [NSString stringWithFormat:@"%@ (%@) / iOS %@ (%@) / KnivesHUD %@",
        HudSysctlString("hw.machine"), HudSysctlString("hw.model"),
        HudSysctlString("kern.osproductversion"),
        HudSysctlString("kern.osversion"), version];
}

static NSDateFormatter *HudLogFormatter(void) {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    return formatter;
}

void HudLogWrite(NSString *line) {
    if (line == nil) line = @"";
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\n"];
    if (parts.count == 0) return;

    NSLock *lock = HudLogLock();
    [lock lock];
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    NSDate *now = [NSDate date];
    NSString *stamp = [HudLogFormatter() stringFromDate:now];
    for (NSString *part in parts) {
        if (part.length == 0 && parts.count > 1) continue;
        [entries addObject:[NSString stringWithFormat:@"[%@] %@", stamp, part]];
    }
    if (entries.count == 0) {
        [lock unlock];
        return;
    }
    NSMutableArray<NSString *> *lines = HudLogLines();
    [lines addObjectsFromArray:entries];
    if (lines.count > kHudLogMaxLines) {
        [lines removeObjectsInRange:NSMakeRange(0, lines.count - kHudLogMaxLines)];
    }
    NSFileHandle *handle = HudLogHandle();
    NSData *data = [[[entries componentsJoinedByString:@"\n"]
        stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (handle && data) {
        @try {
            [handle seekToEndOfFile];
            [handle writeData:data];
        } @catch (__unused NSException *exception) {
        }
    }
    [lock unlock];

    for (NSString *entry in entries) {
        NSLog(@"[KnivesHUD] %@", entry);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:HudLogDidChangeNotification
                          object:nil];
    });
}

void HudLogFormat(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    HudLogWrite(line);
}

NSArray<NSString *> *HudLogRecentLines(void) {
    NSLock *lock = HudLogLock();
    [lock lock];
    NSArray<NSString *> *copy = [HudLogLines() copy];
    [lock unlock];
    return copy ?: @[];
}

void HudLogClear(void) {
    NSLock *lock = HudLogLock();
    [lock lock];
    [HudLogLines() removeAllObjects];
    NSFileHandle *handle = HudLogHandle();
    if (handle) {
        @try {
            [handle truncateFileAtOffset:0];
            [handle seekToFileOffset:0];
        } @catch (__unused NSException *exception) {
        }
    }
    [lock unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:HudLogDidChangeNotification
                          object:nil];
    });
}
