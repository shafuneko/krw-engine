#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Enumerates live processes through kernel R/W. Requires an active KRW session
/// and a resolved target layout. Each dictionary contains:
///   @"pid"  NSNumber (uint32)
///   @"name" NSString
///   @"proc" NSString (kernel proc address, hex)
/// The allproc list is preferred; the PID hash table is the fallback.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
HudSnapshotProcesses(NSString * _Nullable * _Nullable error);

/// One-line description of where the last successful snapshot came from.
FOUNDATION_EXPORT NSString *HudProcessSnapshotSource(void);

NS_ASSUME_NONNULL_END
