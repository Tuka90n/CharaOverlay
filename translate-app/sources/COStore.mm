//
//  COStore.mm
//  ScreenTranslate
//
//  New code for ScreenTranslate; not part of TrollSpeed.
//

#import <notify.h>
#import <sys/stat.h>
#import <unistd.h>

#import "COStore.h"

NSString * const COSettingsKeyTranslateEnabled = @"translateEnabled";
NSString * const COSettingsKeyTranslateSourceLang = @"translateSourceLang";
NSString * const COSettingsKeyTranslateButtonXRatio = @"translateButtonXRatio";
NSString * const COSettingsKeyTranslateButtonYRatio = @"translateButtonYRatio";
NSString * const COSettingsKeyTranslateButtonSize = @"translateButtonSize";

static void COFixOwnershipAndMode(NSString *path, mode_t mode)
{
    chmod([path fileSystemRepresentation], mode);
    if (getuid() == 0) {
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
    NSString *path = [library stringByAppendingPathComponent:@"ScreenTranslate"];
#else
    NSString *path = @"/var/mobile/Library/ScreenTranslate";
#endif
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
        COSettingsKeyTranslateEnabled: @YES,
        COSettingsKeyTranslateSourceLang: @"en",
        COSettingsKeyTranslateButtonXRatio: @0.88,
        COSettingsKeyTranslateButtonYRatio: @0.82,
        COSettingsKeyTranslateButtonSize: @56,
    };
}

NSMutableDictionary *COLoadSettings(void)
{
    NSMutableDictionary *settings = [CODefaultSettings() mutableCopy];
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfFile:COSettingsFilePath()];
    if ([stored isKindOfClass:[NSDictionary class]]) {
        [settings addEntriesFromDictionary:stored];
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
