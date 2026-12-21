//
//  HUDRootViewController.mm
//  ScreenTranslate
//
//  Floating translate button + translation boxes for the HUD process.
//  The resident-window mechanism (root HUD process, accessibility
//  window hosting, HID touch injection, orientation observation,
//  lock-state and app-deletion handling) follows TrollSpeed by
//  Lessica (MIT License).
//

#import <notify.h>
#import <objc/runtime.h>

#import "COStore.h"
#import "COScreenTranslate.h"
#import "HUDRootViewController.h"

#import "FBSOrientationUpdate.h"
#import "FBSOrientationObserver.h"
#import "UIApplication+Private.h"
#import "LSApplicationProxy.h"
#import "LSApplicationWorkspace.h"
#import "SpringBoardServices.h"

#define NOTIFY_UI_LOCKSTATE    "com.apple.springboard.lockstate"
#define NOTIFY_LS_APP_CHANGED  "com.apple.LaunchServices.ApplicationsChanged"

static void LaunchServicesApplicationStateChanged
(CFNotificationCenterRef center,
 void *observer,
 CFStringRef name,
 const void *object,
 CFDictionaryRef userInfo)
{
    /* Application installed or uninstalled: exit if we were deleted. */
    BOOL isAppInstalled = NO;
    for (LSApplicationProxy *app in [[objc_getClass("LSApplicationWorkspace") defaultWorkspace] allApplications])
    {
        if ([app.applicationIdentifier isEqualToString:@"app.screentranslate.troll"])
        {
            isAppInstalled = YES;
            break;
        }
    }
    if (!isAppInstalled)
    {
        [[UIApplication sharedApplication] terminateWithSuccess];
    }
}

@interface HUDRootViewController ()
- (void)applyLockState:(BOOL)isLocked;
@end

static void SpringBoardLockStatusChanged
(CFNotificationCenterRef center,
 void *observer,
 CFStringRef name,
 const void *object,
 CFDictionaryRef userInfo)
{
    HUDRootViewController *rootViewController = (__bridge HUDRootViewController *)observer;
    mach_port_t sbsPort = SBSSpringBoardServerPort();
    if (sbsPort == MACH_PORT_NULL)
        return;
    BOOL isLocked;
    BOOL isPasscodeSet;
    SBGetScreenLockStatus(sbsPort, &isLocked, &isPasscodeSet);
    dispatch_async(dispatch_get_main_queue(), ^{
        [rootViewController applyLockState:isLocked];
    });
}

/// Root view: only the translate button receives touches; everything
/// else falls through to the app underneath.
@interface COHUDRootView : UIView
@property (nonatomic, weak) UIView *translateButton;
@end

@implementation COHUDRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.translateButton != nil && !self.translateButton.hidden) {
        CGPoint inButton = [self convertPoint:point toView:self.translateButton];
        // Slightly generous hit area around the round button.
        CGRect hitRect = CGRectInset(self.translateButton.bounds, -6, -6);
        if (CGRectContainsPoint(hitRect, inButton)) {
            return self.translateButton;
        }
    }
    return nil;
}
@end

@implementation HUDRootViewController {
    COHUDRootView *_rootView;
    FBSOrientationObserver *_orientationObserver;
    UIInterfaceOrientation _orientation;
    NSDictionary *_settings;
    BOOL _isLocked;
    UIButton *_translateButton;
    UIView *_translationBoxesView;
    UILabel *_translateStatusLabel;
    BOOL _translateBusy;
    BOOL _isDraggingButton;
    CGFloat _pinchStartSize;
}

+ (BOOL)passthroughMode
{
    // The translate button must always be tappable, so the HUD window
    // never ignores hit-testing as a whole. Touches outside the button
    // fall through via COHUDRootView hitTest returning nil.
    return NO;
}

- (void)resetLoopTimer
{
    // No periodic work: fully event-driven (low power).
}

- (void)stopLoopTimer
{
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _orientation = UIInterfaceOrientationPortrait;
        [self registerNotifications];
        _orientationObserver = [[objc_getClass("FBSOrientationObserver") alloc] init];
        __weak HUDRootViewController *weakSelf = self;
        [_orientationObserver setHandler:^(FBSOrientationUpdate *orientationUpdate) {
            HUDRootViewController *strongSelf = weakSelf;
            dispatch_async(dispatch_get_main_queue(), ^{
                [strongSelf updateOrientation:(UIInterfaceOrientation)orientationUpdate.orientation
                        animateWithDuration:orientationUpdate.duration];
            });
        }];
    }
    return self;
}

- (void)dealloc
{
    [_orientationObserver invalidate];
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                            (__bridge const void *)self);
}

- (void)registerNotifications
{
    int token;
    __weak HUDRootViewController *weakSelf = self;
    notify_register_dispatch(NOTIFY_RELOAD_HUD, &token, dispatch_get_main_queue(), ^(int t) {
        [weakSelf reloadSettings];
    });

    CFNotificationCenterRef darwinCenter = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(darwinCenter,
                                    (__bridge const void *)self,
                                    LaunchServicesApplicationStateChanged,
                                    CFSTR(NOTIFY_LS_APP_CHANGED),
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
    CFNotificationCenterAddObserver(darwinCenter,
                                    (__bridge const void *)self,
                                    SpringBoardLockStatusChanged,
                                    CFSTR(NOTIFY_UI_LOCKSTATE),
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
}

- (void)loadView
{
    _rootView = [[COHUDRootView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    _rootView.backgroundColor = [UIColor clearColor];
    _rootView.opaque = NO;
    self.view = _rootView;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    // Translation result boxes: display only, never eat touches.
    _translationBoxesView = [[UIView alloc] initWithFrame:_rootView.bounds];
    _translationBoxesView.backgroundColor = [UIColor clearColor];
    _translationBoxesView.opaque = NO;
    _translationBoxesView.userInteractionEnabled = NO;
    _translationBoxesView.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_rootView addSubview:_translationBoxesView];

    _translateStatusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _translateStatusLabel.numberOfLines = 0;
    _translateStatusLabel.textAlignment = NSTextAlignmentCenter;
    _translateStatusLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _translateStatusLabel.textColor = [UIColor whiteColor];
    _translateStatusLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.75];
    _translateStatusLabel.layer.cornerRadius = 12;
    _translateStatusLabel.layer.masksToBounds = YES;
    _translateStatusLabel.userInteractionEnabled = NO;
    _translateStatusLabel.hidden = YES;
    [_rootView addSubview:_translateStatusLabel];

    _translateButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _translateButton.backgroundColor =
        [[UIColor systemBlueColor] colorWithAlphaComponent:0.88];
    _translateButton.layer.shadowColor = [UIColor blackColor].CGColor;
    _translateButton.layer.shadowOpacity = 0.35;
    _translateButton.layer.shadowRadius = 4;
    _translateButton.layer.shadowOffset = CGSizeMake(0, 2);
    [_translateButton setTitle:@"訳" forState:UIControlStateNormal];
    [_translateButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _translateButton.hidden = YES;
    // Real UIButton target-action for tap; pan recognizer for drag
    // (a drag naturally cancels the button's touch-up-inside), pinch
    // recognizer for resizing.
    [_translateButton addTarget:self
                         action:@selector(translateButtonTapped)
               forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *buttonPan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(translateButtonPanned:)];
    buttonPan.minimumNumberOfTouches = 1;
    buttonPan.maximumNumberOfTouches = 1;
    [_translateButton addGestureRecognizer:buttonPan];
    UIPinchGestureRecognizer *buttonPinch =
        [[UIPinchGestureRecognizer alloc] initWithTarget:self
                                                  action:@selector(translateButtonPinched:)];
    [_translateButton addGestureRecognizer:buttonPinch];
    [_rootView addSubview:_translateButton];
    _rootView.translateButton = _translateButton;

    [self reloadSettings];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    notify_post(NOTIFY_LAUNCHED_HUD);
}

#pragma mark - Settings

- (void)reloadSettings
{
    _settings = COLoadSettings();
    if (![_settings[COSettingsKeyTranslateEnabled] boolValue]) {
        [self clearTranslationBoxes];
    }
    [self applyLayout];
}

- (CGFloat)buttonSize
{
    CGFloat size = [_settings[COSettingsKeyTranslateButtonSize] doubleValue];
    return MAX(36, MIN(96, size > 0 ? size : 56));
}

- (void)applyLayout
{
    if (_translateButton == nil) {
        return;
    }
    BOOL translateEnabled = [_settings[COSettingsKeyTranslateEnabled] boolValue];
    _translateButton.hidden = !translateEnabled || _isLocked;

    CGFloat size = [self buttonSize];
    CGPoint center = _translateButton.center;
    _translateButton.bounds = CGRectMake(0, 0, size, size);
    _translateButton.layer.cornerRadius = size / 2;
    _translateButton.titleLabel.font =
        [UIFont systemFontOfSize:MAX(14, size * 0.38) weight:UIFontWeightBold];
    if (!_isDraggingButton) {
        CGRect bounds = self.view.bounds;
        center = CGPointMake(
            [_settings[COSettingsKeyTranslateButtonXRatio] doubleValue] *
                CGRectGetWidth(bounds),
            [_settings[COSettingsKeyTranslateButtonYRatio] doubleValue] *
                CGRectGetHeight(bounds));
    }
    _translateButton.center = center;
    if (_isLocked) {
        [self clearTranslationBoxes];
    }
}

- (void)applyLockState:(BOOL)isLocked
{
    _isLocked = isLocked;
    [self applyLayout];
}

- (void)saveButtonPositionAndSize
{
    CGRect bounds = self.view.bounds;
    if (CGRectGetWidth(bounds) <= 0 || CGRectGetHeight(bounds) <= 0) {
        return;
    }
    NSMutableDictionary *settings = COLoadSettings();
    settings[COSettingsKeyTranslateButtonXRatio] =
        @(_translateButton.center.x / CGRectGetWidth(bounds));
    settings[COSettingsKeyTranslateButtonYRatio] =
        @(_translateButton.center.y / CGRectGetHeight(bounds));
    settings[COSettingsKeyTranslateButtonSize] = @([self buttonSize]);
    _settings = [settings copy];
    COSaveSettings(settings, NOTIFY_RELOAD_APP);
}

#pragma mark - Button gestures

- (void)translateButtonPanned:(UIPanGestureRecognizer *)sender
{
    CGPoint location = [sender locationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        _isDraggingButton = YES;
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        CGRect bounds = self.view.bounds;
        CGFloat half = [self buttonSize] / 2;
        _translateButton.center = CGPointMake(
            MAX(half, MIN(CGRectGetWidth(bounds) - half, location.x)),
            MAX(half, MIN(CGRectGetHeight(bounds) - half, location.y)));
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        _isDraggingButton = NO;
        [self saveButtonPositionAndSize];
    }
}

- (void)translateButtonPinched:(UIPinchGestureRecognizer *)sender
{
    if (sender.state == UIGestureRecognizerStateBegan) {
        _pinchStartSize = [self buttonSize];
        _isDraggingButton = YES;
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        CGFloat size = MAX(36, MIN(96, _pinchStartSize * sender.scale));
        NSMutableDictionary *settings = [_settings mutableCopy];
        settings[COSettingsKeyTranslateButtonSize] = @(size);
        _settings = [settings copy];
        [self applyLayout];
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        _isDraggingButton = NO;
        [self saveButtonPositionAndSize];
    }
}

#pragma mark - Screen translation

- (void)clearTranslationBoxes
{
    for (UIView *subview in [_translationBoxesView.subviews copy]) {
        [subview removeFromSuperview];
    }
}

- (BOOL)hasTranslationBoxes
{
    return _translationBoxesView.subviews.count > 0;
}

- (void)showTranslateStatus:(NSString *)text autoHide:(BOOL)autoHide
{
    _translateStatusLabel.text = text;
    CGRect bounds = self.view.bounds;
    CGFloat width = MIN(CGRectGetWidth(bounds) - 48, 340);
    CGSize fit = [_translateStatusLabel sizeThatFits:CGSizeMake(width - 24, CGFLOAT_MAX)];
    _translateStatusLabel.frame = CGRectMake((CGRectGetWidth(bounds) - width) / 2,
                                             CGRectGetHeight(bounds) * 0.42,
                                             width, fit.height + 20);
    _translateStatusLabel.hidden = NO;
    [_rootView bringSubviewToFront:_translateStatusLabel];
    [_rootView bringSubviewToFront:_translateButton];
    if (autoHide) {
        __weak HUDRootViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf != nil && !strongSelf->_translateBusy) {
                strongSelf->_translateStatusLabel.hidden = YES;
            }
        });
    }
}

- (void)translateButtonTapped
{
    if (_translateBusy) {
        return;
    }
    if ([self hasTranslationBoxes]) {
        [self clearTranslationBoxes];
        _translateStatusLabel.hidden = YES;
        return;
    }
    _translateBusy = YES;
    [self clearTranslationBoxes];
    _translateStatusLabel.hidden = YES;

    // Hide everything of ours so it is not in the capture, then give
    // the compositor a moment to present a clean frame.
    _translateButton.hidden = YES;
    _translationBoxesView.hidden = YES;

    NSString *sourceLanguage = _settings[COSettingsKeyTranslateSourceLang] ?: @"en";
    CGImagePropertyOrientation imageOrientation = kCGImagePropertyOrientationUp;
    switch (_orientation) {
        case UIInterfaceOrientationLandscapeLeft:
            imageOrientation = kCGImagePropertyOrientationRight;
            break;
        case UIInterfaceOrientationLandscapeRight:
            imageOrientation = kCGImagePropertyOrientationLeft;
            break;
        case UIInterfaceOrientationPortraitUpsideDown:
            imageOrientation = kCGImagePropertyOrientationDown;
            break;
        default:
            break;
    }

    __weak HUDRootViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *captureError = nil;
        UIImage *image = [COScreenTranslate captureScreenImageWithError:&captureError];
        dispatch_async(dispatch_get_main_queue(), ^{
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf->_translationBoxesView.hidden = NO;
            [strongSelf applyLayout]; // restores button visibility/position
            if (image == nil) {
                strongSelf->_translateBusy = NO;
                [strongSelf showTranslateStatus:
                    [NSString stringWithFormat:@"キャプチャ失敗\n%@",
                     captureError ?: @"不明なエラー"]
                                       autoHide:YES];
                return;
            }
            [strongSelf showTranslateStatus:@"翻訳中…" autoHide:NO];
            [COScreenTranslate recognizeAndTranslateImage:image
                                         imageOrientation:imageOrientation
                                           sourceLanguage:sourceLanguage
                                               completion:^(NSArray<COTextBlock *> *blocks,
                                                            NSString *errorMessage) {
                HUDRootViewController *innerSelf = weakSelf;
                if (innerSelf == nil) {
                    return;
                }
                innerSelf->_translateBusy = NO;
                if (blocks.count == 0) {
                    [innerSelf showTranslateStatus:errorMessage ?: @"文字が見つかりませんでした"
                                          autoHide:YES];
                    return;
                }
                innerSelf->_translateStatusLabel.hidden = YES;
                [innerSelf showTranslationBlocks:blocks];
            }];
        });
    });
}

- (void)showTranslationBlocks:(NSArray<COTextBlock *> *)blocks
{
    [self clearTranslationBoxes];
    CGRect bounds = self.view.bounds;
    NSString *firstError = nil;
    for (COTextBlock *block in blocks) {
        CGRect normalized = [block[@"rect"] CGRectValue];
        CGRect frame = CGRectMake(normalized.origin.x * CGRectGetWidth(bounds) - 3,
                                  normalized.origin.y * CGRectGetHeight(bounds) - 2,
                                  normalized.size.width * CGRectGetWidth(bounds) + 6,
                                  normalized.size.height * CGRectGetHeight(bounds) + 4);
        frame.size.height = MAX(frame.size.height, 20);
        frame.origin.x = MAX(2, MIN(frame.origin.x, CGRectGetWidth(bounds) - frame.size.width - 2));
        frame.origin.y = MAX(2, MIN(frame.origin.y, CGRectGetHeight(bounds) - frame.size.height - 2));

        UILabel *label = [[UILabel alloc] initWithFrame:frame];
        label.text = block[@"translated"] ?: block[@"text"];
        label.numberOfLines = 0;
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
        label.layer.cornerRadius = 6;
        label.layer.masksToBounds = YES;
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.45;
        CGFloat fontSize = frame.size.height < 34 ? 11 : 13;
        label.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
        [_translationBoxesView addSubview:label];

        if (firstError == nil && block[@"error"] != nil) {
            firstError = block[@"error"];
        }
    }
    [_rootView bringSubviewToFront:_translationBoxesView];
    [_rootView bringSubviewToFront:_translateButton];
    if (firstError != nil) {
        [self showTranslateStatus:[NSString stringWithFormat:@"一部翻訳できませんでした\n%@",
                                   firstError]
                         autoHide:YES];
    }
}

#pragma mark - Orientation (adapted from TrollSpeed)

static inline CGFloat COOrientationAngle(UIInterfaceOrientation orientation)
{
    switch (orientation) {
        case UIInterfaceOrientationPortraitUpsideDown:
            return M_PI;
        case UIInterfaceOrientationLandscapeLeft:
            return -M_PI_2;
        case UIInterfaceOrientationLandscapeRight:
            return M_PI_2;
        default:
            return 0;
    }
}

static inline CGRect COOrientationBounds(UIInterfaceOrientation orientation, CGRect bounds)
{
    switch (orientation) {
        case UIInterfaceOrientationLandscapeLeft:
        case UIInterfaceOrientationLandscapeRight:
            return CGRectMake(0, 0, bounds.size.height, bounds.size.width);
        default:
            return bounds;
    }
}

- (void)updateOrientation:(UIInterfaceOrientation)orientation animateWithDuration:(NSTimeInterval)duration
{
    if (orientation == UIInterfaceOrientationUnknown || orientation == _orientation) {
        return;
    }
    _orientation = orientation;

    CGRect bounds = COOrientationBounds(orientation, [UIScreen mainScreen].bounds);
    [self.view setHidden:YES];
    [self.view setBounds:bounds];
    [self applyLayout];

    __weak HUDRootViewController *weakSelf = self;
    [UIView animateWithDuration:duration animations:^{
        [weakSelf.view setTransform:CGAffineTransformMakeRotation(COOrientationAngle(orientation))];
    } completion:^(BOOL finished) {
        [weakSelf.view setHidden:NO];
    }];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskPortrait;
}

@end
