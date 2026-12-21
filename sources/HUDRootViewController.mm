//
//  HUDRootViewController.mm
//  CharaOverlay
//
//  Character overlay content for the HUD process. The resident-window
//  mechanism (root HUD process, accessibility window hosting, HID touch
//  injection, orientation observation, lock-state and app-deletion
//  handling) follows TrollSpeed by Lessica (MIT License); the speed
//  label content is replaced with a transparent-PNG character view.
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

static BOOL COCachedTouchThrough = NO;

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
        if ([app.applicationIdentifier isEqualToString:@"app.charaoverlay.troll"])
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

/// Root view: only the character rect receives touches; everything else
/// falls through to the app underneath.
@interface COHUDRootView : UIView
@property (nonatomic, weak) UIView *characterView;
@property (nonatomic, weak) UIView *translateButton;
@property (nonatomic, assign) BOOL touchThrough;
@end

@implementation COHUDRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    // In touch-through mode the whole HUD window ignores hit-testing
    // (see HUDMainWindow), so the translate button cannot be tapped
    // either; that is a known limitation, not a bug.
    if (self.touchThrough) {
        return nil;
    }
    if (self.translateButton != nil && !self.translateButton.hidden) {
        CGPoint inButton = [self convertPoint:point toView:self.translateButton];
        if (CGRectContainsPoint(self.translateButton.bounds, inButton)) {
            return self.translateButton;
        }
    }
    if (self.characterView == nil || self.characterView.hidden) {
        return nil;
    }
    CGPoint inCharacter = [self convertPoint:point toView:self.characterView];
    if (CGRectContainsPoint(self.characterView.bounds, inCharacter)) {
        return self.characterView;
    }
    return nil;
}
@end

@implementation HUDRootViewController {
    COHUDRootView *_rootView;
    UIView *_characterView;
    UIImageView *_imageView;
    UILabel *_placeholderLabel;
    UIPanGestureRecognizer *_panGestureRecognizer;
    FBSOrientationObserver *_orientationObserver;
    UIInterfaceOrientation _orientation;
    NSDictionary *_settings;
    NSString *_loadedCharacterID;
    NSDate *_loadedImageModified;
    BOOL _isLocked;
    BOOL _isDragging;
    UIButton *_translateButton;
    UIView *_translationBoxesView;
    UILabel *_translateStatusLabel;
    BOOL _translateBusy;
    BOOL _isDraggingButton;
    CGPoint _buttonPanStart;
    NSTimeInterval _buttonPanStartTime;
}

+ (BOOL)passthroughMode
{
    // Read the shared settings file directly (upstream TrollSpeed does
    // the same): _ignoresHitTest may be queried outside the reload
    // notification path, and a stale cached value breaks touch-through.
    static NSDate *lastModified = nil;
    static BOOL cached = NO;
    NSString *path = COSettingsFilePath();
    NSDate *modified = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    if (modified != nil && ![modified isEqualToDate:lastModified ?: [NSDate distantPast]]) {
        lastModified = modified;
        NSDictionary *settings = [NSDictionary dictionaryWithContentsOfFile:path];
        cached = [settings[COSettingsKeyTouchThrough] boolValue];
        COCachedTouchThrough = cached;
    }
    return cached;
}

- (void)resetLoopTimer
{
    // No periodic work: the overlay is fully event-driven (low power).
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

    _characterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 180, 180)];
    _characterView.backgroundColor = [UIColor clearColor];
    _characterView.opaque = NO;
    _characterView.userInteractionEnabled = YES;
    [_rootView addSubview:_characterView];
    _rootView.characterView = _characterView;

    _imageView = [[UIImageView alloc] initWithFrame:_characterView.bounds];
    _imageView.contentMode = UIViewContentModeScaleAspectFit;
    _imageView.backgroundColor = [UIColor clearColor];
    _imageView.opaque = NO;
    _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_characterView addSubview:_imageView];

    _placeholderLabel = [[UILabel alloc] initWithFrame:_characterView.bounds];
    _placeholderLabel.text = @"キャラ未登録\n設定アプリで\nPNGを登録してね";
    _placeholderLabel.numberOfLines = 0;
    _placeholderLabel.textAlignment = NSTextAlignmentCenter;
    _placeholderLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _placeholderLabel.textColor = [UIColor whiteColor];
    _placeholderLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    _placeholderLabel.layer.cornerRadius = 16;
    _placeholderLabel.layer.masksToBounds = YES;
    _placeholderLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_characterView addSubview:_placeholderLabel];

    _panGestureRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                    action:@selector(panGestureRecognized:)];
    _panGestureRecognizer.minimumNumberOfTouches = 1;
    _panGestureRecognizer.maximumNumberOfTouches = 1;
    [_characterView addGestureRecognizer:_panGestureRecognizer];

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
    _translateButton.frame = CGRectMake(0, 0, 52, 52);
    _translateButton.backgroundColor =
        [[UIColor systemBlueColor] colorWithAlphaComponent:0.88];
    _translateButton.layer.cornerRadius = 26;
    _translateButton.layer.shadowColor = [UIColor blackColor].CGColor;
    _translateButton.layer.shadowOpacity = 0.35;
    _translateButton.layer.shadowRadius = 4;
    _translateButton.layer.shadowOffset = CGSizeMake(0, 2);
    [_translateButton setTitle:@"訳" forState:UIControlStateNormal];
    [_translateButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _translateButton.titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    _translateButton.hidden = YES;
    // One pan recognizer handles both tap (small movement) and drag,
    // because touches arrive via HID synthesis, not normal delivery.
    UIPanGestureRecognizer *buttonPan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(translateButtonPanned:)];
    buttonPan.minimumNumberOfTouches = 1;
    buttonPan.maximumNumberOfTouches = 1;
    [_translateButton addGestureRecognizer:buttonPan];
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

- (NSDictionary *)selectedCharacter
{
    NSString *selectedID = _settings[COSettingsKeySelectedCharacterID];
    for (NSDictionary *character in _settings[COSettingsKeyCharacters]) {
        if ([character[@"id"] isEqualToString:selectedID]) {
            return character;
        }
    }
    return [_settings[COSettingsKeyCharacters] firstObject];
}

- (void)reloadSettings
{
    _settings = COLoadSettings();

    BOOL touchThrough = [_settings[COSettingsKeyTouchThrough] boolValue];
    COCachedTouchThrough = touchThrough;
    _rootView.touchThrough = touchThrough;

    // Reload the image only when the character or its file changed, so
    // slider drags in the settings app stay cheap in this process.
    NSDictionary *character = [self selectedCharacter];
    NSString *characterID = character[@"id"] ?: @"";
    NSString *imagePath = COImagePathForCharacter(character);
    NSDate *modified = nil;
    if (imagePath != nil) {
        modified = [[NSFileManager defaultManager] attributesOfItemAtPath:imagePath error:nil][NSFileModificationDate];
    }
    if (![characterID isEqualToString:_loadedCharacterID ?: @""] ||
        (modified != nil && ![modified isEqualToDate:_loadedImageModified ?: [NSDate distantPast]]))
    {
        _loadedCharacterID = [characterID copy];
        _loadedImageModified = modified;
        UIImage *image = (imagePath != nil) ? COLoadImageAtPath(imagePath, 1024) : nil;
        _imageView.image = image;
        _placeholderLabel.hidden = (image != nil);
    }

    if (![_settings[COSettingsKeyTranslateEnabled] boolValue]) {
        [self clearTranslationBoxes];
    }

    [self applyLayout];
}

- (void)applyLayout
{
    if (_characterView == nil) {
        return;
    }
    BOOL visible = [_settings[COSettingsKeyVisible] boolValue];
    _characterView.hidden = !visible || _isLocked;

    CGFloat width = MAX(40, MIN(600, [_settings[COSettingsKeySizePoints] doubleValue]));
    CGFloat aspect = 1.0;
    if (_imageView.image != nil && _imageView.image.size.width > 0) {
        aspect = _imageView.image.size.height / _imageView.image.size.width;
    }
    CGFloat height = width * aspect;

    _characterView.alpha = MAX(0.1, MIN(1.0, [_settings[COSettingsKeyOpacity] doubleValue]));

    if (!_isDragging) {
        CGRect bounds = self.view.bounds;
        CGFloat centerX = [_settings[COSettingsKeyCenterXRatio] doubleValue] * CGRectGetWidth(bounds);
        CGFloat centerY = [_settings[COSettingsKeyCenterYRatio] doubleValue] * CGRectGetHeight(bounds);
        _characterView.bounds = CGRectMake(0, 0, width, height);
        _characterView.center = CGPointMake(centerX, centerY);
    } else {
        CGPoint center = _characterView.center;
        _characterView.bounds = CGRectMake(0, 0, width, height);
        _characterView.center = center;
    }

    BOOL translateEnabled = [_settings[COSettingsKeyTranslateEnabled] boolValue];
    _translateButton.hidden = !translateEnabled || _isLocked;
    if (!_isDraggingButton) {
        CGRect bounds = self.view.bounds;
        CGFloat buttonX = [_settings[COSettingsKeyTranslateButtonXRatio] doubleValue] *
                          CGRectGetWidth(bounds);
        CGFloat buttonY = [_settings[COSettingsKeyTranslateButtonYRatio] doubleValue] *
                          CGRectGetHeight(bounds);
        _translateButton.center = CGPointMake(buttonX, buttonY);
    }
    if (_isLocked) {
        [self clearTranslationBoxes];
    }
}

- (void)applyLockState:(BOOL)isLocked
{
    _isLocked = isLocked;
    [self applyLayout];
}

#pragma mark - Drag

- (void)panGestureRecognized:(UIPanGestureRecognizer *)sender
{
    CGPoint translation = [sender translationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        _isDragging = YES;
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        CGPoint center = _characterView.center;
        center.x += translation.x;
        center.y += translation.y;
        CGRect bounds = self.view.bounds;
        center.x = MAX(0, MIN(CGRectGetWidth(bounds), center.x));
        center.y = MAX(0, MIN(CGRectGetHeight(bounds), center.y));
        _characterView.center = center;
        [sender setTranslation:CGPointZero inView:self.view];
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        _isDragging = NO;
        CGRect bounds = self.view.bounds;
        if (CGRectGetWidth(bounds) > 0 && CGRectGetHeight(bounds) > 0) {
            NSMutableDictionary *settings = COLoadSettings();
            settings[COSettingsKeyCenterXRatio] = @(_characterView.center.x / CGRectGetWidth(bounds));
            settings[COSettingsKeyCenterYRatio] = @(_characterView.center.y / CGRectGetHeight(bounds));
            _settings = [settings copy];
            COSaveSettings(settings, NOTIFY_RELOAD_APP);
        }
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

- (void)translateButtonPanned:(UIPanGestureRecognizer *)sender
{
    CGPoint location = [sender locationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        _buttonPanStart = location;
        _buttonPanStartTime = [NSDate timeIntervalSinceReferenceDate];
        _isDraggingButton = NO;
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        if (hypot(location.x - _buttonPanStart.x, location.y - _buttonPanStart.y) > 8) {
            _isDraggingButton = YES;
        }
        if (_isDraggingButton) {
            CGRect bounds = self.view.bounds;
            _translateButton.center = CGPointMake(
                MAX(26, MIN(CGRectGetWidth(bounds) - 26, location.x)),
                MAX(26, MIN(CGRectGetHeight(bounds) - 26, location.y)));
        }
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        NSTimeInterval duration = [NSDate timeIntervalSinceReferenceDate] - _buttonPanStartTime;
        BOOL wasDrag = _isDraggingButton;
        _isDraggingButton = NO;
        if (wasDrag) {
            CGRect bounds = self.view.bounds;
            if (CGRectGetWidth(bounds) > 0 && CGRectGetHeight(bounds) > 0) {
                NSMutableDictionary *settings = COLoadSettings();
                settings[COSettingsKeyTranslateButtonXRatio] =
                    @(_translateButton.center.x / CGRectGetWidth(bounds));
                settings[COSettingsKeyTranslateButtonYRatio] =
                    @(_translateButton.center.y / CGRectGetHeight(bounds));
                _settings = [settings copy];
                COSaveSettings(settings, NOTIFY_RELOAD_APP);
            }
        } else if (duration < 0.6) {
            [self translateButtonTapped];
        }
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
    BOOL characterWasHidden = _characterView.hidden;
    _characterView.hidden = YES;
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
            strongSelf->_characterView.hidden = characterWasHidden;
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
        // Some blocks fell back to the original text; say why, briefly.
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
