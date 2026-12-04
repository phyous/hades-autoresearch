// hadesbot.dylib — injected into Hades (x86_64, Rosetta) via DYLD_INSERT_LIBRARIES.
//
// Provides the Lua bot with:
//   * a virtual SDL game controller (the bot "holds a gamepad": sticks + buttons),
//   * a fast log channel and wall clock,
//   * in-process capture of the game's own rendered Metal frames -> ffmpeg (no screen recording).
// Bootstrap: Lua calls loadfile("/hadesbot/init"); our fopen interpose registers C functions
// into the game's Lua state (sgg::ScriptManager::LUA_INTERFACE).
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <signal.h>

typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State *);
static void (*p_pushcclosure)(lua_State *, lua_CFunction, int);
static void (*p_setglobal)(lua_State *, const char *);
static double (*p_tonumberx)(lua_State *, int, int *);
static const char *(*p_tolstring)(lua_State *, int, size_t *);
static void (*p_pushnumber)(lua_State *, double);
static void (*p_pushboolean)(lua_State *, int);
static void (*p_pushstring)(lua_State *, const char *);
static int (*p_gettop)(lua_State *);
static int (*p_toboolean)(lua_State *, int);

// SDL
typedef struct SDL_Joystick SDL_Joystick;
static int (*sdl_attach)(int, int, int, int);
static SDL_Joystick *(*sdl_jopen)(int);
static int (*sdl_setaxis)(SDL_Joystick *, int, short);
static int (*sdl_setbutton)(SDL_Joystick *, int, unsigned char);
static int (*sdl_isgc)(int);
static int (*sdl_numjoy)(void);
static const char *(*sdl_geterror)(void);
static SDL_Joystick *g_pad = NULL;
static int g_pad_index = -1;

static FILE *g_log = NULL;
static void blog(const char *fmt, ...) {
  if (!g_log) { const char *lp = getenv("HADESBOT_LOG"); g_log = fopen(lp ? lp : "/tmp/hadesbot_native.log", "a"); if (!g_log) return; setvbuf(g_log, NULL, _IOLBF, 0); }
  va_list ap; va_start(ap, fmt); vfprintf(g_log, fmt, ap); va_end(ap); fputc('\n', g_log);
}
static double now_s(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }

// ---------------- recording ----------------
static FILE *g_ff = NULL;          // ffmpeg stdin pipe
static int g_rec_w = 0, g_rec_h = 0;
static int g_rec_every = 2;        // capture every Nth presented frame
static long g_frame_counter = 0;
static long g_frames_written = 0;
static id<MTLCommandQueue> g_queue = nil;
static id<MTLBuffer> g_buf = nil;
static char g_rec_path[1024];
static int g_rec_requested = 0;    // 1 = start requested, 2 = stop requested
static double g_rec_fps = 30;

static void rec_close(void) {
  if (g_ff) { pclose(g_ff); g_ff = NULL; blog("rec: closed %s frames=%ld", g_rec_path, g_frames_written); }
}

static void capture_texture(id<MTLTexture> tex) {
  if (!tex) return;
  int w = (int)tex.width, h = (int)tex.height;
  if (!g_ff) {
    g_rec_w = w; g_rec_h = h; g_frames_written = 0;
    char cmd[2048];
    snprintf(cmd, sizeof cmd,
      "/opt/homebrew/bin/ffmpeg -loglevel error -y -f rawvideo -pix_fmt bgra -s %dx%d -r %g -i - "
      "-vf 'scale=trunc(iw/2)*2:trunc(ih/2)*2' -c:v h264_videotoolbox -b:v 12M -pix_fmt yuv420p -f mpegts '%s' 2>>/tmp/hadesbot_ffmpeg.log",
      w, h, g_rec_fps, g_rec_path);
    g_ff = popen(cmd, "w");
    blog("rec: open %dx%d fmt=%lu -> %s (%p)", w, h, (unsigned long)tex.pixelFormat, g_rec_path, g_ff);
    if (!g_ff) return;
  }
  if (w != g_rec_w || h != g_rec_h) return;
  NSUInteger bpr = (NSUInteger)w * 4, len = bpr * h;
  if (!g_queue) g_queue = [tex.device newCommandQueue];
  if (!g_buf || g_buf.length < len) g_buf = [tex.device newBufferWithLength:len options:MTLResourceStorageModeShared];
  id<MTLCommandBuffer> cb = [g_queue commandBuffer];
  id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
  [bl copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1)
             toBuffer:g_buf destinationOffset:0 destinationBytesPerRow:bpr destinationBytesPerImage:len];
  [bl endEncoding];
  [cb commit];
  [cb waitUntilCompleted];
  fwrite(g_buf.contents, 1, len, g_ff);
  g_frames_written++;
}

static int g_snap_requested = 0;
static char g_snap_path[1024];
static void snapshot_texture(id<MTLTexture> tex) {
  int w = (int)tex.width, h = (int)tex.height;
  NSUInteger bpr = (NSUInteger)w * 4, len = bpr * h;
  if (!g_queue) g_queue = [tex.device newCommandQueue];
  id<MTLBuffer> buf = [tex.device newBufferWithLength:len options:MTLResourceStorageModeShared];
  id<MTLCommandBuffer> cb = [g_queue commandBuffer];
  id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
  [bl copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1)
             toBuffer:buf destinationOffset:0 destinationBytesPerRow:bpr destinationBytesPerImage:len];
  [bl endEncoding]; [cb commit]; [cb waitUntilCompleted];
  char cmd[2048];
  snprintf(cmd, sizeof cmd, "/opt/homebrew/bin/ffmpeg -loglevel error -y -f rawvideo -pix_fmt bgra -s %dx%d -i - -frames:v 1 '%s'", w, h, g_snap_path);
  FILE *f = popen(cmd, "w"); if (f) { fwrite(buf.contents, 1, len, f); pclose(f); }
  blog("snap: %s %dx%d", g_snap_path, w, h);
}
static id<CAMetalDrawable> g_prev_drawable = nil;
static IMP orig_nextDrawable = NULL;
static id hooked_nextDrawable(CAMetalLayer *self, SEL _cmd) {
  if (self.framebufferOnly) self.framebufferOnly = NO;
  // the previously handed-out drawable has been presented by now -> its contents are final
  if (g_rec_requested == 2) { rec_close(); g_rec_requested = 0; }
  if (g_prev_drawable) {
    if (g_snap_requested) { g_snap_requested = 0; @autoreleasepool { snapshot_texture(g_prev_drawable.texture); } }
    static double last_cap = 0;
    double t = now_s();
    if (g_rec_requested == 1 && t - last_cap >= 1.0 / g_rec_fps) {
      // wall-clock paced capture so the encoded frame rate matches real time
      last_cap = (t - last_cap > 1.0) ? t : last_cap + 1.0 / g_rec_fps;
      @autoreleasepool { capture_texture(g_prev_drawable.texture); }
    }
    g_prev_drawable = nil;
  }
  g_frame_counter++;
  id d = ((id (*)(id, SEL))orig_nextDrawable)(self, _cmd);
  if (g_rec_requested == 1 || g_snap_requested) g_prev_drawable = d;
  return d;
}

static void install_metal_hook(void) {
  Class c = objc_getClass("CAMetalLayer");
  Method m = class_getInstanceMethod(c, @selector(nextDrawable));
  orig_nextDrawable = method_setImplementation(m, (IMP)hooked_nextDrawable);
  blog("metal hook installed orig=%p", orig_nextDrawable);
}

// ---------------- Lua functions ----------------
static int l_log(lua_State *L) {
  size_t n; const char *s = p_tolstring(L, 1, &n);
  blog("lua: %s", s ? s : "(nil)");
  return 0;
}
static int l_time(lua_State *L) { p_pushnumber(L, now_s()); return 1; }

static void ensure_pad(void) {
  if (g_pad) return;
  if (!sdl_attach) return;
  int idx = sdl_attach(1 /*SDL_JOYSTICK_TYPE_GAMECONTROLLER*/, 6, 15, 0);
  g_pad_index = idx;
  if (idx < 0) { blog("pad: attach failed: %s", sdl_geterror ? sdl_geterror() : "?"); return; }
  g_pad = sdl_jopen(idx);
  blog("pad: attached idx=%d joy=%p isGC=%d numjoy=%d", idx, g_pad, sdl_isgc ? sdl_isgc(idx) : -1, sdl_numjoy ? sdl_numjoy() : -1);
}

// BotNative_Pad(lx, ly, rx, ry, lt, rt, buttons_bitmask)  axes in [-1,1] (triggers [0,1])
static int l_pad(lua_State *L) {
  ensure_pad();
  if (!g_pad) { p_pushboolean(L, 0); return 1; }
  for (int a = 0; a < 6; a++) {
    double v = p_tonumberx(L, a + 1, NULL);
    if (v > 1) v = 1; if (v < -1) v = -1;
    short s = (short)(a < 4 ? v * 32767 : (v * 65535 - 32768));
    sdl_setaxis(g_pad, a, s);
  }
  long mask = (long)p_tonumberx(L, 7, NULL);
  for (int b = 0; b < 15; b++) sdl_setbutton(g_pad, b, (mask >> b) & 1);
  p_pushboolean(L, 1);
  return 1;
}

// BotNative_Record(cmd, path, fps, every)  cmd = "start" | "stop"
static int l_record(lua_State *L) {
  const char *cmd = p_tolstring(L, 1, NULL);
  if (cmd && strcmp(cmd, "start") == 0) {
    const char *path = p_tolstring(L, 2, NULL);
    snprintf(g_rec_path, sizeof g_rec_path, "%s", path ? path : "/tmp/hades_capture.mp4");
    if (p_gettop(L) >= 3) g_rec_fps = p_tonumberx(L, 3, NULL);
    if (p_gettop(L) >= 4) g_rec_every = (int)p_tonumberx(L, 4, NULL);
    if (g_rec_every < 1) g_rec_every = 1;
    rec_close();
    g_rec_requested = 1;
    blog("rec: start requested %s fps=%g every=%d", g_rec_path, g_rec_fps, g_rec_every);
  } else {
    g_rec_requested = 2;
  }
  return 0;
}
static int l_snap(lua_State *L) {
  const char *p = p_tolstring(L, 1, NULL);
  snprintf(g_snap_path, sizeof g_snap_path, "%s", p ? p : "/tmp/hades_snap.png");
  g_snap_requested = 1; return 0;
}
static int l_env(lua_State *L) {
  const char *n = p_tolstring(L, 1, NULL);
  const char *v = n ? getenv(n) : NULL;
  if (v) p_pushstring(L, v); else p_pushboolean(L, 0);
  return 1;
}
static int l_frames(lua_State *L) { p_pushnumber(L, (double)g_frame_counter); return 1; }
static int l_recframes(lua_State *L) { p_pushnumber(L, (double)g_frames_written); return 1; }

static void resolve_syms(void);
static void register_lua(void) {
  resolve_syms();
  intptr_t slide = _dyld_get_image_vmaddr_slide(0);
  lua_State **pL = (lua_State **)(0x1005430a8 + slide);   // sgg::ScriptManager::LUA_INTERFACE
  lua_State *L = *pL;
  blog("register: slide=%p L=%p", (void *)slide, L);
  if (!L) return;
  struct { const char *n; lua_CFunction f; } fns[] = {
    {"BotNative_Log", l_log}, {"BotNative_Time", l_time}, {"BotNative_Pad", l_pad},
    {"BotNative_Record", l_record}, {"BotNative_Snap", l_snap}, {"BotNative_RecFrames", l_recframes}, {"BotNative_Frames", l_frames}, {"BotNative_Env", l_env},
  };
  for (unsigned i = 0; i < sizeof fns / sizeof fns[0]; i++) { p_pushcclosure(L, fns[i].f, 0); p_setglobal(L, fns[i].n); }
  ensure_pad();
}

// ---------------- fopen interpose (bootstrap channel) ----------------
FILE *hb_fopen(const char *path, const char *mode) {
  if (path && strncmp(path, "/hadesbot/", 10) == 0) {
    if (strcmp(path, "/hadesbot/init") == 0) {
      register_lua();
      static const char src[] = "return true";
      return fmemopen((void *)src, sizeof src - 1, "r");
    }
    return NULL;
  }
  return fopen(path, mode);
}
__attribute__((used)) static struct { const void *repl; const void *orig; } interposers[]
  __attribute__((section("__DATA,__interpose"))) = { { (const void *)hb_fopen, (const void *)fopen } };

#define SYM(var, name) do { *(void **)&var = dlsym(RTLD_DEFAULT, name); if (!var) blog("missing symbol %s", name); } while (0)

static void resolve_syms(void) {
  SYM(p_pushcclosure, "lua_pushcclosure"); SYM(p_setglobal, "lua_setglobal");
  SYM(p_tonumberx, "lua_tonumberx"); SYM(p_tolstring, "lua_tolstring");
  SYM(p_pushnumber, "lua_pushnumber"); SYM(p_pushboolean, "lua_pushboolean");
  SYM(p_pushstring, "lua_pushstring"); SYM(p_gettop, "lua_gettop"); SYM(p_toboolean, "lua_toboolean");
  SYM(sdl_attach, "SDL_JoystickAttachVirtual"); SYM(sdl_jopen, "SDL_JoystickOpen");
  SYM(sdl_setaxis, "SDL_JoystickSetVirtualAxis"); SYM(sdl_setbutton, "SDL_JoystickSetVirtualButton");
  SYM(sdl_isgc, "SDL_IsGameController"); SYM(sdl_numjoy, "SDL_NumJoysticks"); SYM(sdl_geterror, "SDL_GetError");
}
__attribute__((constructor)) static void hb_init(void) {
  blog("=== hadesbot loaded pid=%d", getpid());
  unsetenv("DYLD_INSERT_LIBRARIES");
  signal(SIGPIPE, SIG_IGN);
  install_metal_hook();
}
