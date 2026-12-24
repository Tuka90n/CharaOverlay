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


#pragma mark - Reset wallpaper data (v1.0.6)

/// All existing PhotosPosterProvider configurations directories
/// across store versions. Diagnostics receives container/store info.
+ (NSArray<NSString *> *)configurationsDirectoriesWithDiagnostics:(NSMutableString *)diag
{
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *container = [self posterBoardContainerPathWithDiagnostics:diag];
    if (container == nil) return dirs;
    NSString *store = [container stringByAppendingPathComponent:
        @"Library/Application Support/PRBPosterExtensionDataStore"];
    NSError *error = nil;
    NSArray<NSString *> *versions = [fm contentsOfDirectoryAtPath:store error:&error];
    if (versions == nil) {
        [diag appendFormat:@"データストア読込失敗: %@ (%@)\n", store, error.localizedDescription];
        return dirs;
    }
    for (NSString *version in versions) {
        NSString *configs = [[store stringByAppendingPathComponent:version]
            stringByAppendingPathComponent:
            @"Extensions/com.apple.PhotosUIPrivate.PhotosPosterProvider/configurations"];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:configs isDirectory:&isDir] && isDir) {
            [dirs addObject:configs];
        } else {
            [diag appendFormat:@"%@: configurationsなし\n", version];
        }
    }
    return dirs;
}

+ (void)resetWallpaperDataWithCompletion:(void (^)(BOOL, NSString *))completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableString *log = [NSMutableString string];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *dirs =
            [self configurationsDirectoriesWithDiagnostics:log];
        if (dirs.count == 0) {
            [log appendString:@"リセット対象のconfigurationsが見つかりません。削除は行いません\n"];
            NSString *message = [log copy];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
            return;
        }
        // Archive first; abort before deleting if archiving fails,
        // so the (possibly broken) data is never lost unarchived.
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *archiveRoot = [[COSharedDirectoryPath()
            stringByAppendingPathComponent:@"reset-archive"]
            stringByAppendingPathComponent:[fmt stringFromDate:[NSDate date]]];
        NSString *uniqueRoot = archiveRoot;
        NSInteger suffix = 2;
        while ([fm fileExistsAtPath:uniqueRoot]) {
            uniqueRoot = [NSString stringWithFormat:@"%@-%ld",
                          archiveRoot, (long)suffix++];
        }
        archiveRoot = uniqueRoot;
        NSError *error = nil;
        if (![fm createDirectoryAtPath:archiveRoot
           withIntermediateDirectories:YES attributes:nil error:&error]) {
            [log appendFormat:@"退避先の作成失敗: %@（%@）。削除は行いません\n",
             archiveRoot, error.localizedDescription];
            NSString *message = [log copy];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
            return;
        }
        NSInteger configCount = 0;
        for (NSString *configs in dirs) {
            // .../<storeVersion>/Extensions/<provider>/configurations
            NSString *storeVersion = [[[configs stringByDeletingLastPathComponent]
                stringByDeletingLastPathComponent]
                stringByDeletingLastPathComponent].lastPathComponent;
            NSArray<NSString *> *ids =
                [fm contentsOfDirectoryAtPath:configs error:nil];
            configCount += (NSInteger)ids.count;
            NSString *dest = [archiveRoot stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-configurations", storeVersion]];
            if (![fm copyItemAtPath:configs toPath:dest error:&error]) {
                [log appendFormat:@"退避失敗: %@ → %@（%@）。削除は行いません\n",
                 configs, dest, error.localizedDescription];
                NSString *message = [log copy];
                dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
                return;
            }
            [log appendFormat:@"退避: %@（壁紙%lu件）→ %@\n",
             configs, (unsigned long)ids.count, dest];
        }
        BOOL ok = YES;
        for (NSString *configs in dirs) {
            if ([fm removeItemAtPath:configs error:&error]) {
                [log appendFormat:@"削除: %@\n", configs];
            } else {
                ok = NO;
                [log appendFormat:@"削除失敗: %@（%@）\n",
                 configs, error.localizedDescription];
            }
        }
        [log appendFormat:@"リセット%@: 壁紙構成%ld件を退避して削除しました。退避先: %@\n"
         "リスプリング後、設定アプリでLive Photo壁紙を新しく作成してください（ループはOFFのまま作成すること）。\n",
         ok ? @"完了" : @"一部失敗", (long)configCount, archiveRoot];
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

/// Center-crops image to target aspect and renders HEIC data at
/// exactly targetSize (the original still's pixel size). HEIC
/// only: if HEIC encoding fails, returns nil so the caller keeps
/// the original still instead of writing JPEG data under a .HEIC
/// name (a suspect in wallpaper-data corruption).
+ (NSData *)stillDataFromImage:(CGImageRef)image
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

    UIGraphicsBeginImageContextWithOptions(targetSize, YES, 1.0);
    [[UIImage imageWithCGImage:cropped]
        drawInRect:CGRectMake(0, 0, targetSize.width, targetSize.height)];
    UIImage *rendered = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CGImageRelease(cropped);

    NSData *data = nil;
    if (rendered.CGImage != NULL) {
        NSMutableData *heic = [NSMutableData data];
        CGImageDestinationRef dest = CGImageDestinationCreateWithData(
            (__bridge CFMutableDataRef)heic,
            (__bridge CFStringRef)UTTypeHEIC.identifier, 1, NULL);
        if (dest != NULL) {
            CGImageDestinationAddImage(dest, rendered.CGImage, NULL);
            if (CGImageDestinationFinalize(dest)) data = heic;
            CFRelease(dest);
        }
    }
    if (data == nil && error) {
        *error = [NSError errorWithDomain:@"LWPoster" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"HEIC静止画の生成に失敗"}];
    }
    return data;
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

#pragma mark - Patch helpers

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

            // v1.0.6 simple apply (back to v1.0.0): replace the
            // stills ONLY when a frame was extracted. If extraction
            // fails, keep the original stills untouched. No solid
            // still, no snapshot deletion, no Contents.json rewrite:
            // those countermeasures corrupted wallpaper data.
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
            if (frame != NULL) {
                CGSize pSize = [self pixelSizeOfImageAtPath:portrait
                                                   fallback:CGSizeMake(1170, 2532)];
                CGSize lSize = [self pixelSizeOfImageAtPath:landscape
                                                   fallback:CGSizeMake(pSize.height, pSize.width)];
                // Generate BOTH stills before writing either, so a
                // generation failure leaves both originals intact.
                NSError *pErr = nil, *lErr = nil;
                NSData *pData = [self stillDataFromImage:frame
                                              targetSize:pSize error:&pErr];
                NSData *lData = [self stillDataFromImage:frame
                                              targetSize:lSize error:&lErr];
                CGImageRelease(frame);
                if (pData != nil && lData != nil) {
                    BOOL pOK = [pData writeToFile:portrait
                                          options:NSDataWritingAtomic error:&pErr];
                    unsigned long long portraitAfter = [self fileSizeAtPath:portrait];
                    if (pOK) {
                        CGSize check = [self pixelSizeOfImageAtPath:portrait
                                                           fallback:CGSizeZero];
                        pOK = check.width > 0 && check.height > 0;
                        if (!pOK) pErr = [NSError errorWithDomain:@"LWPoster" code:1
                            userInfo:@{NSLocalizedDescriptionKey: @"置換後の静止画を画像として読めません"}];
                    }
                    [log appendFormat:@"縦静止画: %llu → %llu bytes hash %@ → %@%@%@\n",
                     portraitBefore, portraitAfter, portraitHashBefore,
                     [self contentHashAtPath:portrait],
                     [portraitHashBefore isEqualToString:[self contentHashAtPath:portrait]] ?
                         @"（同一内容）" : @"（内容変更確認）",
                     pOK && portraitAfter > 0 ? @"（置換確認）" :
                         [NSString stringWithFormat:@"（書き込み失敗: %@）", pErr.localizedDescription ?: @"サイズ0"]];
                    BOOL lOK = [lData writeToFile:landscape
                                          options:NSDataWritingAtomic error:&lErr];
                    unsigned long long landscapeAfter = [self fileSizeAtPath:landscape];
                    if (lOK) {
                        CGSize check = [self pixelSizeOfImageAtPath:landscape
                                                           fallback:CGSizeZero];
                        lOK = check.width > 0 && check.height > 0;
                        if (!lOK) lErr = [NSError errorWithDomain:@"LWPoster" code:2
                            userInfo:@{NSLocalizedDescriptionKey: @"置換後の静止画を画像として読めません"}];
                    }
                    [log appendFormat:@"横静止画: %llu → %llu bytes hash %@ → %@%@%@\n",
                     landscapeBefore, landscapeAfter, landscapeHashBefore,
                     [self contentHashAtPath:landscape],
                     [landscapeHashBefore isEqualToString:[self contentHashAtPath:landscape]] ?
                         @"（同一内容）" : @"（内容変更確認）",
                     lOK && landscapeAfter > 0 ? @"（置換確認）" :
                         [NSString stringWithFormat:@"（書き込み失敗: %@）", lErr.localizedDescription ?: @"サイズ0"]];
                } else {
                    [log appendFormat:@"静止画: HEIC生成に失敗したため元の静止画を保持します（縦: %@ / 横: %@）\n",
                     pErr.localizedDescription ?: @"不明",
                     lErr.localizedDescription ?: @"不明"];
                }
            } else {
                [log appendString:@"静止画: フレーム取得に全て失敗したため、元の静止画をそのまま保持します（継ぎ目で元の壁紙が一瞬映る場合があります）\n"];
            }
            [log appendString:@"Contents.json・スナップショット等の付属ファイルには触れていません（初期版方式）。\n"];
            [log appendString:@"診断メモ: 継ぎ目で元の壁紙が一瞬映るのはA方式の限界で、完全には消せない場合があります。約5秒で暗くなる場合は自動ロック前の減光の可能性があります（設定→画面表示と明るさ→自動ロックを確認）。ループ間隔を0.1秒ずつ変えて継ぎ目が目立たない値を探してください。"];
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
