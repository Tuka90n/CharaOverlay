//
//  LWPoster.mm
//  LiveWallpaperLoop
//
//  Clean-room implementation; see LWPoster.h.
//

#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <UIKit/UIKit.h>
#import <notify.h>
#import <objc/runtime.h>
#import <signal.h>
#import <errno.h>
#import <string.h>

#import "LWPoster.h"
#import "COStore.h"
#import "LSApplicationProxy.h"
#import "LSApplicationWorkspace.h"
#import "libproc.h"

#ifndef PROC_ALL_PIDS
#define PROC_ALL_PIDS 1
#endif

static NSString * const LWSettlingVideoName = @"portrait-layer_settling-video.MOV";
static NSString * const LWPortraitStillName = @"portrait-layer_background.HEIC";
static NSString * const LWLandscapeStillName = @"landscape-layer_background.HEIC";
static NSString * const LWContentsJSONName = @"Contents.json";

@implementation LWConfiguration
@end

@interface LWPoster ()
+ (NSString *)backupsDirectory;
+ (BOOL)copyFileAtPath:(NSString *)src toPath:(NSString *)dst error:(NSError **)error;
+ (void)removeSnapshotAssetsForConfig:(LWConfiguration *)config log:(NSMutableString *)log;
@end

@implementation LWPoster

#pragma mark - Container / scan

+ (NSString *)posterBoardContainerPathWithDiagnostics:(NSMutableString *)diag
{
    LSApplicationProxy *proxy = [objc_getClass("LSApplicationProxy")
        applicationProxyForIdentifier:@"com.apple.PosterBoard"];
    if (proxy == nil) {
        [diag appendString:@"PosterBoardのプロキシ取得に失敗\n"];
        return nil;
    }
    NSURL *container = [proxy dataContainerURL];
    if (container == nil) {
        [diag appendString:@"PosterBoardのdataContainerURLがnil\n"];
        return nil;
    }
    [diag appendFormat:@"コンテナ: %@\n", container.path];
    return container.path;
}

+ (NSArray<LWConfiguration *> *)scanConfigurationsWithDiagnostics:(NSString **)diagnostics
{
    NSMutableString *diag = [NSMutableString string];
    NSMutableArray<LWConfiguration *> *results = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *container = [self posterBoardContainerPathWithDiagnostics:diag];
    if (container == nil) {
        if (diagnostics) *diagnostics = diag;
        return results;
    }

    NSString *store = [container stringByAppendingPathComponent:
        @"Library/Application Support/PRBPosterExtensionDataStore"];
    NSError *error = nil;
    NSArray<NSString *> *versions = [fm contentsOfDirectoryAtPath:store error:&error];
    if (versions == nil) {
        [diag appendFormat:@"データストア読込失敗: %@ (%@)\n", store, error.localizedDescription];
        if (diagnostics) *diagnostics = diag;
        return results;
    }
    [diag appendFormat:@"ストアのバージョン: %@\n", [versions componentsJoinedByString:@", "]];

    for (NSString *version in versions) {
        NSString *configs = [[store stringByAppendingPathComponent:version]
            stringByAppendingPathComponent:
            @"Extensions/com.apple.PhotosUIPrivate.PhotosPosterProvider/configurations"];
        NSArray<NSString *> *configIDs = [fm contentsOfDirectoryAtPath:configs error:&error];
        if (configIDs == nil) {
            [diag appendFormat:@"%@: configurationsなし (%@)\n", version, error.localizedDescription];
            continue;
        }
        for (NSString *configID in configIDs) {
            NSString *versionsDir = [[configs stringByAppendingPathComponent:configID]
                stringByAppendingPathComponent:@"versions"];
            for (NSString *v in [fm contentsOfDirectoryAtPath:versionsDir error:nil]) {
                NSString *contentsDir = [[[versionsDir stringByAppendingPathComponent:v]
                    stringByAppendingPathComponent:@"contents"] copy];
                for (NSString *cid in [fm contentsOfDirectoryAtPath:contentsDir error:nil]) {
                    NSString *layerStack = [[contentsDir stringByAppendingPathComponent:cid]
                        stringByAppendingPathComponent:@"output.layerStack"];
                    BOOL isDir = NO;
                    if (![fm fileExistsAtPath:layerStack isDirectory:&isDir] || !isDir) continue;
                    LWConfiguration *config = [[LWConfiguration alloc] init];
                    config.layerStackPath = layerStack;
                    config.configurationID = configID;
                    NSString *video = [layerStack stringByAppendingPathComponent:LWSettlingVideoName];
                    config.hasSettlingVideo = [fm fileExistsAtPath:video];
                    config.stillImagePath = [layerStack
                        stringByAppendingPathComponent:LWPortraitStillName];
                    NSDictionary *attrs = [fm attributesOfItemAtPath:
                        (config.hasSettlingVideo ? video : layerStack) error:nil];
                    config.modificationDate = attrs[NSFileModificationDate];
                    [results addObject:config];
                }
            }
        }
    }
    [results sortUsingComparator:^NSComparisonResult(LWConfiguration *a, LWConfiguration *b) {
        return [b.modificationDate ?: [NSDate distantPast]
                compare:a.modificationDate ?: [NSDate distantPast]];
    }];
    [diag appendFormat:@"Live Photo壁紙: %lu件", (unsigned long)results.count];
    if (diagnostics) *diagnostics = diag;
    return results;
}

#pragma mark - Backup / restore

+ (NSString *)backupsDirectory
{
    NSString *dir = [COSharedDirectoryPath() stringByAppendingPathComponent:@"backups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

+ (BOOL)copyFileAtPath:(NSString *)src toPath:(NSString *)dst error:(NSError **)error
{
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:src]) return YES; // nothing to copy
    [fm removeItemAtPath:dst error:nil];
    return [fm copyItemAtPath:src toPath:dst error:error];
}

+ (NSString *)backupConfiguration:(LWConfiguration *)config error:(NSError **)error
{
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"%@_%@",
                      [fmt stringFromDate:[NSDate date]],
                      [config.configurationID substringToIndex:MIN((NSUInteger)8, config.configurationID.length)]];
    NSString *dir = [[self backupsDirectory] stringByAppendingPathComponent:name];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    for (NSString *file in @[LWSettlingVideoName, LWPortraitStillName,
                             LWLandscapeStillName, LWContentsJSONName]) {
        if (![self copyFileAtPath:[config.layerStackPath stringByAppendingPathComponent:file]
                           toPath:[dir stringByAppendingPathComponent:file] error:error]) {
            return nil;
        }
    }
    NSDictionary *meta = @{@"layerStackPath": config.layerStackPath,
                           @"configurationID": config.configurationID,
                           @"date": [NSDate date]};
    [meta writeToFile:[dir stringByAppendingPathComponent:@"meta.plist"] atomically:YES];
    return dir;
}

+ (void)restoreBackupAtPath:(NSString *)backupPath
                 completion:(void (^)(BOOL, NSString *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
            [backupPath stringByAppendingPathComponent:@"meta.plist"]];
        NSString *layerStack = meta[@"layerStackPath"];
        BOOL ok = NO;
        NSString *message = nil;
        if (![layerStack isKindOfClass:[NSString class]] ||
            ![[NSFileManager defaultManager] fileExistsAtPath:layerStack]) {
            message = [NSString stringWithFormat:@"復元先が見つかりません: %@", layerStack ?: @"(不明)"];
        } else {
            NSError *error = nil;
            ok = YES;
            for (NSString *file in @[LWSettlingVideoName, LWPortraitStillName,
                                     LWLandscapeStillName, LWContentsJSONName]) {
                if (![self copyFileAtPath:[backupPath stringByAppendingPathComponent:file]
                                   toPath:[layerStack stringByAppendingPathComponent:file]
                                    error:&error]) {
                    ok = NO;
                    message = [NSString stringWithFormat:@"%@ の復元失敗: %@", file, error.localizedDescription];
                    break;
                }
            }
            if (ok) message = @"バックアップを復元しました";
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok, message); });
    });
}


/// Synchronous single-backup restore used by repair. Returns log line.
+ (BOOL)restoreBackupSyncAtPath:(NSString *)backupPath log:(NSMutableString *)log
{
    NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
        [backupPath stringByAppendingPathComponent:@"meta.plist"]];
    NSString *layerStack = meta[@"layerStackPath"];
    NSString *configID = meta[@"configurationID"];
    NSString *shortID = [configID isKindOfClass:[NSString class]] && configID.length > 8 ?
        [configID substringToIndex:8] : (configID ?: @"不明");
    if (![layerStack isKindOfClass:[NSString class]] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:layerStack]) {
        [log appendFormat:@"壁紙 %@: 復元先が見つからないためスキップ（%@）\n",
         shortID, layerStack ?: @"(不明)"];
        return NO;
    }
    for (NSString *file in @[LWSettlingVideoName, LWPortraitStillName,
                             LWLandscapeStillName, LWContentsJSONName]) {
        NSString *src = [backupPath stringByAppendingPathComponent:file];
        if (![[NSFileManager defaultManager] fileExistsAtPath:src]) continue;
        NSError *error = nil;
        if (![self copyFileAtPath:src
                           toPath:[layerStack stringByAppendingPathComponent:file]
                            error:&error]) {
            [log appendFormat:@"壁紙 %@: %@ の復元失敗: %@\n",
             shortID, file, error.localizedDescription];
            return NO;
        }
    }
    [log appendFormat:@"壁紙 %@: バックアップ %@ から復元\n",
     shortID, backupPath.lastPathComponent];
    return YES;
}

+ (void)repairAllConfigurationsWithCompletion:(void (^)(BOOL, NSString *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableString *log = [NSMutableString string];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *backupsDir = [self backupsDirectory];
        NSArray<NSString *> *names =
            [[fm contentsOfDirectoryAtPath:backupsDir error:nil]
             sortedArrayUsingSelector:@selector(compare:)];
        // Earliest backup per configuration = original before the
        // first patch. Later backups may already contain replaced
        // media, so they must not win during repair.
        NSMutableDictionary<NSString *, NSString *> *earliest =
            [NSMutableDictionary dictionary];
        NSInteger backupCount = 0;
        for (NSString *name in names) {
            NSString *dir = [backupsDir stringByAppendingPathComponent:name];
            NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
                [dir stringByAppendingPathComponent:@"meta.plist"]];
            NSString *layerStack = meta[@"layerStackPath"];
            if (![layerStack isKindOfClass:[NSString class]]) continue;
            backupCount++;
            if (earliest[layerStack] == nil) earliest[layerStack] = dir;
        }
        [log appendFormat:@"バックアップ: %ld件（%lu壁紙分、最古のものを復元）\n",
         (long)backupCount, (unsigned long)earliest.count];
        BOOL ok = YES;
        if (earliest.count == 0) {
            [log appendString:@"復元できるバックアップがありません。スナップショット削除のみ行います\n"];
        }
        for (NSString *dir in earliest.allValues) {
            if (![self restoreBackupSyncAtPath:dir log:log]) ok = NO;
        }
        // Delete snapshot/preview assets in every configuration so
        // PosterBoard regenerates them from the restored media;
        // stale snapshots are a suspect when the Settings Live
        // Photo list fails to load.
        NSString *diag = nil;
        NSArray<LWConfiguration *> *configs =
            [self scanConfigurationsWithDiagnostics:&diag];
        [log appendFormat:@"壁紙構成: %lu件のスナップショットを掃除\n",
         (unsigned long)configs.count];
        for (LWConfiguration *config in configs) {
            NSString *shortID = config.configurationID.length > 8 ?
                [config.configurationID substringToIndex:8] : config.configurationID;
            [log appendFormat:@"壁紙 %@: ", shortID];
            [self removeSnapshotAssetsForConfig:config log:log];
        }
        if (configs.count == 0) {
            ok = NO;
            [log appendFormat:@"壁紙構成が見つかりません。診断: %@\n", diag ?: @""];
        }
        NSString *message = [log copy];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok, message); });
    });
}

#pragma mark - Still image generation

+ (CGSize)pixelSizeOfImageAtPath:(NSString *)path fallback:(CGSize)fallback
{
    CGImageSourceRef src = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (src == NULL) return fallback;
    NSDictionary *props = (__bridge_transfer NSDictionary *)
        CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    CFRelease(src);
    NSNumber *w = props[(NSString *)kCGImagePropertyPixelWidth];
    NSNumber *h = props[(NSString *)kCGImagePropertyPixelHeight];
    if (w && h && w.doubleValue > 0 && h.doubleValue > 0) {
        return CGSizeMake(w.doubleValue, h.doubleValue);
    }
    return fallback;
}

/// Center-crops image to target aspect and writes HEIC (JPEG fallback)
/// to path, keeping the original file name.
+ (BOOL)writeStillFromImage:(CGImageRef)image
                     toPath:(NSString *)path
                 targetSize:(CGSize)targetSize
                      error:(NSError **)error
{
    CGFloat srcW = CGImageGetWidth(image), srcH = CGImageGetHeight(image);
    CGFloat targetAspect = targetSize.width / targetSize.height;
    CGRect crop = CGRectMake(0, 0, srcW, srcH);
    if (srcW / srcH > targetAspect) {
        crop.size.width = srcH * targetAspect;
        crop.origin.x = (srcW - crop.size.width) / 2;
    } else {
        crop.size.height = srcW / targetAspect;
        crop.origin.y = (srcH - crop.size.height) / 2;
    }
    CGImageRef cropped = CGImageCreateWithImageInRect(image, crop);
    if (cropped == NULL) cropped = CGImageRetain(image);

    // Render at target size (bounded to avoid huge stills).
    CGFloat scale = MIN(1.0, 1600.0 / MAX(targetSize.width, targetSize.height));
    CGSize outSize = CGSizeMake(MAX(2, targetSize.width * scale),
                                MAX(2, targetSize.height * scale));
    UIGraphicsBeginImageContextWithOptions(outSize, YES, 1.0);
    [[UIImage imageWithCGImage:cropped] drawInRect:CGRectMake(0, 0, outSize.width, outSize.height)];
    UIImage *rendered = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CGImageRelease(cropped);

    NSData *data = nil;
    if (rendered.CGImage != NULL) {
        NSMutableData *heic = [NSMutableData data];
        CGImageDestinationRef dest = CGImageDestinationCreateWithData(
            (__bridge CFMutableDataRef)heic, (__bridge CFStringRef)UTTypeHEIC.identifier, 1, NULL);
        if (dest != NULL) {
            CGImageDestinationAddImage(dest, rendered.CGImage, NULL);
            if (CGImageDestinationFinalize(dest)) data = heic;
            CFRelease(dest);
        }
    }
    if (data == nil) data = UIImageJPEGRepresentation(rendered, 0.9); // name stays .HEIC; risk noted in README
    if (data == nil) {
        if (error) *error = [NSError errorWithDomain:@"LWPoster" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"静止画の生成に失敗"}];
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}


/// Extract a still frame, trying several timestamps with infinite
/// tolerance. Exact-time extraction at kCMTimeZero fails on some
/// assets ("操作を完了できませんでした") even though the video itself
/// exports fine, so fall through 0 / 0.1 / 0.5 / mid-clip.
/// Returns NULL and appends per-attempt errors to log on failure.
+ (CGImageRef)extractFrameFromAsset:(AVAsset *)asset
                              label:(NSString *)label
                           duration:(double)duration
                                log:(NSMutableString *)log
{
    AVAssetImageGenerator *gen =
        [[AVAssetImageGenerator alloc] initWithAsset:asset];
    gen.appliesPreferredTrackTransform = YES;
    gen.requestedTimeToleranceBefore = kCMTimePositiveInfinity;
    gen.requestedTimeToleranceAfter = kCMTimePositiveInfinity;
    double times[] = {0.0, 0.1, 0.5, duration / 2.0};
    for (int i = 0; i < 4; i++) {
        double t = times[i];
        if (t > 0 && duration > 0 && t >= duration) continue;
        NSError *err = nil;
        CMTime actual = kCMTimeInvalid;
        CGImageRef frame = [gen copyCGImageAtTime:CMTimeMakeWithSeconds(t, 600)
                                       actualTime:&actual error:&err];
        if (frame != NULL) {
            [log appendFormat:@"静止画フレーム取得: %@ %.2f秒地点（実際 %.2f秒）で成功\n",
             label, t, CMTimeGetSeconds(actual)];
            return frame;
        }
        [log appendFormat:@"静止画フレーム取得失敗: %@ %.2f秒地点: %@\n",
         label, t, err.localizedDescription ?: @"不明なエラー"];
    }
    return NULL;
}

/// Fallback when AVAssetImageGenerator refuses every timestamp:
/// play the asset briefly through AVPlayerItemVideoOutput and grab
/// a pixel buffer. Runs synchronously on the caller's (background)
/// queue with a bounded wait. Returns NULL on failure.
+ (CGImageRef)captureFrameViaPlayerFromAsset:(AVAsset *)asset
                                      label:(NSString *)label
                                        log:(NSMutableString *)log
{
    AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
    NSDictionary *attrs = @{(NSString *)kCVPixelBufferPixelFormatTypeKey:
                            @(kCVPixelFormatType_32BGRA)};
    AVPlayerItemVideoOutput *output =
        [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
    [item addOutput:output];
    AVPlayer *player = [AVPlayer playerWithPlayerItem:item];
    player.muted = YES;
    [player seekToTime:CMTimeMakeWithSeconds(0.1, 600)
       toleranceBefore:kCMTimePositiveInfinity
        toleranceAfter:kCMTimePositiveInfinity];
    [player play];
    CGImageRef result = NULL;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while ([deadline timeIntervalSinceNow] > 0 && result == NULL) {
        CMTime now = [output itemTimeForHostTime:CACurrentMediaTime()];
        if ([output hasNewPixelBufferForItemTime:now]) {
            CVPixelBufferRef pb = [output copyPixelBufferForItemTime:now
                                                     itemTimeForDisplay:NULL];
            if (pb != NULL) {
                CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                size_t w = CVPixelBufferGetWidth(pb);
                size_t h = CVPixelBufferGetHeight(pb);
                size_t bpr = CVPixelBufferGetBytesPerRow(pb);
                void *baseAddr = CVPixelBufferGetBaseAddress(pb);
                CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                CGContextRef ctx = CGBitmapContextCreate(
                    baseAddr, w, h, 8, bpr, cs,
                    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
                if (ctx != NULL) {
                    result = CGBitmapContextCreateImage(ctx);
                    CGContextRelease(ctx);
                }
                CGColorSpaceRelease(cs);
                CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                CVPixelBufferRelease(pb);
            }
        }
        if (result == NULL) [NSThread sleepForTimeInterval:0.05];
    }
    [player pause];
    if (result != NULL) {
        [log appendFormat:@"静止画フレーム取得: %@ AVPlayer経由で成功\n", label];
    } else {
        [log appendFormat:@"静止画フレーム取得失敗: %@ AVPlayer経由でも取得できませんでした\n", label];
    }
    return result;
}

/// Solid near-black (#010001, matching the wallpaper background)
/// still at the given size. Last resort so the ORIGINAL still is
/// never left in place to flash at the loop seam.
+ (CGImageRef)solidNearBlackImageWithSize:(CGSize)size
{
    UIGraphicsBeginImageContextWithOptions(size, YES, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetRGBFillColor(ctx, 1.0/255.0, 0, 1.0/255.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, size.width, size.height));
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img.CGImage ? CGImageRetain(img.CGImage) : NULL;
}

#pragma mark - Patch helpers (v1.0.1: still-flash countermeasures)

+ (unsigned long long)fileSizeAtPath:(NSString *)path
{
    NSDictionary *attrs = [[NSFileManager defaultManager]
        attributesOfItemAtPath:path error:nil];
    return [attrs[NSFileSize] unsignedLongLongValue];
}

/// FNV-1a 64-bit content hash (short hex). Size alone cannot prove
/// replacement: re-applying the same export / same solid still
/// yields identical sizes (seen on device: 21187 -> 21187).
+ (NSString *)contentHashAtPath:(NSString *)path
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) return @"(読込不可)";
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    unsigned long long hash = 1469598103934665603ULL;
    for (NSUInteger i = 0; i < data.length; i++) {
        hash ^= bytes[i];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%08llx", hash & 0xffffffffULL];
}

/// .../configurations/<UUID> for a configuration, derived from the
/// layerStack path (.../<UUID>/versions/<n>/contents/<id>/output.layerStack).
/// Falls back to the contents directory if the shape is unexpected.
+ (NSString *)configurationDirectoryForConfig:(LWConfiguration *)config
{
    NSString *path = config.layerStackPath;
    for (int i = 0; i < 5; i++) path = [path stringByDeletingLastPathComponent];
    BOOL isDir = NO;
    if (path.length > 0 &&
        [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] && isDir &&
        [path.lastPathComponent isEqualToString:config.configurationID]) {
        return path;
    }
    return [config.layerStackPath stringByDeletingLastPathComponent];
}

/// Recursively removes snapshot/preview/thumbnail/segmentation-proxy
/// assets under the configuration directory so PosterBoard has to
/// regenerate them from the replaced media instead of flashing the
/// original wallpaper during a provider restart. Our four media
/// files are never touched. Duplicate still/video files outside the
/// layerStack are only reported (they are a flash suspect, but
/// deleting unknown media would be destructive).
+ (void)removeSnapshotAssetsForConfig:(LWConfiguration *)config
                                  log:(NSMutableString *)log
{
    NSString *configDir = [self configurationDirectoryForConfig:config];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSMutableArray<NSString *> *duplicates = [NSMutableArray array];
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:configDir];
    for (NSString *rel in en) {
        NSString *name = rel.lastPathComponent;
        NSString *lower = name.lowercaseString;
        NSString *full = [configDir stringByAppendingPathComponent:rel];
        BOOL isOurMedia = [name isEqualToString:LWSettlingVideoName] ||
                          [name isEqualToString:LWPortraitStillName] ||
                          [name isEqualToString:LWLandscapeStillName] ||
                          [name isEqualToString:LWContentsJSONName];
        if (isOurMedia) {
            if (![full.stringByDeletingLastPathComponent isEqualToString:config.layerStackPath]) {
                [duplicates addObject:rel];
            }
            continue;
        }
        if ([name isEqualToString:@"Adjusted.HEIC"] ||
            [name isEqualToString:@"proxy.heic"] ||
            [lower containsString:@"snapshot"] ||
            [lower containsString:@"preview"] ||
            [lower containsString:@"thumbnail"] ||
            [lower containsString:@"thumb"]) {
            [candidates addObject:rel];
        }
    }
    // Deepest first so nested snapshot directories go cleanly.
    [candidates sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [@(b.length) compare:@(a.length)];
    }];
    NSInteger removed = 0;
    NSMutableArray<NSString *> *removedNames = [NSMutableArray array];
    for (NSString *rel in candidates) {
        if ([fm removeItemAtPath:[configDir stringByAppendingPathComponent:rel]
                           error:nil]) {
            removed++;
            if (removedNames.count < 10) [removedNames addObject:rel];
        }
    }
    [log appendFormat:@"スナップショット/プレビュー削除: %ld件", (long)removed];
    if (removedNames.count > 0) {
        [log appendFormat:@"（%@%@）", [removedNames componentsJoinedByString:@", "],
         removed > (NSInteger)removedNames.count ? @" ほか" : @""];
    }
    [log appendString:@"\n"];
    if (duplicates.count > 0) {
        [log appendFormat:@"注意: layerStack外に同名メディアが%lu件あります（元の壁紙が一瞬映る原因候補）: %@\n",
         (unsigned long)duplicates.count,
         [[duplicates subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)5, duplicates.count))]
          componentsJoinedByString:@", "]];
    }
}

/// Recursive Contents.json walk. Recognizes layer dictionaries by
/// the media file names they reference, pins background stills
/// below the settling video via zPosition, and turns existing
/// parallax/depth values off. Unknown keys are left untouched.
+ (void)walkContentsJSON:(id)node stats:(NSMutableDictionary *)stats
{
    if ([node isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *dict = node;
        BOOL isVideoLayer = NO, isStillLayer = NO;
        for (id value in dict.allValues) {
            if (![value isKindOfClass:[NSString class]]) continue;
            if ([value containsString:LWSettlingVideoName]) isVideoLayer = YES;
            if ([value containsString:LWPortraitStillName] ||
                [value containsString:LWLandscapeStillName]) isStillLayer = YES;
        }
        if (isVideoLayer || isStillLayer) {
            stats[@"recognized"] = @([stats[@"recognized"] integerValue] + 1);
            NSNumber *z = isVideoLayer ? @6 : @5;
            if (![dict[@"zPosition"] isEqual:z]) {
                dict[@"zPosition"] = z;
                stats[@"changes"] = @([stats[@"changes"] integerValue] + 1);
            }
        }
        for (NSString *key in dict.allKeys) {
            NSString *lower = key.lowercaseString;
            id value = dict[key];
            if (([lower containsString:@"parallax"] || [lower containsString:@"depth"]) &&
                [value isKindOfClass:[NSNumber class]] && [value doubleValue] != 0) {
                dict[key] = @0;
                stats[@"changes"] = @([stats[@"changes"] integerValue] + 1);
            } else {
                [self walkContentsJSON:value stats:stats];
            }
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id item in node) [self walkContentsJSON:item stats:stats];
    }
}

/// Minimally rewrites Contents.json when it parses and contains
/// recognizable layer references; otherwise preserves it and says
/// so in the log. The original is already in the backup.
+ (void)rewriteContentsJSONForConfig:(LWConfiguration *)config
                                 log:(NSMutableString *)log
{
    NSString *path = [config.layerStackPath
        stringByAppendingPathComponent:LWContentsJSONName];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data == nil) {
        [log appendString:@"Contents.json: なし（保持）\n"];
        return;
    }
    NSError *error = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data
        options:NSJSONReadingMutableContainers | NSJSONReadingMutableLeaves
          error:&error];
    if (root == nil) {
        [log appendFormat:@"Contents.json: 解析不可のため保持（%@）\n",
         error.localizedDescription];
        return;
    }
    NSMutableDictionary *stats = [@{@"recognized": @0, @"changes": @0} mutableCopy];
    [self walkContentsJSON:root stats:stats];
    if ([stats[@"recognized"] integerValue] == 0) {
        [log appendString:@"Contents.json: 認識できるレイヤー参照がないため保持\n"];
        return;
    }
    if ([stats[@"changes"] integerValue] == 0) {
        [log appendFormat:@"Contents.json: レイヤー%ld件認識、変更不要のため保持\n",
         (long)[stats[@"recognized"] integerValue]];
        return;
    }
    NSData *out = [NSJSONSerialization dataWithJSONObject:root
        options:NSJSONWritingPrettyPrinted error:&error];
    if (out == nil || ![out writeToFile:path options:NSDataWritingAtomic error:&error]) {
        [log appendFormat:@"Contents.json: 書き換え失敗のため元のまま（%@）\n",
         error.localizedDescription];
        return;
    }
    // Verify the rewritten file still parses.
    id check = [NSJSONSerialization JSONObjectWithData:
        [NSData dataWithContentsOfFile:path] options:0 error:&error];
    if (check == nil) {
        [log appendFormat:@"Contents.json: 書き換え後の検証に失敗（%@）。バックアップから復元してください\n",
         error.localizedDescription];
        return;
    }
    [log appendFormat:@"Contents.json: 書き換え済み（レイヤー%ld件、変更%ld件、視差/深度OFF・動画を静止画の前面へ）\n",
     (long)[stats[@"recognized"] integerValue],
     (long)[stats[@"changes"] integerValue]];
}

#pragma mark - Patch

+ (void)patchConfiguration:(LWConfiguration *)config
                 videoURL:(NSURL *)videoURL
               completion:(void (^)(BOOL, NSString *, NSString *))completion
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:videoURL options:nil];
    [asset loadValuesAsynchronouslyForKeys:@[@"duration", @"tracks"] completionHandler:^{
        NSError *error = nil;
        AVKeyValueStatus status = [asset statusOfValueForKey:@"duration" error:&error];
        double duration = CMTimeGetSeconds(asset.duration);
        if (status != AVKeyValueStatusLoaded || !(duration > 0)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, [NSString stringWithFormat:@"動画を読めません: %@",
                                error.localizedDescription ?: @"duration不明"], nil);
            });
            return;
        }
        double clip = MIN(5.0, duration);

        // Backup first, before touching anything.
        NSError *backupError = nil;
        NSString *backupPath = [self backupConfiguration:config error:&backupError];
        if (backupPath == nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, [NSString stringWithFormat:@"バックアップ失敗: %@",
                                backupError.localizedDescription], nil);
            });
            return;
        }

        NSString *preset = AVAssetExportPresetHEVCHighestQuality;
        if (![[AVAssetExportSession exportPresetsCompatibleWithAsset:asset] containsObject:preset]) {
            preset = AVAssetExportPresetHighestQuality;
        }
        AVAssetExportSession *exporter =
            [[AVAssetExportSession alloc] initWithAsset:asset presetName:preset];
        NSString *tmpVideo = [NSTemporaryDirectory()
            stringByAppendingPathComponent:@"lw-export.mov"];
        [[NSFileManager defaultManager] removeItemAtPath:tmpVideo error:nil];
        exporter.outputURL = [NSURL fileURLWithPath:tmpVideo];
        exporter.outputFileType = AVFileTypeQuickTimeMovie;
        // No time scaling: 0..clip at original speed.
        exporter.timeRange = CMTimeRangeMake(kCMTimeZero,
                                             CMTimeMakeWithSeconds(clip, 600));
        [exporter exportAsynchronouslyWithCompletionHandler:^{
            if (exporter.status != AVAssetExportSessionStatusCompleted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO, [NSString stringWithFormat:@"書き出し失敗: %@",
                                    exporter.error.localizedDescription], backupPath);
                });
                return;
            }
            NSMutableString *log = [NSMutableString stringWithFormat:
                @"適用先: %@（更新 %@）\n%.2f秒を通常速度で書き出し（%@）\n",
                config.configurationID.length > 8 ?
                    [config.configurationID substringToIndex:8] : config.configurationID,
                config.modificationDate ?: @"不明", clip,
                [preset containsString:@"HEVC"] ? @"HEVC" : @"H.264系"];
            if (duration < 5.0) {
                [log appendString:@"注意: 5秒未満の動画です。再生後に静止画表示になる場合があります\n"];
            }
            NSError *err = nil;
            NSString *destVideo = [config.layerStackPath
                stringByAppendingPathComponent:LWSettlingVideoName];
            NSString *portrait = [config.layerStackPath
                stringByAppendingPathComponent:LWPortraitStillName];
            NSString *landscape = [config.layerStackPath
                stringByAppendingPathComponent:LWLandscapeStillName];
            unsigned long long videoBefore = [self fileSizeAtPath:destVideo];
            unsigned long long portraitBefore = [self fileSizeAtPath:portrait];
            unsigned long long landscapeBefore = [self fileSizeAtPath:landscape];
            NSString *videoHashBefore = [self contentHashAtPath:destVideo];
            NSString *portraitHashBefore = [self contentHashAtPath:portrait];
            NSString *landscapeHashBefore = [self contentHashAtPath:landscape];
            if (![self copyFileAtPath:tmpVideo toPath:destVideo error:&err]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO, [NSString stringWithFormat:@"動画の置換失敗: %@",
                                    err.localizedDescription], backupPath);
                });
                return;
            }
            unsigned long long videoAfter = [self fileSizeAtPath:destVideo];
            unsigned long long exportedSize = [self fileSizeAtPath:tmpVideo];
            [log appendFormat:@"動画: %llu → %llu bytes（書き出し %llu bytes）hash %@ → %@%@\n",
             videoBefore, videoAfter, exportedSize, videoHashBefore,
             [self contentHashAtPath:destVideo],
             [videoHashBefore isEqualToString:[self contentHashAtPath:destVideo]] ?
                 @"（同一内容: 前回と同じ動画の可能性）" : @"（内容変更確認）"];
            if (videoAfter == 0 || videoAfter != exportedSize) {
                [log appendString:@"警告: 置換後の動画サイズが書き出しと一致しません\n"];
            }

            // Stills from the first frame, verified after writing:
            // a stale original still is the prime suspect when the
            // old wallpaper flashes during a provider restart.
            CGImageRef frame = [self extractFrameFromAsset:asset
                                                      label:@"元動画"
                                                   duration:clip log:log];
            AVURLAsset *exportedAsset = [AVURLAsset
                URLAssetWithURL:[NSURL fileURLWithPath:tmpVideo] options:nil];
            if (frame == NULL) {
                frame = [self extractFrameFromAsset:exportedAsset
                                              label:@"書き出し動画"
                                           duration:clip log:log];
            }
            if (frame == NULL) {
                frame = [self captureFrameViaPlayerFromAsset:asset
                                                       label:@"元動画" log:log];
            }
            if (frame == NULL) {
                frame = [self captureFrameViaPlayerFromAsset:exportedAsset
                                                       label:@"書き出し動画" log:log];
            }
            BOOL solidFallback = NO;
            if (frame == NULL) {
                // Never leave the original still in place: a solid
                // near-black still cannot flash the old wallpaper.
                CGSize pSize0 = [self pixelSizeOfImageAtPath:portrait
                                                    fallback:CGSizeMake(1170, 2532)];
                frame = [self solidNearBlackImageWithSize:pSize0];
                solidFallback = frame != NULL;
                if (solidFallback) {
                    [log appendString:@"静止画: フレーム取得に全て失敗したため、単色（ほぼ黒 #010001）の静止画で置換します。元の壁紙が一瞬映ることはありませんが、ホーム画面の静止画は黒になります\n"];
                }
            }
            if (frame != NULL) {
                CGSize pSize = [self pixelSizeOfImageAtPath:portrait
                                                   fallback:CGSizeMake(1170, 2532)];
                CGSize lSize = [self pixelSizeOfImageAtPath:landscape
                                                   fallback:CGSizeMake(pSize.height, pSize.width)];
                BOOL pOK = [self writeStillFromImage:frame toPath:portrait
                                          targetSize:pSize error:&err];
                unsigned long long portraitAfter = [self fileSizeAtPath:portrait];
                if (pOK) {
                    CGSize check = [self pixelSizeOfImageAtPath:portrait
                                                       fallback:CGSizeZero];
                    pOK = check.width > 0 && check.height > 0;
                    if (!pOK) err = [NSError errorWithDomain:@"LWPoster" code:1
                        userInfo:@{NSLocalizedDescriptionKey: @"置換後の静止画を画像として読めません"}];
                }
                [log appendFormat:@"縦静止画: %llu → %llu bytes hash %@ → %@%@%@\n",
                 portraitBefore, portraitAfter, portraitHashBefore,
                 [self contentHashAtPath:portrait],
                 [portraitHashBefore isEqualToString:[self contentHashAtPath:portrait]] ?
                     @"（同一内容）" : @"（内容変更確認）",
                 pOK && portraitAfter > 0 ? @"（置換確認）" :
                     [NSString stringWithFormat:@"（生成失敗: %@）", err.localizedDescription ?: @"サイズ0"]];
                BOOL lOK = [self writeStillFromImage:frame toPath:landscape
                                          targetSize:lSize error:&err];
                unsigned long long landscapeAfter = [self fileSizeAtPath:landscape];
                if (lOK) {
                    CGSize check = [self pixelSizeOfImageAtPath:landscape
                                                       fallback:CGSizeZero];
                    lOK = check.width > 0 && check.height > 0;
                    if (!lOK) err = [NSError errorWithDomain:@"LWPoster" code:2
                        userInfo:@{NSLocalizedDescriptionKey: @"置換後の静止画を画像として読めません"}];
                }
                [log appendFormat:@"横静止画: %llu → %llu bytes hash %@ → %@%@%@\n",
                 landscapeBefore, landscapeAfter, landscapeHashBefore,
                 [self contentHashAtPath:landscape],
                 [landscapeHashBefore isEqualToString:[self contentHashAtPath:landscape]] ?
                     @"（同一内容）" : @"（内容変更確認）",
                 lOK && landscapeAfter > 0 ? @"（置換確認）" :
                     [NSString stringWithFormat:@"（生成失敗: %@）", err.localizedDescription ?: @"サイズ0"]];
                CGImageRelease(frame);
            } else {
                [log appendString:@"静止画の置換に全て失敗（元の静止画が残ります。一瞬元の壁紙が映る原因になります）\n"];
            }

            // Remove snapshot/preview/thumbnail assets anywhere in
            // the configuration so they regenerate from new media.
            [self removeSnapshotAssetsForConfig:config log:log];

            // Pin layer order / disable parallax+depth when the
            // schema is recognizable; preserve otherwise.
            [self rewriteContentsJSONForConfig:config log:log];

            [log appendString:@"診断メモ: 約3秒で元の壁紙が一瞬映る場合は再生開始位置のずれ、または静止画/スナップショットの残りが考えられます。約5秒で暗くなる場合は自動ロック前の減光の可能性があります（設定→画面表示と明るさ→自動ロックを確認）。バッテリー節約のため画面を起こし続ける対策は入れていません。ループ間隔を0.1秒ずつ変えて継ぎ目が目立たない値を探してください。"];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(YES, log, backupPath);
            });
        }];
    }];
}

#pragma mark - Process control

+ (NSString *)killProcessesNamed:(NSString *)name signal:(int)signal
{
    int count = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (count <= 0) return [NSString stringWithFormat:@"%@: プロセス一覧取得失敗", name];
    pid_t *pids = (pid_t *)calloc(count, sizeof(pid_t));
    int got = proc_listpids(PROC_ALL_PIDS, 0, pids, count * sizeof(pid_t));
    NSMutableString *result = [NSMutableString string];
    NSInteger found = 0;
    for (int i = 0; i < got; i++) {
        if (pids[i] <= 0) continue;
        char buf[256] = {0};
        if (proc_name(pids[i], buf, sizeof(buf)) <= 0) continue;
        if (strcmp(buf, name.UTF8String) != 0) continue;
        found++;
        if (kill(pids[i], signal) == 0) {
            [result appendFormat:@"%@ pid=%d にsignal %d送信 ", name, pids[i], signal];
        } else {
            [result appendFormat:@"%@ pid=%d kill失敗(%s) ", name, pids[i], strerror(errno)];
        }
    }
    free(pids);
    if (found == 0) [result appendFormat:@"%@: プロセスが見つかりません", name];
    return result;
}

+ (NSString *)killPosterBoard
{
    return [self killProcessesNamed:@"PosterBoard" signal:SIGKILL];
}

+ (NSString *)respringSpringBoard
{
    notify_post(LW_NOTIFY_RESPRING); // root HUD daemon also tries
    return [self killProcessesNamed:@"SpringBoard" signal:SIGTERM];
}

+ (NSString *)killPosterBoardAndRespring
{
    return [NSString stringWithFormat:@"%@\n%@",
            [self killPosterBoard], [self respringSpringBoard]];
}

@end
