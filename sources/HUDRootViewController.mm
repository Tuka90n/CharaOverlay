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
@property (nonatomic, assign) BOOL touchThrough;
@end

@implementation COHUDRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.touchThrough || self.characterView == nil || self.characterView.hidden) {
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
