// Standalone public Foundation helper. The primary app decides when/where
// to read or share bytes. Archive doesn't contain paths, IDs, or executable code.
#import <Foundation/Foundation.h>
#import <math.h>

static const NSUInteger COArchiveMaxImageBytes = 24u * 1024u * 1024u;
static const NSUInteger COArchiveMaxFileBytes = 25u * 1024u * 1024u;

static inline NSNumber *COArchiveNumber(id value, double def, double low, double high) {
    double d = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : def;
    if (!isfinite(d)) d = def;
    return @(fmax(low, fmin(high, d)));
}
static inline NSDictionary *COArchiveSettings(NSDictionary *source) {
    if (![source isKindOfClass:NSDictionary.class]) source = @{};
    NSString *name = [source[@"name"] isKindOfClass:NSString.class] ? source[@"name"] : @"キャラクター";
    name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // composed sequences: avoid splitting an emoji surrogate pair.
    if (name.length > 80) name = [name substringWithRange:[name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 80)]];
    NSInteger fps = [source[@"gifFPS"] isKindOfClass:NSNumber.class] ? [source[@"gifFPS"] integerValue] : 20;
    if (!(fps == 0 || fps == 15 || fps == 20 || fps == 30)) fps = 20;
    return @{@"name":name.length ? name : @"キャラクター",
             @"sizePoints":COArchiveNumber(source[@"sizePoints"], 180, 60, 400),
             @"opacity":COArchiveNumber(source[@"opacity"], 1, .1, 1),
             @"centerXRatio":COArchiveNumber(source[@"centerXRatio"], .5, 0, 1),
             @"centerYRatio":COArchiveNumber(source[@"centerYRatio"], .65, 0, 1),
             @"gifSpeed":COArchiveNumber(source[@"gifSpeed"], 1, .25, 3),
             @"gifLoopWait":COArchiveNumber(source[@"gifLoopWait"], 0, 0, 10),
             @"gifLoopWaitFirstFrame":@([source[@"gifLoopWaitFirstFrame"] isKindOfClass:NSNumber.class] && [source[@"gifLoopWaitFirstFrame"] boolValue]),
             @"gifFPS":@(fps)};
}
static inline NSData *COArchiveEncode(NSDictionary *character, NSData *imageData, NSError **error) {
    if (![imageData isKindOfClass:NSData.class] || !imageData.length || imageData.length > COArchiveMaxImageBytes) return nil;
    NSDictionary *archive = @{@"format":@"chara-overlay-character", @"version":@1,
        @"settings":COArchiveSettings(character), @"artwork":imageData};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:archive
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return data.length <= COArchiveMaxFileBytes ? data : nil;
}
static inline NSDictionary *COArchiveDecode(NSData *data) {
    // only our bounded binary property-list file format; avoid accepting text/XML/plist paths.
    if (![data isKindOfClass:NSData.class] || data.length < 8 || data.length > COArchiveMaxFileBytes) return nil;
    const unsigned char *p = (const unsigned char *)data.bytes;
    if (p[0]!='b'||p[1]!='p'||p[2]!='l'||p[3]!='i'||p[4]!='s'||p[5]!='t'||p[6]!='0'||p[7]!='0') return nil;
    id raw = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *archive = raw;
    if (![archive[@"format"] isKindOfClass:NSString.class] || ![archive[@"format"] isEqualToString:@"chara-overlay-character"] ||
        ![archive[@"version"] isKindOfClass:NSNumber.class] || [archive[@"version"] integerValue] != 1 ||
        ![archive[@"settings"] isKindOfClass:NSDictionary.class] ||
        ![archive[@"artwork"] isKindOfClass:NSData.class]) return nil;
    NSData *artwork = archive[@"artwork"];
    if (!artwork.length || artwork.length > COArchiveMaxImageBytes) return nil;
    // Artwork must be validated using normal image-import checks by the caller.
    return @{@"settings":COArchiveSettings(archive[@"settings"]), @"artwork":artwork};
}

// Bounded synchronous read for a user-selected file; call off the main queue.
static inline NSData *COArchiveReadURL(NSURL *url, NSUInteger cap) {
    if (!url.isFileURL || cap == 0 || cap > COArchiveMaxFileBytes) return nil;
    id size = nil;
    if ([url getResourceValue:&size forKey:NSURLFileSizeKey error:NULL] && [size isKindOfClass:NSNumber.class] && [size unsignedLongLongValue] > cap) return nil;
    NSInputStream *stream = [NSInputStream inputStreamWithURL:url];
    if (!stream) return nil;
    [stream open];
    NSMutableData *data = [NSMutableData data];
    uint8_t chunk[64*1024];
    BOOL failed = NO;
    for (;;) {
        NSInteger n = [stream read:chunk maxLength:sizeof(chunk)];
        if (n < 0 || (NSUInteger)n > cap - data.length) { failed = YES; break; }
        if (n == 0) break;
        [data appendBytes:chunk length:(NSUInteger)n];
    }
    [stream close];
    return failed || !data.length ? nil : data;
}
