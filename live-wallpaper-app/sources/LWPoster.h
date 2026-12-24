//
//  LWPoster.h
//  LiveWallpaperLoop
//
//  Clean-room implementation for LiveWallpaperLoop. Only factual,
//  interoperability-relevant details are used: the PosterBoard data
//  container location and the on-disk layout of a Live Photo poster
//  configuration (output.layerStack with a settling video, still
//  images and Contents.json). No third-party wallpaper-app code is
//  copied; see LICENSES.md.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One Live Photo wallpaper configuration found in the PosterBoard
/// data container.
@interface LWConfiguration : NSObject
/// Full path of the output.layerStack directory.
@property (nonatomic, copy) NSString *layerStackPath;
/// Configuration UUID (directory name two levels above versions/).
@property (nonatomic, copy) NSString *configurationID;
/// Modification date of the settling video (or layerStack dir).
@property (nonatomic, strong, nullable) NSDate *modificationDate;
/// Whether portrait-layer_settling-video.MOV exists.
@property (nonatomic, assign) BOOL hasSettlingVideo;
/// Full path of portrait-layer_background.HEIC (thumbnail source).
@property (nonatomic, copy) NSString *stillImagePath;
@end

@interface LWPoster : NSObject

/// Scans the PosterBoard container for Live Photo configurations.
/// Always returns an array (possibly empty); diagnostics receives a
/// human-readable summary (container path, counts, errors) suitable
/// for showing on screen during device testing.
+ (NSArray<LWConfiguration *> *)scanConfigurationsWithDiagnostics:(NSString * _Nullable * _Nullable)diagnostics;

/// Backs up the configuration's current media, then replaces the
/// settling video with the first 5 seconds of videoURL exported
/// without any time scaling (normal speed preserved). Still images
/// are regenerated ONLY when a frame could be extracted from the
/// video; otherwise the original stills are kept untouched.
/// Contents.json is never rewritten and no snapshot/preview assets
/// are deleted (v1.0.6 reverted to the v1.0.0 simple apply after
/// those countermeasures corrupted wallpaper data on device).
/// Completion is called on the main queue. On success backupPath is
/// the backup directory that restoreBackupAtPath: can consume.
+ (void)patchConfiguration:(LWConfiguration *)configuration
                 videoURL:(NSURL *)videoURL
               completion:(void (^)(BOOL success, NSString *message, NSString * _Nullable backupPath))completion;

/// Restores media from a backup directory created by patch.
+ (void)restoreBackupAtPath:(NSString *)backupPath
                 completion:(void (^)(BOOL success, NSString *message))completion;

/// Resets Live Photo wallpaper data: archives every
/// PhotosPosterProvider configurations directory into the app
/// folder (reset-archive/<timestamp>/), then deletes the
/// configurations directories so PosterBoard/Settings regenerate
/// them from scratch. Aborts before deleting if archiving fails.
/// Caller turns the loop OFF first, then kills PosterBoard +
/// resprings afterwards. Completion on main queue with a log.
+ (void)resetWallpaperDataWithCompletion:(void (^)(BOOL success, NSString *message))completion;

/// Sends signal to every process whose name matches exactly.
/// Returns a diagnostic string (pids found / kill results).
+ (NSString *)killProcessesNamed:(NSString *)name signal:(int)signal;

/// Kills PosterBoard and resprings SpringBoard (SIGTERM). Tries
/// directly and also posts a Darwin notification so the root HUD
/// daemon can do it with privileges. Returns diagnostics.
+ (NSString *)killPosterBoard;
+ (NSString *)respringSpringBoard;
+ (NSString *)killPosterBoardAndRespring;

@end

/// Darwin notification the settings app posts to ask the root HUD
/// daemon to kill PosterBoard + respring.
#define LW_NOTIFY_RESPRING "app.livewallpaper.notification.respring"

NS_ASSUME_NONNULL_END
