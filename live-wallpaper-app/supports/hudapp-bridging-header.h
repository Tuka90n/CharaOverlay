//
//  hudapp-bridging-header.h
//  LiveWallpaperLoop
//
//  Originally TrollSpeed's Swift bridging header. No Swift sources
//  remain; it is imported from the prefix header so HUDHelper's
//  declarations are visible in every translation unit. The shared
//  settings keys (COSettingsKey*) are declared in COStore.h and
//  defined once in COStore.mm — do not re-define them here, or
//  COStore.mm fails with "non-static declaration follows static
//  declaration" (this header reaches every file via the .pch).
//

#ifndef hudapp_bridging_header_h
#define hudapp_bridging_header_h

#import <Foundation/Foundation.h>

#import "HUDHelper.h"

#endif /* hudapp_bridging_header_h */
