//
//  COStore.h
//  ScreenTranslate
//
//  Shared settings storage used by both the settings app (running as
//  mobile) and the HUD overlay process (running as root).
//  New code for ScreenTranslate; not part of TrollSpeed.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Keys of the shared settings dictionary (settings.plist).
extern NSString * const COSettingsKeyTranslateEnabled;
extern NSString * const COSettingsKeyTranslateSourceLang;
extern NSString * const COSettingsKeyTranslateButtonXRatio;
extern NSString * const COSettingsKeyTranslateButtonYRatio;
extern NSString * const COSettingsKeyTranslateButtonSize;

/// Directory both processes can access. On device this is
/// /var/mobile/Library/ScreenTranslate. Created on demand with mode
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
