// GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
// GoldCage macOS 原生独立控制面板应用（AppKit + WKWebView，独立进程 / 独立菜单栏 / 独立程序坞与 Cmd+Tab 图标）
// 说明：控制面板本身运行于此原生应用内；点击「打开桌面」时仍由后台唤起 Chrome/Edge --app 承载 60fps H.264 硬件解码与双向剪贴板。

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <libproc.h>

@interface GoldCageAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, copy) NSString *repoPath;
@property (nonatomic, assign) NSInteger launcherPort;
@property (nonatomic, copy) NSString *panelVersion;
@property (nonatomic, assign) BOOL bootingBackend;
@end

@implementation GoldCageAppDelegate

- (void)setupMainMenu {
    NSMenu *menubar = [[NSMenu alloc] init];
    [NSApp setMainMenu:menubar];

    // 1. GoldCage 应用菜单
    NSMenuItem *appBarItem = [[NSMenuItem alloc] init];
    [menubar addItem:appBarItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"GoldCage"];
    [appMenu addItemWithTitle:@"关于 GoldCage" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"隐藏 GoldCage" action:@selector(hide:) keyEquivalent:@"h"];
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"隐藏其他" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
    [hideOthers setKeyEquivalentModifierMask:(NSEventModifierFlagCommand | NSEventModifierFlagOption)];
    [appMenu addItemWithTitle:@"全部显示" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"退出 GoldCage" action:@selector(terminate:) keyEquivalent:@"q"];
    [appBarItem setSubmenu:appMenu];

    // 2. 编辑菜单（WKWebView 内 Cmd+C/V/X/A/Z 快捷键依赖标准 Edit Responder Chain）
    NSMenuItem *editBarItem = [[NSMenuItem alloc] init];
    [menubar addItem:editBarItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"编辑"];
    [editMenu addItemWithTitle:@"撤销" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
    NSMenuItem *redoItem = [editMenu addItemWithTitle:@"重做" action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
    [redoItem setKeyEquivalentModifierMask:(NSEventModifierFlagCommand | NSEventModifierFlagShift)];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"拷贝" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editBarItem setSubmenu:editMenu];

    // 3. 视图菜单
    NSMenuItem *viewBarItem = [[NSMenuItem alloc] init];
    [menubar addItem:viewBarItem];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"视图"];
    NSMenuItem *reloadItem = [[NSMenuItem alloc] initWithTitle:@"刷新控制面板" action:@selector(reloadPanel:) keyEquivalent:@"r"];
    [reloadItem setTarget:self];
    [viewMenu addItem:reloadItem];
    [viewBarItem setSubmenu:viewMenu];

    // 4. 窗口菜单
    NSMenuItem *winBarItem = [[NSMenuItem alloc] init];
    [menubar addItem:winBarItem];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"窗口"];
    [winMenu addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"缩放" action:@selector(performZoom:) keyEquivalent:@""];
    [winMenu addItem:[NSMenuItem separatorItem]];
    [winMenu addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [winBarItem setSubmenu:winMenu];
    [NSApp setWindowsMenu:winMenu];
}

- (NSString *)readBundledRepoPath {
    NSString *resPath = [[NSBundle mainBundle] pathForResource:@"repo-path" ofType:nil];
    if (!resPath) return nil;
    NSString *raw = [NSString stringWithContentsOfFile:resPath encoding:NSUTF8StringEncoding error:nil];
    if (!raw) return nil;
    return [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (void)showFatalAlert:(NSString *)title message:(NSString *)msg {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title;
    alert.informativeText = msg;
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
    [NSApp terminate:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self setupMainMenu];

    self.repoPath = [self readBundledRepoPath];
    NSString *launcherScript = self.repoPath ? [self.repoPath stringByAppendingPathComponent:@"mac/launcher.command"] : nil;
    if (!launcherScript || ![[NSFileManager defaultManager] fileExistsAtPath:launcherScript]) {
        [self showFatalAlert:@"找不到 GoldCage 项目文件夹"
                     message:@"原项目文件夹可能已被移动或重命名。请打开新位置，双击「启动器-Mac.command」即可自动修复应用关联。"];
        return;
    }

    NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSRect initRect = NSMakeRect(0, 0, 1180, 820);
    self.window = [[NSWindow alloc] initWithContentRect:initRect
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"GoldCage";
    self.window.minSize = NSMakeSize(780, 560);
    self.window.delegate = self;
    self.window.releasedWhenClosed = NO;
    self.window.backgroundColor = [NSColor colorWithSRGBRed:0.980 green:0.976 blue:0.961 alpha:1.0];
    if (![self.window setFrameUsingName:@"GoldCageMainWindow"]) {
        [self.window center];
    }
    [self.window setFrameAutosaveName:@"GoldCageMainWindow"];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    WKUserContentController *ucc = [[WKUserContentController alloc] init];
    WKUserScript *flagScript = [[WKUserScript alloc] initWithSource:@"window.__GC_NATIVE_APP__ = true;"
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:YES];
    [ucc addUserScript:flagScript];
    cfg.userContentController = ucc;

    self.webView = [[WKWebView alloc] initWithFrame:self.window.contentView.bounds configuration:cfg];
    self.webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;
    [self.webView setValue:@NO forKey:@"drawsBackground"];
    [self.window.contentView addSubview:self.webView];

    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    [self ensureBackendAndLoad:YES];
}

- (void)reloadPanel:(id)sender {
    [self ensureBackendAndLoad:YES];
}

- (NSInteger)probeActiveLauncherPort:(NSString **)version {
    *version = nil;
    NSString *stateFile = [self.repoPath stringByAppendingPathComponent:@".launcher-state"];
    NSString *raw = [NSString stringWithContentsOfFile:stateFile encoding:NSUTF8StringEncoding error:nil];
    if (!raw) return 0;
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByString:@":"];
    if (parts.count < 2) return 0;
    NSInteger port = [parts[1] integerValue];
    if (port < 1 || port > 65535) return 0;

    NSURL *pingURL = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/api/ping", (long)port]];
    if (!pingURL) return 0;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:pingURL
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:1.2];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSString *runningVersion = nil;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
                                                                 completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && http.statusCode == 200 && data.length > 0) {
            NSDictionary *ping = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([ping isKindOfClass:[NSDictionary class]] && [ping[@"ok"] boolValue]) {
                runningVersion = [ping[@"version"] isKindOfClass:[NSString class]] ? ping[@"version"] : @"";
            }
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)))) return 0;
    *version = runningVersion;
    return runningVersion ? port : 0;
}

// 服务一次只处理一个请求，忙的时候不回应 ping；进程还在就不算停止
- (BOOL)launcherProcessAliveOnPort:(NSInteger)port {
    NSString *raw = [NSString stringWithContentsOfFile:[self.repoPath stringByAppendingPathComponent:@".launcher-state"]
                                              encoding:NSUTF8StringEncoding error:nil];
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@":"];
    if (parts.count < 2 || [parts[1] integerValue] != port) return NO;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath([parts[0] intValue], path, sizeof(path)) <= 0) return NO;
    return strstr(path, "perl") != NULL;
}

- (BOOL)startBackendViaLauncherScript {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/bash"];
    task.currentDirectoryURL = [NSURL fileURLWithPath:self.repoPath];
    task.arguments = @[ [self.repoPath stringByAppendingPathComponent:@"mac/launcher.command"] ];

    NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
    NSString *curPath = env[@"PATH"] ?: @"/usr/bin:/bin:/usr/sbin:/sbin";
    env[@"PATH"] = [@"/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin:" stringByAppendingString:curPath];
    env[@"NO_BROWSER"] = @"1";
    env[@"GC_FROM_APP"] = @"1";
    task.environment = env;

    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = outPipe;

    NSError *err = nil;
    if (![task launchAndReturnError:&err]) return NO;
    [task waitUntilExit];
    return (task.terminationStatus == 0);
}

- (void)ensureBackendAndLoad:(BOOL)forceReload {
    if (self.bootingBackend) return;
    self.bootingBackend = YES;
    NSInteger loadedPort = [self.webView.URL.host isEqualToString:@"127.0.0.1"] ? [self.webView.URL.port integerValue] : 0;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *version = nil;
        NSInteger port = [self probeActiveLauncherPort:&version];
        NSString *file = [self.repoPath stringByAppendingPathComponent:@"VERSION"];
        NSString *installed = [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (port <= 0 || (installed.length && ![installed isEqualToString:version])) {
            [self startBackendViaLauncherScript];
            port = [self probeActiveLauncherPort:&version];
        }
        // 面板已经打开、服务只是在忙：保留当前页面，别丢掉正在填写的内容
        if (port <= 0 && !forceReload && loadedPort > 0 && [self launcherProcessAliveOnPort:loadedPort]) {
            port = loadedPort;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self.bootingBackend = NO;
            if (port <= 0) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"GoldCage 本地管理服务未能启动";
                alert.informativeText = @"请查看 /tmp/goldcage-launcher.log 排查原因，或在项目文件夹中双击「启动器-Mac.command」重试。";
                [alert addButtonWithTitle:@"重试"];
                [alert addButtonWithTitle:@"退出"];
                if ([alert runModal] == NSAlertFirstButtonReturn) {
                    [self ensureBackendAndLoad:YES];
                } else {
                    [NSApp terminate:nil];
                }
                return;
            }

            BOOL portChanged = (self.launcherPort != port);
            self.launcherPort = port;
            NSURL *panelURL = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/", (long)port]];
            NSURL *curURL = self.webView.URL;
            BOOL alreadyLoaded = (curURL && [curURL.host isEqualToString:@"127.0.0.1"] && [curURL.port integerValue] == port);

            // 原端口替换成功才刷新，旧服务因任务延后切换时保留表单。
            if (forceReload || portChanged || !alreadyLoaded || (version && ![version isEqualToString:self.panelVersion])) {
                self.panelVersion = version;
                NSURLRequest *req = [NSURLRequest requestWithURL:panelURL
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                 timeoutInterval:15.0];
                [self.webView loadRequest:req];
            }
        });
    });
}

// 关闭窗口时仅隐藏窗口、保留 Dock 常驻（与原生 macOS 工具应用一致；Cmd+Q 才彻底退出应用）
- (BOOL)windowShouldClose:(NSWindow *)sender {
    [sender orderOut:nil];
    return NO;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    if (self.window) {
        [self.window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
    [self ensureBackendAndLoad:NO];
    return YES;
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = navigationAction.request.URL;
    if (!url) {
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"about"] || [scheme isEqualToString:@"data"] || [scheme isEqualToString:@"blob"]) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    BOOL isLauncherOrigin = ([scheme isEqualToString:@"http"]
                             && [url.host isEqualToString:@"127.0.0.1"]
                             && self.launcherPort > 0
                             && [url.port integerValue] == self.launcherPort);

    if (isLauncherOrigin && navigationAction.targetFrame != nil && navigationAction.targetFrame.isMainFrame) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    // 外部链接（如 GitHub / 更新说明 / Docker 下载）或新窗口链接一律交由系统默认浏览器打开，不劫持控制面板
    [[NSWorkspace sharedWorkspace] openURL:url];
    decisionHandler(WKNavigationActionPolicyCancel);
}

#pragma mark - WKUIDelegate

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    NSURL *url = navigationAction.request.URL;
    if (url) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
    return nil;
}

- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"GoldCage";
    alert.informativeText = message ?: @"";
    [alert addButtonWithTitle:@"好"];
    if (self.window.visible) {
        [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode) {
            completionHandler();
        }];
    } else {
        [alert runModal];
        completionHandler();
    }
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"GoldCage";
    alert.informativeText = message ?: @"";
    [alert addButtonWithTitle:@"确定"];
    [alert addButtonWithTitle:@"取消"];
    if (self.window.visible) {
        [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse returnCode) {
            completionHandler(returnCode == NSAlertFirstButtonReturn);
        }];
    } else {
        NSModalResponse resp = [alert runModal];
        completionHandler(resp == NSAlertFirstButtonReturn);
    }
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        GoldCageAppDelegate *delegate = [[GoldCageAppDelegate alloc] init];
        [app setDelegate:delegate];
        [app run];
    }
    return 0;
}
