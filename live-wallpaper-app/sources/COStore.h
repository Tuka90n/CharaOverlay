//
//  COStore.h
//  LiveWallpaperLoop
//
//  Shared settings storage used by both the settings app (running as
//  mobile) and the HUD overlay process (running as root).
//  New code for LiveWallpaperLoop; not part of TrollSpeed.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Keys of the shared settings dictionary (settings.plist).
extern NSString * const COSettingsKeyLoopEnabled;
extern NSString * const COSettingsKeyLoopInterval;
extern NSString * const COSettingsKeyLastBackupPath;
extern NSString * const COSettingsKeyLastPatchReport;
extern NSString * const COSettingsKeyDaemonHeartbeatAt;
extern NSString * const COSettingsKeyDaemonPid;
extern NSString * const COSettingsKeyLastKillAt;

/// Loop interval bounds (seconds). The settling clip is 5s; the
/// default 5.3 leaves 0.3s for the provider restart. The slider
/// exists because the actual playback start offset on device is
/// unknown, so the seam has to be tuned by eye in 0.1s steps.
extern const NSTimeInterval COLoopIntervalMin;
extern const NSTimeInterval COLoopIntervalMax;
extern const NSTimeInterval COLoopIntervalDefault;

/// Effective loop interval from settings, clamped to the bounds
/// above (missing/invalid values fall back to the default).
NSTimeInterval COEffectiveLoopInterval(NSDictionary *settings);

/// Directory both processes can access. On device this is
/// /var/mobile/Library/LiveWallpaperLoop. Created on demand with mode
/// 0755; when created/written by root, ownership is handed to mobile
/// (501) so the settings app can keep writing.
NSString *COSharedDirectoryPath(void);

/// <shared>/settings.plist
NSString *COSettingsFilePath(void);

/// Loads settings.plist merged over defaults.
NSMutableDictionary *COLoadSettings(void);

/// Writes settings atomically (mode 0644, chown to mobile when root).
/// If notifyName is non-NULL it is posted via notify_post afterwards.
BOOL COSaveSettings(NSDictionary *settings, const char * _Nullable notifyName);

NS_ASSUME_NONNULL_END
