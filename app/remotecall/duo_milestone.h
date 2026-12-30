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

// Applies one native overlay action to SpringBoard windows:
// HUD AXUIPassiveWindow "KRWEngineHud" (level 1000000, passive) + EXIT
// "KRWEngineHudExit" (level 1000001), interactive icon "KRWEngineIcon"
// (level 1000002) and interactive floating menu "KRWEngineMenu"
// (level 1000001). Icon and menu host WKWebView (or UIWebView fallback)
// pages loaded from baseURL (/ui/icon.html and /ui/index.html).
// action: 0 = commit HUD frame (primitives {kind:"box"/"text"/"line"}),
// 1 = enable HUD + EXIT + icon/menu (menu hidden), 2 = hide HUD + EXIT +
// menu (icon stays), 3 = show icon + ensure menu (menu hidden, applies
// layout), 4 = hide icon + menu, 5 = toggle menu visibility, 6 = show
// long-press confirm window, 7 = hide confirm window, 8 = respring
// (terminateWithSuccess), 9 = end overlay (hide HUD/EXIT/icon/menu/confirm).
// icon/menu X/Y/W/H are screen-pt layout hints (<=0 falls back to defaults:
// icon right-center 56x56, menu 370x420 centered). Each call runs one Duo
// RemoteCall session and requires the worker I/O attached (KREHudApply).
// Drawing uses pooled views/diffing and never writes game process memory.
FOUNDATION_EXPORT BOOL krw_duo_hud_apply(
    NSArray<NSDictionary<NSString *, id> *> * _Nullable primitives,
    NSInteger action,
    double screenWidth,
    double screenHeight,
    NSString * _Nullable baseURL,
    double iconX, double iconY,
    double menuX, double menuY,
    double menuWidth, double menuHeight,
    krw_log_block_t _Nullable logger,
    NSError **error);

NS_ASSUME_NONNULL_END
