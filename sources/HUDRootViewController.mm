//
//  HUDRootViewController.mm
//  CharaOverlay2
//
//  Character overlay content for the HUD process. The resident-window
//  mechanism (root HUD process, accessibility window hosting, HID touch
//  injection, orientation observation, lock-state and app-deletion
//  handling) follows TrollSpeed by Lessica (MIT License); the speed
//  label content is replaced with a transparent-PNG character view.
//

#import <notify.h>
#import <objc/runtime.h>
#import <ImageIO/ImageIO.h>
#import "COFramePolicy.h"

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
        if ([app.applicationIdentifier isEqualToString:@"app.charaoverlay2.troll"])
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
- (BOOL)querySystemLockState:(BOOL *)outLocked;
- (void)refreshLockStateFromSystem;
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

/// Immutable frame times and an ImageIO source. Decode operations run on the
/// shared serial queue; there is deliberately no native-size decoded-frame array.
@interface COFrameMedia : NSObject {
@public
    COFrameTimeline times;
}
- (instancetype)initWithPath:(NSString *)path animated:(BOOL)animated;
- (UIImage *)frameAt:(NSUInteger)index;
@end

@implementation COFrameMedia {
    CGImageSourceRef _source;
    NSDictionary *_thumbnailOptions;
}
- (instancetype)initWithPath:(NSString *)path animated:(BOOL)animated
{
    self = [super init];
    if (!self || path.length == 0) return nil;
    NSDictionary *readOptions = @{(__bridge NSString *)kCGImageSourceShouldCache:@NO};
    _source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                         (__bridge CFDictionaryRef)readOptions);
    if (!_source) return nil;
    size_t count = MIN(CGImageSourceGetCount(_source), (size_t)(animated ? COFrameLimit : 1));
    if (!count) return nil;
    _thumbnailOptions = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                          (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
                          (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES,
                          (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(animated ? 512 : 1024)};
    for (size_t i=0;i<count;i++) {
        @autoreleasepool {
            double delay=.1;
            if (animated) {
                NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(_source,i,NULL));
                NSDictionary *gif=props[(__bridge NSString *)kCGImagePropertyGIFDictionary];
                double d=[gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime] doubleValue];
                if (!(d>0)) d=[gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime] doubleValue];
                if (d>0) delay=d;
            }
            COFrameAppend(&times,delay);
        }
    }
    return self;
}
- (UIImage *)frameAt:(NSUInteger)index
{
    if (index>=times.count) return nil;
    CGImageRef cg=CGImageSourceCreateThumbnailAtIndex(_source,index,
                                    (__bridge CFDictionaryRef)_thumbnailOptions);
    if (!cg) return nil;
    UIImage *image=[UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return image;
}
- (void)dealloc { if (_source) CFRelease(_source); }
@end

static NSOperationQueue *COFrameDecodeQueue(void)
{
    static NSOperationQueue *q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q=[NSOperationQueue new];
        q.name=@"Character artwork decode";
        q.qualityOfService=NSQualityOfServiceUtility;
        q.maxConcurrentOperationCount=1;
    });
    return q;
}

@interface COCharacterView : UIView
@property (nonatomic, copy) NSString *characterID;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, assign) CGFloat imageAspect;
@property (nonatomic, strong) NSDate *loadedImageModified;
@property (nonatomic, copy) NSString *loadedKind;
@property (nonatomic, copy) NSString *loadedPath;
- (void)loadImageAtPath:(NSString *)path kind:(NSString *)kind;
- (void)setGIFSpeed:(double)speed loopWait:(double)loopWait waitFirstFrame:(BOOL)first fps:(NSInteger)fps;
- (void)setAnimationRunning:(BOOL)running;
- (void)stopAnimation;
@end

@implementation COCharacterView {
    COFrameMedia *_media;
    NSMutableIndexSet *_badFrames;
    NSOperation *_job;
    NSUInteger _generation, _frameIndex;
    NSTimer *_timer;
    id _powerObserver, _thermalObserver;
    BOOL _animationRunning, _first;
    NSInteger _fps;
    double _speed, _wait, _start, _resumeTime, _nextDecode;
}
- (instancetype)initWithFrame:(CGRect)frame
{
    self=[super initWithFrame:frame];
    if (self) {
        _imageAspect=1; _speed=1; _fps=20;
        self.backgroundColor=UIColor.clearColor;
        self.opaque=NO; self.userInteractionEnabled=YES;
        _imageView=[[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.contentMode=UIViewContentModeScaleAspectFit;
        _imageView.backgroundColor=UIColor.clearColor; _imageView.opaque=NO;
        _imageView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        [self addSubview:_imageView];
        __weak COCharacterView *weakSelf=self;
        NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
        void (^changed)(NSNotification *)=^(NSNotification *n){ [weakSelf timingChanged]; };
        _powerObserver=[nc addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil
                                        queue:NSOperationQueue.mainQueue usingBlock:changed];
        _thermalObserver=[nc addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil
                                          queue:NSOperationQueue.mainQueue usingBlock:changed];
    }
    return self;
}
- (void)dealloc
{
    [_timer invalidate]; [_job cancel];
    NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
    if (_powerObserver) [nc removeObserver:_powerObserver];
    if (_thermalObserver) [nc removeObserver:_thermalObserver];
}
- (void)clearPlayback
{
    [_timer invalidate]; _timer=nil;
    ++_generation; [_job cancel]; _job=nil;
    _media=nil; _badFrames=nil; _imageView.image=nil; _nextDecode=0;
}
- (void)loadImageAtPath:(NSString *)path kind:(NSString *)kind
{
    [self clearPlayback];
    _loadedPath=[path copy]; _loadedKind=[kind copy];
    _frameIndex=0; _resumeTime=0;
    // Start only after the caller supplies final visibility for this update.
    _animationRunning=NO;
}
- (void)stopAnimation
{
    if (_animationRunning && _media)
        _resumeTime=MAX(0.,NSProcessInfo.processInfo.systemUptime-_start);
    _animationRunning=NO;
    [self clearPlayback];
}
- (void)setAnimationRunning:(BOOL)running
{
    if (_animationRunning==running) return;
    if (!running) { [self stopAnimation]; return; }
    _animationRunning=YES;
    if (!_loadedPath.length) return;
    _start=NSProcessInfo.processInfo.systemUptime-_resumeTime;
    [self decodeIndex:_fps==0 ? 0 : _frameIndex];
}
- (void)setGIFSpeed:(double)speed loopWait:(double)wait waitFirstFrame:(BOOL)first fps:(NSInteger)fps
{
    speed=isfinite(speed) && speed>0 ? MAX(.25,MIN(3.,speed)) : 1;
    wait=isfinite(wait) ? MAX(0.,MIN(10.,wait)) : 0;
    NSInteger rate=CONormalFrameRate((int)fps);
    if (fabs(_speed-speed)<.001 && fabs(_wait-wait)<.001 && _first==first && _fps==rate) return;
    double frameStart=_media && _frameIndex>0 && _frameIndex<_media->times.count ?
        _media->times.end[_frameIndex-1]/speed : 0;
    _speed=speed; _wait=wait; _first=first; _fps=rate;
    _start=NSProcessInfo.processInfo.systemUptime-(rate==0 ? 0 : frameStart);
    [self timingChanged];
}
- (void)timingChanged
{
    [_timer invalidate]; _timer=nil;
    if (!_animationRunning || !_media) return;
    // A pending pre-change decode must never overwrite a new static policy.
    if (_job) { [_job cancel]; _job=nil; ++_generation; }
    _nextDecode=0;
    [self tick];
}
- (void)wakeAfter:(double)delay
{
    __weak COCharacterView *weakSelf=self;
    _timer=[NSTimer scheduledTimerWithTimeInterval:MAX(.001,delay) repeats:NO block:^(NSTimer *t){
        [weakSelf tick];
    }];
}
- (void)tick
{
    [_timer invalidate]; _timer=nil;
    if (!_animationRunning || !_media || _job || _media->times.count<2) return;
    if (_fps==0) { if (_frameIndex!=0 && ![_badFrames containsIndex:0]) [self decodeIndex:0]; return; }
    NSProcessInfo *power=NSProcessInfo.processInfo;
    int fps=COEffectiveFrameRate((int)_fps,power.lowPowerModeEnabled,(int)power.thermalState);
    if (!fps) return; // thermal-critical: hold visible frame; resume by notification
    double now=power.systemUptime;
    COFrameMoment moment=COFrameAt(&_media->times,now-_start,_speed,_wait,_first);
    BOOL changed=moment.index!=_frameIndex && ![_badFrames containsIndex:moment.index];
    if (changed && now>=_nextDecode) {
        _nextDecode=now+1./fps;
        [self decodeIndex:moment.index];
    } else {
        double delay=changed ? MAX(.001,_nextDecode-now) :
                      MAX(moment.untilChange,_nextDecode-now);
        [self wakeAfter:delay];
    }
}
- (void)decodeIndex:(NSUInteger)index
{
    if (!_animationRunning || _job || !_loadedPath.length) return;
    NSUInteger token=_generation;
    COFrameMedia *existing=_media;
    NSString *path=_loadedPath;
    BOOL gif=[_loadedKind isEqualToString:@"gif"];
    __weak COCharacterView *weakSelf=self;
    NSBlockOperation *op=[NSBlockOperation blockOperationWithBlock:^{
        @autoreleasepool {
            COFrameMedia *media=existing ?: [[COFrameMedia alloc] initWithPath:path animated:gif];
            NSUInteger actual=(media && index<media->times.count) ? index : 0;
            UIImage *image=[media frameAt:actual];
            NSMutableIndexSet *failed=[NSMutableIndexSet indexSet];
            if (!image && media) {
                [failed addIndex:actual];
                // One damaged frame must not abort the entire GIF. On open,
                // find a valid poster without keeping any extra decoded frames.
                if (!existing) {
                    for (NSUInteger i=0;i<media->times.count;i++) {
                        if (i==actual) continue;
                        @autoreleasepool { image=[media frameAt:i]; }
                        if (image) { actual=i; break; }
                        [failed addIndex:i];
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                COCharacterView *s=weakSelf;
                if (!s || token!=s->_generation || !s->_animationRunning) return;
                s->_job=nil;
                if (!s->_badFrames) s->_badFrames=[NSMutableIndexSet indexSet];
                [s->_badFrames addIndexes:failed];
                if (!image) {
                    if (existing) [s tick];
                    return; // Entirely corrupt initial movie: no retries until changed.
                }
                s->_media=media; s->_frameIndex=actual;
                s->_imageView.image=image;
                if (!existing && image.size.width>0) {
                    s->_imageAspect=image.size.height/image.size.width;
                    // First image is decoded asynchronously, after initial layout.
                    CGRect b=s.bounds; b.size.height=b.size.width*s->_imageAspect; s.bounds=b;
                    s->_start=NSProcessInfo.processInfo.systemUptime-s->_resumeTime;
                }
                [s tick];
            });
        }
    }];
    _job=op;
    [COFrameDecodeQueue() addOperation:op];
}
@end

/// Root view: only character rects receive touches (topmost first);
/// everything else falls through to the app underneath.
@interface COHUDRootView : UIView
@property (nonatomic, assign) BOOL touchThrough;
@end

@implementation COHUDRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.touchThrough) {
        return nil;
    }
    for (UIView *subview in [self.subviews reverseObjectEnumerator]) {
        if (![subview isKindOfClass:[COCharacterView class]] || subview.hidden) {
            continue;
        }
        CGPoint inCharacter = [self convertPoint:point toView:subview];
        if (CGRectContainsPoint(subview.bounds, inCharacter)) {
            return subview;
        }
    }
    return nil;
}
@end

@implementation HUDRootViewController {
    COHUDRootView *_rootView;
    NSMutableDictionary<NSString *, COCharacterView *> *_characterViews;
    UILabel *_placeholderLabel;
    FBSOrientationObserver *_orientationObserver;
    UIInterfaceOrientation _orientation;
    NSDictionary *_settings;
    BOOL _isLocked;
    NSTimer *_lockRecheckTimer;
    NSString *_draggingCharacterID;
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
    // Static characters are event-driven; GIF characters animate via
    // per-frame timers in COCharacterView (paused while hidden/locked).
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
    [_lockRecheckTimer invalidate];
    for (COCharacterView *view in _characterViews.allValues) {
        [view stopAnimation];
    }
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

    _characterViews = [NSMutableDictionary dictionary];

    _placeholderLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 180, 120)];
    _placeholderLabel.text = @"キャラ未登録\n設定アプリで\nPNG/GIFを登録してね";
    _placeholderLabel.numberOfLines = 0;
    _placeholderLabel.textAlignment = NSTextAlignmentCenter;
    _placeholderLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _placeholderLabel.textColor = [UIColor whiteColor];
    _placeholderLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    _placeholderLabel.layer.cornerRadius = 16;
    _placeholderLabel.layer.masksToBounds = YES;
    _placeholderLabel.userInteractionEnabled = NO;
    [_rootView addSubview:_placeholderLabel];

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
    // Self-heal: never trust a cached lock flag across a settings
    // reload. If the unlock notification was missed/coalesced or raced
    // SBGetScreenLockStatus, _isLocked could stay YES forever and every
    // character stayed hidden until the HUD process restarted
    // (position reset included). Re-query the real state here.
    [self refreshLockStateFromSystem];
    // Likewise, nothing in the reload path used to undo a stuck
    // hidden root view/window (e.g. orientation animation interrupted
    // while the screen was off). Force them visible on every reload;
    // per-character visibility is re-applied in applyLayout below.
    if (_rootView != nil) {
        _rootView.hidden = NO;
        _rootView.alpha = 1.0;
        UIWindow *window = _rootView.window;
        if (window != nil) {
            window.hidden = NO;
            window.alpha = 1.0;
        }
    }

    _settings = COLoadSettings();

    BOOL touchThrough = [_settings[COSettingsKeyTouchThrough] boolValue];
    COCachedTouchThrough = touchThrough;
    _rootView.touchThrough = touchThrough;

    NSArray *characters = _settings[COSettingsKeyCharacters];
    NSMutableSet<NSString *> *seenIDs = [NSMutableSet set];

    for (NSDictionary *character in characters) {
        NSString *characterID = character[@"id"];
        if (![characterID isKindOfClass:[NSString class]] || characterID.length == 0) {
            continue;
        }
        [seenIDs addObject:characterID];
        COCharacterView *view = _characterViews[characterID];
        if (view == nil) {
            view = [[COCharacterView alloc] initWithFrame:CGRectMake(0, 0, 180, 180)];
            view.characterID = characterID;
            UIPanGestureRecognizer *pan =
                [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                        action:@selector(panGestureRecognized:)];
            pan.minimumNumberOfTouches = 1;
            pan.maximumNumberOfTouches = 1;
            [view addGestureRecognizer:pan];
            _characterViews[characterID] = view;
            [_rootView addSubview:view];
        }
        // Reload the image only when its file changed, so slider drags
        // in the settings app stay cheap in this process.
        NSString *imagePath = COImagePathForCharacter(character);
        NSString *kind = COCharacterKind(character);
        NSDate *modified = nil;
        if (imagePath != nil) {
            modified = [[NSFileManager defaultManager] attributesOfItemAtPath:imagePath error:nil][NSFileModificationDate];
        }
        BOOL needsLoad = !(imagePath == view.loadedPath || [imagePath isEqualToString:view.loadedPath]) ||
            ![kind isEqualToString:view.loadedKind ?: @""] ||
            !(modified == view.loadedImageModified || [modified isEqualToDate:view.loadedImageModified]);
        if (needsLoad) {
            view.loadedImageModified = modified;
            [view loadImageAtPath:imagePath kind:kind];
        }
        [view setGIFSpeed:[character[@"gifSpeed"] doubleValue]
                 loopWait:[character[@"gifLoopWait"] doubleValue]
           waitFirstFrame:[character[@"gifLoopWaitFirstFrame"] boolValue]
                      fps:[character[@"gifFPS"] isKindOfClass:[NSNumber class]] ? [character[@"gifFPS"] integerValue] : 20];
        // Keep z-order following the character list order.
        [_rootView bringSubviewToFront:view];
    }

    // Remove views for deleted characters.
    for (NSString *characterID in [_characterViews.allKeys copy]) {
        if (![seenIDs containsObject:characterID]) {
            COCharacterView *view = _characterViews[characterID];
            [view stopAnimation];
            [view removeFromSuperview];
            [_characterViews removeObjectForKey:characterID];
        }
    }

    [self applyLayout];

    // Keep the locked-state recheck timer in sync with the state we
    // just re-queried (e.g. HUD started while locked, or a reload
    // discovered the unlock that the notification missed).
    if (_isLocked && _lockRecheckTimer == nil) {
        [self applyLockState:YES];
    } else if (!_isLocked && _lockRecheckTimer != nil) {
        [_lockRecheckTimer invalidate];
        _lockRecheckTimer = nil;
    }
}

- (void)applyLayout
{
    if (_rootView == nil) {
        return;
    }
    BOOL masterVisible = [_settings[COSettingsKeyVisible] boolValue];
    CGRect bounds = self.view.bounds;
    NSArray *characters = _settings[COSettingsKeyCharacters];

    _placeholderLabel.hidden = characters.count > 0 || !masterVisible || _isLocked;
    if (!_placeholderLabel.hidden) {
        _placeholderLabel.center = CGPointMake(CGRectGetWidth(bounds) * 0.5,
                                               CGRectGetHeight(bounds) * 0.65);
    }

    for (NSDictionary *character in characters) {
        COCharacterView *view = _characterViews[character[@"id"] ?: @""];
        if (view == nil) {
            continue;
        }
        BOOL visible = masterVisible && !_isLocked && [character[@"visible"] boolValue];
        view.hidden = !visible;
        view.imageView.hidden = NO;
        view.imageView.alpha = 1.0;
        [view setAnimationRunning:visible];

        CGFloat width = MAX(40, MIN(600, [character[@"sizePoints"] doubleValue]));
        CGFloat height = width * (view.imageAspect > 0 ? view.imageAspect : 1.0);
        view.alpha = MAX(0.1, MIN(1.0, [character[@"opacity"] doubleValue]));

        if (![character[@"id"] isEqualToString:_draggingCharacterID]) {
            CGFloat centerX = [character[@"centerXRatio"] doubleValue] * CGRectGetWidth(bounds);
            CGFloat centerY = [character[@"centerYRatio"] doubleValue] * CGRectGetHeight(bounds);
            view.bounds = CGRectMake(0, 0, width, height);
            view.center = CGPointMake(centerX, centerY);
        } else {
            CGPoint center = view.center;
            view.bounds = CGRectMake(0, 0, width, height);
            view.center = center;
        }
    }
}

- (BOOL)querySystemLockState:(BOOL *)outLocked
{
    mach_port_t sbsPort = SBSSpringBoardServerPort();
    if (sbsPort == MACH_PORT_NULL) {
        return NO;
    }
    BOOL isLocked = NO;
    BOOL isPasscodeSet = NO;
    SBGetScreenLockStatus(sbsPort, &isLocked, &isPasscodeSet);
    if (outLocked != NULL) {
        *outLocked = isLocked;
    }
    return YES;
}

- (void)refreshLockStateFromSystem
{
    BOOL isLocked = NO;
    if ([self querySystemLockState:&isLocked]) {
        _isLocked = isLocked;
    }
}

- (void)applyLockState:(BOOL)isLocked
{
    _isLocked = isLocked;
    [self applyLayout];
    // While we believe the screen is locked, re-check the real state
    // periodically (cheap SBS query, only in the hidden state). This
    // recovers from a missed/coalesced unlock notification or a
    // lock-status query that raced the actual unlock, either of which
    // previously left all characters hidden until HUD restart.
    [_lockRecheckTimer invalidate];
    _lockRecheckTimer = nil;
    if (isLocked) {
        __weak HUDRootViewController *weakSelf = self;
        _lockRecheckTimer = [NSTimer scheduledTimerWithTimeInterval:5.0
                                                             repeats:YES
                                                               block:^(NSTimer *timer) {
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                [timer invalidate];
                return;
            }
            BOOL nowLocked = YES;
            if ([strongSelf querySystemLockState:&nowLocked] && !nowLocked) {
                [strongSelf applyLockState:NO];
            }
        }];
        // Also catch the short unlock race without waiting 5s.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf != nil && strongSelf->_isLocked) {
                BOOL nowLocked = YES;
                if ([strongSelf querySystemLockState:&nowLocked] && !nowLocked) {
                    [strongSelf applyLockState:NO];
                }
            }
        });
    }
}

#pragma mark - Drag

- (void)panGestureRecognized:(UIPanGestureRecognizer *)sender
{
    COCharacterView *view = (COCharacterView *)sender.view;
    if (![view isKindOfClass:[COCharacterView class]]) {
        return;
    }
    CGPoint translation = [sender translationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        _draggingCharacterID = view.characterID;
        [_rootView bringSubviewToFront:view];
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        CGPoint center = view.center;
        center.x += translation.x;
        center.y += translation.y;
        CGRect bounds = self.view.bounds;
        center.x = MAX(0, MIN(CGRectGetWidth(bounds), center.x));
        center.y = MAX(0, MIN(CGRectGetHeight(bounds), center.y));
        view.center = center;
        [sender setTranslation:CGPointZero inView:self.view];
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        _draggingCharacterID = nil;
        CGRect bounds = self.view.bounds;
        if (CGRectGetWidth(bounds) > 0 && CGRectGetHeight(bounds) > 0) {
            NSMutableDictionary *settings = COLoadSettings();
            for (NSMutableDictionary *character in settings[COSettingsKeyCharacters]) {
                if ([character[@"id"] isEqualToString:view.characterID]) {
                    character[@"centerXRatio"] = @(view.center.x / CGRectGetWidth(bounds));
                    character[@"centerYRatio"] = @(view.center.y / CGRectGetHeight(bounds));
                    break;
                }
            }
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
    // Safeguard: if the animation never completes (screen off /
    // interrupted), do not leave the root view hidden forever.
    NSTimeInterval safeguardDelay = MAX(duration, 0) + 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(safeguardDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf.view setHidden:NO];
    });
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskPortrait;
}

@end
