//
//  COScreenTranslate.h
//  ScreenTranslate
//
//  Screen capture + OCR + translation pipeline for the HUD process.
//  New code for ScreenTranslate; not part of TrollSpeed.
//
//  Capture uses the private CARenderServerRenderDisplay API with an
//  IOSurface (requires the com.apple.QuartzCore.global-capture
//  entitlement, which TrollStore lets us keep). OCR is Vision
//  (on-device). Translation is the MyMemory free API; only the OCR'd
//  text is sent, never the screenshot.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// One recognized text block.
///   @"text"       original text (NSString)
///   @"translated" translated text, or the original on failure
///   @"rect"       NSValue-wrapped CGRect, normalized 0..1 in the
///                 captured image, origin at the TOP-left
///   @"error"      (optional) NSString describing a translation failure
typedef NSDictionary<NSString *, id> COTextBlock;

/// Called on the main queue. On failure blocks is empty and
/// errorMessage describes what happened (for on-screen diagnostics).
typedef void (^COTranslateCompletion)(NSArray<COTextBlock *> *blocks,
                                      NSString * _Nullable errorMessage);

@interface COScreenTranslate : NSObject

/// Synchronously captures the whole screen at native resolution.
/// The caller must hide its own overlay UI first (and give the
/// compositor a moment, ~120ms) or it will be in the shot.
/// Returns nil and fills *errorMessage on failure.
/// Safe to call from a background queue.
+ (UIImage * _Nullable)captureScreenImageWithError:(NSString * _Nullable * _Nullable)errorMessage;

/// OCRs the image (Vision, accurate) in sourceLanguage
/// (@"en" / @"ja" / @"zh" / @"ko"), groups nearby lines into blocks,
/// translates each block to Japanese via MyMemory, and calls
/// completion on the main queue. imageOrientation tells Vision how
/// the captured pixels are rotated relative to upright.
+ (void)recognizeAndTranslateImage:(UIImage *)image
                  imageOrientation:(CGImagePropertyOrientation)imageOrientation
                    sourceLanguage:(NSString *)sourceLanguage
                        completion:(COTranslateCompletion)completion;

@end

NS_ASSUME_NONNULL_END
