#import "hud_engine.h"

#import "engine_bridge.h"
#import "engine_log.h"
#import "hud_stage.h"
#import "web_shell.h"

#import <UIKit/UIKit.h>
#import <math.h>
#import <stdatomic.h>

@interface KREHudNativeLoop : NSObject
@property (nonatomic, copy) NSString *loopId;
@property (nonatomic, assign) double intervalMs;
@property (nonatomic, assign) BOOL isJS;
@property (nonatomic, assign) BOOL isTest;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic, assign) BOOL cancelled;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, assign) double screenWidth;
@property (nonatomic, assign) double screenHeight;
@property (nonatomic, assign) unsigned long long tick;
@end

@implementation KREHudNativeLoop
@end

static NSRecursiveLock *gHudEngineLock = nil;
static KREHudStage gHudStage;
static _Atomic BOOL gHudReadyAtomic = NO;
static _Atomic BOOL gHudEnabledAtomic = NO;
static NSString *gHudLastError = nil;
static NSString *gHudWindowClass = @"AXUIPassiveWindow";
static NSInteger gHudWindowLevel = 1000000;
static NSTimeInterval gHudLastCommitAt = 0;
static unsigned gHudLastCommittedPrimitives = 0;
static unsigned long long gHudCommitCount = 0;
static NSMutableDictionary<NSString *, KREHudNativeLoop *> *gHudLoops = nil;
static dispatch_queue_t gHudLoopQueue = nil;
static atomic_uint_fast32_t gHudTestLoopCounter = 0;

static NSRecursiveLock *KREHudLock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gHudEngineLock = [NSRecursiveLock new];
        gHudEngineLock.name = @"KRWEngine.hud";
        gHudLoops = [NSMutableDictionary dictionary];
        gHudLoopQueue = dispatch_queue_create("com.shafuneko.krwengine.hudloops",
                                              DISPATCH_QUEUE_SERIAL);
        krehud_stage_reset(&gHudStage);
    });
    return gHudEngineLock;
}

static BOOL KREHudFail(NSString **error, NSString *message) {
    if (error) *error = message;
    return NO;
}

static double KREHudClampInterval(double ms, double fallback) {
    if (!isfinite(ms) || ms <= 0) ms = fallback;
    if (ms < 8) ms = 8;
    if (ms > 10000) ms = 10000;
    return ms;
}

BOOL KREHudReady(void) {
    return atomic_load_explicit(&gHudReadyAtomic, memory_order_acquire);
}

BOOL KREHudEnabled(void) {
    return atomic_load_explicit(&gHudEnabledAtomic, memory_order_acquire);
}

static void KREHudSetState(BOOL enabled, BOOL ready) {
    atomic_store_explicit(&gHudEnabledAtomic, enabled ? YES : NO,
                          memory_order_release);
    atomic_store_explicit(&gHudReadyAtomic, ready ? YES : NO,
                          memory_order_release);
}

BOOL KREHudEnable(BOOL enabled, NSString **error) {
    if (error) *error = nil;
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        if (enabled && KREHudReady() && KREHudEnabled()) return YES;
        if (!enabled && !KREHudEnabled() && !KREHudReady()) return YES;
        if (!enabled) {
            KREHudStopAllLoops();
        }
        NSString *reason = nil;
        BOOL ok = KREHudApply(nil, enabled ? 1 : 2, &reason);
        if (!ok) {
            KREHudSetState(NO, NO);
            gHudLastError = reason ?: (enabled ? @"HUD enable failed"
                                               : @"HUD disable failed");
            KRELogFormat(@"[hud] %@ failed: %@",
                enabled ? @"enable" : @"disable", gHudLastError);
            if (error) *error = gHudLastError;
            return NO;
        }
        if (enabled) {
            KREHudSetState(YES, YES);
            gHudLastError = nil;
            KRELogWrite(@"[hud] enabled (windowClass=AXUIPassiveWindow level=1000000)");
        } else {
            KREHudSetState(NO, NO);
            gHudLastError = nil;
            KRELogWrite(@"[hud] disabled");
        }
        return YES;
    } @finally {
        [lock unlock];
    }
}

void KREHudClearStaging(void) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        krehud_stage_reset(&gHudStage);
    } @finally {
        [lock unlock];
    }
}

BOOL KREHudStageBox(double x, double y, double w, double h, NSString *color,
                    double thickness, BOOL hasThickness) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        return krehud_stage_box(&gHudStage, x, y, w, h,
                                color.UTF8String, thickness,
                                hasThickness ? 1 : 0) != 0;
    } @finally {
        [lock unlock];
    }
}

BOOL KREHudStageText(double x, double y, NSString *text, NSString *color,
                     double size, BOOL hasSize) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        return krehud_stage_text(&gHudStage, x, y, text.UTF8String,
                                 color.UTF8String, size,
                                 hasSize ? 1 : 0) != 0;
    } @finally {
        [lock unlock];
    }
}

BOOL KREHudStageLine(double x1, double y1, double x2, double y2,
                     NSString *color, double thickness, BOOL hasThickness) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        return krehud_stage_line(&gHudStage, x1, y1, x2, y2,
                                 color.UTF8String, thickness,
                                 hasThickness ? 1 : 0) != 0;
    } @finally {
        [lock unlock];
    }
}

static NSArray<NSDictionary<NSString *, id> *> *
KREHudBuildFrameLocked(void) {
    NSMutableArray<NSDictionary<NSString *, id> *> *primitives =
        [NSMutableArray arrayWithCapacity:gHudStage.accepted];
    for (unsigned i = 0; i < gHudStage.box_count; ++i) {
        const KREHudBox *box = &gHudStage.boxes[i];
        [primitives addObject:@{
            @"kind": @"box",
            @"x": @(box->x), @"y": @(box->y),
            @"w": @(box->w), @"h": @(box->h),
            @"rgba": @(box->rgba), @"thickness": @(box->thickness),
        }];
    }
    for (unsigned i = 0; i < gHudStage.text_count; ++i) {
        const KREHudText *text = &gHudStage.texts[i];
        NSString *string = [[NSString alloc] initWithBytes:text->text
                                                   length:text->text_length
                                                 encoding:NSUTF8StringEncoding];
        if (!string.length) continue;
        [primitives addObject:@{
            @"kind": @"text",
            @"x": @(text->x), @"y": @(text->y),
            @"text": string,
            @"rgba": @(text->rgba), @"size": @(text->size),
        }];
    }
    for (unsigned i = 0; i < gHudStage.line_count; ++i) {
        const KREHudLine *line = &gHudStage.lines[i];
        [primitives addObject:@{
            @"kind": @"line",
            @"x1": @(line->x1), @"y1": @(line->y1),
            @"x2": @(line->x2), @"y2": @(line->y2),
            @"rgba": @(line->rgba), @"thickness": @(line->thickness),
        }];
    }
    return primitives;
}

BOOL KREHudCommit(NSString **error) {
    if (error) *error = nil;
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        if (!KREHudReady() || !KREHudEnabled()) {
            gHudLastError = @"HUD is not ready (call h5gg.hud.enable(true) first)";
            return KREHudFail(error, gHudLastError);
        }
        NSArray<NSDictionary<NSString *, id> *> *primitives =
            KREHudBuildFrameLocked();
        NSString *reason = nil;
        if (!KREHudApply(primitives, 0, &reason)) {
            gHudLastError = reason ?: @"HUD commit failed";
            KREHudSetState(NO, NO);
            KRELogFormat(@"[hud] commit failed: %@", gHudLastError);
            return KREHudFail(error, gHudLastError);
        }
        gHudLastCommitAt = [[NSDate date] timeIntervalSince1970];
        gHudLastCommittedPrimitives = (unsigned)primitives.count;
        gHudCommitCount++;
        gHudLastError = nil;
        return YES;
    } @finally {
        [lock unlock];
    }
}

static NSArray<NSString *> *KREHudLoopIDsLocked(BOOL jsLoops) {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (NSString *key in gHudLoops) {
        KREHudNativeLoop *loop = gHudLoops[key];
        if (loop.isJS == jsLoops) [ids addObject:key];
    }
    return ids;
}

NSDictionary<NSString *, id> *KREHudStatus(void) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        return @{
            @"ready": @(KREHudReady()),
            @"enabled": @(KREHudEnabled()),
            @"windowClass": gHudWindowClass ?: @"AXUIPassiveWindow",
            @"windowLevel": @(gHudWindowLevel),
            @"ignoresHitTest": @YES,
            @"staged": @{
                @"boxes": @(gHudStage.box_count),
                @"texts": @(gHudStage.text_count),
                @"lines": @(gHudStage.line_count),
                @"accepted": @(gHudStage.accepted),
                @"dropped": @(gHudStage.dropped),
            },
            @"lastCommittedPrimitives": @(gHudLastCommittedPrimitives),
            @"commitCount": @(gHudCommitCount),
            @"lastCommitAt": @(gHudLastCommitAt),
            @"lastError": gHudLastError ?: @"",
            @"loops": @{
                @"js": KREHudLoopIDsLocked(YES),
                @"native": KREHudLoopIDsLocked(NO),
            },
        };
    } @finally {
        [lock unlock];
    }
}

#pragma mark - Native loops

static NSString *KREHudSanitizedLoopID(NSString *raw) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSMutableString *clean = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    for (NSUInteger i = 0; i < raw.length && clean.length < 64; ++i) {
        unichar c = [raw characterAtIndex:i];
        if ([allowed characterIsMember:c]) [clean appendFormat:@"%C", c];
    }
    return clean.length ? [clean copy] : nil;
}

static void KREHudJSLoopFire(KREHudNativeLoop *loop) {
    @synchronized(loop) {
        if (loop.cancelled || loop.busy) return;
        loop.busy = YES;
    }
    NSString *loopId = loop.loopId;
    dispatch_async(dispatch_get_main_queue(), ^{
        KREWebViewController *web = KREGetWebViewController();
        if (!web) {
            @synchronized(loop) { loop.busy = NO; }
            return;
        }
        NSString *code = [NSString stringWithFormat:
            @"(function(){try{var f=(window.__krwHudLoopFns||{})['%@'];if(typeof f==='function')f();}catch(e){try{console.log('hud loop error',e);}catch(_){}}})()",
            loopId];
        [web evaluateJavaScript:code completion:^(id result, NSError *error) {
            @synchronized(loop) { loop.busy = NO; }
            if (error) {
                KRELogFormat(@"[hud] JS loop %@ error: %@", loopId,
                    error.localizedDescription ?: @"unknown");
            }
        }];
    });
}

static void KREHudTestLoopFire(KREHudNativeLoop *loop) {
    @synchronized(loop) {
        if (loop.cancelled || loop.busy) return;
        loop.busy = YES;
    }
    double width = loop.screenWidth > 0 ? loop.screenWidth : 390.0;
    double height = loop.screenHeight > 0 ? loop.screenHeight : 844.0;
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        loop.tick++;
        double cx = width / 2.0;
        double cy = height / 2.0;
        double travel = width > 90.0 ? width - 90.0 : 100.0;
        double boxX = 20.0 + fmod((double)(loop.tick * 14), travel);
        double boxY = height * 0.25;
        KREHudClearStaging();
        KREHudStageLine(cx - 12, cy, cx - 4, cy, @"#FFFFFFAA", 1.5, YES);
        KREHudStageLine(cx + 4, cy, cx + 12, cy, @"#FFFFFFAA", 1.5, YES);
        KREHudStageLine(cx, cy - 12, cx, cy - 4, @"#FFFFFFAA", 1.5, YES);
        KREHudStageLine(cx, cy + 4, cx, cy + 12, @"#FFFFFFAA", 1.5, YES);
        KREHudStageBox(boxX, boxY, 56, 96, @"#FF3B30", 1.5, YES);
        KREHudStageBox(boxX, boxY - 8, 56 * (0.35 + 0.65 *
            fmod((double)loop.tick / 24.0, 1.0)), 4, @"#30D158", 1.5, YES);
        KREHudStageText(boxX, boxY - 26, @"KRW HUD TEST", @"#FFFFFF", 12, YES);
        if (loop.tick % 2 == 0) {
            KREHudStageLine(20, height - 30, width - 20, height - 60,
                            @"#FFD60A", 2.0, YES);
        }
        NSString *reason = nil;
        if (!KREHudCommit(&reason)) {
            KRELogFormat(@"[hud] test loop %@ commit failed: %@",
                loop.loopId, reason ?: @"unknown");
        }
    } @finally {
        [lock unlock];
    }
    @synchronized(loop) { loop.busy = NO; }
}

static BOOL KREHudStartLoopInternal(NSString *loopId, double ms, BOOL isJS,
                                    double width, double height,
                                    NSString **error) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        NSString *cleanID = KREHudSanitizedLoopID(loopId);
        if (!cleanID) {
            return KREHudFail(error, @"invalid loop id");
        }
        if (gHudLoops[cleanID]) {
            if (error) *error = nil;
            return YES;
        }
        double interval = KREHudClampInterval(ms, isJS ? 33.0 : 500.0);
        KREHudNativeLoop *loop = [KREHudNativeLoop new];
        loop.loopId = cleanID;
        loop.intervalMs = interval;
        loop.isJS = isJS;
        loop.isTest = !isJS;
        loop.screenWidth = width;
        loop.screenHeight = height;
        dispatch_source_t timer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gHudLoopQueue);
        uint64_t intervalNs = (uint64_t)(interval * (double)NSEC_PER_MSEC);
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, intervalNs),
                                  intervalNs, (uint64_t)NSEC_PER_MSEC);
        loop.timer = timer;
        __weak KREHudNativeLoop *weakLoop = loop;
        if (isJS) {
            dispatch_source_set_event_handler(timer, ^{
                KREHudNativeLoop *strongLoop = weakLoop;
                if (strongLoop) KREHudJSLoopFire(strongLoop);
            });
        } else {
            dispatch_source_set_event_handler(timer, ^{
                KREHudNativeLoop *strongLoop = weakLoop;
                if (strongLoop) KREHudTestLoopFire(strongLoop);
            });
        }
        gHudLoops[cleanID] = loop;
        dispatch_resume(timer);
        KRELogFormat(@"[hud] %@ loop %@ started (ms=%.0f)",
            isJS ? @"JS" : @"test", cleanID, interval);
        if (error) *error = nil;
        return YES;
    } @finally {
        [lock unlock];
    }
}

BOOL KREHudStartJSLoop(NSString *loopId, double ms, NSString **error) {
    if (error) *error = nil;
    NSString *cleanID = KREHudSanitizedLoopID(loopId);
    if (!cleanID) return KREHudFail(error, @"invalid loop id");
    return KREHudStartLoopInternal(cleanID, ms, YES, 0, 0, error);
}

BOOL KREHudStartTestLoop(double ms, NSString **error) {
    if (error) *error = nil;
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        if (!KREHudReady() || !KREHudEnabled()) {
            return KREHudFail(error,
                @"HUD is not enabled (call hud_enable true first)");
        }
        __block double width = 390.0;
        __block double height = 844.0;
        if ([NSThread isMainThread]) {
            CGSize size = UIScreen.mainScreen.bounds.size;
            if (size.width > 0 && size.height > 0) {
                width = size.width;
                height = size.height;
            }
        } else {
            dispatch_sync(dispatch_get_main_queue(), ^{
                CGSize size = UIScreen.mainScreen.bounds.size;
                if (size.width > 0 && size.height > 0) {
                    width = size.width;
                    height = size.height;
                }
            });
        }
        unsigned long long index =
            atomic_fetch_add_explicit(&gHudTestLoopCounter, 1,
                                      memory_order_relaxed) + 1;
        NSString *loopId = [NSString stringWithFormat:@"hudloop-%llu", index];
        return KREHudStartLoopInternal(loopId, ms, NO, width, height, error);
    } @finally {
        [lock unlock];
    }
}

BOOL KREHudStopLoop(NSString *loopId) {
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        NSArray<NSString *> *keys = nil;
        if (loopId.length) {
            NSString *cleanID = KREHudSanitizedLoopID(loopId);
            keys = (cleanID && gHudLoops[cleanID]) ? @[cleanID] : @[];
        } else {
            keys = gHudLoops.allKeys;
        }
        for (NSString *key in keys) {
            KREHudNativeLoop *loop = gHudLoops[key];
            @synchronized(loop) {
                loop.cancelled = YES;
            }
            if (loop.timer) dispatch_source_cancel(loop.timer);
            [gHudLoops removeObjectForKey:key];
        }
        if (keys.count) {
            KRELogFormat(@"[hud] stopped %lu loop(s)", (unsigned long)keys.count);
        }
        return keys.count > 0;
    } @finally {
        [lock unlock];
    }
}

void KREHudStopAllLoops(void) {
    (void)KREHudStopLoop(nil);
}

void KREHudResetForStop(void) {
    KREHudStopAllLoops();
    NSRecursiveLock *lock = KREHudLock();
    [lock lock];
    @try {
        KREHudSetState(NO, NO);
        krehud_stage_reset(&gHudStage);
        gHudLastError = @"KRW stopped";
    } @finally {
        [lock unlock];
    }
}
