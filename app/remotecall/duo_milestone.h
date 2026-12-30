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

// Creates (enable = YES) or hides (enable = NO) the KRW Engine SpringBoard
// overlay. The full-screen window is an AXUIPassiveWindow (touch-through on
// the validated iPhone 18,3 / 27.2.1 setup) with a translucent red tint, a
// centered "KRW Engine" label, a bottom bar, and a small interactive EXIT
// window whose button calls [UIApplication sharedApplication]
// terminateWithSuccess. Windows are tagged with accessibilityIdentifier
// "KRWEngineOverlay" / "KRWEngineExit" and stay visible after this app exits;
// a later call on the same boot finds and reuses them, so ON/OFF are
// idempotent across launches.
FOUNDATION_EXPORT BOOL krw_duo_overlay_control(
    BOOL enable,
    void (^ _Nullable progress)(NSInteger stage),
    krw_log_block_t _Nullable logger,
    NSError **error);

// Applies one native HUD action to the SpringBoard AXUIPassiveWindow overlay
// (accessibilityIdentifier "KRWEngineHud") and its 80x80 EXIT button window
// ("KRWEngineHudExit", terminateWithSuccess). action: 0 = commit frame
// (primitives array of {kind:"box"/"text"/"line", ...}), 1 = create/show,
// 2 = hide. Each call runs one Duo RemoteCall session and requires the worker
// I/O to be attached (see engine_bridge.m KREHudApply). Drawing uses pooled
// UIView/UILabel objects and only sends changed properties; it never writes
// game process memory.
FOUNDATION_EXPORT BOOL krw_duo_hud_apply(
    NSArray<NSDictionary<NSString *, id> *> * _Nullable primitives,
    NSInteger action,
    krw_log_block_t _Nullable logger,
    NSError **error);

NS_ASSUME_NONNULL_END
