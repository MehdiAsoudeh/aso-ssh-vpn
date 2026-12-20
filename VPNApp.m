#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import "VPNSessionPolicy.h"

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface VPNProfile : NSObject
@property (copy) NSString *profileId, *name, *host, *user, *password, *port, *key;
- (NSString *)displayTitle;
- (NSString *)subtitle;
- (NSDictionary *)toDict;
- (BOOL)writeShellConfToURL:(NSURL *)url error:(NSError **)error;
+ (instancetype)fromDict:(NSDictionary *)d;
+ (instancetype)profileWithName:(NSString *)name host:(NSString *)host user:(NSString *)user password:(NSString *)password port:(NSString *)port key:(NSString *)key;
@end

@implementation VPNProfile
+ (instancetype)profileWithName:(NSString *)name host:(NSString *)host user:(NSString *)user password:(NSString *)password port:(NSString *)port key:(NSString *)key {
    VPNProfile *p = [VPNProfile new];
    p.profileId = [[NSUUID UUID] UUIDString];
    p.name = name ?: @"";
    p.host = host ?: @"";
    p.user = user ?: @"";
    p.password = password ?: @"";
    p.port = port ?: @"";
    p.key = key ?: @"";
    return p;
}
+ (instancetype)fromDict:(NSDictionary *)d {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    VPNProfile *p = [VPNProfile new];
    p.profileId = [d[@"id"] isKindOfClass:[NSString class]] ? d[@"id"] : [[NSUUID UUID] UUIDString];
    p.name = [d[@"name"] isKindOfClass:[NSString class]] ? d[@"name"] : @"";
    p.host = [d[@"host"] isKindOfClass:[NSString class]] ? d[@"host"] : @"";
    p.user = [d[@"user"] isKindOfClass:[NSString class]] ? d[@"user"] : @"";
    p.password = [d[@"password"] isKindOfClass:[NSString class]] ? d[@"password"] : @"";
    p.port = [d[@"port"] isKindOfClass:[NSString class]] ? d[@"port"] : @"";
    p.key = [d[@"key"] isKindOfClass:[NSString class]] ? d[@"key"] : @"";
    return p;
}
- (NSDictionary *)toDict {
    return @{
        @"id": self.profileId ?: @"",
        @"name": self.name ?: @"",
        @"host": self.host ?: @"",
        @"user": self.user ?: @"",
        @"password": self.password ?: @"",
        @"port": self.port ?: @"",
        @"key": self.key ?: @""
    };
}
- (NSString *)displayTitle {
    if (self.name.length) return self.name;
    if (self.host.length) return self.host;
    return @"Untitled";
}
- (NSString *)subtitle {
    NSString *port = self.port.length ? self.port : @"22";
    if (!self.user.length && !self.host.length) return @"Not configured";
    return [NSString stringWithFormat:@"%@@%@:%@", self.user.length ? self.user : @"?", self.host.length ? self.host : @"?", port];
}
- (BOOL)writeShellConfToURL:(NSURL *)url error:(NSError **)error {
    NSString *(^q)(NSString *) = ^(NSString *s) {
        return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"] ?: @""];
    };
    NSString *body = [NSString stringWithFormat:@"SSH_HOST=%@\nSSH_USER=%@\nSSH_PASS=%@\nSSH_PORT=%@\nSSH_KEY=%@\nSSH_EXTRA_OPTS=''\n",
                      q(self.host), q(self.user), q(self.password), q(self.port), q(self.key)];
    return [body writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:error];
}
@end

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (strong) NSWindow *window, *configWindow, *bypassWindow;
@property (strong) NSView *statusDot, *bypassIconsView;
@property (strong) NSTextField *statusLabel, *detailLabel, *ipLabel, *busyLabel, *footerLabel, *versionLabel, *configStatusLabel, *profilesHeader, *emptyListLabel;
@property (copy) NSString *statusWord, *publicIP;
@property (strong) NSTextField *bypassLabel, *bypassEmptyLabel, *bypassTitleLabel, *bypassHintLabel;
@property (strong) NSTextField *nameField, *hostField, *userField, *portField, *keyField, *bypassSearchField;
@property (strong) NSSecureTextField *passField;
@property (strong) NSButton *actionButton, *addButton, *editButton, *deleteButton, *saveButton, *themeButton, *bypassButton, *bypassDoneButton;
@property (strong) FlippedView *profilesList, *bypassList;
@property (strong) NSScrollView *profilesScroll, *configScrollView, *bypassScroll;
@property (strong) NSTextField *configTitleLabel;
@property (strong) NSTimer *pollTimer, *opTimeout;
@property (strong) NSTask *activeTask;
@property (strong) NSMutableArray<VPNProfile *> *profiles;
@property (strong) NSMutableArray<NSDictionary *> *bypassApps, *installedApps;
@property (copy) NSString *activeProfileId;
@property (copy) NSString *editingProfileId;
@property (strong) VPNSessionPolicy *session;
@property (assign) BOOL isBusy, isOn, hasAuth, cancelRequested, autoReconnectPending, darkTheme, bypassRoutingActive;
@end

@implementation AppDelegate

static const CGFloat kMainW = 400, kMainH = 587, kCfgW = 400, kCfgH = 520, kCfgBottomH = 100, kFieldRowH = 62, kFieldH = 32;
static const CGFloat kBypassW = 400, kBypassH = 520, kBypassRowH = 44;
static const CGFloat kProfileRowH = 53; // 20% taller than 44
static const CGFloat kProfileGap = 16;  // space between config cards
static NSString * const kThemeDarkKey = @"ASOVPNDarkTheme";
static NSString * const kAuthGrantedKey = @"ASOVPNAuthGranted";

- (NSURL *)supportDir {
    NSURL *base = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [base URLByAppendingPathComponent:@"ASO VPN" isDirectory:YES];
}
- (NSURL *)scriptURL {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *bundled = [[NSBundle mainBundle] URLForResource:@"vpn" withExtension:@"sh"];
    if (bundled && [fm fileExistsAtPath:bundled.path]) return bundled;
    // Dev fallback: look next to .app, then parent dirs (e.g. dist/ASO VPN.app → project vpn.sh).
    NSURL *dir = [[NSBundle mainBundle].bundleURL URLByDeletingLastPathComponent];
    for (NSInteger i = 0; i < 4 && dir; i++) {
        NSURL *candidate = [dir URLByAppendingPathComponent:@"vpn.sh"];
        if ([fm fileExistsAtPath:candidate.path]) return candidate;
        dir = [dir URLByDeletingLastPathComponent];
    }
    return bundled ?: [[NSBundle mainBundle].bundleURL URLByAppendingPathComponent:@"Contents/Resources/vpn.sh"];
}
- (NSURL *)configURL { return [[self supportDir] URLByAppendingPathComponent:@"vpn.conf"]; }
- (NSURL *)profilesStoreURL { return [[self supportDir] URLByAppendingPathComponent:@"profiles.json"]; }
- (NSURL *)bypassStoreURL { return [[self supportDir] URLByAppendingPathComponent:@"bypass-apps.json"]; }
- (NSURL *)bypassListURL { return [[self supportDir] URLByAppendingPathComponent:@"bypass-apps.txt"]; }
- (void)ensureSupportFiles {
    [[NSFileManager defaultManager] createDirectoryAtURL:[self supportDir] withIntermediateDirectories:YES attributes:nil error:nil];
}
- (void)invalidateTunnelSession {
    NSString *session = [NSHomeDirectory() stringByAppendingPathComponent:@".aso-vpn/session.env"];
    [[NSFileManager defaultManager] removeItemAtPath:session error:nil];
}

- (VPNProfile *)profileWithId:(NSString *)pid {
    if (!pid.length) return nil;
    for (VPNProfile *p in self.profiles) {
        if ([p.profileId isEqualToString:pid]) return p;
    }
    return nil;
}
- (VPNProfile *)activeProfile {
    VPNProfile *p = [self profileWithId:self.activeProfileId];
    if (p) return p;
    return self.profiles.firstObject;
}
- (NSInteger)indexOfActiveProfile {
    VPNProfile *p = [self activeProfile];
    if (!p) return -1;
    return (NSInteger)[self.profiles indexOfObject:p];
}

- (VPNProfile *)legacyProfileFromVpnConf {
    NSURL *url = [self configURL];
    if (![[NSFileManager defaultManager] fileExistsAtPath:url.path]) return nil;
    NSString *text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    if (!text.length) return nil;
    NSString *host = @"", *user = @"", *password = @"", *port = @"", *key = @"";
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!line.length || [line hasPrefix:@"#"]) continue;
        NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *value = [[line substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (([value hasPrefix:@"\""] && [value hasSuffix:@"\""]) || ([value hasPrefix:@"'"] && [value hasSuffix:@"'"]))
            value = [value substringWithRange:NSMakeRange(1, value.length - 2)];
        if ([k isEqualToString:@"SSH_HOST"]) host = value;
        else if ([k isEqualToString:@"SSH_USER"]) user = value;
        else if ([k isEqualToString:@"SSH_PASS"]) password = value;
        else if ([k isEqualToString:@"SSH_PORT"]) port = value;
        else if ([k isEqualToString:@"SSH_KEY"]) key = value;
    }
    if (!host.length && !user.length) return nil;
    NSString *name = host.length ? host : @"Imported";
    return [VPNProfile profileWithName:name host:host user:user password:password port:port key:key];
}

- (void)loadProfilesStore {
    self.profiles = [NSMutableArray array];
    self.activeProfileId = nil;
    [self ensureSupportFiles];
    NSData *data = [NSData dataWithContentsOfURL:[self profilesStoreURL]];
    if (data.length) {
        NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([root isKindOfClass:[NSDictionary class]]) {
            NSArray *arr = root[@"profiles"];
            if ([arr isKindOfClass:[NSArray class]]) {
                for (NSDictionary *d in arr) {
                    VPNProfile *p = [VPNProfile fromDict:d];
                    if (p) [self.profiles addObject:p];
                }
            }
            if ([root[@"activeId"] isKindOfClass:[NSString class]]) self.activeProfileId = root[@"activeId"];
        }
    }
    if (self.profiles.count == 0) {
        VPNProfile *legacy = [self legacyProfileFromVpnConf];
        if (legacy) {
            [self.profiles addObject:legacy];
            self.activeProfileId = legacy.profileId;
            [self saveProfilesStore];
        }
    }
    if (![self profileWithId:self.activeProfileId]) {
        self.activeProfileId = self.profiles.firstObject.profileId;
    }
    [self syncActiveToVpnConf];
}

- (BOOL)saveProfilesStore {
    [self ensureSupportFiles];
    NSMutableArray *arr = [NSMutableArray array];
    for (VPNProfile *p in self.profiles) [arr addObject:[p toDict]];
    NSDictionary *root = @{
        @"activeId": self.activeProfileId ?: @"",
        @"profiles": arr
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:root options:NSJSONWritingPrettyPrinted error:nil];
    if (!data) return NO;
    return [data writeToURL:[self profilesStoreURL] atomically:YES];
}

- (BOOL)syncActiveToVpnConf {
    VPNProfile *p = [self activeProfile];
    if (!p) {
        [[NSFileManager defaultManager] removeItemAtURL:[self configURL] error:nil];
        return YES;
    }
    [self ensureSupportFiles];
    return [p writeShellConfToURL:[self configURL] error:nil];
}

- (void)selectProfileAtIndex:(NSInteger)idx {
    if (idx < 0 || idx >= (NSInteger)self.profiles.count) return;
    if (![self.session allowsConfigChangeWhileConnected:self.isOn]) {
        self.busyLabel.stringValue = @"Disconnect before changing config";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        [self reloadProfilesUI];
        return;
    }
    VPNProfile *p = self.profiles[idx];
    BOOL changed = ![p.profileId isEqualToString:self.activeProfileId];
    self.activeProfileId = p.profileId;
    [self saveProfilesStore];
    [self syncActiveToVpnConf];
    [self reloadProfilesUI];
    [self updateDetailFromActiveProfile];
    if (changed) {
        [self invalidateTunnelSession];
        [self refreshStatus];
    }
}

- (void)updateDetailFromActiveProfile {
    // SSH target line removed from main UI; selection is visible in the list.
}

- (void)copyPublicIP:(id)sender {
    (void)sender;
    NSString *ip = self.publicIP ?: @"";
    if (ip.length == 0 || [ip isEqualToString:@"..."] || [ip isEqualToString:@"—"]) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:ip forType:NSPasteboardTypeString];
    self.busyLabel.stringValue = @"IP copied";
    self.busyLabel.textColor = NSColor.systemGreenColor;
}
- (void)layoutCenteredStatus {
    NSString *state = self.statusWord.length ? self.statusWord : @"Checking…";
    NSString *ip = self.publicIP.length ? self.publicIP : @"...";
    self.statusLabel.stringValue = [NSString stringWithFormat:@"%@ - %@", state, ip];
    self.statusLabel.alignment = NSTextAlignmentCenter;
    CGFloat y = self.statusLabel.frame.origin.y;
    self.statusLabel.frame = NSMakeRect(16, y, kMainW - 32, 22);
    self.statusDot.hidden = YES;
}

- (NSInteger)profileIndexFromCard:(NSView *)card {
    if (!card.identifier.length) return -1;
    return card.identifier.integerValue;
}

- (void)profileCardClicked:(NSClickGestureRecognizer *)gr {
    if (self.isBusy) return;
    [self selectProfileAtIndex:[self profileIndexFromCard:gr.view]];
}

- (void)profileCardDoubleClicked:(NSClickGestureRecognizer *)gr {
    if (self.isBusy) return;
    NSInteger idx = [self profileIndexFromCard:gr.view];
    if (idx < 0 || idx >= (NSInteger)self.profiles.count) return;
    [self selectProfileAtIndex:idx];
    [self editConfigTapped];
}

- (void)reloadProfilesUI {
    CGFloat listW = NSWidth(self.profilesScroll.bounds);
    if (listW < 80) listW = kMainW - 32;
    const CGFloat inset = 10.0;
    CGFloat cardW = listW - inset * 2.0;
    CGFloat y = inset;
    for (NSView *v in [self.profilesList.subviews copy]) [v removeFromSuperview];
    for (NSInteger i = 0; i < (NSInteger)self.profiles.count; i++) {
        VPNProfile *p = self.profiles[i];
        BOOL active = [p.profileId isEqualToString:self.activeProfileId];
        NSView *card = [[NSView alloc] initWithFrame:NSMakeRect(inset, y, cardW, kProfileRowH - 4)];
        card.wantsLayer = YES;
        card.layer.cornerRadius = 8;
        card.layer.masksToBounds = YES;
        card.layer.backgroundColor = [self profileCardFillColor].CGColor;
        card.layer.borderWidth = active ? 2.0 : 1.5;
        card.layer.borderColor = (active ? NSColor.systemGreenColor : [self profileCardBorderColor]).CGColor;
        card.identifier = [NSString stringWithFormat:@"%ld", (long)i];

        NSTextField *line = [self makeLabel:@"" size:14 weight:NSFontWeightRegular color:[self primaryTextColor]];
        line.lineBreakMode = NSLineBreakByTruncatingTail;
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:p.displayTitle attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: [self primaryTextColor]
        }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"   %@", p.subtitle] attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: [self secondaryTextColor:0.55]
        }]];
        line.attributedStringValue = text;
        NSTextField *check = [self makeLabel:active ? @"✓" : @"" size:14 weight:NSFontWeightBold color:NSColor.systemGreenColor];
        check.alignment = NSTextAlignmentCenter;
        CGFloat cardH = NSHeight(card.bounds);
        CGFloat checkW = 20, checkPad = 8;
        check.frame = NSMakeRect(cardW - checkW - checkPad, (cardH - 18) / 2.0, checkW, 18);
        CGFloat textW = MAX(40, cardW - checkW - checkPad - 20);
        line.frame = NSMakeRect(12, (cardH - 20) / 2.0, textW, 20);
        [card addSubview:line];
        [card addSubview:check];

        NSClickGestureRecognizer *click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(profileCardClicked:)];
        [card addGestureRecognizer:click];
        NSClickGestureRecognizer *dbl = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(profileCardDoubleClicked:)];
        dbl.numberOfClicksRequired = 2;
        [card addGestureRecognizer:dbl];

        [self.profilesList addSubview:card];
        y += (kProfileRowH - 4) + kProfileGap;
    }
    CGFloat contentH = MAX(NSHeight(self.profilesScroll.bounds), y + inset);
    self.profilesList.frame = NSMakeRect(0, 0, listW, contentH);
    BOOL empty = self.profiles.count == 0;
    self.emptyListLabel.hidden = !empty;
    if (empty) {
        NSRect r = self.profilesScroll.frame;
        self.emptyListLabel.frame = NSMakeRect(r.origin.x + 12, r.origin.y + (r.size.height - 20) / 2.0, r.size.width - 24, 20);
    }
    [self updateProfileButtons];
    [self updateDetailFromActiveProfile];
}

- (void)updateProfileButtons {
    BOOL has = self.profiles.count > 0;
    BOOL canChange = [self.session allowsConfigChangeWhileConnected:self.isOn];
    self.addButton.enabled = !self.isBusy && canChange;
    self.editButton.enabled = has && !self.isBusy && canChange;
    self.deleteButton.enabled = has && !self.isBusy && canChange;
}

- (NSTextField *)makeLabel:(NSString *)text size:(CGFloat)size weight:(NSFontWeight)weight color:(NSColor *)color {
    (void)size;
    NSTextField *l = [NSTextField labelWithString:text];
    l.font = [NSFont systemFontOfSize:14 weight:weight]; l.textColor = color; l.bezeled = NO; l.editable = NO;
    return l;
}
- (NSColor *)bgColor {
    return self.darkTheme
        ? [NSColor colorWithCalibratedRed:0.11 green:0.12 blue:0.15 alpha:1]
        : [NSColor colorWithCalibratedRed:0.95 green:0.95 blue:0.97 alpha:1];
}
- (NSColor *)panelColor {
    return self.darkTheme
        ? [NSColor colorWithCalibratedWhite:0.16 alpha:1]
        : [NSColor colorWithCalibratedWhite:1.0 alpha:1];
}
- (NSColor *)profileListBgColor {
    return self.darkTheme
        ? [NSColor colorWithCalibratedWhite:0.10 alpha:1]
        : [NSColor colorWithCalibratedRed:0.90 green:0.91 blue:0.94 alpha:1];
}
- (NSColor *)profileCardFillColor {
    return self.darkTheme
        ? [NSColor colorWithCalibratedWhite:0.20 alpha:1]
        : [NSColor colorWithCalibratedWhite:1.0 alpha:1];
}
- (NSColor *)profileCardBorderColor {
    return self.darkTheme
        ? [NSColor colorWithCalibratedWhite:0.36 alpha:1]
        : [NSColor colorWithCalibratedWhite:0.72 alpha:1];
}
- (NSColor *)primaryTextColor {
    return self.darkTheme ? NSColor.whiteColor : [NSColor colorWithCalibratedWhite:0.12 alpha:1];
}
- (NSColor *)secondaryTextColor:(CGFloat)alpha {
    return [[self primaryTextColor] colorWithAlphaComponent:alpha];
}
- (void)styleInputField:(NSTextField *)field {
    field.font = [NSFont systemFontOfSize:14]; field.bezeled = YES; field.bezelStyle = NSTextFieldRoundedBezel;
    field.drawsBackground = YES; field.backgroundColor = [NSColor textBackgroundColor]; field.textColor = [NSColor textColor];
}
- (void)styleActionButton:(NSButton *)btn color:(NSColor *)color {
    btn.bordered = NO; btn.wantsLayer = YES; btn.layer.backgroundColor = color.CGColor;
    btn.layer.cornerRadius = 10; btn.layer.masksToBounds = YES;
    CGFloat fontSize = (btn == self.actionButton) ? 16 : 14;
    btn.attributedTitle = [[NSAttributedString alloc] initWithString:btn.title attributes:@{
        NSForegroundColorAttributeName: NSColor.whiteColor, NSFontAttributeName: [NSFont systemFontOfSize:fontSize weight:NSFontWeightSemibold]}];
}
- (void)loadThemePreference {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kThemeDarkKey] == nil) self.darkTheme = YES;
    else self.darkTheme = [ud boolForKey:kThemeDarkKey];
}
- (void)saveThemePreference {
    [[NSUserDefaults standardUserDefaults] setBool:self.darkTheme forKey:kThemeDarkKey];
}
- (void)themeTapped {
    self.darkTheme = !self.darkTheme;
    [self saveThemePreference];
    [self applyTheme];
}
- (void)recolorConfigFormLabels {
    NSView *form = self.configScrollView.documentView;
    for (NSView *v in form.subviews) {
        if (![v isKindOfClass:[NSTextField class]]) continue;
        NSTextField *tf = (NSTextField *)v;
        if (tf.editable || [tf isKindOfClass:[NSSecureTextField class]]) continue;
        tf.textColor = [self secondaryTextColor:0.75];
    }
}

- (void)applyTheme {
    NSAppearance *app = [NSAppearance appearanceNamed:self.darkTheme ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    self.window.appearance = app;
    self.configWindow.appearance = app;
    self.bypassWindow.appearance = app;
    self.window.backgroundColor = [self bgColor];
    self.configWindow.backgroundColor = [self bgColor];
    self.bypassWindow.backgroundColor = [self bgColor];
    self.bypassLabel.textColor = [self secondaryTextColor:0.7];
    self.bypassEmptyLabel.textColor = [self secondaryTextColor:0.45];
    self.bypassTitleLabel.textColor = [self primaryTextColor];
    self.bypassHintLabel.textColor = [self secondaryTextColor:0.55];
    self.bypassScroll.backgroundColor = [self profileListBgColor];
    self.bypassList.wantsLayer = YES;
    self.bypassList.layer.backgroundColor = [self profileListBgColor].CGColor;
    self.themeButton.title = self.darkTheme ? @"☀︎" : @"☾";
    self.statusLabel.textColor = self.isOn ? NSColor.systemGreenColor : [self secondaryTextColor:0.85];
    if (self.ipLabel) self.ipLabel.textColor = [self secondaryTextColor:0.85];
    self.profilesHeader.textColor = [self secondaryTextColor:0.7];
    self.emptyListLabel.textColor = [self secondaryTextColor:0.45];
    self.footerLabel.textColor = [self secondaryTextColor:0.32];
    if (self.versionLabel) self.versionLabel.textColor = [self secondaryTextColor:0.28];
    if (self.busyLabel.stringValue.length == 0)
        self.busyLabel.textColor = [self secondaryTextColor:0.45];
    self.profilesScroll.backgroundColor = [self profileListBgColor];
    self.profilesList.wantsLayer = YES;
    self.profilesList.layer.backgroundColor = [self profileListBgColor].CGColor;
    self.configScrollView.backgroundColor = [self panelColor];
    self.configTitleLabel.textColor = [self primaryTextColor];
    [self recolorConfigFormLabels];
    [self reloadProfilesUI];
    [self reloadBypassIcons];
    [self reloadBypassPicker];
    [self layoutCenteredStatus];
    [self applyUIOn:self.isOn detail:nil];
}

- (void)refreshPublicIP {
    self.publicIP = @"...";
    [self layoutCenteredStatus];
    NSURL *url = [NSURL URLWithString:@"https://api.ipify.org"];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *ip = @"—";
        if (data.length > 0) {
            NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (raw.length > 0) {
                ip = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (ip.length == 0) ip = @"—";
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.publicIP = ip;
            [self layoutCenteredStatus];
        });
    }];
    [task resume];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    self.session = [[VPNSessionPolicy alloc] initWithMaxReconnectAttempts:3];
    [self loadThemePreference];
    [self loadProfilesStore];
    [self loadBypassApps];
    self.bypassRoutingActive = YES;
    [self buildMainWindow]; [self buildConfigWindow]; [self buildBypassWindow];
    [self applyTheme];
    [self reloadProfilesUI];
    [self reloadBypassIcons];
    [self refreshPublicIP];
    [self refreshAuthAndStatus];
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshStatus) userInfo:nil repeats:YES];
    [NSApp activateIgnoringOtherApps:YES]; [self.window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)s { return !self.window.isVisible; }

- (void)buildMainWindow {
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,kMainW,kMainH)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"ASO VPN"; [self.window center]; self.window.releasedWhenClosed = NO;
    self.window.titlebarAppearsTransparent = YES; self.window.backgroundColor = [self bgColor]; self.window.delegate = self;
    NSView *c = [[NSView alloc] initWithFrame:NSMakeRect(0,0,kMainW,kMainH)]; self.window.contentView = c;

    CGFloat side = 16;

    // Bottom stack first so list can sit above Add with a fixed 3-row height.
    CGFloat vGap = 16;
    // Connect sits above email/version footer (extra gap under the main button).
    CGFloat connectY = 67;
    CGFloat bypassY = connectY + 44 + 20;
    CGFloat bypassRowH = 76;
    CGFloat addRowY = bypassY + bypassRowH + 24;
    CGFloat listH = 3 * kProfileRowH + 2 * kProfileGap;
    CGFloat listBottom = addRowY + 26 + 12;
    CGFloat listTop = listBottom + listH;

    // Your IP → Configs gap is 3× the previous ~12px gap → 36px
    CGFloat ipConfigsGap = 36;
    CGFloat headerH = 18;
    CGFloat headerY = listTop + 6;
    CGFloat statusY = headerY + headerH + ipConfigsGap;
    // Extra top inset so Connected/Disconnected sits clear of the titlebar.

    self.themeButton = [[NSButton alloc] initWithFrame:NSMakeRect(kMainW - side - 32, kMainH - 40, 32, 28)];
    self.themeButton.title = @"☀︎";
    self.themeButton.bezelStyle = NSBezelStyleRounded;
    self.themeButton.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    self.themeButton.target = self;
    self.themeButton.action = @selector(themeTapped);
    self.themeButton.toolTip = @"Toggle light / dark theme";
    [c addSubview:self.themeButton];

    self.statusDot = [[NSView alloc] initWithFrame:NSMakeRect(0, statusY + 4, 12, 12)];
    self.statusDot.wantsLayer = YES; self.statusDot.layer.cornerRadius = 6;
    self.statusDot.layer.backgroundColor = NSColor.systemOrangeColor.CGColor; [c addSubview:self.statusDot];

    self.statusWord = @"Checking…";
    self.publicIP = @"...";
    self.statusLabel = [self makeLabel:@"Checking… - ..." size:14 weight:NSFontWeightSemibold color:[self primaryTextColor]];
    self.statusLabel.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    self.statusLabel.alignment = NSTextAlignmentCenter;
    self.statusLabel.selectable = YES;
    self.statusLabel.editable = NO;
    self.statusLabel.drawsBackground = NO;
    self.statusLabel.toolTip = @"Click to copy IP";
    self.statusLabel.frame = NSMakeRect(side, statusY, kMainW - side*2, 22);
    NSClickGestureRecognizer *copyIP = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(copyPublicIP:)];
    [self.statusLabel addGestureRecognizer:copyIP];
    [c addSubview:self.statusLabel];

    self.detailLabel = [self makeLabel:@"" size:12 weight:NSFontWeightRegular color:[self secondaryTextColor:0.5]];
    self.detailLabel.hidden = YES;
    [self layoutCenteredStatus];

    self.profilesHeader = [self makeLabel:@"Configs" size:12 weight:NSFontWeightSemibold color:[self secondaryTextColor:0.7]];
    self.profilesHeader.frame = NSMakeRect(side, headerY, kMainW - side*2, headerH); [c addSubview:self.profilesHeader];

    CGFloat listW = kMainW - side * 2;
    self.profilesScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(side, listBottom, listW, listH)];
    self.profilesScroll.hasVerticalScroller = YES;
    self.profilesScroll.hasHorizontalScroller = NO;
    self.profilesScroll.borderType = NSNoBorder;
    self.profilesScroll.autohidesScrollers = YES;
    self.profilesScroll.scrollerStyle = NSScrollerStyleOverlay;
    self.profilesScroll.horizontalScrollElasticity = NSScrollElasticityNone;
    self.profilesScroll.wantsLayer = YES;
    self.profilesScroll.layer.cornerRadius = 10;
    self.profilesScroll.layer.masksToBounds = YES;
    self.profilesScroll.clipsToBounds = YES;
    self.profilesScroll.backgroundColor = [self profileListBgColor];
    self.profilesScroll.drawsBackground = YES;
    if (@available(macOS 11.0, *)) {
        self.profilesScroll.automaticallyAdjustsContentInsets = NO;
        self.profilesScroll.contentInsets = NSEdgeInsetsZero;
    }
    self.profilesScroll.contentView.clipsToBounds = YES;

    self.profilesList = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, listW, listH)];
    self.profilesList.wantsLayer = YES;
    self.profilesList.layer.backgroundColor = [self profileListBgColor].CGColor;
    self.profilesScroll.documentView = self.profilesList;
    [c addSubview:self.profilesScroll];

    self.emptyListLabel = [self makeLabel:@"No config yet" size:14 weight:NSFontWeightMedium color:[self secondaryTextColor:0.45]];
    self.emptyListLabel.alignment = NSTextAlignmentCenter;
    NSRect lr = self.profilesScroll.frame;
    self.emptyListLabel.frame = NSMakeRect(lr.origin.x + 8, lr.origin.y + (lr.size.height - 20) / 2.0, lr.size.width - 16, 20);
    [c addSubview:self.emptyListLabel];
    self.emptyListLabel.hidden = YES;

    CGFloat btnGap = 10;
    CGFloat btnW = (kMainW - side*2 - 2 * btnGap) / 3.0;
    self.addButton = [[NSButton alloc] initWithFrame:NSMakeRect(side, addRowY, btnW, 26)];
    self.addButton.title = @"Add"; self.addButton.bezelStyle = NSBezelStyleRounded; self.addButton.font = [NSFont systemFontOfSize:14];
    self.addButton.target = self; self.addButton.action = @selector(addConfigTapped);
    [c addSubview:self.addButton];

    self.editButton = [[NSButton alloc] initWithFrame:NSMakeRect(side + btnW + btnGap, addRowY, btnW, 26)];
    self.editButton.title = @"Edit"; self.editButton.bezelStyle = NSBezelStyleRounded; self.editButton.font = [NSFont systemFontOfSize:14];
    self.editButton.target = self; self.editButton.action = @selector(editConfigTapped);
    [c addSubview:self.editButton];

    self.deleteButton = [[NSButton alloc] initWithFrame:NSMakeRect(side + 2 * (btnW + btnGap), addRowY, btnW, 26)];
    self.deleteButton.title = @"Delete"; self.deleteButton.bezelStyle = NSBezelStyleRounded; self.deleteButton.font = [NSFont systemFontOfSize:14];
    self.deleteButton.target = self; self.deleteButton.action = @selector(deleteConfigTapped);
    [c addSubview:self.deleteButton];

    self.bypassIconsView = [[NSView alloc] initWithFrame:NSMakeRect(side, bypassY, kMainW - side*2 - 78, bypassRowH)];
    [c addSubview:self.bypassIconsView];

    self.bypassEmptyLabel = [self makeLabel:@"None selected" size:12 weight:NSFontWeightRegular color:[self secondaryTextColor:0.45]];
    self.bypassEmptyLabel.frame = NSMakeRect(side, bypassY + 28, 180, 18);
    [c addSubview:self.bypassEmptyLabel];

    self.bypassButton = [[NSButton alloc] initWithFrame:NSMakeRect(kMainW - side - 70, bypassY + 24, 70, 28)];
    self.bypassButton.title = @"Apps";
    self.bypassButton.bezelStyle = NSBezelStyleRounded;
    self.bypassButton.font = [NSFont systemFontOfSize:14];
    self.bypassButton.target = self;
    self.bypassButton.action = @selector(bypassTapped);
    self.bypassButton.toolTip = @"Choose apps that should use normal internet";
    [c addSubview:self.bypassButton];

    self.actionButton = [[NSButton alloc] initWithFrame:NSMakeRect(side, connectY, kMainW - side*2, 44)];
    self.actionButton.title = @"Connect"; self.actionButton.target = self; self.actionButton.action = @selector(toggleTapped);
    [self styleActionButton:self.actionButton color:NSColor.systemGreenColor]; [c addSubview:self.actionButton];

    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"—";
    self.footerLabel = [self makeLabel:[NSString stringWithFormat:@"asoodeh.dev@gmail.com   v%@", ver] size:14 weight:NSFontWeightRegular color:[self secondaryTextColor:0.32]];
    self.footerLabel.alignment = NSTextAlignmentCenter;
    self.footerLabel.frame = NSMakeRect(side, 28, kMainW - side*2, 18); [c addSubview:self.footerLabel];

    self.busyLabel = [self makeLabel:@"" size:12 weight:NSFontWeightRegular color:[self secondaryTextColor:0.45]];
    self.busyLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightRegular];
    self.busyLabel.alignment = NSTextAlignmentCenter;
    self.busyLabel.frame = NSMakeRect(side, 6, kMainW - side*2, 16); [c addSubview:self.busyLabel];
}

- (NSTextField *)addLabeledField:(NSString *)label inView:(FlippedView *)parent y:(CGFloat)y width:(CGFloat)w x:(CGFloat)x secure:(BOOL)secure {
    NSTextField *cap = [self makeLabel:label size:12 weight:NSFontWeightMedium color:[self secondaryTextColor:0.75]];
    cap.frame = NSMakeRect(x,y,w,18); [parent addSubview:cap];
    NSTextField *field = secure ? [[NSSecureTextField alloc] initWithFrame:NSMakeRect(x,y+20,w,kFieldH)] : [[NSTextField alloc] initWithFrame:NSMakeRect(x,y+20,w,kFieldH)];
    [self styleInputField:field]; [parent addSubview:field]; return field;
}

- (NSDictionary *)appInfoAtURL:(NSURL *)url {
    if (!url.path.length) return nil;
    NSString *path = url.path;
    if (![path.pathExtension.lowercaseString isEqualToString:@"app"]) return nil;
    if ([path containsString:@"/ASO VPN.app"]) return nil;
    NSBundle *bundle = [NSBundle bundleWithURL:url];
    NSString *bid = bundle.bundleIdentifier ?: @"";
    NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (!name.length) name = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
    if (!name.length) name = url.URLByDeletingPathExtension.lastPathComponent;
    if (!name.length) return nil;
    return @{@"id": bid.length ? bid : path, @"name": name, @"path": path};
}

- (void)addAppsFromDirectory:(NSString *)dir into:(NSMutableDictionary *)byId {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) return;
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *item in items) {
        if (![item.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:item];
        NSDictionary *info = [self appInfoAtURL:[NSURL fileURLWithPath:path]];
        if (!info) continue;
        NSString *key = info[@"id"];
        if (!byId[key]) byId[key] = info;
    }
}

- (NSArray<NSDictionary *> *)discoverInstalledApps {
    NSMutableDictionary *byId = [NSMutableDictionary dictionary];
    NSString *homeApps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    for (NSString *dir in @[@"/Applications", homeApps, @"/System/Applications",
                            @"/Applications/Utilities", @"/System/Applications/Utilities",
                            @"/System/Cryptexes/App/System/Applications"]) {
        [self addAppsFromDirectory:dir into:byId];
    }
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
        NSDictionary *info = [self appInfoAtURL:app.bundleURL];
        if (!info) continue;
        NSString *key = info[@"id"];
        if (!byId[key]) byId[key] = info;
    }
    return [byId.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
}

- (BOOL)bypassContainsPath:(NSString *)path {
    for (NSDictionary *app in self.bypassApps) {
        if ([app[@"path"] isEqualToString:path]) return YES;
    }
    return NO;
}

- (void)loadBypassApps {
    self.bypassApps = [NSMutableArray array];
    [self ensureSupportFiles];
    NSData *data = [NSData dataWithContentsOfURL:[self bypassStoreURL]];
    if (data.length) {
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([root isKindOfClass:[NSArray class]]) {
            for (NSDictionary *d in (NSArray *)root) {
                if (![d isKindOfClass:[NSDictionary class]]) continue;
                NSString *path = [d[@"path"] isKindOfClass:[NSString class]] ? d[@"path"] : @"";
                if (!path.length) continue;
                NSString *name = [d[@"name"] isKindOfClass:[NSString class]] ? d[@"name"] : path.lastPathComponent.stringByDeletingPathExtension;
                NSString *bid = [d[@"id"] isKindOfClass:[NSString class]] ? d[@"id"] : path;
                BOOL enabled = YES;
                if ([d[@"enabled"] isKindOfClass:[NSNumber class]]) enabled = [d[@"enabled"] boolValue];
                [self.bypassApps addObject:@{@"id": bid, @"name": name, @"path": path, @"enabled": @(enabled)}];
            }
        }
    }
    [self writeBypassListFile];
}

- (BOOL)saveBypassApps {
    [self ensureSupportFiles];
    NSData *data = [NSJSONSerialization dataWithJSONObject:self.bypassApps ?: @[] options:NSJSONWritingPrettyPrinted error:nil];
    if (!data || ![data writeToURL:[self bypassStoreURL] atomically:YES]) return NO;
    return [self writeBypassListFile];
}

- (BOOL)writeBypassListFile {
    NSMutableString *body = [NSMutableString string];
    for (NSDictionary *app in self.bypassApps) {
        if (![self bypassAppEnabled:app]) continue;
        NSString *path = app[@"path"];
        if (path.length) [body appendFormat:@"%@\n", path];
    }
    return [body writeToURL:[self bypassListURL] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (BOOL)bypassAppEnabled:(NSDictionary *)app {
    id value = app[@"enabled"];
    if ([value isKindOfClass:[NSNumber class]]) return [value boolValue];
    return YES;
}

- (BOOL)bypassHasEnabledApps {
    for (NSDictionary *app in self.bypassApps) {
        if ([self bypassAppEnabled:app]) return YES;
    }
    return NO;
}

- (void)syncBypassRouting {
    BOOL has = [self bypassHasEnabledApps];
    BOOL on = self.isOn;
    if (has && on) {
        self.bypassRoutingActive = YES;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [self runScriptEx:@[@"bypass-start"]];
        });
        return;
    }
    if (!self.bypassRoutingActive) return;
    self.bypassRoutingActive = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self runScriptEx:@[@"bypass-stop"]];
    });
}

- (void)reloadBypassIcons {
    for (NSView *v in [self.bypassIconsView.subviews copy]) [v removeFromSuperview];
    BOOL empty = self.bypassApps.count == 0;
    self.bypassEmptyLabel.hidden = !empty;
    if (empty) return;
    CGFloat x = 0, size = 56, col = 62, gap = 8;
    NSInteger maxIcons = 4;
    NSInteger shown = MIN((NSInteger)self.bypassApps.count, maxIcons);
    for (NSInteger i = 0; i < shown; i++) {
        NSDictionary *app = self.bypassApps[i];
        BOOL enabled = [self bypassAppEnabled:app];
        NSButton *icon = [[NSButton alloc] initWithFrame:NSMakeRect(x, 18, size, size)];
        icon.image = [[NSWorkspace sharedWorkspace] iconForFile:app[@"path"]];
        icon.imageScaling = NSImageScaleProportionallyUpOrDown;
        icon.bordered = NO;
        icon.imagePosition = NSImageOnly;
        icon.alphaValue = enabled ? 1.0 : 0.38;
        icon.tag = i;
        icon.target = self;
        icon.action = @selector(toggleBypassIcon:);
        icon.toolTip = enabled ? @"Normal internet" : @"VPN";
        [self.bypassIconsView addSubview:icon];

        NSTextField *mode = [self makeLabel:enabled ? @"Normal" : @"VPN" size:12 weight:NSFontWeightMedium color:enabled ? NSColor.systemGreenColor : [self secondaryTextColor:0.55]];
        mode.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
        mode.alignment = NSTextAlignmentCenter;
        mode.frame = NSMakeRect(x - 4, 0, col, 16);
        [self.bypassIconsView addSubview:mode];
        x += col + gap;
    }
    if ((NSInteger)self.bypassApps.count > maxIcons) {
        NSTextField *more = [self makeLabel:[NSString stringWithFormat:@"+%ld", (long)(self.bypassApps.count - maxIcons)]
                                       size:12 weight:NSFontWeightSemibold color:[self secondaryTextColor:0.7]];
        more.frame = NSMakeRect(x, 28, 36, 18);
        [self.bypassIconsView addSubview:more];
    }
}

- (void)toggleBypassIcon:(NSButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= (NSInteger)self.bypassApps.count) return;
    NSMutableDictionary *app = [self.bypassApps[idx] mutableCopy];
    app[@"enabled"] = @(![self bypassAppEnabled:app]);
    self.bypassApps[idx] = app;
    [self saveBypassApps];
    [self reloadBypassIcons];
    [self syncBypassRouting];
}

- (void)toggleBypassApp:(NSButton *)sender {
    NSInteger idx = sender.tag;
    NSArray *visible = [self visibleInstalledApps];
    if (idx < 0 || idx >= (NSInteger)visible.count) return;
    NSDictionary *app = visible[idx];
    NSString *path = app[@"path"];
    if ([self bypassContainsPath:path]) {
        NSIndexSet *remove = [self.bypassApps indexesOfObjectsPassingTest:^BOOL(NSDictionary *obj, NSUInteger i, BOOL *stop) {
            return [obj[@"path"] isEqualToString:path];
        }];
        [self.bypassApps removeObjectsAtIndexes:remove];
    } else {
        NSMutableDictionary *added = [app mutableCopy];
        added[@"enabled"] = @YES;
        [self.bypassApps addObject:added];
    }
    [self saveBypassApps];
    [self reloadBypassIcons];
    [self reloadBypassPicker];
    [self syncBypassRouting];
}

- (NSArray<NSDictionary *> *)visibleInstalledApps {
    NSString *q = [self.bypassSearchField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!q.length) return self.installedApps ?: @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *app in self.installedApps) {
        if ([app[@"name"] localizedCaseInsensitiveContainsString:q]) [out addObject:app];
    }
    return out;
}

- (void)reloadBypassPicker {
    if (!self.bypassList) return;
    CGFloat listW = NSWidth(self.bypassScroll.bounds);
    if (listW < 80) listW = kBypassW - 32;
    CGFloat y = 8;
    for (NSView *v in [self.bypassList.subviews copy]) [v removeFromSuperview];
    NSArray *visible = [self visibleInstalledApps];
    for (NSInteger i = 0; i < (NSInteger)visible.count; i++) {
        NSDictionary *app = visible[i];
        NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(8, y, listW - 16, kBypassRowH - 4)];
        NSImageView *icon = [[NSImageView alloc] initWithFrame:NSMakeRect(8, 6, 28, 28)];
        icon.image = [[NSWorkspace sharedWorkspace] iconForFile:app[@"path"]];
        icon.imageScaling = NSImageScaleProportionallyUpOrDown;
        NSTextField *name = [self makeLabel:app[@"name"] size:13 weight:NSFontWeightMedium color:[self primaryTextColor]];
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        name.frame = NSMakeRect(44, 9, listW - 120, 20);
        NSButton *check = [[NSButton alloc] initWithFrame:NSMakeRect(listW - 52, 8, 28, 24)];
        check.buttonType = NSButtonTypeSwitch;
        check.title = @"";
        check.state = [self bypassContainsPath:app[@"path"]] ? NSControlStateValueOn : NSControlStateValueOff;
        check.tag = i;
        check.target = self;
        check.action = @selector(toggleBypassApp:);
        [row addSubview:icon];
        [row addSubview:name];
        [row addSubview:check];
        [self.bypassList addSubview:row];
        y += kBypassRowH;
    }
    CGFloat contentH = MAX(NSHeight(self.bypassScroll.bounds), y + 8);
    self.bypassList.frame = NSMakeRect(0, 0, listW, contentH);
}

- (void)bypassSearchChanged:(NSNotification *)n {
    (void)n;
    [self reloadBypassPicker];
}

- (void)bypassTapped {
    if (self.isBusy) return;
    self.installedApps = [[self discoverInstalledApps] mutableCopy];
    self.bypassSearchField.stringValue = @"";
    [self reloadBypassPicker];
    if (!self.bypassWindow.isVisible) {
        NSRect mf = self.window.frame, bf = self.bypassWindow.frame;
        bf.origin.x = NSMidX(mf) - bf.size.width / 2;
        bf.origin.y = NSMidY(mf) - bf.size.height / 2;
        [self.bypassWindow setFrame:bf display:NO];
    }
    [self.bypassWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)bypassDoneTapped {
    [self.bypassWindow orderOut:nil];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)buildBypassWindow {
    self.bypassWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kBypassW, kBypassH)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.bypassWindow.title = @"Normal Internet Apps";
    self.bypassWindow.releasedWhenClosed = NO;
    self.bypassWindow.titlebarAppearsTransparent = YES;
    self.bypassWindow.backgroundColor = [self bgColor];
    self.bypassWindow.delegate = self;
    NSView *c = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kBypassW, kBypassH)];
    self.bypassWindow.contentView = c;

    self.bypassTitleLabel = [self makeLabel:@"Normal internet apps" size:18 weight:NSFontWeightBold color:[self primaryTextColor]];
    self.bypassTitleLabel.frame = NSMakeRect(24, kBypassH - 44, kBypassW - 48, 26);
    [c addSubview:self.bypassTitleLabel];

    self.bypassHintLabel = [self makeLabel:@"Checked apps reopen on normal internet." size:12 weight:NSFontWeightRegular color:[self secondaryTextColor:0.55]];
    self.bypassHintLabel.frame = NSMakeRect(24, kBypassH - 68, kBypassW - 48, 18);
    [c addSubview:self.bypassHintLabel];

    self.bypassSearchField = [[NSTextField alloc] initWithFrame:NSMakeRect(16, kBypassH - 104, kBypassW - 32, 28)];
    self.bypassSearchField.placeholderString = @"Search apps";
    [self styleInputField:self.bypassSearchField];
    [c addSubview:self.bypassSearchField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bypassSearchChanged:) name:NSControlTextDidChangeNotification object:self.bypassSearchField];

    self.bypassScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 68, kBypassW - 32, kBypassH - 184)];
    self.bypassScroll.hasVerticalScroller = YES;
    self.bypassScroll.autohidesScrollers = YES;
    self.bypassScroll.borderType = NSNoBorder;
    self.bypassScroll.wantsLayer = YES;
    self.bypassScroll.layer.cornerRadius = 10;
    self.bypassScroll.layer.masksToBounds = YES;
    self.bypassScroll.backgroundColor = [self profileListBgColor];
    self.bypassScroll.drawsBackground = YES;
    self.bypassList = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, kBypassW - 32, kBypassH - 184)];
    self.bypassList.wantsLayer = YES;
    self.bypassList.layer.backgroundColor = [self profileListBgColor].CGColor;
    self.bypassScroll.documentView = self.bypassList;
    [c addSubview:self.bypassScroll];

    self.bypassDoneButton = [[NSButton alloc] initWithFrame:NSMakeRect(24, 16, kBypassW - 48, 40)];
    self.bypassDoneButton.title = @"Done";
    self.bypassDoneButton.target = self;
    self.bypassDoneButton.action = @selector(bypassDoneTapped);
    [self styleActionButton:self.bypassDoneButton color:[NSColor colorWithCalibratedRed:0.20 green:0.45 blue:0.95 alpha:1]];
    [c addSubview:self.bypassDoneButton];
}

- (void)buildConfigWindow {
    self.configWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,kCfgW,kCfgH) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    self.configWindow.title = @"Connection Settings"; self.configWindow.releasedWhenClosed = NO;
    self.configWindow.titlebarAppearsTransparent = YES; self.configWindow.backgroundColor = [self bgColor]; self.configWindow.delegate = self;
    NSView *c = [[NSView alloc] initWithFrame:NSMakeRect(0,0,kCfgW,kCfgH)]; self.configWindow.contentView = c;
    self.configTitleLabel = [self makeLabel:@"Connection settings" size:18 weight:NSFontWeightBold color:[self primaryTextColor]];
    self.configTitleLabel.frame = NSMakeRect(24,kCfgH-44,kCfgW-48,26); [c addSubview:self.configTitleLabel];
    self.configScrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(16,kCfgBottomH,kCfgW-32,kCfgH-80-kCfgBottomH)];
    self.configScrollView.hasVerticalScroller = YES; self.configScrollView.autohidesScrollers = YES; self.configScrollView.borderType = NSBezelBorder;
    self.configScrollView.backgroundColor = [self panelColor];
    CGFloat pad = 16, full = kCfgW-32-pad*2, gap = 12, portW = 72, hostW = full - gap - portW;
    FlippedView *form = [[FlippedView alloc] initWithFrame:NSMakeRect(0,0,kCfgW-32,420)];
    CGFloat y = pad;
    self.nameField = [self addLabeledField:@"Name" inView:form y:y width:full x:pad secure:NO]; y += kFieldRowH;
    self.hostField = [self addLabeledField:@"Host" inView:form y:y width:hostW x:pad secure:NO];
    self.portField = [self addLabeledField:@"Port" inView:form y:y width:portW x:pad + hostW + gap secure:NO]; y += kFieldRowH;
    self.userField = [self addLabeledField:@"User" inView:form y:y width:full x:pad secure:NO]; y += kFieldRowH;
    self.passField = (NSSecureTextField *)[self addLabeledField:@"Password" inView:form y:y width:full x:pad secure:YES]; y += kFieldRowH;
    self.keyField = [self addLabeledField:@"SSH Key path (optional)" inView:form y:y width:full x:pad secure:NO]; y += kFieldRowH+12;
    form.frame = NSMakeRect(0,0,kCfgW-32,y); self.configScrollView.documentView = form; [c addSubview:self.configScrollView];
    self.configStatusLabel = [self makeLabel:@"" size:11 weight:NSFontWeightRegular color:NSColor.systemGreenColor];
    self.configStatusLabel.alignment = NSTextAlignmentCenter; self.configStatusLabel.frame = NSMakeRect(24,56,kCfgW-48,18); [c addSubview:self.configStatusLabel];
    self.saveButton = [[NSButton alloc] initWithFrame:NSMakeRect(24,16,kCfgW-48,44)]; self.saveButton.title = @"Save Config";
    self.saveButton.target = self; self.saveButton.action = @selector(saveConfig);
    [self styleActionButton:self.saveButton color:[NSColor colorWithCalibratedRed:0.20 green:0.45 blue:0.95 alpha:1]]; [c addSubview:self.saveButton];
}

- (void)showConfigWindow {
    if (!self.configWindow.isVisible) {
        NSRect mf = self.window.frame, cf = self.configWindow.frame;
        cf.origin.x = NSMidX(mf)-cf.size.width/2; cf.origin.y = NSMidY(mf)-cf.size.height/2;
        [self.configWindow setFrame:cf display:NO];
    }
    [self.configWindow makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}

- (void)loadFieldsFromProfile:(VPNProfile *)p {
    self.nameField.stringValue = p.name ?: @"";
    self.hostField.stringValue = p.host ?: @"";
    self.userField.stringValue = p.user ?: @"";
    self.passField.stringValue = p.password ?: @"";
    self.portField.stringValue = p.port ?: @"";
    self.keyField.stringValue = p.key ?: @"";
    self.configStatusLabel.stringValue = @"";
}

- (void)addConfigTapped {
    if (self.isBusy) return;
    if (![self.session allowsConfigChangeWhileConnected:self.isOn]) {
        self.busyLabel.stringValue = @"Disconnect before changing config";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    self.editingProfileId = nil;
    self.configWindow.title = @"Add Config";
    [self loadFieldsFromProfile:[VPNProfile new]];
    self.portField.stringValue = @"22";
    [self showConfigWindow];
}

- (void)editConfigTapped {
    if (self.isBusy) return;
    if (![self.session allowsConfigChangeWhileConnected:self.isOn]) {
        self.busyLabel.stringValue = @"Disconnect before editing";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    NSInteger row = [self indexOfActiveProfile];
    if (row < 0 || row >= (NSInteger)self.profiles.count) {
        self.busyLabel.stringValue = @"Select a config first";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    VPNProfile *p = self.profiles[row];
    self.editingProfileId = p.profileId;
    self.configWindow.title = @"Edit Config";
    [self loadFieldsFromProfile:p];
    [self showConfigWindow];
}

- (void)deleteConfigTapped {
    if (self.isBusy) return;
    if (![self.session allowsConfigChangeWhileConnected:self.isOn]) {
        self.busyLabel.stringValue = @"Disconnect before changing config";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    NSInteger row = [self indexOfActiveProfile];
    if (row < 0 || row >= (NSInteger)self.profiles.count) return;
    VPNProfile *p = self.profiles[row];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Delete this config?";
    alert.informativeText = [NSString stringWithFormat:@"\"%@\" (%@) will be removed permanently.", p.displayTitle, p.subtitle];
    [alert addButtonWithTitle:@"Delete"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    BOOL wasActive = [p.profileId isEqualToString:self.activeProfileId];
    [self.profiles removeObjectAtIndex:row];
    if (wasActive) {
        self.activeProfileId = self.profiles.firstObject.profileId;
        [self invalidateTunnelSession];
        if (self.isOn) {
            [self.session userClearedIntent];
            self.autoReconnectPending = NO;
            [self runVPN:@"off" busyMessage:@"Disconnecting deleted config…"];
        }
    }
    [self saveProfilesStore];
    [self syncActiveToVpnConf];
    [self reloadProfilesUI];
    [self refreshStatus];
}

- (void)saveConfig {
    if (![self.session allowsConfigChangeWhileConnected:self.isOn]) {
        self.configStatusLabel.textColor = NSColor.systemOrangeColor;
        self.configStatusLabel.stringValue = @"Disconnect before saving";
        return;
    }
    [self ensureSupportFiles];
    NSString *name = [self.nameField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *host = [self.hostField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *user = [self.userField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *password = self.passField.stringValue ?: @"";
    NSString *port = [self.portField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *key = [self.keyField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (!host.length || !user.length) {
        self.configStatusLabel.textColor = NSColor.systemRedColor;
        self.configStatusLabel.stringValue = @"Host and User are required";
        return;
    }
    if (port.length > 0 && port.integerValue <= 0) {
        self.configStatusLabel.textColor = NSColor.systemRedColor;
        self.configStatusLabel.stringValue = @"Port must be a number";
        return;
    }
    if (!name.length) name = host;

    VPNProfile *existing = [self profileWithId:self.editingProfileId];
    if (password.length == 0 && existing.password.length > 0) password = existing.password;

    BOOL isNew = (existing == nil);
    VPNProfile *cfg = existing ?: [VPNProfile profileWithName:name host:host user:user password:password port:port key:key];
    cfg.name = name; cfg.host = host; cfg.user = user; cfg.password = password; cfg.port = port; cfg.key = key;
    if (isNew) [self.profiles addObject:cfg];

    self.activeProfileId = cfg.profileId;
    if (![self saveProfilesStore] || ![self syncActiveToVpnConf]) {
        self.configStatusLabel.textColor = NSColor.systemRedColor;
        self.configStatusLabel.stringValue = @"Save failed";
        return;
    }

    [self invalidateTunnelSession];
    self.passField.stringValue = password;
    self.configStatusLabel.textColor = NSColor.systemGreenColor;
    self.configStatusLabel.stringValue = isNew ? @"Config added" : @"Config saved";
    [self reloadProfilesUI];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.configWindow orderOut:nil];
        [self.window makeKeyAndOrderFront:nil];
        [self refreshStatus];
    });
}

- (BOOL)vpnScriptReady {
    NSString *path = [self scriptURL].path;
    return path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:path];
}

- (void)showSetupError:(NSString *)message {
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Setup failed";
    alert.informativeText = message.length ? message : @"Could not finish one-time admin setup.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (NSString *)shortErrorFromOutput:(NSString *)output {
    NSString *clean = [self stripAnsi:output ?: @""];
    NSArray<NSString *> *lines = [clean componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSString *best = nil;
    for (NSString *raw in lines) {
        NSString *t = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!t.length) continue;
        if ([t hasPrefix:@"STATE="] || [t hasPrefix:@"AUTH="] || [t hasPrefix:@"Target:"]) continue;
        best = t;
    }
    if (best.length > 220) best = [[best substringToIndex:217] stringByAppendingString:@"..."];
    return best ?: @"";
}

- (BOOL)ensureAuthBeforeConnectBlocking {
    if (![self vpnScriptReady]) {
        dispatch_sync(dispatch_get_main_queue(), ^{
            self.busyLabel.stringValue = @"App broken: vpn.sh missing — rebuild with ./build.sh";
            self.busyLabel.textColor = NSColor.systemRedColor;
        });
        return NO;
    }
    __block BOOL ok = NO;
    ok = [self parseAuthOK:[self runScriptEx:@[@"auth-status"]][@"output"] ?: @""];
    dispatch_sync(dispatch_get_main_queue(), ^{
        self.hasAuth = ok;
        [self persistAuthGranted:ok];
    });
    if (ok) return YES;
    __block BOOL granted = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        granted = [self grantAdminOnceOnMainThread];
    });
    return granted;
}

- (NSString *)stripAnsi:(NSString *)s {
    if (!s.length) return @"";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\x1B\\[[0-9;]*m" options:0 error:nil];
    if (!re) return s;
    return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
}
- (BOOL)parseAuthOK:(NSString *)output {
    for (NSString *line in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *t = [[self stripAnsi:line] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([t isEqualToString:@"AUTH=OK"] || [t isEqualToString:@"STATE=AUTH_OK"]) return YES;
    }
    return NO;
}
- (BOOL)parseStateOn:(NSString *)output {
    for (NSString *line in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *t = [[self stripAnsi:line] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([t isEqualToString:@"STATE=ON"]) return YES;
        if ([t isEqualToString:@"STATE=OFF"] || [t isEqualToString:@"STATE=NEED_AUTH"]) return NO;
    }
    return [output containsString:@"Tunnel: RUNNING"];
}
- (NSString *)parseTarget:(NSString *)output {
    for (NSString *line in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *t = [self stripAnsi:line];
        if ([t hasPrefix:@"Target: "]) return [t substringFromIndex:8];
    }
    VPNProfile *p = [self activeProfile];
    return p ? [NSString stringWithFormat:@"%@ — %@", p.displayTitle, p.subtitle] : @"—";
}

- (void)persistAuthGranted:(BOOL)granted {
    [[NSUserDefaults standardUserDefaults] setBool:granted forKey:kAuthGrantedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (BOOL)refreshAuthFromScript {
    NSDictionary *st = [self runScriptEx:@[@"auth-status"]];
    BOOL ok = [self parseAuthOK:st[@"output"] ?: @""];
    self.hasAuth = ok;
    [self persistAuthGranted:ok];
    return ok;
}

- (BOOL)grantAdminOnceOnMainThread {
    if (![self vpnScriptReady]) {
        [self showSetupError:@"vpn.sh is missing from the app bundle.\n\nRun ./build.sh and open dist/ASO VPN.app again."];
        self.busyLabel.stringValue = @"App broken: vpn.sh missing";
        self.busyLabel.textColor = NSColor.systemRedColor;
        return NO;
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    self.busyLabel.stringValue = @"Enter Mac password once…";
    self.busyLabel.textColor = NSColor.systemOrangeColor;

    // No extra Allow alert — one system password dialog only, then saved forever.
    NSString *scriptPath = [self scriptURL].path;
    NSString *escaped = [[scriptPath stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSString *source = [NSString stringWithFormat:@"do shell script \"/bin/bash \\\"%@\\\" install-priv\" with administrator privileges", escaped];
    NSDictionary *errorInfo = nil;
    NSAppleScript *appleScript = [[NSAppleScript alloc] initWithSource:source];
    NSAppleEventDescriptor *result = [appleScript executeAndReturnError:&errorInfo];
    if (!result || errorInfo) {
        NSString *msg = errorInfo[NSAppleScriptErrorMessage] ?: @"Password dialog was cancelled or install failed.";
        [self showSetupError:msg];
        self.busyLabel.stringValue = @"Permission setup failed";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        self.hasAuth = NO;
        [self persistAuthGranted:NO];
        return NO;
    }
    if (![self refreshAuthFromScript]) {
        NSString *detail = [self shortErrorFromOutput:[self runScriptEx:@[@"auth-status"]][@"output"] ?: @""];
        [self showSetupError:detail.length ? detail : @"Password accepted, but permanent permission was not saved.\n\nClick Reset, then Connect again."];
        self.busyLabel.stringValue = @"Setup incomplete — see alert";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return NO;
    }
    self.busyLabel.stringValue = @"Permission saved — won't ask again";
    self.busyLabel.textColor = NSColor.systemGreenColor;
    return YES;
}

- (BOOL)ensureAuthBeforeConnect {
    if (![self vpnScriptReady]) {
        self.busyLabel.stringValue = @"App broken: vpn.sh missing — rebuild with ./build.sh";
        self.busyLabel.textColor = NSColor.systemRedColor;
        return NO;
    }
    if ([self refreshAuthFromScript]) return YES;
    return [self grantAdminOnceOnMainThread];
}

/// Reconnect must never pop the password dialog again.
- (BOOL)ensureAuthQuiet {
    if (![self vpnScriptReady]) return NO;
    return [self refreshAuthFromScript];
}

- (void)cancelTapped {
    if (!self.isBusy) return;
    self.cancelRequested = YES;
    [self.session userClearedIntent];
    self.autoReconnectPending = NO;
    self.busyLabel.stringValue = @"Cancelling…";
    self.actionButton.enabled = NO;
    self.actionButton.title = @"Cancelling…";
    [self styleActionButton:self.actionButton color:[NSColor colorWithCalibratedWhite:0.35 alpha:1]];
    NSTask *task = self.activeTask;
    if (task.running) [task terminate];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self runScriptEx:@[@"off"]];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self clearBusyUI];
            self.busyLabel.stringValue = @"Cancelled";
            self.busyLabel.textColor = NSColor.systemOrangeColor;
            [self refreshStatus];
            [self refreshPublicIP];
        });
    });
}

- (void)toggleTapped {
    // During connect/disconnect loading, the main button acts as Cancel.
    if (self.isBusy) {
        [self cancelTapped];
        return;
    }
    if (self.isOn) {
        [self.session userClearedIntent];
        self.autoReconnectPending = NO;
        [self runVPN:@"off" busyMessage:nil];
        return;
    }
    if (![self activeProfile]) {
        self.busyLabel.stringValue = @"Add a config first";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    [self syncActiveToVpnConf];
    if (![self ensureAuthBeforeConnect]) {
        self.busyLabel.stringValue = @"Permission cancelled";
        self.busyLabel.textColor = NSColor.systemOrangeColor;
        return;
    }
    [self.session userTappedConnect];
    self.autoReconnectPending = NO;
    [self runVPN:@"on" busyMessage:nil];
}

- (void)scheduleAutoReconnect {
    if (self.autoReconnectPending) return;
    if (![self.session shouldAutoReconnectWhileTunnelUp:NO isBusy:self.isBusy]) {
        if (self.session.userWantsConnect && self.session.didConnectSuccessfully &&
            self.session.reconnectAttempts >= self.session.maxReconnectAttempts) {
            [self.session userClearedIntent];
            self.busyLabel.stringValue = @"Couldn't stay connected — click Connect";
            self.busyLabel.textColor = NSColor.systemOrangeColor;
        }
        return;
    }
    [self.session noteReconnectScheduled];
    self.autoReconnectPending = YES;
    NSInteger attempt = self.session.reconnectAttempts;
    NSInteger maxA = self.session.maxReconnectAttempts;
    NSTimeInterval delay = MIN(0.35 * pow(1.55, (double)(attempt - 1)), 6.0);
    self.busyLabel.stringValue = [NSString stringWithFormat:@"Connection dropped — reconnecting… (%ld/%ld)", (long)attempt, (long)maxA];
    self.busyLabel.textColor = NSColor.systemOrangeColor;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.autoReconnectPending = NO;
        // Attempt was already counted; run it unless user cancelled / busy.
        if (!self.session.userWantsConnect || !self.session.didConnectSuccessfully || self.isBusy) return;
        [self syncActiveToVpnConf];
        if (![self ensureAuthQuiet]) {
            [self.session userClearedIntent];
            self.busyLabel.stringValue = @"Permission missing — click Connect once";
            self.busyLabel.textColor = NSColor.systemOrangeColor;
            return;
        }
        [self runVPN:@"on" busyMessage:[NSString stringWithFormat:@"Reconnecting… (%ld/%ld)", (long)attempt, (long)maxA]];
    });
}

- (void)clearBusyUI {
    [self.opTimeout invalidate]; self.opTimeout = nil;
    self.isBusy = NO;
    self.cancelRequested = NO;
    self.activeTask = nil;
    self.actionButton.enabled = YES;
    self.saveButton.enabled = YES;
    self.bypassButton.enabled = YES;
    [self updateProfileButtons];
    [self applyUIOn:self.isOn detail:nil];
}

- (void)setBusy:(BOOL)busy message:(NSString *)message {
    self.isBusy = busy;
    self.saveButton.enabled = !busy;
    self.bypassButton.enabled = !busy;
    self.profilesList.hidden = NO;
    [self updateProfileButtons];
    self.busyLabel.stringValue = message ?: @"";
    if (busy) {
        self.actionButton.enabled = YES;
        self.actionButton.title = @"Cancel";
        [self styleActionButton:self.actionButton color:NSColor.systemOrangeColor];
        [self.opTimeout invalidate];
        self.opTimeout = [NSTimer scheduledTimerWithTimeInterval:45.0 repeats:NO block:^(NSTimer *timer) {
            if (!self.isBusy) return;
            self.busyLabel.stringValue = @"Timed out — cancelling…";
            [self cancelTapped];
        }];
    }
}

- (void)applyUIOn:(BOOL)on detail:(NSString *)detail {
    self.isOn = on;
    if (on) {
        self.statusDot.layer.backgroundColor = NSColor.systemGreenColor.CGColor;
        self.statusWord = @"Connected"; self.statusLabel.textColor = NSColor.systemGreenColor;
        if (!self.isBusy) { self.actionButton.title = @"Disconnect"; [self styleActionButton:self.actionButton color:NSColor.systemRedColor]; }
    } else {
        self.statusDot.layer.backgroundColor = NSColor.systemRedColor.CGColor;
        self.statusWord = @"Disconnected"; self.statusLabel.textColor = [self secondaryTextColor:0.85];
        if (!self.isBusy) { self.actionButton.title = @"Connect"; [self styleActionButton:self.actionButton color:NSColor.systemGreenColor]; }
    }
    [self layoutCenteredStatus];
    [self updateProfileButtons];
    (void)detail;
}

- (void)refreshAuthAndStatus {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        [self syncActiveToVpnConf];
        NSDictionary *auth = [self runScriptEx:@[@"auth-status"]];
        NSDictionary *st = [self runScriptEx:@[@"status"]];
        NSString *out = st[@"output"] ?: @"";
        BOOL ok = [self parseAuthOK:auth[@"output"] ?: @""] || [self parseAuthOK:out];
        BOOL on = [self parseStateOn:out];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.hasAuth = ok;
            [self persistAuthGranted:ok];
            // Do NOT arm auto-reconnect from leftover tunnels — only UI state.
            [self applyUIOn:on detail:[self parseTarget:out]];
            [self reloadProfilesUI];
            [self reloadBypassIcons];
            if (on) [self syncBypassRouting];
        });
    });
}

- (void)refreshStatus {
    if (self.isBusy) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSDictionary *r = [self runScriptEx:@[@"status"]];
        NSString *out = r[@"output"] ?: @"";
        BOOL on = [self parseStateOn:out];
        NSString *detail = [self parseTarget:out];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.isBusy) return;
            if ([out containsString:@"AUTH="] || [out containsString:@"STATE=AUTH"]) {
                self.hasAuth = [self parseAuthOK:out];
                [self persistAuthGranted:self.hasAuth];
            }
            BOOL shouldRetry = [self.session shouldAutoReconnectWhileTunnelUp:on isBusy:NO];
            if (on && self.session.didConnectSuccessfully) {
                // Stable again after a drop — reset attempt counter only if we already owned the session.
                [self.session connectSucceeded];
            }
            [self applyUIOn:on detail:detail];
            if (on && self.bypassApps.count > 0) [self syncBypassRouting];
            if (shouldRetry) [self scheduleAutoReconnect];
        });
    });
}

- (void)runVPN:(NSString *)command busyMessage:(NSString *)busyMessage {
    BOOL connecting = [command isEqualToString:@"on"];
    self.cancelRequested = NO;
    NSString *msg = busyMessage.length ? busyMessage : (connecting ? @"Connecting…" : @"Disconnecting…");
    [self syncActiveToVpnConf];
    [self setBusy:YES message:msg];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSDictionary *result = [self runScriptEx:@[command]];
        if (self.cancelRequested) return;
        NSString *output = result[@"output"] ?: @""; NSInteger code = [result[@"code"] integerValue];
        BOOL needAuth = [output containsString:@"STATE=NEED_AUTH"] || code == 78;
        NSDictionary *st = [self runScriptEx:@[@"status"]];
        NSString *stOut = st[@"output"] ?: @"";
        BOOL on = [self parseStateOn:stOut];
        NSString *detail = [self parseTarget:stOut];
        BOOL failed = (connecting && !on) || (!connecting && on && code != 0);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancelRequested) return;
            [self clearBusyUI];
            [self applyUIOn:on detail:detail];
            [self refreshPublicIP];
            [self reloadProfilesUI];
            [self syncBypassRouting];
            if (needAuth) {
                self.hasAuth = NO;
                [self persistAuthGranted:NO];
                if (connecting) [self.session connectAttemptFailed];
                self.busyLabel.stringValue = @"Need one-time setup — click Connect";
                self.busyLabel.textColor = NSColor.systemOrangeColor;
            } else if (failed) {
                if (connecting) {
                    BOOL mayRetry = self.session.didConnectSuccessfully && self.session.userWantsConnect;
                    [self.session connectAttemptFailed];
                    if (mayRetry && [self.session shouldAutoReconnectWhileTunnelUp:NO isBusy:NO]) {
                        self.busyLabel.stringValue = @"Reconnect failed — retrying…";
                        self.busyLabel.textColor = NSColor.systemOrangeColor;
                        [self scheduleAutoReconnect];
                    } else {
                        NSString *why = [self shortErrorFromOutput:output];
                        self.busyLabel.stringValue = why.length ? why : @"Connection failed — check config";
                        self.busyLabel.textColor = NSColor.systemRedColor;
                    }
                } else {
                    self.busyLabel.stringValue = @"Disconnect incomplete";
                    self.busyLabel.textColor = NSColor.systemRedColor;
                }
            } else {
                if (connecting && on) [self.session connectSucceeded];
                if (!connecting && !on) [self.session userClearedIntent];
                self.busyLabel.stringValue = @"";
                self.busyLabel.textColor = [self secondaryTextColor:0.45];
            }
        });
    });
}

- (NSDictionary *)runScriptEx:(NSArray<NSString *> *)args {
    NSString *path = [self scriptURL].path;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return @{@"output": @"error: vpn.sh not found", @"code": @127};

    NSString *outFile = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"aso-vpn-out-%d.txt", getpid()]];
    NSString *errFile = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"aso-vpn-err-%d.txt", getpid()]];
    [[NSFileManager defaultManager] createFileAtPath:outFile contents:nil attributes:nil];
    [[NSFileManager defaultManager] createFileAtPath:errFile contents:nil attributes:nil];
    NSFileHandle *outHandle = [NSFileHandle fileHandleForWritingAtPath:outFile];
    NSFileHandle *errHandle = [NSFileHandle fileHandleForWritingAtPath:errFile];

    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/bash"];
    task.arguments = [@[path] arrayByAddingObjectsFromArray:args];
    task.currentDirectoryURL = [[self scriptURL] URLByDeletingLastPathComponent];
    NSMutableDictionary *env = [[[NSProcessInfo processInfo] environment] mutableCopy];
    env[@"ASO_VPN_CONFIG"] = [self configURL].path;
    env[@"TMPDIR"] = @"/tmp";
    env[@"PATH"] = [NSString stringWithFormat:@"/opt/homebrew/bin:/usr/local/bin:%@", env[@"PATH"] ?: @"/usr/bin:/bin"];
    task.environment = env;
    task.standardOutput = outHandle;
    task.standardError = errHandle;

    dispatch_async(dispatch_get_main_queue(), ^{ self.activeTask = task; });

    NSError *err = nil;
    if (![task launchAndReturnError:&err]) {
        [outHandle closeFile]; [errHandle closeFile];
        return @{@"output": err.localizedDescription ?: @"launch failed", @"code": @1};
    }
    [task waitUntilExit];
    [outHandle closeFile]; [errHandle closeFile];
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.activeTask == task) self.activeTask = nil; });

    NSString *stdoutStr = [NSString stringWithContentsOfFile:outFile encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSString *stderrStr = [NSString stringWithContentsOfFile:errFile encoding:NSUTF8StringEncoding error:nil] ?: @"";
    [[NSFileManager defaultManager] removeItemAtPath:outFile error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:errFile error:nil];
    NSString *combined = [stdoutStr stringByAppendingString:stderrStr];
    if (combined.length > 8000) combined = [combined substringFromIndex:combined.length - 8000];
    return @{@"output": combined, @"code": @(task.terminationStatus)};
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender == self.configWindow || sender == self.bypassWindow) { [sender orderOut:nil]; return NO; }
    return YES;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool { NSApplication *app = [NSApplication sharedApplication]; AppDelegate *d = [AppDelegate new]; app.delegate = d; [app run]; }
    return 0;
}
