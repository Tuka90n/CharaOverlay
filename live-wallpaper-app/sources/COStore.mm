//
//  COStore.mm
//  LiveWallpaperLoop
//
//  New code for LiveWallpaperLoop; not part of TrollSpeed.
//

#import <notify.h>
#import <sys/stat.h>
#import <unistd.h>

#import "COStore.h"

NSString * const COSettingsKeyLoopEnabled = @"loopEnabled";
NSString * const COSettingsKeyLoopInterval = @"loopInterval";
NSString * const COSettingsKeyLastBackupPath = @"lastBackupPath";
NSString * const COSettingsKeyLastPatchReport = @"lastPatchReport";
NSString * const COSettingsKeyDaemonHeartbeatAt = @"daemonHeartbeatAt";
NSString * const COSettingsKeyDaemonPid = @"daemonPid";
NSString * const COSettingsKeyLastKillAt = @"lastKillAt";

const NSTimeInterval COLoopIntervalMin = 4.6;
const NSTimeInterval COLoopIntervalMax = 6.0;
const NSTimeInterval COLoopIntervalDefault = 5.3;

NSTimeInterval COEffectiveLoopInterval(NSDictionary *settings)
{
    id value = settings[COSettingsKeyLoopInterval];
    if (![value isKindOfClass:[NSNumber class]]) return COLoopIntervalDefault;
    NSTimeInterval interval = [value doubleValue];
    if (!(interval > 0)) return COLoopIntervalDefault;
    return MIN(COLoopIntervalMax, MAX(COLoopIntervalMin, interval));
}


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
    NSString *path = [library stringByAppendingPathComponent:@"LiveWallpaperLoop"];
#else
    NSString *path = @"/var/mobile/Library/LiveWallpaperLoop";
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
        COSettingsKeyLoopEnabled: @NO,
        COSettingsKeyLoopInterval: @(COLoopIntervalDefault),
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
