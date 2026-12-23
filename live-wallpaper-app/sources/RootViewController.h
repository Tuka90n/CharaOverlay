//
//  RootViewController.h
//  LiveWallpaperLoop
//
//  Settings app UI. Interface kept compatible with TrollSpeed's
//  MainApplicationDelegate (toggle-after-launch + status reload).
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface RootViewController : UIViewController
+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag;
- (void)reloadMainButtonState;
@end

NS_ASSUME_NONNULL_END
