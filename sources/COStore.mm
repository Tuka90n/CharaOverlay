//
//  COStore.mm
//  CharaOverlay
//
//  New code for CharaOverlay; not part of TrollSpeed.
//

#import <notify.h>
#import <sys/stat.h>
#import <unistd.h>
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
NSString * const COSettingsKeyTranslateEnabled = @"translateEnabled";
NSString * const COSettingsKeyTranslateSourceLang = @"translateSourceLang";
NSString * const COSettingsKeyTranslateButtonXRatio = @"translateButtonXRatio";
NSString * const COSettingsKeyTranslateButtonYRatio = @"translateButtonYRatio";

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
    NSString *path = [library stringByAppendingPathComponent:@"CharaOverlay"];
#else
    NSString *path = @"/var/mobile/Library/CharaOverlay";
#endif
    COEnsureDirectory(path);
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
        COSettingsKeyTranslateEnabled: @NO,
        COSettingsKeyTranslateSourceLang: @"en",
        COSettingsKeyTranslateButtonXRatio: @0.88,
        COSettingsKeyTranslateButtonYRatio: @0.82,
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
