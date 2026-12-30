#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Reads `length` bytes from user virtual address `address` in process `pid`
/// using kernel R/W: target task -> vm_map -> pmap -> page-table walk, then the
/// 42-bit physical aperture for the data page. Fails closed on any invalid
/// descriptor. Also accepts a canonical kernel address for direct kernel reads.
FOUNDATION_EXPORT BOOL HudPMRead(pid_t pid,
                                 uint64_t address,
                                 size_t length,
                                 NSData * _Nullable * _Nullable output,
                                 NSString * _Nullable * _Nullable error);

/// Writes `data` to user virtual address `address` in process `pid` through
/// the same page-table walk and physical aperture, then reads the bytes back
/// and verifies them. `data.length` is capped at 1 MiB.
FOUNDATION_EXPORT BOOL HudPMWrite(pid_t pid,
                                  uint64_t address,
                                  NSData *data,
                                  NSString * _Nullable * _Nullable error);

/// Reads and writes a private marker in this app through the pm_read/pm_write
/// path to prove the live task/pmap/aperture chain on the current boot.
FOUNDATION_EXPORT BOOL HudPMSelfTest(NSString * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
