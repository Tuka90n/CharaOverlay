#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreHaptics/CoreHaptics.h>
#import <objc/runtime.h>

// Method Swizzling用のヘルパー関数
static void swizzleMethod(Class cls, SEL originalSel, SEL swizzledSel) {
    if (!cls) return;
    Method originalMethod = class_getInstanceMethod(cls, originalSel);
    Method swizzledMethod = class_getInstanceMethod(cls, swizzledSel);
    if (!originalMethod || !swizzledMethod) return;
    
    BOOL didAddMethod = class_addMethod(cls,
                                        originalSel,
                                        method_getImplementation(swizzledMethod),
                                        method_getTypeEncoding(swizzledMethod));
    if (didAddMethod) {
        class_replaceMethod(cls,
                            swizzledSel,
                            method_getImplementation(originalMethod),
                            method_getTypeEncoding(originalMethod));
    } else {
        method_exchangeImplementations(originalMethod, swizzledMethod);
    }
}

// 何もしないダミーメソッド
@implementation NSObject (NoVibrate)

- (void)nv_impactOccurred {}
- (void)nv_impactOccurredWithIntensity:(CGFloat)intensity {}
- (void)nv_impactOccurredAtLocation:(CGPoint)location {}
- (void)nv_impactOccurredWithIntensity:(CGFloat)intensity atLocation:(CGPoint)location {}

- (void)nv_notificationOccurred:(UINotificationFeedbackType)notificationType {}
- (void)nv_notificationOccurred:(UINotificationFeedbackType)notificationType atLocation:(CGPoint)location {}

- (void)nv_selectionChanged {}
- (void)nv_selectionChangedAtLocation:(CGPoint)location {}

- (BOOL)nv_startAndReturnError:(NSError **)outError {
    return YES; // 起動に成功したフリをして実際には振動エンジンを動かさない
}

- (void)nv_startWithCompletionHandler:(void (^)(NSError *error))completionHandler {
    if (completionHandler) completionHandler(nil);
}

@end

// dylibロード時に自動実行されるコンストラクタ
__attribute__((constructor))
static void initNoVibrate(void) {
    @autoreleasepool {
        // 1. UIImpactFeedbackGenerator (一般的なタップ振動)
        Class impactCls = [UIImpactFeedbackGenerator class];
        swizzleMethod(impactCls, @selector(impactOccurred), @selector(nv_impactOccurred));
        swizzleMethod(impactCls, @selector(impactOccurredWithIntensity:), @selector(nv_impactOccurredWithIntensity:));
        if (@available(iOS 17.5, *)) {
            swizzleMethod(impactCls, @selector(impactOccurredAtLocation:), @selector(nv_impactOccurredAtLocation:));
            swizzleMethod(impactCls, @selector(impactOccurredWithIntensity:atLocation:), @selector(nv_impactOccurredWithIntensity:atLocation:));
        }

        // 2. UINotificationFeedbackGenerator (成功/エラー通知の振動)
        Class notifCls = [UINotificationFeedbackGenerator class];
        swizzleMethod(notifCls, @selector(notificationOccurred:), @selector(nv_notificationOccurred:));
        if (@available(iOS 17.5, *)) {
            swizzleMethod(notifCls, @selector(notificationOccurred:atLocation:), @selector(nv_notificationOccurred:atLocation:));
        }

        // 3. UISelectionFeedbackGenerator (ドラムロール・スイッチの軽い振動)
        Class selCls = [UISelectionFeedbackGenerator class];
        swizzleMethod(selCls, @selector(selectionChanged), @selector(nv_selectionChanged));
        if (@available(iOS 17.5, *)) {
            swizzleMethod(selCls, @selector(selectionChangedAtLocation:), @selector(nv_selectionChangedAtLocation:));
        }

        // 4. CoreHaptics (ゲームや独自パターンの振動)
        Class hapticCls = objc_getClass("CHHapticEngine");
        if (hapticCls) {
            swizzleMethod(hapticCls, @selector(startAndReturnError:), @selector(nv_startAndReturnError:));
            swizzleMethod(hapticCls, @selector(startWithCompletionHandler:), @selector(nv_startWithCompletionHandler:));
        }
    }
}
