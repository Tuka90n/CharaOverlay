// Offline media editor; produces a normal GIF, never interacts with a display service.
#pragma once
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import "COStore.h"
#include "COMotionGIF.h"
#include <fcntl.h>
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

static double COMotionNum(NSDictionary *s,NSString *key,double fallback,double lo,double hi) {
    NSNumber *n=s[key];double v=[n isKindOfClass:NSNumber.class]?n.doubleValue:fallback;
    return isfinite(v)?comg_limit(v,lo,hi):fallback;
}
static NSData *COMotionReadAsset(NSString *path) {
    if(![path isKindOfClass:NSString.class]||!path.length)return nil;
    NSString *dir=[COCharactersDirectoryPath() stringByStandardizingPath];
    if(![[[path stringByDeletingLastPathComponent] stringByStandardizingPath] isEqualToString:dir])return nil;
    NSString *ext=path.pathExtension.lowercaseString;
    if(![ext isEqualToString:@"png"]&&![ext isEqualToString:@"gif"])return nil;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return nil;
    struct stat st;
    if(fstat(fd,&st)||!S_ISREG(st.st_mode)||st.st_size<=0||st.st_size>COMG_MAX_BYTES){close(fd);return nil;}
    size_t n=(size_t)st.st_size;uint8_t *p=(uint8_t*)malloc(n);if(!p){close(fd);return nil;}
    size_t at=0;while(at<n){ssize_t k=read(fd,p+at,n-at);if(k<0&&errno==EINTR)continue;if(k<=0)break;at+=(size_t)k;}
    close(fd);if(at!=n){free(p);return nil;}return [NSData dataWithBytesNoCopy:p length:n freeWhenDone:YES];
}
typedef struct {
    COMGBuffer *out;uint8_t *rgba;unsigned w,h,nframes,hold,finalPass;
    double x,y,scale;int mirror,delayOverflow;
} COMotionEmit;
static int COMotionEmitFrame(void *ctx,const uint8_t *src,unsigned sw,unsigned sh,unsigned delay,unsigned index) {
    COMotionEmit *e=(COMotionEmit*)ctx;
    if(e->finalPass&&index+1==e->nframes)delay+=e->hold;
    if(delay>65535){e->delayOverflow=1;return 0;}
    comg_place(src,sw,sh,e->rgba,e->w,e->h,e->x,e->y,e->scale,e->mirror);
    return comg_frame(e->out,e->rgba,e->w,e->h,delay);
}
static NSData * _Nullable COMotionRender(NSArray<NSDictionary *> *steps,NSUInteger canvasWidth,NSUInteger canvasHeight,BOOL shuffle,NSUInteger seed,NSString **why) {
    if(why)*why=nil;
    if(![steps isKindOfClass:NSArray.class]||!steps.count||steps.count>24||canvasWidth<16||canvasHeight<16||canvasWidth>1024||canvasHeight>1024){
        if(why)*why=@"1〜24個の動作と、各辺16〜1024pxのキャンバスを指定してください。";return nil;
    }
    unsigned order[24],w=(unsigned)canvasWidth,h=(unsigned)canvasHeight;
    for(unsigned i=0;i<steps.count;i++)order[i]=i;
    if(shuffle)comg_shuffle(order,(unsigned)steps.count,(uint32_t)seed);
    COMGBuffer out={};comg_begin(&out,w,h);uint8_t *rgba=(uint8_t*)calloc((size_t)w*h,4);
    NSString *problem=rgba?nil:@"描画用メモリを確保できません。";unsigned totalFrames=0;uint64_t decodedPixels=0;
    for(unsigned i=0;i<steps.count&&!problem;i++){@autoreleasepool {
        NSDictionary *s=steps[order[i]];if(![s isKindOfClass:NSDictionary.class]){problem=@"読めない動作が含まれています。";continue;}
        BOOL blank=COMotionNum(s,@"blank",0,0,1)!=0;
        unsigned repeats=(unsigned)COMotionNum(s,@"repeats",1,1,5),hold=(unsigned)lround(100*COMotionNum(s,@"hold",0,0,10));
        COMotionEmit emit={&out,rgba,w,h,1,hold,0,COMotionNum(s,@"x",.5,0,1),COMotionNum(s,@"y",.5,0,1),COMotionNum(s,@"scale",1,.1,1),COMotionNum(s,@"mirror",0,0,1)!=0,0};
        NSData *input=blank?nil:COMotionReadAsset(s[@"path"]);
        if(!blank&&!input){problem=@"元画像が削除されたか、24MiBを超えています。素材を選び直してください。";continue;}
        const uint8_t *bytes=(const uint8_t*)input.bytes;
        BOOL gif=!blank&&input.length>=13&&(!memcmp(bytes,"GIF87a",6)||!memcmp(bytes,"GIF89a",6));
        if(gif&&!comg_decode(bytes,input.length,NULL,NULL,&emit.nframes)){
            problem=@"GIFを読めません。1素材は240コマ以下・各辺4096px以下・420万画素以下です。";continue;
        }
        BOOL peek=!blank&&!gif&&COMotionNum(s,@"peek",0,0,1)!=0;
        unsigned count=(peek?COMG_PEEK_FRAMES:emit.nframes)*repeats;
        if(count>COMG_MAX_FRAMES-totalFrames||(uint64_t)(totalFrames+count)*w*h>256000000u){
            problem=@"書き出しは240コマ・合計2億5600万画素までです。繰り返しやコマを減らしてください。";continue;
        }
        if(gif){
            decodedPixels+=(uint64_t)comg_u16(bytes+6)*comg_u16(bytes+8)*count;
            if(decodedPixels>256000000u){problem=@"元GIFの合計画素数が多いため、動作か解像度を減らしてください。";continue;}
            for(unsigned pass=0;pass<repeats&&!problem;pass++){emit.finalPass=pass+1==repeats;
                if(!comg_decode(bytes,input.length,COMotionEmitFrame,&emit,NULL))problem=emit.delayOverflow?@"1コマが長すぎます。停止時間を短くしてください。":
                    out.failed?@"生成GIFが24MiBを超えるか、メモリが不足しました。":@"GIFのコマを展開できませんでした。";
            }
        }else{
            memset(rgba,0,(size_t)w*h*4);
            if(!blank){
                const uint8_t png[]={137,80,78,71,13,10,26,10};
                if(input.length<24||memcmp(bytes,png,8)||memcmp(bytes+12,"IHDR",4)){
                    problem=@"画像形式がPNG/GIFではありません。";continue;}
                unsigned pw=0,ph=0;for(int d=0;d<4;d++){pw=(pw<<8)|bytes[16+d];ph=(ph<<8)|bytes[20+d];}
                if(!pw||!ph||pw>8192||ph>8192||(uint64_t)pw*ph>24000000u){problem=@"PNGの解像度が大きすぎます。";continue;}
                CGImageSourceRef ims=CGImageSourceCreateWithData((__bridge CFDataRef)input,NULL);
                NSDictionary *opts=@{(__bridge NSString*)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                    (__bridge NSString*)kCGImageSourceCreateThumbnailWithTransform:@YES,
                    (__bridge NSString*)kCGImageSourceShouldCacheImmediately:@YES,
                    (__bridge NSString*)kCGImageSourceThumbnailMaxPixelSize:@1024};
                CGImageRef image=ims?CGImageSourceCreateThumbnailAtIndex(ims,0,(__bridge CFDictionaryRef)opts):NULL;
                if(ims)CFRelease(ims);
                if(!image){problem=@"PNGを読み込めませんでした。";continue;}
                unsigned sw=(unsigned)CGImageGetWidth(image),sh=(unsigned)CGImageGetHeight(image);
                CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                CGContextRef cg=(cs&&sw&&sh&&sw<=1024&&sh<=1024)?CGBitmapContextCreate(NULL,sw,sh,8,sw*4,cs,(CGBitmapInfo)(kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big)):NULL;
                if(cs)CGColorSpaceRelease(cs);
                if(cg){CGContextSetBlendMode(cg,kCGBlendModeCopy);CGContextDrawImage(cg,CGRectMake(0,0,sw,sh),image);
                    const uint8_t *source=(const uint8_t*)CGBitmapContextGetData(cg);
                    if(peek){
                        if(!comg_peek(&out,source,sw,sh,rgba,w,h,emit.x,emit.y,emit.scale,emit.mirror,hold,repeats))
                            problem=@"覗き込みのGIFが24MiBを超えるか、メモリが不足しました。";
                    }else comg_place(source,sw,sh,rgba,w,h,emit.x,emit.y,emit.scale,emit.mirror);
                    CGContextRelease(cg);
                }else problem=@"PNGの描画に失敗しました。";
                CGImageRelease(image);
            }
            for(unsigned pass=0;!peek&&pass<repeats&&!problem;pass++)if(!comg_frame(&out,rgba,w,h,hold?hold:50))problem=@"生成GIFが24MiBを超えるか、メモリが不足しました。";
        }
        totalFrames+=count;
    }}
    free(rgba);if(!problem)comg_byte(&out,0x3b);
    if(problem||out.failed||!totalFrames){free(out.p);if(why)*why=problem?:@"GIFを作成できませんでした。";return nil;}
    return [NSData dataWithBytesNoCopy:out.p length:out.n freeWhenDone:YES];
}
