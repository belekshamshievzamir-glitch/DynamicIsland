// Мост к приватному MediaRemote.framework.
//
// С macOS 15.4 MediaRemote отдаёт «Сейчас играет» только процессам Apple.
// Поэтому библиотека загружается в системный /usr/bin/perl (подписан Apple)
// и общается с приложением через stdin/stdout:
//   stdout — по одной JSON-строке на каждое изменение;
//   stdin  — команды: "toggle", "play", "pause", "next", "prev", "seek <секунды>".

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <unistd.h>

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void (*MRSetElapsedFn)(double);

static MRGetInfoFn MRGetInfo;
static MRGetIsPlayingFn MRGetIsPlaying;
static MRGetPIDFn MRGetPID;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;

static NSUInteger lastArtworkHash = 0;
static BOOL refreshScheduled = NO;

static void emit(NSDictionary *payload) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!json) return;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    const char *bytes = line.bytes;
    size_t left = line.length;
    while (left > 0) {
        ssize_t n = write(STDOUT_FILENO, bytes, left);
        if (n <= 0) exit(0); // приложение закрылось
        bytes += n;
        left -= (size_t)n;
    }
}

static void refresh(void) {
    MRGetInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        MRGetIsPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
            MRGetPID(dispatch_get_main_queue(), ^(int pid) {
                NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
                if (info.count == 0 || title.length == 0) {
                    lastArtworkHash = 0;
                    emit(@{ @"empty": @YES });
                    return;
                }

                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"title"] = title;
                out[@"artist"] = info[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
                out[@"album"] = info[@"kMRMediaRemoteNowPlayingInfoAlbum"] ?: @"";
                out[@"playing"] = @(playing);

                double duration = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue];
                double elapsed = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
                double rate = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
                NSDate *stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                if (playing && rate > 0 && [stamp isKindOfClass:[NSDate class]]) {
                    elapsed += -[stamp timeIntervalSinceNow] * rate;
                }
                out[@"duration"] = @(duration);
                out[@"elapsed"] = @(elapsed);

                // Браузеры играют звук из служебных процессов (WebKit.GPU, Chrome Helper) —
                // находим приложение, которое за них отвечает.
                static pid_t (*responsibleFor)(pid_t);
                if (!responsibleFor) responsibleFor = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
                pid_t owner = (pid > 0 && responsibleFor) ? responsibleFor(pid) : pid;
                if (owner <= 0) owner = pid;
                NSRunningApplication *app = owner > 0
                    ? [NSRunningApplication runningApplicationWithProcessIdentifier:owner] : nil;
                if (app.bundleIdentifier == nil && pid > 0)
                    app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
                out[@"bundleID"] = app.bundleIdentifier ?: @"";
                out[@"appName"] = app.localizedName ?: @"";

                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSUInteger hash = [art isKindOfClass:[NSData class]] ? art.hash ^ art.length : 0;
                out[@"artworkID"] = @(hash);
                if (hash != 0 && hash != lastArtworkHash) {
                    out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                }
                lastArtworkHash = hash;

                emit(out);
            });
        });
    });
}

// Склеивает пачку уведомлений в одно обновление.
static void scheduleRefresh(void) {
    if (refreshScheduled) return;
    refreshScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        refreshScheduled = NO;
        refresh();
    });
}

static void handleCommand(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *cmd = parts.firstObject;
    // Коды MRMediaRemoteCommand
    if ([cmd isEqualToString:@"play"]) MRSendCommand(0, nil);
    else if ([cmd isEqualToString:@"pause"]) MRSendCommand(1, nil);
    else if ([cmd isEqualToString:@"toggle"]) MRSendCommand(2, nil);
    else if ([cmd isEqualToString:@"next"]) MRSendCommand(4, nil);
    else if ([cmd isEqualToString:@"prev"]) MRSendCommand(5, nil);
    else if ([cmd isEqualToString:@"seek"] && parts.count > 1 && MRSetElapsed) MRSetElapsed(parts[1].doubleValue);
    scheduleRefresh();
}

static void listenStdin(void) {
    static NSMutableString *buffer;
    buffer = [NSMutableString string];
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        char chunk[512];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof chunk);
        if (n <= 0) exit(0); // приложение закрылось — выходим вместе с ним
        [buffer appendString:[[NSString alloc] initWithBytes:chunk length:(NSUInteger)n encoding:NSUTF8StringEncoding] ?: @""];
        NSRange r;
        while ((r = [buffer rangeOfString:@"\n"]).location != NSNotFound) {
            NSString *line = [buffer substringToIndex:r.location];
            [buffer deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
            line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (line.length) handleCommand(line);
        }
    });
    dispatch_resume(src);
    static dispatch_source_t keep;
    keep = src;
}

// Точка входа: вызывается из perl как XSUB и никогда не возвращается.
__attribute__((visibility("default")))
void bridge_stream(void *interp, void *cv) {
    (void)interp; (void)cv;
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { emit(@{ @"error": @"MediaRemote not found" }); exit(1); }

    MRGetInfo = (MRGetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    MRGetIsPlaying = (MRGetIsPlayingFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    MRGetPID = (MRGetPIDFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
    MRSendCommand = (MRSendCommandFn)dlsym(mr, "MRMediaRemoteSendCommand");
    MRSetElapsed = (MRSetElapsedFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
    MRRegisterFn reg = (MRRegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!MRGetInfo || !MRGetIsPlaying || !MRGetPID || !MRSendCommand || !reg) {
        emit(@{ @"error": @"MediaRemote symbols missing" });
        exit(1);
    }

    reg(dispatch_get_main_queue());
    for (NSString *name in @[
        @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
    ]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) { scheduleRefresh(); }];
    }

    // Подстраховка: не все плееры шлют уведомления о перемотке.
    [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *t) { refresh(); }];

    listenStdin();
    refresh();
    CFRunLoopRun();
    exit(0);
}
