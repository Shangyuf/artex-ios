#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <UserNotifications/UserNotifications.h>
#import <Photos/Photos.h>

@interface Bridge : NSObject <WKScriptMessageHandler, WKURLSchemeHandler>
@property (nonatomic, weak) WKWebView *web;
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTask;
- (void)boot;
@end

static Bridge *gBridge = nil;

@implementation Bridge

/* ===== posgex:// scheme ===== */
- (void)webView:(WKWebView *)webView startURLRequest:(NSURLRequest *)request withTask:(id)task {}

- (NSString *)handleScheme:(NSURL *)url body:(NSString *)body {
  NSString *path = url.path ?: @"";
  if ([path isEqualToString:@"/info"]) {
    return [NSString stringWithFormat:@"{\"docs\":\"%@\",\"ios\":\"%@\"}", [self docsPath], [[UIDevice currentDevice] systemVersion]];
  }
  if ([path isEqualToString:@"/fs/list"]) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"items":[self listFiles]} options:0 error:nil];
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  }
  if ([path isEqualToString:@"/fs/read"]) {
    NSString *name = [self query:url key:@"name"];
    NSString *t = [self readName:name] ?: @"";
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"text":t} options:0 error:nil];
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  }
  if ([path isEqualToString:@"/fs/writeb64"]) {
    NSString *name = [self query:url key:@"name"] ?: @"bin";
    NSData *d = [[NSData alloc] initWithBase64EncodedString:(body ?: @"") options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSString *p = [[self dirPath] stringByAppendingPathComponent:[self safeName:name]];
    BOOL ok = d ? [d writeToFile:p atomically:YES] : NO;
    return ok ? @"{\"ok\":true}" : @"{\"ok\":false}";
  }
  if ([path isEqualToString:@"/fs/write"]) {
    NSString *name = [self query:url key:@"name"] ?: @"a.txt";
    BOOL ok = [self writeName:name text:body ?: @""];
    return ok ? @"{\"ok\":true}" : @"{\"ok\":false}";
  }
  return @"{\"error\":\"unknown\"}";
}

- (NSString *)query:(NSURL *)url key:(NSString *)key {
  for (NSString *pair in [url.query componentsSeparatedByString:@"&"]) {
    NSArray *kv = [pair componentsSeparatedByString:@"="];
    if (kv.count == 2 && [kv[0] isEqualToString:key]) {
      return [kv[1] stringByRemovingPercentEncoding];
    }
  }
  return nil;
}

/* WKURLSchemeHandler 正式签名 */
- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
  NSURL *url = task.request.URL;
  NSString *body = [[NSString alloc] initWithData:task.request.HTTPBody encoding:NSUTF8StringEncoding];
  NSString *json = [self handleScheme:url body:body];
  NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
  NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200
      HTTPVersion:@"HTTP/1.1"
      headerFields:@{@"Content-Type":@"application/json", @"Access-Control-Allow-Origin":@"*"}];
  @try {
    [task didReceiveResponse:resp];
    [task didReceiveData:data];
    [task didFinish];
  } @catch (NSException *e) {}
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {}

/* 落盘日志，便于复查 */
- (void)blog:(NSString *)s {
  NSString *p = [[self docsPath] stringByAppendingPathComponent:@"bridge.log"];
  NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], s];
  NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:p];
  if (!h) { [[NSFileManager defaultManager] createFileAtPath:p contents:nil attributes:nil];
    h = [NSFileHandle fileHandleForWritingAtPath:p]; }
  [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
}


- (void)boot {
    gBridge = self;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(enterBG) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(enterFG) name:UIApplicationWillEnterForegroundNotification object:nil];
    [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:(UNAuthorizationOptionAlert|UNAuthorizationOptionSound) completionHandler:^(BOOL granted, NSError *err) {}];
    [self silentAudio];
}

- (void)enterBG {
    self.bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"posgex" expirationHandler:^{
        if (self.bgTask != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:self.bgTask];
            self.bgTask = UIBackgroundTaskInvalid;
        }
    }];
}

- (void)enterFG {
    if (self.bgTask != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:self.bgTask];
        self.bgTask = UIBackgroundTaskInvalid;
    }
}

/* 静音循环：拿长时间后台存活 */
- (void)silentAudio {
    NSError *err = nil;
    AVAudioSession *s = AVAudioSession.sharedInstance;
    [s setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:&err];
    [s setActive:YES error:&err];

    uint32_t sr = 8000;
    uint32_t dataSize = sr * 2;
    NSMutableData *wav = [NSMutableData data];
    [wav appendData:[@"RIFF" dataUsingEncoding:NSASCIIStringEncoding]];
    uint32_t chunk = 36 + dataSize; [wav appendBytes:&chunk length:4];
    [wav appendData:[@"WAVEfmt " dataUsingEncoding:NSASCIIStringEncoding]];
    uint32_t sub1 = 16; [wav appendBytes:&sub1 length:4];
    uint16_t pcm = 1; [wav appendBytes:&pcm length:2];
    uint16_t ch = 1; [wav appendBytes:&ch length:2];
    [wav appendBytes:&sr length:4];
    uint32_t byteRate = sr * 2; [wav appendBytes:&byteRate length:4];
    uint16_t align = 2; [wav appendBytes:&align length:2];
    uint16_t bits = 16; [wav appendBytes:&bits length:2];
    [wav appendData:[@"data" dataUsingEncoding:NSASCIIStringEncoding]];
    [wav appendBytes:&dataSize length:4];
    [wav appendData:[NSMutableData dataWithLength:dataSize]];

    self.player = [[AVAudioPlayer alloc] initWithData:wav error:&err];
    self.player.numberOfLoops = -1;
    self.player.volume = 0.0;
    [self.player play];
}

/* JS 调用入口 */
- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = message.body;
    if (![body isKindOfClass:[NSDictionary class]]) return;
    NSString *action = body[@"action"];
    NSString *ident = body[@"id"] ?: @"";
    [self blog:[NSString stringWithFormat:@"msg %@", action ?: @"-"]];

    if ([action isEqualToString:@"fetch"]) { [self doFetch:body ident:ident]; return; }
    if ([action isEqualToString:@"files.list"]) { [self reply:ident ok:YES payload:@{@"items":[self listFiles]}]; return; }
    if ([action isEqualToString:@"files.write"]) {
        BOOL ok = [self writeName:body[@"name"] text:body[@"text"]];
        [self reply:ident ok:ok payload:@{}]; return;
    }
    if ([action isEqualToString:@"files.read"]) {
        NSString *t = [self readName:body[@"name"]] ?: @"";
        [self reply:ident ok:YES payload:@{@"text":t}]; return;
    }
    if ([action isEqualToString:@"files.delete"]) {
        [self reply:ident ok:[self deleteName:body[@"name"]] payload:@{}]; return;
    }
    if ([action isEqualToString:@"notify"]) {
        [self notifyTitle:body[@"title"] text:body[@"text"]];
        [self reply:ident ok:YES payload:@{}]; return;
    }
    if ([action isEqualToString:@"perm.status"]) {
        [self permStatus:ident]; return;
    }
    if ([action isEqualToString:@"perm.open"]) {
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
        [self reply:ident ok:YES payload:@{}]; return;
    }
    if ([action isEqualToString:@"info"]) {
        [self reply:ident ok:YES payload:@{@"docs":[self docsPath], @"ios":[[UIDevice currentDevice] systemVersion]}]; return;
    }
    [self reply:ident ok:NO payload:@{@"error":@"unknown action"}];
}

- (void)permStatus:(NSString *)ident {
    PHAuthorizationStatus ph = [PHPhotoLibrary authorizationStatus];
    NSString *photo = ph == PHAuthorizationStatusAuthorized ? @"全部" :
                      ph == PHAuthorizationStatusLimited ? @"受限" :
                      ph == PHAuthorizationStatusDenied ? @"拒绝" : @"未询问";
    [UNUserNotificationCenter.currentNotificationCenter getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s){
        NSString *notify = s.authorizationStatus == UNAuthorizationStatusAuthorized ? @"已允许" :
                           s.authorizationStatus == UNAuthorizationStatusDenied ? @"拒绝" : @"未询问";
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reply:ident ok:YES payload:@{@"photo":photo, @"notify":notify,
                @"file": @"开启（Files 可见）", @"bg": @"音频保活已声明"}];
        });
    }];
}

- (void)doFetch:(NSDictionary *)body ident:(NSString *)ident {
    NSString *urlStr = body[@"url"];
    if (!urlStr) { [self reply:ident ok:NO payload:@{@"error":@"bad url"}]; return; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPMethod = body[@"method"] ?: @"GET";
    req.timeoutInterval = 120;
    NSDictionary *headers = body[@"headers"];
    if ([headers isKindOfClass:[NSDictionary class]]) {
        for (NSString *k in headers) [req setValue:headers[k] forHTTPHeaderField:k];
    }
    NSString *b = body[@"body"];
    if ([b isKindOfClass:[NSString class]] && b.length) req.HTTPBody = [b dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *t = [NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err) { [self reply:ident ok:NO payload:@{@"error":err.localizedDescription}]; return; }
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        [self reply:ident ok:YES payload:@{@"status":@(code), @"text":text}];
    }];
    [t resume];
}

- (void)reply:(NSString *)ident ok:(BOOL)ok payload:(NSDictionary *)payload {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:payload ?: @{}];
    d[@"id"] = ident ?: @"";
    d[@"ok"] = @(ok);
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    NSString *s = [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding];
    NSString *js = [NSString stringWithFormat:@"window.__native && window.__native(%@);", s];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.web evaluateJavaScript:js completionHandler:nil]; });
}

- (void)notifyTitle:(NSString *)title text:(NSString *)text {
    UNMutableNotificationContent *c = [UNMutableNotificationContent new];
    c.title = title ?: @"POSGEX";
    c.body = text ?: @"";
    c.sound = [UNNotificationSound defaultSound];
    UNNotificationRequest *r = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:c trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
}

#pragma mark - 文件

- (void)ensureWorkspace {
    [[NSFileManager defaultManager] createDirectoryAtPath:[self dirPath] withIntermediateDirectories:YES attributes:nil error:nil];
}
- (NSString *)docsPath {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}
- (NSString *)dirPath {
    NSString *p = [[self docsPath] stringByAppendingPathComponent:@"posgex"];
    [[NSFileManager defaultManager] createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
    return p;
}
- (NSString *)safeName:(NSString *)n {
    return [(n ?: @"untitled") stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
}
- (NSArray *)listFiles {
    NSString *dir = [self dirPath];
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *name in items) {
        NSString *full = [dir stringByAppendingPathComponent:name];
        NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:full error:nil];
        [out addObject:@{@"name":name, @"size":attr[NSFileSize] ?: @0, @"path":full}];
    }
    return out;
}
- (BOOL)writeName:(NSString *)name text:(NSString *)text {
    NSString *p = [[self dirPath] stringByAppendingPathComponent:[self safeName:name]];
    return [(text ?: @"") writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
- (NSString *)readName:(NSString *)name {
    NSString *p = [[self dirPath] stringByAppendingPathComponent:[self safeName:name]];
    return [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
}
- (BOOL)deleteName:(NSString *)name {
    NSString *p = [[self dirPath] stringByAppendingPathComponent:[self safeName:name]];
    return [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
}

@end

#pragma mark - App

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) Bridge *bridge;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.allowsInlineMediaPlayback = YES;
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;

    self.bridge = [Bridge new];
    [cfg setURLSchemeHandler:self.bridge forURLScheme:@"posgex"];
    [cfg.userContentController addScriptMessageHandler:self.bridge name:@"native"];

    self.web = [[WKWebView alloc] initWithFrame:self.window.bounds configuration:cfg];
    self.web.opaque = NO;
    self.web.backgroundColor = [UIColor blackColor];
    self.web.scrollView.bounces = NO;
    self.web.scrollView.alwaysBounceVertical = NO;
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.web.scrollView.contentInset = UIEdgeInsetsZero;
    self.web.scrollView.scrollIndicatorInsets = UIEdgeInsetsZero;
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.bridge.web = self.web;

    NSString *path = [[NSBundle mainBundle] pathForResource:@"index" ofType:@"html"];
    NSURL *url = [NSURL fileURLWithPath:path];
    [self.web loadFileURL:url allowingReadAccessToURL:[url URLByDeletingLastPathComponent]];

    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor blackColor];
    vc.edgesForExtendedLayout = UIRectEdgeAll;
    vc.extendedLayoutIncludesOpaqueBars = YES;
    [vc.view addSubview:self.web];
    self.web.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *kb = vc.view.keyboardLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.web.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
        [self.web.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
        [self.web.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
        [self.web.bottomAnchor constraintEqualToAnchor:kb.topAnchor],
    ]];
    self.window.rootViewController = vc;
    [self.window makeKeyAndVisible];

    [self.bridge ensureWorkspace];
    [[NSString stringWithFormat:@"POSGEX 工作区就绪 %@", [NSDate date]] writeToFile:[[self.bridge docsPath] stringByAppendingPathComponent:@"posgex/hello.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [self.bridge boot];
    return YES;
}

- (void)keyboardWillChange:(NSNotification *)n {
    CGRect end = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    double dur = [n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    NSInteger curve = [n.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    CGFloat kb = MAX(0, self.window.bounds.size.height - end.origin.y);
    CGRect f = self.window.bounds;
    f.size.height = MAX(0, self.window.bounds.size.height - kb);
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [UIView animateWithDuration:dur delay:0 options:(curve << 16) | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.web.frame = f;
    } completion:nil];
}

- (void)keyboardWillHide:(NSNotification *)n {
    double dur = [n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    NSInteger curve = [n.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:dur delay:0 options:(curve << 16) | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.web.frame = self.window.bounds;
    } completion:nil];
}

@end


int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
