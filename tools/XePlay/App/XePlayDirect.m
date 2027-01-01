#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *text(NSString *zh, NSString *en) {
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"] ? zh : en;
}

static NSString *root(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/XePlay Direct"];
}

static NSString *logs(void) {
    return [root() stringByAppendingPathComponent:@"Logs"];
}

static NSTask *command(NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:[root() stringByAppendingPathComponent:@"xeplay"]];
    task.arguments = args;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = [NSPipe pipe];
    return task;
}

static NSArray<NSString *> *output(NSTask *task) {
    NSPipe *pipe = task.standardOutput;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *string = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [string componentsSeparatedByString:@"\n"];
}

static NSTextField *field(NSString *title, CGFloat size, NSColor *color) {
    NSTextField *label = [NSTextField labelWithString:title];
    label.font = [NSFont systemFontOfSize:size];
    label.textColor = color;
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return label;
}

@interface Launcher : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property NSWindow *window;
@property NSTextField *state, *result;
@property NSButton *choose, *toggle, *reveal, *rollback;
@property NSString *mode, *lastDirectory;
@property BOOL busy;
@end

@implementation Launcher
- (NSButton *)button:(NSString *)title action:(SEL)action {
    return [NSButton buttonWithTitle:title target:self action:action];
}

- (void)build {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 510, 292)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"XePlay Direct";
    self.window.delegate = self;
    self.window.releasedWhenClosed = NO;
    [self.window center];

    NSTextField *title = field(@"XePlay Direct", 25, NSColor.labelColor);
    title.font = [NSFont systemFontOfSize:25 weight:NSFontWeightSemibold];
    self.state = field(text(@"正在读取模式…", @"Checking mode…"), 13, NSColor.secondaryLabelColor);
    self.choose = [self button:text(@"选择游戏并启动…", @"Choose and launch…") action:@selector(selectGame:)];
    self.choose.controlSize = NSControlSizeLarge;
    self.choose.keyEquivalent = @"\r";
    self.toggle = [self button:text(@"暂停启动", @"Pause launches") action:@selector(toggleMode:)];
    self.toggle.controlSize = NSControlSizeLarge;
    self.result = field(text(@"仅运行可信的本地 .exe 文件。", @"Run only trusted local .exe files."),
                        13, NSColor.secondaryLabelColor);
    self.reveal = [self button:text(@"查看日志", @"Show logs") action:@selector(revealLogs:)];
    self.rollback = [self button:text(@"回退说明…", @"Rollback…") action:@selector(rollbackInfo:)];
    NSStackView *actions = [NSStackView stackViewWithViews:@[self.choose, self.toggle]];
    NSStackView *footer = [NSStackView stackViewWithViews:@[self.reveal, self.rollback]];
    for (NSStackView *row in @[actions, footer]) {
        row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        row.distribution = NSStackViewDistributionFillEqually;
        row.spacing = 12;
    }
    NSBox *divider = [NSBox new];
    divider.boxType = NSBoxSeparator;
    NSStackView *stack = [NSStackView stackViewWithViews:@[title, self.state, actions, divider,
                                                            self.result, footer]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    [stack setCustomSpacing:22 afterView:self.state];
    [stack setCustomSpacing:22 afterView:actions];
    [stack setCustomSpacing:16 afterView:divider];
    [stack setCustomSpacing:14 afterView:self.result];
    NSView *content = self.window.contentView;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:28],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-28],
        [stack.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [actions.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [footer.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [divider.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [self.result.widthAnchor constraintEqualToAnchor:stack.widthAnchor]
    ]];
    [self updateControls];
}

- (void)updateControls {
    BOOL active = [self.mode isEqualToString:@"direct"];
    self.choose.enabled = !self.busy && active;
    self.toggle.enabled = !self.busy && self.mode != nil;
    self.toggle.title = active ? text(@"暂停启动", @"Pause launches") : text(@"恢复启动", @"Resume launches");
    self.rollback.enabled = !self.busy;
    self.reveal.enabled = [NSFileManager.defaultManager fileExistsAtPath:logs()];
    if (!self.busy) {
        self.state.stringValue = !self.mode ? text(@"请检查 Direct 安装。", @"Check the Direct installation.") :
            active ? text(@"Direct 已启用", @"Direct enabled") : text(@"已暂停启动", @"Launches paused");
    }
}

- (void)readMode:(NSString *)value {
    self.mode = [@[@"direct", @"off"] containsObject:value ?: @""] ? value : nil;
}

- (void)showSession:(NSString *)folder code:(int)code {
    NSString *delta = text(@"未知", @"Unknown");
    if ([folder.stringByDeletingLastPathComponent isEqualToString:logs()] &&
        [folder.lastPathComponent containsString:@"-direct-run."] &&
        [folder isEqualToString:folder.stringByResolvingSymlinksInPath]) {
        self.lastDirectory = folder;
        NSData *bytes = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"session.json"]];
        id session = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
        if ([session isKindOfClass:NSDictionary.class] && [session[@"schema"] isEqual:@1] &&
            [session[@"exitCode"] isEqual:@(code)] && [session[@"gpuRestartDelta"] isKindOfClass:NSNumber.class]) {
            delta = [session[@"gpuRestartDelta"] stringValue];
        }
    }
    self.result.stringValue = [NSString stringWithFormat:text(@"退出码 %d   ·   新增 GPU 重置报告 %@",
        @"Exit code %d   ·   New GPU restart reports %@"), code, delta];
    self.result.textColor = delta.integerValue > 0 ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
}

- (void)execute:(NSArray<NSString *> *)args {
    BOOL game = [args.firstObject isEqualToString:@"run"];
    self.busy = YES;
    [self updateControls];
    self.state.stringValue = game ? text(@"游戏运行中…", @"Game running…") : text(@"正在读取模式…", @"Checking mode…");
    NSTask *task = command(args);
    task.terminationHandler = ^(NSTask *finished) {
        NSArray<NSString *> *lines = output(finished);
        int code = finished.terminationStatus;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO;
            [self readMode:game || code == 0 ? lines.firstObject : nil];
            if (game) {
                [self showSession:lines.count > 1 ? lines[1] : nil code:code];
            } else if (code != 0) {
                self.result.stringValue = code == 75 ? text(@"已有游戏正在运行。", @"A game is already running.") :
                    [NSString stringWithFormat:text(@"无法读取模式（退出码 %d）",
                        @"Mode unavailable (exit code %d)"), code];
            } else if (args.count == 2) {
                self.result.stringValue = text(@"仅运行可信的本地 .exe 文件。", @"Run only trusted local .exe files.");
                self.result.textColor = NSColor.secondaryLabelColor;
            }
            [self updateControls];
            if (!self.window.isVisible) [NSApp terminate:nil];
        });
    };
    if (![task launchAndReturnError:nil]) {
        self.busy = NO;
        self.mode = nil;
        [self updateControls];
    }
}

- (void)toggleMode:(id)sender {
    (void)sender;
    [self execute:@[@"mode", [self.mode isEqualToString:@"direct"] ? @"off" : @"direct"]];
}

- (void)selectGame:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"exe"]];
    panel.allowsMultipleSelection = NO;
    panel.canChooseDirectories = NO;
    panel.prompt = text(@"启动", @"Launch");
    panel.message = text(@"只选择可信的本地 .exe 文件。", @"Choose only a trusted local .exe file.");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK && [panel.URL.pathExtension.lowercaseString isEqual:@"exe"]) {
            [self execute:@[@"run", panel.URL.path]];
        }
    }];
}

- (void)revealLogs:(id)sender {
    (void)sender;
    NSString *path = self.lastDirectory ?: logs();
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
}

- (void)rollbackInfo:(id)sender {
    (void)sender;
    NSAlert *alert = [NSAlert new];
    alert.messageText = text(@"回退 XePlay Direct", @"Roll back XePlay Direct");
    alert.informativeText = text(@"退出游戏和 Wine 后，在终端执行以下命令并输入 ROLLBACK。备份包含前缀和日志。",
        @"After the game and Wine exit, run this command in Terminal and type ROLLBACK. The backup includes the prefix and logs.");
    NSString *line = @"\"$HOME/Library/Application Support/XePlay Direct/xeplay\" rollback";
    NSTextField *commandLine = field(line, 12, NSColor.labelColor);
    commandLine.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    commandLine.selectable = YES;
    [commandLine sizeToFit];
    alert.accessoryView = commandLine;
    [alert addButtonWithTitle:text(@"关闭", @"Close")];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activate];
    [self execute:@[@"status"]];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    (void)app;
    return !self.busy;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    (void)app;
    return self.busy ? NSTerminateCancel : NSTerminateNow;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app;
    if (!visible) [self.window makeKeyAndOrderFront:nil];
    return YES;
}

- (int)checkUI:(BOOL)snapshot {
    NSTask *task = command(@[@"status"]);
    if ([task launchAndReturnError:nil]) {
        [task waitUntilExit];
        if (!task.terminationStatus) [self readMode:output(task).firstObject];
    }
    [self updateControls];
    NSView *content = self.window.contentView;
    [content layoutSubtreeIfNeeded];
    BOOL valid = YES;
    for (NSView *view in @[self.state, self.choose, self.toggle, self.result, self.reveal, self.rollback]) {
        NSRect frame = [view convertRect:view.bounds toView:content];
        NSSize size = view.intrinsicContentSize;
        valid &= NSContainsRect(content.bounds, frame) && frame.size.width >= size.width &&
                 frame.size.height >= size.height && !NSIsEmptyRect(frame);
    }
    if (snapshot) {
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
        [content.effectiveAppearance performAsCurrentDrawingAppearance:^{
            [NSColor.windowBackgroundColor setFill];
            NSRectFillUsingOperation(content.bounds, NSCompositingOperationDestinationOver);
        }];
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        valid &= [png writeToFile:[logs() stringByAppendingPathComponent:@"launcher.png"]
                           options:NSDataWritingWithoutOverwriting error:nil];
    }
    printf("mode=%s layout=%s\n", (self.mode ?: @"unknown").UTF8String, valid ? "ok" : "failed");
    return valid ? 0 : 1;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        __attribute__((objc_precise_lifetime)) Launcher *launcher = [Launcher new];
        [launcher build];
        if (argc > 1) {
            if (strcmp(argv[1], "--check-ui") || argc > 3 || (argc == 3 && strcmp(argv[2], "--snapshot"))) return 64;
            return [launcher checkUI:argc == 3];
        }
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSMenu *bar = [NSMenu new];
        NSMenuItem *item = [NSMenuItem new];
        item.submenu = [[NSMenu alloc] initWithTitle:@"XePlay Direct"];
        [item.submenu addItemWithTitle:text(@"退出 XePlay Direct", @"Quit XePlay Direct")
                                action:@selector(terminate:) keyEquivalent:@"q"];
        [bar addItem:item];
        NSApp.mainMenu = bar;
        NSApp.delegate = launcher;
        [NSApp run];
    }
    return 0;
}
