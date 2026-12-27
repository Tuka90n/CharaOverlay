//
//  COStore.h
//  MangaRef
//
//  Shared settings / character storage used by both the settings app
//  (running as mobile) and the HUD overlay process (running as root).
//  New code for MangaRef; not part of TrollSpeed.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Keys of the shared settings dictionary (settings.plist).
extern NSString * const COSettingsKeyCharacters;
extern NSString * const COSettingsKeySelectedCharacterID;
extern NSString * const COSettingsKeyVisible;
extern NSString * const COSettingsKeyTouchThrough;
extern NSString * const COSettingsKeySizePoints;
extern NSString * const COSettingsKeyOpacity;
extern NSString * const COSettingsKeyCenterXRatio;
extern NSString * const COSettingsKeyCenterYRatio;
extern NSString * const COSettingsKeyGridEnabled;
extern NSString * const COSettingsKeyGridType;
extern NSString * const COSettingsKeyGridOpacity;
extern NSString * const COSettingsKeyPaletteColors;
extern NSString * const COSettingsKeyPaletteVisible;
extern NSString * const COSettingsKeyPaletteXRatio;
extern NSString * const COSettingsKeyPaletteYRatio;

/// Directory both processes can access. On device this is
/// /var/mobile/Library/MangaRefOverlay (the app has the no-sandbox and
/// platform-application entitlements inherited from TrollSpeed, and the
/// HUD process runs as root). In the simulator it is inside the app
/// container. The directory is created on demand with mode 0755 and,
/// when created/written by root, ownership is handed to mobile (501)
/// so the settings app can keep writing.
NSString *COSharedDirectoryPath(void);

/// <shared>/characters — one PNG or GIF per character.
NSString *COCharactersDirectoryPath(void);

/// <shared>/settings.plist
NSString *COSettingsFilePath(void);

/// Loads settings.plist merged over defaults. Always returns a mutable
/// dictionary with every COSettingsKey* present. Character entries are
/// normalized to mutable dictionaries carrying per-character fields
/// (kind/visible/centerXRatio/centerYRatio/sizePoints/opacity),
/// migrated from the legacy global values when missing.
NSMutableDictionary *COLoadSettings(void);

/// Writes settings atomically (mode 0644, chown to mobile when root).
/// If notifyName is non-NULL it is posted via notify_post afterwards
/// (NOTIFY_RELOAD_HUD from the settings app, NOTIFY_RELOAD_APP from HUD).
BOOL COSaveSettings(NSDictionary *settings, const char * _Nullable notifyName);

/// Absolute path of the image file for a character dictionary
/// ({id, name, file}), or nil if the entry is malformed.
NSString * _Nullable COImagePathForCharacter(NSDictionary *character);

/// Downscales to at most maxDimension on the long edge, preserving
/// alpha. Returns the original image if already small enough.
UIImage *CODownscaledImage(UIImage *image, CGFloat maxDimension);

/// Loads an image file via ImageIO thumbnailing so a huge PNG never
/// fully decodes in the resident HUD process. maxDimension in pixels.
UIImage * _Nullable COLoadImageAtPath(NSString *path, CGFloat maxDimension);

/// YES if the data starts with a GIF87a/GIF89a signature.
BOOL CODataIsGIF(NSData *data);

/// @"gif" or @"png" for a character dictionary (defaults to @"png"
/// for entries saved before GIF support; infers from the file
/// extension when kind is absent).
NSString *COCharacterKind(NSDictionary *character);

NS_ASSUME_NONNULL_END
