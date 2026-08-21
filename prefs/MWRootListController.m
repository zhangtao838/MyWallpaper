#import <Preferences/Preferences.h>
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// roothide 的 jbroot() 把 rootfs 路径映射到随机 jbroot 真实路径；
// rootless 工具链无此头文件，用 /var/jb 回退。
#if __has_include(<roothide.h>)
#import <roothide.h>
#define MW_HAS_ROOTHIDE 1
#else
#define MW_HAS_ROOTHIDE 0
#endif

@interface MWRootListController : PSListController <UIDocumentPickerDelegate>
@end
@implementation MWRootListController
- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"MyWallpaper";
}
#pragma mark - 工具方法
// 把 rootfs 绝对路径（以 / 开头）解析成当前越狱环境真实路径
- (NSString *)resolve:(NSString *)rootfsPath {
#if MW_HAS_ROOTHIDE
    return jbroot(rootfsPath);
#else
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb"]) {
        return [@"/var/jb" stringByAppendingString:rootfsPath];
    }
    return rootfsPath;
#endif
}
// 壁纸安装目录（已解析成真实路径）
- (NSString *)wallpaperDir {
    return [self resolve:@"/Library/MyWallpaper/Wallpapers"];
}
- (NSString *)findExecutable:(NSString *)name {
    NSArray *paths = @[
        [self resolve:[NSString stringWithFormat:@"/usr/bin/%@", name]],
        [self resolve:[NSString stringWithFormat:@"/bin/%@", name]],
        [self resolve:[NSString stringWithFormat:@"/usr/local/bin/%@", name]],
        [NSString stringWithFormat:@"/usr/bin/%@", name],
        [NSString stringWithFormat:@"/bin/%@", name],
        [NSString stringWithFormat:@"/usr/local/bin/%@", name]
    ];
    for (NSString *p in paths) {
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) {
            return p;
        }
    }
    return nil;
}
- (void)showAlert:(NSString *)title message:(NSString *)msg {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:title message:msg
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定"
                                                  style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}
#pragma mark - 偏好设置读写
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *path = [NSString stringWithFormat:@"/var/mobile/Library/Preferences/%@.plist",
                      specifier.properties[@"defaults"]];
    NSDictionary *settings = [NSDictionary dictionaryWithContentsOfFile:path];
    return settings[specifier.properties[@"key"]] ?: specifier.properties[@"default"];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *path = [NSString stringWithFormat:@"/var/mobile/Library/Preferences/%@.plist",
                      specifier.properties[@"defaults"]];
    NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithContentsOfFile:path]
                                    ?: [NSMutableDictionary dictionary];
    settings[specifier.properties[@"key"]] = value;
    [settings writeToFile:path atomically:YES];
    NSString *notification = specifier.properties[@"PostNotification"];
    if (notification) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             (__bridge CFStringRef)notification,
                                             NULL, NULL, YES);
    }
}
#pragma mark - 注销
- (void)respring {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"注销"
                         message:@"确定要注销以应用设置吗？"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [self performRespring];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)spawnCommand:(NSString *)path args:(const char **)args {
    if (!path) return;
    pid_t pid;
    posix_spawn(&pid, [path UTF8String], NULL, NULL, (char *const *)args, NULL);
}
- (void)performRespring {
    // 方法1: killall -9 SpringBoard
    NSString *killall = [self findExecutable:@"killall"];
    if (killall) {
        const char *args[] = {[killall UTF8String], "-9", "SpringBoard", NULL};
        [self spawnCommand:killall args:args];
        [NSThread sleepForTimeInterval:1.0];
    }
    // 方法2: sbreload
    NSString *sbreload = [self findExecutable:@"sbreload"];
    if (sbreload) {
        const char *args[] = {[sbreload UTF8String], NULL};
        [self spawnCommand:sbreload args:args];
        [NSThread sleepForTimeInterval:1.0];
    }
    // 方法3: launchctl kickstart
    NSString *launchctl = [self findExecutable:@"launchctl"];
    if (launchctl) {
        const char *args[] = {[launchctl UTF8String], "kickstart", "-k", "system/com.apple.springboard", NULL};
        [self spawnCommand:launchctl args:args];
        [NSThread sleepForTimeInterval:1.0];
    }
    // 方法4: sh -c 兜底（不使用被 iOS SDK 禁用的 system()）
    NSString *sh = [self findExecutable:@"sh"];
    if (sh) {
        const char *args[] = {[sh UTF8String], "-c", "killall -9 SpringBoard", NULL};
        [self spawnCommand:sh args:args];
    }
    // 如果全部失败，提示用户
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self showAlert:@"注销失败"
                message:@"所有注销方式均失败。\n请尝试在 Sileo 中安装 system-cmds 或 sbreload，或手动重启桌面。"];
    });
}
#pragma mark - 打开壁纸目录
- (void)openWallpaperDir {
    NSString *wallDir = [self wallpaperDir];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"filza://%@", wallDir]];
    if ([[UIApplication sharedApplication] canOpenURL:url]) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    } else {
        // 没装 Filza，显示路径
        [self showAlert:@"壁纸目录" message:[NSString stringWithFormat:@"请使用 Filza 打开：\n%@", wallDir]];
    }
}
#pragma mark - 导入 Tendies 壁纸包
- (void)importTendies {
    UIDocumentPickerViewController *picker;
    if (@available(iOS 14.0, *)) {
        picker = [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeArchive, UTTypeZIP, UTTypeData]
            asCopy:YES];
    } else {
        picker = [[UIDocumentPickerViewController alloc]
            initWithDocumentTypes:@[@"public.zip-archive", @"public.data"]
            inMode:UIDocumentPickerModeImport];
    }
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.count == 0) return;
    NSURL *selectedURL = urls[0];
    NSString *fileName = [[selectedURL lastPathComponent] stringByDeletingPathExtension];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"mw_import_%@", [[NSUUID UUID] UUIDString]]];
    NSString *extractDir = [tmpDir stringByAppendingPathComponent:@"extracted"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:extractDir withIntermediateDirectories:YES attributes:nil error:nil];
    // 用 unzip 命令解压（兼容 RootHide 路径）
    NSString *unzip = [self findExecutable:@"unzip"];
    if (!unzip) {
        [self showAlert:@"错误" message:@"未找到 unzip 命令，请先在 Sileo 中安装 unzip"];
        return;
    }
    pid_t pid;
    const char *args[] = {
        [unzip UTF8String], "-o", "-qq",
        [[selectedURL path] UTF8String],
        "-d", [extractDir UTF8String],
        NULL
    };
    int status = 0;
    posix_spawn(&pid, [unzip UTF8String], NULL, NULL, (char *const *)args, NULL);
    // 等待解压完成
    if (waitpid(pid, &status, 0) == -1) {
        [self showAlert:@"错误" message:@"解压失败"];
        return;
    }
    // 收集所有图片文件
    NSMutableArray<NSString *> *images = [NSMutableArray array];
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:extractDir];
    NSString *file;
    while ((file = [enumerator nextObject])) {
        NSString *ext = [[file pathExtension] lowercaseString];
        if ([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] ||
            [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"webp"]) {
            [images addObject:[extractDir stringByAppendingPathComponent:file]];
        }
    }
    if (images.count == 0) {
        [self showAlert:@"错误" message:@"壁纸包内未找到图片文件"];
        [fm removeItemAtPath:tmpDir error:nil];
        return;
    }
    // 按文件名排序
    [images sortUsingSelector:@selector(localizedStandardCompare:)];
    // 创建壁纸包目录
    NSString *wallDir = [self wallpaperDir];
    NSString *destDir = [wallDir stringByAppendingPathComponent:fileName];
    // 确保根目录存在（首次导入时 /Library/MyWallpaper/Wallpapers 可能尚未创建）
    [fm createDirectoryAtPath:wallDir withIntermediateDirectories:YES attributes:nil error:nil];
    // 如果已存在，先删除
    if ([fm fileExistsAtPath:destDir]) {
        [fm removeItemAtPath:destDir error:nil];
    }
    [fm createDirectoryAtPath:[destDir stringByAppendingPathComponent:@"tap_frames"]
        withIntermediateDirectories:YES attributes:nil error:nil];
    // 第一张图作为底图，其余作为帧动画
    NSString *baseSrc = images[0];
    NSString *baseDst = [destDir stringByAppendingPathComponent:@"base.png"];
    [fm copyItemAtPath:baseSrc toPath:baseDst error:nil];
    NSInteger frameIndex = 1;
    for (NSInteger i = 1; i < images.count; i++) {
        NSString *frameName = [NSString stringWithFormat:@"frame_%02ld.png", (long)frameIndex];
        NSString *frameDst = [[destDir stringByAppendingPathComponent:@"tap_frames"]
                              stringByAppendingPathComponent:frameName];
        [fm copyItemAtPath:images[i] toPath:frameDst error:nil];
        frameIndex++;
    }
    // 清理临时文件
    [fm removeItemAtPath:tmpDir error:nil];
    NSInteger frameCount = images.count - 1;
    [self showAlert:@"导入成功"
            message:[NSString stringWithFormat:@"壁纸「%@」已导入\n底图 1 张，特效帧 %ld 张\n注销后生效",
                     fileName, (long)frameCount]];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    // 用户取消
}
@end
