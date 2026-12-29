// CharaOverlay Studio: offline timeline authoring and bounded ImageIO preview.
// Included at file scope after COMotionRender.inc / COStore.h. Public UIKit only.
#pragma once
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <math.h>

static NSString * const COMEDraftKey = @"jp.charaoverlay.studio.motion.draft.v1";
static const NSUInteger COMEStepLimit = 24;
static dispatch_queue_t COMERenderQueue(void) {
    static dispatch_queue_t q;static dispatch_once_t once;
    dispatch_once(&once, ^{q=dispatch_queue_create("jp.charaoverlay.studio.render",DISPATCH_QUEUE_SERIAL);});return q;
}

static CGFloat COMEValue(id d, CGFloat lo, CGFloat hi, CGFloat fallback) {
    if (![d isKindOfClass:NSNumber.class]) return fallback;
    double v = [d doubleValue];
    return isfinite(v) ? MAX(lo, MIN(hi, v)) : fallback;
}
static NSString *COMEText(id s, NSString *fallback, NSUInteger max) {
    if (![s isKindOfClass:NSString.class] || ![(NSString *)s length]) return fallback;
    NSString *v=(NSString *)s;
    if(v.length<=max)return v;
    // Keep whole grapheme clusters that fit, including the last ASCII character.
    NSRange last=[v rangeOfComposedCharacterSequenceAtIndex:max-1];
    NSUInteger finish=last.location+last.length;
    return finish<=max ? [v substringToIndex:finish] : (last.location?[v substringToIndex:last.location]:fallback);
}
static NSMutableDictionary *COMEClip(NSDictionary *raw) {
    if (![raw isKindOfClass:NSDictionary.class]) return nil;
    BOOL blank=COMEValue(raw[@"blank"],0,1,0)>0;
    NSString *cid=[raw[@"id"] isKindOfClass:NSString.class]?raw[@"id"]:nil;
    if(cid.length>128)cid=nil;
    if (!blank && !cid.length) return nil;
    return [@{@"id":blank?@"":cid,@"blank":@(blank),
              @"mirror":@(COMEValue(raw[@"mirror"],0,1,0)>0),
              @"peek":@(!blank && COMEValue(raw[@"peek"],0,1,0)>0),
              @"x":@(COMEValue(raw[@"x"],0,1,.5)),@"y":@(COMEValue(raw[@"y"],0,1,.5)),
              @"scale":@(COMEValue(raw[@"scale"],.1,1,.8)),
              @"repeats":@((NSInteger)COMEValue(raw[@"repeats"],1,5,1)),
              @"hold":@(COMEValue(raw[@"hold"],blank?.1:0,10,blank?1:0))
    } mutableCopy];
}
static UITableViewCell *COMECell(UITableView *t, NSString *key) {
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:key];
    if(!c) c=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:key];
    c.accessoryView=nil; c.accessoryType=UITableViewCellAccessoryNone; c.selectionStyle=UITableViewCellSelectionStyleDefault;
    c.textLabel.textColor=UIColor.labelColor; c.textLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    c.textLabel.adjustsFontForContentSizeCategory=YES; c.textLabel.numberOfLines=0;
    c.detailTextLabel.numberOfLines=0; c.detailTextLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    c.detailTextLabel.textColor=UIColor.secondaryLabelColor; c.detailTextLabel.adjustsFontForContentSizeCategory=YES;
    c.textLabel.text=nil;c.detailTextLabel.text=nil;c.imageView.image=nil;c.tintColor=UIColor.systemTealColor;
    return c;
}
static void COMEItem(UITableViewCell *c,NSString *title,NSString *sub,NSString *symbol,BOOL selectable) {
    c.textLabel.text=title;c.detailTextLabel.text=sub;
    c.imageView.image=[UIImage systemImageNamed:symbol];
    c.accessoryType=selectable?UITableViewCellAccessoryDisclosureIndicator:UITableViewCellAccessoryNone;
    c.selectionStyle=selectable?UITableViewCellSelectionStyleDefault:UITableViewCellSelectionStyleNone;
}

// Full-screen list, not one action sheet per imported character.
@interface COMotionAssetPicker : UITableViewController <UISearchResultsUpdating>
@property(nonatomic,copy) NSArray<NSDictionary *> *items;
@property(nonatomic,copy) NSArray<NSDictionary *> *matches;
@property(nonatomic,copy) void (^choose)(NSDictionary *);
@property(nonatomic,strong) UISearchController *search;
@end
@implementation COMotionAssetPicker
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"コマに使う素材";self.matches=self.items;
    self.search=[[UISearchController alloc] initWithSearchResultsController:nil];
    self.search.obscuresBackgroundDuringPresentation=NO;self.search.searchResultsUpdater=self;
    self.search.searchBar.placeholder=@"キャラ名で検索";self.navigationItem.searchController=self.search;
    self.definesPresentationContext=YES;
}
- (void)updateSearchResultsForSearchController:(UISearchController *)s {
    NSString *q = s.searchBar.text ?: @"";
    if (q.length==0) self.matches=self.items;
    else { NSMutableArray *a=[NSMutableArray array]; for(NSDictionary *item in self.items)
        if([COMEText(item[@"name"],@"",256) localizedCaseInsensitiveContainsString:q]) [a addObject:item]; self.matches=a; }
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {return self.matches.count;}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c=COMECell(t,@"pick");NSDictionary *ch=self.matches[p.row];
    COMEItem(c,COMEText(ch[@"name"],@"キャラクター",100),[COCharacterKind(ch) uppercaseString],@"photo",YES);return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    if(p.row>=(NSInteger)self.matches.count)return;
    NSDictionary *ch=self.matches[p.row];
    if(self.search.active) [self.search setActive:NO];
    if(self.choose)self.choose(ch);
    [self.navigationController popViewControllerAnimated:YES];
}
@end

// Gesture editing is local to the composition rectangle, never a system gesture.
@interface COMotionPlacementCanvas : UIView <UIGestureRecognizerDelegate>
@property(nonatomic,strong) UIView *frameBox;
@property(nonatomic,strong) UIImageView *sample;
@property(nonatomic,strong) NSMutableDictionary *clip;
@property(nonatomic) CGFloat aspect;
@property(nonatomic,copy) void (^moved)(void);
@end
@implementation COMotionPlacementCanvas
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){_aspect=1;self.backgroundColor=UIColor.systemGroupedBackgroundColor;
        _frameBox=[UIView new];_frameBox.backgroundColor=UIColor.secondarySystemGroupedBackgroundColor;
        _frameBox.layer.borderColor=UIColor.systemTealColor.CGColor;_frameBox.layer.borderWidth=1;_frameBox.clipsToBounds=YES;[self addSubview:_frameBox];
        _sample=[UIImageView new];_sample.contentMode=UIViewContentModeScaleAspectFit;[_frameBox addSubview:_sample];
        UIPanGestureRecognizer *pan=[[UIPanGestureRecognizer alloc]initWithTarget:self action:@selector(move:)];
        UIPinchGestureRecognizer *pinch=[[UIPinchGestureRecognizer alloc]initWithTarget:self action:@selector(size:)];
        pan.delegate=self;pinch.delegate=self;[_frameBox addGestureRecognizer:pan];[_frameBox addGestureRecognizer:pinch];
    }return self;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return g.view==_frameBox && other.view==_frameBox;
}
- (void)layoutSubviews {
    [super layoutSubviews];CGSize host=self.bounds.size;
    CGFloat h=MAX(1,MIN(host.height-12,(host.width-24)/MAX(.1,_aspect))),w=h*_aspect;
    _frameBox.frame=CGRectMake((host.width-w)*.5,(host.height-h)*.5,w,h);
    CGFloat sc=[_clip[@"scale"] doubleValue];_sample.transform=CGAffineTransformIdentity;
    _sample.bounds=CGRectMake(0,0,w*sc,h*sc);_sample.center=CGPointMake(w*[_clip[@"x"] doubleValue],h*[_clip[@"y"] doubleValue]);
    if([_clip[@"mirror"] boolValue])_sample.transform=CGAffineTransformMakeScale(-1,1);
}
- (void)move:(UIPanGestureRecognizer *)g {
    if(g.state!=UIGestureRecognizerStateChanged && g.state!=UIGestureRecognizerStateEnded)return;
    CGPoint d=[g translationInView:_frameBox];[g setTranslation:CGPointZero inView:_frameBox];
    _clip[@"x"]=@(MAX(0.,MIN(1.,[_clip[@"x"] doubleValue]+d.x/MAX(1.,CGRectGetWidth(_frameBox.bounds)))));
    _clip[@"y"]=@(MAX(0.,MIN(1.,[_clip[@"y"] doubleValue]+d.y/MAX(1.,CGRectGetHeight(_frameBox.bounds)))));
    [self setNeedsLayout];if(_moved)_moved();
}
- (void)size:(UIPinchGestureRecognizer *)g {
    if(g.state!=UIGestureRecognizerStateChanged && g.state!=UIGestureRecognizerStateEnded)return;
    _clip[@"scale"]=@(MAX(.1,MIN(1.,[_clip[@"scale"] doubleValue]*g.scale)));g.scale=1;
    [self setNeedsLayout];if(_moved)_moved();
}
@end

@interface COMotionClipInspector : UITableViewController
@property(nonatomic,strong) NSMutableDictionary *clip;
@property(nonatomic,copy) NSString *assetName;
@property(nonatomic,copy) NSString *assetPath;
@property(nonatomic) CGFloat aspect;
@property(nonatomic,strong) COMotionPlacementCanvas *canvas;
@property(nonatomic) BOOL allowsPeek;
@property(nonatomic,copy) void (^commit)(NSDictionary *);
@end
@implementation COMotionClipInspector
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"コマを編集";
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(accept:)];
    self.tableView.rowHeight=UITableViewAutomaticDimension;self.tableView.estimatedRowHeight=66;
    if(![self.clip[@"blank"] boolValue]&&self.assetPath.length) {
        self.canvas=[[COMotionPlacementCanvas alloc]initWithFrame:CGRectMake(0,0,self.tableView.bounds.size.width,184)];
        self.canvas.aspect=self.aspect;self.canvas.clip=self.clip;
        self.canvas.accessibilityLabel=@"位置プレビュー";self.canvas.accessibilityHint=@"ドラッグで位置、ピンチでサイズを変更。下のスライダーでも調整できます。";
        self.tableView.tableHeaderView=self.canvas;
        __weak __typeof__(self) w=self;self.canvas.moved=^{
            COMotionClipInspector *ss=w;if(!ss)return;
            for(NSInteger r=1;r<=3;r++){UITableViewCell *c=[ss.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:0]];
                NSString *key=[ss keyAt:r];if([c.accessoryView isKindOfClass:UISlider.class])((UISlider *)c.accessoryView).value=[ss.clip[key] floatValue];
                c.detailTextLabel.text=[ss valueForKeyLabel:key];c.accessoryView.accessibilityValue=c.detailTextLabel.text;}
        };
        NSString *path=[self.assetPath copy];dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{
            UIImage *img=COLoadImageAtPath(path,256);dispatch_async(dispatch_get_main_queue(),^{w.canvas.sample.image=img;});}});
    }
}
- (void)accept:(id)sender {if(self.commit)self.commit([self.clip copy]);[self.navigationController popViewControllerAnimated:YES];}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {return [self.clip[@"blank"] boolValue]?1:(self.allowsPeek?7:6);}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {return self.assetName;}
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {return @"枠の中をドラッグで移動、ピンチでサイズ調整。「完了」でこのコマの変更を保存します。";}
- (NSString *)keyAt:(NSInteger)r {return [self.clip[@"blank"] boolValue]?@"hold":@[@"mirror",@"x",@"y",@"scale",@"repeats",@"hold",@"peek"][r];}
- (NSString *)titleForKey:(NSString *)k {
    return @{@"mirror":@"左右反転",@"x":@"横位置",@"y":@"縦位置",@"scale":@"大きさ",@"repeats":@"繰り返し",@"peek":@"端から滑り込む",@"hold":[self.clip[@"blank"] boolValue]?@"非表示の時間":(self.allowsPeek?@"表示する時間":@"最後のコマで待つ")}[k];
}
- (NSString *)valueForKeyLabel:(NSString *)k {
    double v=[self.clip[k] doubleValue];
    if([k isEqual:@"x"])return [NSString stringWithFormat:@"左端 0%% ／ 中央 50%% ／ 右端 100%%\n現在 %.0f%%",v*100];
    if([k isEqual:@"y"])return [NSString stringWithFormat:@"上端 0%% ／ 下端 100%%\n現在 %.0f%%",v*100];
    if([k isEqual:@"scale"])return [NSString stringWithFormat:@"枠に対して %.0f%%",v*100];
    if([k isEqual:@"peek"])return @"GIFの枠の近い側から登場し、中央寄りの指定位置で待って引っ込みます。";
    if([k isEqual:@"hold"]){if(self.allowsPeek && v<=0)return @"指定なし・0.5 秒表示";return [NSString stringWithFormat:@"%.1f 秒",v];}
    if([k isEqual:@"repeats"])return [NSString stringWithFormat:@"%.0f 回",v];
    return @"文字や左右非対称の衣装も反転します";
}
- (void)change:(UIControl *)v {
    NSString *k=[self keyAt:v.tag];NSNumber *n;
    if([v isKindOfClass:UISwitch.class])n=@(((UISwitch *)v).on);
    else if([v isKindOfClass:UISlider.class])n=@(round(((UISlider *)v).value*100)/100.0);
    else n=@(((UIStepper *)v).value);
    self.clip[k]=n;
    UITableViewCell *c=[self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:v.tag inSection:0]];
    c.detailTextLabel.text=[self valueForKeyLabel:k];v.accessibilityValue=c.detailTextLabel.text;[self.canvas setNeedsLayout];
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c=COMECell(t,@"edit");NSString *k=[self keyAt:p.row];c.textLabel.text=[self titleForKey:k];c.detailTextLabel.text=[self valueForKeyLabel:k];
    c.selectionStyle=UITableViewCellSelectionStyleNone;UIControl *control=nil;
    if([k isEqual:@"mirror"]||[k isEqual:@"peek"]){UISwitch *sw=[UISwitch new];sw.on=[self.clip[k] boolValue];control=sw;}
    else if([k isEqual:@"repeats"]||[k isEqual:@"hold"]){UIStepper *s=[UIStepper new];BOOL rep=[k isEqual:@"repeats"];
        s.minimumValue=rep?1:([self.clip[@"blank"] boolValue]?.1:0);s.maximumValue=rep?5:10;s.stepValue=rep?1:.1;s.value=[self.clip[k] doubleValue];control=s;}
    else {UISlider *s=[[UISlider alloc]initWithFrame:CGRectMake(0,0,MAX(60,MIN(150,CGRectGetWidth(t.bounds)*.28)),44)];s.minimumValue=[k isEqual:@"scale"]?.1:0;s.maximumValue=1;s.value=[self.clip[k] floatValue];control=s;}
    control.tag=p.row;control.accessibilityLabel=c.textLabel.text;control.accessibilityValue=c.detailTextLabel.text;
    [control addTarget:self action:@selector(change:) forControlEvents:UIControlEventValueChanged];c.accessoryView=control;return c;
}
@end

// Each preview frame is sampled independently; never builds an array of UIImages.
@interface COMotionPreview : UIView
@property(nonatomic,strong) UIImageView *picture;
@property(nonatomic,strong) UILabel *placeholder;
@end
@implementation COMotionPreview
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){self.clipsToBounds=YES;self.layer.cornerRadius=18;self.opaque=YES;self.contentMode=UIViewContentModeRedraw;
        _picture=[UIImageView new];_picture.contentMode=UIViewContentModeScaleAspectFit;_picture.translatesAutoresizingMaskIntoConstraints=NO;
        _placeholder=[UILabel new];_placeholder.translatesAutoresizingMaskIntoConstraints=NO;_placeholder.text=@"ここに動きが表示されます";
        _placeholder.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];_placeholder.textAlignment=NSTextAlignmentCenter;
        _placeholder.textColor=UIColor.secondaryLabelColor;_placeholder.numberOfLines=0;
        [self addSubview:_picture];[self addSubview:_placeholder];[NSLayoutConstraint activateConstraints:@[
            [_picture.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],[_picture.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_picture.topAnchor constraintEqualToAnchor:self.topAnchor],[_picture.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_placeholder.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],[_placeholder.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_placeholder.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor multiplier:.92]
        ]];}return self;
}
- (void)drawRect:(CGRect)r {
    [UIColor.tertiarySystemGroupedBackgroundColor setFill];UIRectFill(r);
    [UIColor.quaternarySystemFillColor setFill];CGFloat square=14;
    for(NSInteger y=(NSInteger)floor(CGRectGetMinY(r)/square);y*square<CGRectGetMaxY(r);y++)
        for(NSInteger x=(NSInteger)floor(CGRectGetMinX(r)/square);x*square<CGRectGetMaxX(r);x++)
            if((x+y)%2)UIRectFill(CGRectMake(x*square,y*square,square,square));
}
@end

@interface COMotionEditor : UITableViewController
- (instancetype)initWithCharacters:(NSArray<NSDictionary *> *)characters completion:(void (^)(NSData *gif,NSString *name))completion;
@end
@implementation COMotionEditor {
    NSArray<NSDictionary *> *_characters;
    NSMutableArray<NSMutableDictionary *> *_clips;
    NSDictionary<NSString *,NSDictionary *> *_byID;
    void (^_finish)(NSData *,NSString *);
    COMotionPreview *_stage;
    NSData *_product;
    CGImageSourceRef _previewSource;
    NSTimer *_timer;
    NSUInteger _frame,_previewCount,_generation,_seed,_shape;
    BOOL _shuffle,_building,_shown,_active,_previewPaused,_decoding,_registering;
    dispatch_queue_t _decodeQueue;
    NSString *_draftName;
}
- (instancetype)initWithCharacters:(NSArray<NSDictionary *> *)characters completion:(void (^)(NSData *,NSString *))completion {
    if((self=[super initWithStyle:UITableViewStyleInsetGrouped])){
        NSMutableDictionary *m=[NSMutableDictionary new];NSMutableArray *usable=[NSMutableArray new];
        for(id item in ([characters isKindOfClass:NSArray.class]?characters:@[])){
            if(![item isKindOfClass:NSDictionary.class])continue;
            NSString *cid=item[@"id"];if(![cid isKindOfClass:NSString.class]||!cid.length||cid.length>128||m[cid])continue;
            NSDictionary *c=[item copy];m[cid]=c;[usable addObject:c];
        }
        _characters=[usable copy];
        _byID=m;_finish=[completion copy];_clips=[NSMutableArray new];_seed=arc4random();_draftName=@"マイモーション";
        _decodeQueue=dispatch_queue_create("jp.charaoverlay.studio.preview",DISPATCH_QUEUE_SERIAL);
        [self readRecipe:[NSUserDefaults.standardUserDefaults dictionaryForKey:COMEDraftKey]];
    }return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"モーションスタジオ";
    self.tableView.rowHeight=UITableViewAutomaticDimension;self.tableView.estimatedRowHeight=64;self.tableView.keyboardDismissMode=UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close:)];
    self.navigationItem.rightBarButtonItem=self.editButtonItem;
    _stage=[[COMotionPreview alloc]initWithFrame:CGRectZero];
    _stage.isAccessibilityElement=YES;_stage.accessibilityLabel=@"動きのプレビュー";
    NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(appPaused:) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(appResumed:) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)viewDidAppear:(BOOL)animated {[super viewDidAppear:animated];_shown=YES;_active=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;[self scheduleFrame:0];}
- (void)viewWillDisappear:(BOOL)animated {[super viewWillDisappear:animated];_shown=NO;[self stopClock];}
- (void)dealloc {[_timer invalidate];if(_previewSource)CFRelease(_previewSource);[NSNotificationCenter.defaultCenter removeObserver:self];}
- (void)appPaused:(NSNotification *)n {_active=NO;[self stopClock];}
- (void)appResumed:(NSNotification *)n {_active=YES;[self scheduleFrame:0];}
- (void)close:(id)sender {if(_registering)return;[self dismissViewControllerAnimated:YES completion:nil];}
- (void)stopClock {[_timer invalidate];_timer=nil;}
- (void)dropPreview {
    [self stopClock];if(_previewSource){CFRelease(_previewSource);_previewSource=NULL;}_frame=0;_previewCount=0;_product=nil;_previewPaused=NO;
    _stage.picture.image=nil;_stage.placeholder.hidden=NO;_stage.placeholder.text=@"「プレビューを作る」で動きを確認";
}
- (void)scheduleFrame:(NSTimeInterval)after {
    if(!_active||!_shown||!_previewSource||_timer||_decoding||_previewPaused)return;
    __weak __typeof__(self) w=self;
    _timer=[NSTimer timerWithTimeInterval:MAX(.001,after) repeats:NO block:^(NSTimer *tm){[w decodeNext];}];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)decodeNext {
    _timer=nil;
    if(!_shown||!_active||!_previewSource||_decoding||_previewPaused)return;
    const NSUInteger gen=_generation, ix=_frame, count=_previewCount;
    if(!count||ix>=count)return;
    // Retain this immutable source only for the single scheduled decode.
    CGImageSourceRef src=(CGImageSourceRef)CFRetain(_previewSource);
    _decoding=YES;__weak __typeof__(self) w=self;
    dispatch_async(_decodeQueue, ^{@autoreleasepool{
        NSDictionary *opts=@{(__bridge NSString *)kCGImageSourceShouldCache:@NO,(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                             (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@512,(__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES};
        NSDictionary *props=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,ix,NULL));
        NSDictionary *gif=props[(__bridge NSString *)kCGImagePropertyGIFDictionary];
        NSNumber *d=gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime]?:gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime];
        double hold=COMEValue(d,.02,655.35,.1);
        CGImageRef frame=CGImageSourceCreateThumbnailAtIndex(src,ix,(__bridge CFDictionaryRef)opts);
        UIImage *img=frame?[UIImage imageWithCGImage:frame]:nil;if(frame)CGImageRelease(frame);CFRelease(src);
        dispatch_async(dispatch_get_main_queue(), ^{
            COMotionEditor *s=w;if(!s)return;s->_decoding=NO;
            if(s->_generation!=gen){[s scheduleFrame:0];return;}
            if(!s->_shown||!s->_active||s->_previewPaused)return;
            if(!img){[s dropPreview];s->_stage.placeholder.text=@"プレビュー画像を開けませんでした。";[s.tableView reloadData];return;}
            s->_stage.picture.image=img;s->_stage.placeholder.hidden=YES;s->_frame=(ix+1)%count;
            if(count>1)[s scheduleFrame:hold];
        });
    }});
}
- (void)readRecipe:(id)raw {
    if(![raw isKindOfClass:NSDictionary.class]||![raw[@"clips"] isKindOfClass:NSArray.class])return;
    [_clips removeAllObjects];NSArray *entries=raw[@"clips"];
    for(NSUInteger i=0;i<MIN(COMEStepLimit,entries.count);i++){NSDictionary *v=entries[i];NSMutableDictionary *c=COMEClip(v);if(c)[_clips addObject:c];}
    _shape=(NSUInteger)COMEValue(raw[@"shape"],0,2,0);_shuffle=COMEValue(raw[@"shuffle"],0,1,0)>0;
    _seed=(NSUInteger)COMEValue(raw[@"seed"],0,UINT32_MAX,_seed);_draftName=COMEText(raw[@"name"],@"マイモーション",80);
}
- (NSDictionary *)recipe {return @{@"v":@1,@"clips":[_clips copy],@"shape":@(_shape),@"shuffle":@(_shuffle),@"seed":@(_seed),@"name":_draftName?:@"マイモーション"};}
- (void)persist { [NSUserDefaults.standardUserDefaults setObject:[self recipe] forKey:COMEDraftKey]; }
- (void)changed {
    _generation++;[self dropPreview];[self persist];[self.tableView reloadData];
}
- (void)alert:(NSString *)title text:(NSString *)text {
    if(self.presentedViewController)return;
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)menu:(UIAlertController *)a at:(NSIndexPath *)p {
    UITableViewCell *cell=[self.tableView cellForRowAtIndexPath:p];
    a.popoverPresentationController.sourceView=cell?:self.view;
    a.popoverPresentationController.sourceRect=cell?cell.bounds:CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    [a addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (NSString *)clipName:(NSDictionary *)c {
    return [c[@"blank"] boolValue]?@"何も表示しない":COMEText(_byID[c[@"id"]][@"name"],@"登録素材なし",100);
}
- (BOOL)spaceFor:(NSUInteger)n {
    if(n<=COMEStepLimit-_clips.count)return YES;
    [self alert:@"コマ数の上限" text:@"1本のタイムラインには24コマまで登録できます。"];return NO;
}
- (void)pickForTemplate:(BOOL)preset {
    if(![self spaceFor:preset?3:1])return;
    if(!_characters.count){[self alert:@"素材がありません" text:@"ライブラリにPNGまたはGIFを登録してから開いてください。"];return;}
    COMotionAssetPicker *p=[[COMotionAssetPicker alloc]initWithStyle:UITableViewStyleInsetGrouped];p.items=_characters;
    __weak __typeof__(self) weakSelf=self;p.choose=^(NSDictionary *asset){
        COMotionEditor *s=weakSelf;if(!s||![asset isKindOfClass:NSDictionary.class]||![asset[@"id"] isKindOfClass:NSString.class]||!s->_byID[asset[@"id"]]||![s spaceFor:preset?3:1])return;
        if(preset){BOOL still=[COCharacterKind(asset) isEqualToString:@"png"];[s->_clips addObject:COMEClip(@{@"id":asset[@"id"],@"peek":@(still),@"x":@0.04,@"y":@.55,@"scale":@.68,@"hold":@.35})];
            [s->_clips addObject:COMEClip(@{@"blank":@YES,@"hold":@.8})];
            [s->_clips addObject:COMEClip(@{@"id":asset[@"id"],@"peek":@(still),@"x":@.96,@"y":@.55,@"mirror":@YES,@"scale":@.68,@"hold":@.35})];
        } else [s->_clips addObject:COMEClip(@{@"id":asset[@"id"]})];[s changed];
    };[self.navigationController pushViewController:p animated:YES];
}
- (void)editClip:(NSInteger)i {
    if(i<0||i>=(NSInteger)_clips.count)return;NSMutableDictionary *original=_clips[i];COMotionClipInspector *p=[[COMotionClipInspector alloc]initWithStyle:UITableViewStyleInsetGrouped];
    p.clip=[original mutableCopy];p.assetName=[self clipName:original];NSDictionary *asset=_byID[original[@"id"]];
    p.assetPath=asset?COImagePathForCharacter(asset):nil;p.allowsPeek=asset&&[COCharacterKind(asset) isEqualToString:@"png"];p.aspect=_shape==1?(288./512.):(_shape==2?(512./288.):1.);
    __weak __typeof__(self) w=self;p.commit=^(NSDictionary *clip){
        COMotionEditor *s=w;if(!s)return;NSUInteger idx=[s->_clips indexOfObjectIdenticalTo:original];if(idx==NSNotFound)return;
        NSMutableDictionary *value=COMEClip(clip);if(value){s->_clips[idx]=value;[s changed];}
    };[self.navigationController pushViewController:p animated:YES];
}
- (void)buildPreview {
    if(_building||!_clips.count||self.presentedViewController)return;
    NSMutableArray *resolved=[NSMutableArray arrayWithCapacity:_clips.count];NSUInteger n=0;
    for (NSDictionary *clip in _clips){n++;NSMutableDictionary *r=[clip mutableCopy];
        if(![r[@"blank"] boolValue]){NSDictionary *ch=_byID[r[@"id"]];NSString *path=ch?COImagePathForCharacter(ch):nil;
            if(!path.length){[self alert:@"素材が見つかりません" text:[NSString stringWithFormat:@"%lu番のコマを削除して、登録済み素材から追加し直してください。",(unsigned long)n]];return;}
            r[@"path"]=path;r[@"name"]=[self clipName:clip];
            if(![COCharacterKind(ch) isEqualToString:@"png"]) r[@"peek"]=@NO;
        }[resolved addObject:[r copy]];
    }
    [self stopClock];[self dropPreview];NSUInteger gen=++_generation;_building=YES;
    NSUInteger w=_shape==1?288:(_shape==2?512:360),h=_shape==1?512:(_shape==2?288:360),seed=_seed;BOOL shuffle=_shuffle;
    NSArray *steps=[resolved copy];
    _stage.placeholder.text=@"モーションを書き出しています…";[self.tableView reloadData];
    __weak __typeof__(self) weakSelf=self;dispatch_async(COMERenderQueue(), ^{@autoreleasepool{
        if(!weakSelf)return;
        NSString *why=nil;NSData *data=COMotionRender(steps,w,h,shuffle,seed,&why);
        dispatch_async(dispatch_get_main_queue(), ^{
            COMotionEditor *s=weakSelf;if(!s)return;s->_building=NO;
            if(s->_generation!=gen){[s.tableView reloadData];return;}
            if(!data.length){s->_stage.placeholder.text=@"素材やコマ数を確認してください。";
                if(s->_shown)[s alert:@"プレビューを作れませんでした" text:why?:@"入力画像を開けませんでした。"];[s.tableView reloadData];return;}
            NSDictionary *opts=@{(__bridge NSString *)kCGImageSourceShouldCache:@NO};
            s->_previewSource=CGImageSourceCreateWithData((__bridge CFDataRef)data,(__bridge CFDictionaryRef)opts);
            s->_previewCount=s->_previewSource?CGImageSourceGetCount(s->_previewSource):0;
            if(!s->_previewCount){[s dropPreview];[s alert:@"GIFを読み取れませんでした" text:@"素材の組み合わせを変更して試してください。"];[s.tableView reloadData];return;}
            s->_product=data;s->_frame=0;s->_previewPaused=NO;s->_stage.placeholder.text=@"先頭コマを表示中…";
            [s.tableView reloadData];[s scheduleFrame:0];
        });
    }});
}
- (void)registerProduct {
    if(_registering||_building||!_product.length||!_finish)return;
    NSData *gif=_product;NSString *name=_draftName;void(^done)(NSData *,NSString *)=[_finish copy];_registering=YES;_finish=nil;
    [self stopClock];[self persist];
    UIViewController *presenter=self.navigationController.presentingViewController?:self.presentingViewController;
    if(presenter){[presenter dismissViewControllerAnimated:YES completion:^{done(gif,name);}];}
    else {[self.navigationController popViewControllerAnimated:NO];done(gif,name);}
}
- (NSArray *)savedRecipes {
    id stored=[NSUserDefaults.standardUserDefaults arrayForKey:@"jp.charaoverlay.studio.motion.saved.v1"];
    if(![stored isKindOfClass:NSArray.class])return @[];
    NSMutableArray *ok=[NSMutableArray new];for(id r in stored){if([r isKindOfClass:NSDictionary.class]&&[r[@"clips"] isKindOfClass:NSArray.class]&&[r[@"name"] isKindOfClass:NSString.class])[ok addObject:r];if(ok.count==16)break;}return ok;
}
- (void)nameRecipe:(BOOL)save {
    if(self.presentedViewController)return;
    if(save && [self savedRecipes].count>=16){[self alert:@"保存枠がいっぱいです" text:@"「保存済みレシピ」で不要なレシピを削除してください。"];return;}
    UIAlertController *a=[UIAlertController alertControllerWithTitle:save?@"編集用レシピを保存":@"モーションの名前" message:save?@"コマの並びと設定を端末に保存します。元の画像は複製しません。":nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f){f.text=self->_draftName;f.clearButtonMode=UITextFieldViewModeWhileEditing;}];
    [a addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *dialog=a;
    [a addAction:[UIAlertAction actionWithTitle:save?@"新規保存":@"変更" style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
        NSString *name=COMEText([dialog.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet],@"マイモーション",80);
        if(save){NSMutableArray *items=[[self savedRecipes] mutableCopy];
            if(items.count>=16){dispatch_async(dispatch_get_main_queue(), ^{[self alert:@"保存枠がいっぱいです" text:@"「保存済みレシピ」で不要なレシピを削除してください。"];});return;}
            self->_draftName=name;[items addObject:[self recipe]];[NSUserDefaults.standardUserDefaults setObject:items forKey:@"jp.charaoverlay.studio.motion.saved.v1"];
        } else self->_draftName=name;
        [self persist];[self.tableView reloadData];
    }]];[self presentViewController:a animated:YES completion:nil];
}
- (void)chooseLibrary:(NSIndexPath *)p remove:(BOOL)remove {
    NSArray<NSDictionary *> *items=[self savedRecipes];
    if(!items.count){[self alert:@"保存済みレシピはありません" text:@"編集中のタイムラインは自動保存されます。好きな組み合わせは「レシピを保存」で別に残せます。"];return;}
    UIAlertController *a=[UIAlertController alertControllerWithTitle:remove?@"削除するレシピ":@"保存済みレシピ" message:remove?@"登録済みのキャラやGIFは削除されません。":@"読み込むと今の下書きが置き換わります。" preferredStyle:UIAlertControllerStyleActionSheet];
    [items enumerateObjectsUsingBlock:^(NSDictionary *r,NSUInteger i,BOOL *stop){
        NSString *label=[NSString stringWithFormat:@"%lu. %@ · %luコマ",(unsigned long)i+1,COMEText(r[@"name"],@"モーション",80),(unsigned long)[r[@"clips"] count]];
        [a addAction:[UIAlertAction actionWithTitle:label style:remove?UIAlertActionStyleDestructive:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
            if(remove){
                UIAlertController *v=[UIAlertController alertControllerWithTitle:@"このレシピを削除しますか？" message:label preferredStyle:UIAlertControllerStyleAlert];
                [v addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
                [v addAction:[UIAlertAction actionWithTitle:@"削除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){
                    NSMutableArray *fresh=[[self savedRecipes] mutableCopy];if(i<fresh.count&&[fresh[i] isEqual:r]){
                        [fresh removeObjectAtIndex:i];[NSUserDefaults.standardUserDefaults setObject:fresh forKey:@"jp.charaoverlay.studio.motion.saved.v1"];[self.tableView reloadData];}
                }]];dispatch_async(dispatch_get_main_queue(), ^{[self presentViewController:v animated:YES completion:nil];});
            } else {[self readRecipe:r];[self changed];}
        }]];
    }];[self menu:a at:p];
}
- (NSString *)shapeName {return @[@"正方形 · 360 × 360",@"縦長 · 288 × 512",@"横長 · 512 × 288"][_shape];}
- (void)shapeMenu:(NSIndexPath *)p {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"GIFの形" message:@"枠内に素材を配置します。常駐先での枠の位置・サイズは別に調整できます。" preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *items=@[@"正方形（360 × 360）",@"縦長（288 × 512）",@"横長（512 × 288）"];
    for(NSUInteger i=0;i<3;i++)[a addAction:[UIAlertAction actionWithTitle:i==_shape?[@"✓ " stringByAppendingString:items[i]]:items[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){self->_shape=i;[self changed];}]];
    [self menu:a at:p];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {return 5;}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {return s==0?3:(s==1?_clips.count:(s==2?3:(s==3?(_shuffle?4:3):3)));}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {
    return @[@"STAGE　／　プレビュー",[NSString stringWithFormat:@"TIMELINE　／　%lu コマ",(unsigned long)_clips.count],@"素材をつなぐ",@"書き出し設定",@"編集用ライブラリ"][s];
}
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    if(s==0)return @"元画像は変更せず、透過GIFを新しいキャラとして登録します。";
    if(s==1)return _clips.count?@"コマをタップして位置と向きを調整。「編集」で並べ替え・削除。":@"まだコマがありません。「左右から覗く」を選ぶと素材1つで始められます。";
    if(s==3)return @"位置はGIFの枠内です。シャッフルは今回の書き出し順を決める機能で、完成GIFは同じ順番を繰り返します。";
    if(s==4)return @"編集中の下書きは自動保存。保存レシピは最大16件。素材を削除すると、そのコマは差し替えが必要です。";
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    NSInteger s=p.section,r=p.row;
    if(s==0 && r==0){
        UITableViewCell *c=COMECell(t,@"stage");c.selectionStyle=UITableViewCellSelectionStyleNone;
        if(_stage.superview!=c.contentView){[_stage removeFromSuperview];_stage.translatesAutoresizingMaskIntoConstraints=NO;[c.contentView addSubview:_stage];UILayoutGuide *g=c.contentView.layoutMarginsGuide;
            [NSLayoutConstraint activateConstraints:@[[_stage.topAnchor constraintEqualToAnchor:g.topAnchor],[_stage.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],[_stage.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],[_stage.trailingAnchor constraintEqualToAnchor:g.trailingAnchor]]];
            NSLayoutConstraint *height=[_stage.heightAnchor constraintEqualToConstant:184];height.priority=999;height.active=YES;
        }
        _stage.accessibilityValue=_product.length?(_previewPaused?@"一時停止":@"再生中"):@"未作成";return c;
    }
    UITableViewCell *c=COMECell(t,@"item");
    if(s==0&&r==1){COMEItem(c,_building?@"書き出し中…":(_product?(_previewPaused?@"プレビューを再開":@"プレビューを一時停止"):@"プレビューを作る"),
            _building?@"大きなGIFは時間がかかる場合があります":(_product?[NSString stringWithFormat:@"%lu フレーム · %.1f MB",(unsigned long)_previewCount,_product.length/1000000.0]:@"作成したGIFそのものを再生"),_product&&!_previewPaused?@"pause.circle":@"play.circle",_clips.count&&!_building);}
    else if(s==0){COMEItem(c,@"新しいキャラとして登録",_product?@"登録前に名前を変更できます":@"先にプレビューを作成してください",@"plus.circle.fill",_product!=nil&&!_building);}
    else if(s==1){NSDictionary *v=_clips[r];BOOL blank=[v[@"blank"] boolValue];
        NSString *sub=blank?[NSString stringWithFormat:@"%.1f 秒非表示",[v[@"hold"] doubleValue]]:[NSString stringWithFormat:@"%.0f%%, %.0f%% · %.0f%% サイズ · %@ 回%@",
            [v[@"x"] doubleValue]*100,[v[@"y"] doubleValue]*100,[v[@"scale"] doubleValue]*100,v[@"repeats"],[v[@"mirror"] boolValue]?@" · 左右反転":@""];
        if([v[@"peek"] boolValue]&&!blank)sub=[sub stringByAppendingString:@" · 覗く"];
        COMEItem(c,[NSString stringWithFormat:@"%02ld   %@",(long)r+1,[self clipName:v]],sub,blank?@"eye.slash":@"film",YES);}
    else if(s==2){COMEItem(c,@[@"素材を追加",@"何も表示しない時間を追加",@"左右から覗く"][r],
                             @[@"ライブラリのPNG・GIFから選択",@"透明なコマで動きに間をつくる",@"枠の左 → 間 → 右（反転）。PNGは端から登場し、GIFは元の動きを再生"][r],
                             @[@"photo.badge.plus",@"clock",@"arrow.left.and.right"][r],YES);}
    else if(s==3){
        if(r==0)COMEItem(c,@"名前",_draftName,@"pencil",YES);
        if(r==1)COMEItem(c,@"書き出す枠の形",[self shapeName],@"aspectratio",YES);
        if(r==2){COMEItem(c,@"順番をシャッフル",_shuffle?@"オン・この並びを固定":@"オフ・タイムラインの順で再生",@"shuffle",NO);
            UISwitch *sw=[UISwitch new];sw.on=_shuffle;sw.accessibilityLabel=@"書き出し順をシャッフル";[sw addTarget:self action:@selector(shuffleChanged:) forControlEvents:UIControlEventValueChanged];c.accessoryView=sw;}
        if(r==3)COMEItem(c,@"別の並びを試す",[NSString stringWithFormat:@"現在の種番号 %lu",(unsigned long)_seed],@"dice",YES);
    }else{
        NSUInteger n=[self savedRecipes].count;COMEItem(c,@[@"レシピを保存",@"保存済みレシピを読み込む",@"保存済みレシピを削除"][r],
            r==0?@"画像を複製せず、順番と配置だけ保存":[NSString stringWithFormat:@"%lu 件",(unsigned long)n],
            @[@"square.and.arrow.down",@"books.vertical",@"trash"][r],YES);}
    return c;
}
- (void)shuffleChanged:(UISwitch *)s {_shuffle=s.isOn;[self changed];}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    [t deselectRowAtIndexPath:p animated:YES];if(self.presentedViewController||self.editing)return;
    NSInteger s=p.section,r=p.row;
    if(s==0&&r==1){if(_product&&!_building){_previewPaused=!_previewPaused;[self stopClock];if(!_previewPaused)[self scheduleFrame:0];[t reloadData];}else [self buildPreview];}
    else if(s==0&&r==2)[self registerProduct];
    else if(s==1)[self editClip:r];
    else if(s==2){if(r==0)[self pickForTemplate:NO];if(r==1&&[self spaceFor:1]){[_clips addObject:COMEClip(@{@"blank":@YES,@"hold":@1})];[self changed];}if(r==2)[self pickForTemplate:YES];}
    else if(s==3){if(r==0)[self nameRecipe:NO];if(r==1)[self shapeMenu:p];if(r==3){_seed=arc4random();[self changed];}}
    else if(s==4){if(r==0){if(_clips.count)[self nameRecipe:YES];else [self alert:@"タイムラインが空です" text:@"最初のコマを追加してください。"];}else [self chooseLibrary:p remove:r==2];}
}
- (BOOL)tableView:(UITableView *)t canEditRowAtIndexPath:(NSIndexPath *)p {return p.section==1;}
- (BOOL)tableView:(UITableView *)t canMoveRowAtIndexPath:(NSIndexPath *)p {return p.section==1;}
- (NSIndexPath *)tableView:(UITableView *)t targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from toProposedIndexPath:(NSIndexPath *)to {
    if(to.section<1)return [NSIndexPath indexPathForRow:0 inSection:1];
    if(to.section>1)return [NSIndexPath indexPathForRow:MAX(0,(NSInteger)_clips.count-1) inSection:1];
    return to;
}
- (void)tableView:(UITableView *)t moveRowAtIndexPath:(NSIndexPath *)a toIndexPath:(NSIndexPath *)b {
    if(a.section!=1||b.section!=1||a.row>=(NSInteger)_clips.count||b.row>=(NSInteger)_clips.count)return;
    NSMutableDictionary *c=_clips[a.row];[_clips removeObjectAtIndex:a.row];[_clips insertObject:c atIndex:b.row];_generation++;[self dropPreview];[self persist];
    dispatch_async(dispatch_get_main_queue(),^{[self.tableView reloadData];});
}
- (void)tableView:(UITableView *)t commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)p {
    if(style!=UITableViewCellEditingStyleDelete||p.section!=1||p.row>=(NSInteger)_clips.count)return;
    [_clips removeObjectAtIndex:p.row];[self changed];
}
@end
