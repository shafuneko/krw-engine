#import <Foundation/Foundation.h>

#import "krw.h"
#import "duo_worker_io.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL krw_duo_remotecall_milestone_is_supported(void);

// A failed worker request must not fall back to controller-local kernel I/O.
FOUNDATION_EXPORT BOOL krw_duo_attach_worker_io(
    RCDuoWorkerIO *io, NSError **error);
FOUNDATION_EXPORT void krw_duo_detach_worker_io(void);
FOUNDATION_EXPORT BOOL krw_duo_worker_io_quarantined(void);

FOUNDATION_EXPORT BOOL krw_duo_remote_call(
    void (^ _Nullable progress)(NSInteger stage),
    krw_log_block_t _Nullable logger,
    NSError **error);

// Runs only the cross-process getpid call and restores the target. It does
// not create the visual overlay. `remotePID` receives SpringBoard's PID.
FOUNDATION_EXPORT BOOL krw_duo_getpid(
    pid_t *remotePID,
    krw_log_block_t _Nullable logger,
    NSError **error);

// Creates (enable = YES) or hides (enable = NO) the KnivesHUD SpringBoard
// overlay: a full-screen translucent red tint, a centered "KnivesHUD" label,
// and a bottom bar with a label. The overlay window is tagged with
// accessibilityIdentifier "KnivesHUDOverlay" and stays visible after this app
// exits, matching the Terminus Demo overlay lifetime. A later call on the same
// boot finds the tagged window, so ON/OFF are idempotent across launches.
FOUNDATION_EXPORT BOOL krw_duo_hud_overlay(
    BOOL enable,
    void (^ _Nullable progress)(NSInteger stage),
    krw_log_block_t _Nullable logger,
    NSError **error);

NS_ASSUME_NONNULL_END
