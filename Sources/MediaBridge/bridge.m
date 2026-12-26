// Reads "Now Playing" and controls the current player.
//
// Since macOS 15.4 only processes signed by Apple may read this, so KeepUp loads the library into
// /usr/bin/perl. The approach comes from https://github.com/ungive/mediaremote-adapter.
//
// stdout: one JSON object per change. stdin: `play`, `next`, `previous`, `seek <seconds>`.
// The process quits when stdin closes, that is, together with KeepUp.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

static void (*getInfo)(dispatch_queue_t, void (^)(NSDictionary *));
static void (*getPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*getClient)(dispatch_queue_t, void (^)(id));
static Boolean (*sendCommand)(int, NSDictionary *);
static void (*setElapsed)(double);
static dispatch_queue_t queue;
static NSData *sentArtwork;
static NSData *sentLine;

static id text(NSDictionary *info, NSString *key) {
    id value = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
    return value ?: NSNull.null;
}

static NSString *clientString(id client, NSString *key) {
    @try {
        id value = [client valueForKey:key];
        return [value isKindOfClass:NSString.class] && [value length] > 0 ? value : nil;
    } @catch (NSException *error) {
        return nil;
    }
}

static void print(NSDictionary *info, BOOL playing, id client) {
    NSMutableDictionary *line = [NSMutableDictionary dictionary];
    if ([text(info, @"Title") isKindOfClass:NSString.class]) {
        line[@"title"] = text(info, @"Title");
        line[@"artist"] = text(info, @"Artist");
        line[@"album"] = text(info, @"Album");
        line[@"duration"] = text(info, @"Duration");
        line[@"elapsed"] = text(info, @"ElapsedTime");
        line[@"rate"] = text(info, @"PlaybackRate");
        id time = text(info, @"Timestamp");
        if ([time isKindOfClass:NSDate.class]) line[@"time"] = @([time timeIntervalSince1970]);
        line[@"playing"] = @(playing);
        // Browsers play from a helper process; its parent is the app the user knows.
        NSString *app = clientString(client, @"parentApplicationBundleIdentifier")
            ?: clientString(client, @"bundleIdentifier");
        if (app) line[@"app"] = app;
    }
    for (NSString *key in line.allKeys) {
        id value = line[key];
        BOOL odd = [value isKindOfClass:NSNumber.class] && !isfinite([value doubleValue]);
        if (value == NSNull.null || odd) [line removeObjectForKey:key];
    }
    id artwork = text(info, @"ArtworkData");
    if (![artwork isKindOfClass:NSData.class] || line.count == 0) artwork = nil;
    BOOL newArtwork = artwork != sentArtwork && ![artwork isEqual:sentArtwork];
    if (newArtwork) line[@"artwork"] = [artwork base64EncodedStringWithOptions:0] ?: @"";
    NSData *data = [NSJSONSerialization dataWithJSONObject:line options:NSJSONWritingSortedKeys error:nil];
    if (!data || [data isEqual:sentLine]) return;
    sentArtwork = artwork;
    sentLine = data;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void refresh(void) {
    getInfo(queue, ^(NSDictionary *info) {
        getPlaying(queue, ^(Boolean playing) {
            getClient(queue, ^(id client) { print(info, playing, client); });
        });
    });
}

static void obey(NSString *line) {
    if ([line isEqual:@"play"]) sendCommand(2, nil);
    if ([line isEqual:@"next"]) sendCommand(4, nil);
    if ([line isEqual:@"previous"]) sendCommand(5, nil);
    if ([line hasPrefix:@"seek "]) setElapsed([line substringFromIndex:5].doubleValue);
}

__attribute__((visibility("default"))) void keepup_media(void) {
    void *remote = dlopen(
        "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!remote) exit(1);
    void (*observe)(dispatch_queue_t) = dlsym(remote, "MRMediaRemoteRegisterForNowPlayingNotifications");
    getInfo = dlsym(remote, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(remote, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = dlsym(remote, "MRMediaRemoteGetNowPlayingClient");
    sendCommand = dlsym(remote, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(remote, "MRMediaRemoteSetElapsedTime");
    if (!observe || !getInfo || !getPlaying || !getClient || !sendCommand || !setElapsed) exit(1);

    queue = dispatch_queue_create("keepup.media", DISPATCH_QUEUE_SERIAL);
    observe(queue);
    for (NSString *name in @[
             @"InfoDidChange", @"ApplicationIsPlayingDidChange", @"ApplicationDidChange"
         ]) {
        [NSNotificationCenter.defaultCenter
            addObserverForName:[NSString stringWithFormat:@"kMRMediaRemoteNowPlaying%@Notification", name]
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) { dispatch_async(queue, ^{ refresh(); }); }];
    }
    dispatch_async(queue, ^{ refresh(); });

    [NSThread detachNewThreadWithBlock:^{
        char buffer[128];
        while (fgets(buffer, sizeof buffer, stdin)) {
            NSString *line = [@(buffer) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
            dispatch_async(queue, ^{ obey(line); });
        }
        exit(0);
    }];
    CFRunLoopRun();
    // Without sources the main run loop returns at once; the work happens on the queue.
    while (true) pause();
}
