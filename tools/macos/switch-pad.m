// One controller, sampled in the native process while Wine has focus.
// The launcher creates a private file for this process and the game.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

typedef struct {
    uint32_t sequence, connected, buttons;
    float lt, rt, lx, ly, rx, ry;
    uint32_t end;
} State;
_Static_assert(sizeof(State) == 40, "pad transport size");

// The shell execs Wine, so the parent PID identifies this game even when
// several apps use MetalSharp's bundle ID. Never own Cmd-Q in another app.
static BOOL gameActive(pid_t game) {
    return game > 1 && getppid() == game &&
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == game;
}

static void quitShortcut(pid_t game) {
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    __block EventHotKeyRef key = NULL;
    void (^update)(NSNotification *) = ^(NSNotification *note) {
        if (!gameActive(game)) {
            if (key) UnregisterEventHotKey(key);
            key = NULL;
        } else if (!key) {
            EventHotKeyID ident = { 'VODK', 1 };
            OSStatus status = RegisterEventHotKey(kVK_ANSI_Q, cmdKey, ident,
                                                   GetEventDispatcherTarget(), 0, &key);
            if (status) {
                key = NULL;
                fprintf(stderr, "VODKA: Cmd-Q unavailable (%d)\n", (int)status);
            }
        }
    };
    [workspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:update];
    update(nil);
}

static void handleQuit(pid_t game) {
    EventTypeSpec type = { kEventClassKeyboard, kEventHotKeyPressed };
    EventRef event;
    if (ReceiveNextEvent(1, &type, kEventDurationNoWait, true, &event) != noErr) return;
    EventHotKeyID ident = {0};
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof ident, NULL, &ident);
    ReleaseEvent(event);
    if (ident.signature != 'VODK' || ident.id != 1 || !gameActive(game)) return;

    // Wine taskkill without /F posts WM_CLOSE in the inherited private
    // prefix. VODKA suspends the title and drains saves before exiting.
    NSTask *request = [NSTask new];
    request.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.environment[@"WINE"]];
    request.arguments = @[@"taskkill.exe", @"/IM", @"vodka.exe"];
    NSError *error = nil;
    if (![request launchAndReturnError:&error])
        fprintf(stderr, "VODKA: Cmd-Q failed: %s\n", error.localizedDescription.UTF8String);
}

static GCController *controller(void) {
    for (GCController *pad in GCController.controllers) {
        if (pad.extendedGamepad && [pad.productCategory isEqualToString:@"Switch Pro Controller"])
            return pad;
    }
    return nil;
}

static void reportLayout(GCExtendedGamepad *g) {
    if (!g) return;
    // These are Apple's physical input names, not the letters printed on
    // the Nintendo pad. Display positions so the two are unambiguous.
    if (@available(macOS 12.0, *)) {
        fprintf(stderr, "VODKA Apple controller profile (%s), position -> game button:",
                g.hasRemappedElements ? "custom" : "default");
        NSArray *physical = @[GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY];
        const char *position[] = {"bottom", "right", "left", "top"};
        for (unsigned i = 0; i < 4; ++i) {
            NSString *alias = [g mappedElementAliasForPhysicalInputName:physical[i]];
            fprintf(stderr, " %s -> %s", position[i], alias.UTF8String ?: "unassigned");
        }
        fprintf(stderr, "\n");
    }
}

static State readPad(GCExtendedGamepad *g, uint32_t sequence) {
    State s = {.sequence = sequence, .end = sequence, .connected = g != nil};
    if (!g) return s;
    // The extended gamepad already applies the user's macOS profile.
    // Applying mappedElementAliasForPhysicalInputName here would undo a swap.
    GCControllerButtonInput *buttons[] = {
        g.buttonMenu, g.buttonOptions, g.buttonA, g.buttonB, g.buttonX, g.buttonY,
        g.dpad.up, g.dpad.down, g.dpad.left, g.dpad.right,
        g.leftShoulder, g.rightShoulder, g.leftThumbstickButton, g.rightThumbstickButton
    };
    for (unsigned i = 0; i < 14; ++i) if (buttons[i].pressed) s.buttons |= 1u << i;
    s.lt = g.leftTrigger.value;
    s.rt = g.rightTrigger.value;
    s.lx = g.leftThumbstick.xAxis.value;
    s.ly = g.leftThumbstick.yAxis.value;
    s.rx = g.rightThumbstick.xAxis.value;
    s.ry = g.rightThumbstick.yAxis.value;
    return s;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        BOOL test = strcmp(argv[1], "--test") == 0;
        int fd = test ? -1 : open(argv[1], O_WRONLY | O_NOFOLLOW);
        if (!test && fd == -1) { perror("pad file"); return 1; }
        pid_t parent = getppid();
        BOOL shortcut = !test && getenv("VODKA_COMPARE_BIN") && getenv("WINE") && getenv("WINEPREFIX");
        if (shortcut) {
            [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
            quitShortcut(parent);
        }
        GCController.shouldMonitorBackgroundEvents = YES;
        [GCController controllers];
        __block BOOL profileChanged = NO;
        if (@available(macOS 13.0, *)) {
            [NSNotificationCenter.defaultCenter
                addObserverForName:GCControllerUserCustomizationsDidChangeNotification
                object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                    GCController *pad = note.object;
                    if (pad == controller()) profileChanged = YES;
                }];
        }
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
        uint32_t sequence = 0, seen = 0, previous = 0;
        BOOL online = NO, ever = NO;
        while (test ? deadline.timeIntervalSinceNow > 0 : (parent > 1 && parent == getppid())) {
            @autoreleasepool {
                [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:online ? .008 : .125]];
                if (shortcut) handleQuit(parent);
                GCExtendedGamepad *g = controller().extendedGamepad;
                State s = readPad(g, ++sequence);
                if (s.connected && (!online || profileChanged)) reportLayout(g);
                profileChanged = NO;
                if (s.connected != online) {
                    online = s.connected;
                    ever |= online;
                    fprintf(stderr, "VODKA Switch Pro Controller %s\n", online ? "connected" : "disconnected");
                }
                if (test) {
                    uint32_t input = s.buttons | ((s.lt > .2) << 14) | ((s.rt > .2) << 15)
                      | ((hypotf(s.lx, s.ly) > .35) << 16) | ((hypotf(s.rx, s.ry) > .35) << 17);
                    for (unsigned i = 0; i < 4; ++i) {
                        if ((input & ~previous) & (1u << (i + 2)))
                            fprintf(stderr, "VODKA received %c\n", "ABXY"[i]);
                    }
                    previous = input;
                    if (input & ~seen) fprintf(stderr, "pad buttons=%04x ZL=%.1f ZR=%.1f left=%.2f,%.2f right=%.2f,%.2f\n",
                        s.buttons, s.lt, s.rt, s.lx, s.ly, s.rx, s.ry);
                    seen |= input;
                } else if (pwrite(fd, &s, sizeof s, 0) != sizeof s) {
                    perror("writing pad"); break;
                }
            }
        }
        if (test) {
            fprintf(stderr, "Switch Pro detected=%d activity=%d\n", ever, seen != 0);
            return seen ? 0 : 1;
        }
        close(fd);
        unlink(argv[1]);
    }
    return 0;
}
