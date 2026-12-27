//
//  COStore.mm
//  MangaRef
//
//  New code for MangaRef; not part of TrollSpeed.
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
NSString * const COSettingsKeyGridEnabled = @"gridEnabled";
NSString * const COSettingsKeyGridType = @"gridType";
NSString * const COSettingsKeyGridOpacity = @"gridOpacity";
NSString * const COSettingsKeyPaletteColors = @"paletteColors";
NSString * const COSettingsKeyPaletteVisible = @"paletteVisible";
NSString * const COSettingsKeyPaletteXRatio = @"paletteXRatio";
NSString * const COSettingsKeyPaletteYRatio = @"paletteYRatio";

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



NSString *COSharedDirectoryPath(void)
{
#if TARGET_OS_SIMULATOR
    NSString *library = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [library stringByAppendingPathComponent:@"MangaRefOverlay"];
#else
    NSString *path = @"/var/mobile/Library/MangaRefOverlay";
#endif
    COEnsureDirectory(path);
    return path;
}

NSString *COCharactersDirectoryPath(void)
{
    NSString *path = [COSharedDirectoryPath() stringByAppendingPathComponent:@"references"];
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
        COSettingsKeyGridEnabled: @NO,
        COSettingsKeyGridType: @0,
        COSettingsKeyGridOpacity: @0.5,
        COSettingsKeyPaletteColors: @[@"#000000", @"#FFFFFF", @"#FF6B9D", @"#4A90D9", @"#F5C542", @"#7BC47F"],
        COSettingsKeyPaletteVisible: @NO,
        COSettingsKeyPaletteXRatio: @0.92,
        COSettingsKeyPaletteYRatio: @0.5,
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
        character[@"kind"] = @"png";
        if (character[@"flipH"] == nil) character[@"flipH"] = @NO;
        if (character[@"locked"] == nil) character[@"locked"] = @NO;
        double rotation = [character[@"rotation"] doubleValue];
        character[@"rotation"] = @(MAX(-180.0, MIN(180.0, rotation)));
        [normalized addObject:character];
    }
    settings[COSettingsKeyCharacters] = normalized;
    // Normalize the MangaRef-only keys too: a stored value of the wrong
    // type (or an out-of-range grid type) must not crash table reloads.
    NSMutableArray *colors = [NSMutableArray array];
    if ([settings[COSettingsKeyPaletteColors] isKindOfClass:[NSArray class]]) {
        for (id color in settings[COSettingsKeyPaletteColors]) {
            if ([color isKindOfClass:[NSString class]] && [(NSString *)color length] == 7) {
                [colors addObject:color];
            }
            if (colors.count >= 12) break;
        }
    }
    settings[COSettingsKeyPaletteColors] = colors;
    NSInteger gridType = [settings[COSettingsKeyGridType] respondsToSelector:@selector(integerValue)]
        ? [settings[COSettingsKeyGridType] integerValue] : 0;
    settings[COSettingsKeyGridType] = @(MAX(0, MIN(2, gridType)));
    if (![settings[COSettingsKeySelectedCharacterID] isKindOfClass:[NSString class]]) {
        settings[COSettingsKeySelectedCharacterID] = @"";
    }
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
