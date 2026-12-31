#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <StoreKit/StoreKit.h>
#import <objc/runtime.h>

static void na_swizzleInstance(Class cls, SEL origSel, SEL swizSel) {
    if (!cls) return;
    Method orig = class_getInstanceMethod(cls, origSel);
    Method swiz = class_getInstanceMethod(cls, swizSel);
    if (!orig || !swiz) return;

    if (class_addMethod(cls, origSel, method_getImplementation(swiz), method_getTypeEncoding(swiz))) {
        class_replaceMethod(cls, swizSel, method_getImplementation(orig), method_getTypeEncoding(orig));
    } else {
        method_exchangeImplementations(orig, swiz);
    }
}

static void na_swizzleClass(Class cls, SEL origSel, SEL swizSel) {
    if (!cls) return;
    Class meta = object_getClass(cls);
    Method orig = class_getClassMethod(cls, origSel);
    Method swiz = class_getClassMethod(cls, swizSel);
    if (!orig || !swiz) return;

    if (class_addMethod(meta, origSel, method_getImplementation(swiz), method_getTypeEncoding(swiz))) {
        class_replaceMethod(meta, swizSel, method_getImplementation(orig), method_getTypeEncoding(orig));
    } else {
        method_exchangeImplementations(orig, swiz);
    }
}

static BOOL na_isUpdatePromptText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return NO;
    NSString *lower = text.lowercaseString;
    NSArray<NSString *> *keywords = @[
        @"アップデート",
        @"更新があります",
        @"最新バージョン",
        @"新しいバージョン",
        @"update available",
        @"new version"
    ];
    for (NSString *kw in keywords) {
        if ([lower containsString:kw.lowercaseString]) {
            return YES;
        }
    }
    return NO;
}

@implementation NSObject (NoAnnoyance)

// 1. 評価依頼ポップアップの無効化
+ (void)na_requestReview {
    // 何もしない
}

+ (void)na_requestReviewInScene:(UIWindowScene *)windowScene {
    // 何もしない
}

// 2. スクリーンショット検知通知の握りつぶし
- (void)na_postNotificationName:(NSNotificationName)aName object:(id)anObject userInfo:(NSDictionary *)aUserInfo {
    if ([aName isEqualToString:UIApplicationUserDidTakeScreenshotNotification]) {
        return;
    }
    [self na_postNotificationName:aName object:anObject userInfo:aUserInfo];
}

// 3. アプデ催促ダイアログ（UIAlertController）の握りつぶし
- (void)na_presentViewController:(UIViewController *)viewControllerToPresent
                        animated:(BOOL)flag
                      completion:(void (^)(void))completion {
    if ([viewControllerToPresent isKindOfClass:[UIAlertController class]]) {
        UIAlertController *alert = (UIAlertController *)viewControllerToPresent;
        if (alert.preferredStyle == UIAlertControllerStyleAlert) {
            if (na_isUpdatePromptText(alert.title) || na_isUpdatePromptText(alert.message)) {
                if (completion) completion();
                return;
            }
        }
    }
    [self na_presentViewController:viewControllerToPresent animated:flag completion:completion];
}

@end

__attribute__((constructor))
static void initNoAnnoyance(void) {
    @autoreleasepool {
        // レビュー依頼
        Class reviewCls = objc_getClass("SKStoreReviewController");
        if (reviewCls) {
            na_swizzleClass(reviewCls, @selector(requestReview), @selector(na_requestReview));
            if (@available(iOS 14.0, *)) {
                na_swizzleClass(reviewCls, @selector(requestReviewInScene:), @selector(na_requestReviewInScene:));
            }
        }

        // スクショ検知通知
        na_swizzleInstance([NSNotificationCenter class],
                           @selector(postNotificationName:object:userInfo:),
                           @selector(na_postNotificationName:object:userInfo:));

        // アプデ催促ダイアログ
        na_swizzleInstance([UIViewController class],
                           @selector(presentViewController:animated:completion:),
                           @selector(na_presentViewController:animated:completion:));
    }
}
