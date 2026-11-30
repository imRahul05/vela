// VelaNowPlaying: loaded into Apple's /usr/bin/perl (a platform binary) so MediaRemote answers.
// Entry point is the exported vela_np_run(), invoked by perl AFTER dl_load_file returns (a constructor would run
// under dyld's loader lock, which makes MediaRemote's second request hang).
// VELA_NP_MODE=stream  -> prints one compact JSON line per now-playing change.
// VELA_NP_MODE=command -> sends one transport command (VELA_NP_CMD, VELA_NP_SEEK) and exits.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <unistd.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetBoolFn)(dispatch_queue_t, void (^)(BOOL));
typedef void (*GetIntFn)(dispatch_queue_t, void (^)(int));
typedef void (*RegisterFn)(dispatch_queue_t);
typedef BOOL (*SendCmdFn)(int, id);
typedef void (*SetElapsedFn)(double);
// Per-player (multi-app) MediaRemote API. Signatures recovered by disassembling MediaRemote on macOS 27:
//   GetNowPlayingClients(queue, ^(NSArray<MRClient *> *))
//   GetNowPlayingInfoForPlayer(MRPlayerPath *, BOOL, queue, ^(NSDictionary *))
//   GetPlaybackStateForPlayer(MRPlayerPath *, queue, ^(uint32_t state))   // 1 playing, 2 paused, 3 stopped
// Commands are NOT routed per player: MediaRemote (macOS 27) delivers MRMediaRemoteSendCommandToPlayer/Client/App to
// the system's active player whatever path/client is passed (verified: "pause Chrome" paused the active QuickTime).
// So a targeted command is only sent when the target IS the active player; otherwise it is refused (rc 4), never
// misdelivered to another app.
typedef void (*GetClientsFn)(dispatch_queue_t, void (^)(CFArrayRef));
typedef id (*GetOriginFn)(void);
typedef void (*PlayerInfoFn)(id, BOOL, dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*PlayerStateFn)(id, dispatch_queue_t, void (^)(unsigned int));

static GetInfoFn gGetInfo;
static GetBoolFn gGetPlaying;
static GetIntFn gGetPID;
static RegisterFn gRegister;
static SendCmdFn gSend;
static SetElapsedFn gSetElapsed;
static GetClientsFn gGetClients;
static GetOriginFn gGetOrigin;
static PlayerInfoFn gPlayerInfo;
static PlayerStateFn gPlayerState;
static BOOL gMultiPlayer;  // false when the per-player symbols are missing: helper degrades to single-player


static NSData *gLastArtwork;
static uint64_t gGeneration;

static void emit(NSDictionary *obj) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
  if (!data) return;
  fwrite(data.bytes, 1, data.length, stdout);
  fputc('\n', stdout);
  fflush(stdout);
}

static void failUnavailable(void) {
  puts("{\"error\":\"unavailable\"}");
  fflush(stdout);
  exit(1);
}

static NSNumber *finite(id v) {
  if (![v isKindOfClass:[NSNumber class]]) return nil;
  double d = [v doubleValue];
  return (isnan(d) || isinf(d)) ? nil : v;
}

// Build the JSON object for one now-playing snapshot (artwork always included when present).
static NSDictionary *buildObject(NSDictionary *info, BOOL playing, int pid) {
  NSString *title = [info[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]]
      ? info[@"kMRMediaRemoteNowPlayingInfoTitle"] : nil;
  if (info.count == 0 || title.length == 0) return @{@"empty": @YES};
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  o[@"title"] = title;
  for (NSArray *p in @[@[@"artist", @"kMRMediaRemoteNowPlayingInfoArtist"],
                       @[@"album", @"kMRMediaRemoteNowPlayingInfoAlbum"]]) {
    id v = info[p[1]];
    if ([v isKindOfClass:[NSString class]]) o[p[0]] = v;
  }
  NSNumber *n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoDuration"]))) o[@"duration"] = n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]))) o[@"elapsed"] = n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]))) o[@"rate"] = n;
  id ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
  o[@"timestamp"] = @([ts isKindOfClass:[NSDate class]] ? [(NSDate *)ts timeIntervalSince1970]
                                                         : [NSDate date].timeIntervalSince1970);
  o[@"playing"] = @(playing);
  o[@"pid"] = @(pid);
  id art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
  if ([art isKindOfClass:[NSData class]] && [(NSData *)art length] > 0) {
    o[@"artwork"] = [(NSData *)art base64EncodedStringWithOptions:0];
    id mime = info[@"kMRMediaRemoteNowPlayingInfoArtworkMIMEType"];
    if ([mime isKindOfClass:[NSString class]]) o[@"artworkMime"] = mime;
  }
  return o;
}

static BOOL gFetching, gDirty;

static id makePlayerPathWithPlayer(id client, id player) {
  Class cls = objc_getClass("MRPlayerPath");
  SEL sel = sel_registerName("initWithOrigin:client:player:");
  if (!cls || !gGetOrigin || ![cls instancesRespondToSelector:sel]) return nil;
  id origin = gGetOrigin();
  if (!origin) return nil;
  return ((id (*)(id, SEL, id, id, id))objc_msgSend)([cls alloc], sel, origin, client, player);
}

static id makePlayerPath(id client) { return makePlayerPathWithPlayer(client, nil); }

static NSString *stringProp(id obj, NSString *key) {
  if (![obj respondsToSelector:NSSelectorFromString(key)]) return nil;
  id v = [obj valueForKey:key];
  return [v isKindOfClass:[NSString class]] ? v : nil;
}

// One compact entry per app. No artwork (keeps the stream line small).
static NSDictionary *buildPlayer(id client, NSDictionary *info, unsigned int state, int currentPID) {
  NSString *title = [info[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]]
      ? info[@"kMRMediaRemoteNowPlayingInfoTitle"] : nil;
  NSString *bundle = stringProp(client, @"bundleIdentifier");
  if (title.length == 0 || bundle.length == 0) return nil;
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  o[@"bundle"] = bundle;
  NSString *name = stringProp(client, @"displayName");
  if (name.length) o[@"name"] = name;
  int pid = 0;
  if ([client respondsToSelector:@selector(processIdentifier)]) pid = ((int (*)(id, SEL))objc_msgSend)(client, @selector(processIdentifier));
  o[@"pid"] = @(pid);
  o[@"title"] = title;
  id artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
  if ([artist isKindOfClass:[NSString class]]) o[@"artist"] = artist;
  NSNumber *n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoDuration"]))) o[@"duration"] = n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]))) o[@"elapsed"] = n;
  if ((n = finite(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]))) o[@"rate"] = n;
  id ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
  o[@"timestamp"] = @([ts isKindOfClass:[NSDate class]] ? [(NSDate *)ts timeIntervalSince1970]
                                                         : [NSDate date].timeIntervalSince1970);
  o[@"playing"] = [NSNumber numberWithBool:state == 1];
  o[@"current"] = [NSNumber numberWithBool:currentPID > 0 && pid == currentPID];
  return o;
}

static void fetchAndEmit(void) {
  if (gFetching) { gDirty = YES; return; }
  gFetching = YES;
  gDirty = NO;
  __block NSDictionary *info = nil;
  __block BOOL playing = NO;
  __block int pid = 0;
  __block NSArray *clients = @[];
  dispatch_queue_t q = dispatch_get_main_queue();
  dispatch_group_t g = dispatch_group_create();
  dispatch_group_enter(g);
  gGetInfo(q, ^(NSDictionary *d) { info = d; dispatch_group_leave(g); });
  dispatch_group_enter(g);
  gGetPlaying(q, ^(BOOL p) { playing = p; dispatch_group_leave(g); });
  dispatch_group_enter(g);
  gGetPID(q, ^(int p) { pid = p; dispatch_group_leave(g); });
  if (gMultiPlayer) {
    dispatch_group_enter(g);
    gGetClients(q, ^(CFArrayRef arr) { clients = arr ? [(__bridge NSArray *)arr copy] : @[]; dispatch_group_leave(g); });
  }
  dispatch_group_notify(g, q, ^{
    // Phase 2: per-client info + state. Slots keep the client order stable; a watchdog guarantees we never stall.
    NSMutableArray *slots = [NSMutableArray array];
    for (NSUInteger i = 0; i < clients.count; i++) [slots addObject:[NSNull null]];
    dispatch_group_t g2 = dispatch_group_create();
    for (NSUInteger i = 0; i < clients.count; i++) {
      id client = clients[i];
      id pp = makePlayerPath(client);
      if (!pp) continue;
      __block NSDictionary *pinfo = nil;
      __block unsigned int pstate = 0;
      dispatch_group_t gc = dispatch_group_create();
      dispatch_group_enter(gc);
      dispatch_group_enter(g2);
      gPlayerInfo(pp, YES, q, ^(CFDictionaryRef d) { pinfo = d ? [(__bridge NSDictionary *)d copy] : nil; dispatch_group_leave(gc); });
      dispatch_group_enter(gc);
      gPlayerState(pp, q, ^(unsigned int st) { pstate = st; dispatch_group_leave(gc); });
      dispatch_group_notify(gc, q, ^{
        NSDictionary *p = buildPlayer(client, pinfo, pstate, pid);
        if (p) slots[i] = p;
        dispatch_group_leave(g2);
      });
    }
    __block BOOL finished = NO;
    void (^finish)(void) = ^{
      if (finished) return;
      finished = YES;
      gFetching = NO;
      NSMutableDictionary *o = [buildObject(info, playing, pid) mutableCopy];
      NSString *art = o[@"artwork"];
      if (art) {
        NSData *raw = [[NSData alloc] initWithBase64EncodedString:art options:0];
        if (raw && [raw isEqualToData:gLastArtwork]) { [o removeObjectForKey:@"artwork"]; [o removeObjectForKey:@"artworkMime"]; }
        else if (raw) gLastArtwork = raw;
      } else if (o[@"empty"]) {
        gLastArtwork = nil;
      }
      NSMutableArray *players = [NSMutableArray array];
      for (id s in slots) if ([s isKindOfClass:[NSDictionary class]]) [players addObject:s];
      o[@"players"] = players;
      emit(o);
      if (gDirty) fetchAndEmit();
    };
    dispatch_group_notify(g2, q, finish);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), q, finish);
  });
}

static void scheduleEmit(void) {
  uint64_t gen = ++gGeneration;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (gen == gGeneration) fetchAndEmit();
  });
}

static BOOL loadSymbols(void) {
  void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
  if (!h) return NO;
  gGetInfo = (GetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
  gGetPlaying = (GetBoolFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
  gGetPID = (GetIntFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
  gRegister = (RegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
  gSend = (SendCmdFn)dlsym(h, "MRMediaRemoteSendCommand");
  gSetElapsed = (SetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
  gGetClients = (GetClientsFn)dlsym(h, "MRMediaRemoteGetNowPlayingClients");
  gGetOrigin = (GetOriginFn)dlsym(h, "MRMediaRemoteGetLocalOrigin");
  gPlayerInfo = (PlayerInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfoForPlayer");
  gPlayerState = (PlayerStateFn)dlsym(h, "MRMediaRemoteGetPlaybackStateForPlayer");
  gMultiPlayer = gGetClients && gGetOrigin && gPlayerInfo && gPlayerState && objc_getClass("MRPlayerPath");
  return gGetInfo && gGetPlaying && gGetPID && gRegister && gSend && gSetElapsed;
}

static void runStream(void) {
  gRegister(dispatch_get_main_queue());
  for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
    [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { dispatch_async(dispatch_get_main_queue(), ^{ scheduleEmit(); }); }];
  }
  // Parent death / closed pipe -> exit, so no orphaned perl.
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    char buf[256];
    while (read(STDIN_FILENO, buf, sizeof buf) > 0) {}
    _exit(0);
  });
  dispatch_async(dispatch_get_main_queue(), ^{ fetchAndEmit(); });
}

static void scheduleExit(void) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ exit(0); });
}

static void runCommand(void) {
  const char *c = getenv("VELA_NP_CMD");
  NSString *cmd = c ? @(c) : @"";
  const char *t = getenv("VELA_NP_TARGET");
  NSString *target = (t && t[0]) ? @(t) : nil;
  BOOL isSeek = [cmd isEqualToString:@"seek"];
  NSDictionary *map = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"previous": @5};
  NSNumber *code = isSeek ? @0 : map[cmd];
  if (!code) { puts("{\"error\":\"bad_command\"}"); fflush(stdout); exit(2); }
  double seekTo = 0;
  if (isSeek) { const char *s = getenv("VELA_NP_SEEK"); seekTo = s ? atof(s) : 0; }

  if (!target || !gMultiPlayer) {  // system "current" player, exactly as before
    if (isSeek) gSetElapsed(seekTo); else gSend(code.intValue, nil);
    scheduleExit();
    return;
  }
  dispatch_queue_t q = dispatch_get_main_queue();
  gGetClients(q, ^(CFArrayRef arr) {
    id found = nil;
    for (id client in (__bridge NSArray *)arr) {
      if ([stringProp(client, @"bundleIdentifier") isEqualToString:target]) { found = client; break; }
    }
    if (!found) { puts("{\"error\":\"target_not_found\"}"); fflush(stdout); exit(3); }
    int targetPID = [found respondsToSelector:@selector(processIdentifier)]
        ? ((int (*)(id, SEL))objc_msgSend)(found, @selector(processIdentifier)) : 0;
    gGetPID(q, ^(int activePID) {
      if (targetPID <= 0 || targetPID != activePID) {
        puts("{\"error\":\"target_not_active\"}"); fflush(stdout); exit(4);
      }
      if (isSeek) gSetElapsed(seekTo); else gSend(code.intValue, nil);
      scheduleExit();
    });
  });
}

// perl calls this as an XS sub (pTHX, CV*) after dl_load_file has returned.
__attribute__((visibility("default"))) void vela_np_run(void *a, void *b) {
  (void)a; (void)b;
  @autoreleasepool {
    const char *m = getenv("VELA_NP_MODE");
    if (!m) return;
    if (!loadSymbols()) failUnavailable();
    if (strcmp(m, "stream") == 0) runStream();
    else if (strcmp(m, "command") == 0) runCommand();
    else return;
    CFRunLoopRun();
  }
}
