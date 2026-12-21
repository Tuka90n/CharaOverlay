//
//  COScreenTranslate.mm
//  ScreenTranslate
//
//  New code for ScreenTranslate; not part of TrollSpeed. The capture code
//  is written from the public shape of the private QuartzCore /
//  IOSurface C APIs only; no third-party implementation was copied.
//

#import <dlfcn.h>
#import <string.h>
#import <Vision/Vision.h>

#import "COScreenTranslate.h"

#pragma mark - Private capture API (resolved at runtime)

typedef CFTypeRef COIOSurfaceRef;
typedef COIOSurfaceRef (*COIOSurfaceCreateFn)(CFDictionaryRef properties);
typedef kern_return_t (*COIOSurfaceLockFn)(COIOSurfaceRef surface, uint32_t options, uint32_t *seed);
typedef void *(*COIOSurfaceGetBaseAddressFn)(COIOSurfaceRef surface);
typedef size_t (*COIOSurfaceGetBytesPerRowFn)(COIOSurfaceRef surface);
typedef void (*COCARenderServerRenderDisplayFn)(int display, CFStringRef displayName,
                                                COIOSurfaceRef surface, int x, int y);

static void *CODLSymbol(const char *libraryPath, const char *symbol)
{
    void *handle = dlopen(libraryPath, RTLD_NOW | RTLD_GLOBAL);
    if (handle == NULL) {
        return NULL;
    }
    return dlsym(handle, symbol);
}

static void COFreePixelBuffer(void *info, const void *data, size_t size)
{
    (void)info;
    (void)size;
    free((void *)data);
}

@implementation COScreenTranslate

+ (UIImage *)captureScreenImageWithError:(NSString **)errorMessage
{
    COIOSurfaceCreateFn surfaceCreate = (COIOSurfaceCreateFn)CODLSymbol(
        "/System/Library/Frameworks/IOSurface.framework/IOSurface", "IOSurfaceCreate");
    COIOSurfaceLockFn surfaceLock = (COIOSurfaceLockFn)CODLSymbol(
        "/System/Library/Frameworks/IOSurface.framework/IOSurface", "IOSurfaceLock");
    COIOSurfaceLockFn surfaceUnlock = (COIOSurfaceLockFn)CODLSymbol(
        "/System/Library/Frameworks/IOSurface.framework/IOSurface", "IOSurfaceUnlock");
    COIOSurfaceGetBaseAddressFn surfaceBase = (COIOSurfaceGetBaseAddressFn)CODLSymbol(
        "/System/Library/Frameworks/IOSurface.framework/IOSurface", "IOSurfaceGetBaseAddress");
    COIOSurfaceGetBytesPerRowFn surfaceBytesPerRow = (COIOSurfaceGetBytesPerRowFn)CODLSymbol(
        "/System/Library/Frameworks/IOSurface.framework/IOSurface", "IOSurfaceGetBytesPerRow");
    COCARenderServerRenderDisplayFn renderDisplay = (COCARenderServerRenderDisplayFn)CODLSymbol(
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        "CARenderServerRenderDisplay");

    if (surfaceCreate == NULL || surfaceLock == NULL || surfaceUnlock == NULL ||
        surfaceBase == NULL || surfaceBytesPerRow == NULL || renderDisplay == NULL) {
        if (errorMessage != NULL) {
            *errorMessage = @"キャプチャAPIが見つかりませんでした";
        }
        return nil;
    }

    // Native pixel size of the main display. The surface is always in
    // the panel's native (portrait) orientation; the caller tells OCR
    // how it is rotated.
    __block CGSize nativeSize = CGSizeZero;
    __block CGSize boundsSize = CGSizeZero;
    __block CGFloat nativeScale = 1.0;
    void (^readScreen)(void) = ^{
        nativeSize = [UIScreen mainScreen].nativeBounds.size;
        boundsSize = [UIScreen mainScreen].bounds.size;
        nativeScale = [UIScreen mainScreen].nativeScale;
    };
    if ([NSThread isMainThread]) {
        readScreen();
    } else {
        dispatch_sync(dispatch_get_main_queue(), readScreen);
    }
    size_t width = (size_t)nativeSize.width;
    size_t height = (size_t)nativeSize.height;
    if (width == 0 || height == 0) {
        width = (size_t)(boundsSize.width * nativeScale);
        height = (size_t)(boundsSize.height * nativeScale);
    }

    NSDictionary *properties = @{
        @"IOSurfaceWidth": @(width),
        @"IOSurfaceHeight": @(height),
        @"IOSurfaceBytesPerElement": @4,
        // 'BGRA'
        @"IOSurfacePixelFormat": @(0x42475241),
    };
    COIOSurfaceRef surface = surfaceCreate((__bridge CFDictionaryRef)properties);
    if (surface == NULL) {
        if (errorMessage != NULL) {
            *errorMessage = @"IOSurfaceを作成できませんでした";
        }
        return nil;
    }

    renderDisplay(0, CFSTR("LCD"), surface, 0, 0);

    UIImage *image = nil;
    NSString *failure = nil;
    // 1 = kIOSurfaceLockReadOnly
    if (surfaceLock(surface, 1, NULL) != KERN_SUCCESS) {
        failure = @"IOSurfaceをロックできませんでした";
    } else {
        const uint8_t *base = (const uint8_t *)surfaceBase(surface);
        size_t bytesPerRow = surfaceBytesPerRow(surface);
        if (base == NULL || bytesPerRow < width * 4) {
            failure = @"キャプチャ結果を読めませんでした";
        } else {
            // Copy out (respecting row stride) so the CGImage owns its
            // pixels independent of the surface lifetime.
            size_t packedRow = width * 4;
            uint8_t *pixels = (uint8_t *)malloc(packedRow * height);
            if (pixels == NULL) {
                failure = @"メモリ不足でキャプチャを保持できませんでした";
            } else {
                for (size_t y = 0; y < height; y++) {
                    memcpy(pixels + y * packedRow, base + y * bytesPerRow, packedRow);
                }
                // A uniformly black frame almost certainly means the
                // capture was refused (missing entitlement / secure
                // content) rather than a genuinely black screen.
                size_t sampled = 0;
                size_t black = 0;
                for (size_t i = 0; i + 3 < packedRow * height; i += 4 * 997) {
                    sampled++;
                    if (pixels[i] < 8 && pixels[i + 1] < 8 && pixels[i + 2] < 8) {
                        black++;
                    }
                }
                if (sampled > 0 && black * 100 >= sampled * 99) {
                    failure = @"画面が真っ黒でした（キャプチャ権限不足の可能性）";
                    free(pixels);
                } else {
                    CGDataProviderRef provider = CGDataProviderCreateWithData(
                        NULL, pixels, packedRow * height, COFreePixelBuffer);
                    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
                    // BGRA in memory on little-endian.
                    CGBitmapInfo bitmapInfo = (CGBitmapInfo)(kCGBitmapByteOrder32Little |
                                                             kCGImageAlphaNoneSkipFirst);
                    CGImageRef cgImage = CGImageCreate(width, height, 8, 32, packedRow,
                                                       colorSpace, bitmapInfo, provider,
                                                       NULL, false, kCGRenderingIntentDefault);
                    if (cgImage != NULL) {
                        image = [UIImage imageWithCGImage:cgImage];
                        CGImageRelease(cgImage);
                    } else {
                        failure = @"キャプチャ画像を変換できませんでした";
                    }
                    CGColorSpaceRelease(colorSpace);
                    CGDataProviderRelease(provider);
                }
            }
        }
        surfaceUnlock(surface, 1, NULL);
    }
    CFRelease(surface);

    if (image == nil && errorMessage != NULL) {
        *errorMessage = failure ?: @"キャプチャに失敗しました";
    }
    return image;
}

#pragma mark - OCR

static NSString *COVisionLanguage(NSString *sourceLanguage)
{
    if ([sourceLanguage isEqualToString:@"ja"]) return @"ja-JP";
    if ([sourceLanguage isEqualToString:@"zh"]) return @"zh-Hans";
    if ([sourceLanguage isEqualToString:@"ko"]) return @"ko-KR";
    return @"en-US";
}

/// Groups line observations into blocks: lines whose x ranges overlap
/// substantially and that are vertically close (stacked speech-bubble
/// lines) are merged. Rects are normalized, top-left origin.
static NSArray<NSMutableDictionary *> *COGroupObservations(
    NSArray<VNRecognizedTextObservation *> *observations, NSString *sourceLanguage)
{
    NSMutableArray<NSMutableDictionary *> *lines = [NSMutableArray array];
    for (VNRecognizedTextObservation *observation in observations) {
        VNRecognizedText *candidate = [observation topCandidates:1].firstObject;
        NSString *text = [candidate.string
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length == 0) {
            continue;
        }
        CGRect box = observation.boundingBox; // normalized, bottom-left origin
        CGRect rect = CGRectMake(box.origin.x, 1.0 - box.origin.y - box.size.height,
                                 box.size.width, box.size.height);
        [lines addObject:[@{@"text": text, @"rect": [NSValue valueWithCGRect:rect]} mutableCopy]];
    }
    [lines sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        CGRect ra = [a[@"rect"] CGRectValue];
        CGRect rb = [b[@"rect"] CGRectValue];
        if (fabs(ra.origin.y - rb.origin.y) > 0.005) {
            return ra.origin.y < rb.origin.y ? NSOrderedAscending : NSOrderedDescending;
        }
        return ra.origin.x < rb.origin.x ? NSOrderedAscending : NSOrderedDescending;
    }];

    NSString *joiner = ([sourceLanguage isEqualToString:@"ja"] ||
                        [sourceLanguage isEqualToString:@"zh"]) ? @"" : @" ";
    NSMutableArray<NSMutableDictionary *> *blocks = [NSMutableArray array];
    for (NSMutableDictionary *line in lines) {
        CGRect lineRect = [line[@"rect"] CGRectValue];
        NSMutableDictionary *target = nil;
        for (NSMutableDictionary *block in blocks) {
            CGRect blockRect = [block[@"rect"] CGRectValue];
            CGFloat overlapX = MIN(CGRectGetMaxX(blockRect), CGRectGetMaxX(lineRect)) -
                               MAX(CGRectGetMinX(blockRect), CGRectGetMinX(lineRect));
            CGFloat narrower = MIN(blockRect.size.width, lineRect.size.width);
            CGFloat gapY = lineRect.origin.y - CGRectGetMaxY(blockRect);
            CGFloat lineHeight = MAX(blockRect.size.height, lineRect.size.height);
            if (narrower > 0 && overlapX > narrower * 0.3 &&
                gapY > -lineHeight * 0.5 && gapY < lineHeight * 0.9) {
                target = block;
                break;
            }
        }
        if (target != nil) {
            target[@"text"] = [target[@"text"] stringByAppendingFormat:@"%@%@", joiner, line[@"text"]];
            target[@"rect"] = [NSValue valueWithCGRect:CGRectUnion([target[@"rect"] CGRectValue],
                                                                   lineRect)];
        } else {
            [blocks addObject:line];
        }
    }
    return blocks;
}

#pragma mark - Translation (MyMemory free API)

static NSString *COURLEncode(NSString *text)
{
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"-._~"];
    return [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

/// Translates one block in place (sets @"translated" / @"error").
/// Calls done exactly once, on an arbitrary queue.
static void COTranslateBlock(NSMutableDictionary *block, NSString *sourceLanguage,
                             dispatch_block_t done)
{
    NSString *text = block[@"text"];
    if ([sourceLanguage isEqualToString:@"ja"] || text.length == 0) {
        block[@"translated"] = text;
        done();
        return;
    }
    // MyMemory rejects very long queries; a speech bubble is far below
    // this, so truncation only guards pathological OCR output.
    NSString *query = text.length > 450 ? [text substringToIndex:450] : text;
    NSString *urlString = [NSString stringWithFormat:
        @"https://api.mymemory.translated.net/get?q=%@&langpair=%@|ja",
        COURLEncode(query), sourceLanguage];
    NSURL *url = [NSURL URLWithString:urlString];
    if (url == nil) {
        block[@"translated"] = text;
        block[@"error"] = @"翻訳URLを作れませんでした";
        done();
        return;
    }
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithURL:url
      completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *translated = nil;
        NSString *failure = nil;
        if (error != nil || data == nil) {
            failure = error.localizedDescription ?: @"通信に失敗しました";
        } else {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSDictionary *json = [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
            NSInteger status = [json[@"responseStatus"] integerValue];
            NSDictionary *responseData =
                [json[@"responseData"] isKindOfClass:[NSDictionary class]]
                    ? json[@"responseData"] : @{};
            NSString *candidate = responseData[@"translatedText"];
            if (status == 200 && [candidate isKindOfClass:[NSString class]] &&
                candidate.length > 0) {
                translated = candidate;
            } else if (status == 429) {
                failure = @"無料枠の上限に達しました（MyMemory）";
            } else {
                failure = [NSString stringWithFormat:@"翻訳APIエラー (%ld)", (long)status];
            }
        }
        @synchronized (block) {
            block[@"translated"] = translated ?: text;
            if (failure != nil) {
                block[@"error"] = failure;
            }
        }
        done();
    }];
    [task resume];
}

+ (void)recognizeAndTranslateImage:(UIImage *)image
                  imageOrientation:(CGImagePropertyOrientation)imageOrientation
                    sourceLanguage:(NSString *)sourceLanguage
                        completion:(COTranslateCompletion)completion
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        // First language decides the script model; do not let Vision
        // guess, it picks wrong for Japanese.
        request.recognitionLanguages = @[COVisionLanguage(sourceLanguage)];
        request.usesLanguageCorrection = NO;

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc]
            initWithCGImage:image.CGImage orientation:imageOrientation options:@{}];
        NSError *error = nil;
        BOOL ok = [handler performRequests:@[request] error:&error];
        if (!ok) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@[], [NSString stringWithFormat:@"OCRに失敗しました: %@",
                                 error.localizedDescription ?: @"不明なエラー"]);
            });
            return;
        }

        NSMutableArray<NSMutableDictionary *> *blocks =
            COGroupObservations(request.results ?: @[], sourceLanguage);
        if (blocks.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@[], @"文字が見つかりませんでした");
            });
            return;
        }
        // Cap requests to the free API; keep reading order.
        if (blocks.count > 20) {
            [blocks removeObjectsInRange:NSMakeRange(20, blocks.count - 20)];
        }

        dispatch_group_t group = dispatch_group_create();
        for (NSMutableDictionary *block in blocks) {
            dispatch_group_enter(group);
            COTranslateBlock(block, sourceLanguage, ^{
                dispatch_group_leave(group);
            });
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            completion([blocks copy], nil);
        });
    });
}

@end
