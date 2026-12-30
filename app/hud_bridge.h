#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^HudLogBlock)(NSString *line);

/// Runs KASLR + the kernel exploit + target layout resolution + a process
/// memory self-test. Call from a background thread. Returns YES when kernel
/// R/W and the live layout are ready for the other features.
FOUNDATION_EXPORT BOOL HudRunExploit(HudLogBlock log);

/// Restores kernel state owned by KRW and releases its carrier. The
/// SpringBoard overlay window, if one was created, is not affected.
FOUNDATION_EXPORT BOOL HudStopExploit(HudLogBlock log);

FOUNDATION_EXPORT BOOL HudExploitReady(void);
FOUNDATION_EXPORT NSString *HudExploitSummary(void);

/// Kernel R/W process enumeration (allproc list, PID hash fallback).
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
HudListProcesses(NSString * _Nullable * _Nullable error);

/// Process memory read/write through the target task's page tables and the
/// physical aperture. `HudReadMemory` also accepts canonical kernel addresses.
FOUNDATION_EXPORT BOOL HudReadMemory(pid_t pid, uint64_t address, size_t length,
                                      NSData * _Nullable * _Nullable output,
                                      NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL HudWriteMemory(pid_t pid, uint64_t address,
                                       NSData *data,
                                       NSString * _Nullable * _Nullable error);

/// Creates/shows or hides the KnivesHUD SpringBoard overlay through Duo
/// RemoteCall. Requires KRW ready and a resolved 42-bit (Duo) target.
FOUNDATION_EXPORT BOOL HudSetOverlayEnabled(
    BOOL enable,
    void (^ _Nullable progress)(NSInteger stage),
    HudLogBlock log,
    NSString * _Nullable * _Nullable error);

/// Formats bytes as a classic hex dump.
FOUNDATION_EXPORT NSString *HudHexDump(NSData *data, uint64_t baseAddress);

/// Parses "0x1234", "1234", or "ff" into an unsigned 64-bit value.
FOUNDATION_EXPORT BOOL HudParseHexUInt64(NSString *text, uint64_t * _Nonnull value);

/// Parses "de ad be ef", "0xde 0xad 0xbe 0xef", or "deadbeef" into bytes.
FOUNDATION_EXPORT NSData * _Nullable HudParseHexBytes(NSString *text);

NS_ASSUME_NONNULL_END
