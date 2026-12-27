//
//  COStore.mm
//  CharaOverlay2
//
//  New code for CharaOverlay2; not part of TrollSpeed.
//

#import <notify.h>
#import <sys/stat.h>
#import <string.h>
#import <unistd.h>
#import <stdio.h>
#import <ImageIO/ImageIO.h>

#import "COStore.h"

NSString * const COSettingsKeyCharacters = @"characters";
NSString * const COSettingsKeySelectedCharacterID = @"selectedCharacterID";
NSString * const COSettingsKeyVisible = @"visible";
NSString * const COSettingsKeyTouchThrough = @"touchThrough";
NSString * const COSettingsKeySizePoints = @"sizePoints";
NSString * const COSettingsKeyOpacity = @"opacity";
NSString * const COSettingsKeyCenterXRatio = @"centerXRatio";
NSString * const COSettingsKeyCenterYRatio = @"centerYRatio";

static void COFixOwnershipAndMode(NSString *path, mode_t mode)
{
    chmod([path fileSystemRepresentation], mode);
    if (getuid() == 0) {
        // Hand ownership to mobile so the settings app (uid 501) can
        // rewrite files the root HUD process created.
        chown([path fileSystemRepresentation], 501, 501);
    }
}

static void COEnsureDirectory(NSString *path)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDir] || !isDir) {
        [fm createDirectoryAtPath:path
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
    }
    COFixOwnershipAndMode(path, 0755);
}


#if !TARGET_OS_SIMULATOR
/// First-launch migration from the legacy app (キャラ常駐 /
/// app.charaoverlay.troll, data in /var/mobile/Library/CharaOverlay).
/// Runs only when this app has no settings.plist yet and the legacy
/// settings exist. Character images are copied first and settings are
/// written last, so a failed copy leaves no new settings behind and
/// the next launch retries. Legacy data is only read, never modified
/// or deleted. The copied settings start with the master visible
/// switch OFF so the old and new overlays do not show at the same
/// time; per-character visibility/position/speed etc. are preserved.
/// Existing new-app settings are never overwritten.
static void COMigrateLegacyDataIfNeeded(void)
{
    NSString *newDirectory = @"/var/mobile/Library/CharaOverlay2";
    NSString *newSettingsPath = [newDirectory stringByAppendingPathComponent:@"settings.plist"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:newSettingsPath]) {
        return;
    }
    NSString *legacyDirectory = @"/var/mobile/Library/CharaOverlay";
    NSString *legacySettingsPath = [legacyDirectory stringByAppendingPathComponent:@"settings.plist"];
    NSDictionary *legacySettings = [NSDictionary dictionaryWithContentsOfFile:legacySettingsPath];
    if (![legacySettings isKindOfClass:[NSDictionary class]]) {
        return;
    }
    COEnsureDirectory(newDirectory);
    NSString *newCharacters = [newDirectory stringByAppendingPathComponent:@"characters"];
    COEnsureDirectory(newCharacters);
    NSString *legacyCharacters = [legacyDirectory stringByAppendingPathComponent:@"characters"];
    BOOL legacyIsDirectory = NO;
    if ([fm fileExistsAtPath:legacyCharacters isDirectory:&legacyIsDirectory] && legacyIsDirectory) {
        NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:legacyCharacters error:nil];
        if (names == nil) {
            return; // Cannot list legacy images; retry on next launch.
        }
        for (NSString *name in names) {
            NSString *source = [legacyCharacters stringByAppendingPathComponent:name];
            BOOL isDirectory = NO;
            if (![fm fileExistsAtPath:source isDirectory:&isDirectory] || isDirectory) {
                continue;
            }
            NSString *destination = [newCharacters stringByAppendingPathComponent:[name lastPathComponent]];
            NSDictionary *sourceAttributes = [fm attributesOfItemAtPath:source error:nil];
            NSDictionary *destinationAttributes = [fm attributesOfItemAtPath:destination error:nil];
            if (destinationAttributes != nil &&
                [destinationAttributes[NSFileSize] isEqualToNumber:sourceAttributes[NSFileSize]]) {
                COFixOwnershipAndMode(destination, 0644);
                continue; // Already copied by an earlier attempt.
            }
            NSString *temporary = [destination stringByAppendingFormat:@".migrating-%@",
                                   [[NSUUID UUID] UUIDString]];
            if (![fm copyItemAtPath:source toPath:temporary error:nil]) {
                [fm removeItemAtPath:temporary error:nil];
                return; // Settings not written yet; retry on next launch.
            }
            COFixOwnershipAndMode(temporary, 0644);
            if (rename([temporary fileSystemRepresentation],
                       [destination fileSystemRepresentation]) != 0) {
                [fm removeItemAtPath:temporary error:nil];
                return;
            }
            COFixOwnershipAndMode(destination, 0644);
        }
    }
    NSMutableDictionary *migrated = [legacySettings mutableCopy];
    migrated[COSettingsKeyVisible] = @NO;
    if ([migrated writeToFile:newSettingsPath atomically:YES]) {
        COFixOwnershipAndMode(newSettingsPath, 0644);
    }
}
#endif

NSString *COSharedDirectoryPath(void)
{
#if TARGET_OS_SIMULATOR
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [library stringByAppendingPathComponent:@"CharaOverlay2"];
#else
    NSString *path = @"/var/mobile/Library/CharaOverlay2";
#endif
    COEnsureDirectory(path);
#if !TARGET_OS_SIMULATOR
    static dispatch_once_t migrationOnce;
    dispatch_once(&migrationOnce, ^{
        COMigrateLegacyDataIfNeeded();
    });
#endif
    return path;
}

NSString *COCharactersDirectoryPath(void)
{
    NSString *path = [COSharedDirectoryPath() stringByAppendingPathComponent:@"characters"];
    COEnsureDirectory(path);
    return path;
}

NSString *COSettingsFilePath(void)
{
    return [COSharedDirectoryPath() stringByAppendingPathComponent:@"settings.plist"];
}

static NSDictionary *CODefaultSettings(void)
{
    return @{
        COSettingsKeyCharacters: @[],
        COSettingsKeySelectedCharacterID: @"",
        COSettingsKeyVisible: @YES,
        COSettingsKeyTouchThrough: @NO,
        COSettingsKeySizePoints: @180,
        COSettingsKeyOpacity: @1.0,
        COSettingsKeyCenterXRatio: @0.5,
        COSettingsKeyCenterYRatio: @0.65,
    };
}

NSMutableDictionary *COLoadSettings(void)
{
    NSMutableDictionary *settings = [CODefaultSettings() mutableCopy];
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:COSettingsFilePath()];
    if ([stored isKindOfClass:[NSDictionary class]]) {
        [settings addEntriesFromDictionary:stored];
    }
    if (![settings[COSettingsKeyCharacters] isKindOfClass:[NSArray class]]) {
        settings[COSettingsKeyCharacters] = @[];
    }
    // Normalize characters to mutable dictionaries with per-character
    // display fields (v1.2.0 multi-character + GIF). Legacy entries
    // inherit the old global size/opacity/position; only the selected
    // character starts visible so an upgrade looks like before.
    NSString *selectedID = settings[COSettingsKeySelectedCharacterID];
    NSMutableArray *normalized = [NSMutableArray array];
    BOOL anyVisibleField = NO;
    for (id entry in settings[COSettingsKeyCharacters]) {
        if ([entry isKindOfClass:[NSDictionary class]] && entry[@"visible"] != nil) {
            anyVisibleField = YES;
            break;
        }
    }
    for (id entry in settings[COSettingsKeyCharacters]) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSMutableDictionary *character = [entry mutableCopy];
        if (character[@"kind"] == nil) {
            character[@"kind"] = COCharacterKind(character);
        }
        if (character[@"visible"] == nil) {
            BOOL isSelected = [character[@"id"] isEqualToString:selectedID] ||
                (!anyVisibleField && selectedID.length == 0 && normalized.count == 0);
            character[@"visible"] = @(isSelected);
        }
        if (character[@"centerXRatio"] == nil) {
            character[@"centerXRatio"] = settings[COSettingsKeyCenterXRatio] ?: @0.5;
        }
        if (character[@"centerYRatio"] == nil) {
            character[@"centerYRatio"] = settings[COSettingsKeyCenterYRatio] ?: @0.65;
        }
        if (character[@"sizePoints"] == nil) {
            character[@"sizePoints"] = settings[COSettingsKeySizePoints] ?: @180;
        }
        if (character[@"opacity"] == nil) {
            character[@"opacity"] = settings[COSettingsKeyOpacity] ?: @1.0;
        }
        // v1.3.0 per-character GIF playback settings.
        double gifSpeed = [character[@"gifSpeed"] doubleValue];
        if (character[@"gifSpeed"] == nil || gifSpeed <= 0) {
            gifSpeed = 1.0;
        }
        character[@"gifSpeed"] = @(MAX(0.25, MIN(3.0, gifSpeed)));
        double gifLoopWait = [character[@"gifLoopWait"] doubleValue];
        character[@"gifLoopWait"] = @(MAX(0.0, MIN(10.0, gifLoopWait)));
        // v1.3.3: optional display FPS limit; existing records retain 20 fps.
        // 0 is an explicitly chosen still-image mode. Missing is not zero.
        id fpsSetting = character[@"gifFPS"];
        NSInteger fps = 20;
        if ([fpsSetting isKindOfClass:[NSNumber class]]) {
            NSInteger requested = [fpsSetting integerValue];
            if (requested == 0 || requested == 15 || requested == 20 || requested == 30) {
                fps = requested;
            }
        }
        character[@"gifFPS"] = @(fps);
        // v1.3.1: hold frame 0 (instead of the last frame) during loop wait.
        if (character[@"gifLoopWaitFirstFrame"] == nil) {
            character[@"gifLoopWaitFirstFrame"] = @NO;
        }
        [normalized addObject:character];
    }
    settings[COSettingsKeyCharacters] = normalized;
    return settings;
}

BOOL COSaveSettings(NSDictionary *settings, const char *notifyName)
{
    NSString *path = COSettingsFilePath();
    BOOL ok = [settings writeToFile:path atomically:YES];
    if (ok) {
        COFixOwnershipAndMode(path, 0644);
        if (notifyName != NULL) {
            notify_post(notifyName);
        }
    }
    return ok;
}

NSString *COImagePathForCharacter(NSDictionary *character)
{
    NSString *file = character[@"file"];
    if (![file isKindOfClass:[NSString class]] || file.length == 0) {
        return nil;
    }
    // Only ever a plain file name inside the characters directory.
    return [COCharactersDirectoryPath() stringByAppendingPathComponent:[file lastPathComponent]];
}

UIImage *CODownscaledImage(UIImage *image, CGFloat maxDimension)
{
    CGSize size = image.size;
    CGFloat longest = MAX(size.width, size.height) * image.scale;
    if (longest <= maxDimension || longest <= 0) {
        return image;
    }
    CGFloat ratio = maxDimension / longest;
    CGSize newSize = CGSizeMake(MAX(1, floor(size.width * image.scale * ratio)),
                                MAX(1, floor(size.height * image.scale * ratio)));
    UIGraphicsImageRendererFormat *format = [[UIGraphicsImageRendererFormat alloc] init];
    format.scale = 1.0;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:newSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, newSize.width, newSize.height)];
    }];
}

UIImage *COLoadImageAtPath(NSString *path, CGFloat maxDimension)
{
    if (path.length == 0) {
        return nil;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (source == NULL) {
        return nil;
    }
    NSDictionary *options = @{
        (NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maxDimension),
        (NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
    };
    CGImageRef cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (cgImage == NULL) {
        return nil;
    }
    UIImage *image = [UIImage imageWithCGImage:cgImage];
    CGImageRelease(cgImage);
    return image;
}

BOOL CODataIsGIF(NSData *data)
{
    if (data.length < 6) {
        return NO;
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    return memcmp(bytes, "GIF87a", 6) == 0 || memcmp(bytes, "GIF89a", 6) == 0;
}

NSString *COCharacterKind(NSDictionary *character)
{
    NSString *kind = character[@"kind"];
    if ([kind isEqualToString:@"gif"] || [kind isEqualToString:@"png"]) {
        return kind;
    }
    NSString *file = character[@"file"];
    if ([file isKindOfClass:[NSString class]] &&
        [[file pathExtension] caseInsensitiveCompare:@"gif"] == NSOrderedSame) {
        return @"gif";
    }
    return @"png";
}
