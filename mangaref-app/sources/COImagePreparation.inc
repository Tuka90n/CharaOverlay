// Ordinary, offline ImageIO import. Called on a worker queue, never decodes a camera-sized UIImage.
#import <ImageIO/ImageIO.h>
#import "COImageBudget.h"

static NSString *CORegularName(NSString *value, NSString *fallback) {
    NSString *s = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!s.length) return fallback;
    if (s.length <= 80) return s;
    return [s substringWithRange:[s rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 80)]];
}

static NSData *COReadSelectedImageFile(NSURL *url, NSString **why) {
    if (!url.isFileURL) { *why = @"端末から画像ファイルを選んでください。"; return nil; }
    NSNumber *regular = nil, *length = nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] || !regular.boolValue) {
        *why = @"通常の画像ファイルを選んでください。"; return nil;
    }
    if ([url getResourceValue:&length forKey:NSURLFileSizeKey error:NULL] && length &&
        !COImageFileFits(length.unsignedLongLongValue)) {
        *why = @"空のファイルか、24 MiBを超える画像です。"; return nil;
    }
    NSError *error = nil;
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:&error];
    if (!file) { *why = error.localizedDescription ?: @"ファイルを開けませんでした。"; return nil; }
    NSMutableData *result = [NSMutableData data];
    while (!error) {
        @autoreleasepool {
            NSData *chunk = [file readDataUpToLength:256 * 1024 error:&error];
            if (!chunk.length || error) break;
            if (result.length + chunk.length > CO_IMPORT_MAX_BYTES) {
                [file closeAndReturnError:NULL];
                *why = @"画像は24 MiB以下にしてください。"; return nil;
            }
            [result appendData:chunk];
        }
    }
    [file closeAndReturnError:NULL];
    if (error || !result.length) { *why = error.localizedDescription ?: @"空の画像です。"; return nil; }
    return result;
}

static NSData *COPrepareSelectedImage(NSData *input, BOOL *gifOut, NSString **why) {
    if (!COImageFileFits(input.length)) { *why = @"画像は0バイトより大きく、24 MiB以下にしてください。"; return nil; }
    NSDictionary *options = @{ (__bridge NSString *)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)input, (__bridge CFDictionaryRef)options);
    if (!src) { *why = @"画像を識別できません。PNG・GIF・JPEG・HEICから選んでください。"; return nil; }
    NSString *uti = (__bridge NSString *)CGImageSourceGetType(src);
    BOOL gif = [uti isEqualToString:UTTypeGIF.identifier];
    BOOL allowed = gif || [uti isEqualToString:UTTypePNG.identifier] ||
        [uti isEqualToString:UTTypeJPEG.identifier] || [uti isEqualToString:UTTypeHEIC.identifier] ||
        [uti isEqualToString:UTTypeHEIF.identifier];
    NSUInteger frames = CGImageSourceGetCount(src);
    if (!allowed || !frames || (gif && frames > CO_IMPORT_MAX_FRAMES) || CGImageSourceGetStatus(src) != kCGImageStatusComplete) {
        CFRelease(src);
        *why = !allowed ? @"対応形式はPNG、GIF、JPEG、HEICです。" :
              (frames > CO_IMPORT_MAX_FRAMES && gif ? @"GIFは240コマ以下にしてください。" : @"画像の末尾が欠けているか、読み取れません。");
        return nil;
    }
    NSUInteger countToInspect = gif ? frames : 1;
    uint64_t maxW = 0, maxH = 0;
    // GIF's logical canvas can be larger than any of its local image rectangles.
    if (gif) {
        const uint8_t *header = (const uint8_t *)input.bytes;
        if (input.length < 13) { CFRelease(src); *why = @"GIFヘッダーが欠けています。"; return nil; }
        maxW = header[6] | ((uint64_t)header[7] << 8);
        maxH = header[8] | ((uint64_t)header[9] << 8);
        if (!COImageShapeFits(maxW, maxH, countToInspect, 1)) {
            CFRelease(src); *why = @"GIFの描画領域が大きすぎます。コマ数を減らすか縮小してください。"; return nil;
        }
    }
    for (NSUInteger i = 0; i < countToInspect; i++) {
        @autoreleasepool {
            NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, i, (__bridge CFDictionaryRef)options));
            uint64_t w = [p[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedLongLongValue];
            uint64_t h = [p[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedLongLongValue];
            maxW = MAX(maxW, w); maxH = MAX(maxH, h);
            if (!w || !h || !COImageShapeFits(maxW, maxH, countToInspect, gif)) {
                CFRelease(src);
                *why = gif ? @"GIFの解像度とコマ数の組み合わせが大きすぎます。縮小するか、コマを減らしてください。"
                           : @"写真は各辺8192px以下、2400万画素以下にしてください。"; return nil;
            }
        }
    }
    NSDictionary *thumbnail = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @1024
    };
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbnail);
    CFRelease(src);
    if (!cg) { *why = @"先頭画像を読み取れませんでした。"; return nil; }
    // MangaRef is still-image only: a GIF contributes its first frame as PNG.
    // Encode with ImageIO on this worker queue instead of UIKit's
    // UIImagePNGRepresentation, which is main-thread-oriented API.
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)out, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, cg, NULL);
        if (!CGImageDestinationFinalize(dest)) [out setLength:0];
        CFRelease(dest);
    }
    CGImageRelease(cg);
    if (!out.length) { *why = @"透過PNGへの変換に失敗しました。"; return nil; }
    *gifOut = NO;
    return out;
}
