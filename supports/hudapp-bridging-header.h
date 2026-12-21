//
//  hudapp-bridging-header.h
//  CharaOverlay
//
//  Originally TrollSpeed's Swift bridging header; now holds the shared
//  settings keys for CharaOverlay (no Swift sources remain).
//

#ifndef hudapp_bridging_header_h
#define hudapp_bridging_header_h

#import <Foundation/Foundation.h>

#import "HUDHelper.h"

typedef NSString * COSettingsKey;

/// Array of {id: String, name: String, file: String}
static COSettingsKey const COSettingsKeyCharacters = @"characters";
static COSettingsKey const COSettingsKeySelectedCharacterID = @"selectedCharacterID";
/// NSNumber BOOL — character shown or hidden while HUD runs.
static COSettingsKey const COSettingsKeyVisible = @"visible";
/// NSNumber BOOL — touch-through mode (HUD window ignores all touches).
static COSettingsKey const COSettingsKeyTouchThrough = @"touchThrough";
/// NSNumber — character width in points.
static COSettingsKey const COSettingsKeySizePoints = @"sizePoints";
/// NSNumber 0.1–1.0
static COSettingsKey const COSettingsKeyOpacity = @"opacity";
/// NSNumber 0–1 — character center as a fraction of the screen, so the
/// position survives rotation and works on iPhone and iPad alike.
static COSettingsKey const COSettingsKeyCenterXRatio = @"centerXRatio";
static COSettingsKey const COSettingsKeyCenterYRatio = @"centerYRatio";

#endif /* hudapp_bridging_header_h */
