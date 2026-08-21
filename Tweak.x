#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// roothide 提供 jbroot()，把 rootfs 路径转成随机 jbroot 真实路径；
// 非 roothide（rootless）工具链没有此头文件，用 /var/jb 回退。
#if __has_include(<roothide.h>)
#import <roothide.h>
#define MW_HAS_ROOTHIDE 1
#else
#define MW_HAS_ROOTHIDE 0
#endif

// ===== 私有类声明 =====
@interface SBIconScrollView : UIScrollView
@end

// ===== Associated object keys =====
static char kMWBaseViewKey;
static char kMWAnimateViewKey;
static char kMWBreathViewKey;
static char kMWSetupDoneKey;
static char kMWGestureDelegateKey;

// ===== 全局状态 =====
static NSArray<NSString *> *gWallpaperList = nil;
static NSInteger gCurrentIndex = 0;
static BOOL gIsBreathing = NO;
static BOOL gBaseLoaded = NO;   // 底图是否成功加载（诊断用）
static BOOL gHUDShown = NO;     // 诊断浮层是否已显示过

static BOOL gEnableTap = YES;
static BOOL gEnableBreath = YES;
static BOOL gEnableSwipe = YES;
static NSTimeInterval gAnimDuration = 0.6;

// ===== 路径工具 =====
// 把以 / 开头的 rootfs 绝对路径解析成当前越狱环境的真实路径。
static NSString *MWResolve(NSString *rootfsPath) {
#if MW_HAS_ROOTHIDE
    return jbroot(rootfsPath);
#else
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb"]) {
        return [@"/var/jb" stringByAppendingString:rootfsPath];
    }
    return rootfsPath;
#endif
}

// 壁纸包安装目录：dpkg 把素材装在 rootfs 的 /Library/MyWallpaper/Wallpapers，
// 在 roothide 上真实路径位于随机 jbroot 内，必须经 MWResolve 解析。
static NSString *MWWallpaperDir(void) {
    return MWResolve(@"/Library/MyWallpaper/Wallpapers");
}

static void MWReloadPrefs(void) {
    // /var/mobile 是用户家目录，各越狱环境一致（不在 jbroot 内），路径保持字面量。
    NSString *prefsPath = @"/var/mobile/Library/Preferences/com.yourname.mywallpaper.plist";
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:prefsPath];
    if (prefs) {
        gEnableTap = prefs[@"enableTapEffect"] ? [prefs[@"enableTapEffect"] boolValue] : YES;
        gEnableBreath = prefs[@"enableBreath"] ? [prefs[@"enableBreath"] boolValue] : YES;
        gEnableSwipe = prefs[@"enableSwipe"] ? [prefs[@"enableSwipe"] boolValue] : YES;
        gAnimDuration = prefs[@"animationDuration"] ? [prefs[@"animationDuration"] doubleValue] : 0.6;
    }
}

static void MWPrefsCallback(CFNotificationCenterRef center, void *observer,
                            CFStringRef name, const void *object,
                            CFDictionaryRef info) {
    MWReloadPrefs();
}

// 遍历所有已挂载壁纸层的宿主窗口（不再依赖私有壁纸类是否存在）
static void MWForEachHost(void (^block)(UIImageView *baseView, UIImageView *animateView, UIView *breathView)) {
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        UIImageView *baseView = objc_getAssociatedObject(w, &kMWBaseViewKey);
        if (!baseView) continue;
        UIImageView *animateView = objc_getAssociatedObject(w, &kMWAnimateViewKey);
        UIView *breathView = objc_getAssociatedObject(w, &kMWBreathViewKey);
        if (block) block(baseView, animateView, breathView);
    }
}

// ===== 壁纸加载 =====
static void MWLoadWallpaperList(void) {
    NSString *wallDir = MWWallpaperDir();
    NSArray *dirs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:wallDir error:nil];
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *d in dirs) {
        NSString *fullPath = [wallDir stringByAppendingPathComponent:d];
        BOOL isDir = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:fullPath isDirectory:&isDir] && isDir) {
            NSString *basePng = [fullPath stringByAppendingPathComponent:@"base.png"];
            if ([[NSFileManager defaultManager] fileExistsAtPath:basePng]) {
                [valid addObject:d];
            }
        }
    }
    gWallpaperList = [valid sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    gCurrentIndex = 0;
}

static void MWLoadWallpaperAtIndex(NSInteger index) {
    if (index < 0 || index >= (NSInteger)gWallpaperList.count) return;
    gCurrentIndex = index;
    NSString *wallName = gWallpaperList[index];
    NSString *wallPath = [MWWallpaperDir() stringByAppendingPathComponent:wallName];
    NSString *basePath = [wallPath stringByAppendingPathComponent:@"base.png"];
    UIImage *baseImage = [UIImage imageWithContentsOfFile:basePath];
    gBaseLoaded = (baseImage != nil);

    NSString *framesDir = [wallPath stringByAppendingPathComponent:@"tap_frames"];
    NSArray *frameFiles = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:framesDir error:nil];
    frameFiles = [frameFiles sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    NSMutableArray<UIImage *> *frames = [NSMutableArray array];
    for (NSString *file in frameFiles) {
        NSString *ext = [[file pathExtension] lowercaseString];
        if ([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) {
            NSString *fullPath = [framesDir stringByAppendingPathComponent:file];
            UIImage *img = [UIImage imageWithContentsOfFile:fullPath];
            if (img) [frames addObject:img];
        }
    }

    MWForEachHost(^(UIImageView *baseView, UIImageView *animateView, UIView *breathView) {
        baseView.image = baseImage;
        animateView.animationImages = frames;
        animateView.animationDuration = gAnimDuration;
        animateView.animationRepeatCount = 1;
    });
}

// ===== 手势动作 =====
static void MWPlayTapEffect(void) {
    if (!gEnableTap) return;
    MWForEachHost(^(UIImageView *baseView, UIImageView *animateView, UIView *breathView) {
        if (animateView.hidden) {
            animateView.animationDuration = gAnimDuration;
            animateView.hidden = NO;
            [animateView startAnimating];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gAnimDuration * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [animateView stopAnimating];
                animateView.hidden = YES;
            });
        }
    });
}

static void MWStartBreath(void) {
    if (!gEnableBreath || gIsBreathing) return;
    gIsBreathing = YES;
    MWForEachHost(^(UIImageView *baseView, UIImageView *animateView, UIView *breathView) {
        [UIView animateWithDuration:0.8 delay:0
                            options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse
                         animations:^{
            breathView.alpha = 1;
            baseView.transform = CGAffineTransformMakeScale(1.02, 1.02);
        } completion:nil];
    });
}

static void MWStopBreath(void) {
    gIsBreathing = NO;
    MWForEachHost(^(UIImageView *baseView, UIImageView *animateView, UIView *breathView) {
        [UIView animateWithDuration:0.3 animations:^{
            breathView.alpha = 0;
            baseView.transform = CGAffineTransformIdentity;
        }];
    });
}

static void MWSwitchWallpaper(BOOL next) {
    if (!gEnableSwipe || gWallpaperList.count <= 1) return;
    NSInteger newIndex = next ? gCurrentIndex + 1 : gCurrentIndex - 1;
    if (newIndex < 0) newIndex = (NSInteger)gWallpaperList.count - 1;
    if (newIndex >= (NSInteger)gWallpaperList.count) newIndex = 0;
    MWLoadWallpaperAtIndex(newIndex);
}

// ===== 诊断浮层 =====
// 首次装载后在屏幕顶部弹一个半透明信息条，报告插件到底跑到哪一步、
// 壁纸目录解析成了什么、找到几个壁纸包、底图有没有读进来。几秒后自动消失。
static void MWShowDiagnostics(UIWindow *hostWindow) {
    if (gHUDShown) return;
    gHUDShown = YES;

    NSString *dir = MWWallpaperDir();
    BOOL dirExists = [[NSFileManager defaultManager] fileExistsAtPath:dir];
    NSString *msg = [NSString stringWithFormat:
        @"[MyWallpaper 诊断]\n"
        @"roothide 编译: %@\n"
        @"壁纸目录: %@\n"
        @"目录存在: %@\n"
        @"壁纸包数量: %ld\n"
        @"底图已加载: %@\n"
        @"手势层(SBIconScrollView): 已挂载",
        MW_HAS_ROOTHIDE ? @"是" : @"否(rootless/var/jb)",
        dir,
        dirExists ? @"是" : @"否",
        (long)gWallpaperList.count,
        gBaseLoaded ? @"是" : @"否"];

    dispatch_async(dispatch_get_main_queue(), ^{
        UILabel *hud = [[UILabel alloc] init];
        hud.numberOfLines = 0;
        hud.text = msg;
        hud.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        hud.textColor = [UIColor whiteColor];
        hud.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
        hud.textAlignment = NSTextAlignmentLeft;
        hud.layer.cornerRadius = 10;
        hud.layer.masksToBounds = YES;
        hud.userInteractionEnabled = NO;
        CGFloat w = hostWindow.bounds.size.width - 40;
        CGSize fit = [hud sizeThatFits:CGSizeMake(w - 24, CGFLOAT_MAX)];
        hud.frame = CGRectMake(20, 70, w, fit.height + 24);
        [hostWindow addSubview:hud];   // 作为最上层子视图，保证盖在图标之上可见
        [hostWindow bringSubviewToFront:hud];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.5 animations:^{ hud.alpha = 0; }
                             completion:^(BOOL f){ [hud removeFromSuperview]; }];
        });
    });
}

// ===== 壁纸层挂载（不再依赖 _SBWallpaperWindow）=====
// 直接把底图/动画/呼吸三层插到桌面图标所在窗口的最底层（图标之下）。
// 这样无论 iOS 版本壁纸私有类叫什么，都能显示。
static void MWMountWallpaperOnWindow(UIWindow *w) {
    if (!w) return;
    if (objc_getAssociatedObject(w, &kMWBaseViewKey)) return;  // 已挂载

    CGRect bounds = w.bounds;
    UIViewAutoresizing flex = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    UIImageView *baseView = [[UIImageView alloc] initWithFrame:bounds];
    baseView.contentMode = UIViewContentModeScaleAspectFill;
    baseView.clipsToBounds = YES;
    baseView.userInteractionEnabled = NO;
    baseView.autoresizingMask = flex;
    [w insertSubview:baseView atIndex:0];
    objc_setAssociatedObject(w, &kMWBaseViewKey, baseView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIImageView *animateView = [[UIImageView alloc] initWithFrame:bounds];
    animateView.contentMode = UIViewContentModeScaleAspectFill;
    animateView.clipsToBounds = YES;
    animateView.hidden = YES;
    animateView.userInteractionEnabled = NO;
    animateView.autoresizingMask = flex;
    [w insertSubview:animateView aboveSubview:baseView];
    objc_setAssociatedObject(w, &kMWAnimateViewKey, animateView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *breathView = [[UIView alloc] initWithFrame:bounds];
    breathView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
    breathView.alpha = 0;
    breathView.userInteractionEnabled = NO;
    breathView.autoresizingMask = flex;
    [w insertSubview:breathView aboveSubview:animateView];
    objc_setAssociatedObject(w, &kMWBreathViewKey, breathView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // 首次挂载时读取一次偏好设置，并注册 Darwin 通知监听设置变更
    static dispatch_once_t prefsOnce;
    dispatch_once(&prefsOnce, ^{
        MWReloadPrefs();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, MWPrefsCallback,
                                        CFSTR("com.yourname.mywallpaper/ReloadPrefs"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });

    static dispatch_once_t loadOnce;
    dispatch_once(&loadOnce, ^{ MWLoadWallpaperList(); });
    if (gWallpaperList.count > 0) {
        MWLoadWallpaperAtIndex(gCurrentIndex);
    }

    MWShowDiagnostics(w);
}

// ===== 手势代理（用 %subclass 创建独立类，避免覆盖 SBIconScrollView 原有方法）=====
%subclass MWGestureDelegate : NSObject <UIGestureRecognizerDelegate>
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    // 触摸在图标或控件上时不触发，避免与图标点击/长按冲突
    UIView *v = touch.view;
    while (v) {
        if ([v isKindOfClass:[UIControl class]]) return NO;
        NSString *cls = NSStringFromClass([v class]);
        if ([cls containsString:@"SBIconView"] || [cls containsString:@"SBDock"] ||
            [cls containsString:@"SBIconImageView"]) return NO;
        v = v.superview;
    }
    return YES;
}
%end

// ===== Hook: SBIconScrollView —— 挂载壁纸层 + 注册手势 =====
%group IconScrollViewHook
%hook SBIconScrollView
- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;

    // 把壁纸三层挂到桌面所在窗口最底层（图标之下）。不依赖任何私有壁纸类。
    MWMountWallpaperOnWindow(self.window);

    NSNumber *done = objc_getAssociatedObject(self, &kMWSetupDoneKey);
    if (done.boolValue) return;
    objc_setAssociatedObject(self, &kMWSetupDoneKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    id delegate = [[%c(MWGestureDelegate) alloc] init];
    objc_setAssociatedObject(self, &kMWGestureDelegateKey, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(mw_tap:)];
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delegate = delegate;
    [self addGestureRecognizer:tap];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(mw_longPress:)];
    lp.cancelsTouchesInView = NO;
    lp.minimumPressDuration = 0.5;
    lp.delegate = delegate;
    [self addGestureRecognizer:lp];

    UISwipeGestureRecognizer *swipeLeft = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(mw_swipe:)];
    swipeLeft.direction = UISwipeGestureRecognizerDirectionLeft;
    swipeLeft.cancelsTouchesInView = NO;
    swipeLeft.delegate = delegate;
    [self addGestureRecognizer:swipeLeft];

    UISwipeGestureRecognizer *swipeRight = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(mw_swipe:)];
    swipeRight.direction = UISwipeGestureRecognizerDirectionRight;
    swipeRight.cancelsTouchesInView = NO;
    swipeRight.delegate = delegate;
    [self addGestureRecognizer:swipeRight];
}

%new
- (void)mw_tap:(UITapGestureRecognizer *)ges {
    MWPlayTapEffect();
}

%new
- (void)mw_longPress:(UILongPressGestureRecognizer *)ges {
    if (ges.state == UIGestureRecognizerStateBegan) {
        MWStartBreath();
    } else if (ges.state == UIGestureRecognizerStateEnded ||
               ges.state == UIGestureRecognizerStateCancelled) {
        MWStopBreath();
    }
}

%new
- (void)mw_swipe:(UISwipeGestureRecognizer *)ges {
    MWSwitchWallpaper(ges.direction == UISwipeGestureRecognizerDirectionLeft);
}
%end
%end

// ===== 构造函数 =====
%ctor {
    %init(); // 初始化默认 group（含 %subclass MWGestureDelegate）
    if (%c(SBIconScrollView)) {
        %init(IconScrollViewHook);
    } else {
        NSLog(@"[MyWallpaper] SBIconScrollView not found, tweak disabled");
    }
}
