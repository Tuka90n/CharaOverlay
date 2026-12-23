//
//  LWPoster.mm
//  LiveWallpaperLoop
//
//  Clean-room implementation; see LWPoster.h.
//

#import <AVFoundation/AVFoundation.h>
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
                @"%.2f秒を通常速度で書き出し（%@）\n", clip,
                [preset containsString:@"HEVC"] ? @"HEVC" : @"H.264系"];
            if (duration < 5.0) {
                [log appendString:@"注意: 5秒未満の動画です。再生後に静止画表示になる場合があります\n"];
            }
            NSError *err = nil;
            NSString *destVideo = [config.layerStackPath
                stringByAppendingPathComponent:LWSettlingVideoName];
            if (![self copyFileAtPath:tmpVideo toPath:destVideo error:&err]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO, [NSString stringWithFormat:@"動画の置換失敗: %@",
                                    err.localizedDescription], backupPath);
                });
                return;
            }

            // Stills from the first frame.
            AVAssetImageGenerator *gen =
                [[AVAssetImageGenerator alloc] initWithAsset:asset];
            gen.appliesPreferredTrackTransform = YES;
            CGImageRef frame = [gen copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&err];
            if (frame != NULL) {
                NSString *portrait = [config.layerStackPath
                    stringByAppendingPathComponent:LWPortraitStillName];
                NSString *landscape = [config.layerStackPath
                    stringByAppendingPathComponent:LWLandscapeStillName];
                CGSize pSize = [self pixelSizeOfImageAtPath:portrait
                                                   fallback:CGSizeMake(1170, 2532)];
                CGSize lSize = [self pixelSizeOfImageAtPath:landscape
                                                   fallback:CGSizeMake(pSize.height, pSize.width)];
                if (![self writeStillFromImage:frame toPath:portrait targetSize:pSize error:&err]) {
                    [log appendFormat:@"縦静止画の生成失敗: %@\n", err.localizedDescription];
                }
                if (![self writeStillFromImage:frame toPath:landscape targetSize:lSize error:&err]) {
                    [log appendFormat:@"横静止画の生成失敗: %@\n", err.localizedDescription];
                }
                CGImageRelease(frame);
            } else {
                [log appendFormat:@"1フレーム目取得失敗: %@\n", err.localizedDescription];
            }

            // Remove segmentation proxies + snapshots when identifiable.
            NSString *contentsDir = [config.layerStackPath stringByDeletingLastPathComponent];
            NSFileManager *fm = [NSFileManager defaultManager];
            NSDirectoryEnumerator *en = [fm enumeratorAtPath:contentsDir];
            NSInteger removed = 0;
            for (NSString *rel in en) {
                NSString *name = rel.lastPathComponent;
                if ([name isEqualToString:@"Adjusted.HEIC"] ||
                    [name isEqualToString:@"proxy.heic"] ||
                    [name.lowercaseString containsString:@"snapshot"]) {
                    if ([fm removeItemAtPath:[contentsDir stringByAppendingPathComponent:rel]
                                       error:nil]) removed++;
                }
            }
            [log appendFormat:@"不要ファイル削除: %ld件\n", (long)removed];
            [log appendString:@"Contents.jsonは変更していません（最小版の仕様）"];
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

+ (NSString *)killPosterBoardAndRespring
{
    notify_post(LW_NOTIFY_RESPRING); // root HUD daemon also tries
    NSMutableString *diag = [NSMutableString string];
    [diag appendString:[self killProcessesNamed:@"PosterBoard" signal:SIGKILL]];
    [diag appendString:@"\n"];
    [diag appendString:[self killProcessesNamed:@"SpringBoard" signal:SIGTERM]];
    return diag;
}

@end
